defmodule PumphouseWeb.Router do
  use Phoenix.Router, helpers: false
  import Phoenix.LiveView.Router
  import Plug.Conn
  import Phoenix.Controller

  pipeline :page do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug PumphouseWeb.Plugs.Origin
    plug :protect_from_forgery
    plug PumphouseWeb.Plugs.SecurityHeaders, :app
    plug PumphouseWeb.Plugs.HumanSession
    plug :put_root_layout, html: {PumphouseWeb.Layouts, :root}
  end

  # The sign in pages are the only ones that work without a session.
  pipeline :sign_in do
    plug :accepts, ["html"]
    plug :fetch_session
    plug PumphouseWeb.Plugs.Origin
    plug :protect_from_forgery
    plug PumphouseWeb.Plugs.SecurityHeaders, :captcha
    plug :put_root_layout, html: {PumphouseWeb.Layouts, :root}
  end

  pipeline(:ci, do: plug(PumphouseWeb.Plugs.Machine, :ci))
  pipeline(:github, do: plug(PumphouseWeb.Plugs.Machine, :github))

  scope "/", PumphouseWeb do
    pipe_through :sign_in

    get "/session", SessionController, :new
    post "/session/github", SessionController, :start_github
    get "/session/github", SessionController, :finish_github
    post "/api/session", SessionController, :create
    delete "/api/session", SessionController, :delete
  end

  scope "/", PumphouseWeb do
    pipe_through :page

    get "/", HomeController, :index

    live_session :human do
      live "/approvals", InboxLive
      live "/invitations", InvitationsLive
      live "/projects", ProjectsLive
      live "/projects/new", NewProjectLive
      live "/projects/:project", ProjectLive
      live "/projects/:project/history", HistoryLive
      live "/projects/:project/settings", SettingsLive
      live "/projects/:project/releases", ReleasesLive
      live "/projects/:project/releases/:release", ReleaseLive
      live "/projects/:project/releases/:release/approvals", ReleaseApprovalsLive
      live "/projects/:project/environments/:environment", EnvironmentLive
      live "/projects/:project/environments/:environment/deployments", DeploymentsLive
      live "/projects/:project/changes", ChangesLive
      live "/projects/:project/changes/:change", ChangeLive
      live "/projects/:project/changes/:change/intent", StageLive, :intent
      live "/projects/:project/changes/:change/spec", StageLive, :spec
      live "/projects/:project/changes/:change/build", StageLive, :build
      live "/projects/:project/changes/:change/comments", CommentsLive
      live "/projects/:project/changes/:change/approvals", ApprovalsLive
      live "/projects/:project/changes/:change/runs", RunsLive
      live "/projects/:project/changes/:change/runs/:run", RunLive
      live "/projects/:project/changes/:change/preview", PreviewLive
      live "/projects/:project/changes/:change/reviews", ReviewsLive
      live "/projects/:project/changes/:change/reviews/:review", ReviewLive
    end
  end

  scope "/api", PumphouseWeb.Api do
    pipe_through :github
    post "/github-events", GitHubEventController, :create
  end

  scope "/api", PumphouseWeb.Api do
    pipe_through :ci
    post "/projects/:project/changes/:change/results", ResultController, :create
    patch "/projects/:project/releases/:release", ReleaseController, :update
  end
end
