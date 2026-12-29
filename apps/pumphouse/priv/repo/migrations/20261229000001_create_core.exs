defmodule Pumphouse.Repo.Migrations.CreateCore do
  use Ecto.Migration

  def change do
    create table(:people) do
      add :github_id, :integer, null: false
      add :username, :string, null: false
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:people, [:github_id])

    create table(:sessions) do
      add :token_hash, :binary, null: false
      add :person_id, references(:people, on_delete: :delete_all)
      add :expires_at, :utc_datetime_usec, null: false
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create unique_index(:sessions, [:token_hash])

    create table(:sign_in_attempts) do
      add :state_hash, :binary, null: false
      add :verifier, :string, null: false
      add :expires_at, :utc_datetime_usec, null: false
    end

    create unique_index(:sign_in_attempts, [:state_hash])

    create table(:projects) do
      add :name, :string, null: false
      add :state, :string, null: false
      add :nonce, :string, null: false
      add :github_repo_id, :integer
      add :workflow_version, :string
      add :next_change, :integer, null: false, default: 1
      add :cluster_ready, :boolean, null: false, default: false
      add :cluster_removed, :boolean, null: false, default: false
      add :error, :string
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:projects, [:name])
    create unique_index(:projects, [:github_repo_id])

    create table(:project_limits) do
      add :project_id, references(:projects, on_delete: :delete_all), null: false
      add :monthly_microdollars, :integer, null: false
      add :active_runs, :integer, null: false
    end

    create unique_index(:project_limits, [:project_id])

    create table(:changes) do
      add :project_id, references(:projects, on_delete: :delete_all), null: false
      add :number, :integer, null: false
      add :title, :string, null: false
      add :state, :string, null: false
      add :base_commit, :string
      add :head_commit, :string
      add :pull_number, :integer
      add :pull_state, :string
      add :intent_text, :text
      add :spec_text, :text
      add :build_text, :text
      add :health_path, :string
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:changes, [:project_id, :number])

    create table(:change_files) do
      add :change_id, references(:changes, on_delete: :delete_all), null: false
      add :path, :string, null: false
      add :planned, :boolean, null: false
      add :changed, :boolean, null: false
      add :patch, :text
    end

    create unique_index(:change_files, [:change_id, :path])

    create table(:gates) do
      add :change_id, references(:changes, on_delete: :delete_all), null: false
      add :name, :string, null: false
      add :state, :string, null: false
    end

    create unique_index(:gates, [:change_id, :name])

    create table(:approvals) do
      add :change_id, references(:changes, on_delete: :delete_all), null: false
      add :person_id, references(:people), null: false
      add :gate, :string, null: false
      add :decision, :string, null: false
      add :commit, :string, null: false
      add :comment, :text
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create index(:approvals, [:change_id])

    create table(:runs) do
      add :change_id, references(:changes, on_delete: :delete_all), null: false
      add :project_id, references(:projects, on_delete: :delete_all), null: false
      add :person_id, references(:people)
      add :stage, :string, null: false
      add :state, :string, null: false
      add :waiting_for, :string
      add :error, :text
      add :token_issued_at, :utc_datetime_usec
      add :last_seen_at, :utc_datetime_usec
      add :started_at, :utc_datetime_usec
      add :ended_at, :utc_datetime_usec
      timestamps(type: :utc_datetime_usec)
    end

    create index(:runs, [:change_id])
    create index(:runs, [:state])

    # Only one run may work on a change at a time.
    create unique_index(:runs, [:change_id],
             name: :runs_one_active,
             where: "state IN ('queued', 'starting', 'running')"
           )

    create table(:run_tokens) do
      add :run_id, references(:runs, on_delete: :delete_all), null: false
      add :token_hash, :binary, null: false
      add :expires_at, :utc_datetime_usec, null: false
    end

    create unique_index(:run_tokens, [:token_hash])

    create table(:run_events) do
      add :run_id, references(:runs, on_delete: :delete_all), null: false
      add :sequence, :integer, null: false
      add :kind, :string, null: false
      add :text, :text, null: false
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create unique_index(:run_events, [:run_id, :sequence])

    create table(:instructions) do
      add :change_id, references(:changes, on_delete: :delete_all), null: false
      add :run_id, references(:runs, on_delete: :nilify_all)
      add :person_id, references(:people), null: false
      add :text, :text, null: false
      add :delivered_at, :utc_datetime_usec
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create index(:instructions, [:change_id])

    create table(:model_costs) do
      add :project_id, references(:projects, on_delete: :delete_all), null: false
      add :run_id, references(:runs, on_delete: :delete_all), null: false
      add :sequence, :integer, null: false
      add :input_tokens, :integer, null: false
      add :cached_tokens, :integer, null: false
      add :output_tokens, :integer, null: false
      add :microdollars, :integer, null: false
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create unique_index(:model_costs, [:run_id, :sequence])
    create index(:model_costs, [:project_id, :inserted_at])

    create table(:ci_results) do
      add :project_id, references(:projects, on_delete: :delete_all), null: false
      add :change_id, references(:changes, on_delete: :delete_all)
      add :commit, :string, null: false
      add :state, :string, null: false
      add :check, :string
      add :image, :string
      add :publish, :string
      add :digest, :string
      add :github_run_id, :integer
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:ci_results, [:project_id, :commit])

    create table(:environments) do
      add :project_id, references(:projects, on_delete: :delete_all), null: false
      add :change_id, references(:changes, on_delete: :delete_all)
      add :kind, :string, null: false
      add :state, :string, null: false
      add :digest, :string
      add :health_path, :string
      add :error, :text
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:environments, [:change_id])

    create table(:history) do
      add :project_id, references(:projects, on_delete: :delete_all), null: false
      add :change_id, references(:changes, on_delete: :delete_all)
      add :person_id, references(:people)
      add :action, :string, null: false
      add :commit, :string
      add :detail, :text
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create index(:history, [:project_id])
    create index(:history, [:change_id])
  end
end
