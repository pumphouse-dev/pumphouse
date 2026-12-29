defmodule Protocol.Types do
  @moduledoc "Field types that several messages share, and the checks for values used in names and paths."

  @project ~r/\A(?=.{3,40}\z)[a-z](?:[a-z0-9]|-(?=[a-z0-9]))*\z/
  @change ~r/\A[0-9]{4,6}\z/
  @commit ~r/\A[0-9a-f]{40}\z/
  @digest ~r/\Asha256:[0-9a-f]{64}\z/
  @health_path ~r/\A\/[A-Za-z0-9._~\/-]*\z/
  @timestamp ~r/\A\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(\.\d+)?Z\z/

  def project, do: {:format, 40, @project}
  def change, do: {:format, 6, @change}
  def commit, do: {:format, 40, @commit}
  def digest, do: {:format, 71, @digest}
  def health_path, do: {:format, 200, @health_path}
  def timestamp, do: {:format, 40, @timestamp}
  def id, do: {:integer, 1..9_007_199_254_740_991}
  def error, do: {:string, 20_000}

  def project?(value) when is_binary(value), do: Regex.match?(@project, value)

  def health_path?(value) when is_binary(value),
    do: Regex.match?(@health_path, value) and byte_size(value) <= 200

  def digest?(value) when is_binary(value), do: Regex.match?(@digest, value)
  def commit?(value) when is_binary(value), do: Regex.match?(@commit, value)
end
