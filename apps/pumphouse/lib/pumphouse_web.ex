defmodule PumphouseWeb do
  @moduledoc "What each kind of web module imports."

  def static_paths, do: ~w(assets favicon.svg apple-touch-icon.png og.png)

  def live_view do
    quote do
      use Phoenix.LiveView
      on_mount PumphouseWeb.SessionHook
      unquote(html())
    end
  end

  def component do
    quote do
      use Phoenix.Component
      unquote(html())
    end
  end

  def controller do
    quote do
      use Phoenix.Controller, formats: [:html, :json]
      import Plug.Conn
    end
  end

  def json_controller do
    quote do
      use Phoenix.Controller, formats: [:json]
      import Plug.Conn
      import PumphouseWeb.Api
    end
  end

  defp html do
    quote do
      import PumphouseWeb.Components
      alias Phoenix.LiveView.JS
      alias Pumphouse.Changes.Change

      use Phoenix.VerifiedRoutes,
        endpoint: PumphouseWeb.Endpoint,
        router: PumphouseWeb.Router,
        statics: PumphouseWeb.static_paths()
    end
  end

  defmacro __using__(which) when is_atom(which), do: apply(__MODULE__, which, [])
end
