defmodule Runner.Gemini do
  @moduledoc """
  Calls Gemini's Interactions API. Nothing is stored at Google, so every call sends the whole
  conversation, and the model's own steps go back exactly as they came.
  """

  @enforce_keys [:key]
  defstruct [
    :key,
    url: "https://generativelanguage.googleapis.com/v1beta/interactions",
    patience: 300_000,
    pause: 8_000
  ]

  def new(key, options \\ []) when is_binary(key), do: struct!(%__MODULE__{key: key}, options)

  @doc "Makes one model call. A busy or limited API is waited out for up to five minutes."
  def call(%__MODULE__{} = gemini, model, system, tools, history)
      when is_binary(model) and is_binary(system) and is_list(tools) and is_list(history) do
    body = %{model: model, store: false, system_instruction: system, input: history, tools: tools}
    request(gemini, body, System.monotonic_time(:millisecond) + gemini.patience)
  end

  defp request(gemini, body, deadline) do
    case Req.post(gemini.url,
           json: body,
           headers: [{"x-goog-api-key", gemini.key}],
           receive_timeout: 240_000,
           retry: false
         ) do
      {:ok, %{status: 200, body: %{"steps" => steps} = reply}} when is_list(steps) ->
        {:ok, steps, usage(reply["usage"])}

      # Only the owner can add credit, so waiting would not help.
      {:ok, %{status: 402}} ->
        {:error, {:failed, "Gemini has no prepaid credit left. The owner has to add some."}}

      {:ok, %{status: status}} when status in [408, 429, 500, 502, 503, 504] ->
        wait(gemini, body, deadline, "Gemini answered #{status} for five minutes.")

      {:ok, %{status: status, body: reply}} ->
        {:error, {:failed, "Gemini refused the request with #{status}: #{message(reply)}"}}

      {:error, error} ->
        wait(
          gemini,
          body,
          deadline,
          "Gemini could not be reached for five minutes: #{Exception.message(error)}"
        )
    end
  end

  defp wait(gemini, body, deadline, reason) do
    if System.monotonic_time(:millisecond) + gemini.pause < deadline do
      Process.sleep(gemini.pause)
      request(gemini, body, deadline)
    else
      {:error, {:interrupted, reason}}
    end
  end

  # Thinking is billed as output.
  defp usage(usage) when is_map(usage) do
    count = fn name ->
      if is_integer(usage[name]) and usage[name] >= 0, do: usage[name], else: 0
    end

    %{
      input: count.("total_input_tokens") + count.("total_tool_use_tokens"),
      cached: count.("total_cached_tokens"),
      output: count.("total_output_tokens") + count.("total_thought_tokens")
    }
  end

  defp usage(_missing), do: %{input: 0, cached: 0, output: 0}

  defp message(%{"error" => %{"message" => message}}) when is_binary(message),
    do: String.slice(message, 0, 500)

  defp message(_reply), do: "no reason given"

  @doc "The text that the model wrote for people in one reply."
  def text(steps) when is_list(steps) do
    for(%{"type" => "model_output"} = step <- steps, text <- content(step["content"]), do: text)
    |> Enum.join("\n")
  end

  defp content(text) when is_binary(text), do: [text]

  defp content(parts) when is_list(parts),
    do: for(%{"type" => "text", "text" => text} when is_binary(text) <- parts, do: text)

  defp content(_other), do: []

  @doc "The tool calls in one reply. Arguments that are not an object count as empty."
  def calls(steps) when is_list(steps) do
    for %{"type" => "function_call", "id" => id, "name" => name} = step <- steps do
      %{
        id: id,
        name: name,
        arguments: if(is_map(step["arguments"]), do: step["arguments"], else: %{})
      }
    end
  end

  def result(%{id: id, name: name}, text) when is_binary(text) do
    %{type: "function_result", call_id: id, name: name, result: [%{type: "text", text: text}]}
  end

  def user(text) when is_binary(text),
    do: %{type: "user_input", content: [%{type: "text", text: text}]}
end
