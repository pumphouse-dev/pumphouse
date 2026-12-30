defmodule Pumphouse.Repo.Migrations.AddSiteSize do
  use Ecto.Migration

  def change do
    alter table(:project_limits) do
      add :site_size, :string, null: false, default: "small"
    end
  end
end
