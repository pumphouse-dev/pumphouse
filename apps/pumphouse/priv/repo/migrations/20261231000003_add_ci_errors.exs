defmodule Pumphouse.Repo.Migrations.AddCiErrors do
  use Ecto.Migration

  def change do
    alter table(:ci_results) do
      add :error, :text
      # GitHub counts the attempts of one CI run, which tells a rerun from the attempt before it.
      add :attempt, :integer
    end
  end
end
