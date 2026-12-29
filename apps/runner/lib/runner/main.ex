defmodule Runner.Main do
  @moduledoc "Does one run from start to finish, and then stops the pod."
  alias Runner.{Api, Gemini, Git, Google, Loop, Sandbox}

  def run do
    api =
      Api.new(
        System.fetch_env!("APP_URL") <> System.fetch_env!("RUN_PATH"),
        System.fetch_env!("RUN_TOKEN")
      )

    System.delete_env("RUN_TOKEN")
    sandbox = Sandbox.new(System.fetch_env!("SANDBOX_URL"))

    try do
      key = Google.secret(System.fetch_env!("GOOGLE_PROJECT"), "gemini-api-key")

      run(
        api,
        sandbox,
        Gemini.new(key),
        Path.join(System.tmp_dir!(), "repo.git"),
        &"https://github.com/#{&1}.git"
      )
    rescue
      # The app learns of the failure without its details, which could hold a credential.
      error ->
        IO.puts(:stderr, Exception.format_banner(:error, error, []))

        Api.finish(
          api,
          :interrupted,
          "The runner failed. It can be continued from the last pushed commit."
        )
    end

    System.stop(0)
  end

  @doc "Runs the agent, and reports how the run ended."
  def run(%Api{} = api, %Sandbox{} = sandbox, %Gemini{} = gemini, clone_path, remote)
      when is_function(remote, 1) do
    with {:ok, run} <- Api.describe(api, true),
         heartbeat = Api.start_heartbeat(api),
         :ok <- Api.event(api, :status, "Copying the project into a new sandbox."),
         :ok <- Sandbox.wait(sandbox, 300),
         {:ok, git} <-
           Git.clone(clone_path, remote.(run.repository), run, fn -> Api.github_token(api) end),
         :ok <- Sandbox.load(sandbox, Git.archive(git), git.base) do
      result = Loop.run(%Loop{api: api, sandbox: sandbox, gemini: gemini, git: git, run: run})
      Api.stop_heartbeat(heartbeat)
      finish(api, result)
    else
      result -> finish(api, result)
    end
  end

  defp finish(api, result) do
    case result do
      {:finished, commit} ->
        Api.finish(api, :finished, nil, commit)

      # The app has already ended the run.
      {:error, :ended} ->
        :ok

      {:error, :over_budget} ->
        Api.finish(api, :over_budget, "The project reached its monthly spending limit.")

      {:error, {:interrupted, reason}} ->
        Api.finish(api, :interrupted, reason)

      {:error, {:failed, reason}} ->
        Api.finish(api, :failed, reason)
    end
  end
end
