defmodule Runner.RebaseTest do
  @moduledoc "Rebases of real Git branches, with and without an agent."
  use ExUnit.Case, async: true
  import Runner.World

  @branch "changes/0001"
  @lines Enum.map_join(1..20, "\n", &"line #{&1}") <> "\n"

  defp change(text, from, to), do: String.replace(text, from <> "\n", to <> "\n")

  defp log(world, range \\ "main..changes/0001"),
    do: git(world.remote, ["log", "--reverse", "--format=%s", range]) |> String.split("\n")

  defp head(world, branch \\ @branch), do: git(world.remote, ["rev-parse", branch])

  defp contains_main?(world),
    do: git(world.remote, ["merge-base", "main", @branch]) == head(world, "main")

  test "a clean rebase replays each commit with its message and author, and needs no agent" do
    world = start(files: %{"app.py" => @lines})
    commit(world, @branch, %{"changes/0001/intent.md" => "intent\n"}, "Write the intent")
    commit(world, @branch, %{"app.py" => change(@lines, "line 1", "one")}, "Change the start")
    commit(world, "main", %{"app.py" => change(@lines, "line 20", "twenty")}, "Change the end")
    world = next_run(world, stage: :rebase)
    go(world)

    assert %{state: :finished, pushed: pushed, conflicts: nil} = ended(world)
    assert pushed == head(world)
    assert contains_main?(world)
    assert log(world) == ["Write the intent", "Change the start"]
    assert git(world.remote, ["log", "-1", "--format=%an %ae", @branch]) == "t t@example.com"

    assert file(world, "app.py") <> "\n" ==
             @lines |> change("line 1", "one") |> change("line 20", "twenty")

    assert requests(world) == []
  end

  test "a branch that already contains the latest main is left as it is" do
    world = start([])
    head = commit(world, @branch, %{"a" => "1\n"}, "One")
    world = next_run(world, stage: :rebase)
    go(world)
    assert %{state: :finished, pushed: ^head} = ended(world)
    assert head(world) == head
    assert events(world, :pushed) == []
  end

  test "a conflict that a later commit settles needs no agent" do
    world = start(files: %{"app.py" => "a\n"})
    commit(world, @branch, %{"notes" => "n\n"}, "Add notes")
    commit(world, @branch, %{"app.py" => "b\n"}, "Try something")
    commit(world, @branch, %{"app.py" => "a\n", "more" => "m\n"}, "Undo it")
    commit(world, "main", %{"app.py" => "c\n"}, "Change it")
    world = next_run(world, stage: :rebase)
    go(world)
    assert %{state: :finished, conflicts: nil} = ended(world)
    assert file(world, "app.py") == "c"
    assert file(world, "more") == "m"
    assert log(world) == ["Add notes", "Try something"]
    assert git(world.remote, ["log", "-1", "--format=%b", @branch]) =~ "Undo it"
  end

  test "a branch that someone merged main into can still be rebased" do
    world = start(files: %{"app.py" => "a\n"})
    commit(world, @branch, %{"mine" => "1\n"}, "Mine")
    commit(world, "main", %{"theirs" => "1\n"}, "Theirs")
    work = world.root <> "/work"
    git(work, ["fetch", "-q", world.remote, "+refs/heads/*:refs/remotes/origin/*"])
    git(work, ["checkout", "-q", "-B", "work", "origin/#{@branch}"])
    git(work, ["merge", "-q", "--no-ff", "-m", "Merge", "origin/main"])
    git(work, ["push", "-q", world.remote, "HEAD:refs/heads/#{@branch}"])
    commit(world, "main", %{"later" => "1\n"}, "Later")
    world = next_run(world, stage: :rebase)
    go(world)
    assert %{state: :finished, conflicts: nil} = ended(world)
    assert contains_main?(world)
    assert git(world.remote, ["rev-list", "--min-parents=2", @branch]) == ""

    assert Enum.sort(pushed(world)) ==
             Enum.sort(~w(README.md app.py changes/0002/intent.md later mine theirs))
  end

  test "a rebase with conflicts pushes nothing and says so" do
    world = conflict()
    head = head(world)
    world = next_run(world, stage: :rebase)
    go(world)
    assert %{state: :finished, conflicts: true, pushed: nil} = ended(world)
    assert head(world) == head
  end

  test "a push that the runner has not seen is never overwritten" do
    world = start([])
    commit(world, @branch, %{"a" => "1\n"}, "One")
    commit(world, "main", %{"b" => "1\n"}, "Two")
    world = next_run(world, stage: :rebase)

    {:ok, git} =
      Runner.Git.clone(world.root <> "/clone.git", world.remote, world.run, fn -> {:ok, "t"} end)

    {:ok, git, commit} = Runner.Git.rebase(git)
    theirs = commit(world, @branch, %{"c" => "1\n"}, "Theirs")
    assert {:error, {:interrupted, "GitHub refused the push" <> _}} = Runner.Git.push(git, commit)
    assert head(world) == theirs

    # The runner also stops if the branch moved before it made its clone.
    go(world)
    assert %{state: :interrupted, error: "The branch moved" <> _} = ended(world)
    assert head(world) == theirs
  end

  defp conflict(files \\ %{}) do
    world = start(files: Map.merge(%{"app.py" => "start\n", "gone.py" => "old\n"}, files))
    commit(world, @branch, %{"app.py" => "ours\n", "new.py" => "1\n"}, "Our work")
    commit(world, @branch, %{"gone.py" => "edited\n"}, "Edit a file")
    commit(world, "main", %{"app.py" => "theirs\n", "gone.py" => nil}, "Their work")
    world
  end

  defp resolve(world, script) do
    Agent.update(world.gemini, &%{&1 | script: script})
    world = next_run(world, stage: :conflicts)
    go(world)
    world
  end

  test "an agent sees both sides of a conflict, and its work goes on top of the latest main" do
    world = conflict()

    world =
      resolve(world, [
        command("cat app.py gone.py new.py"),
        command("printf 'both\\n' > app.py; rm gone.py"),
        finish()
      ])

    assert %{state: :finished} = ended(world)
    assert [shown | _] = events(world, :output)

    assert shown ==
             "Exit status 0\n<<<<<<< main\ntheirs\n=======\nours\n>>>>>>> change\nedited\n1\n"

    assert contains_main?(world)
    assert file(world, "app.py") == "both"
    refute "gone.py" in pushed(world)
    assert "new.py" in pushed(world)

    message = git(world.remote, ["log", "-1", "--format=%B", @branch])
    assert message =~ "Do the work\n\nOur work\n\nEdit a file"

    [%{"input" => [%{"content" => [%{"text" => opening}]}]} | _] = requests(world)
    assert opening =~ "- app.py\n- gone.py\n"
    assert opening =~ "CONFLICT (modify/delete): gone.py deleted in main"
  end

  test "conflicts cannot be left in place, and no other file can be changed" do
    world = conflict()

    world =
      resolve(world, [
        finish(),
        command("echo both > app.py; echo x > other.py"),
        finish(),
        command("rm other.py"),
        finish()
      ])

    assert [markers, other] = events(world, :refused)
    assert markers =~ "still have conflict markers: app.py"
    assert other =~ ~s("other.py": only the files that have conflicts)
    assert %{state: :finished} = ended(world)
    # The agent left the file that main had deleted, which keeps it.
    assert file(world, "gone.py") == "edited"
  end

  test "a repo's own attributes cannot hide a conflict" do
    world =
      conflict(%{".gitattributes" => "* merge=union conflict-marker-size=20\n"})
      |> resolve([finish(), call("give_up", %{reason: "Which one is right?"})])

    assert [markers] = events(world, :refused)
    assert markers =~ "app.py"

    assert %{state: :failed, error: "The agent could not resolve the conflicts: Which one" <> _} =
             ended(world)

    refute contains_main?(world)
  end

  test "a binary file with a conflict starts as main's version, and leaving it keeps that" do
    world = start(files: %{"logo.png" => <<0, 1>>})
    commit(world, @branch, %{"logo.png" => <<0, 2>>}, "Ours")
    commit(world, "main", %{"logo.png" => <<0, 3>>}, "Theirs")
    world = resolve(world, [finish()])
    assert %{state: :finished, pushed: pushed} = ended(world)
    assert pushed == head(world)
    assert contains_main?(world) and pushed != head(world, "main")
    assert file(world, "logo.png") == <<0, 3>>
  end

  test "a conflict that is gone by the time an agent starts is not worked on" do
    world = conflict()
    commit(world, "main", %{"app.py" => "start\n", "gone.py" => "old\n"}, "Take it back")
    world = resolve(world, [text("never")])
    assert %{state: :finished} = ended(world)
    assert requests(world) == []
    assert file(world, "app.py") == "ours"
  end
end
