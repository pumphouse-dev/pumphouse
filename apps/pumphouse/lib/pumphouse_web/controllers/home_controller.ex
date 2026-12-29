defmodule PumphouseWeb.HomeController do
  use PumphouseWeb, :controller
  def index(conn, _params), do: redirect(conn, to: "/projects")
end
