defmodule PumphouseWeb.ChangeLive do
  use PumphouseWeb, :live_view
  alias Pumphouse.{Changes, CI, Config, Events, Projects, Runs}
  alias Pumphouse.Changes.{Collisions, Failure}
  alias PumphouseWeb.Load

  def mount(params, _session, socket) do
    Load.change(socket, params, fn socket, change ->
      # A push to another change can start or end a collision with this one.
      if connected?(socket), do: Events.subscribe(Events.project(change.project_id))
      load(socket, change)
    end)
  end

  defp load(socket, change) do
    assign(socket,
      change: change,
      project: change.project,
      runs: Runs.list(change),
      ci: CI.result(change),
      failure: Failure.of(change),
      comments: Changes.comments(change),
      collisions: Collisions.of(change),
      page_title: "#{Change.label(change)} #{change.title}"
    )
  end

  def handle_info(:changed, socket) do
    case Load.reload(socket.assigns.change) do
      nil -> {:noreply, push_navigate(socket, to: ~p"/projects")}
      change -> {:noreply, load(socket, change)}
    end
  end

  def handle_event("instruct", %{"text" => text}, socket) when is_binary(text),
    do: act(socket, &Changes.instruct(&1, &2, text), &Load.reset_form(&1, "instruct"))

  def handle_event("continue", _params, socket), do: act(socket, &Changes.continue/2)

  def handle_event("send_failure", %{"commit" => commit}, socket) when is_binary(commit),
    do: act(socket, &Changes.send_failure(&1, &2, commit))

  def handle_event("rerun", _params, socket), do: act(socket, &CI.rerun/2)

  def handle_event("stop", _params, socket) do
    case Runs.active(socket.assigns.change) do
      nil -> {:noreply, socket}
      run -> act(socket, fn actor, _change -> Runs.stop(actor, run) end)
    end
  end

  defp act(socket, action, done \\ &Function.identity/1) do
    case action.(socket.assigns.actor, socket.assigns.change) do
      :ok -> {:noreply, socket |> clear_flash() |> done.()}
      {:error, reason} -> {:noreply, Load.refused(socket, reason)}
    end
  end

  def render(assigns) do
    ~H"""
    <.page flash={@flash} actor={@actor} connected={@connected} crumbs={Load.crumbs(@change)} wide>
      <div class="title">
        <h1><code>{Change.label(@change)}</code> <.untrusted text={@change.title} /></h1>
      </div>
      <.gates change={@change} project={@project} />
      <p :if={gate = waiting_gate(@change)} class="next">
        <.link
          class="button primary"
          navigate={~p"/projects/#{@project.name}/changes/#{Change.label(@change)}" <> "/#{gate}"}
        >Review the {String.downcase(gate_name(gate))}</.link>
      </p>
      <.collisions collisions={@collisions} project={@project} />
      <section class="panel" aria-label="Agent">
        <.agent run={List.first(@runs)} change={@change} project={@project} can_act={@can_act} />
        <.write_box
          :if={@can_act and @change.state == :open}
          id="instruct"
          event="instruct"
          label="Tell the agent something"
          button="Send"
        />
        <.public_notice :if={@can_act} />
      </section>
      <section :if={@change.pull_number || @ci || @change.preview}>
        <h2>Checks and preview</h2>
        <.failure :if={@failure} failure={@failure} change={@change} can_act={@can_act} />
        <ul class="rows">
          <li :if={@change.pull_number}>
            <a
              href={"https://github.com/#{Projects.full_name(@project)}/pull/#{@change.pull_number}"}
              rel="noopener noreferrer"
              target="_blank"
            >Pull request {@change.pull_number}</a>
            <span class="muted">{if @change.pull_state == :open, do: "Open", else: "Closed"}</span>
          </li>
          <li :if={@ci}>
            <a
              href={"https://github.com/#{Projects.full_name(@project)}/actions/runs/#{@ci.github_run_id}"}
              rel="noopener noreferrer"
              target="_blank"
            >CI run</a>
            <.ci_badge result={@ci} />
          </li>
          <li :if={@change.preview}>
            <.link navigate={~p"/projects/#{@project.name}/changes/#{Change.label(@change)}/preview"}>Preview</.link>
            <.preview_badge preview={@change.preview} />
            <a
              :if={@change.preview.state == :healthy}
              href={"https://" <> Config.preview_host(Config.get(), @project.name, Change.label(@change))}
              rel="noopener noreferrer"
              target="_blank"
            >Open it</a>
          </li>
        </ul>
      </section>
      <section>
        <h2>Files</h2>
        <p :if={!Enum.any?(@change.files, & &1.changed)} class="muted">
          The branch has no changes yet.
        </p>
        <.diff files={Enum.filter(@change.files, & &1.changed)} />
      </section>
      <nav class="tabs" aria-label="Change">
        <.link navigate={~p"/projects/#{@project.name}/changes/#{Change.label(@change)}/runs"}>All runs</.link>
        <.link navigate={~p"/projects/#{@project.name}/changes/#{Change.label(@change)}/approvals"}>Approvals</.link>
        <.link navigate={~p"/projects/#{@project.name}/changes/#{Change.label(@change)}/comments"}>
          Comments ({length(@comments)})
        </.link>
      </nav>
    </.page>
    """
  end

  attr :run, :any, required: true
  attr :change, :map, required: true
  attr :project, :map, required: true
  attr :can_act, :boolean, required: true
  attr :latest, :boolean, default: true, doc: "Only a change's latest run can be continued"

  def agent(assigns) do
    ~H"""
    <div :if={@run} class="agent">
      <.link navigate={
        ~p"/projects/#{@project.name}/changes/#{Change.label(@change)}/runs/#{@run.id}"
      }>{stage_name(@run.stage)} run</.link>
      <.run_badge state={@run.state} />
      <button :if={@can_act and Runs.Run.active?(@run)} class="button" phx-click="stop">Stop</button>
      <button
        :if={@can_act and @latest and @change.state == :open and Runs.Run.continuable?(@run)}
        class="button primary"
        phx-click="continue"
      >Continue the run</button>
      <p :if={@run.waiting_for} class="muted" role="status">{@run.waiting_for}</p>
      <p :if={@run.stage == :review and Runs.Run.active?(@run)} class="muted">
        The reviewing agent sees only the code. What you send now waits for the next build run.
      </p>
      <p :if={@run.error} class="error"><.icon name="fail" /> <.untrusted text={@run.error} /></p>
    </div>
    """
  end
