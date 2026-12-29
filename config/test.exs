import Config

import_config "fakes.exs"

config :logger, level: :warning

config :pumphouse, Pumphouse.Repo,
  database: Path.expand("../_build/test.sqlite3", __DIR__),
  pool: Ecto.Adapters.SQL.Sandbox

config :pumphouse, Oban, testing: :manual
config :pumphouse, scheduler: false

config :pumphouse, PumphouseWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4102],
  server: true,
  check_origin: ["http://localhost:4102", "http://localhost:4104"]

config :pumphouse, PumphouseWeb.InternalEndpoint,
  http: [ip: {127, 0, 0, 1}, port: 4103],
  server: true

config :runner, start: false
config :controller, start: false
config :command_server, start: false
