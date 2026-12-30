defmodule Runner.Patch do
  @moduledoc """
  Decides whether work from a sandbox may be committed. The patch's text is checked first, and
  then every path in the Git tree that it produces, so a trick in the text cannot get past.
  """
  alias Protocol.Run

  @max_patch 10_000_000
  @max_files 2_000
  @regular ["100644", "100755"]
  @link "120000"
  @none "000000"

  def check_text(claimed_base, base, patch)
      when is_binary(claimed_base) and is_binary(base) and is_binary(patch) do
    cond do
      claimed_base != base ->
        {:refused, "The patch does not start from the expected commit."}

      byte_size(patch) > @max_patch ->
        {:refused, "The patch is too large."}

      patch == "" ->
        :ok

      # A bundle would bring in Git objects made in the sandbox.
      not String.starts_with?(patch, "diff --git ") ->
        {:refused, "Only patches are accepted, and this is not one."}

      true ->
        :ok
    end
  end

  @doc """
  Checks the output of `git diff-tree -r -z --raw`. A run that resolves conflicts may change
  only the files that have them. `read_blob` returns the content of a blob by its ID.
  """
  def check_tree(changes, %Run{} = run, conflicts, read_blob)
      when is_binary(changes) and is_list(conflicts) and is_function(read_blob, 1) do
    entries = changes |> String.split(<<0>>, trim: true) |> Enum.chunk_every(2)

    if length(entries) > @max_files do
      {:refused, "The patch changes more than #{@max_files} files."}
    else
      Enum.find_value(entries, :ok, fn [":" <> details, path] ->
        [_old_mode, mode, _old_id, id, _status] = String.split(details, " ")

        case check_path(path, run, conflicts) || check_mode(mode, path, id, read_blob) do
          nil -> nil
          reason -> {:refused, "#{inspect(path)}: #{reason}"}
        end
      end)
    end
  end

  defp check_path(path, run, conflicts) do
    parts = path |> String.downcase() |> String.split("/")

    cond do
      not String.valid?(path) or Regex.match?(~r/\p{C}/u, path) ->
        "the name has characters that cannot be shown."

      Enum.any?(parts, &(&1 in [".git", ".", "..", ""] or String.starts_with?(&1, "git~"))) ->
        "Git's own files cannot be changed."

      List.last(parts) == ".gitmodules" ->
        "submodules are not allowed."

      match?([".github", "workflows" | _], parts) or parts == [".github"] ->
        "workflow files cannot be changed."

      not allowed?(path, parts, run, conflicts) ->
        not_allowed(run)

      true ->
        nil
    end
  end

  # Before the build plan is approved, only the stage files up to the current stage can change.
  defp allowed?(path, parts, %Run{stage: stage, change: change}, conflicts) do
    files = Enum.map([:intent, :spec, :build], &"changes/#{change}/#{&1}.md")

    case stage do
      :intent -> path in Enum.take(files, 1)
      :spec -> path in Enum.take(files, 2)
      :build -> path in files
      :code -> hd(parts) != "changes" or path in files
      :conflicts -> path in conflicts
    end
  end

  defp not_allowed(%Run{stage: :conflicts}),
    do: "only the files that have conflicts can be edited."

  defp not_allowed(%Run{stage: :code, change: change}),
    do: "only this change's own stage files in changes/#{change}/ can be edited there."

  defp not_allowed(%Run{stage: stage}),
    do:
      "during the #{stage} stage, only this change's stage files up to #{stage}.md can be edited."

  defp check_mode(@none, _path, _id, _read_blob), do: nil
  defp check_mode(mode, _path, _id, _read_blob) when mode in @regular, do: nil

  defp check_mode(@link, path, id, read_blob) do
    target = read_blob.(id)
    if inside?(Path.dirname(path), target), do: nil, else: "the link points outside the repo."
  end

  defp check_mode(_submodule, _path, _id, _read_blob), do: "submodules are not allowed."

  # The target is followed by name only. Every step has to stay inside the repo.
  defp inside?(folder, target) do
    start = if folder == ".", do: 0, else: length(String.split(folder, "/"))

    cond do
      target == "" or not String.valid?(target) or String.contains?(target, [<<0>>, "\\"]) or
          String.starts_with?(target, "/") ->
        false

      true ->
        parts = String.split(target, "/", trim: true)

        depth =
          Enum.reduce_while(parts, start, fn
            "..", 0 -> {:halt, :outside}
            "..", depth -> {:cont, depth - 1}
            ".", depth -> {:cont, depth}
            _name, depth -> {:cont, depth + 1}
          end)

        depth != :outside and not Enum.any?(parts, &(String.downcase(&1) == ".git"))
    end
  end
end
