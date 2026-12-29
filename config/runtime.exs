import Config

# Only the app reads its settings here. The runner and controller read their own when they start.
if config_env() == :prod and System.get_env("RELEASE_NAME") == "pumphouse" do
  settings = "PUMPHOUSE_CONFIG" |> System.fetch_env!() |> JSON.decode!()
  prices = settings["prices"]

  names = ~w(domain organization owner_github_id owner_google_account model accepted_workflow
    cluster_issuer google_project google_project_number region github_app_id github_client_id
    github_installation_id oauth_client_id turnstile_site_key signing_key)a

  config :pumphouse,
         Pumphouse.Config,
         [
           prices: %{
             input: prices["input"],
             cached: prices["cached"],
             output: prices["output"]
           },
           # These are read from Secret Manager before anything else starts.
           worker_secret: nil,
           webhook_secret: nil,
           oauth_client_secret: nil,
           turnstile_secret: nil
         ] ++ for(name <- names, do: {name, Map.fetch!(settings, Atom.to_string(name))})

  config :pumphouse,
    load_secrets: true,
    github: Pumphouse.GitHub.Client,
    signer: Pumphouse.Signer.KMS,
    turnstile: Pumphouse.Turnstile.Cloudflare,
    keys: Pumphouse.Keys.HTTP,
    sign_in: Pumphouse.SignIn.GitHub

  config :pumphouse, Pumphouse.Repo, database: "/data/pumphouse.sqlite3"

  host = "app." <> settings["domain"]

  config :pumphouse, PumphouseWeb.Endpoint,
    url: [scheme: "https", host: host, port: 443],
    http: [ip: {0, 0, 0, 0}, port: 4000],
    check_origin: ["https://" <> host],
    live_view: [signing_salt: "live view"],
    server: true

  config :pumphouse, PumphouseWeb.InternalEndpoint,
    http: [ip: {0, 0, 0, 0}, port: 4001],
    server: true
end
