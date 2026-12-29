defmodule Runner.Git do
  @moduledoc """
  The runner's own clean clone. It is bare, so files from the repo are never written to disk as
  files, and nothing in the repo can act as Git configuration, attributes, or a hook.
  """
  alias Runner.Patch

  @enforce_keys [:path, :url, :base, :branch, :branch_exists, :token]
  defstruct @enforce_keys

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
      branch: branch,
      branch_exists: false,
      token: token
    }

    File.rm_rf!(path)
    File.mkdir_p!(path)

    with {:ok, _} <- run(git, ["init", "-q", "--bare", "--template="]),
         :ok <- File.mkdir_p(Path.join(path, "info")),
         # These override a repo's own attributes, which could leave files out of an archive.
         :ok <- File.write(Path.join(path, "info/attributes"), "* -export-ignore -export-subst\n"),
         {:ok, _} <-
           run_signed_in(git, ["fetch", "-q", url, "+refs/heads/*:refs/remotes/origin/*"]),
         {:ok, _} <- run(git, ["cat-file", "-e", base <> "^{commit}"]) do
      case run(git, ["rev-parse", "--verify", "-q", "refs/remotes/origin/#{branch}"]) do
        {:ok, head} ->
          if String.trim(head) == base, do: {:ok, %{git | branch_exists: true}}, else: moved()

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

  @doc "Turns a patch into a commit on top of the base, but only if every change in the result is allowed."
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
         :ok <- Patch.check_tree(changes, run, &read_blob(git, &1)) do
      if changes == "" do
        :unchanged
      else
        {:ok, commit} = run(git, ["commit-tree", tree, "-p", base, "-m", message])
        {:ok, String.trim(commit)}
      end
    else
      {:refused, reason} -> {:refused, reason}
      {:error, output} when is_binary(output) -> {:refused, "Git refused the patch: #{output}"}
    end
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
    expected = if git.branch_exists, do: git.base, else: ""

    case run_signed_in(git, [
           "push",
           "-q",
           "--force-with-lease=refs/heads/#{branch}:#{expected}",
           git.url,
           "#{commit}:refs/heads/#{branch}"
         ]) do
      {:ok, _} -> {:ok, %{git | base: commit, branch_exists: true}}
      {:error, {kind, reason}} -> {:error, {kind, reason}}
      {:error, output} -> {:error, {:interrupted, "GitHub refused the push: #{output}"}}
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

    case System.cmd("git", ["--git-dir=" <> git.path | arguments],
           env: environment,
           stderr_to_stdout: hd(arguments) not in ["archive", "cat-file"]
         ) do
      {output, 0} ->
        {:ok, output}

      {output, _status} ->
        {:error, output |> String.replace_invalid() |> String.trim() |> String.slice(0, 2_000)}
    end
  end
end
