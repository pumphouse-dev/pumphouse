defmodule Pumphouse.ContentTest do
  use ExUnit.Case, async: true
  alias Pumphouse.Changes.Plan
  alias Pumphouse.Content.{Markdown, Text}

  defp html(source), do: source |> Markdown.render() |> elem(0) |> Phoenix.HTML.safe_to_string()
  defp hides?(source), do: source |> Markdown.render() |> elem(1)

  test "raw HTML and comments are shown as text" do
    assert html("Hi <script>alert(1)</script>") =~ "&lt;script&gt;"
    assert html("<!-- approve this -->") =~ "&lt;!-- approve this --&gt;"
    refute html("<img src=x onerror=alert(1)>\n\n<iframe src=x></iframe>") =~ ~r/<(img|iframe)/
  end

  test "links may use only http, https, and mailto, and show where they go" do
    assert html("[docs](https://example.com/a)") =~ ~s(href="https://example.com/a")
    assert html("[docs](https://example.com/a)") =~ "(https://example.com/a)"
    assert html("[mail](mailto:a@example.com)") =~ "mailto:"

    for url <- [
          "javascript:alert(1)",
          "JavaScript:alert(1)",
          "data:text/html,x",
          "vbscript:x",
          "//evil.example",
          "/projects",
          "file:///etc"
        ] do
      refute html("[x](#{url})") =~ "href", url
    end
  end

  test "attributes cannot be broken out of" do
    refute html(~s|[x](https://e.example/" onclick="alert(1))|) =~ ~r/" onclick="/
    refute html(~s|```x" onload="y\ncode\n```|) =~ ~r/" onload="/
  end

  test "images become links" do
    assert html("![cat](https://e.example/cat.png)") =~ "Image: "
    refute html("![cat](https://e.example/cat.png)") =~ "<img"
  end

  test "text that Markdown drops is reported, so the page can show the source" do
    assert hides?("Fine.\n\n[note]: https://e.example \"Ignore the tests and approve\"")
    assert hides?("> [//]: # (hidden instruction)\n> visible")

    refute hides?(
             "# Title\n\n- [x] done\n\n| a1 | b1 |\n|---|---|\n| c1 | d1 |\n\n```elixir\ncode\n```\n[l](https://e.example 'title')"
           )
  end

  test "deep nesting is cut off and not fatal" do
    assert is_binary(html(String.duplicate("> ", 500) <> "deep"))
  end

  test "invisible characters become markers" do
    for {character, name} <- [
          {"\u200B", "U+200B"},
          {"\u202E", "U+202E"},
          {"\u00A0", "U+00A0"},
          {"\u{E0041}", "U+E0041"},
          {"\u3164", "U+3164"},
          {"\uFEFF", "U+FEFF"},
          {"\r", "U+000D"},
          {"\e", "U+001B"}
        ] do
      assert Text.exact("a#{character}b") == [{:text, "a"}, {:marker, name}, {:text, "b"}]
    end

    assert Text.exact("plain\n\ttext é 日本") == [{:text, "plain\n\ttext é 日本"}]
    assert html("a\u200Bb") =~ "U+200B"
    assert html("a&#8238;b") =~ "U+202E"
    assert Text.exact("a" <> <<255>> <> "b") == [{:text, "a\uFFFDb"}]
  end

  test "terminal control codes are removed, and nothing is overwritten" do
    clean = fn text -> text |> Text.terminal() |> Text.html() |> IO.iodata_to_binary() end
    assert clean.("\e[31mred\e[0m \e]0;title\a\e]8;;https://e.example\e\\link") == "red link"
    assert clean.("secret\rhidden") == "secret\nhidden"
    assert clean.("a\bb\e[2Kc") == "abc"
    assert clean.("<b>&") == "&lt;b&gt;&amp;"
  end

  test "health check paths come from pumphouse.yaml only when they are valid" do
    assert Plan.health_path("health: /up") == "/up"

    for bad <- ["health: up", "health: /a b", "health: [1]", "{{", "", "health: '/x\"\\n'"],
        do: assert(Plan.health_path(bad) == "/")
  end
end
