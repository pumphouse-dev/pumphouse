defmodule PumphouseWeb.InboxLive do
  use PumphouseWeb, :live_view
  alias Pumphouse.{Changes, CI, Events, Inbox}
  alias PumphouseWeb.Load

  def mount(_params, _session, socket) do
    if connected?(socket), do: Events.subscribe(Events.inbox())
    {:ok, socket |> load() |> assign(page_title: "Inbox")}
  end

  defp load(socket), do: assign(socket, items: Inbox.list(), releases: Inbox.releases())

  def handle_info(:changed, socket), do: {:noreply, load(socket)}

  def handle_event("continue", %{"id" => id}, socket) when is_binary(id),
    do: act(socket, id, &Changes.continue/2)

  def handle_event("send_failure", %{"id" => id, "commit" => commit}, socket)
      when is_binary(id) and is_binary(commit),
      do: act(socket, id, &Changes.send_failure(&1, &2, commit))

  def handle_event("rerun", %{"id" => id}, socket) when is_binary(id),
    do: act(socket, id, &CI.rerun/2)

  defp act(socket, id, action) do
    case Enum.find(socket.assigns.items, &(Integer.to_string(&1.change.id) == id)) do
      nil ->
        {:noreply, load(socket)}

      item ->
        case action.(socket.assigns.actor, item.change) do
          :ok -> {:noreply, socket |> clear_flash() |> load()}
          {:error, reason} -> {:noreply, Load.refused(socket, reason)}
        end
    end
  end

  def render(assigns) do
    ~H"""
    <.page flash={@flash} actor={@actor} connected={@connected} crumbs={[{"Inbox", ~p"/approvals"}]}>
      <h1>Inbox</h1>
      <p :if={@items == [] and @releases == []} class="muted">Nothing is waiting for a person.</p>
      <ul :if={@releases != []} class="rows inbox" aria-label="Releases">
        <li :for={release <- @releases} id={"release-#{release.id}"}>
          <.link navigate={~p"/projects/#{release.project.name}/releases/#{release.number}"}>
            <code>{release.project.name}</code>
            <span class="grow">Release {release.number}</span>
          </.link>
          <.release_badge release={release} />
          <.link
            :if={release.state == :waiting}
            class="button primary"
            navigate={~p"/projects/#{release.project.name}/releases/#{release.number}/approvals"}
          >Review the release</.link>
          <.link
            :if={release.state == :failed}
            class="button primary"
            navigate={~p"/projects/#{release.project.name}/releases/#{release.number}"}
          >See what failed</.link>
        </li>
      </ul>
      <ul :if={@items != []} class="rows inbox" aria-label="Changes">
        <li :for={item <- @items} id={"item-#{item.change.id}"}>
          <.link navigate={path(item.change)}>
            <code>{item.change.project.name} {Change.label(item.change)}</code>
            <span class="grow"><.untrusted text={item.change.title} /></span>
          </.link>
          <.link
            :if={item.gate}
            class="button primary"
            navigate={gate_path(item.change, item.gate)}
          >
            {review_label(item.gate)}
          </.link>
          <.run_badge :if={item.run} state={item.run.state} />
          <button
            :if={item.run}
            class="button"
            phx-click="continue"
            phx-value-id={item.change.id}
            aria-label={"Continue the run of #{item.change.project.name} #{Change.label(item.change)}"}
          >Continue the run</button>
          <p :if={item.run && item.run.error} class="error"><.untrusted text={item.run.error} /></p>
          <.failure :if={item.failure} failure={item.failure} change={item.change} can_act />
        </li>
      </ul>
    </.page>
    """
  end

  defp path(change), do: ~p"/projects/#{change.project.name}/changes/#{Change.label(change)}"
end
