defmodule Pumphouse.Repo do
  use Ecto.Repo, otp_app: :pumphouse, adapter: Ecto.Adapters.SQLite3
end