end

defmodule PumphouseWeb.StageLive do
  use PumphouseWeb, :live_view
  alias Pumphouse.{Changes, Events, Runs}
  alias Pumphouse.Changes.Collisions
  alias PumphouseWeb.Load

  def mount(params, _session, socket) do
    Load.change(socket, params, fn socket, change ->
      # A push to another change can start or end a collision with this one.
      if connected?(socket), do: Events.subscribe(Events.project(change.project_id))
      load(socket, change)
    end)
  end

  # The commit in the page is the one that an approval names, so a page that is out of date cannot approve something newer.
  defp load(socket, change) do
    stage = socket.assigns.live_action
    gate = Enum.find(change.gates, &(&1.name == stage))

    assign(socket,
      change: change,
      project: change.project,
      stage: stage,
      gate: gate.state,
      text: Change.stage_text(change, stage),
      running: Runs.active(change) != nil,
      collisions: if(stage == :build, do: Collisions.of(change), else: %{}),
      page_title: "#{gate_name(stage)} #{Change.label(change)}"
    )
  end

  def handle_info(:changed, socket) do
    case Load.reload(socket.assigns.change) do
      nil -> {:noreply, push_navigate(socket, to: ~p"/projects")}
      change -> {:noreply, load(socket, change)}
    end
  end

  def handle_event("approve", %{"commit" => commit}, socket) when is_binary(commit) do
    decided(
      socket,
      Changes.approve(socket.assigns.actor, socket.assigns.change, socket.assigns.stage, commit)
    )
  end

  def handle_event("reject", %{"commit" => commit, "text" => comment}, socket)
      when is_binary(commit) and is_binary(comment) do
    decided(
      socket,
      Changes.reject(
        socket.assigns.actor,
        socket.assigns.change,
        socket.assigns.stage,
        commit,
        comment
      )
    )
  end

  defp decided(socket, {:ok, decision}) do
    socket =
      if decision == :rebasing,
        do:
          put_flash(
            socket,
            :info,
            "The branch is being moved onto the latest main. Your approval counts once that is done, unless main has changed the same files."
          ),
        else: socket

    {:noreply,
     push_navigate(socket,
       to:
         ~p"/projects/#{socket.assigns.project.name}/changes/#{Change.label(socket.assigns.change)}"
     )}
  end

  defp decided(socket, {:error, reason}), do: {:noreply, Load.refused(socket, reason)}

  def render(assigns) do
    ~H"""
    <.page
      flash={@flash}
      actor={@actor}
      connected={@connected}
      crumbs={Load.crumbs(@change, [{gate_name(@stage), @stage}])}
    >
      <.gates change={@change} project={@project} />
      <.collisions collisions={@collisions} project={@project} />
      <p :if={!@text} class="muted">The agent has not written this file yet.</p>
      <.markdown :if={@text} text={@text} />
      <p :if={@change.head_commit} class="muted">
        At commit <code>{String.slice(@change.head_commit, 0, 7)}</code>
      </p>
      <section :if={@can_act and @gate == :waiting and not @running} class="panel decide">
        <button
          class="button primary"
          phx-click="approve"
          phx-value-commit={@change.head_commit}
          phx-disable-with="Approving"
        >{approve_label(@stage)}</button>
        <form id="reject" phx-submit="reject" class="write">
          <input type="hidden" name="commit" value={@change.head_commit} />
          <label for="reject-text">Or say what should change</label>
          <textarea id="reject-text" name="text" rows="3" maxlength="20000" required></textarea>
          <button class="button" type="submit" phx-disable-with="Sending">Reject and send to the agent</button>
        </form>
        <.public_notice />
      </section>
      <p :if={@gate == :waiting and @running} class="muted">
        The agent is working on this change. You can decide once it finishes.
      </p>
    </.page>
    """
  end

  defp approve_label(:intent), do: "Accept the intent"
  defp approve_label(:spec), do: "Approve the spec"
  defp approve_label(:build), do: "Approve the build plan"
