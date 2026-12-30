defmodule PumphouseWeb.RunsLive do
  use PumphouseWeb, :live_view
  alias Pumphouse.{Events, Runs}
  alias PumphouseWeb.Load

  def mount(params, _session, socket) do
    Load.change(socket, params, fn socket, change ->
      if connected?(socket), do: Events.subscribe(Events.change(change.id))

      assign(socket,
        change: change,
        runs: Runs.list(change),
        page_title: "Runs #{Change.label(change)}"
      )
    end)
  end

  def handle_info(:changed, socket),
    do: {:noreply, assign(socket, runs: Runs.list(socket.assigns.change))}

  def render(assigns) do
    ~H"""
    <.page
      flash={@flash}
      actor={@actor}
      connected={@connected}
      crumbs={Load.crumbs(@change, [{"Runs", "runs"}])}
    >
      <h1>Runs</h1>
      <ul class="rows">
        <li :for={run <- @runs}>
          <.link navigate={
            ~p"/projects/#{@change.project.name}/changes/#{Change.label(@change)}/runs/#{run.id}"
          }>
            <code>{run.id}</code> <span class="grow">{stage_name(run.stage)}</span>
          </.link>
          <.time at={run.inserted_at} />
          <.run_badge state={run.state} />
        </li>
      </ul>
    </.page>
    """
  end
end

defmodule PumphouseWeb.RunLive do
  use PumphouseWeb, :live_view
  alias Pumphouse.{Changes, Events, Runs}
  alias PumphouseWeb.{ChangeLive, Load}

  def mount(params, _session, socket) do
    Load.run(socket, params, fn socket, change, run ->
      if connected?(socket) do
        Events.subscribe(Events.run(run.id))
        Events.subscribe(Events.change(change.id))
      end

      socket
      |> assign(
        change: change,
        project: change.project,
        page_title: "#{stage_name(run.stage)} run #{Change.label(change)}"
      )
      |> load(run)
      |> stream_configure(:events, dom_id: &"event-#{&1.sequence}")
      |> stream(:events, Runs.events(run))
    end)
  end

  defp load(socket, run) do
    assign(socket,
      run: run,
      latest: Runs.latest(socket.assigns.change).id == run.id,
      instructions: Runs.instructions(run),
      cost: Runs.cost(run)
    )
  end

  def handle_info({:run_events, events}, socket),
    do: {:noreply, socket |> reload() |> stream(:events, events)}

  def handle_info(:changed, socket), do: {:noreply, reload(socket)}

  defp reload(socket) do
    case Runs.get(socket.assigns.change, socket.assigns.run.id) do
      nil -> push_navigate(socket, to: ~p"/projects")
      run -> load(socket, run)
    end
  end

  def handle_event("instruct", %{"text" => text}, socket) when is_binary(text),
    do: act(socket, &Changes.instruct(&1, &2, text), &Load.reset_form(&1, "instruct"))

  def handle_event("stop", _params, socket),
    do: act(socket, fn actor, _change -> Runs.stop(actor, socket.assigns.run) end)

  def handle_event("continue", _params, socket) do
    with :ok <- Changes.continue(socket.assigns.actor, socket.assigns.change),
         %Runs.Run{} = run <- Runs.latest(socket.assigns.change) do
      {:noreply,
       push_navigate(socket,
         to:
           ~p"/projects/#{socket.assigns.project.name}/changes/#{Change.label(socket.assigns.change)}/runs/#{run.id}"
       )}
    else
      {:error, reason} -> {:noreply, Load.refused(socket, reason)}
    end
  end

  defp act(socket, action, done \\ &Function.identity/1) do
    case action.(socket.assigns.actor, socket.assigns.change) do
      :ok -> {:noreply, socket |> clear_flash() |> reload() |> done.()}
      {:error, reason} -> {:noreply, Load.refused(socket, reason)}
    end
  end

  def render(assigns) do
    ~H"""
    <.page
      flash={@flash}
      actor={@actor}
      connected={@connected}
      crumbs={Load.crumbs(@change, [{"Runs", "runs"}, {@run.id, "runs/#{@run.id}"}])}
      wide
    >
      <h1>{stage_name(@run.stage)} run</h1>
      <ChangeLive.agent
        run={@run}
        latest={@latest}
        change={@change}
        project={@project}
        can_act={@can_act}
      />
      <p class="muted">
        Started by {if @run.person, do: @run.person.username, else: "Pumphouse"} at
        <.time at={@run.inserted_at} />. It has cost {money(@cost)}.
      </p>
      <section :if={@instructions != []}>
        <h2>Instructions</h2>
        <ul class="rows history">
          <li :for={instruction <- @instructions}>
            <strong>{instruction.person.username}</strong>
            <span class="grow detail"><.untrusted text={instruction.text} /></span>
            <span class="muted">{if instruction.delivered_at, do: "Read by the agent", else: "Waiting"}</span>
          </li>
        </ul>
      </section>
      <h2>Activity</h2>
      <ol id="events" class="log" phx-update="stream" role="log" aria-label="Run activity">
        <li :for={{id, event} <- @streams.events} id={id} class={event.kind}>
          <span class="kind">{event_name(event.kind)}</span>
          <pre><.untrusted text={event.text} terminal /></pre>
        </li>
      </ol>
      <section :if={@can_act and @change.state == :open} class="panel">
        <.write_box id="instruct" event="instruct" label="Tell the agent something" button="Send" />
        <.public_notice />
      </section>
    </.page>
    """
  end

  defp event_name(:status), do: "Status"
  defp event_name(:message), do: "Agent"
  defp event_name(:command), do: "Command"
  defp event_name(:output), do: "Output"
  defp event_name(:refused), do: "Refused"
  defp event_name(:pushed), do: "Pushed"
end
