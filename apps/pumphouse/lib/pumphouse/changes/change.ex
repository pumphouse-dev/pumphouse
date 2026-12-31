defmodule Pumphouse.Changes.Change do
  use Pumphouse.Schema

  # At this length, any title fits in Protocol.Run and in the title of a pull request on GitHub.
  @max_title 120

  schema "changes" do
    field :number, :integer
    field :title, :string
    field :state, Ecto.Enum, values: [:open, :merging, :merged, :closing, :closed]
    field :base_commit, :string
    field :head_commit, :string
    field :pull_number, :integer
    field :pull_state, Ecto.Enum, values: [:open, :closed]
    field :intent_text, :string
    field :spec_text, :string
    field :build_text, :string
    field :health_path, :string
    field :files_incomplete, :boolean, default: false
    # The branch has to be moved onto the latest main before any other run starts.
    field :rebase, Ecto.Enum, values: [:needed, :conflicts]
    field :merge_error, :string
    field :close_error, :string
    # GitHub writes new commits when it merges, so this differs from the approved commit.
    field :merged_commit, :string
    belongs_to :project, Pumphouse.Projects.Project
    has_many :gates, Pumphouse.Changes.Gate
    has_many :files, Pumphouse.Changes.ChangeFile
    has_many :runs, Pumphouse.Runs.Run
    has_one :preview, Pumphouse.Releases.Environment
    timestamps()
  end

  @doc "The padded number that identifies a change in URLs, paths, branches, and hostnames."
  def label(%__MODULE__{number: number}), do: label(number)

  def label(number) when is_integer(number),
    do: number |> Integer.to_string() |> String.pad_leading(4, "0")

  @doc "Cuts a line to the length of a title."
  def fit_title(line) when is_binary(line) do
    line = String.trim(line)

    # This counts code points, because one visible character can have any number of bytes.
    case line |> String.codepoints() |> Enum.split(@max_title) do
      {_all, []} -> line
      {start, _rest} -> Enum.join(Enum.drop(start, -1)) <> "…"
    end
  end

  def branch(%__MODULE__{} = change), do: "changes/" <> label(change)

  def stage_path(%__MODULE__{} = change, stage) when stage in [:intent, :spec, :build],
    do: "changes/#{label(change)}/#{stage}.md"

  @doc "Why nobody can work on the change any more, or nil."
  def refusal(%__MODULE__{state: :open}), do: nil
  def refusal(%__MODULE__{state: :merging}), do: "The change is being merged."
  def refusal(%__MODULE__{state: :merged}), do: "The change has already merged."
  def refusal(%__MODULE__{state: :closing}), do: "The change is being closed."
  def refusal(%__MODULE__{state: :closed}), do: "The change is closed."

  @doc "The gate that waits for a person, or nil. The change's gates must be loaded."
  def waiting_gate(%__MODULE__{gates: gates}) when is_list(gates) do
    Enum.find(Pumphouse.Changes.Gates.names(), fn name ->
      Enum.any?(gates, &(&1.name == name and &1.state == :waiting))
    end)
  end

  def stage_text(%__MODULE__{intent_text: text}, :intent), do: text
  def stage_text(%__MODULE__{spec_text: text}, :spec), do: text
  def stage_text(%__MODULE__{build_text: text}, :build), do: text
end
