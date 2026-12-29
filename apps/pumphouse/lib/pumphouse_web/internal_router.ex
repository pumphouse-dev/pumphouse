defmodule PumphouseWeb.InternalRouter do
  use Phoenix.Router, helpers: false

  pipeline(:runner, do: plug(PumphouseWeb.Plugs.Machine, :runner))
  pipeline(:controller, do: plug(PumphouseWeb.Plugs.Machine, :controller))
  pipeline(:owner, do: plug(PumphouseWeb.Plugs.Machine, :owner))

  scope "/api/projects/:project/changes/:change/runs/:run", PumphouseWeb.Api do
    pipe_through :runner
    get "/", RunController, :show
    patch "/", RunController, :update
    post "/github-tokens", RunController, :github_token
    post "/tokens", RunController, :token
  end

  scope "/api", PumphouseWeb.Api do
    pipe_through :controller
    get "/cluster-state", ClusterStateController, :show
    patch "/cluster-state", ClusterStateController, :update
  end

  scope "/api", PumphouseWeb.Api do
    pipe_through :owner
    get "/installation", InstallationController, :show
    patch "/installation", InstallationController, :update
    delete "/projects/:project", ProjectController, :delete
  end
end
