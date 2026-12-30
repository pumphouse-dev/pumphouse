defmodule Runner.Git do
  @moduledoc """
  The runner's own clean clone. It is bare, so files from the repo are never written to disk as
  files, and nothing in the repo can act as Git configuration, attributes, or a hook.
  """
  alias Runner.Patch

  # `base` is what the sandbox starts from, and `head` is the last commit that the runner has
  # seen on the branch. New work goes on top of `parent`, which differs from `base` only while
  # conflicts are being resolved.
  @enforce_keys [:path, :url, :base, :parent, :head, :branch, :token]
  defstruct @enforce_keys ++ [conflicts: [], notes: [], messages: []]

  @settings [
    {"core.hooksPath", "/dev/null"},
    {"core.attributesFile", "/dev/null"},
    {"core.fsmonitor", "false"},
    {"core.protectHFS", "true"},
    {"core.protectNTFS", "true"},
    {"transfer.fsckObjects", "true"},
    {"fetch.fsckObjects", "true"},
    {"receive.fsckObjects", "true"},
    {"gc.auto", "0"},
    {"protocol.allow", "never"},
    {"protocol.https.allow", "always"},
    {"protocol.file.allow", "always"},
    {"submodule.recurse", "false"}
  ]

  def clone(path, url, %Protocol.Run{base: base, branch: branch}, token)
      when is_binary(path) and is_function(token, 0) do
    git = %__MODULE__{
      path: path,
      url: url,
      base: base,
      parent: base,
      head: nil,
      branch: branch,
      token: token
    }

    File.rm_rf!(path)
    File.mkdir_p!(path)

    with {:ok, _} <- run(git, ["init", "-q", "--bare", "--template="]),
         :ok <- File.mkdir_p(Path.join(path, "info")),
         # These override a repo's own attributes, which could leave files out of an archive or
         # change how conflicts are marked.
         :ok <-
           File.write(
             Path.join(path, "info/attributes"),
             "* -export-ignore -export-subst !merge !conflict-marker-size\n"
           ),
         {:ok, _} <-
           run_signed_in(
             git,
             ["fetch", "-q", "--no-tags", url, "+refs/heads/*:refs/remotes/origin/*"]
           ),
         {:ok, _} <- run(git, ["cat-file", "-e", base <> "^{commit}"]) do
      case run(git, ["rev-parse", "--verify", "-q", "refs/remotes/origin/#{branch}"]) do
        {:ok, head} ->
          if String.trim(head) == base, do: {:ok, %{git | head: base}}, else: moved()

        {:error, _none} ->
          {:ok, git}
      end
    else
      {:error, {_kind, _reason} = reason} ->
        {:error, reason}

      {:error, _output} ->
        {:error, {:interrupted, "The project could not be copied from GitHub."}}
    end
  end

  defp moved, do: {:error, {:interrupted, "The branch moved while the run was starting."}}

  def archive(%__MODULE__{} = git) do
    {:ok, archive} = run(git, ["archive", "--format=tar", git.base])
    archive
  end

  @doc """
  Replays the branch's commits on the latest `main` in the clone, and pushes nothing. If a
  commit conflicts, it and the ones after it are merged as one, because later commits often
  settle the conflict. What still conflicts becomes a commit for the sandbox to start from.
  """
  def rebase(%__MODULE__{head: head} = git) when is_binary(head) do
    with {:ok, main} <- run(git, ["rev-parse", "--verify", "refs/remotes/origin/main"]),
         main = String.trim(main),
         {:ok, fork} <- run(git, ["merge-base", main, head]),
         {:ok, commits} <-
           run(git, ["rev-list", "--reverse", "--topo-order", "--parents", "#{main}..#{head}"]) do
      fork = String.trim(fork)
      commits = commits |> String.split("\n", trim: true) |> Enum.map(&String.split/1)

      cond do
        fork == main -> {:ok, git, head}
        Enum.all?(commits, &(length(&1) == 2)) -> replay(git, commits, main)
        true -> combine(git, Enum.map(commits, &hd/1), fork, main)
      end
    else
      {:error, _output} ->
        {:error, {:failed, "The branch has no history in common with main."}}
    end
  end

  defp replay(git, [], onto), do: {:ok, git, onto}

  defp replay(git, [[commit, parent] | rest] = commits, onto) do
    case merge(git, parent, onto, commit) do
      {:clean, tree} ->
        message = message(git, commit)
        replay(git, rest, new_commit(git, tree, onto, message, author(git, commit)))

      {:conflicts, _tree, _paths, _notes} ->
        combine(git, Enum.map(commits, &hd/1), parent, onto)
    end
  end

  # The tags give the conflict markers names that an agent understands.
  defp combine(git, commits, parent, onto) do
    messages = Enum.map(commits, &message(git, &1))
    {:ok, _} = run(git, ["update-ref", "refs/tags/main", onto])
    {:ok, _} = run(git, ["update-ref", "refs/tags/change", git.head])

    case merge(git, parent, "main", "change") do
      {:clean, tree} ->
        {:ok, git, new_commit(git, tree, onto, Enum.join(messages, "\n\n"))}

      {:conflicts, tree, paths, notes} ->
        marked = write_commit(git, tree, onto, "Conflicts")

        {:conflicts,
         %{git | base: marked, parent: onto, conflicts: paths, notes: notes, messages: messages}}
    end
  end

  defp merge(git, base, ours, theirs) do
    arguments = ["merge-tree", "--write-tree", "-z", "--name-only", "--merge-base=#{base}"]

    case execute(git, arguments ++ [ours, theirs]) do
      {output, 0} ->
        {:clean, output |> String.split(<<0>>) |> hd()}

      {output, 1} ->
        [names, details] = String.split(output, <<0, 0>>, parts: 2)
        [tree | paths] = String.split(names, <<0>>)
        notes = for note <- String.split(details, <<0>>), note =~ ~r/\ACONFLICT .*: /, do: note
        {:conflicts, tree, paths, Enum.map(notes, &String.trim/1)}
    end
  end

  defp message(git, commit) do
    {:ok, message} = run(git, ["log", "-1", "--format=%B", commit])
    String.trim(message)
  end

  defp author(git, commit) do
    {:ok, author} = run(git, ["log", "-1", "--format=%an%x00%ae%x00%aI", commit])

    case author |> String.trim() |> String.split(<<0>>) do
      [name, email, date] when name != "" and email != "" ->
        [{"GIT_AUTHOR_NAME", name}, {"GIT_AUTHOR_EMAIL", email}, {"GIT_AUTHOR_DATE", date}]

      _incomplete ->
        []
    end
  end

  # A commit that would change nothing is left out.
  defp new_commit(git, tree, parent, message, author \\ []) do
    {:ok, same} = run(git, ["rev-parse", parent <> "^{tree}"])

    if String.trim(same) == tree,
      do: parent,
      else: write_commit(git, tree, parent, message, author)
  end

  defp write_commit(git, tree, parent, message, author \\ []) do
    file = Path.join(git.path, "message")
    File.write!(file, message)
    {:ok, commit} = run(git, ["commit-tree", tree, "-p", parent, "-F", file], author)
    String.trim(commit)
  end

  @doc "Turns a patch into a commit, but only if every change in the result is allowed."
  def commit(%__MODULE__{base: base} = git, %Protocol.Run{} = run, claimed_base, patch, message) do
    index = [{"GIT_INDEX_FILE", Path.join(git.path, "patch-index")}]
    file = Path.join(git.path, "patch")
    File.rm(Path.join(git.path, "patch-index"))

    with :ok <- Patch.check_text(claimed_base, base, patch),
         :ok <- File.write(file, patch),
         {:ok, _} <- run(git, ["read-tree", base], index),
         {:ok, _} <- apply_patch(git, file, patch, index),
         {:ok, tree} <- run(git, ["write-tree"], index),
         tree = String.trim(tree),
         {:ok, changes} <-
           run(git, ["diff-tree", "-r", "-z", "--raw", "--no-renames", "--no-abbrev", base, tree]),
         :ok <- Patch.check_tree(changes, run, git.conflicts, &read_blob(git, &1)),
         :ok <- resolved(git, tree) do
      if changes == "" and git.parent == base,
        do: :unchanged,
        else:
          {:ok, write_commit(git, tree, git.parent, Enum.join([message | git.messages], "\n\n"))}
    else
      {:refused, reason} -> {:refused, reason}
      {:error, output} when is_binary(output) -> {:refused, "Git refused the patch: #{output}"}
    end
  end

  defp resolved(git, tree) do
    marked =
      Enum.filter(git.conflicts, fn path ->
        case run(git, ["show", "--no-textconv", "#{tree}:#{path}"]) do
          {:ok, text} -> text =~ ~r/^(<{7} main|>{7} change)/m
          {:error, _deleted} -> false
        end
      end)

    if marked == [],
      do: :ok,
      else: {:refused, "These files still have conflict markers: #{Enum.join(marked, ", ")}"}
  end

  defp apply_patch(_git, _file, "", _index), do: {:ok, ""}

  # The patch is applied to an index only, so a link or a path in it cannot lead anywhere on this machine.
  defp apply_patch(git, file, _patch, index),
    do: run(git, ["apply", "--cached", "--whitespace=nowarn", file], index)

  defp read_blob(git, id) do
    {:ok, data} = run(git, ["cat-file", "blob", id])
    data
  end

  @doc "Pushes only to the change's own branch, and only if nobody else has moved it."
  def push(%__MODULE__{branch: branch} = git, commit) when is_binary(commit) do
    case run_signed_in(git, [
           "push",
           "-q",
           "--force-with-lease=refs/heads/#{branch}:#{git.head}",
           git.url,
           "#{commit}:refs/heads/#{branch}"
         ]) do
      {:ok, _} ->
        pushed = %{git | base: commit, parent: commit, head: commit}
        {:ok, %{pushed | conflicts: [], notes: [], messages: []}}

      {:error, {kind, reason}} ->
        {:error, {kind, reason}}

      {:error, output} ->
        {:error, {:interrupted, "GitHub refused the push: #{output}"}}
    end
  end

  # The token goes through the environment, so it is not in the arguments, the output, or a file.
  defp run_signed_in(git, arguments) do
    with {:ok, token} <- git.token.() do
      header = "Authorization: Basic " <> Base.encode64("x-access-token:" <> token)

      settings =
        if String.starts_with?(git.url, "https://"),
          do: [{"http.https://github.com/.extraheader", header}],
          else: []

      case run(git, arguments, [], settings) do
        {:error, output} -> {:error, String.replace(output, token, "[token]")}
        ok -> ok
      end
    end
  end

  defp run(git, arguments, extra \\ [], settings \\ []) do
    case execute(git, arguments, extra, settings) do
      {output, 0} ->
        {:ok, output}

      {output, _status} ->
        {:error, output |> String.replace_invalid() |> String.trim() |> String.slice(0, 2_000)}
    end
  end

  defp execute(git, arguments, extra \\ [], settings \\ []) do
    settings = @settings ++ settings

    configuration =
      for {{key, value}, n} <- Enum.with_index(settings),
          pair <- [{"GIT_CONFIG_KEY_#{n}", key}, {"GIT_CONFIG_VALUE_#{n}", value}],
          do: pair

    environment =
      [
        {"HOME", git.path},
        {"GIT_CONFIG_NOSYSTEM", "1"},
        {"GIT_CONFIG_GLOBAL", "/dev/null"},
        {"GIT_CONFIG_COUNT", Integer.to_string(length(settings))},
        {"GIT_TERMINAL_PROMPT", "0"},
        {"GIT_ATTR_NOSYSTEM", "1"},
        {"GIT_AUTHOR_NAME", "Pumphouse"},
        {"GIT_AUTHOR_EMAIL", "pumphouse-dev[bot]@users.noreply.github.com"},
        {"GIT_COMMITTER_NAME", "Pumphouse"},
        {"GIT_COMMITTER_EMAIL", "pumphouse-dev[bot]@users.noreply.github.com"}
      ] ++ configuration ++ extra

    System.cmd("git", ["--git-dir=" <> git.path | arguments],
      # What a caller adds replaces the usual value of the same name.
      env: Map.new(environment),
      stderr_to_stdout: hd(arguments) not in ["archive", "cat-file", "merge-tree"]
    )
  end
end
