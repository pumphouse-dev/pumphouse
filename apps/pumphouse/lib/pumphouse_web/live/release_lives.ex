defmodule PumphouseWeb.ReleasesLive do
  use PumphouseWeb, :live_view
  alias Pumphouse.{Events, Releases}
  alias PumphouseWeb.Load

  def mount(%{"project" => name}, _session, socket) do
    Load.project(socket, name, fn socket, project ->
      if connected?(socket), do: Events.subscribe(Events.project(project.id))
      load(assign(socket, project: project, page_title: "Releases"))
    end)
  end

  defp load(socket), do: assign(socket, releases: Releases.list(socket.assigns.project))
  def handle_info(:changed, socket), do: {:noreply, load(socket)}

  def render(assigns) do
    ~H"""
    <.page
      flash={@flash}
      actor={@actor}
      connected={@connected}
      crumbs={[
        {@project.name, ~p"/projects/#{@project.name}"},
        {"Releases", ~p"/projects/#{@project.name}/releases"}
      ]}
    >
      <h1>Releases</h1>
      <p :if={@releases == []} class="muted">
        There are no releases yet. Each change that merges creates one.
      </p>
      <ul :if={@releases != []} class="rows">
        <li :for={release <- @releases}>
          <.link navigate={~p"/projects/#{@project.name}/releases/#{release.number}"}>
            <span class="grow">Release {release.number}</span>
          </.link>
          <code>{String.slice(release.commit, 0, 7)}</code>
          <.release_badge release={release} />
        </li>
      </ul>
    </.page>
    """
  end
end

defmodule PumphouseWeb.ReleaseLive do
  use PumphouseWeb, :live_view
  alias Pumphouse.{Events, Projects, Releases}
  alias PumphouseWeb.Load

  def mount(params, _session, socket) do
    Load.release(socket, params, fn socket, release ->
      if connected?(socket), do: Events.subscribe(Events.project(release.project_id))
      load(assign(socket, page_title: "Release #{release.number}"), release)
    end)
  end

  defp load(socket, release) do
    candidate? = release.state in [:building, :waiting, :failed]

    assign(socket,
      release: release,
      project: release.project,
      candidate: candidate?,
      changes:
        if(candidate?, do: Releases.change_list(release), else: Releases.own_changes(release)),
      result: Releases.result(release),
      busy: Releases.busy(release.project_id),
      retry: if(release.state == :failed, do: Releases.retry_method(release)),
      deployments: Releases.deployments(release)
    )
  end

  def handle_info(:changed, socket), do: {:noreply, Load.again(socket, &load/2)}

  def handle_event("retry", _params, socket) do
    case Releases.retry(socket.assigns.actor, socket.assigns.release) do
      :ok -> {:noreply, clear_flash(socket)}
      {:error, reason} -> {:noreply, Load.refused(socket, reason)}
    end
  end

  def render(assigns) do
    ~H"""
    <.page
      flash={@flash}
      actor={@actor}
      connected={@connected}
      crumbs={Load.release_crumbs(@release)}
    >
      <div class="title">
        <h1>Release {@release.number}</h1>
        <.release_badge release={@release} />
      </div>
      <p :if={@release.state == :waiting and @busy} class="muted" role="status">{@busy}</p>
      <p :if={@release.state == :waiting and @busy == nil} class="next">
        <.link
          class="button primary"
          navigate={~p"/projects/#{@project.name}/releases/#{@release.number}/approvals"}
        >Review the release</.link>
      </p>
      <div :if={@release.state == :failed} class="failure">
        <p class="error"><.icon name="fail" /> {failure_name(@release.failure)}</p>
        <details :if={error = error(@release, @result)} open>
          <summary>Error</summary>
          <pre><.untrusted text={error} terminal /></pre>
        </details>
        <div :if={@can_act and @retry in [:deploy, :rebuild]} class="actions">
          <button class="button primary" phx-click="retry" phx-disable-with="Starting">
            {if @retry == :deploy, do: "Deploy to staging again", else: "Build it again"}
          </button>
        </div>
        <p :if={match?({:error, _}, @retry)} class="muted">{elem(@retry, 1)}</p>
      </div>
      <section>
        <h2>
          {if @candidate, do: "Changes that are not in production", else: "New in this release"}
        </h2>
        <p :if={@changes == []} class="muted">
          {if @release.number == 1,
            do: "This is the starter project, before any change.",
            else: "Production already contains every change in this release."}
        </p>
        <.release_changes :if={@changes != []} changes={@changes} project={@project} />
      </section>
      <section>
        <h2>Build</h2>
        <ul class="rows">
          <li>
            <a
              href={"https://github.com/#{Projects.full_name(@project)}/commit/#{@release.commit}"}
              rel="noopener noreferrer"
              target="_blank"
            >Commit <code>{String.slice(@release.commit, 0, 7)}</code></a>
          </li>
          <li :if={@result}>
            <a
              href={"https://github.com/#{Projects.full_name(@project)}/actions/runs/#{@result.github_run_id}"}
              rel="noopener noreferrer"
              target="_blank"
            >CI run</a>
            <.ci_badge result={@result} />
          </li>
          <li :if={@release.digest}>
            <span class="grow">Image <code>{@release.digest}</code></span>
          </li>
        </ul>
      </section>
      <section>
        <h2>Deployments</h2>
        <.deployments deployments={@deployments} project={@project} />
      </section>
      <nav class="tabs" aria-label="Release">
        <.link navigate={~p"/projects/#{@project.name}/releases/#{@release.number}/approvals"}>Approvals</.link>
        <.link navigate={~p"/projects/#{@project.name}/environments/staging"}>Staging</.link>
        <.link navigate={~p"/projects/#{@project.name}/environments/production"}>Production</.link>
      </nav>
    </.page>
    """
  end

  defp failure_name(:build), do: "The build failed"
  defp failure_name(:staging), do: "The deployment to staging failed"
  defp failure_name(:superseded), do: "A newer release took its place"

  # The CI result holds the output of the job that failed.
  defp error(%{failure: :build} = release, %{error: error}) when is_binary(error) do
    if String.starts_with?(error, release.error || ""), do: error, else: release.error
  end

  defp error(release, _result), do: release.error
