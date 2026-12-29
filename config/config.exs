import Config

config :pumphouse,
  ecto_repos: [Pumphouse.Repo]

config :pumphouse, Pumphouse.Repo,
  journal_mode: :wal,
  busy_timeout: 10_000,
  default_transaction_mode: :immediate,
  pool_size: 5

config :pumphouse, Oban,
  engine: Oban.Engines.Lite,
  notifier: Oban.Notifiers.PG,
  repo: Pumphouse.Repo,
  queues: [default: 5],
  plugins: [{Oban.Plugins.Pruner, max_age: 7 * 24 * 3600}]

config :pumphouse, PumphouseWeb.Endpoint,
  adapter: Bandit.PhoenixAdapter,
  render_errors: [
    formats: [html: PumphouseWeb.ErrorHTML, json: PumphouseWeb.ErrorJSON],
    layout: false
  ],
  pubsub_server: Pumphouse.PubSub

config :pumphouse, PumphouseWeb.InternalEndpoint,
  adapter: Bandit.PhoenixAdapter,
  render_errors: [formats: [json: PumphouseWeb.ErrorJSON], layout: false],
  pubsub_server: Pumphouse.PubSub

config :phoenix, :json_library, JSON
config :logger, :default_formatter, format: "$time [$level] $message\n"

# Request parameters can hold sign-in codes and instructions, so none are logged.
config :phoenix, :filter_parameters, {:keep, []}

import_config "#{config_env()}.exs"
