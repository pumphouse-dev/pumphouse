defmodule Runner.Prompts do
  @moduledoc "The fixed prompts. Text from a project's files never becomes part of the system prompt."
  alias Protocol.{Finding, Instruction, Run}
  alias Runner.Git

  @folder Path.expand("prompts", __DIR__)
  for file <- ["common", "intent", "spec", "build", "code", "conflicts", "review"],
      do: @external_resource(Path.join(@folder, file <> ".md"))

  @common File.read!(Path.join(@folder, "common.md"))
  @stages Map.new(
            [:intent, :spec, :build, :code, :conflicts],
            &{&1, File.read!(Path.join(@folder, "#{&1}.md"))}
          )

  @review File.read!(Path.join(@folder, "review.md"))

  def system(%Run{stage: :review}), do: @review

  def system(%Run{stage: stage, change: change}) do
    (@common <> "\n" <> Map.fetch!(@stages, stage)) |> String.replace("CHANGE", change)
  end

  def opening(%Run{} = run, %Git{} = git) do
    """
    Change #{run.change}: #{run.title}

    #{if run.history in [nil, ""], do: "This is the change's first run.", else: "What has happened on this change so far, oldest first:\n<history>\n#{run.history}\n</history>"}

    #{if run.instructions == [], do: "There are no new instructions. Continue the work on this stage from the project's current files.", else: Enum.map_join(run.instructions, "\n\n", &instruction/1)}
    #{findings(run)}
    #{conflicts(git)}
    """
    |> String.replace_invalid()
  end

  defp findings(%Run{findings: []}), do: ""

  defp findings(%Run{findings: findings}) do
    """

    An independent review of the code found the problems below. Fix all of them in this run, with tests where they make sense. If you are sure that a finding is wrong, leave the code as it is and say why. Your work is pushed once, when you finish.
    <findings>
    #{Enum.map_join(findings, "\n\n", &finding/1)}
    </findings>
    """
  end

  defp finding(%Finding{} = finding) do
    place = if finding.line, do: "#{finding.path}:#{finding.line}", else: finding.path
    "[#{finding.severity}] #{place}: #{finding.summary}\n#{finding.detail}"
  end

  defp conflicts(%Git{conflicts: []}), do: ""

  defp conflicts(%Git{conflicts: paths, notes: notes}) do
    """

    These files have conflicts:
    #{Enum.map_join(paths, "\n", &"- #{&1}")}

    What Git says about them:
    #{Enum.join(notes, "\n")}
    """
  end

  def instruction(%Instruction{author: author, text: text}),
    do: "Instruction from #{author}:\n#{text}"
end
