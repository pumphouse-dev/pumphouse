defmodule Pumphouse.Repo.Migrations.CreateReleases do
  use Ecto.Migration

  def change do
    alter table(:projects) do
      add :next_release, :integer, null: false, default: 1
    end

    alter table(:project_limits) do
      add :replicas, :integer, null: false, default: 1
    end

    create table(:releases) do
      add :project_id, references(:projects, on_delete: :delete_all), null: false
      add :number, :integer, null: false
      add :commit, :string, null: false
      add :state, :string, null: false
      add :digest, :string
      add :health_path, :string, null: false
      add :workflow_version, :string, null: false
      add :failure, :string
      add :error, :text
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:releases, [:project_id, :number])
    create unique_index(:releases, [:project_id, :commit])

    # Only one release of a project can be in production.
    create unique_index(:releases, [:project_id],
             name: :releases_one_live,
             where: "state = 'live'"
           )

    create table(:release_changes) do
      add :release_id, references(:releases, on_delete: :delete_all), null: false
      add :change_id, references(:changes, on_delete: :delete_all), null: false
    end

    create index(:release_changes, [:release_id])
    create unique_index(:release_changes, [:change_id])

    create table(:deployments) do
      add :project_id, references(:projects, on_delete: :delete_all), null: false
      add :release_id, references(:releases, on_delete: :delete_all), null: false
      add :person_id, references(:people)
      add :kind, :string, null: false
      add :cause, :string, null: false
      add :state, :string, null: false
      add :change_list, :text
      add :error, :text
      add :ended_at, :utc_datetime_usec
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create index(:deployments, [:release_id])

    create unique_index(:deployments, [:project_id, :kind],
             name: :deployments_one_running,
             where: "state = 'running'"
           )

    alter table(:environments) do
      add :deployment_id, references(:deployments, on_delete: :nilify_all)
      add :asleep, :boolean, null: false, default: false
      add :woken_at, :utc_datetime_usec
    end

    # The previews that exist now stay awake for one more day.
    execute "UPDATE environments SET woken_at = strftime('%Y-%m-%dT%H:%M:%f000', 'now')", ""

    create unique_index(:environments, [:project_id, :kind],
             name: :environments_one_of_each,
             where: "kind IN ('staging', 'production')"
           )

    alter table(:history) do
      add :release_id, references(:releases, on_delete: :delete_all)
    end
  end
end
