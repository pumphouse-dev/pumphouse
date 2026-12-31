defmodule Controller.Kube do
  @moduledoc "The few Kubernetes calls that the controller needs. Every write has to pass `Controller.Rules`."
  alias Controller.{Config, Rules}

  @paths %{
    "Namespace" => {"/api/v1", nil, "namespaces"},
    "Pod" => {"/api/v1", :namespaced, "pods"},
    "Service" => {"/api/v1", :namespaced, "services"},
    "ConfigMap" => {"/api/v1", :namespaced, "configmaps"},
    "ResourceQuota" => {"/api/v1", :namespaced, "resourcequotas"},
    "Deployment" => {"/apis/apps/v1", :namespaced, "deployments"},
    "NetworkPolicy" => {"/apis/networking.k8s.io/v1", :namespaced, "networkpolicies"}
  }

  @doc "Lists objects that match a label selector, in one namespace or in all of them."
  def list(%Config{} = config, kind, namespace, selector)
      when is_binary(kind) and is_binary(selector) do
    path = "#{path(kind, namespace)}?labelSelector=#{URI.encode_www_form(selector)}&limit=2000"

    with {:ok, %{"items" => items}} <- call(config, :get, path), do: {:ok, items}
  end

  def get(%Config{} = config, kind, namespace, name),
    do: call(config, :get, path(kind, namespace) <> "/" <> name)

  @doc "Creates an object, or changes it to match. Applying the same object again changes nothing."
  def apply(%Config{} = config, %{kind: kind, metadata: %{name: name} = metadata} = object) do
    with :ok <- Rules.check(object, config),
         {:error, :not_found} <-
           call(
             config,
             :patch,
             "#{path(kind, metadata[:namespace])}/#{name}?fieldManager=pumphouse&force=true",
             "application/apply-patch+yaml",
             object
           ) do
      {:error, "Kubernetes: 404 The namespace of #{kind} #{name} does not exist."}
    end
  end

  @doc "Adds an annotation to a sandbox, which is otherwise never changed."
  def annotate_sandbox(%Config{} = config, name, annotation, value) do
    with :ok <- Rules.check_delete("Pod", "runs", name) do
      call(
        config,
        :patch,
        "#{path("Pod", "runs")}/#{name}",
        "application/merge-patch+json",
        %{metadata: %{annotations: %{annotation => value}}}
      )
    end
  end

  def delete(%Config{} = config, kind, namespace, name) do
    with :ok <- Rules.check_delete(kind, namespace, name) do
      case call(config, :delete, path(kind, namespace) <> "/" <> name) do
        {:error, :not_found} -> :ok
        {:ok, _} -> :ok
        {:error, reason} -> {:error, reason}
      end
    end
  end

  defp path(kind, namespace) do
    case Map.fetch!(@paths, kind) do
      {base, nil, plural} -> "#{base}/#{plural}"
      {base, :namespaced, plural} when is_nil(namespace) -> "#{base}/#{plural}"
      {base, :namespaced, plural} -> "#{base}/namespaces/#{namespace}/#{plural}"
    end
  end

  defp call(config, method, path, content_type \\ nil, body \\ nil) do
    options = [
      method: method,
      url: config.kube_url <> path,
      auth: {:bearer, config.kube_folder |> Path.join("token") |> File.read!() |> String.trim()},
      retry: false,
      receive_timeout: 20_000,
      connect_options: [
        transport_opts: [cacertfile: Path.join(config.kube_folder, "ca.crt")]
      ]
    ]

    options =
      if body,
        do: options ++ [headers: [{"content-type", content_type}], body: JSON.encode!(body)],
        else: options

    case Req.request(options) do
      {:ok, %{status: status, body: body}} when status in 200..299 -> {:ok, body}
      {:ok, %{status: 404}} -> {:error, :not_found}
      {:ok, %{status: status, body: body}} -> {:error, "Kubernetes: #{status} #{message(body)}"}
      {:error, error} -> {:error, "Kubernetes: #{Exception.message(error)}"}
    end
  end

  defp message(%{"message" => message}) when is_binary(message), do: message
  defp message(_body), do: ""
end
