defmodule Runner.Review do
  @moduledoc """
  Collects everything that a reviewing agent is given. The run's title, instructions, and history
  are left out, and so is `build.md`, because the review has to judge the code on its own.
  """
  alias Protocol.Run
  alias Runner.Git

  @max_diff 400_000

  @doc "Returns the agent's opening message and the project's files."
  def inputs(%Git{head: head} = git, %Run{change: change}) when is_binary(head) do
    folder = "changes/#{change}"

    opening = """
    What the change is for, from its approved intent:
    <intent>
    #{file(git, "#{head}:#{folder}/intent.md")}
    </intent>

    How the project should behave with it, from its approved spec:
    <spec>
    #{file(git, "#{head}:#{folder}/spec.md")}
    </spec>

    The project's conventions, from AGENTS.md on main:
    <conventions>
    #{file(git, "refs/remotes/origin/main:AGENTS.md")}
    </conventions>

    What the change does, compared with the commit of main that it starts from:
    <diff>
    #{diff(git, folder)}
    </diff>
    """

    {opening, Git.archive(git, ["#{folder}/build.md"])}
  end

  defp file(git, name) do
    case Git.run(git, ["show", "--no-textconv", name]) do
      {:ok, text} -> text |> String.replace_invalid() |> String.trim()
      {:error, _missing} -> "There is none."
    end
  end

  defp diff(git, folder) do
    range = ["refs/remotes/origin/main...#{git.head}", "--", ".", ":(exclude)#{folder}"]
    options = ["diff", "--no-color", "--no-ext-diff", "--no-textconv"]
    {:ok, diff} = Git.run(git, options ++ range)

    if byte_size(diff) <= @max_diff do
      diff |> String.replace_invalid() |> String.trim()
    else
      {:ok, names} = Git.run(git, options ++ ["--name-status"] ++ range)
      start = diff |> binary_part(0, @max_diff) |> String.replace_invalid("")

      """
      #{start}
      [The diff is too long to show in full. These are all the files that it covers. Read the rest in the project.]
      #{names |> String.replace_invalid() |> String.slice(0, @max_diff)}
      """
    end
  end
end
