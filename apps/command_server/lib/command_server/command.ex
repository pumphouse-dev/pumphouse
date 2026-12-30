defmodule CommandServer.Command do
  @moduledoc """
  Runs one command in its own process group, so a timeout ends everything it started.

  Output goes to a file and not a pipe. A server that the command leaves running would hold a
  pipe open, and the command would seem never to end.
  """

  @kept 60_000
  @max_output 100_000_000

  def run(command, seconds) when is_binary(command) and is_integer(seconds) do
    output = Path.join(System.tmp_dir!(), "output-#{random_name()}")

    start =
      "setpgrp(0, 0); open(STDIN, '<', '/dev/null'); open(STDOUT, '>', shift); open(STDERR, '>&', STDOUT); exec @ARGV"

    port =
      Port.open({:spawn_executable, System.find_executable("perl")}, [
        :exit_status,
        args: ["-e", start, output, "bash", "-c", command]
      ])

    deadline = System.monotonic_time(:millisecond) + seconds * 1000

    # A quick command can end before its process ID is read. Its status has then already arrived.
    ended =
      case Port.info(port, :os_pid) do
        {:os_pid, pid} -> wait(port, pid, output, deadline)
        nil -> receive do: ({^port, {:exit_status, status}} -> status)
      end

    {text, truncated} = read(output)
    File.rm(output)

    %{
      status: if(is_integer(ended), do: ended),
      timed_out: ended == :timed_out,
      too_much_output: ended == :too_much_output,
      truncated: truncated,
      output: text
    }
  end

  defp wait(port, pid, output, deadline) do
    receive do
      {^port, {:exit_status, status}} -> status
    after
      250 ->
        size = with {:ok, %File.Stat{size: size}} <- File.stat(output), do: size

        cond do
          System.monotonic_time(:millisecond) > deadline -> stop(port, pid, :timed_out)
          is_integer(size) and size > @max_output -> stop(port, pid, :too_much_output)
          true -> wait(port, pid, output, deadline)
        end
    end
  end

  defp stop(port, pid, reason) do
    System.cmd("kill", ["-KILL", "--", "-#{pid}"], stderr_to_stdout: true)

    receive do
      {^port, {:exit_status, _}} -> reason
    after
      5_000 -> reason
    end
  end

  # The start and the end of long output are the most useful parts.
  defp read(path) do
    with {:ok, %File.Stat{size: size}} <- File.stat(path),
         {:ok, file} <- File.open(path, [:read, :binary]) do
      text =
        if size <= @kept do
          part(file, 0, @kept)
        else
          half = div(@kept, 2)

          part(file, 0, half) <>
            "\n[#{size - @kept} bytes left out]\n" <> part(file, size - half, half)
        end

      File.close(file)
      {String.replace_invalid(text) |> String.replace(<<0>>, "\uFFFD"), size > @kept}
    else
      _ -> {"", false}
    end
  end

  defp random_name, do: Base.url_encode64(:crypto.strong_rand_bytes(12), padding: false)

  defp part(file, from, length) do
    case :file.pread(file, from, length) do
      {:ok, data} -> data
      _ -> ""
    end
  end
end
