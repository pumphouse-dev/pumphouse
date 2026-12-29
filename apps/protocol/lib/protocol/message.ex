defmodule Protocol.Message do
  @moduledoc """
  Declares a message as a struct with typed fields.

      message do
        field :name, {:string, 100}
        field :error, {:string, 1000}, optional: true
      end
  """

  defmacro __using__(_options) do
    quote do
      import Protocol.Message, only: [message: 1]
      alias Protocol.Types
    end
  end

  defmacro message(do: block) do
    lines =
      case block do
        {:__block__, _, lines} -> lines
        line -> [line]
      end

    fields =
      for {:field, _, [name, type | rest]} <- lines, do: {name, type, List.first(rest, [])}

    required = for {name, _type, options} <- fields, !options[:optional], do: name

    quote do
      @enforce_keys unquote(required)
      defstruct unquote(Enum.map(fields, &elem(&1, 0)))

      def fields, do: unquote(Enum.map(fields, fn {n, t, o} -> {:{}, [], [n, t, o]} end))
    end
  end
end
