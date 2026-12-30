defmodule Runner.Sandbox do
  @moduledoc "Sends commands and files to this run's sandbox. Everything that comes back is untrusted."

  @enforce_keys [:url]
  defstruct [:url, root: "/home/work"]

  @max_patch 10_000_000

  def new(url, options \\ []) when is_binary(url), do: struct!(%__MODULE__{url: url}, options)
  def repo(%__MODULE__{root: root}), do: root <> "/repo"

  def wait(%__MODULE__{} = sandbox, 0), do: lost(sandbox)

  def wait(%__MODULE__{} = sandbox, tries) do
    case Req.get(sandbox.url <> "/health",
           retry: false,
           connect_options: [timeout: 1_000],
           receive_timeout: 2_000
         ) do
      {:ok, %{status: 200}} ->
        :ok

      _ ->
        Process.sleep(1_000)
        wait(sandbox, tries - 1)
    end
  end

  @doc "Runs a command in the project's folder."
  def command(%__MODULE__{} = sandbox, command, seconds)
      when is_binary(command) and is_integer(seconds) do
    execute(sandbox, "cd #{repo(sandbox)} && { #{command}\n}", seconds)
  end

  defp execute(sandbox, command, seconds) do
    case Req.post(sandbox.url <> "/commands",
           json: %{command: command, seconds: seconds},
           retry: false,
           receive_timeout: seconds * 1000 + 30_000
         ) do
      {:ok, %{status: 200, body: %{"output" => output} = body}}
      when is_binary(output) and byte_size(output) <= 200_000 ->
        {:ok,
         %{
           status: body["status"],
           timed_out: body["timed_out"] == true,
           too_much_output: body["too_much_output"] == true,
           output: String.replace_invalid(output)
         }}

      _ ->
        lost(sandbox)
    end
  end

  defp lost(_sandbox), do: {:error, {:interrupted, "The sandbox could not be reached."}}

  def write(%__MODULE__{} = sandbox, path, data) when is_binary(path) and is_binary(data) do
    case Req.put(sandbox.url <> "/files",
           params: [path: path],
           body: data,
           retry: false,
           receive_timeout: 120_000
         ) do
      {:ok, %{status: 204}} -> :ok
      _ -> lost(sandbox)
    end
  end

  # Git's own folder is kept out of the project's folder, so the agent cannot disturb it by accident.
  defp git(sandbox),
    do:
      "GIT_DIR=#{sandbox.root}/.pumphouse GIT_WORK_TREE=#{repo(sandbox)} git -c user.name=sandbox -c user.email=sandbox@localhost -c core.hooksPath=/dev/null"

  @doc "Copies the project into the sandbox, without its Git history or any credential, and remembers which commit it is."
  def load(%__MODULE__{} = sandbox, archive, commit)
      when is_binary(archive) and is_binary(commit) do
    tar = sandbox.root <> "/project.tar"

    script = """
    set -e
    mkdir -p #{repo(sandbox)}
    tar -xf #{tar} -C #{repo(sandbox)}
    rm #{tar}
    #{git(sandbox)} init -q --template=
    #{git(sandbox)} add -A -f
    #{git(sandbox)} commit -q --allow-empty -m start
    echo #{commit} > #{sandbox.root}/.commit
    """

    with :ok <- write(sandbox, tar, archive), do: expect(sandbox, script)
  end

  @doc "Copies the project into the sandbox for an agent that only reads it."
  def load_read_only(%__MODULE__{} = sandbox, archive) when is_binary(archive) do
    tar = sandbox.root <> "/project.tar"
    repo = repo(sandbox)

    with :ok <- write(sandbox, tar, archive),
         do:
           expect(
             sandbox,
             "set -e\nmkdir -p #{repo}\ntar -xf #{tar} -C #{repo}\nchmod -R a-w #{repo}"
           )
  end

  @doc "Exports the agent's work as a patch, along with the commit that the sandbox says it started from."
  def export(%__MODULE__{} = sandbox) do
    patch = sandbox.root <> "/.patch"

    script = """
    set -e
    #{git(sandbox)} add -A
    { cat #{sandbox.root}/.commit; #{git(sandbox)} diff --cached --binary --full-index --no-renames --no-color --no-ext-diff --no-textconv HEAD; } > #{patch}
    """

    with :ok <- expect(sandbox, script), {:ok, data} <- read(sandbox, patch) do
      case String.split(data, "\n", parts: 2) do
        [commit, patch] -> {:ok, commit, patch}
        _ -> {:refused, "The sandbox did not return a patch."}
      end
    end
  end

  @doc "Makes the pushed commit the new starting point for the next patch."
  def pushed(%__MODULE__{} = sandbox, commit) when is_binary(commit) do
    expect(
      sandbox,
      "set -e\n#{git(sandbox)} commit -q --allow-empty -m pushed\necho #{commit} > #{sandbox.root}/.commit"
    )
  end

  # The agent can break its own sandbox, so a failure here goes back to it and does not end the run.
  defp expect(sandbox, script) do
    case execute(sandbox, script, 300) do
      {:ok, %{status: 0}} -> :ok
      {:ok, %{output: output}} -> {:refused, "The sandbox could not prepare the work:\n#{output}"}
      {:error, reason} -> {:error, reason}
    end
  end

  defp read(sandbox, path) do
    into = fn {:data, data}, {request, response} ->
      response = update_in(response.body, &(&1 <> data))

      if byte_size(response.body) > @max_patch,
        do: {:halt, {request, %{response | status: 413}}},
        else: {:cont, {request, response}}
    end

    case Req.get(sandbox.url <> "/files",
           params: [path: path],
           retry: false,
           into: into,
           receive_timeout: 120_000
         ) do
      {:ok, %{status: 200, body: body}} ->
        {:ok, body}

      {:ok, %{status: 413}} ->
        {:refused,
         "The patch is larger than 10 MB. Leave out generated files, for example with .gitignore."}

      _ ->
        lost(sandbox)
    end
  end
end
