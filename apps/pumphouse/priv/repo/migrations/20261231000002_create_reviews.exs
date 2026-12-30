defmodule Pumphouse.Repo.Migrations.CreateReviews do
  use Ecto.Migration

  def change do
    create table(:reviews) do
      add :change_id, references(:changes, on_delete: :delete_all), null: false
      add :run_id, references(:runs, on_delete: :delete_all), null: false
      add :commit, :string, null: false
      add :completed_at, :utc_datetime_usec
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create index(:reviews, [:change_id])
    create unique_index(:reviews, [:run_id])

    create table(:findings) do
      add :review_id, references(:reviews, on_delete: :delete_all), null: false
      add :severity, :string, null: false
      add :path, :string, null: false
      add :line, :integer
      add :summary, :text, null: false
      add :detail, :text, null: false
    end

    create index(:findings, [:review_id])

    # The review whose findings a run has to fix.
    alter table(:runs) do
      add :fixes_review_id, references(:reviews, on_delete: :nilify_all)
    end
  end
end
