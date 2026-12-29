defmodule Spike.Runner do
  @metadata "http://metadata.google.internal/computeMetadata/v1/instance/service-accounts/default/"

  def run do
    say("started", true)
    sandbox = System.get_env("SANDBOX_URL")
    if sandbox, do: say("first_command", first_command(sandbox, 3000))

    if System.get_env("SPIKE_FULL") do
      token = token()
      say("identity", Req.get!(@metadata <> "email", headers: [{"metadata-flavor", "Google"}]).body)
      {status, key} = secret(token, "spike-gemini-key")
      say("own_secret", {status, byte_size(key)})
      {other, _} = secret(token, "spike-other-secret")
      say("other_secret", other)
      say("clone", clone())
      say("memory_mb", div(:erlang.memory(:total), 1_048_576))

      if sandbox do
        prompt =
          "Use run_command to write a Python file /tmp/work/fib.py that prints the 20th Fibonacci number " <>
            "(F(1)=F(2)=1), run it, then run `ls /tmp/work`. Reply with only the number."

        say("agent_loop", Spike.Gemini.loop(key, prompt, &command(sandbox, &1)))
      end
    end

    say("done", true)
  end

  def say(name, value), do: IO.puts("RESULT #{System.os_time(:millisecond)} #{name} #{inspect(value)}")

  defp first_command(_sandbox, 0), do: :timeout

  defp first_command(sandbox, tries) do
    case Req.post(sandbox <> "/commands", body: "python3 --version; node --version", retry: false, connect_options: [timeout: 500]) do
      {:ok, %{status: 200, body: body}} ->
        body

      _ ->
        Process.sleep(100)
        first_command(sandbox, tries - 1)
    end
  end

  defp command(sandbox, text), do: Req.post!(sandbox <> "/commands", body: text, receive_timeout: 70_000).body

  defp token do
    Req.get!(@metadata <> "token", headers: [{"metadata-flavor", "Google"}]).body["access_token"]
  end

  defp secret(token, name) do
    url = "https://secretmanager.googleapis.com/v1/projects/#{System.get_env("SPIKE_PROJECT")}/secrets/#{name}/versions/latest:access"
    reply = Req.get!(url, auth: {:bearer, token})
    {reply.status, reply.body |> get_in(["payload", "data"]) |> Kernel.||("") |> Base.decode64!() |> String.trim()}
  end

  defp clone do
    {_, status} =
      System.cmd("git", ~w(-c core.hooksPath=/dev/null -c transfer.fsckObjects=true clone -q https://github.com/pumphouse-dev/pumphouse /tmp/clone), stderr_to_stdout: true)

    status
  end
end
