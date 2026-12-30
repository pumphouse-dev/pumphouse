defmodule Pumphouse.Projects.Project do
  use Pumphouse.Schema

  schema "projects" do
    field :name, :string
    field :state, Ecto.Enum, values: [:creating, :active, :deleting]
    # The nonce marks the repo as this project's own if creation is retried.
    field :nonce, :string
    field :github_repo_id, :integer
    field :workflow_version, :string
    field :next_change, :integer, default: 1
    field :next_release, :integer, default: 1
    field :cluster_ready, :boolean, default: false
    field :cluster_removed, :boolean, default: false
    field :error, :string
    has_one :limits, Pumphouse.Projects.Limits
    has_many :changes, Pumphouse.Changes.Change
    timestamps()
  end
end
