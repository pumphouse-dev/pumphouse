defmodule Pumphouse.GitHub.Client do
  @moduledoc "Calls GitHub's REST API as the GitHub App."
  @behaviour Pumphouse.GitHub
  alias Pumphouse.{Config, Signer}

  @api "https://api.github.com"
  @upgrade_branch "workflow-upgrade"
  @failed ["failure", "timed_out", "cancelled", "startup_failure"]
  @step "##[group]Run "
  @log_bytes 200_000

  @impl true
  def create_repo(name, description) do
    org = Config.get().organization

    body = %{
      name: name,
      description: description,
      private: false,
      # GitHub cannot build commits in an empty repo. The first commit replaces this one.
      auto_init: true,
      has_issues: false,
      has_wiki: false,
      has_projects: false,
      allow_merge_commit: false,
      allow_squash_merge: false,
      allow_rebase_merge: true,
      delete_branch_on_merge: false
    }

    case call(:post, "/orgs/#{org}/repos", :installation, json: body) do
      {:ok, 201, %{"id" => id}} ->
        # The current token was made before this repo existed.
        :persistent_term.erase(__MODULE__)
        {:ok, id}

      {:ok, 422, _taken} ->
        # An earlier attempt may have created the repo without recording it.
        case call(:get, "/repos/#{org}/#{name}", :installation) do
          {:ok, 200, %{"id" => id, "description" => ^description}} -> {:ok, id}
          _ -> {:error, "GitHub already has a repo named #{name}"}
        end

      other ->
        failure(other)
    end
  end

  @impl true
  def secure_repo(repo) do
    body = %{
      security_and_analysis: %{
        secret_scanning: %{status: "enabled"},
        secret_scanning_push_protection: %{status: "enabled"}
      }
    }

    case call(:patch, path(repo), :installation, json: body) do
      {:ok, 200, %{"security_and_analysis" => %{} = settings}} ->
        on? = &(get_in(settings, [&1, "status"]) == "enabled")

        if on?.("secret_scanning") and on?.("secret_scanning_push_protection"),
          do: :ok,
          else: {:error, "GitHub did not turn on secret scanning"}

      other ->
        failure(other)
    end
  end

  @impl true
  def protect_main(repo) do
    with {:ok, 200, existing} <- call(:get, path(repo) <> "/rulesets", :installation) do
      names = Enum.map(existing, & &1["name"])

      Enum.reduce_while(rulesets(), :ok, fn rules, :ok ->
        if rules.name in names do
          {:cont, :ok}
        else
          case call(:post, path(repo) <> "/rulesets", :installation, json: rules) do
            {:ok, 201, _} -> {:cont, :ok}
            other -> {:halt, failure(other)}
          end
        end
      end)
    else
      other -> failure(other)
    end
  end

  # A bypass covers every rule in its ruleset, so the rules that bind the App itself are separate.
  defp rulesets do
    app_id = Config.get().github_app_id
    main = %{ref_name: %{include: ["refs/heads/main"], exclude: []}}
    common = %{target: "branch", enforcement: "active", conditions: main}

    [
      Map.merge(common, %{
        name: "updates",
        bypass_actors: [%{actor_id: app_id, actor_type: "Integration", bypass_mode: "always"}],
        rules: [%{type: "update"}]
      }),
      Map.merge(common, %{
        name: "checks",
        bypass_actors: [],
        rules: [
          %{type: "deletion"},
          %{type: "non_fast_forward"},
          %{type: "required_linear_history"},
          %{
            type: "required_status_checks",
            parameters: %{
              strict_required_status_checks_policy: true,
              required_status_checks: [%{context: "pumphouse/ready", integration_id: app_id}]
            }
          }
        ]
      })
    ]
  end

  @impl true
  def push_first_commit(repo, files) do
    with {:ok, tree} <- create_tree(repo, nil, files),
         {:ok, commit} <- create_commit(repo, tree, [], "Add the starter project"),
         {:ok, 200, _} <-
           call(:patch, path(repo) <> "/git/refs/heads/main", :installation,
             json: %{sha: commit, force: true}
           ) do
      {:ok, commit}
    else
      other -> failure(other)
    end
  end

  defp create_tree(repo, base, files) do
    entries =
      for {path, {mode, text}} <- files,
          do: %{path: path, mode: mode, type: "blob", content: text}

    body = if base, do: %{tree: entries, base_tree: base}, else: %{tree: entries}

    case call(:post, path(repo) <> "/git/trees", :installation, json: body) do
      {:ok, 201, %{"sha" => sha}} -> {:ok, sha}
      other -> failure(other)
    end
  end

  defp create_commit(repo, tree, parents, message) do
    case call(:post, path(repo) <> "/git/commits", :installation,
           json: %{message: message, tree: tree, parents: parents}
         ) do
      {:ok, 201, %{"sha" => sha}} -> {:ok, sha}
      other -> failure(other)
    end
  end

  @impl true
  def delete_repo(id) do
    case call(:get, "/repositories/#{id}", :installation) do
      {:ok, 200, %{"id" => ^id, "full_name" => full_name}} ->
        case call(:delete, "/repos/#{full_name}", :installation) do
          {:ok, status, _} when status in [204, 404] -> :ok
          other -> failure(other)
        end

      {:ok, 404, _} ->
        :ok

      other ->
        failure(other)
    end
  end

  @impl true
  def runner_token(repo) do
    case new_token(%{repository_ids: [repo.id], permissions: %{contents: "write"}}) do
      {:ok, %{"token" => token, "expires_at" => expires_at}} ->
        {:ok, %{token: token, expires_at: expires_at}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @impl true
  def branch_head(repo, branch) do
    case call(:get, path(repo) <> "/git/ref/heads/#{branch}", :installation) do
      {:ok, 200, %{"object" => %{"sha" => sha}}} -> {:ok, sha}
      {:ok, 404, _} -> {:ok, nil}
      other -> failure(other)
    end
  end

  # GitHub lists at most 300 files.
  @impl true
  def compare(repo, base, head) do
    case call(:get, path(repo) <> "/compare/#{base}...#{head}", :installation) do
      {:ok, 200,
       %{
         "files" => files,
         "behind_by" => behind,
         "merge_base_commit" => %{"sha" => merge_base}
       }} ->
        files = if length(files) < 300, do: Enum.flat_map(files, &file/1), else: :too_many
        {:ok, %{behind: behind, merge_base: merge_base, files: files}}

      other ->
        failure(other)
    end
  end

  # A renamed file counts as two, because work on either name can collide with it.
  defp file(%{"previous_filename" => old, "filename" => new} = file),
    do: [%{path: new, sha: file["sha"], patch: file["patch"]}, %{path: old, sha: nil, patch: nil}]

  defp file(%{"filename" => path} = file),
    do: [%{path: path, sha: file["sha"], patch: file["patch"]}]

  @impl true
  def read_file(repo, file, commit) do
    options = [
      params: [ref: commit],
      headers: [accept: "application/vnd.github.raw+json"],
      decode_body: false
    ]

    case call(:get, path(repo) <> "/contents/#{URI.encode(file)}", :installation, options) do
      {:ok, 200, text} when is_binary(text) and byte_size(text) <= 500_000 ->
        {:ok, String.replace_invalid(text)}

      {:ok, 200, _} ->
        {:error, "#{file} is too large"}

      {:ok, 404, _} ->
        {:ok, nil}

      other ->
        failure(other)
    end
  end

  @impl true
  def open_pull(repo, branch, title, body) do
    case call(:post, path(repo) <> "/pulls", :installation,
           json: %{title: title, body: body, head: branch, base: "main"}
         ) do
      {:ok, 201, %{"number" => number}} ->
        {:ok, number}

      {:ok, 422, _} = refused ->
        case find_pull(repo, branch) do
          {:ok, %{number: number, state: :open}} -> {:ok, number}
          _ -> failure(refused)
        end

      other ->
        failure(other)
    end
  end

  @impl true
  def find_pull(repo, branch) do
    params = [
      head: "#{Config.get().organization}:#{branch}",
      state: "all",
      sort: "created",
      direction: "desc",
      per_page: 1
    ]

    case call(:get, path(repo) <> "/pulls", :installation, params: params) do
      {:ok, 200, []} ->
        {:ok, nil}

      {:ok, 200, [%{"number" => number, "state" => "open"} | _]} ->
        {:ok, %{number: number, state: :open}}

      {:ok, 200, [%{"number" => number, "state" => "closed"} | _]} ->
        {:ok, %{number: number, state: :closed}}

      other ->
        failure(other)
    end
  end

  @impl true
  def ci_run(repo, commit) do
    params = [head_sha: commit, event: "push", per_page: 1]

    case call(:get, path(repo) <> "/actions/runs", :installation, params: params) do
      {:ok, 200, %{"workflow_runs" => []}} ->
        {:ok, nil}

      {:ok, 200, %{"workflow_runs" => [%{"id" => id, "status" => status} = run | _]}} ->
        {:ok, %{id: id, attempt: run["run_attempt"] || 1, completed: status == "completed"}}

      other ->
        failure(other)
    end
  end

  @impl true
  def failure_log(repo, run_id) do
    jobs = path(repo) <> "/actions/runs/#{run_id}/jobs"

    with {:ok, 200, %{"jobs" => jobs}} <-
           call(:get, jobs, :installation, params: [filter: "latest", per_page: 100]) do
      failed = for %{"conclusion" => ended} = job when ended in @failed <- jobs, do: job

      failed
      |> Enum.take(3)
      |> Enum.reduce_while([], fn job, logs ->
        case job_log(repo, job["id"]) do
          {:ok, log} -> {:cont, ["Job: #{job["name"]}\n#{log}" | logs]}
          {:error, reason} -> {:halt, {:error, reason}}
        end
      end)
      |> case do
        {:error, reason} -> {:error, reason}
        logs -> {:ok, logs |> Enum.reverse() |> Enum.join("\n\n")}
      end
    else
      other -> failure(other)
    end
  end

  # GitHub answers with a link to another host, and Req does not send the token there.
  defp job_log(repo, id) do
    options = [decode_body: false, into: &keep_end/2]

    case call(:get, path(repo) <> "/actions/jobs/#{id}/logs", :installation, options) do
      {:ok, 200, log} -> {:ok, last_error(log)}
      # GitHub has no log for a job that never started.
      {:ok, status, _} when status in [404, 410] -> {:ok, "There is no output."}
      {:ok, status, _} -> {:error, "GitHub answered #{status}"}
      {:error, reason} -> {:error, reason}
    end
  end

  # A log can be huge, and only its end matters.
  defp keep_end({:data, data}, {request, response}) do
    body = response.body <> data
    extra = max(byte_size(body) - @log_bytes, 0)
    {:cont, {request, %{response | body: binary_part(body, extra, byte_size(body) - extra)}}}
  end

  # What follows the last error is GitHub's own cleanup.
  defp last_error(log) do
    lines =
      log
      |> String.replace_invalid("")
      |> String.replace(~r/\e\[[0-9;]*[A-Za-z]/, "")
      |> String.split(["\r\n", "\n"])
      |> Enum.map(&String.replace(&1, ~r/\A\x{FEFF}?\d{4}-\d\d-\d\dT[\d:.]+Z /u, ""))
      |> Enum.reverse()

    kept = Enum.drop_while(lines, &(not String.starts_with?(&1, "##[error]")))

    if(kept == [], do: lines, else: kept)
    |> last_step()
    |> Enum.join("\n")
    |> String.replace(<<0>>, "")
    |> String.slice(-4_000, 4_000)
  end

  # The error belongs to the last step. Each step starts with a group that lists its command and whole environment.
  defp last_step(reversed) do
    {output, earlier} = Enum.split_while(reversed, &(not String.starts_with?(&1, @step)))
    output = Enum.reverse(output)

    case earlier do
      [] -> output
      [@step <> command | _] -> ["$ " <> command | after_settings(output)]
    end
  end

  defp after_settings(lines) do
    case Enum.split_while(lines, &(&1 != "##[endgroup]")) do
      {lines, []} -> lines
      {_settings, [_end | output]} -> output
    end
  end

  @impl true
  def rerun(repo, run_id) do
    case call(:post, path(repo) <> "/actions/runs/#{run_id}/rerun", :installation, json: %{}) do
      {:ok, 201, _} -> :ok
      other -> failure(other)
    end
  end

  @impl true
  def upgrade_workflow(repo, file, text) do
    # The rules let main move only to a commit that has passed, so the commit is checked on a temporary branch first.
    with {:ok, main} when is_binary(main) <- branch_head(repo, "main"),
         {:ok, tree} <- create_tree(repo, main, %{file => {"100644", text}}),
         {:ok, commit} <- create_commit(repo, tree, [main], "Upgrade the shared CI workflow"),
         :ok <- set_branch(repo, @upgrade_branch, commit),
         :ok <- report_ready(repo, commit, true),
         {:ok, 200, _} <-
           call(:patch, path(repo) <> "/git/refs/heads/main", :installation,
             json: %{sha: commit, force: false}
           ),
         {:ok, 204, _} <-
           call(:delete, path(repo) <> "/git/refs/heads/#{@upgrade_branch}", :installation) do
      :ok
    else
      other -> failure(other)
    end
  end

  @impl true
  def find_user(username) do
    case call(:get, "/users/#{username}", :installation) do
      {:ok, 200, %{"id" => id, "login" => login, "type" => "User"}} when is_integer(id) ->
        {:ok, %{id: id, username: login}}

      # An organization or a bot cannot sign in.
      {:ok, 200, _other} ->
        {:ok, nil}

      {:ok, 404, _} ->
        {:ok, nil}

      other ->
        failure(other)
    end
  end

  # GitHub counts the latest report for a commit, so another one replaces it.
  @impl true
  def report_ready(repo, commit, ready?) do
    body = %{
      name: "pumphouse/ready",
      head_sha: commit,
      status: "completed",
      conclusion: if(ready?, do: "success", else: "failure")
    }

    case call(:post, path(repo) <> "/check-runs", :installation, json: body) do
      {:ok, 201, _} -> :ok
      other -> failure(other)
    end
  end

  @impl true
  def close_pull(repo, number) do
    case call(:patch, path(repo) <> "/pulls/#{number}", :installation, json: %{state: "closed"}) do
      {:ok, 200, _} -> :ok
      other -> failure(other)
    end
  end

  @impl true
  def merge_commit(repo, number) do
    case call(:get, path(repo) <> "/pulls/#{number}", :installation) do
      {:ok, 200, %{"merged" => true, "merge_commit_sha" => commit}} -> {:ok, commit}
      {:ok, 200, %{"merged" => false}} -> {:ok, nil}
      other -> failure(other)
    end
  end

  @impl true
  def merge_pull(repo, number, commit) do
    body = %{merge_method: "rebase", sha: commit}

    case call(:put, path(repo) <> "/pulls/#{number}/merge", :installation, json: body) do
      {:ok, 200, %{"merged" => true, "sha" => merged}} -> {:ok, merged}
      {:ok, status, %{"message" => why}} when status in [403, 405, 409, 422] -> {:refused, why}
      other -> failure(other)
    end
  end

  defp set_branch(repo, branch, commit) do
    case call(:post, path(repo) <> "/git/refs", :installation,
           json: %{ref: "refs/heads/#{branch}", sha: commit}
         ) do
      {:ok, 201, _} ->
        :ok

      {:ok, 422, _exists} ->
        case call(:patch, path(repo) <> "/git/refs/heads/#{branch}", :installation,
               json: %{sha: commit, force: true}
             ) do
          {:ok, 200, _} -> :ok
          other -> failure(other)
        end

      other ->
        failure(other)
    end
  end

  defp path(%{name: name}) when is_binary(name), do: "/repos/#{Config.get().organization}/#{name}"

  defp failure({:error, reason}), do: {:error, reason}

  defp failure({:ok, status, %{"message" => message}}),
    do: {:error, "GitHub answered #{status}: #{message}"}

  defp failure({:ok, status, _body}), do: {:error, "GitHub answered #{status}"}
  defp failure({:ok, nil}), do: {:error, "GitHub has no main branch"}

  defp call(method, path, identity, options \\ []) do
    with {:ok, token} <- token(identity) do
      headers = [
        accept: "application/vnd.github+json",
        "x-github-api-version": "2022-11-28",
        "user-agent": "pumphouse"
      ]

      {extra, options} = Keyword.pop(options, :headers, [])

      [
        method: method,
        url: @api <> path,
        auth: {:bearer, token},
        headers: Keyword.merge(headers, extra),
        retry: false,
        receive_timeout: 20_000
      ]
      |> Keyword.merge(options)
      |> Keyword.merge(Application.get_env(:pumphouse, :github_request, []))
      |> Req.request()
      |> case do
        {:ok, %{status: status, body: body}} -> {:ok, status, body}
        {:error, error} -> {:error, "GitHub: #{Exception.message(error)}"}
      end
    end
  end

  defp token(:app), do: app_token()

  defp token(:installation) do
    now = System.system_time(:second)

    case :persistent_term.get(__MODULE__, nil) do
      {token, expires_at} when now < expires_at - 300 ->
        {:ok, token}

      _missing_or_old ->
        with {:ok, %{"token" => token}} <- new_token(%{}) do
          :persistent_term.put(__MODULE__, {token, now + 3600})
          {:ok, token}
        end
    end
  end

  defp new_token(body) do
    case call(
           :post,
           "/app/installations/#{Config.get().github_installation_id}/access_tokens",
           :app,
           json: body
         ) do
      {:ok, 201, %{"token" => _} = reply} -> {:ok, reply}
      other -> failure(other)
    end
  end

  defp app_token do
    now = System.system_time(:second)
    encode = &Base.url_encode64(JSON.encode!(&1), padding: false)

    unsigned =
      encode.(%{alg: "RS256", typ: "JWT"}) <>
        "." <> encode.(%{iat: now - 30, exp: now + 540, iss: Config.get().github_client_id})

    with {:ok, signature} <- Signer.sign(unsigned) do
      {:ok, unsigned <> "." <> Base.url_encode64(signature, padding: false)}
    end
  end
end
