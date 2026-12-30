defmodule Pumphouse.Repo.Migrations.AddRebases do
  use Ecto.Migration

  def change do
    alter table(:changes) do
      add :rebase, :string
    end

    # A Build approval that waits for a rebase, with the commit that the approver saw.
    alter table(:runs) do
      add :approver_id, references(:people)
      add :approved_commit, :string
    end
  end
end
