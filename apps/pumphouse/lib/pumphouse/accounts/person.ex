defmodule Pumphouse.Accounts.Person do
  @moduledoc "Someone who signed in with GitHub. The numeric ID identifies them, because usernames can change hands."
  use Pumphouse.Schema

  schema "people" do
    field :github_id, :integer
    field :username, :string
    timestamps()
  end
end
