defmodule PumphouseWeb.SessionHook do
  @moduledoc "Checks the session and role when a page connects, and again on every event."
  import Phoenix.Component
  import Phoenix.LiveView
  alias Pumphouse.{Accounts, RateLimit}
  alias Pumphouse.Accounts.Actor
  alias PumphouseWeb.Access

  def on_mount(:default, _params, session, socket) do
    token = session["token"]

    with {:ok, actor} <- Accounts.actor(token),
         {:role, true, _} <- {:role, Actor.allowed?(actor, Access.page_role(socket.view)), actor} do
      if connected?(socket) do
        left = DateTime.diff(actor.session.expires_at, DateTime.utc_now(), :millisecond)
        Process.send_after(self(), :session_expired, max(left, 0))
      end

      {:cont,
       socket
       |> assign(
         actor: actor,
         can_act: Actor.allowed?(actor, :developer),
         owner: actor.role == :owner,
         connected: connected?(socket),
         page_title: nil
       )
       |> attach_hook(:access, :handle_event, &check_event(token, &1, &2, &3))
       |> attach_hook(:expiry, :handle_info, &expire/2)}
    else
      :error ->
        {:halt, redirect(socket, to: "/session")}

      {:role, false, _actor} ->
        {:halt,
         socket
         |> put_flash(:error, "You do not have access to that page.")
         |> redirect(to: "/projects")}
    end
  end

  defp check_event(token, event, _params, socket) do
    needed = Access.event_role(socket.view, event)

    case Accounts.actor(token) do
      :error ->
        {:halt, redirect(socket, to: "/session")}

      {:ok, actor} ->
        cond do
          needed == nil or not Actor.allowed?(actor, needed) ->
            {:halt, put_flash(socket, :error, "You cannot do that.")}

          not RateLimit.allow?({:event, actor.session.id}, 120, 60) ->
            {:halt, put_flash(socket, :error, "Too many actions. Try again in a minute.")}

          true ->
            {:cont, assign(socket, actor: actor)}
        end
    end
  end

  defp expire(:session_expired, socket), do: {:halt, redirect(socket, to: "/session")}
  defp expire(_message, socket), do: {:cont, socket}
end
