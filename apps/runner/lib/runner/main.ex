defmodule Runner.Main do
  @moduledoc "Does one run from start to finish, and then stops the pod."
  alias Protocol.Run
  alias Runner.{Api, Gemini, Git, Google, Loop, Prompts, Rebase, Review, Sandbox}

  def run do
    api =
      Api.new(
        System.fetch_env!("APP_URL") <> System.fetch_env!("RUN_PATH"),
        System.fetch_env!("RUN_TOKEN")
      )

    System.delete_env("RUN_TOKEN")

    try do
      {sandbox, gemini} =
        case System.fetch_env("SANDBOX_URL") do
          {:ok, url} ->
            key = Google.secret(System.fetch_env!("GOOGLE_PROJECT"), "gemini-api-key")
            {Sandbox.new(url), Gemini.new(key)}

          :error ->
            {nil, nil}
        end

      run(
        api,
        sandbox,
        gemini,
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

  @doc "Does the run's work, and reports how the run ended. A rebase has no sandbox and no agent."
  def run(%Api{} = api, sandbox, gemini, clone_path, remote) when is_function(remote, 1) do
    with {:ok, run} <- Api.describe(api, true) do
      heartbeat = Api.start_heartbeat(api)
      clone = &Git.clone(clone_path, remote.(run.repository), run, &1)
      result = work(run, api, sandbox, gemini, fn -> clone.(fn -> Api.github_token(api) end) end)
      Api.stop_heartbeat(heartbeat)
      finish(api, result)
    else
      result -> finish(api, result)
    end
  end

  defp work(%Run{stage: :rebase}, api, nil, nil, clone) do
    with :ok <- Api.event(api, :status, "Moving the branch onto the latest main."),
         {:ok, git} <- clone.() do
      case Rebase.run(git) do
        {:ok, git, commit} -> push(api, git, commit)
        {:conflicts, _git} -> :conflicts
        {:error, reason} -> {:error, reason}
      end
    end
  end

  # `main` can have moved again since the conflicts were found, so they are looked up again.
  defp work(%Run{stage: :conflicts} = run, api, %Sandbox{} = sandbox, %Gemini{} = gemini, clone) do
    with {:ok, git} <- clone.() do
      case Rebase.run(git) do
        {:ok, git, commit} -> push(api, git, commit)
        {:conflicts, git} -> agent(run, api, sandbox, gemini, git)
        {:error, reason} -> {:error, reason}
      end
    end
  end

  defp work(%Run{stage: :review} = run, api, %Sandbox{} = sandbox, %Gemini{} = gemini, clone) do
    with {:ok, git} <- clone.(),
         {opening, files} = Review.inputs(git, run),
         :ok <- Api.event(api, :status, "Copying the project into a new sandbox."),
         :ok <- Sandbox.wait(sandbox, 300),
         :ok <- Sandbox.load_read_only(sandbox, files),
         do: loop(run, api, sandbox, gemini, git, opening)
  end

  defp work(%Run{} = run, api, %Sandbox{} = sandbox, %Gemini{} = gemini, clone) do
    with {:ok, git} <- clone.(), do: agent(run, api, sandbox, gemini, git)
  end

  defp agent(run, api, sandbox, gemini, git) do
    with :ok <- Api.event(api, :status, "Copying the project into a new sandbox."),
         :ok <- Sandbox.wait(sandbox, 300),
         :ok <- Sandbox.load(sandbox, Git.archive(git), git.base),
         do: loop(run, api, sandbox, gemini, git, Prompts.opening(run, git))
  end

  defp loop(run, api, sandbox, gemini, git, opening) do
    Loop.run(%Loop{api: api, sandbox: sandbox, gemini: gemini, git: git, run: run}, opening)
  end

  defp push(_api, %Git{head: commit}, commit), do: {:finished, commit}

  defp push(api, git, commit) do
    with {:ok, _git} <- Git.push(git, commit),
         :ok <- Api.event(api, :pushed, commit),
         do: {:finished, commit}
  end

  defp finish(api, result) do
    case result do
      {:finished, commit} ->
        Api.finish(api, pushed: commit)

      :conflicts ->
        Api.finish(api, conflicts: true)

      {:reviewed, findings} ->
        Api.finish(api, findings: findings)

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
