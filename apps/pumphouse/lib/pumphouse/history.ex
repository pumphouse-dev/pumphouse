defmodule Pumphouse.History do
  @moduledoc "Who did what, when, and to which commit. Rows are only ever added."
  use Pumphouse.Schema
  import Ecto.Query
  alias Pumphouse.Repo

  schema "history" do
    field :action, :string
    field :commit, :string
    field :detail, :string
    belongs_to :project, Pumphouse.Projects.Project
    belongs_to :change, Pumphouse.Changes.Change
    belongs_to :release, Pumphouse.Releases.Release
    belongs_to :person, Pumphouse.Accounts.Person
    timestamps(updated_at: false)
  end

  def add(project_id, action, options \\ []) when is_integer(project_id) and is_binary(action) do
    Repo.insert!(struct!(__MODULE__, [project_id: project_id, action: action] ++ options))
  end

  def for_project(project_id) when is_integer(project_id) do
    from(h in __MODULE__,
      where: h.project_id == ^project_id,
      order_by: [desc: h.id],
      limit: 500,
      preload: [:person, :change, :release]
    )
    |> Repo.all()
  end
end
