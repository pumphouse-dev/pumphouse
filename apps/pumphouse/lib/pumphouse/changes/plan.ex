defmodule Pumphouse.Changes.Plan do
  @moduledoc "Reads the few facts that Pumphouse needs from a project's files. The files are untrusted."

  @doc "What an `intent.md` calls its change in the heading that it starts with, or nil."
  def title(text) when is_binary(text) do
    with [heading] <- Regex.run(~r/\A\s*#[ \t]+([^\r\n]+)/, text, capture: :all_but_first),
         title when title != "" <-
           heading
           |> String.trim()
           |> String.replace(~r/\Aintent(\s*:\s*|\s+[–—-]\s+|\z)/iu, "") do
      title
    else
      _ -> nil
    end
  end

  @doc "The files that a `build.md` lists under its Files heading, each in backticks at the start of a list item."
  def files(text) when is_binary(text) do
    text
    |> String.split("\n")
    |> Enum.drop_while(&(not Regex.match?(~r/\A##\s+Files\s*\z/i, &1)))
    |> Enum.drop(1)
    |> Enum.take_while(&(not Regex.match?(~r/\A##?\s/, &1)))
    |> Enum.flat_map(
      &(Regex.run(~r/\A\s*[-*]\s+`([^`]{1,500})`/, &1, capture: :all_but_first) || [])
    )
    |> Enum.uniq()
    |> Enum.take(2000)
  end

  @doc "The health check path from `pumphouse.yaml`, or `/` when the file does not name a valid one."
  def health_path(text) when is_binary(text) and byte_size(text) <= 20_000 do
    with {:ok, %{"health" => path}} when is_binary(path) <- YamlElixir.read_from_string(text),
         true <- Protocol.Types.health_path?(path) do
      path
    else
      _ -> "/"
    end
  end

  def health_path(text) when is_binary(text), do: "/"
end
