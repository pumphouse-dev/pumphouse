defmodule Runner.Application do
  use Application

  @impl true
  def start(_type, _args) do
    children =
      if Application.get_env(:runner, :start, true),
        do: [Supervisor.child_spec({Task, &Runner.Main.run/0}, restart: :temporary)],
        else: []

    Supervisor.start_link(children, strategy: :one_for_one, name: Runner.Supervisor)
  end
end
