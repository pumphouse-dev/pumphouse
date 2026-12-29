defmodule Pumphouse.Content.Markdown do
  @moduledoc """
  Turns untrusted Markdown into HTML. The HTML is built here from the parsed document, so it
  can only contain the elements in this module. Raw HTML is shown as text.
  """

  alias Pumphouse.Content.Text

  @extensions [table: true, strikethrough: true, tasklist: true, autolink: true]
  @max_depth 40

  @doc """
  Returns safe HTML, and whether the source has words that the HTML does not show. Markdown
  hides some text by design, such as unused link definitions, and a page must then show the source.
  """
  def render(source) when is_binary(source) do
    source = String.replace_invalid(source)

    case MDEx.parse_document(source, extension: @extensions) do
      {:ok, %MDEx.Document{nodes: nodes}} ->
        {html, shown} = Enum.map_reduce(nodes, [], &node(&1, &2, 0))
        {{:safe, html}, hides_words?(source, shown)}

      {:error, _reason} ->
        {{:safe, ["<pre>", text(source), "</pre>"]}, false}
    end
  end

  # Each clause returns HTML and adds what a reader can see to `shown`.
  defp node(_node, shown, @max_depth), do: {"", shown}
  defp node(%MDEx.Text{literal: literal}, shown, _), do: {text(literal), [literal | shown]}
  defp node(%MDEx.SoftBreak{}, shown, _), do: {"\n", shown}
  defp node(%MDEx.LineBreak{}, shown, _), do: {"<br>", shown}
  defp node(%MDEx.ThematicBreak{}, shown, _), do: {"<hr>", shown}

  defp node(%MDEx.Code{literal: literal}, shown, _),
    do: {["<code>", text(literal), "</code>"], [literal | shown]}

  defp node(%MDEx.HtmlInline{literal: literal}, shown, _),
    do: {[~s(<code class="raw">), text(literal), "</code>"], [literal | shown]}

  defp node(%MDEx.HtmlBlock{literal: literal}, shown, _),
    do: {[~s(<pre class="raw">), text(literal), "</pre>"], [literal | shown]}

  defp node(%MDEx.CodeBlock{literal: literal, info: info}, shown, _) do
    label =
      if info in [nil, ""], do: "", else: [~s(<span class="language">), text(info), "</span>"]

    {[label, "<pre><code>", text(literal), "</code></pre>"], [literal, info || "" | shown]}
  end

  defp node(%MDEx.Paragraph{nodes: nodes}, shown, depth), do: wrap("p", nodes, shown, depth)
  defp node(%MDEx.Strong{nodes: nodes}, shown, depth), do: wrap("strong", nodes, shown, depth)
  defp node(%MDEx.Emph{nodes: nodes}, shown, depth), do: wrap("em", nodes, shown, depth)
  defp node(%MDEx.Strikethrough{nodes: nodes}, shown, depth), do: wrap("del", nodes, shown, depth)

  defp node(%MDEx.BlockQuote{nodes: nodes}, shown, depth),
    do: wrap("blockquote", nodes, shown, depth)

  defp node(%MDEx.ListItem{nodes: nodes}, shown, depth), do: wrap("li", nodes, shown, depth)

  # The page already has its own title, so headings start one level down.
  defp node(%MDEx.Heading{nodes: nodes, level: level}, shown, depth) when level in 1..6 do
    wrap("h#{min(level + 1, 6)}", nodes, shown, depth)
  end

  defp node(%MDEx.List{nodes: nodes, list_type: :ordered, start: start}, shown, depth)
       when is_integer(start) do
    {html, shown} = children(nodes, shown, depth)
    {[~s(<ol start="#{start}">), html, "</ol>"], shown}
  end

  defp node(%MDEx.List{nodes: nodes}, shown, depth), do: wrap("ul", nodes, shown, depth)

  defp node(%MDEx.TaskItem{nodes: nodes, checked: checked}, shown, depth) do
    {html, shown} = children(nodes, shown, depth)
    {[~s(<li class="task">), if(checked, do: "☑ ", else: "☐ "), html, "</li>"], shown}
  end

  defp node(%MDEx.Table{nodes: rows}, shown, depth), do: wrap("table", rows, shown, depth)

  defp node(%MDEx.TableRow{nodes: cells, header: header}, shown, depth) do
    tag = if header, do: "th", else: "td"

    {html, shown} =
      Enum.map_reduce(cells, shown, fn %MDEx.TableCell{nodes: nodes}, shown ->
        wrap(tag, nodes, shown, depth + 1)
      end)

    {["<tr>", html, "</tr>"], shown}
  end

  # A link shows where it goes. Images are not loaded, so they become links too.
  defp node(%MDEx.Link{nodes: nodes, url: url, title: title}, shown, depth),
    do: link(nodes, url, title, "", shown, depth)

  defp node(%MDEx.Image{nodes: nodes, url: url, title: title}, shown, depth),
    do: link(nodes, url, title, "Image: ", shown, depth)

  defp node(%{nodes: nodes}, shown, depth), do: children(nodes, shown, depth)

  defp node(%{literal: literal}, shown, _) when is_binary(literal),
    do: {text(literal), [literal | shown]}

  defp node(_other, shown, _), do: {"", shown}

  defp link(nodes, url, title, prefix, shown, depth) do
    {label, inside} = children(nodes, [], depth)
    label_text = inside |> Enum.reverse() |> Enum.join()
    title = title || ""

    target =
      if label_text in [url, String.replace_prefix(url, "mailto:", "")], do: "", else: " (#{url})"

    extra = if title == "", do: target, else: "#{target} “#{title}”"

    html =
      if allowed_link?(url) do
        [
          ~s(<a rel="noopener noreferrer nofollow" target="_blank" href="),
          Text.escape(url),
          ~s(">),
          prefix,
          label,
          "</a>"
        ]
      else
        [prefix, label]
      end

    {[html, if(extra == "", do: "", else: [~s(<span class="target">), text(extra), "</span>"])],
     [url, title | inside ++ shown]}
  end

  defp allowed_link?(url) do
    case URI.new(url) do
      {:ok, %URI{scheme: scheme, host: host}}
      when scheme in ["http", "https"] and is_binary(host) and host != "" ->
        true

      {:ok, %URI{scheme: "mailto"}} ->
        true

      _ ->
        false
    end
  end

  defp wrap(tag, nodes, shown, depth) do
    {html, shown} = children(nodes, shown, depth)
    {["<", tag, ">", html, "</", tag, ">"], shown}
  end

  defp children(nodes, shown, depth), do: Enum.map_reduce(nodes, shown, &node(&1, &2, depth + 1))

  defp text(literal), do: literal |> Text.exact() |> Text.html()

  defp hides_words?(source, shown) do
    visible = shown |> Enum.join(" ") |> words() |> Enum.frequencies()

    source
    |> words()
    |> Enum.frequencies()
    |> Enum.any?(fn {word, count} -> count > Map.get(visible, word, 0) end)
  end

  # Percent encoding and entities are written differently in the source, so an exact match is not always possible.
  # A false alarm only shows the source as well.
  defp words(text), do: ~r/\p{L}[\p{L}\p{N}]+/u |> Regex.scan(text) |> List.flatten()
end
