defmodule CommandServer.Application do
  use Application

  @impl true
  def start(_type, _args) do
    children =
      if Application.get_env(:command_server, :start, true),
        do: [{Bandit, plug: CommandServer.Router, port: 8080}],
        else: []

    Supervisor.start_link(children, strategy: :one_for_one, name: CommandServer.Supervisor)
  end
end
