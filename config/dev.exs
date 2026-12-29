import Config

# Development uses the same fakes as the tests, so it needs no cloud account.
import_config "fakes.exs"

config :pumphouse, Pumphouse.Repo, database: Path.expand("../_build/dev.sqlite3", __DIR__)

config :pumphouse, PumphouseWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4000],
  server: true,
  check_origin: ["http://localhost:4000"]

config :pumphouse, PumphouseWeb.InternalEndpoint,
  http: [ip: {127, 0, 0, 1}, port: 4001],
  server: true
