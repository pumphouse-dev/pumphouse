defmodule Protocol.RunEvent do
  @moduledoc "One thing that happened in a run, in the order it happened."
  use Protocol.Message

  message do
    field :sequence, {:integer, 1..1_000_000}
    field :kind, {:enum, [:status, :message, :command, :output, :refused, :pushed]}
    field :text, {:string, 70_000}
  end
end
