defmodule Cli.Fake do
  @moduledoc "A pretend installation: its offline setting, its cluster, its app, and every command that was run."
  alias Cli.{Settings, World}

  def settings do
    root = Path.expand("../../../..", __DIR__)
    {:ok, yaml} = YamlElixir.read_from_file(Path.join(root, "installation.example.yaml"))
    {:ok, settings} = Settings.parse(yaml)
    settings
  end

  def world(fields \\ []) do
    state =
      Map.merge(
        %{
          # The offline setting: a value, nil if it was never set, or :broken if it cannot be read.
          setting: "online",
          namespace: true,
          fail_open: true,
          cluster: true,
          app: :healthy,
          active_runs: 0,
          runs_stop_after: 0,
          # The sites of each project that are not healthy.
          unhealthy: %{},
          projects: %{},
          failures: 0,
          # How many requests the app fails to answer once the controller is running.
          unanswered: 0,
          replicas: %{
            "app" => 1,
            "edge" => 1,
            "egress" => 1,
            "controller" => 1,
            "p-shop-preview" => 1
          },
          run_pods: 0,
          # How many times the cluster is asked before it can mount secrets.
          mounts_after: 0,
          # How many times Google says that it was asked too often.
          rate_limited: 0,
          answers: [],
          log: []
        },
        Map.new(fields)
      )

    {:ok, fake} = Agent.start_link(fn -> state end)

    {fake,
     %World{
       settings: settings(),
       root: Path.expand("../../../..", __DIR__),
       run: fn command, _options -> act(fake, &command(command, &1)) end,
       say: fn text -> act(fake, &{:ok, %{&1 | log: [{:say, text} | &1.log]}}) end,
       ask: fn _question -> act(fake, &{hd(&1.answers), %{&1 | answers: tl(&1.answers)}}) end,
       env: &if(&1 == "CLOUDFLARE_API_TOKEN", do: "token"),
       sleep: fn time -> act(fake, &{:ok, %{&1 | log: [{:sleep, time} | &1.log]}}) end,
       forward: fn _world ->
         case get(fake).app do
           :stopped -> {:error, "The app has no running pod."}
           _ -> {:ok, "http://app", fn -> :ok end}
         end
       end,
       http: [plug: &request(fake, &1)]
     }}
  end

  def get(fake), do: Agent.get(fake, & &1)
  def log(fake), do: Enum.reverse(get(fake).log)
  def said(fake), do: for({:say, text} <- log(fake), do: text) |> Enum.join("\n")
  defp act(fake, function), do: Agent.get_and_update(fake, function)

  defp request(fake, conn) do
    {:ok, body, conn} = Plug.Conn.read_body(conn)
    {status, reply} = act(fake, &answer(conn.host, conn.method, conn.path_info, body, &1))
    conn = Plug.Conn.put_status(conn, status)

    if is_binary(reply),
      do: Plug.Conn.send_resp(conn, status, reply),
      else: Req.Test.json(conn, reply)
  end

  defp answer("api.cloudflare.com", method, path, body, state) do
    case {method, Enum.drop(path, 2)} do
      {_, _} when state.setting == :broken ->
        {{500, %{}}, state}

      {"GET", ["accounts", _, "storage", "kv", "namespaces"]} ->
        found = if state.namespace, do: [%{id: "kv", title: "pumphouse-settings"}], else: []
        {{200, %{result: found}}, state}

      {"GET", ["accounts", _, "storage", "kv", "namespaces", "kv", "values", "state"]} ->
        if state.setting, do: {{200, state.setting}, state}, else: {{404, %{}}, state}

      {"PUT", ["accounts", _, "storage", "kv", "namespaces", "kv", "values", "state"]} ->
        {{200, %{}}, %{state | setting: body, log: [{:setting, body} | state.log]}}

      {"GET", ["zones", _, "workers", "routes"]} ->
        routes =
          for pattern <- ["a/*", "*.a/*"],
              do: %{
                id: "r",
                pattern: pattern,
                script: "pumphouse",
                request_limit_fail_open: state.fail_open
              }

        {{200, %{result: routes}}, state}

      {"PUT", ["zones", _, "workers", "routes", "r"]} ->
        {{200, %{}}, %{state | fail_open: JSON.decode!(body)["request_limit_fail_open"]}}
    end
  end

  defp answer("app", _method, _path, _body, %{app: app} = state) when app != :healthy,
    do: {{500, %{}}, state}

  defp answer("app", "GET", _, _, %{unanswered: n, replicas: %{"controller" => 1}} = state)
       when n > 0,
       do: {{500, %{}}, %{state | unanswered: n - 1}}

  defp answer("app", "PATCH", ["api", "installation"], body, state) do
    event =
      case JSON.decode!(body) do
        %{"state" => "going_offline"} -> :runs_stopped
        %{"state" => "coming_back"} -> :came_back
      end

    {{200, installation(state)}, %{state | log: [event | state.log]}}
  end

  defp answer("app", "GET", ["api", "installation"], _body, state) do
    # Runs end, and projects that are being deleted go away, a little at a time.
    state =
      if state.runs_stop_after > 0,
        do: %{state | runs_stop_after: state.runs_stop_after - 1},
        else: if(:runs_stopped in state.log, do: %{state | active_runs: 0}, else: state)

    deleting = for {name, :deleting} <- state.projects, do: name

    state =
      cond do
        deleting == [] -> state
        state.failures > 0 -> %{state | failures: state.failures - 1}
        true -> %{state | projects: Map.drop(state.projects, deleting)}
      end

    {{200, installation(state)}, state}
  end

  defp answer("app", "DELETE", ["api", "projects", name], body, state) do
    %{"confirm" => ^name} = JSON.decode!(body)
    log = [{:deleted, name} | state.log]
    {{202, %{}}, %{state | projects: Map.put(state.projects, name, :deleting), log: log}}
  end

  defp installation(state) do
    projects =
      for {name, project_state} <- state.projects do
        %{
          name: name,
          state: project_state,
          unhealthy_previews: [],
          unhealthy_sites: Map.get(state.unhealthy, name, []),
          error: if(project_state == :deleting and state.failures > 0, do: "GitHub answered 500")
        }
      end

    %{healthy: true, active_runs: state.active_runs, projects: projects}
  end

  defp command(command, state) do
    state = %{state | log: [{:run, Enum.join(command, " ")} | state.log]}
    command(command, state, nil)
  end

  defp command(["gcloud", "auth" | _], state, _), do: {{:ok, "token"}, state}

  defp command(["gcloud", "billing" | _], state, _) do
    if state.rate_limited > 0,
      do:
        {{:error, "response: <{'status': 429}>"}, %{state | rate_limited: state.rate_limited - 1}},
      else: {{:ok, "billingAccounts/A"}, state}
  end

  defp command(["gcloud", "container", "clusters", "list" | _], state, _),
    do: {{:ok, if(state.cluster, do: "pumphouse", else: "")}, state}

  defp command(
         ["kubectl", "scale", "deployment", "--all", "--namespace=" <> namespace, n],
         state,
         _
       ) do
    "--replicas=" <> count = n
    {{:ok, ""}, put_in(state.replicas[namespace], String.to_integer(count))}
  end

  defp command(["kubectl", "get", "namespaces" | _], state, _) do
    names = for "p-" <> _ = name <- Map.keys(state.replicas), do: "namespace/" <> name
    {{:ok, Enum.join(names, "\n")}, state}
  end

  defp command(["kubectl", "get", "customresourcedefinition/" <> _ | _], state, _) do
    if state.mounts_after > 0,
      do: {{:error, "not found"}, %{state | mounts_after: state.mounts_after - 1}},
      else: {{:ok, ""}, state}
  end

  defp command(["kubectl", "delete", "pods", "--all", "--namespace=runs"], state, _),
    do: {{:ok, ""}, %{state | run_pods: 0}}

  defp command(_other, state, _), do: {{:ok, ""}, state}
end
