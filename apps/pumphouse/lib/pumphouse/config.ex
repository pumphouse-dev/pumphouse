defmodule Pumphouse.Config do
  @moduledoc "The installation's settings, which come from `installation.yaml` through Terraform."

  @keys [
    :domain,
    :organization,
    :owner_github_id,
    :owner_google_account,
    :model,
    :prices,
    :accepted_workflow,
    :cluster_issuer,
    :google_project,
    :google_project_number,
    :region,
    :github_app_id,
    :github_client_id,
    :github_installation_id,
    :oauth_client_id,
    :turnstile_site_key,
    :signing_key,
    :worker_secret,
    :webhook_secret,
    :oauth_client_secret,
    :turnstile_secret
  ]
  @enforce_keys @keys
  @derive {Inspect,
           except: [:worker_secret, :webhook_secret, :oauth_client_secret, :turnstile_secret]}
  defstruct @keys

  def get do
    case :persistent_term.get(__MODULE__, nil) do
      nil ->
        config = struct!(__MODULE__, Application.fetch_env!(:pumphouse, __MODULE__))
        :persistent_term.put(__MODULE__, config)
        config

      %__MODULE__{} = config ->
        config
    end
  end

  @doc "Replaces the settings for a test."
  def put(%__MODULE__{} = config), do: :persistent_term.put(__MODULE__, config)

  def app_host(%__MODULE__{domain: domain}), do: "app." <> domain
  def app_url(%__MODULE__{} = config), do: "https://" <> app_host(config)

  def preview_host(%__MODULE__{domain: domain}, project, change),
    do: "#{project}--#{change}.#{domain}"

  def site_host(%__MODULE__{domain: domain}, project, :production), do: "#{project}.#{domain}"

  def site_host(%__MODULE__{domain: domain}, project, :staging),
    do: "#{project}--staging.#{domain}"

  @doc "The one version of the shared CI workflow whose results count."
  def workflow_ref(%__MODULE__{organization: organization, accepted_workflow: version}) do
    "#{organization}/pumphouse/.github/workflows/project-ci.yml@#{version}"
  end
end
