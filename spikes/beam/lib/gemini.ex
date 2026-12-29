defmodule Spike.Gemini do
  @url "https://generativelanguage.googleapis.com/v1beta/interactions"
  @tools [
    %{
      type: "function",
      name: "run_command",
      description: "Runs a shell command in the sandbox and returns its exit status and output.",
      parameters: %{type: "object", properties: %{command: %{type: "string"}}, required: ["command"]}
    }
  ]

  # The whole history is sent each time, because nothing is stored at Google.
  def loop(key, prompt, run_command) do
    turn(key, [%{type: "user_input", content: prompt}], run_command, %{turns: 0, calls: 0})
  end

  defp turn(_key, _history, _run, %{turns: 12}), do: {:error, :too_many_turns}

  defp turn(key, history, run, counts) do
    model = System.get_env("SPIKE_MODEL", "gemini-3.8-flash")
    body = %{model: model, store: false, input: history, tools: @tools}

    case post(key, body, System.monotonic_time(:second) + 300) do
      {:ok, %{status: 200, body: %{"steps" => steps} = reply}} ->
        IO.puts("GEMINI usage=#{JSON.encode!(reply["usage"])} steps=#{inspect(Enum.map(steps, & &1["type"]))}")
        calls = Enum.filter(steps, &(&1["type"] == "function_call"))
        counts = %{turns: counts.turns + 1, calls: counts.calls + length(calls)}

        if calls == [] do
          {:ok, counts, steps |> Enum.filter(&(&1["type"] == "model_output")) |> inspect()}
        else
          results = Enum.map(calls, &result(&1, run))
          turn(key, history ++ steps ++ results, run, counts)
        end

      {:ok, %{status: status, body: body}} ->
        {:error, {status, body}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  # The runner waits out busy and rate limit answers for up to five minutes, as the spec says.
  defp post(key, body, deadline) do
    reply = Req.post(@url, json: body, headers: [{"x-goog-api-key", key}], receive_timeout: 90_000, retry: false)

    busy =
      case reply do
        {:ok, %{status: status}} when status in [429, 500, 503] -> status
        {:error, %{reason: :timeout}} -> :timeout
        _ -> nil
      end

    if busy && System.monotonic_time(:second) < deadline do
      IO.puts("GEMINI busy #{busy}")
      Process.sleep(8_000)
      post(key, body, deadline)
    else
      reply
    end
  end

  defp result(%{"id" => id, "name" => name, "arguments" => arguments}, run) do
    IO.puts("GEMINI call #{name} #{inspect(arguments)}")
    text = run.(arguments["command"] || "")
    %{type: "function_result", name: name, call_id: id, result: [%{type: "text", text: text}]}
  end
end
