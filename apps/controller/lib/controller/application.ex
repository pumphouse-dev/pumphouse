defmodule Controller.Application do
  use Application

  @impl true
  def start(_type, _args) do
    children =
      if Application.get_env(:controller, :start, true), do: [Controller.Reconciler], else: []

    Supervisor.start_link(children, strategy: :one_for_one, name: Controller.Supervisor)
  end
end