end

defmodule PumphouseWeb.ApprovalsLive do
  use PumphouseWeb, :live_view
  alias Pumphouse.{Changes, Events}
  alias PumphouseWeb.Load

  def mount(params, _session, socket) do
    Load.change(socket, params, fn socket, change ->
      if connected?(socket), do: Events.subscribe(Events.change(change.id))

      assign(socket,
        change: change,
        approvals: Changes.approvals(change),
        page_title: "Approvals #{Change.label(change)}"
      )
    end)
  end

  def handle_info(:changed, socket),
    do: {:noreply, assign(socket, approvals: Changes.approvals(socket.assigns.change))}

  def render(assigns) do
    ~H"""
    <.page
      flash={@flash}
      actor={@actor}
      connected={@connected}
      crumbs={Load.crumbs(@change, [{"Approvals", "approvals"}])}
    >
      <h1>Approvals</h1>
      <p :if={@approvals == []} class="muted">Nobody has decided on a gate yet.</p>
      <ul :if={@approvals != []} class="rows history">
        <li :for={approval <- @approvals}>
          <.time at={approval.inserted_at} />
          <span class="grow">
            <strong>{approval.person.username}</strong> {approval.decision} the {String.downcase(
              gate_name(approval.gate)
            )}
            <span :if={approval.comment} class="detail"><.untrusted text={approval.comment} /></span>
          </span>
          <code class="muted">{String.slice(approval.commit, 0, 7)}</code>
        </li>
      </ul>
    </.page>
    """
  end