end

defmodule PumphouseWeb.ReleaseApprovalsLive do
  use PumphouseWeb, :live_view
  alias Pumphouse.{Events, Releases}
  alias PumphouseWeb.Load

  def mount(params, _session, socket) do
    Load.release(socket, params, fn socket, release ->
      if connected?(socket), do: Events.subscribe(Events.project(release.project_id))
      load(assign(socket, page_title: "Approve release #{release.number}"), release)
    end)
  end

  defp load(socket, release) do
    production = for %{kind: :production} = d <- Releases.deployments(release), do: d

    assign(socket,
      release: release,
      project: release.project,
      changes: Releases.change_list(release),
      live: Releases.live(release.project_id),
      busy: Releases.busy(release.project_id),
      deployments: production
    )
  end

  def handle_info(:changed, socket), do: {:noreply, Load.again(socket, &load/2)}

  # The list comes from the page, so nobody approves a change that they have not seen.
  def handle_event("approve", %{"changes" => seen}, socket) when is_binary(seen) do
    %{actor: actor, release: release, project: project} = socket.assigns

    case Releases.approve(actor, release, seen) do
      :ok ->
        {:noreply,
         push_navigate(socket, to: ~p"/projects/#{project.name}/environments/production")}

      {:error, reason} ->
        {:noreply, Load.refused(socket, reason)}
    end
  end

  def render(assigns) do
    ~H"""
    <.page
      flash={@flash}
      actor={@actor}
      connected={@connected}
      crumbs={
        Load.release_crumbs(@release, [
          {"Approvals", ~p"/projects/#{@project.name}/releases/#{@release.number}/approvals"}
        ])
      }
    >
      <div class="title">
        <h1>Approve release {@release.number}</h1>
        <.release_badge release={@release} />
      </div>
      <div :if={@release.state == :waiting}>
        <p>
          {if @live,
            do: "Production runs release #{@live.number}. This release adds these changes:",
            else: "Nothing is in production yet. This release contains:"}
        </p>
        <p :if={@changes == []} class="muted">No changes. It is the starter project.</p>
        <.release_changes :if={@changes != []} changes={@changes} project={@project} />
        <section :if={@can_act and @busy == nil} class="panel" aria-label="Decision">
          <p>Production gets the exact image that staging runs now.</p>
          <button
            class="button primary"
            phx-click="approve"
            phx-value-changes={Releases.label(@changes)}
            phx-disable-with="Approving"
          >Approve and deploy to production</button>
        </section>
        <p :if={@busy} class="muted" role="status"><.icon name="wait" /> {@busy}</p>
      </div>
      <p :if={@release.state != :waiting} class="muted">
        Only the newest release that passed staging can be approved.
      </p>
      <h2>Deployments to production</h2>
      <.deployments deployments={@deployments} project={@project} />
    </.page>
    """
  end
