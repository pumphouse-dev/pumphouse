defmodule Controller.Rules do
  @moduledoc """
  The last check before a request leaves for the cluster. An object must be of a known kind, in
  a namespace that kind belongs in, and a pod must be sandboxed and hold no credentials.
  """
  alias Controller.Config
  alias Controller.Templates.Project

  @project ~r/\Ap-[a-z][a-z0-9-]{2,39}-(preview|staging|production)\z/
  @run ~r/\Arun-[0-9]+-(sandbox|runner|in|out)\z/
  @preview ~r/\Apreview-[0-9]{4,6}\z/

  def check(%{kind: kind, metadata: metadata} = object, %Config{} = config) do
    with :ok <- place(kind, metadata[:namespace], metadata.name), do: contents(object, config)
  end

  def check_delete(kind, namespace, name) do
    # The table of routes is always replaced and never removed.
    if kind == "ConfigMap",
      do: refuse("#{kind} #{name} cannot be deleted"),
      else: place(kind, namespace, name)
  end

  defp place(kind, namespace, name) do
    allowed =
      case {kind, namespace} do
        {"Namespace", nil} ->
          name =~ @project

        {"ConfigMap", "edge"} ->
          name == "routes"

        {kind, "runs"} when kind in ["Pod", "NetworkPolicy"] ->
          name =~ @run

        {kind, "p-" <> _} when kind in ["ResourceQuota", "NetworkPolicy"] ->
          namespace =~ @project and name == "project"

        {kind, "p-" <> _} when kind in ["Deployment", "Service"] ->
          namespace =~ @project and
            if(String.ends_with?(namespace, "-preview"),
              do: name =~ @preview,
              else: name == Project.site_name()
            )

        _ ->
          false
      end

    if allowed, do: :ok, else: refuse("#{kind} #{namespace}/#{name} is outside the templates")
  end

  defp contents(%{kind: "Pod", spec: spec}, config) do
    pod(spec, [config.sandbox_image, config.runner_image])
  end

  defp contents(%{kind: "Deployment", metadata: %{namespace: namespace}, spec: spec}, config) do
    project = namespace |> String.replace_prefix("p-", "") |> String.replace(~r/-[a-z]+\z/, "")
    images = if String.ends_with?(namespace, "-preview"), do: "previews", else: "releases"
    prefix = "#{Config.registry_host(config)}/p-#{project}-#{images}/web@sha256:"
    [%{image: image}] = spec.template.spec.containers

    if String.starts_with?(image, prefix),
      do: pod(spec.template.spec, [image]),
      else: refuse("the image does not belong to the project")
  end

  defp contents(_object, _config), do: :ok

  defp pod(spec, images) do
    [container] = spec.containers

    cond do
      spec.runtimeClassName != "gvisor" -> refuse("a pod must run under gVisor")
      spec.automountServiceAccountToken -> refuse("a pod cannot have Kubernetes credentials")
      not spec.securityContext.runAsNonRoot -> refuse("a pod cannot run as root")
      container.securityContext.allowPrivilegeEscalation -> refuse("a pod cannot gain privileges")
      container.securityContext.capabilities != %{drop: ["ALL"]} -> refuse("a pod has privileges")
      container.image not in images -> refuse("the image is not allowed")
      true -> :ok
    end
  end

  defp refuse(reason), do: {:error, "The controller refused this because #{reason}."}
end
