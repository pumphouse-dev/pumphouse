defmodule Protocol.Cost do
  @moduledoc "The tokens that one model call used. The app turns them into money with its configured prices."
  use Protocol.Message

  message do
    field :sequence, {:integer, 1..1_000_000}
    field :input_tokens, {:integer, 0..100_000_000}
    field :cached_tokens, {:integer, 0..100_000_000}
    field :output_tokens, {:integer, 0..100_000_000}
  end
end
