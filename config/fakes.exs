import Config

config :pumphouse,
  github: Pumphouse.GitHub.Fake,
  signer: Pumphouse.Signer.Fake,
  turnstile: Pumphouse.Turnstile.Fake,
  keys: Pumphouse.Keys.Fake,
  sign_in: Pumphouse.SignIn.Fake

config :pumphouse, Pumphouse.Config,
  domain: "example.com",
  organization: "example-org",
  owner_github_id: 1,
  owner_google_account: "owner@example.com",
  model: "gemini-3.8-flash",
  prices: %{input: 1_500_000, cached: 150_000, output: 7_500_000},
  accepted_workflow: String.duplicate("a", 40),
  cluster_issuer: "https://container.example.com/clusters/main",
  google_project: "example-project",
  google_project_number: "1234",
  region: "us-central1",
  github_app_id: 10,
  github_client_id: "app-client",
  github_installation_id: 20,
  oauth_client_id: "oauth-client",
  turnstile_site_key: "1x00000000000000000000AA",
  signing_key: "projects/example/key",
  worker_secret: "worker-secret",
  webhook_secret: "webhook-secret",
  oauth_client_secret: "oauth-secret",
  turnstile_secret: "turnstile-secret"

config :pumphouse, PumphouseWeb.Endpoint,
  url: [host: "localhost"],
  secret_key_base: String.duplicate("not a real key ", 5),
  live_view: [signing_salt: "development"]

config :pumphouse, PumphouseWeb.InternalEndpoint,
  secret_key_base: String.duplicate("not a real key ", 5)
