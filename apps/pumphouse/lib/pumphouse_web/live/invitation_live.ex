defmodule PumphouseWeb.InvitationsLive do
  use PumphouseWeb, :live_view
  alias Pumphouse.Accounts
  alias PumphouseWeb.Load

  def mount(_params, _session, socket),
    do: {:ok, assign(socket, invitations: Accounts.invitations(), page_title: "Invitations")}

  def handle_event("invite", %{"username" => username}, socket) when is_binary(username) do
    case Accounts.invite(socket.assigns.actor, username) do
      {:ok, _invitation} -> {:noreply, socket |> reload() |> Load.reset_form("invite")}
      {:error, reason} -> {:noreply, Load.refused(socket, reason)}
    end
  end

  def handle_event("revoke", %{"id" => id}, socket) when is_binary(id) do
    case Enum.find(socket.assigns.invitations, &(Integer.to_string(&1.id) == id)) do
      nil ->
        {:noreply, reload(socket)}

      invitation ->
        :ok = Accounts.revoke(socket.assigns.actor, invitation)
        {:noreply, reload(socket)}
    end
  end

  defp reload(socket),
    do: socket |> clear_flash() |> assign(invitations: Accounts.invitations())

  def render(assigns) do
    ~H"""
    <.page
      flash={@flash}
      actor={@actor}
      connected={@connected}
      crumbs={[{"Invitations", ~p"/invitations"}]}
    >
      <h1>Invitations</h1>
      <p class="muted">
        An invited person can act in every project, and their agents spend from each project's limit. They sign in with GitHub.
      </p>
      <section class="panel">
        <form id="invite" phx-submit="invite" class="write">
          <label for="username">GitHub username</label>
          <input
            id="username"
            name="username"
            autocomplete="off"
            spellcheck="false"
            maxlength="40"
            required
          />
          <button class="button primary" type="submit" phx-disable-with="Inviting">Invite</button>
        </form>
      </section>
      <p :if={@invitations == []} class="muted">Nobody is invited yet.</p>
      <ul :if={@invitations != []} class="rows">
        <li :for={invitation <- @invitations}>
          <span class="grow">
            <strong>{name(invitation)}</strong>
            <span class="muted">GitHub ID {invitation.github_id}</span>
          </span>
          <span class="muted">{if invitation.person,
            do: "Has signed in",
            else: "Has not signed in yet"}</span>
          <button
            class="button destructive"
            phx-click="revoke"
            phx-value-id={invitation.id}
            aria-label={"Revoke the invitation of #{name(invitation)}"}
          >Revoke</button>
        </li>
      </ul>
    </.page>
    """
  end

  # Someone who signed in after changing their username is shown under the new one.
  defp name(%{person: nil, username: username}), do: username
  defp name(%{person: %{username: username}}), do: username
end
