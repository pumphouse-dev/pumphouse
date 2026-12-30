defmodule PumphouseWeb.Load do
  @moduledoc "Finds whatever in a project a URL names. Anything that does not exist leads back to the projects page."
  import Phoenix.LiveView
  alias Pumphouse.{Changes, Projects, Releases, Reviews, Runs}
  alias Pumphouse.Changes.Change

  def project(socket, name, continue) when is_binary(name) and is_function(continue, 2) do
    case Projects.get(name) do
      nil -> missing(socket, "There is no such project.")
      project -> {:ok, continue.(socket, project)}
    end
  end

  def change(socket, %{"project" => name, "change" => label}, continue)
      when is_function(continue, 2) do
    with %{} = project <- Projects.get(name),
         %Change{} = change <- Changes.get(project, label) do
      {:ok, continue.(socket, change)}
    else
      nil -> missing(socket, "There is no such change.")
    end
  end

  def run(socket, %{"run" => id} = params, continue) when is_function(continue, 3) do
    with %{} = project <- Projects.get(params["project"]),
         %Change{} = change <- Changes.get(project, params["change"]),
         {id, ""} <- Integer.parse(id),
         %Runs.Run{} = run <- Runs.get(change, id) do
      {:ok, continue.(socket, change, run)}
    else
      _ -> missing(socket, "There is no such run.")
    end
  end

  def review(socket, %{"review" => id} = params, continue) when is_function(continue, 3) do
    with %{} = project <- Projects.get(params["project"]),
         %Change{} = change <- Changes.get(project, params["change"]),
         {id, ""} <- Integer.parse(id),
         %Reviews.Review{} = review <- Reviews.get(change, id) do
      {:ok, continue.(socket, change, review)}
    else
      _ -> missing(socket, "There is no such review.")
    end
  end

  def release(socket, %{"project" => name, "release" => number}, continue)
      when is_function(continue, 2) do
    with %{} = project <- Projects.get(name),
         %Releases.Release{} = release <- Releases.get(project, number) do
      {:ok, continue.(socket, release)}
    else
      nil -> missing(socket, "There is no such release.")
    end
  end

  def environment(socket, %{"project" => name, "environment" => environment}, continue)
      when is_function(continue, 3) do
    with %{} = project <- Projects.get(name),
         kind when kind != nil <- kind(environment) do
      {:ok, continue.(socket, project, kind)}
    else
      nil -> missing(socket, "There is no such environment.")
    end
  end

  # A preview is an environment of its change, and has its page there.
  defp kind("staging"), do: :staging
  defp kind("production"), do: :production
  defp kind(_other), do: nil

  defp missing(socket, message),
    do: {:ok, socket |> put_flash(:error, message) |> redirect(to: "/projects")}

  @doc "Reads a change again after something happened to it, or nil if its project is gone."
  def reload(%Change{} = change) do
    case Projects.get(change.project.name) do
      nil -> nil
      project -> Changes.get(project, Change.label(change))
    end
  end

  @doc "Loads a release again after something happened in its project, or leaves the page if it is gone."
  def again(%{assigns: %{release: release}} = socket, load) when is_function(load, 2) do
    with %{} = project <- Projects.get(release.project.name),
         %Releases.Release{} = release <- Releases.get(project, "#{release.number}") do
      load.(socket, release)
    else
      nil -> push_navigate(socket, to: "/projects")
    end
  end

  def release_crumbs(%Releases.Release{project: project, number: number}, rest \\ []) do
    base = "/projects/#{project.name}"
    [{project.name, base}, {"Release #{number}", "#{base}/releases/#{number}"}] ++ rest
  end

  def create_change(socket, %{"text" => text}) when is_binary(text) do
    %{actor: actor, project: project} = socket.assigns

    case Changes.create(actor, Projects.get(project.name) || project, text) do
      {:ok, change} ->
        {:noreply,
         push_navigate(socket, to: "/projects/#{project.name}/changes/#{Change.label(change)}")}

      {:error, reason} ->
        {:noreply, refused(socket, reason)}
    end
  end

  @doc "Empties a form after its text was accepted. A refused text stays, so it can be corrected."
  def reset_form(socket, id) when is_binary(id), do: push_event(socket, "reset", %{id: id})

  @doc """
  Handles a decision on a gate. The commit comes from the page, so a page that is out of date
  cannot approve something newer.
  """
  def decide(socket, "approve", gate, %{"commit" => commit}) when is_binary(commit),
    do:
      decided(socket, Changes.approve(socket.assigns.actor, socket.assigns.change, gate, commit))

  def decide(socket, "reject", gate, %{"commit" => commit, "text" => comment})
      when is_binary(commit) and is_binary(comment) do
    %{actor: actor, change: change} = socket.assigns
    decided(socket, Changes.reject(actor, change, gate, commit, comment))
  end

  defp decided(socket, {:ok, decision}) do
    change = socket.assigns.change
    socket = if text = explain(decision), do: put_flash(socket, :info, text), else: socket
    path = "/projects/#{change.project.name}/changes/#{Change.label(change)}"
    {:noreply, push_navigate(socket, to: path)}
  end

  defp decided(socket, {:error, reason}), do: {:noreply, refused(socket, reason)}

  defp explain(:approved), do: nil
  defp explain(:rejected), do: nil

  defp explain(:rebasing),
    do:
      "The branch is being moved onto the latest main. Your approval counts once that is done, unless main has changed the same files."

  defp explain(:rechecking),
    do:
      "Main has moved, so the branch is being moved onto it. You can approve once the tests, preview, and review have finished again."

  def refused(socket, :forbidden), do: put_flash(socket, :error, "You cannot do that.")
  def refused(socket, reason) when is_binary(reason), do: put_flash(socket, :error, reason)

  def crumbs(%Change{project: project} = change, rest \\ []) do
    base = "/projects/#{project.name}"
    label = Change.label(change)

    [{project.name, base}, {label, "#{base}/changes/#{label}"}] ++
      Enum.map(rest, fn {name, path} -> {name, "#{base}/changes/#{label}/#{path}"} end)
  end
end
