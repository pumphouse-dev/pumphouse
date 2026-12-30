defmodule PumphouseWeb.Api.GitHubEventController do
  use PumphouseWeb, :json_controller
  alias Pumphouse.Webhooks

  def create(conn, _params) do
    event = conn |> get_req_header("x-github-event") |> List.first("")
    Webhooks.handle(event, conn.body_params)
    send_resp(conn, 204, "")
  end
end

defmodule PumphouseWeb.Api.ResultController do
  use PumphouseWeb, :json_controller
  alias Pumphouse.{Changes, CI, Projects}
  alias Pumphouse.Changes.Change

  def create(conn, %{"project" => name, "change" => label}) do
    claims = conn.assigns.claims

    with {:ok, result} <- decode(conn, Protocol.CiResult),
         %{} = project <- Projects.get(name),
         :ok <- CI.authorize(claims, project, "changes/" <> label, result.commit),
         %Change{} = change <- Changes.get(project, label),
         {run_id, ""} <- Integer.parse(claims["run_id"] || "") do
      CI.record(project, change, result, run_id)
      send_resp(conn, 204, "")
    else
      {:error, reason} -> error(conn, 403, reason)
      _ -> error(conn, 404, "no such change")
    end
  end
end

defmodule PumphouseWeb.Api.ReleaseController do
  use PumphouseWeb, :json_controller
  alias Pumphouse.{CI, Projects, Releases}

  # A valid report for a commit that has no release is recorded, and changes nothing else.
  def update(conn, %{"project" => name, "release" => release}) do
    claims = conn.assigns.claims

    with {:ok, %Protocol.CiResult{commit: commit} = result} <- decode(conn, Protocol.CiResult),
         %{} = project <- Projects.get(name),
         :ok <- CI.authorize(claims, project, "main", commit),
         true <- names?(project, release, commit),
         {run_id, ""} <- Integer.parse(claims["run_id"] || "") do
      CI.record(project, nil, result, run_id)
      send_resp(conn, 204, "")
    else
      {:error, reason} -> error(conn, 403, reason)
      _ -> error(conn, 404, "no such release")
    end
  end

  # A CI job knows its commit, but not the number that the release got.
  defp names?(_project, commit, commit), do: true

  defp names?(project, number, commit),
    do: match?(%{commit: ^commit}, Releases.get(project, number))
end

defmodule PumphouseWeb.Api.RunController do
  use PumphouseWeb, :json_controller
  alias Pumphouse.{GitHub, Projects, Runs}

  def show(conn, _params) do
    conn = fetch_query_params(conn)

    case Runs.describe(conn.assigns.run, conn.query_params["history"] == "true") do
      {:ok, run} -> message(conn, run)
      {:error, reason} -> error(conn, 503, reason)
    end
  end

  def update(conn, _params) do
    with {:ok, update} <- decode(conn, Protocol.RunUpdate),
         {:stored, :ok} <- {:stored, Runs.update(conn.assigns.run, update)} do
      send_resp(conn, 204, "")
    else
      {:error, reason} -> error(conn, 422, reason)
      {:stored, {:error, reason}} -> error(conn, 503, reason)
    end
  end

  def github_token(conn, _params) do
    case GitHub.runner_token(Projects.repo(conn.assigns.run.project)) do
      {:ok, %{token: token, expires_at: expires_at}} ->
        message(conn, 201, %Protocol.GitHubToken{token: token, expires_at: expires_at})

      {:error, _reason} ->
        error(conn, 503, "GitHub did not issue a token")
    end
  end

  def token(conn, _params), do: message(conn, 201, Runs.renew_token(conn.assigns.run))
end

defmodule PumphouseWeb.Api.ClusterStateController do
  use PumphouseWeb, :json_controller
  alias Pumphouse.Cluster

  def show(conn, _params), do: message(conn, Cluster.desired())

  def update(conn, _params) do
    case decode(conn, Protocol.ClusterReport) do
      {:ok, report} -> message(conn, Cluster.report(report))
      {:error, reason} -> error(conn, 422, reason)
    end
  end
end

defmodule PumphouseWeb.Api.InstallationController do
  use PumphouseWeb, :json_controller
  alias Pumphouse.{Installation, Releases}
  alias Pumphouse.Runs.Scheduler

  def show(conn, _params), do: message(conn, Installation.describe())

  def update(conn, _params) do
    case decode(conn, Protocol.InstallationUpdate) do
      {:ok, %Protocol.InstallationUpdate{state: :going_offline}} ->
        Scheduler.pause()
        message(conn, Installation.describe())

      {:ok, %Protocol.InstallationUpdate{state: :coming_back}} ->
        Releases.came_back()
        message(conn, Installation.describe())

      {:error, reason} ->
        error(conn, 422, reason)
    end
  end
end

defmodule PumphouseWeb.Api.ProjectController do
  use PumphouseWeb, :json_controller
  alias Pumphouse.Projects

  def delete(conn, %{"project" => name}) do
    with %{} = project <- Projects.get(name),
         :ok <- Projects.delete_for_owner_command(project, conn.body_params["confirm"]) do
      send_resp(conn, 202, "")
    else
      nil -> error(conn, 404, "There is no project named #{name}.")
      {:error, reason} -> error(conn, 422, reason)
    end
  end
end
