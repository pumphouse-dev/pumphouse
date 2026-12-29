defmodule CommandServerTest do
  use ExUnit.Case, async: true
  import Plug.Test
  alias CommandServer.{Command, Router}

  test "a command's output and status come back, with errors in order" do
    assert %{status: 3, output: "one\ntwo\n", timed_out: false, truncated: false} =
             Command.run("echo one; echo two >&2; exit 3", 10)
  end

  test "a timeout ends the command and everything it started" do
    marker = "marker-#{Base.url_encode64(:crypto.strong_rand_bytes(12), padding: false)}"

    assert %{status: nil, timed_out: true, output: "started\n"} =
             Command.run(
               "echo started; bash -c 'sleep 60; : #{marker}' & sleep 60; : #{marker}",
               1
             )

    Process.sleep(200)
    {found, _} = System.cmd("pgrep", ["-f", marker])
    assert found == ""
  end

  test "a server left running does not hold the command open" do
    {time, result} = :timer.tc(fn -> Command.run("sleep 5 & echo ready", 10) end)
    assert %{status: 0, output: "ready\n"} = result
    assert time < 3_000_000
  end

  test "long output keeps its start and end" do
    result = Command.run("echo first; head -c 5000000 /dev/zero | tr '\\0' x; echo last", 20)
    assert %{status: 0, truncated: true} = result
    assert String.starts_with?(result.output, "first\n")
    assert String.ends_with?(result.output, "last\n")
    assert byte_size(result.output) < 61_000
  end

  test "a killed command has a status, and output that is not text is still sent" do
    assert %{status: status} = Command.run("kill -9 $$", 10)
    assert status > 128
    assert %{output: output} = Command.run("printf 'a\\377\\000b'", 10)
    assert JSON.encode!(output)
  end

  test "files go in and come back unchanged" do
    path =
      Path.join(
        System.tmp_dir!(),
        "transfer-#{Base.url_encode64(:crypto.strong_rand_bytes(12), padding: false)}/a.bin"
      )

    data = :crypto.strong_rand_bytes(12_000_000)
    assert Router.call(conn(:put, "/files?path=#{path}", data), []).status == 204
    assert Router.call(conn(:get, "/files?path=#{path}"), []).resp_body == data
    File.rm_rf!(Path.dirname(path))
    assert Router.call(conn(:get, "/files?path=#{path}"), []).status == 404
    assert Router.call(conn(:put, "/files?path=relative", "x"), []).status == 400
  end

  test "malformed requests are refused" do
    for body <- [
          "",
          "{}",
          ~s({"command": 1, "seconds": 1}),
          ~s({"command": "true", "seconds": 0})
        ] do
      assert Router.call(conn(:post, "/commands", body), []).status == 400
    end
  end
end
