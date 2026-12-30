defmodule Pumphouse.GitHub.Fake do
  @moduledoc "GitHub in memory. Each commit is a map of paths to texts."
  @behaviour Pumphouse.GitHub
  use Agent

  def start_link(_), do: Agent.start_link(&new/0, name: __MODULE__)

  defp new,
    do: %{
      repos: %{},
      commits: %{},
      next: 500,
      failures: %{},
      stale: {0, nil},
      calls: [],
      users: %{"dev" => 2}
    }

  def reset, do: Agent.update(__MODULE__, fn _ -> new() end)

  @doc "Makes the next calls to a function fail."
  def fail(function, times \\ 1),
    do: Agent.update(__MODULE__, &put_in(&1.failures[function], times))

  @doc "Makes the next reads of a branch answer with an old commit, as GitHub can right after a push."
  def answer_late(commit, times), do: Agent.update(__MODULE__, &%{&1 | stale: {times, commit}})

  def calls, do: Agent.get(__MODULE__, &Enum.reverse(&1.calls))
  def repo(id), do: Agent.get(__MODULE__, & &1.repos[id])

  @doc "Adds a commit to a branch, as someone other than the app would. A nil text deletes a file."
  def push(repo_id, branch, files, options \\ []) do
    Agent.get_and_update(__MODULE__, fn state ->
      repo = state.repos[repo_id]
      parent = if options[:orphan], do: nil, else: repo.branches[branch] || repo.branches["main"]
      before = if parent, do: state.commits[parent].files, else: %{}

      after_push =
        Enum.reduce(files, before, fn {path, text}, all ->
          if text, do: Map.put(all, path, text), else: Map.delete(all, path)
        end)

      sha = sha()
      state = put_in(state.commits[sha], %{files: after_push, parent: parent})
      {sha, put_in(state.repos[repo_id].branches[branch], sha)}
    end)
  end

  @doc "Says which account a username belongs to now."
  def set_user(username, id),
    do: Agent.update(__MODULE__, &put_in(&1.users[username], id))

  def set_pull(repo_id, branch, pull),
    do: Agent.update(__MODULE__, &put_in(&1.repos[repo_id].pulls[branch], pull))

  def set_ci(repo_id, commit, run),
    do: Agent.update(__MODULE__, &put_in(&1.repos[repo_id].ci[commit], run))

  def files(commit), do: Agent.get(__MODULE__, & &1.commits[commit].files)

  defp sha, do: 20 |> :crypto.strong_rand_bytes() |> Base.encode16(case: :lower)

  defp call(function, arguments, action) do
    Agent.get_and_update(__MODULE__, fn state ->
      state = %{state | calls: [{function, arguments} | state.calls]}

      case state.failures[function] do
        left when is_integer(left) and left > 0 ->
          {{:error, "GitHub answered 500"}, put_in(state.failures[function], left - 1)}

        _ ->
          action.(state)
      end
    end)
  end

  @impl true
  def create_repo(name, description) do
    call(:create_repo, [name], fn state ->
      case Enum.find(state.repos, fn {_id, repo} -> repo.name == name end) do
        nil ->
          repo = %{
            name: name,
            description: description,
            branches: %{},
            pulls: %{},
            ci: %{},
            secure: false,
            protected: false
          }

          {{:ok, state.next},
           %{state | next: state.next + 1, repos: Map.put(state.repos, state.next, repo)}}

        {id, %{description: ^description}} ->
          {{:ok, id}, state}

        _ ->
          {{:error, "GitHub already has a repo named #{name}"}, state}
      end
    end)
  end

  @impl true
  def secure_repo(%{id: id}),
    do: call(:secure_repo, [id], &{:ok, put_in(&1.repos[id].secure, true)})

  @impl true
  def protect_main(%{id: id}),
    do: call(:protect_main, [id], &{:ok, put_in(&1.repos[id].protected, true)})

  @impl true
  def push_first_commit(%{id: id}, files) do
    call(:push_first_commit, [id], fn state ->
      sha = sha()

      state =
        put_in(state.commits[sha], %{
          files: Map.new(files, fn {path, {_mode, text}} -> {path, text} end),
          parent: nil
        })

      {{:ok, sha}, put_in(state.repos[id].branches["main"], sha)}
    end)
  end

  @impl true
  def delete_repo(id),
    do: call(:delete_repo, [id], &{:ok, %{&1 | repos: Map.delete(&1.repos, id)}})

  @impl true
  def runner_token(%{id: id}) do
    call(
      :runner_token,
      [id],
      &{{:ok, %{token: "ghs_fake#{id}", expires_at: "2030-01-01T00:00:00Z"}}, &1}
    )
  end

  @impl true
  def branch_head(%{id: id}, branch),
    do:
      call(:branch_head, [id, branch], fn
        %{stale: {left, old}} = state when left > 0 ->
          {{:ok, old}, %{state | stale: {left - 1, old}}}

        state ->
          {{:ok, get_in(state.repos, [id, :branches, branch])}, state}
      end)

  @impl true
  def changed_files(_repo, from, to) do
    call(:changed_files, [from, to], fn state ->
      {old, new} = {state.commits[from].files, state.commits[to].files}

      paths =
        for path <- Enum.uniq(Map.keys(old) ++ Map.keys(new)),
            old[path] != new[path],
            do: %{path: path, patch: "@@ -1 +1 @@\n-#{old[path]}\n+#{new[path]}"}

      {{:ok, paths}, state}
    end)
  end

  @impl true
  def read_file(%{id: id}, path, commit) do
    call(:read_file, [id, path], fn state ->
      sha = if commit == "main", do: state.repos[id].branches["main"], else: commit
      {{:ok, state.commits[sha].files[path]}, state}
    end)
  end

  @impl true
  def open_pull(%{id: id}, branch, _title, _body) do
    call(:open_pull, [id, branch], fn state ->
      case state.repos[id].pulls[branch] do
        %{state: :open, number: number} ->
          {{:ok, number}, state}

        _ ->
          {{:ok, state.next},
           put_in(%{state | next: state.next + 1}.repos[id].pulls[branch], %{
             number: state.next,
             state: :open
           })}
      end
    end)
  end

  @impl true
  def find_pull(%{id: id}, branch),
    do: call(:find_pull, [id, branch], &{{:ok, &1.repos[id].pulls[branch]}, &1})

  @impl true
  def ci_run(%{id: id}, commit),
    do: call(:ci_run, [id, commit], &{{:ok, &1.repos[id].ci[commit]}, &1})

  @impl true
  def find_user(username) do
    call(:find_user, [username], fn state ->
      id = state.users[username]
      {{:ok, id && %{id: id, username: username}}, state}
    end)
  end

  @impl true
  def upgrade_workflow(%{id: id}, path, text) do
    result = call(:upgrade_workflow, [id, path], &{:ok, &1})
    if result == :ok, do: push(id, "main", %{path => text})
    result
  end
end
