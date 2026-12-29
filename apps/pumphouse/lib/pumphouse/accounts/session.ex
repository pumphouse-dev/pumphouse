defmodule Pumphouse.Accounts.Session do
  @moduledoc "A human session. Only a hash of its token is stored."
  use Pumphouse.Schema

  schema "sessions" do
    field :token_hash, :binary, redact: true
    field :expires_at, :utc_datetime_usec
    belongs_to :person, Pumphouse.Accounts.Person
    timestamps(updated_at: false)
  end
end
