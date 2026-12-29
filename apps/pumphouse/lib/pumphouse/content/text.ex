defmodule Pumphouse.Content.Text do
  @moduledoc """
  Prepares untrusted plain text for a page. The result is a list of text and markers, and the
  page escapes both. A marker stands for a character that a reader could not see.
  """

  # Formatting, control, private, and unassigned characters, blanks that look like nothing, and unusual spaces.
  defp invisible do
    ~r/(?![\n\t])[\p{C}\p{Zl}\p{Zp}\x{34F}\x{115F}\x{1160}\x{17B4}\x{17B5}\x{180B}-\x{180F}\x{2800}\x{3164}\x{FE00}-\x{FE0F}\x{FFA0}\x{E0100}-\x{E01EF}]|(?! )\p{Zs}/u
  end

  @doc "Text whose every character matters, such as a stage file or a diff."
  def exact(text) when is_binary(text) do
    text
    |> String.replace_invalid()
    |> then(&Regex.split(invisible(), &1, include_captures: true))
    |> Enum.reject(&(&1 == ""))
    |> Enum.map(fn part ->
      if Regex.match?(~r/\A(?:#{invisible().source})\z/u, part),
        do: {:marker, name(part)},
        else: {:text, part}
    end)
  end

  @doc "Output from a terminal, whose control codes are removed. A bare carriage return starts a new line, so it hides nothing."
  def terminal(text) when is_binary(text) do
    text
    |> String.replace_invalid()
    |> String.replace(~r/\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)?/, "")
    |> String.replace(~r/\x1b[PX^_][^\x1b]*(?:\x1b\\)?/, "")
    |> String.replace(~r/\x1b\[[0-?]*[ -\/]*[@-~]/, "")
    |> String.replace(~r/\x1b[ -\/]*[0-~]?/, "")
    |> String.replace("\r\n", "\n")
    |> String.replace("\r", "\n")
    |> String.replace(~r/[\x00-\x08\x0b-\x1f\x7f]/, "")
    |> exact()
  end

  @doc "The same text as safe HTML."
  def html(parts) when is_list(parts) do
    for part <- parts do
      case part do
        {:text, text} ->
          escape(text)

        {:marker, name} ->
          [~s(<span class="marker" title="Invisible character">), name, "</span>"]
      end
    end
  end

  def escape(text) when is_binary(text), do: text |> Plug.HTML.html_escape_to_iodata()

  defp name(<<character::utf8>>),
    do: "U+" <> (character |> Integer.to_string(16) |> String.pad_leading(4, "0"))
end
