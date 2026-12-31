defmodule PumphouseWeb.LayoutsTest do
  use Pumphouse.Case

  test "the address of every static file on a page changes with the file's contents" do
    html = visit() |> get("/session") |> html_response(200)
    [_, head] = Regex.run(~r/<head>(.*)<\/head>/s, html)
    links = Regex.scan(~r/(?:href|src|content)="([^"]+\.(?:css|js|svg|png)[^"]*)"/, head)
    assert length(links) == 7

    for [_, link] <- links do
      %URI{path: path, query: "v=" <> version} = URI.parse(link)
      body = visit() |> get("#{path}?v=#{version}") |> response(200)
      hash = :crypto.hash(:sha256, body) |> Base.encode16(case: :lower)
      assert String.starts_with?(hash, version) and byte_size(version) == 16
    end
  end
end
