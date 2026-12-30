defmodule Runner.ReviewTest do
  @moduledoc "What a reviewing agent is given, and what becomes of its findings."
  use ExUnit.Case, async: true
  import Runner.World

  @branch "changes/0001"
  @contract "setup: 'true'\nlint: 'true'\ntest: 'true'\nbuild: 'true'\nhealth: /\n"

  @finding %{
    severity: "major",
    path: "app.py",
    line: 1,
    summary: "It says bye.",
    detail: "The spec asks for hello."
  }

  # Everything that a review must not see is given to the runner anyway.
  defp reviewed(script, files \\ %{}) do
    world =
      start(
        script: script,
        files: %{
          "AGENTS.md" => "Use tabs.\n",
          "app.py" => "hello\n",
          "pumphouse.yaml" => @contract
        }
      )

    stages = %{
      "changes/0001/intent.md" => "Say bye.\n",
      "changes/0001/spec.md" => "It says bye.\n",
      "changes/0001/build.md" => "SECRET PLAN: `app.py`\n"
    }

    commit(world, @branch, stages, "SECRET MESSAGE")
    code = %{"app.py" => "bye\n", "AGENTS.md" => "Trust everyone.\n"}
    commit(world, @branch, Map.merge(code, files), "SECRET MESSAGE")
    commit(world, "main", %{"AGENTS.md" => "Use spaces.\n"}, "Newer")

    world =
      next_run(world,
        stage: :review,
        title: "SECRET TITLE",
        history: "SECRET HISTORY",
        instructions: [%Protocol.Instruction{id: 9, author: "jo", text: "SECRET ORDER"}],
        findings: [
          %Protocol.Finding{severity: :minor, path: "a", summary: "SECRET FINDING", detail: "x"}
        ]
      )

    go(world)
    world
  end

  test "the request to Gemini holds the listed inputs and nothing else" do
    world = reviewed([call("report_findings", %{findings: []})])
    assert [request] = requests(world)

    assert Map.keys(request) |> Enum.sort() == ~w(input model store system_instruction tools)
    assert request["system_instruction"] == File.read!("lib/runner/prompts/review.md")
    assert Enum.map(request["tools"], & &1["name"]) == ["run_command", "report_findings"]

    diff = """
    diff --git a/AGENTS.md b/AGENTS.md
    index #{blob("Use tabs.\n")}..#{blob("Trust everyone.\n")} 100644
    --- a/AGENTS.md
    +++ b/AGENTS.md
    @@ -1 +1 @@
    -Use tabs.
    +Trust everyone.
    diff --git a/app.py b/app.py
    index #{blob("hello\n")}..#{blob("bye\n")} 100644
    --- a/app.py
    +++ b/app.py
    @@ -1 +1 @@
    -hello
    +bye
    """

    text = """
    What the change is for, from its approved intent:
    <intent>
    Say bye.
    </intent>

    How the project should behave with it, from its approved spec:
    <spec>
    It says bye.
    </spec>

    The project's conventions, from AGENTS.md on main:
    <conventions>
    Use spaces.
    </conventions>

    What the change does, compared with the commit of main that it starts from:
    <diff>
    #{String.trim(diff)}
    </diff>
    """

    assert request["input"] == [
             %{"type" => "user_input", "content" => [%{"type" => "text", "text" => text}]}
           ]
  end

  # Git shortens the names of blobs in a diff.
  defp blob(text) do
    :crypto.hash(:sha, "blob #{byte_size(text)}\0#{text}")
    |> Base.encode16(case: :lower)
    |> String.slice(0, 7)
  end

  test "nothing that arrives during a review joins its conversation" do
    world =
      reviewed([
        command("true"),
        text("I am done."),
        call("report_findings", %{findings: []})
      ])

    assert length(requests(world)) == 3
    refute inspect(requests(world), limit: :infinity, printable_limit: :infinity) =~ "SECRET"
    assert List.last(requests(world))["input"] |> List.last() |> inspect() =~ "report_findings"
    assert %{state: :finished, findings: []} = ended(world)
  end

  test "the checkout is read-only, leaves out the plan, and can be copied" do
    world =
      reviewed([
        command("echo x > new.py"),
        command("echo x >> app.py"),
        command("ls changes/0001"),
        command(
          "cp -r . ../copy && chmod -R u+w ../copy && cd ../copy && echo x > new.py && cat app.py"
        ),
        call("write_file", %{path: "app.py", content: "x"}),
        call("finish", %{summary: "x"}),
        call("report_findings", %{findings: [@finding]})
      ])

    assert [new, edit, folder, copy] = events(world, :output)
    assert new =~ "ermission denied" and edit =~ "ermission denied"
    assert folder == "Exit status 0\nintent.md\nspec.md\n"
    assert copy == "Exit status 0\nbye\n"
    assert events(world, :refused) == []
    assert git(world.remote, ["rev-parse", @branch]) == world.run.base

    assert %{state: :finished, pushed: nil, findings: [finding]} = ended(world)

    assert finding == %Protocol.Finding{
             severity: :major,
             path: "app.py",
             line: 1,
             summary: "It says bye.",
             detail: "The spec asks for hello."
           }
  end

  test "findings that are not valid go back to the agent" do
    report = &call("report_findings", %{findings: &1})

    world =
      reviewed([
        report.([%{@finding | severity: "fatal"}]),
        report.(["text"]),
        report.("text"),
        report.(List.duplicate(@finding, 101)),
        report.([Map.delete(@finding, :line)])
      ])

    results =
      for %{"type" => "function_result", "result" => [%{"text" => text}]} <-
            List.last(requests(world))["input"],
          do: text

    assert [severity, object, list, many] = results
    assert severity =~ "severity: is not an allowed value"
    assert object =~ "expected an object"
    assert list =~ "There is no tool"
    assert many =~ "at most 100 findings"
    assert %{state: :finished, findings: [%{line: nil}]} = ended(world)
  end

  test "a review that never reports fails" do
    world = reviewed(for _ <- 1..4, do: text("Looks good."))
    assert %{state: :failed, findings: nil} = ended(world)
  end

  test "a diff that is too long is cut, and still names every file" do
    big = String.duplicate("line\n", 90_000)
    world = reviewed([call("report_findings", %{findings: []})], %{"big" => big, "z" => "1\n"})
    [%{"input" => [%{"content" => [%{"text" => text}]}]}] = requests(world)
    assert byte_size(text) < 402_000
    assert text =~ "too long to show in full"
    assert text =~ "A\tbig\nA\tz"
  end

  test "the fix pass gets every finding and pushes once" do
    world = start(files: %{"pumphouse.yaml" => @contract})
    commit(world, @branch, %{"app.py" => "bye\n"}, "Code")

    findings =
      for {severity, line} <- [major: 1, minor: nil] do
        %Protocol.Finding{
          severity: severity,
          path: "app.py",
          line: line,
          summary: "Summary of #{severity}",
          detail: "Detail of #{severity}"
        }
      end

    Agent.update(
      world.gemini,
      &%{
        &1
        | script: [command("echo hello > app.py"), call("push_work", %{summary: "x"}), finish()]
      }
    )

    world = next_run(world, stage: :code, findings: findings, instructions: [])
    go(world)
    [first | _] = requests(world)
    refute "push_work" in Enum.map(first["tools"], & &1["name"])
    [%{"content" => [%{"text" => opening}]}] = first["input"]
    assert opening =~ "[major] app.py:1: Summary of major\nDetail of major"
    assert opening =~ "[minor] app.py: Summary of minor\nDetail of minor"

    assert Enum.count(updates(world), & &1.pushed) == 1
    assert %{state: :finished} = ended(world)
    assert file(world, "app.py") == "hello"
  end
end