end

defmodule PumphouseWeb.EnvironmentLive do
  use PumphouseWeb, :live_view
  alias Pumphouse.{Config, Events, Projects, Releases}
  alias Pumphouse.Releases.Sleep
  alias PumphouseWeb.Load

  def mount(params, _session, socket) do
    Load.environment(socket, params, fn socket, project, kind ->
      if connected?(socket), do: Events.subscribe(Events.project(project.id))

      socket
      |> assign(
        project: project,
        kind: kind,
        host: Config.site_host(Config.get(), project.name, kind),
        page_title: environment_name(kind)
      )
      |> load()
    end)
  end

  defp load(%{assigns: %{project: project, kind: kind}} = socket) do
    target = if kind == :production, do: Releases.rollback_target(project)

    assign(socket,
      site: Releases.environment(project, kind),
      live: Releases.live(project.id),
      deploying: Releases.deploying(project.id, kind),
      busy: Releases.busy(project.id),
      target: target,
      lost: with({:ok, release} <- target, do: Releases.changes_lost(release), else: (_ -> [])),
      last: List.first(Releases.deployments(project, kind))
    )
  end

  def handle_info(:changed, socket) do
    case Projects.get(socket.assigns.project.name) do
      nil -> {:noreply, push_navigate(socket, to: ~p"/projects")}
      project -> {:noreply, socket |> assign(project: project) |> load()}
    end
  end

  def handle_event("wake", _params, socket) do
    case socket.assigns.site do
      %{kind: :staging} = site -> done(socket, Sleep.wake(socket.assigns.actor, site))
      _ -> {:noreply, socket}
    end
  end

  # The number comes from the page, so a page that is out of date cannot go back too far.
  def handle_event("rollback", %{"release" => number}, socket) when is_binary(number) do
    case Integer.parse(number) do
      {number, ""} ->
        %{actor: actor, project: project} = socket.assigns
        done(socket, Releases.rollback(actor, project, number))

      _ ->
        {:noreply, socket}
    end
  end

  defp done(socket, :ok), do: {:noreply, clear_flash(socket)}
  defp done(socket, {:error, reason}), do: {:noreply, Load.refused(socket, reason)}

  def render(assigns) do
    ~H"""
    <.page
      flash={@flash}
      actor={@actor}
      connected={@connected}
      crumbs={[
        {@project.name, ~p"/projects/#{@project.name}"},
        {environment_name(@kind), ~p"/projects/#{@project.name}/environments/#{@kind}"}
      ]}
    >
      <div class="title">
        <h1>{environment_name(@kind)}</h1>
        <.site_badge site={@site} />
      </div>
      <p :if={@deploying} role="status">
        <.icon name="wait" /> Release {@deploying.release.number} is being deployed. The site keeps
        running what it had until the new release is healthy.
      </p>
      <p :if={@kind == :production and @live}>
        <.link navigate={~p"/projects/#{@project.name}/releases/#{@live.number}"}>Release {@live.number}</.link>
        is live.
      </p>
      <p :if={(@kind == :staging and @site) && @site.deployment && @deploying == nil}>
        Runs <.link navigate={
          ~p"/projects/#{@project.name}/releases/#{@site.deployment.release.number}"
        }>release {@site.deployment.release.number}</.link>.
      </p>
      <p :if={@site == nil or @site.digest == nil} class="muted">Nothing runs here.</p>
      <.asleep :if={@site && @site.asleep} can_act={@can_act} button="Wake staging" />
      <p :if={@site && @site.digest && not @site.asleep}>
        <a class="button" href={"https://" <> @host} rel="noopener noreferrer" target="_blank">
          Open {@host}
        </a>
      </p>
      <pre :if={@site && @site.error} class="error"><.untrusted text={@site.error} terminal /></pre>
      <section :if={@last && @last.state == :failed} class="failure">
        <p class="error">
          <.icon name="fail" /> The last deployment, of release {@last.release.number}, failed.
        </p>
        <details :if={@last.error} open>
          <summary>Error</summary>
          <pre><.untrusted text={@last.error} terminal /></pre>
        </details>
      </section>
      <section :if={@kind == :production} class="panel" aria-label="Rollback">
        <h2>Roll back</h2>
        <%= case @target do %>
          <% {:ok, release} -> %>
            <p>
              Release {release.number} was live just before this one. Going back does not run CI, because its image is still there.
            </p>
            <p :if={@lost != []}>These changes leave production:</p>
            <.release_changes :if={@lost != []} changes={@lost} project={@project} />
            <button
              :if={@can_act}
              class="button"
              phx-click="rollback"
              phx-value-release={release.number}
              phx-disable-with="Rolling back"
              disabled={@busy != nil}
              aria-describedby={if @busy, do: "rollback-help"}
            >Roll back to release {release.number}</button>
            <p :if={@busy} id="rollback-help" class="muted">{@busy}</p>
          <% {:error, reason} -> %>
            <button :if={@can_act} class="button" disabled aria-describedby="rollback-help">Roll back</button>
            <p id="rollback-help" class="muted">{reason}</p>
        <% end %>
      </section>
      <nav class="tabs" aria-label="Environment">
        <.link navigate={~p"/projects/#{@project.name}/environments/#{@kind}/deployments"}>All deployments</.link>
        <.link navigate={~p"/projects/#{@project.name}/releases"}>Releases</.link>
      </nav>
    </.page>
    """
  end
end

defmodule PumphouseWeb.DeploymentsLive do
  use PumphouseWeb, :live_view
  alias Pumphouse.{Events, Releases}
  alias PumphouseWeb.Load

  def mount(params, _session, socket) do
    Load.environment(socket, params, fn socket, project, kind ->
      if connected?(socket), do: Events.subscribe(Events.project(project.id))
      load(assign(socket, project: project, kind: kind, page_title: "Deployments"))
    end)
  end

  defp load(%{assigns: %{project: project, kind: kind}} = socket),
    do: assign(socket, deployments: Releases.deployments(project, kind))

  def handle_info(:changed, socket), do: {:noreply, load(socket)}

  def render(assigns) do
    ~H"""
    <.page
      flash={@flash}
      actor={@actor}
      connected={@connected}
      crumbs={[
        {@project.name, ~p"/projects/#{@project.name}"},
        {environment_name(@kind), ~p"/projects/#{@project.name}/environments/#{@kind}"},
        {"Deployments", ~p"/projects/#{@project.name}/environments/#{@kind}/deployments"}
      ]}
    >
      <h1>Deployments to {@kind}</h1>
      <.deployments deployments={@deployments} project={@project} />
    </.page>
    """
  end
end
