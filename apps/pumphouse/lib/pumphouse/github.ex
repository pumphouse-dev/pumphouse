defmodule Pumphouse.GitHub do
  @moduledoc """
  What the app does in GitHub as the GitHub App. Every function names its repo by
  GitHub's numeric ID or by a project name that the app has already checked.
  """

  @type repo :: %{id: integer(), name: String.t()}
  @type file :: %{path: String.t(), sha: String.t() | nil, patch: String.t() | nil}
  @typedoc "How a branch or commit differs from the commit where it left another one."
  @type comparison :: %{
          behind: non_neg_integer(),
          merge_base: String.t(),
          files: [file()] | :too_many
        }

  @callback create_repo(name :: String.t(), description :: String.t()) ::
              {:ok, integer()} | {:error, term()}
  @callback secure_repo(repo()) :: :ok | {:error, term()}
  @callback protect_main(repo()) :: :ok | {:error, term()}
  @callback push_first_commit(repo(), %{String.t() => {String.t(), String.t()}}) ::
              {:ok, String.t()} | {:error, term()}
  @callback delete_repo(integer()) :: :ok | {:error, term()}
  @callback runner_token(repo()) ::
              {:ok, %{token: String.t(), expires_at: String.t()}} | {:error, term()}
  @callback branch_head(repo(), String.t()) :: {:ok, String.t() | nil} | {:error, term()}
  @callback compare(repo(), String.t(), String.t()) :: {:ok, comparison()} | {:error, term()}
  @callback read_file(repo(), String.t(), String.t()) ::
              {:ok, String.t() | nil} | {:error, term()}
  @callback open_pull(repo(), String.t(), String.t(), String.t()) ::
              {:ok, integer()} | {:error, term()}
  @callback find_pull(repo(), String.t()) ::
              {:ok, %{number: integer(), state: :open | :closed} | nil} | {:error, term()}
  @doc "The commit on `main` that a pull request was merged as, or nil if it has not merged."
  @callback merge_commit(repo(), integer()) :: {:ok, String.t() | nil} | {:error, term()}
  @callback close_pull(repo(), integer()) :: :ok | {:error, term()}
  @callback report_ready(repo(), String.t(), boolean()) :: :ok | {:error, term()}
  @callback merge_pull(repo(), integer(), String.t()) ::
              {:ok, String.t()} | {:refused, String.t()} | {:error, term()}
  @callback ci_run(repo(), String.t()) ::
              {:ok, %{id: integer(), attempt: integer(), completed: boolean()} | nil}
              | {:error, term()}
  @callback failure_log(repo(), integer()) :: {:ok, String.t()} | {:error, term()}
  @callback rerun(repo(), integer()) :: :ok | {:error, term()}
  @callback upgrade_workflow(repo(), String.t(), String.t()) :: :ok | {:error, term()}
  @callback find_user(String.t()) ::
              {:ok, %{id: integer(), username: String.t()} | nil} | {:error, term()}

  defp client, do: Application.fetch_env!(:pumphouse, :github)

  def create_repo(name, description), do: client().create_repo(name, description)
  def secure_repo(repo), do: client().secure_repo(repo)
  def protect_main(repo), do: client().protect_main(repo)
  def push_first_commit(repo, files), do: client().push_first_commit(repo, files)
  def delete_repo(id) when is_integer(id), do: client().delete_repo(id)
  def runner_token(repo), do: client().runner_token(repo)
  def branch_head(repo, branch), do: client().branch_head(repo, branch)
  def compare(repo, base, head), do: client().compare(repo, base, head)
  def read_file(repo, path, commit), do: client().read_file(repo, path, commit)
  def open_pull(repo, branch, title, body), do: client().open_pull(repo, branch, title, body)
  def find_pull(repo, branch), do: client().find_pull(repo, branch)
  def close_pull(repo, number) when is_integer(number), do: client().close_pull(repo, number)
  def merge_commit(repo, number) when is_integer(number), do: client().merge_commit(repo, number)

  @doc "Reports the one check that lets a commit into `main`, or takes it back."
  def report_ready(repo, commit, ready?) when is_binary(commit) and is_boolean(ready?),
    do: client().report_ready(repo, commit, ready?)

  @doc "Merges a pull request, but only if its latest commit is this one. Only GitHub's own rules can refuse it."
  def merge_pull(repo, number, commit) when is_integer(number) and is_binary(commit),
    do: client().merge_pull(repo, number, commit)

  def ci_run(repo, commit), do: client().ci_run(repo, commit)
  @doc "The end of the output of each job that failed in a CI run. The output is untrusted."
  def failure_log(repo, run_id) when is_integer(run_id), do: client().failure_log(repo, run_id)
  def rerun(repo, run_id) when is_integer(run_id), do: client().rerun(repo, run_id)
  def upgrade_workflow(repo, path, text), do: client().upgrade_workflow(repo, path, text)
  def find_user(username) when is_binary(username), do: client().find_user(username)
end
