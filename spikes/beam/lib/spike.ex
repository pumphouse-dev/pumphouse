defmodule Spike do
  use Application

  # One release serves both pods, and SPIKE_ROLE picks which one it is.
  def start(_type, _args) do
    children =
      case System.get_env("SPIKE_ROLE") do
        "sandbox" ->
          # The second port exists only to show that network rules block it.
          [
            Supervisor.child_spec({Bandit, plug: Spike.CommandServer, port: 8080}, id: :commands),
            Supervisor.child_spec({Bandit, plug: Spike.CommandServer, port: 9090}, id: :other)
          ]

        "runner" ->
          [{Bandit, plug: Spike.CommandServer.Closed, port: 8080}, {Task, &Spike.Runner.run/0}]

        nil ->
          []
      end

    Supervisor.start_link(children, strategy: :one_for_one, name: Spike.Supervisor)
  end
end
