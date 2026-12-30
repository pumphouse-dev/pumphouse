defmodule Pumphouse.Application do
  use Application

  @impl true
  def start(_type, _args) do
    if Application.get_env(:pumphouse, :load_secrets, false), do: Pumphouse.Secrets.load()

    children =
      [
        Pumphouse.Repo,
        {Ecto.Migrator,
         repos: [Pumphouse.Repo], skip: Application.get_env(:pumphouse, :skip_migrations, false)},
        {Phoenix.PubSub, name: Pumphouse.PubSub},
        Pumphouse.RateLimit,
        {Oban, Application.fetch_env!(:pumphouse, Oban)}
      ] ++
        if(Application.get_env(:pumphouse, :scheduler, true),
          do: [Pumphouse.Runs.Scheduler, {Task, &catch_up/0}],
          else: []
        ) ++
        [PumphouseWeb.InternalEndpoint, PumphouseWeb.Endpoint]

    Supervisor.start_link(children, strategy: :one_for_one, name: Pumphouse.Supervisor)
  end

  defp catch_up do
    Pumphouse.Projects.upgrade_workflows()
    Pumphouse.Changes.sync_all()
    Pumphouse.Releases.sync_all()
  end
end
