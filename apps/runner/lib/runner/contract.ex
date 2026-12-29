defmodule Runner.Contract do
  @moduledoc "Reads the commands that a project names in `pumphouse.yaml`, in the order that CI runs them."

  @commands ["setup", "lint", "test", "build"]

  def commands(text) when is_binary(text) do
    case YamlElixir.read_from_string(text) do
      {:ok, %{} = contract} ->
        case Enum.find(@commands, &(not command?(contract[&1]))) do
          nil -> {:ok, Enum.map(@commands, &{&1, contract[&1]})}
          missing -> {:error, "pumphouse.yaml has to name a #{missing} command."}
        end

      _ ->
        {:error, "pumphouse.yaml is not valid YAML."}
    end
  end

  defp command?(value), do: is_binary(value) and String.trim(value) != ""
end
