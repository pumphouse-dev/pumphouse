defmodule Cli.Settings do
  @moduledoc "The settings in `installation.yaml` that the owner's commands use, checked before anything runs."

  @enforce_keys [
    :domain,
    :google_project,
    :region,
    :cloudflare_account,
    :cloudflare_zone,
    :google_account
  ]
  defstruct @enforce_keys

  @required [
    {["domain"], ~r/\A[a-z0-9-]+(\.[a-z0-9-]+)+\z/},
    {["organization"], ~r/\A[A-Za-z0-9-]+\z/},
    {["google_project"], ~r/\A[a-z][a-z0-9-]{4,28}[a-z0-9]\z/},
    {["region"], ~r/\A[a-z]+-[a-z]+[0-9]+\z/},
    {["zone"], ~r/\A[a-z]+-[a-z]+[0-9]+-[a-z]\z/},
    {["owner", "github_id"], :number},
    {["owner", "google_account"], ~r/\A[^@\s]+@[^@\s]+\z/},
    {["cloudflare", "account_id"], ~r/\A[0-9a-f]{32}\z/},
    {["cloudflare", "zone_id"], ~r/\A[0-9a-f]{32}\z/},
    {["github", "organization_id"], :number},
    {["github", "app_id"], :number},
    {["github", "app_client_id"], ~r/\A\S+\z/},
    {["github", "app_installation_id"], :number},
    {["github", "oauth_client_id"], ~r/\A\S+\z/},
    {["model", "name"], ~r/\A[a-z0-9.-]+\z/},
    {["model", "prices", "input"], :number},
    {["model", "prices", "cached"], :number},
    {["model", "prices", "output"], :number},
    {["budget_alert"], :number},
    {["accepted_workflow"], ~r/\A[0-9a-f]{40}\z/}
  ]

  def load(path) when is_binary(path) do
    case YamlElixir.read_from_file(path) do
      {:ok, %{} = yaml} -> parse(yaml)
      {:ok, _} -> {:error, "#{Path.basename(path)} is empty or is not a list of settings."}
      {:error, error} -> {:error, "#{Path.basename(path)}: #{Exception.message(error)}"}
    end
  end

  def parse(%{} = yaml) do
    wrong =
      for {path, rule} <- @required,
          not valid?(get_in(yaml, path), rule),
          do: Enum.join(path, ".")

    hosts = yaml["approved_hosts"]

    wrong =
      if is_list(hosts) and hosts != [] and Enum.all?(hosts, &host?/1),
        do: wrong,
        else: wrong ++ ["approved_hosts"]

    wrong =
      if "zone" not in wrong and not String.starts_with?(yaml["zone"], "#{yaml["region"]}-"),
        do: wrong ++ ["zone, which has to be in the region"],
        else: wrong

    case wrong do
      [] ->
        {:ok,
         %__MODULE__{
           domain: yaml["domain"],
           google_project: yaml["google_project"],
           region: yaml["region"],
           cloudflare_account: yaml["cloudflare"]["account_id"],
           cloudflare_zone: yaml["cloudflare"]["zone_id"],
           google_account: yaml["owner"]["google_account"]
         }}

      wrong ->
        {:error, "These settings are missing or not valid: #{Enum.join(wrong, ", ")}."}
    end
  end

  defp valid?(value, :number), do: is_number(value) and value > 0
  defp valid?(value, %Regex{} = rule), do: is_binary(value) and Regex.match?(rule, value)

  # A leading dot would approve every subdomain of a host.
  defp host?(host),
    do:
      is_binary(host) and Regex.match?(~r/\A[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9-]+)+\z/, host)
end
