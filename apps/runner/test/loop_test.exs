defmodule Runner.LoopTest do
  use ExUnit.Case, async: true
  import Runner.World

  @contract "setup: 'true'\nlint: 'true'\ntest: test -f app.py\nbuild: 'true'\nhealth: /\n"

  test "an agent writes the intent, and it is pushed to the change's branch" do
    world =
      start(
        script: [
          text("On it.") ++
            command("mkdir -p changes/0001 && echo '# Intent' > changes/0001/intent.md"),
          finish()
        ]
      )

    go(world)
    assert %{state: :finished, pushed: commit} = ended(world)
    assert "changes/0001/intent.md" in pushed(world)
    assert git(world.remote, ["rev-parse", "changes/0001"]) == commit
    assert events(world, :message) == ["On it."]

    assert [%{input_tokens: 100, cached_tokens: 10, output_tokens: 25} | _] =
             for(u <- updates(world), c <- u.costs, do: c)

    [first, second | _] = requests(world)

    assert %{"store" => false, "model" => "gemini-3.8-flash", "system_instruction" => system} =
             first

    assert system =~ "changes/0001/intent.md"
    assert Enum.map(first["tools"], & &1["type"]) |> Enum.uniq() == ["function"]

    assert Enum.map(second["input"], & &1["type"]) == [
             "user_input",
             "model_output",
             "function_call",
             "function_result"
           ]
  end

  test "code cannot be edited before the build plan is approved, and the agent can recover" do
    script = [
      command(
        "mkdir -p changes/0001 && echo x > changes/0001/build.md && echo 'print()' > app.py"
      ),
      finish(),
      command("rm app.py"),
      finish()
    ]

    world = start(stage: :build, script: script)
    go(world)
    assert [refusal] = events(world, :refused)
    assert refusal =~ "app.py"
    assert %{state: :finished} = ended(world)
    refute "app.py" in pushed(world)
  end

  test "an earlier stage file can be edited, but a later one cannot" do
    files = %{"changes/0001/intent.md" => "one\n"}
    edit = &command("echo two > changes/0001/#{&1}.md; echo x > changes/0001/spec.md")
    world = start(stage: :spec, files: files, script: [edit.("intent"), finish()])
    go(world)
    assert %{state: :finished} = ended(world)

    world =
      start(
        stage: :spec,
        files: files,
        script: [edit.("build"), finish(), text("a"), text("b"), text("c"), text("d")]
      )

    go(world)
    assert [refusal] = events(world, :refused)
    assert refusal =~ "build.md"
    assert pushed(world) == nil
    assert %{state: :failed} = ended(world)
  end

  test "the code stage ends only when the project's own commands pass" do
    world =
      start(
        stage: :code,
        files: %{"pumphouse.yaml" => @contract},
        script: [
          command("echo x > notes"),
          finish(),
          command("echo 'print()' > app.py"),
          finish()
        ]
      )

    go(world)
    assert [refusal] = events(world, :refused)
    assert refusal =~ "The test command failed"
    assert "app.py" in pushed(world)
    assert %{state: :finished} = ended(world)
  end

  test "work pushed along the way survives, and later work builds on it" do
    script = [
      command("echo one > app.py"),
      call("push_work", %{summary: "First half"}),
      command("echo two >> app.py; echo more > other.py"),
      finish()
    ]

    world = start(stage: :code, files: %{"pumphouse.yaml" => @contract}, script: script)
    go(world)
    assert %{state: :finished} = ended(world)
    assert Enum.count(updates(world), & &1.pushed) == 2
    assert git(world.remote, ["show", "changes/0001:app.py"]) == "one\ntwo"

    assert git(world.remote, ["log", "--format=%s", "main..changes/0001"]) ==
             "Do the work\nFirst half"
  end

  test "no model call is made once the budget is spent" do
    world = start(script: [text("never")])

    Agent.update(world.app, fn state ->
      %{state | runs: [world.run, %{world.run | budget_left: false}]}
    end)

    go(world)
    assert requests(world) == []
    assert %{state: :over_budget} = ended(world)
  end

  test "a run that the app has ended stops without another model call" do
    world = start(script: [text("never")])

    Agent.update(world.app, fn state ->
      %{state | runs: [world.run, %{world.run | active: false}]}
    end)

    go(world)
    assert requests(world) == []
  end

  test "a short rate limit is waited out, and a long one interrupts the run" do
    world =
      start(
        script: [
          429,
          503,
          command("mkdir -p changes/0001 && echo x > changes/0001/intent.md"),
          finish()
        ]
      )

    go(world)
    assert %{state: :finished} = ended(world)

    world = start(script: [429])
    go(world)
    assert %{state: :interrupted, error: "Gemini answered 429" <> _} = ended(world)
    assert length(requests(world)) > 5
  end

  test "missing credit ends the run at once" do
    world = start(script: [402])
    go(world)
    assert %{state: :failed, error: "Gemini has no prepaid credit" <> _} = ended(world)
    assert length(requests(world)) == 1
  end

  test "a short app outage is waited out" do
    world =
      start(
        script: [command("mkdir -p changes/0001 && echo x > changes/0001/intent.md"), finish()]
      )

    Agent.update(world.app, &%{&1 | down: 4})
    go(world)
    assert %{state: :finished} = ended(world)
  end

  test "a long app outage interrupts the run, and nothing more is asked of the model" do
    write = command("mkdir -p changes/0001 && echo x > changes/0001/intent.md")
    world = start(script: [write, finish()])
    Agent.update(world.app, &%{&1 | outage: :after_first_cost})
    go(world)
    assert %{state: :interrupted, error: "The app could not be reached" <> _} = ended(world)
    assert length(requests(world)) == 1
    assert pushed(world) == nil
  end

  test "instructions that arrive during a run join the conversation in order" do
    later =
      &%{
        world_run(&1)
        | instructions:
            world_run(&1).instructions ++
              [
                %Protocol.Instruction{id: 2, author: "sam", text: "Shorter"},
                %Protocol.Instruction{id: 3, author: "jo", text: "In blue"}
              ]
      }

    world =
      start(
        script: [
          command("true"),
          command("mkdir -p changes/0001 && echo x > changes/0001/intent.md"),
          finish()
        ]
      )

    Agent.update(world.app, fn state -> %{state | runs: [world.run, world.run, later.(world)]} end)

    go(world)
    last = List.last(requests(world))

    texts =
      for %{"type" => "user_input", "content" => [%{"text" => text}]} <- last["input"], do: text

    assert [_opening, "Instruction from sam:\nShorter", "Instruction from jo:\nIn blue"] = texts
  end

  defp world_run(world), do: world.run

  test "an agent that never finishes is ended" do
    world = start(script: [text("a"), text("b"), text("c"), text("d")])
    go(world)
    assert %{state: :failed} = ended(world)
  end

  test "a push that would overwrite someone else's commit is refused" do
    world =
      start(
        stage: :code,
        files: %{"pumphouse.yaml" => @contract},
        script: [command("echo x > app.py"), finish()]
      )

    work = world.root <> "/work"

    # Someone else pushes to the branch after the runner has made its clone.
    {:ok, git} =
      Runner.Git.clone(world.root <> "/clone.git", world.remote, world.run, fn -> {:ok, "t"} end)

    git(work, ["commit", "-q", "--allow-empty", "-m", "theirs"])
    git(work, ["push", "-q", world.remote, "HEAD:changes/0001"])
    theirs = git(world.remote, ["rev-parse", "changes/0001"])

    {:ok, commit} =
      Runner.Git.commit(
        git,
        world.run |> Map.replace!(:stage, :code),
        git.base,
        patch("mine", "x"),
        "mine"
      )

    assert {:error, {:interrupted, "GitHub refused the push" <> _}} = Runner.Git.push(git, commit)
    assert git(world.remote, ["rev-parse", "changes/0001"]) == theirs
    go(world)
    assert %{state: :interrupted, error: "The branch moved" <> _} = ended(world)
  end

  defp patch(name, text),
    do:
      "diff --git a/#{name} b/#{name}\nnew file mode 100644\n--- /dev/null\n+++ b/#{name}\n@@ -0,0 +1 @@\n+#{text}\n"
end
