defmodule Controller.Reconciler do
  @moduledoc """
  Compares what should be running with what is, every five seconds, and fixes the difference.
  A failure in one project or run is reported and does not hold up the others.
  """
  use GenServer
  require Logger
  alias Controller.{App, Config, Kube, Registry, Status}
  alias Controller.Templates.{Project, Routes, Run}
  alias Protocol.{ClusterReport, ClusterState}

  @every 5_000
  # Objects that were changed by hand, and the image repositories, are checked less often.
  @recheck_seconds 600
  @managed "managed-by=pumphouse"

  defstruct [:config, repositories: %{}, applied_at: %{}]

  def start_link(%Config{} = config),
    do: GenServer.start_link(__MODULE__, config, name: __MODULE__)

  @impl true
  def init(%Config{} = config), do: {:ok, %__MODULE__{config: config}, {:continue, :tick}}

  @impl true
  def handle_continue(:tick, state), do: tick(state)

  @impl true
  def handle_info(:tick, state), do: tick(state)

  defp tick(state) do
    state = reconcile(state)
    Process.send_after(self(), :tick, @every)
    {:noreply, state}
  end

  @doc "Does one round of work. Runs are cleaned up first, because that has to work without the app."
  def reconcile(%__MODULE__{config: config} = state) do
    with {:ok, run_pods} <- Kube.list(config, "Pod", "runs", "run") do
      runs = by_run(run_pods)
      delete_abandoned_sandboxes(config, runs)

      with {:ok, desired} <- App.desired(config),
           {:ok, current} <- current(config) do
        reconcile(state, desired, current, runs)
      else
        {:error, reason} -> log(state, reason)
      end
    else
      {:error, reason} -> log(state, reason)
    end
  end

  defp log(state, reason) do
    Logger.warning(reason)
    state
  end

  defp reconcile(%{config: config} = state, %ClusterState{} = desired, current, runs) do
    {projects, state} = Enum.map_reduce(desired.projects, state, &project(&1, &2, current))
    {previews, state} = Enum.map_reduce(desired.projects, state, &previews(&1, &2, current))
    {sites, state} = Enum.map_reduce(desired.projects, state, &sites(&1, &2, current))
    state = routes(state, desired)
    remove_old_runs(config, desired, runs)

    report = %ClusterReport{
      projects: projects,
      previews: List.flatten(previews),
      sites: List.flatten(sites),
      runs: Enum.map(desired.runs, &run(config, &1, Map.get(runs, &1.id, %{})))
    }

    case App.report(config, report) do
      {:ok, %{tokens: tokens}} ->
        for token <- tokens, do: start_runner(config, desired, runs, token)
        state

      {:error, reason} ->
        log(state, reason)
    end
  end

  ## The cluster as it is

  defp current(config) do
    kinds = ["Namespace", "ResourceQuota", "NetworkPolicy", "Deployment", "Service", "Pod"]

    Enum.reduce_while(kinds, {:ok, %{}}, fn kind, {:ok, found} ->
      case Kube.list(config, kind, nil, @managed) do
        {:ok, items} -> {:cont, {:ok, Map.put(found, kind, items)}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end

  defp find(current, kind, namespace, name) do
    Enum.find(
      Map.fetch!(current, kind),
      &(&1["metadata"]["name"] == name and &1["metadata"]["namespace"] == namespace)
    )
  end

  ## Applying templates

  # Each object carries a hash of its template, so one that is already right is left alone.
  defp apply_all(state, objects, current) do
    Enum.reduce_while(objects, {:ok, state}, fn object, {:ok, state} ->
      stamped = stamp(object)
      key = {object.kind, object.metadata[:namespace], object.metadata.name}
      existing = find(current, elem(key, 0), elem(key, 1), elem(key, 2))

      if existing["metadata"]["annotations"]["template"] == template(object) and
           recent?(state.applied_at[key]) do
        {:cont, {:ok, state}}
      else
        case Kube.apply(state.config, stamped) do
          {:ok, _} -> {:cont, {:ok, put_in(state.applied_at[key], now())}}
          {:error, reason} -> {:halt, {:error, to_string(reason), state}}
        end
      end
    end)
  end

  defp template(object),
    do: :crypto.hash(:sha256, :erlang.term_to_binary(object, [:deterministic])) |> Base.encode16()

  defp stamp(object) do
    stamped = put_in(object, [:metadata, :annotations], %{template: template(object)})

    # A pod is replaced when this changes, so it leaves out how many pods there are.
    if object.kind == "Deployment",
      do: put_in(stamped, [:spec, :template, :metadata, :annotations], pod_stamp(object)),
      else: stamped
  end

  defp pod_stamp(deployment), do: %{template: template(deployment.spec.template)}

  defp now, do: System.monotonic_time(:second)
  defp recent?(nil), do: false
  defp recent?(time) when is_integer(time), do: now() - time < @recheck_seconds

  ## Projects

  defp project(%ClusterState.Project{deleting: true} = project, state, current) do
    left =
      for name <- Project.namespaces(project.name),
          namespace = find(current, "Namespace", nil, name),
          namespace["metadata"]["labels"]["repo-id"] == "#{project.repo_id}",
          do: {name, namespace}

    errors =
      for {name, namespace} <- left,
          is_nil(namespace["metadata"]["deletionTimestamp"]),
          {:error, reason} <- [Kube.delete(state.config, "Namespace", nil, name)],
          do: reason

    state = update_in(state.repositories, &Map.delete(&1, project.repo_id))

    case {errors, Registry.remove(state.config, project.name)} do
      {[], :removed} when left == [] -> {project_report(project, :removed), state}
      {[], {:error, reason}} -> {project_report(project, :pending, reason), state}
      {[], _} -> {project_report(project, :pending), state}
      {[reason | _], _} -> {project_report(project, :pending, reason), state}
    end
  end

  defp project(%ClusterState.Project{} = project, state, current) do
    with :ok <- not_being_deleted(project, current),
         {:ok, state} <-
           apply_all(state, Project.objects(project, quota_size(project, current)), current),
         {:ready, state} <- repositories(project, state) do
      {project_report(project, :ready), state}
    else
      {:pending, state} -> {project_report(project, :pending), state}
      {:error, reason, state} -> {project_report(project, :pending, reason), state}
      {:error, reason} -> {project_report(project, :pending, reason), state}
    end
  end

  # A quota that shrinks before the old pods are gone would leave no room for the new ones.
  defp quota_size(project, current) do
    namespaces = Project.namespaces(project.name)

    replacing? =
      Enum.any?(
        current["Pod"],
        &(&1["metadata"]["namespace"] in namespaces and
            &1["metadata"]["labels"]["size"] != Atom.to_string(project.size))
      )

    if replacing?, do: List.last(Protocol.SiteSize.all()), else: project.size
  end

  defp not_being_deleted(project, current) do
    if Enum.any?(
         Project.namespaces(project.name),
         &find(current, "Namespace", nil, &1)["metadata"]["deletionTimestamp"]
       ),
       do: {:error, "The project's namespaces are still being deleted."},
       else: :ok
  end

  defp repositories(project, state) do
    if recent?(state.repositories[project.repo_id]) do
      {:ready, state}
    else
      case Registry.ensure(state.config, project) do
        :ready -> {:ready, put_in(state.repositories[project.repo_id], now())}
        :pending -> {:pending, state}
        {:error, reason} -> {:error, reason, state}
      end
    end
  end

  defp project_report(project, project_state, error \\ nil) do
    %ClusterReport.Project{
      name: project.name,
      repo_id: project.repo_id,
      state: project_state,
      error: error
    }
  end

  ## Previews

  defp previews(%ClusterState.Project{deleting: true}, state, _current), do: {[], state}

  defp previews(%ClusterState.Project{} = project, state, current) do
    namespace = Project.namespace(project.name, :preview)
    wanted = MapSet.new(project.previews, & &1.change)

    for kind <- ["Deployment", "Service"],
        %{"metadata" => %{"namespace" => ^namespace} = metadata} <- current[kind],
        metadata["labels"]["change"] not in wanted,
        is_nil(metadata["deletionTimestamp"]),
        do: warn(Kube.delete(state.config, kind, namespace, metadata["name"]))

    {running, state} =
      Enum.map_reduce(project.previews, state, &preview(project, &1, &2, current))

    {running ++ Enum.map(project.closed, &closed(project, &1, state.config, current)), state}
  end

  defp preview(project, preview, state, current) do
    objects = Project.preview(project, preview, state.config)
    mine? = &(&1["metadata"]["labels"]["change"] == preview.change)
    {{preview_state, error}, state} = website(objects, state, current, mine?)

    {%ClusterReport.Preview{
       project: project.name,
       change: preview.change,
       digest: preview.digest,
       state: preview_state,
       error: error && String.slice(error, 0, 4000)
     }, state}
  end

  # Applies a site's objects, and says how its pods are doing.
  defp website([deployment | _] = objects, state, current, mine?) do
    namespace = deployment.metadata.namespace

    case apply_all(state, objects, current) do
      {:ok, state} ->
        pods = Enum.filter(current["Pod"], &(&1["metadata"]["namespace"] == namespace))
        found = find(current, "Deployment", namespace, deployment.metadata.name)
        pods = Enum.filter(pods, mine?)
        wanted = %{deployment: template(deployment), pod: pod_stamp(deployment).template}
        {Status.site(found, pods, wanted, deployment.spec.replicas), state}

      {:error, reason, state} ->
        {{:pending, reason}, state}
    end
  end

  ## Staging and production

  defp sites(%ClusterState.Project{deleting: true}, state, _current), do: {[], state}

  defp sites(%ClusterState.Project{} = project, state, current) do
    Enum.flat_map_reduce([:staging, :production], state, fn kind, state ->
      site(project, kind, Map.fetch!(project, kind), state, current)
    end)
  end

  # A site that should not run is removed, such as one whose first deployment failed.
  defp site(project, kind, nil, state, current) do
    namespace = Project.namespace(project.name, kind)

    for object <- ["Deployment", "Service"],
        %{"metadata" => metadata} <- [find(current, object, namespace, Project.site_name())],
        is_nil(metadata["deletionTimestamp"]),
        do: warn(Kube.delete(state.config, object, namespace, metadata["name"]))

    {[], state}
  end

  defp site(project, kind, %ClusterState.Site{} = site, state, current) do
    objects = Project.site(project, kind, site, state.config)
    {{site_state, error}, state} = website(objects, state, current, fn _pod -> true end)

    report = %ClusterReport.Site{
      project: project.name,
      environment: kind,
      deployment: site.deployment,
      state: site_state,
      error: error && String.slice(error, 0, 4000)
    }

    {[report], state}
  end

  defp closed(project, change, config, current) do
    namespace = Project.namespace(project.name, :preview)

    running? =
      Enum.any?(
        current["Deployment"] ++ current["Pod"],
        &(&1["metadata"]["namespace"] == namespace and
            &1["metadata"]["labels"]["change"] == change)
      )

    # The images go last, because a pod that is still running could need its image again.
    {preview_state, error} =
      case running? || Registry.remove_images(config, project.name, change) do
        true -> {:pending, nil}
        :pending -> {:pending, nil}
        :removed -> {:removed, nil}
        {:error, reason} -> {:pending, reason}
      end

    %ClusterReport.Preview{
      project: project.name,
      change: change,
      state: preview_state,
      error: error
    }
  end

  defp routes(state, desired) do
    object = Routes.config_map(desired, state.config)

    case apply_all(state, [object], routes_now(state, object)) do
      {:ok, state} -> state
      {:error, reason, state} -> log(state, reason)
    end
  end

  defp routes_now(state, object) do
    case Kube.get(state.config, "ConfigMap", "edge", object.metadata.name) do
      {:ok, found} -> %{"ConfigMap" => [found]}
      {:error, _reason} -> %{"ConfigMap" => []}
    end
  end

  ## Runs

  defp by_run(pods) do
    Enum.reduce(pods, %{}, fn %{"metadata" => %{"labels" => labels}} = pod, runs ->
      id = String.to_integer(labels["run"])
      Map.update(runs, id, %{labels["role"] => pod}, &Map.put(&1, labels["role"], pod))
    end)
  end

  # A sandbox is marked just before its runner starts. A marked one without a runner has lost it.
  defp runner_state(%{"runner" => runner}), do: Status.runner(runner)

  defp runner_state(%{"sandbox" => %{"metadata" => metadata}}),
    do: if(metadata["annotations"]["runner"] == "started", do: :ended, else: :missing)

  defp runner_state(%{}), do: :missing

  defp delete_abandoned_sandboxes(config, runs) do
    for {id, %{"sandbox" => sandbox} = pods} <- runs,
        runner_state(pods) == :ended,
        is_nil(sandbox["metadata"]["deletionTimestamp"]),
        do: warn(Kube.delete(config, "Pod", "runs", Run.sandbox_name(id)))
  end

  defp remove_old_runs(config, desired, runs) do
    active = MapSet.new(desired.runs, & &1.id)

    for {id, pods} <- runs, id not in active, {_role, pod} <- pods do
      if is_nil(pod["metadata"]["deletionTimestamp"]),
        do: warn(Kube.delete(config, "Pod", "runs", pod["metadata"]["name"]))
    end

    with {:ok, rules} <- Kube.list(config, "NetworkPolicy", "runs", "run") do
      for %{"metadata" => %{"name" => name, "labels" => %{"run" => id}}} <- rules,
          String.to_integer(id) not in active and not Map.has_key?(runs, String.to_integer(id)),
          do: warn(Kube.delete(config, "NetworkPolicy", "runs", name))
    end
  end

  defp run(_config, %ClusterState.Run{sandbox: false} = run, pods) do
    %ClusterReport.Run{
      id: run.id,
      sandbox: :none,
      runner: runner_state(pods),
      waiting_for: Status.waiting_for(:runner, pods["runner"])
    }
  end

  defp run(config, %ClusterState.Run{sandbox: true} = run, pods) when map_size(pods) == 0 do
    error =
      Enum.find_value(Run.rules(run) ++ [Run.sandbox(run, config)], fn object ->
        case Kube.apply(config, object) do
          {:ok, _} -> nil
          {:error, reason} -> to_string(reason)
        end
      end)

    if error, do: Logger.warning(error)

    %ClusterReport.Run{
      id: run.id,
      sandbox: :missing,
      runner: :missing,
      waiting_for:
        error && String.slice("The cluster could not start the run yet. #{error}", 0, 1000)
    }
  end

  defp run(_config, %ClusterState.Run{sandbox: true} = run, pods) do
    runner = runner_state(pods)

    # A sandbox that is gone while its runner is not was evicted.
    sandbox =
      case Status.sandbox(pods["sandbox"]) do
        :missing -> :ended
        state -> state
      end

    %ClusterReport.Run{
      id: run.id,
      sandbox: sandbox,
      runner: runner,
      waiting_for:
        if(pods["runner"],
          do: Status.waiting_for(:runner, pods["runner"]),
          else: Status.waiting_for(:sandbox, pods["sandbox"])
        )
    }
  end

  defp start_runner(config, desired, runs, %{run: id, token: token}) do
    result =
      case Enum.find(desired.runs, &(&1.id == id)) do
        %ClusterState.Run{sandbox: false} = run ->
          Kube.apply(config, Run.runner(run, nil, token, config))

        %ClusterState.Run{sandbox: true} = run ->
          start_paired_runner(config, run, runs[id]["sandbox"]["status"]["podIP"], token)

        nil ->
          {:error, "the app did not ask for it."}
      end

    with {:error, reason} <- result,
         do: Logger.warning("The runner of run #{id} did not start: #{reason}")
  end

  defp start_paired_runner(_config, _run, nil, _token), do: {:error, "its sandbox is gone."}

  defp start_paired_runner(config, run, address, token) when is_binary(address) do
    with {:ok, _} <-
           Kube.annotate_sandbox(config, Run.sandbox_name(run.id), "runner", "started"),
         do: Kube.apply(config, Run.runner(run, address, token, config))
  end

  defp warn({:error, reason}), do: Logger.warning(reason)
  defp warn(:ok), do: :ok
end
