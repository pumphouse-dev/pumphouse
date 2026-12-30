defmodule Pumphouse.CI.ReadLog do
  @moduledoc "Adds the end of the failed jobs' output to a CI result, so that people and agents can see what went wrong."
  use Pumphouse.Job
  alias Pumphouse.{CI, GitHub, Projects, Repo}
  alias Pumphouse.CI.Result

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"result_id" => id}}) do
    with %Result{state: state} = result when state in [:failed, :unreported] <-
           Repo.get(Result, id) |> Repo.preload(:project),
         {:ok, log} when log != "" <-
           GitHub.failure_log(Projects.repo(result.project), result.github_run_id) do
      CI.failed_because(result, log)
    else
      {:error, reason} -> {:error, reason}
      _ -> :ok
    end
  end
end
