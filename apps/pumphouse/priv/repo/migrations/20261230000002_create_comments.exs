defmodule Pumphouse.Repo.Migrations.CreateComments do
  use Ecto.Migration

  def change do
    create table(:comments) do
      add :change_id, references(:changes, on_delete: :delete_all), null: false
      add :person_id, references(:people), null: false
      add :text, :text, null: false
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create index(:comments, [:change_id])
  end
end
