defmodule Pumphouse.Repo.Migrations.AddFilesIncomplete do
  use Ecto.Migration

  def change do
    alter table(:changes) do
      # GitHub does not list every file of a very large change.
      add :files_incomplete, :boolean, null: false, default: false
    end
  end
end
