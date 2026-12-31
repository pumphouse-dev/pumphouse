defmodule PumphouseWeb.ProjectsLive do
  use PumphouseWeb, :live_view
  alias Pumphouse.{Events, Projects}

  def mount(_params, _session, socket) do
    if connected?(socket), do: Events.subscribe(Events.projects())
    {:ok, assign(socket, projects: Projects.list(), page_title: "Projects")}
  end

  def handle_info(:changed, socket), do: {:noreply, assign(socket, projects: Projects.list())}

  def render(assigns) do
    ~H"""
    <.page flash={@flash} actor={@actor} connected={@connected}>
      <div class="title">
        <h1>Projects</h1>
        <.link :if={@owner} class="button primary" navigate={~p"/projects/new"}>New project</.link>
      </div>
      <p :if={@projects == []} class="muted">
        There are no projects yet. {if @owner, do: "Create the first one to get started."}
      </p>
      <ul :if={@projects != []} class="rows">
        <li :for={project <- @projects}>
          <.link navigate={~p"/projects/#{project.name}"}><span class="grow">{project.name}</span></.link>
          <.project_badge state={project.state} />
        </li>
      </ul>
    </.page>
    """
  end
end

defmodule PumphouseWeb.NewProjectLive do
  use PumphouseWeb, :live_view
  alias Pumphouse.{Config, Projects}

  def mount(_params, _session, socket) do
    {:ok,
     assign(socket, name: "", error: nil, domain: Config.get().domain, page_title: "New project")}
  end

  def handle_event("validate", %{"name" => name}, socket) when is_binary(name) do
    {:noreply,
     assign(socket, name: name, error: if(name == "", do: nil, else: Projects.name_error(name)))}
  end

  def handle_event("create", %{"name" => name}, socket) when is_binary(name) do
    case Projects.create(socket.assigns.actor, name) do
      {:ok, project} -> {:noreply, push_navigate(socket, to: ~p"/projects/#{project.name}")}
      {:error, :forbidden} -> {:noreply, put_flash(socket, :error, "You cannot do that.")}
      {:error, reason} -> {:noreply, assign(socket, name: name, error: reason)}
    end
  end

  def render(assigns) do
    ~H"""
    <.page
      flash={@flash}
      actor={@actor}
      connected={@connected}
      crumbs={[{"New project", ~p"/projects/new"}]}
    >
      <h1>New project</h1>
      <p class="muted">
        Pumphouse creates a public GitHub repo with a starter page. You choose the stack in the first change.
      </p>
      <form id="new-project" phx-change="validate" phx-submit="create" class="write">
        <label for="name">Name</label>
        <input
          id="name"
          name="name"
          value={@name}
          autocomplete="off"
          spellcheck="false"
          maxlength="40"
          aria-describedby="name-help"
          aria-invalid={@error && "true"}
          required
        />
        <p id="name-help" class={if @error, do: "error", else: "muted"}>
          <.icon :if={@error} name="fail" /> {@error ||
            "Its site will be at #{if @name == "", do: "name", else: @name}.#{@domain}. The name cannot be changed."}
        </p>
        <button class="button primary" type="submit" phx-disable-with="Creating">Create project</button>
      </form>
    </.page>
    """
  end
end

