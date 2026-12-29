defmodule Controller.Registry do
  @moduledoc "Each project's two image repositories, and who may publish to them."
  alias Controller.Config
  alias Protocol.ClusterState.Project

  @kinds [preview: "previews", release: "releases"]
  @publisher "roles/artifactregistry.writer"

  @doc "Makes sure that both repositories exist and that only the project's own CI can publish to them."
  def ensure(%Config{} = config, %Project{} = project) do
    Enum.reduce_while(@kinds, :ready, fn {kind, _plural}, :ready ->
      case ensure(config, project, kind) do
        :ready -> {:cont, :ready}
        other -> {:halt, other}
      end
    end)
  end

  defp ensure(config, project, kind) do
    id = name(project.name, kind)

    case call(config, :get, "/#{id}") do
      {:ok, %{"labels" => labels}} ->
        if labels["repo-id"] == "#{project.repo_id}",
          do: grant(config, id, member(config, kind, project.repo_id)),
          else: {:error, "The image repository #{id} belongs to an earlier project."}

      {:ok, _unlabeled} ->
        {:error, "The image repository #{id} was not made by Pumphouse."}

      {:error, :not_found} ->
        body = %{format: "DOCKER", labels: %{"repo-id" => "#{project.repo_id}"}}
        with {:ok, _operation} <- call(config, :post, "?repositoryId=#{id}", body), do: :pending

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp grant(config, id, member) do
    wanted = [%{"role" => @publisher, "members" => [member]}]

    with {:ok, policy} <- call(config, :get, "/#{id}:getIamPolicy") do
      if policy["bindings"] == wanted do
        :ready
      else
        body = %{policy: %{bindings: wanted, etag: policy["etag"]}}
        with {:ok, _policy} <- call(config, :post, "/#{id}:setIamPolicy", body), do: :ready
      end
    end
  end

  defp member(config, kind, repo_id) do
    "principalSet://iam.googleapis.com/#{config.identity_pool}/attribute.#{kind}/#{repo_id}"
  end

  @doc "Deletes both repositories with their images and permissions. Answers `:removed` once they are gone."
  def remove(%Config{} = config, project) when is_binary(project) do
    results =
      for {kind, _plural} <- @kinds do
        case call(config, :delete, "/#{name(project, kind)}") do
          {:error, :not_found} -> :removed
          {:ok, _operation} -> :pending
          {:error, reason} -> {:error, reason}
        end
      end

    cond do
      error = Enum.find(results, &match?({:error, _}, &1)) -> error
      :pending in results -> :pending
      true -> :removed
    end
  end

  @doc """
  Deletes every image that a change published. CI names each image after its change and commit.
  An image that another change also published only loses its names.
  """
  def remove_images(%Config{} = config, project, change)
      when is_binary(project) and is_binary(change) do
    package = "/#{name(project, :preview)}/packages/web"

    case call(config, :get, "#{package}/versions?view=FULL&pageSize=1000") do
      {:error, :not_found} ->
        :removed

      {:error, reason} ->
        {:error, reason}

      {:ok, body} ->
        for(
          version <- Map.get(body, "versions", []),
          do: remove(config, package, version, change)
        )
        |> Enum.find(:removed, &(&1 != :kept))
    end
  end

  defp remove(config, package, version, change) do
    tags = for tag <- version["relatedTags"] || [], do: last(tag["name"])
    {own, others} = Enum.split_with(tags, &String.starts_with?(&1, change <> "-"))

    paths =
      case {own, others} do
        {[], _} -> []
        {_, []} -> ["#{package}/versions/#{last(version["name"])}?force=true"]
        {own, _} -> Enum.map(own, &"#{package}/tags/#{&1}")
      end

    Enum.reduce(paths, :kept, fn path, result ->
      case call(config, :delete, path) do
        {:error, reason} when reason != :not_found -> {:error, reason}
        _ -> if result == :kept, do: :pending, else: result
      end
    end)
  end

  defp last(name), do: name |> String.split("/") |> List.last()
  defp name(project, kind), do: "p-#{project}-#{Keyword.fetch!(@kinds, kind)}"

  defp call(config, method, path, body \\ nil) do
    base =
      "#{config.registry_url}/projects/#{config.google_project}/locations/#{config.region}/repositories"

    with {:ok, token} <- access_token(config) do
      options = [
        method: method,
        url: base <> path,
        auth: {:bearer, token},
        retry: false,
        receive_timeout: 20_000
      ]

      case Req.request(if body, do: options ++ [json: body], else: options) do
        {:ok, %{status: status, body: body}} when status in 200..299 ->
          {:ok, body}

        {:ok, %{status: 404}} ->
          {:error, :not_found}

        {:ok, %{status: status, body: body}} ->
          {:error, "Artifact Registry: #{status} #{message(body)}"}

        {:error, error} ->
          {:error, "Artifact Registry: #{Exception.message(error)}"}
      end
    end
  end

  defp message(%{"error" => %{"message" => message}}) when is_binary(message), do: message
  defp message(_body), do: ""

  # The metadata server keeps its own copy of the token, so this does not.
  defp access_token(config) do
    url =
      config.metadata_url <>
        "/computeMetadata/v1/instance/service-accounts/default/token"

    case Req.get(url, headers: [{"metadata-flavor", "Google"}], retry: false) do
      {:ok, %{status: 200, body: %{"access_token" => token}}} -> {:ok, token}
      _ -> {:error, "The metadata server did not give out a token."}
    end
  end
end
