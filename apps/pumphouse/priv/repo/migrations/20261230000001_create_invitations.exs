defmodule Pumphouse.Repo.Migrations.CreateInvitations do
  use Ecto.Migration

  def change do
    create table(:invitations) do
      add :github_id, :integer, null: false
      add :username, :string, null: false
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create unique_index(:invitations, [:github_id])
    create index(:sessions, [:person_id])
  end
end