end

defmodule PumphouseWeb.CommentsLive do
  use PumphouseWeb, :live_view
  alias Pumphouse.{Changes, Events}
  alias PumphouseWeb.Load

  def mount(params, _session, socket) do
    Load.change(socket, params, fn socket, change ->
      if connected?(socket), do: Events.subscribe(Events.change(change.id))

      assign(socket,
        change: change,
        comments: Changes.comments(change),
        page_title: "Comments #{Change.label(change)}"
      )
    end)
  end

  def handle_info(:changed, socket),
    do: {:noreply, assign(socket, comments: Changes.comments(socket.assigns.change))}

  def handle_event("comment", %{"text" => text}, socket) when is_binary(text) do
    case Changes.comment(socket.assigns.actor, socket.assigns.change, text) do
      :ok -> {:noreply, socket |> clear_flash() |> Load.reset_form("comment")}
      {:error, reason} -> {:noreply, Load.refused(socket, reason)}
    end
  end

  def render(assigns) do
    ~H"""
    <.page
      flash={@flash}
      actor={@actor}
      connected={@connected}
      crumbs={Load.crumbs(@change, [{"Comments", "comments"}])}
    >
      <h1>Comments</h1>
      <p :if={@comments == []} class="muted">Nobody has commented yet.</p>
      <ul :if={@comments != []} class="rows history">
        <li :for={comment <- @comments}>
          <.time at={comment.inserted_at} />
          <span class="grow">
            <strong>{comment.person.username}</strong>
            <span class="detail"><.untrusted text={comment.text} /></span>
          </span>
        </li>
      </ul>
      <section :if={@can_act} class="panel">
        <.write_box id="comment" event="comment" label="Comment for other people" button="Comment" />
        <p class="muted">
          The agent does not see comments. To tell it something, use the change's page.
        </p>
        <.public_notice />
      </section>
    </.page>
    """
  end
end

defmodule PumphouseWeb.PreviewLive do
  use PumphouseWeb, :live_view
  alias Pumphouse.{Config, Events}
  alias PumphouseWeb.Load

  def mount(params, _session, socket) do
    Load.change(socket, params, fn socket, change ->
      if connected?(socket), do: Events.subscribe(Events.change(change.id))
      host = Config.preview_host(Config.get(), change.project.name, Change.label(change))
      assign(socket, change: change, host: host, page_title: "Preview #{Change.label(change)}")
    end)
  end

  def handle_info(:changed, socket) do
    case Load.reload(socket.assigns.change) do
      nil -> {:noreply, push_navigate(socket, to: ~p"/projects")}
      change -> {:noreply, assign(socket, change: change)}
    end
  end

  def render(assigns) do
    ~H"""
    <.page
      flash={@flash}
      actor={@actor}
      connected={@connected}
      crumbs={Load.crumbs(@change, [{"Preview", "preview"}])}
    >
      <h1>Preview</h1>
      <p :if={!@change.preview} class="muted">
        A preview appears once the change has a pull request and its CI passes.
      </p>
      <div :if={@change.preview}>
        <p><.preview_badge preview={@change.preview} /></p>
        <p :if={@change.preview.state == :healthy}>
          <a
            class="button primary"
            href={"https://" <> @host}
            rel="noopener noreferrer"
            target="_blank"
          >Open {@host}</a>
        </p>
        <pre :if={@change.preview.error} class="error"><.untrusted text={@change.preview.error} terminal /></pre>
        <p :if={@change.preview.digest} class="muted">Image <code>{@change.preview.digest}</code></p>
        <.public_notice />
      </div>
    </.page>
    """
  end
end
