defmodule Runner.Rebase do
  @moduledoc "Moves a change's commits onto the latest `main` inside the runner's clone."
  alias Runner.Git

  @doc """
  Replays the branch's commits on the latest `main` in the clone, and pushes nothing. If a
  commit conflicts, it and the ones after it are merged as one, because later commits often
  settle the conflict. What still conflicts becomes a commit for the sandbox to start from.
  """
  def run(%Git{head: head} = git) when is_binary(head) do
    with {:ok, main} <- Git.run(git, ["rev-parse", "--verify", "refs/remotes/origin/main"]),
         main = String.trim(main),
         {:ok, fork} <- Git.run(git, ["merge-base", main, head]),
         {:ok, commits} <-
           Git.run(git, ["rev-list", "--reverse", "--topo-order", "--parents", "#{main}..#{head}"]) do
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
    {:ok, _} = Git.run(git, ["update-ref", "refs/tags/main", onto])
    {:ok, _} = Git.run(git, ["update-ref", "refs/tags/change", git.head])

    case merge(git, parent, "main", "change") do
      {:clean, tree} ->
        {:ok, git, new_commit(git, tree, onto, Enum.join(messages, "\n\n"))}

      {:conflicts, tree, paths, notes} ->
        marked = Git.write_commit(git, tree, onto, "Conflicts")

        {:conflicts,
         %{git | base: marked, parent: onto, conflicts: paths, notes: notes, messages: messages}}
    end
  end

  defp merge(git, base, ours, theirs) do
    arguments = ["merge-tree", "--write-tree", "-z", "--name-only", "--merge-base=#{base}"]

    case Git.execute(git, arguments ++ [ours, theirs]) do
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
    {:ok, message} = Git.run(git, ["log", "-1", "--format=%B", commit])
    String.trim(message)
  end

  defp author(git, commit) do
    {:ok, author} = Git.run(git, ["log", "-1", "--format=%an%x00%ae%x00%aI", commit])

    case author |> String.trim() |> String.split(<<0>>) do
      [name, email, date] when name != "" and email != "" ->
        [{"GIT_AUTHOR_NAME", name}, {"GIT_AUTHOR_EMAIL", email}, {"GIT_AUTHOR_DATE", date}]

      _incomplete ->
        []
    end
  end

  # A commit that would change nothing is left out.
  defp new_commit(git, tree, parent, message, author \\ []) do
    {:ok, same} = Git.run(git, ["rev-parse", parent <> "^{tree}"])

    if String.trim(same) == tree,
      do: parent,
      else: Git.write_commit(git, tree, parent, message, author)
  end
end
