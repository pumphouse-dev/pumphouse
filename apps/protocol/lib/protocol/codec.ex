defmodule Protocol.Codec do
  @moduledoc """
  The messages that Pumphouse's programs send each other.

  Each message is a struct declared with `use Protocol.Message`. `decode/2` is the only way
  to build one from outside data, and it refuses anything that the struct does not declare.
  """

  @doc "Turns a decoded JSON object into a message, or explains why it cannot."
  def decode(module, data) when is_atom(module) and is_map(data) and not is_struct(data) do
    fields = module.fields()
    known = Map.new(fields, fn {name, _type, _options} -> {Atom.to_string(name), name} end)

    case Enum.find(Map.keys(data), &(not is_map_key(known, &1))) do
      nil -> decode_fields(module, fields, data)
      unknown -> {:error, "unknown field #{inspect(unknown)}"}
    end
  end

  def decode(module, _data) when is_atom(module), do: {:error, "expected an object"}

  @doc "Turns a message into plain data that can be sent as JSON."
  def encode(%module{} = message) do
    Map.new(module.fields(), fn {name, _type, _options} ->
      {Atom.to_string(name), encode_value(Map.fetch!(message, name))}
    end)
  end

  defp encode_value(nil), do: nil
  defp encode_value(value) when is_boolean(value), do: value
  defp encode_value(value) when is_atom(value), do: Atom.to_string(value)
  defp encode_value(value) when is_list(value), do: Enum.map(value, &encode_value/1)
  defp encode_value(value) when is_struct(value), do: encode(value)
  defp encode_value(value) when is_binary(value) or is_integer(value), do: value

  defp decode_fields(module, fields, data) do
    fields
    |> Enum.reduce_while([], fn {name, type, options}, decoded ->
      case decode_field(data[Atom.to_string(name)], type, options) do
        {:ok, value} -> {:cont, [{name, value} | decoded]}
        {:error, reason} -> {:halt, {:error, "#{name}: #{reason}"}}
      end
    end)
    |> case do
      {:error, reason} -> {:error, reason}
      decoded -> {:ok, struct!(module, decoded)}
    end
  end

  defp decode_field(nil, _type, options) do
    if options[:optional], do: {:ok, nil}, else: {:error, "is required"}
  end

  defp decode_field(value, type, _options), do: decode_value(value, type)

  defp decode_value(value, {:string, max}) when is_binary(value) do
    cond do
      byte_size(value) > max -> {:error, "is too long"}
      not String.valid?(value) or String.contains?(value, <<0>>) -> {:error, "is not text"}
      true -> {:ok, value}
    end
  end

  defp decode_value(value, {:format, max, pattern}) when is_binary(value) do
    with {:ok, value} <- decode_value(value, {:string, max}) do
      if Regex.match?(pattern, value), do: {:ok, value}, else: {:error, "has the wrong format"}
    end
  end

  defp decode_value(value, {:integer, first..last//1}) when is_integer(value) do
    if value in first..last, do: {:ok, value}, else: {:error, "is out of range"}
  end

  defp decode_value(value, :boolean) when is_boolean(value), do: {:ok, value}

  defp decode_value(value, {:enum, allowed}) when is_binary(value) do
    case Enum.find(allowed, &(Atom.to_string(&1) == value)) do
      nil -> {:error, "is not an allowed value"}
      atom -> {:ok, atom}
    end
  end

  defp decode_value(value, {:list, type, max}) when is_list(value) do
    if length(value) > max do
      {:error, "has too many items"}
    else
      value
      |> Enum.reduce_while({:ok, []}, fn item, {:ok, items} ->
        case decode_value(item, type) do
          {:ok, item} -> {:cont, {:ok, [item | items]}}
          {:error, reason} -> {:halt, {:error, reason}}
        end
      end)
      |> case do
        {:ok, items} -> {:ok, Enum.reverse(items)}
        {:error, reason} -> {:error, reason}
      end
    end
  end

  defp decode_value(value, {:message, module}), do: decode(module, value)
  defp decode_value(_value, _type), do: {:error, "has the wrong type"}
end
