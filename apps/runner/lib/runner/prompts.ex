defmodule Runner.Prompts do
  @moduledoc "The fixed prompts. Text from a project's files never becomes part of the system prompt."
  alias Protocol.{Instruction, Run}

  @folder Path.expand("prompts", __DIR__)
  for file <- ["common", "intent", "spec", "build", "code"],
      do: @external_resource(Path.join(@folder, file <> ".md"))

  @common File.read!(Path.join(@folder, "common.md"))
  @stages Map.new(
            [:intent, :spec, :build, :code],
            &{&1, File.read!(Path.join(@folder, "#{&1}.md"))}
          )

  def system(%Run{stage: stage, change: change}) do
    (@common <> "\n" <> Map.fetch!(@stages, stage)) |> String.replace("CHANGE", change)
  end

  def opening(%Run{} = run) do
    """
    Change #{run.change}: #{run.title}

    #{if run.history in [nil, ""], do: "This is the change's first run.", else: "What has happened on this change so far, oldest first:\n<history>\n#{run.history}\n</history>"}

    #{if run.instructions == [], do: "There are no new instructions. Continue the work on this stage from the project's current files.", else: Enum.map_join(run.instructions, "\n\n", &instruction/1)}
    """
  end

  def instruction(%Instruction{author: author, text: text}),
    do: "Instruction from #{author}:\n#{text}"
end
