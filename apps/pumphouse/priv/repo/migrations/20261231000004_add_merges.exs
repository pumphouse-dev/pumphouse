defmodule Pumphouse.Repo.Migrations.AddMerges do
  use Ecto.Migration

  def change do
    alter table(:changes) do
      add :merge_error, :text
      add :merged_commit, :string
    end

    # Only one change of a project may merge at a time.
    create unique_index(:changes, [:project_id],
             name: :changes_one_merging,
             where: "state = 'merging'"
           )
  end
end
