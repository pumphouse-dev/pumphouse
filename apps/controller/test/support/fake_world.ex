defmodule Controller.FakeWorld do
  @moduledoc "A small Kubernetes API, Artifact Registry, metadata server, and app, all on one local port."
  @behaviour Plug
  import Plug.Conn

  def start do
    folder =
      Path.join(
        System.tmp_dir!(),
        "controller-" <> Base.url_encode64(:crypto.strong_rand_bytes(9))
      )

    File.mkdir_p!(folder)
    File.write!(folder <> "/token", "kube-token")
    File.write!(folder <> "/app-token", "app-token")
    File.write!(folder <> "/ca.crt", "")

    {:ok, world} =
      Agent.start_link(fn ->
        %{
          objects: %{},
          repositories: %{},
          writes: [],
          reports: [],
          desired: nil,
          tokens: [],
          broken: []
        }
      end)

    server =
      ExUnit.Callbacks.start_supervised!(
        {Bandit, plug: {__MODULE__, world}, port: 0, ip: {127, 0, 0, 1}, startup_log: false}
      )

    {:ok, {_, port}} = ThousandIsland.listener_info(server)
    url = "http://127.0.0.1:#{port}"

    config = %Controller.Config{
      domain: "example.com",
      google_project: "gp",
      google_project_number: "1",
      region: "us-central1",
      identity_pool: "projects/1/locations/global/workloadIdentityPools/github",
      proxy_address: "34.118.224.9",
      sandbox_image: "sandbox@sha256:1",
      runner_image: "runner@sha256:1",
      app_url: url <> "/app",
      kube_url: url <> "/kube",
      registry_url: url <> "/registry",
      metadata_url: url <> "/metadata",
      app_token_file: folder <> "/app-token",
      kube_folder: folder
    }

    {world, config}
  end

  def put(world, key, value), do: Agent.update(world, &Map.put(&1, key, value))
  def get(world, key), do: Agent.get(world, & &1[key])

  @doc "The writes since this was last asked."
  def writes(world),
    do: Agent.get_and_update(world, &{Enum.reverse(&1.writes), %{&1 | writes: []}})

  def report(world), do: world |> get(:reports) |> List.first()

  def object(world, kind, namespace, name), do: get(world, :objects)[{kind, namespace, name}]

  def names(world, kind),
    do: for({{^kind, _, name}, _} <- get(world, :objects), do: name) |> Enum.sort()

  def change(world, kind, namespace, name, changes) do
    Agent.update(world, fn state ->
      update_in(state.objects[{kind, namespace, name}], &merge(&1, changes))
    end)
  end

  def remove(world, kind, namespace, name),
    do:
      Agent.update(world, fn s ->
        %{s | objects: Map.delete(s.objects, {kind, namespace, name})}
      end)

  defp merge(a, b) when is_map(a) and is_map(b),
    do: Map.merge(a, b, fn _, x, y -> merge(x, y) end)

  defp merge(_a, b), do: b

  @impl true
  def init(world), do: world

  @impl true
  def call(conn, world) do
    {:ok, body, conn} = read_body(conn, length: 10_000_000)
    body = if body == "", do: nil, else: JSON.decode!(body)
    conn = fetch_query_params(conn)
    [service | path] = conn.path_info

    {status, reply} =
      Agent.get_and_update(world, fn state ->
        if service in state.broken,
          do: {{500, %{message: "broken", error: %{message: "broken"}}}, state},
          else: answer(service, conn.method, path, conn.query_params, body, state)
      end)

    conn |> put_resp_content_type("application/json") |> send_resp(status, JSON.encode!(reply))
  end

  ## The app

  defp answer("app", "GET", ["api", "cluster-state"], _query, _body, state),
    do: {{200, Protocol.Codec.encode(state.desired)}, state}

  defp answer("app", "PATCH", ["api", "cluster-state"], _query, body, state) do
    {:ok, report} = Protocol.Codec.decode(Protocol.ClusterReport, body)

    ready =
      for %{sandbox: sandbox, runner: :missing, id: id} <- report.runs,
          sandbox in [:ready, :none],
          do: id

    {given, kept} = Enum.split_with(state.tokens, &(&1.run in ready))

    {{200, Protocol.Codec.encode(%Protocol.RunTokens{tokens: given})},
     %{state | reports: [report | state.reports], tokens: kept}}
  end

  ## The metadata server

  defp answer("metadata", "GET", _path, _query, _body, state),
    do: {{200, %{access_token: "google-token"}}, state}

  ## Artifact Registry

  defp answer("registry", method, path, query, body, state) do
    ["projects", "gp", "locations", "us-central1", "repositories" | rest] = path
    registry(method, rest, query, body, state)
  end

  ## Kubernetes

  defp answer("kube", method, path, query, body, state) do
    case kube(path) do
      {kind, namespace, nil} when method == "GET" ->
        {{200, %{items: select(state, kind, namespace, query["labelSelector"])}}, state}

      {kind, namespace, name} ->
        kube(method, {kind, namespace, name}, body, state)
    end
  end

  defp registry("POST", [], %{"repositoryId" => id}, body, state) do
    repository = %{labels: body["labels"], policy: %{"etag" => "e"}, versions: []}

    {{200, %{}},
     %{state | writes: [{:create, id} | state.writes]} |> put_in([:repositories, id], repository)}
  end

  defp registry(method, [id | rest], _query, body, state) do
    {id, action} =
      case String.split(id, ":") do
        [id, action] -> {id, action}
        [id] -> {id, nil}
      end

    case {state.repositories[id], method, action, rest} do
      {nil, _, _, _} ->
        {{404, %{}}, state}

      {found, "GET", nil, []} ->
        {{200, %{labels: found.labels}}, state}

      {_, "DELETE", nil, []} ->
        {{200, %{}},
         %{
           state
           | repositories: Map.delete(state.repositories, id),
             writes: [{:delete, id} | state.writes]
         }}

      {found, "GET", "getIamPolicy", []} ->
        {{200, found.policy}, state}

      {_, "POST", "setIamPolicy", []} ->
        {{200, %{}},
         %{state | writes: [{:grant, id} | state.writes]}
         |> put_in([:repositories, id, :policy], body["policy"])}

      {found, "GET", nil, ["packages", "web", "versions"]} ->
        {{200, %{versions: found.versions}}, state}

      {_, "DELETE", nil, ["packages", "web", "versions", version]} ->
        {{200, %{}},
         update_in(
           state.repositories[id].versions,
           &Enum.reject(&1, fn v -> String.ends_with?(v.name, version) end)
         )}

      {_, "DELETE", nil, ["packages", "web", "tags", tag]} ->
        {{200, %{}},
         update_in(state.repositories[id].versions, fn versions ->
           Enum.map(versions, fn v ->
             %{v | relatedTags: Enum.reject(v.relatedTags, &String.ends_with?(&1.name, tag))}
           end)
         end)}
    end
  end

  @kinds %{
    "namespaces" => "Namespace",
    "pods" => "Pod",
    "services" => "Service",
    "configmaps" => "ConfigMap",
    "resourcequotas" => "ResourceQuota",
    "deployments" => "Deployment",
    "networkpolicies" => "NetworkPolicy"
  }

  defp kube(path) do
    rest =
      case path do
        ["api", "v1" | rest] -> rest
        ["apis", _group, "v1" | rest] -> rest
      end

    case rest do
      ["namespaces", namespace, plural | name] -> {@kinds[plural], namespace, List.first(name)}
      [plural | name] -> {@kinds[plural], nil, List.first(name)}
    end
  end

  defp kube("GET", key, _body, state) do
    if found = state.objects[key], do: {{200, found}, state}, else: {{404, %{}}, state}
  end

  defp kube("PATCH", {kind, _, _} = key, body, state) do
    case List.keyfind(state.broken, kind, 0) do
      {^kind, status, message} -> {{status, %{message: message}}, state}
      nil -> store(key, body, state)
    end
  end

  # Deleting a namespace takes everything in it.
  defp kube("DELETE", {"Namespace", nil, name} = key, _body, state) do
    kept = Map.reject(state.objects, fn {k, _} -> k == key or elem(k, 1) == name end)
    {{200, %{}}, %{state | objects: kept, writes: [{:delete, key} | state.writes]}}
  end

  defp kube("DELETE", key, _body, state) do
    {{200, %{}},
     %{state | objects: Map.delete(state.objects, key), writes: [{:delete, key} | state.writes]}}
  end

  defp select(state, kind, namespace, selector) do
    for {{^kind, found_in, _}, object} <- state.objects,
        namespace == nil or found_in == namespace,
        labels = object["metadata"]["labels"] || %{},
        selected?(selector, labels),
        do: object
  end

  defp selected?(selector, labels) do
    case String.split(selector, "=") do
      [name, value] -> labels[name] == value
      [name] -> Map.has_key?(labels, name)
    end
  end

  defp store(key, body, state) do
    found = state.objects[key]
    generation = (found["metadata"]["generation"] || 0) + 1
    object = merge(found || %{"status" => %{}}, body)
    object = put_in(object["metadata"]["generation"], generation)

    {{200, object},
     %{
       state
       | objects: Map.put(state.objects, key, object),
         writes: [{:apply, key} | state.writes]
     }}
  end
end
