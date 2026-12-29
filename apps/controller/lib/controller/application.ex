defmodule Controller.Application do
  use Application

  @impl true
  def start(_type, _args) do
    children =
      if Application.get_env(:controller, :start, true),
        do: [{Controller.Reconciler, Controller.Config.load()}],
        else: []

    Supervisor.start_link(children, strategy: :one_for_one, name: Controller.Supervisor)
  end
end
