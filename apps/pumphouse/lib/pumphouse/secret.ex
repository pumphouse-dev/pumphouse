defmodule Pumphouse.Secret do
  @moduledoc "Random tokens, and the hashes that stand in for them in the database."

  def generate, do: 32 |> :crypto.strong_rand_bytes() |> Base.url_encode64(padding: false)
  def hash(token) when is_binary(token), do: :crypto.hash(:sha256, token)

  def equal?(left, right) when is_binary(left) and is_binary(right),
    do: Plug.Crypto.secure_compare(left, right)

  def equal?(_left, _right), do: false
end