defmodule PumphouseWeb.ProjectLive do
  use PumphouseWeb, :live_view
  alias Pumphouse.{Changes, Config, Events, Projects, Releases}
  alias Pumphouse.Changes.{Collisions, Status}
  alias PumphouseWeb.Load

  def mount(%{"project" => name}, _session, socket) do
    Load.project(socket, name, fn socket, project ->
      if connected?(socket), do: Events.subscribe(Events.project(project.id))
      load(assign(socket, project: project, page_title: project.name))
    end)
  end

  defp load(socket) do
    case Projects.get(socket.assigns.project.name) do
      nil ->
        socket |> put_flash(:info, "The project was deleted.") |> push_navigate(to: ~p"/projects")

      project ->
        changes = Changes.list(project)

        assign(socket,
          project: project,
          changes: changes,
          statuses: Status.of_all(changes),
          collisions: Collisions.in_project(project),
          sites:
            for(kind <- [:production, :staging], do: {kind, Releases.environment(project, kind)}),
          release: Releases.newest(project.id),
          spent: Projects.spent_this_month(project),
          limits: Projects.limits(project)
        )
    end
  end

  def handle_info(:changed, socket), do: {:noreply, load(socket)}
  def handle_event("create_change", params, socket), do: Load.create_change(socket, params)

  def render(assigns) do
    ~H"""
    <.page
      flash={@flash}
      actor={@actor}
      connected={@connected}
      crumbs={[{@project.name, ~p"/projects/#{@project.name}"}]}
    >
      <div class="title">
        <h1>{@project.name}</h1>
        <.project_badge state={@project.state} />
      </div>
      <p :if={@project.error} class="error" role="status">
        <.icon name="fail" /> <.untrusted text={@project.error} />
      </p>
      <nav class="tabs" aria-label="Project">
        <.link navigate={~p"/projects/#{@project.name}/changes"}>Changes</.link>
        <.link navigate={~p"/projects/#{@project.name}/releases"}>Releases</.link>
        <.link navigate={~p"/projects/#{@project.name}/history"}>History</.link>
        <a
          :if={@project.state == :active}
          href={"https://github.com/" <> Projects.full_name(@project)}
          rel="noopener noreferrer"
          target="_blank"
        >GitHub repo</a>
        <.link :if={@owner} navigate={~p"/projects/#{@project.name}/settings"}>Settings</.link>
      </nav>
      <p class="muted">
        Agents have used {money(@spent)} of this month's {money(@limits.monthly_microdollars)}.
      </p>
      <section :if={@can_act and @project.state == :active} class="panel">
        <.write_box
          id="new-change"
          event="create_change"
          label="What do you want to change?"
          button="Start a change"
          placeholder="Describe the outcome. The agent writes an intent for you to accept."
        />
        <.public_notice />
      </section>
      <h2>Sites</h2>
      <ul class="rows">
        <li :for={{kind, site} <- @sites}>
          <.link navigate={~p"/projects/#{@project.name}/environments/#{kind}"}>
            <span class="grow">{environment_name(kind)}</span>
          </.link>
          <span :if={site && site.deployment} class="muted">Release {site.deployment.release.number}</span>
          <.site_badge site={site} />
          <a
            :if={site && site.digest && not site.asleep}
            href={"https://" <> Config.site_host(Config.get(), @project.name, kind)}
            rel="noopener noreferrer"
            target="_blank"
          >Open {kind}</a>
        </li>
        <li :if={@release && @release.state in [:building, :waiting, :failed]}>
          <.link navigate={~p"/projects/#{@project.name}/releases/#{@release.number}"}>
            <span class="grow">Newest release: {@release.number}</span>
          </.link>
          <.release_badge release={@release} />
        </li>
      </ul>
      <h2>Changes</h2>
      <.change_list
        changes={@changes}
        statuses={@statuses}
        collisions={@collisions}
        project={@project}
      />
    </.page>
    """
  end
end

defmodule PumphouseWeb.ChangesLive do
  use PumphouseWeb, :live_view
  alias Pumphouse.{Changes, Events}
  alias Pumphouse.Changes.{Collisions, Status}
  alias PumphouseWeb.Load

  def mount(%{"project" => name}, _session, socket) do
    Load.project(socket, name, fn socket, project ->
      if connected?(socket), do: Events.subscribe(Events.project(project.id))
      load(assign(socket, project: project, page_title: "Changes"))
    end)
  end

  defp load(%{assigns: %{project: project}} = socket) do
    changes = Changes.list(project)

    assign(socket,
      changes: changes,
      statuses: Status.of_all(changes),
      collisions: Collisions.in_project(project)
    )
  end

  def handle_info(:changed, socket), do: {:noreply, load(socket)}

  def handle_event("create_change", params, socket), do: Load.create_change(socket, params)

  def render(assigns) do
    ~H"""
    <.page
      flash={@flash}
      actor={@actor}
      connected={@connected}
      crumbs={[
        {@project.name, ~p"/projects/#{@project.name}"},
        {"Changes", ~p"/projects/#{@project.name}/changes"}
      ]}
    >
      <h1>Changes</h1>
      <section :if={@can_act and @project.state == :active} class="panel">
        <.write_box
          id="new-change"
          event="create_change"
          label="What do you want to change?"
          button="Start a change"
        />
        <.public_notice />
      </section>
      <.change_list
        changes={@changes}
        statuses={@statuses}
        collisions={@collisions}
        project={@project}
      />
    </.page>
    """
  end
end

defmodule PumphouseWeb.HistoryLive do
  use PumphouseWeb, :live_view
  alias Pumphouse.{Events, History}
  alias PumphouseWeb.Load

  def mount(%{"project" => name}, _session, socket) do
    Load.project(socket, name, fn socket, project ->
      if connected?(socket), do: Events.subscribe(Events.project(project.id))

      assign(socket,
        project: project,
        entries: History.for_project(project.id),
        page_title: "History"
      )
    end)
  end

  def handle_info(:changed, socket),
    do: {:noreply, assign(socket, entries: History.for_project(socket.assigns.project.id))}

  def render(assigns) do
    ~H"""
    <.page
      flash={@flash}
      actor={@actor}
      connected={@connected}
      crumbs={[
        {@project.name, ~p"/projects/#{@project.name}"},
        {"History", ~p"/projects/#{@project.name}/history"}
      ]}
    >
      <h1>History</h1>
      <ul class="rows history">
        <li :for={entry <- @entries}>
          <.time at={entry.inserted_at} />
          <span class="grow">
            <strong>{if entry.person, do: entry.person.username, else: "Pumphouse"}</strong>
            {entry.action}
            <.link
              :if={entry.change}
              navigate={~p"/projects/#{@project.name}/changes/#{Change.label(entry.change)}"}
            ><code>{Change.label(entry.change)}</code></.link>
            <.link
              :if={entry.release}
              navigate={~p"/projects/#{@project.name}/releases/#{entry.release.number}"}
              aria-label={"Open release #{entry.release.number}"}
            >Open</.link>
            <span :if={entry.detail} class="detail"><.untrusted text={entry.detail} /></span>
          </span>
          <code :if={entry.commit} class="muted">{String.slice(entry.commit, 0, 7)}</code>
        </li>
      </ul>
    </.page>
    """
  end
