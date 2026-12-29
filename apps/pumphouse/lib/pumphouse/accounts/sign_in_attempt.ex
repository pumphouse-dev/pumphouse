defmodule Pumphouse.Accounts.SignInAttempt do
  @moduledoc "One sign in that is under way. It is deleted when its callback arrives, so `state` works once."
  use Pumphouse.Schema

  schema "sign_in_attempts" do
    field :state_hash, :binary, redact: true
    field :verifier, :string, redact: true
    field :expires_at, :utc_datetime_usec
  end
end
