defmodule Pumphouse.Accounts.Invitation do
  @moduledoc "Makes one GitHub account a developer. The numeric ID is what counts, and the username is only shown."
  use Pumphouse.Schema

  schema "invitations" do
    field :github_id, :integer
    field :username, :string
    has_one :person, Pumphouse.Accounts.Person, foreign_key: :github_id, references: :github_id
    timestamps(updated_at: false)
  end
end
