defmodule Protocol.Finding do
  @moduledoc "One problem that a review found."
  use Protocol.Message

  message do
    field :severity, {:enum, [:major, :moderate, :minor]}
    field :path, {:string, 1000}
    field :line, {:integer, 1..10_000_000}, optional: true
    field :summary, {:string, 500}
    field :detail, {:string, 10_000}
  end
end
