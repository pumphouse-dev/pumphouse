defmodule Controller.Config do
  @moduledoc "The controller's settings, which Terraform passes in."

  @keys [
    :domain,
    :google_project,
    :google_project_number,
    :region,
    :identity_pool,
    :proxy_address,
    :sandbox_image,
    :runner_image
  ]
  @enforce_keys @keys
  defstruct @keys ++
              [
                app_url: "http://app.app.svc.cluster.local:4001",
                kube_url: "https://kubernetes.default.svc",
                registry_url: "https://artifactregistry.googleapis.com/v1",
                metadata_url: "http://metadata.google.internal",
                app_token_file: "/var/run/secrets/pumphouse/app-token",
                kube_folder: "/var/run/secrets/kubernetes.io/serviceaccount"
              ]

  def load do
    settings = "CONTROLLER_CONFIG" |> System.fetch_env!() |> JSON.decode!()
    struct!(__MODULE__, for(key <- @keys, do: {key, Map.fetch!(settings, Atom.to_string(key))}))
  end

  def registry_host(%__MODULE__{region: region, google_project: project}),
    do: "#{region}-docker.pkg.dev/#{project}"
end
