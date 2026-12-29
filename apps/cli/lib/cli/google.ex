defmodule Cli.Google do
  @moduledoc "Google Cloud calls that Terraform should not make, mostly because they carry the owner's secrets."
  alias Cli.{KeyWrap, World}

  @services ~w(artifactregistry billingbudgets cloudbilling cloudbuild cloudkms cloudresourcemanager
    compute container iam iamcredentials secretmanager serviceusage storage sts)

  def bucket(%World{settings: settings}), do: "#{settings.google_project}-pumphouse-state"

  def enable_services(%World{} = world) do
    services = for name <- @services, do: name <> ".googleapis.com"

    with {:ok, enabled} <-
           gcloud(world, ["services", "list", "--enabled", "--format=value(config.name)"]) do
      case services -- String.split(enabled) do
        [] -> :ok
        missing -> with {:ok, _} <- gcloud(world, ["services", "enable" | missing]), do: :ok
      end
    end
  end

  @doc "Creates the bucket for Terraform's state, which holds secrets, so only the owner can open it."
  def state_bucket(%World{settings: settings} = world) do
    name = "gs://" <> bucket(world)
    describe = ["storage", "buckets", "describe", name, "--format=value(name)"]

    with {:error, _missing} <- gcloud(world, describe),
         {:ok, _} <-
           gcloud(world, [
             "storage",
             "buckets",
             "create",
             name,
             "--location=#{settings.region}",
             "--uniform-bucket-level-access",
             "--public-access-prevention"
           ]),
         {:ok, _} <- gcloud(world, ["storage", "buckets", "update", name, "--versioning"]) do
      own_bucket(world, name)
    else
      {:ok, _exists} -> own_bucket(world, name)
      {:error, reason} -> {:error, reason}
    end
  end

  # A new bucket lets every viewer and editor of the project in, so its rules are replaced.
  defp own_bucket(%World{settings: settings} = world, name) do
    wanted = [
      %{"role" => "roles/storage.admin", "members" => ["user:" <> settings.google_account]}
    ]

    with {:ok, text} <-
           gcloud(world, ["storage", "buckets", "get-iam-policy", name, "--format=json"]),
         {:ok, policy} <- JSON.decode(text) do
      if policy["bindings"] == wanted do
        :ok
      else
        path =
          Path.join(
            System.tmp_dir!(),
            "policy-#{Base.url_encode64(:crypto.strong_rand_bytes(9))}"
          )

        File.write!(path, JSON.encode!(%{bindings: wanted, etag: policy["etag"]}))
        result = gcloud(world, ["storage", "buckets", "set-iam-policy", name, path])
        File.rm(path)
        with {:ok, _} <- result, do: :ok
      end
    end
  end

  def billing_account(%World{settings: settings} = world) do
    with {:ok, name} <-
           gcloud(world, [
             "billing",
             "projects",
             "describe",
             settings.google_project,
             "--format=value(billingAccountName)"
           ]) do
      case name do
        "billingAccounts/" <> id -> {:ok, id}
        _ -> {:error, "The Google Cloud project has no billing account."}
      end
    end
  end

  @owner_secrets [
    {"gemini-api-key", "GEMINI_API_KEY", "Gemini API key"},
    {"github-oauth-client-secret", "GITHUB_OAUTH_CLIENT_SECRET",
     "GitHub OAuth app's client secret"},
    {"github-webhook-secret", "GITHUB_APP_WEBHOOK_SECRET", "GitHub App's webhook secret"}
  ]

  @doc "Sends any of the owner's secrets that is missing straight to Secret Manager."
  def owner_secrets(%World{settings: settings} = world) do
    each(@owner_secrets, fn {name, variable, description} ->
      base =
        "https://secretmanager.googleapis.com/v1/projects/#{settings.google_project}/secrets/#{name}"

      with {:ok, body} <- call(world, :get, "#{base}/versions?filter=state:ENABLED&pageSize=1") do
        if (body["versions"] || []) == [] do
          value = from_owner(world, variable, description)
          data = %{payload: %{data: Base.encode64(value)}}
          with {:ok, _} <- call(world, :post, base <> ":addVersion", data), do: :ok
        else
          :ok
        end
      end
    end)
  end

  defp from_owner(world, variable, description) do
    case world.env.(variable) do
      value when value in [nil, ""] -> world.ask_secret.("#{description}: ")
      value -> value
    end
  end

  @kms "https://cloudkms.googleapis.com/v1/"

  @doc "Finds the version of the GitHub App's key that signs, and imports the owner's key if there is none."
  def signing_key(%World{} = world, key, key_ring) when is_binary(key) and is_binary(key_ring) do
    with {:ok, nil} <- enabled_version(world, key),
         {:ok, der} <- private_key(world),
         {:ok, job} <- import_job(world, key_ring) do
      world.say.("Importing the GitHub App's private key into Cloud KMS.")
      wrapped = KeyWrap.wrap(der, job["publicKey"]["pem"])

      body = %{
        algorithm: "RSA_SIGN_PKCS1_2048_SHA256",
        importJob: job["name"],
        wrappedKey: Base.encode64(wrapped)
      }

      with {:ok, %{"name" => name}} <-
             call(world, :post, @kms <> key <> "/cryptoKeyVersions:import", body),
           {:ok, _} <- wait(world, name, "ENABLED"),
           do: {:ok, name}
    end
  end

  defp enabled_version(world, key) do
    with {:ok, body} <-
           call(world, :get, @kms <> key <> "/cryptoKeyVersions?filter=state%3DENABLED") do
      newest =
        Enum.max_by(
          body["cryptoKeyVersions"] || [],
          &(&1["name"] |> String.split("/") |> List.last() |> String.to_integer()),
          fn -> nil end
        )

      {:ok, newest && newest["name"]}
    end
  end

  defp private_key(world) do
    pem =
      case world.env.("GITHUB_APP_PRIVATE_KEY_BASE64") do
        value when value in [nil, ""] ->
          path = world.ask.("Path of the GitHub App's private key (.pem): ")
          File.read(Path.expand(path))

        value ->
          Base.decode64(value, ignore: :whitespace)
      end

    with {:ok, pem} <- pem, {:ok, der} <- KeyWrap.pkcs8(pem) do
      {:ok, der}
    else
      _ -> {:error, "The GitHub App's private key could not be read."}
    end
  end

  defp import_job(world, key_ring) do
    id = "github-app-#{System.system_time(:second)}"
    body = %{importMethod: "RSA_OAEP_3072_SHA256_AES_256", protectionLevel: "SOFTWARE"}

    with {:ok, %{"name" => name}} <-
           call(world, :post, "#{@kms}#{key_ring}/importJobs?importJobId=#{id}", body),
         do: wait(world, name, "ACTIVE")
  end

  defp wait(world, name, state, tries \\ 60) do
    case call(world, :get, @kms <> name) do
      {:ok, %{"state" => ^state} = found} ->
        {:ok, found}

      {:ok, _} when tries > 0 ->
        world.sleep.(2_000)
        wait(world, name, state, tries - 1)

      {:ok, %{"state" => other}} ->
        {:error, "Cloud KMS left the key import in state #{other}."}

      {:error, reason} ->
        {:error, reason}
    end
  end

  def gcloud(%World{settings: settings} = world, arguments, options \\ []) do
    command = ["gcloud" | arguments] ++ ["--project=#{settings.google_project}", "--quiet"]
    patiently(world, command, options, 6)
  end

  # Google limits some calls to a few each minute.
  defp patiently(world, command, options, tries) do
    result = world.run.(command, options)

    if tries > 1 and match?({:error, _}, result) and
         elem(result, 1) =~ ~r/'status': 429|RESOURCE_EXHAUSTED|RATE_LIMIT_EXCEEDED/ do
      world.sleep.(15_000)
      patiently(world, command, options, tries - 1)
    else
      result
    end
  end

  # Error bodies are left out, because a request could be quoted in one.
  defp call(world, method, url, body \\ nil) do
    with {:ok, token} <- world.run.(["gcloud", "auth", "print-access-token"], errors: false) do
      options = [
        method: method,
        url: url,
        auth: {:bearer, token},
        headers: [{"x-goog-user-project", world.settings.google_project}]
      ]

      case World.request(world, if(body, do: options ++ [json: body], else: options)) do
        {:ok, %{status: status, body: body}} when status in 200..299 ->
          {:ok, body}

        {:ok, %{status: status, body: body}} ->
          {:error, "Google answered #{status}: #{message(body)}"}

        {:error, error} ->
          {:error, "Google: #{Exception.message(error)}"}
      end
    end
  end

  defp message(%{"error" => %{"message" => message}}) when is_binary(message), do: message
  defp message(_), do: ""

  @doc "Does something with each item, and stops at the first error."
  def each(items, function) do
    Enum.reduce_while(items, :ok, fn item, :ok ->
      case function.(item) do
        :ok -> {:cont, :ok}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end
end
