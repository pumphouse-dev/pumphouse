defmodule Pumphouse.Repo.Migrations.AddCloseError do
  use Ecto.Migration

  def change do
    alter table(:changes) do
      add :close_error, :text
    end
  end
end
