defmodule Protocol.Instruction do
  @moduledoc "What a person told the agent, labeled with its author."
  use Protocol.Message

  message do
    field :id, Types.id()
    field :author, {:string, 100}
    field :text, {:string, 20_000}
  end
end