end

defmodule PumphouseWeb.SettingsLive do
  use PumphouseWeb, :live_view
  alias Pumphouse.Projects
  alias Pumphouse.Projects.Limits
  alias Protocol.SiteSize
  alias PumphouseWeb.Load

  def mount(%{"project" => name}, _session, socket) do
    Load.project(socket, name, fn socket, project ->
      assign(socket, project: project, limits: Projects.limits(project), page_title: "Settings")
    end)
  end

  def handle_event("set_limits", params, socket) do
    %{actor: actor, project: project} = socket.assigns

    with {:ok, limits} <- Limits.parse(params),
         :ok <- Projects.set_limits(actor, project, limits) do
      {:noreply,
       socket
       |> clear_flash()
       |> put_flash(:info, "The limits are saved.")
       |> assign(limits: Projects.limits(project))}
    else
      {:error, reason} -> {:noreply, Load.refused(socket, reason)}
    end
  end

  def handle_event("delete", %{"name" => name}, socket) when is_binary(name) do
    case Projects.delete(socket.assigns.actor, socket.assigns.project, name) do
      :ok -> {:noreply, push_navigate(socket, to: ~p"/projects/#{socket.assigns.project.name}")}
      {:error, :forbidden} -> {:noreply, put_flash(socket, :error, "You cannot do that.")}
      {:error, reason} -> {:noreply, put_flash(socket, :error, reason)}
    end
  end

  def render(assigns) do
    ~H"""
    <.page
      flash={@flash}
      actor={@actor}
      connected={@connected}
      crumbs={[
        {@project.name, ~p"/projects/#{@project.name}"},
        {"Settings", ~p"/projects/#{@project.name}/settings"}
      ]}
    >
      <h1>Settings</h1>
      <section class="panel">
        <h2>Limits</h2>
        <form id="limits" phx-submit="set_limits" class="write">
          <label for="dollars">Monthly spending on agents, in dollars</label>
          <input
            id="dollars"
            name="dollars"
            value={Projects.dollars(@limits.monthly_microdollars)}
            inputmode="decimal"
            autocomplete="off"
            aria-describedby="dollars-help"
            required
          />
          <p id="dollars-help" class="muted">
            Agents stop before the next model call once this is reached. A developer continues them after you raise it, or in the next month (UTC).
          </p>
          <label for="active-runs">Agents that can run at once</label>
          <input
            id="active-runs"
            name="active_runs"
            type="number"
            min="1"
            max="10"
            value={@limits.active_runs}
            aria-describedby="active-runs-help"
            required
          />
          <p id="active-runs-help" class="muted">Others wait for their turn.</p>
          <label for="site-size">Size of each site</label>
          <select id="site-size" name="site_size" aria-describedby="site-size-help">
            <option :for={size <- SiteSize.all()} value={size} selected={size == @limits.site_size}>
              {size_name(size)}
            </option>
          </select>
          <p id="site-size-help" class="muted">
            A larger site costs more for as long as it is awake. Changing the size restarts the project's sites.
          </p>
          <label for="replicas">Copies of the site in production</label>
          <input
            id="replicas"
            name="replicas"
            type="number"
            min="1"
            max="5"
            value={@limits.replicas}
            aria-describedby="replicas-help"
            required
          />
          <p id="replicas-help" class="muted">
            Each copy costs as much as one site that never sleeps. Previews and staging always have one.
          </p>
          <button class="button primary" type="submit" phx-disable-with="Saving">Save limits</button>
        </form>
      </section>
      <section class="panel danger">
        <h2>Delete this project</h2>
        <p>
          This deletes the GitHub repo <code>{Projects.full_name(@project)}</code>
          with its code, issues, and pull requests, along with the project's sites, images, and records. Forks that other people made are not affected. It cannot be undone.
        </p>
        <form id="delete-project" phx-submit="delete" class="write">
          <label for="confirm-name">Type <code>{@project.name}</code> to confirm</label>
          <input id="confirm-name" name="name" autocomplete="off" spellcheck="false" required />
          <button class="button destructive" type="submit" disabled={@project.state == :deleting}>Delete project and repo</button>
        </form>
      </section>
    </.page>
    """
  end

  defp size_name(size) do
    name = size |> Atom.to_string() |> String.replace("_", " ") |> String.capitalize()
    "#{name}: #{SiteSize.millicores(size) / 1000} CPU, #{SiteSize.mebibytes(size)} MiB of memory"
  end
end
