defmodule PumphouseWeb.InternalEndpoint do
  @moduledoc "The internal listener. Network rules admit only runners, the controller, and the owner's commands."
  use Phoenix.Endpoint, otp_app: :pumphouse

  plug Plug.RequestId
  plug Plug.Parsers, parsers: [:json], pass: [], json_decoder: JSON, length: 20_000_000
  plug PumphouseWeb.InternalRouter
end
