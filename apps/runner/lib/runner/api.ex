defmodule Runner.Api do
  @moduledoc """
  Talks to the app about this run. If the app cannot be reached, each call keeps trying for
  up to five minutes.
  """
  alias Protocol.{Codec, Cost, GitHubToken, Run, RunEvent, RunToken, RunUpdate}

  @enforce_keys [:url, :state]
  defstruct [:url, :state, patience: 300_000, pause: 5_000]

  @max_text 60_000

  def new(url, token, options \\ []) when is_binary(url) and is_binary(token) do
    {:ok, state} =
      Agent.start_link(fn -> %{token: token, renew_at: soon(), sequence: 0, cost_sequence: 0} end)

    struct!(%__MODULE__{url: url, state: state}, options)
  end

  # Tokens last an hour, so one is replaced long before that.
  defp soon, do: System.monotonic_time(:second) + 25 * 60

  def describe(%__MODULE__{} = api, history? \\ false) when is_boolean(history?) do
    with {:ok, body} <- call(api, :get, if(history?, do: "?history=true", else: ""), nil),
         {:ok, %Run{active: true} = run} <- Codec.decode(Run, body) do
      {:ok, run}
    else
      {:ok, %Run{active: false}} ->
        {:error, :ended}

      {:error, reason} when is_binary(reason) ->
        {:error, {:failed, "The app sent something unexpected: #{reason}"}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  def event(%__MODULE__{} = api, kind, text) when is_atom(kind) and is_binary(text) do
    sequence = next(api, :sequence)
    text = text |> String.replace_invalid() |> String.replace(<<0>>, "\uFFFD") |> shorten()
    update(api, :running, events: [%RunEvent{sequence: sequence, kind: kind, text: text}])
  end

  defp shorten(text) when byte_size(text) <= @max_text, do: text

  defp shorten(text),
    do:
      (text |> binary_part(0, @max_text) |> String.replace_invalid("")) <>
        "\n[The rest is left out.]"

  def cost(%__MODULE__{} = api, %{input: input, cached: cached, output: output}) do
    cost = %Cost{
      sequence: next(api, :cost_sequence),
      input_tokens: input,
      cached_tokens: cached,
      output_tokens: output
    }

    update(api, :running, costs: [cost])
  end

  def pushed(%__MODULE__{} = api, commit) when is_binary(commit) do
    with :ok <- event(api, :pushed, commit), do: update(api, :running, pushed: commit)
  end

  def finish(%__MODULE__{} = api, result) when is_list(result), do: update(api, :finished, result)

  def finish(%__MODULE__{} = api, state, error) when is_atom(state) and is_binary(error),
    do: update(api, state, error: error)

  defp update(api, state, fields) do
    body = Codec.encode(struct!(%RunUpdate{state: state, events: [], costs: []}, fields))
    with {:ok, _body} <- call(api, :patch, "", body), do: :ok
  end

  def github_token(%__MODULE__{} = api) do
    with {:ok, body} <- call(api, :post, "/github-tokens", %{}),
         {:ok, %GitHubToken{token: token}} <- Codec.decode(GitHubToken, body),
         do: {:ok, token}
  end

  @doc "Shows the app that the runner is alive while a long command or model call is in progress."
  def start_heartbeat(%__MODULE__{} = api) do
    spawn_link(fn -> beat(%{api | patience: 0}) end)
  end

  def stop_heartbeat(heartbeat) when is_pid(heartbeat) do
    Process.unlink(heartbeat)
    Process.exit(heartbeat, :kill)
  end

  defp beat(api) do
    Process.sleep(60_000)
    update(api, :running, [])
    beat(api)
  end

  defp next(api, counter),
    do:
      Agent.get_and_update(api.state, fn state ->
        {state[counter] + 1, Map.update!(state, counter, &(&1 + 1))}
      end)

  defp call(api, method, path, body) do
    renew(api)
    request(api, method, path, body, System.monotonic_time(:millisecond) + api.patience)
  end

  defp renew(api) do
    if Agent.get(api.state, & &1.renew_at) < System.monotonic_time(:second) do
      # A failed renewal is tried again at the next call, well before the token expires.
      with {:ok, body} <- request(%{api | patience: 0}, :post, "/tokens", %{}, 0),
           {:ok, %RunToken{token: token}} <- Codec.decode(RunToken, body) do
        Agent.update(api.state, &%{&1 | token: token, renew_at: soon()})
      end
    end
  end

  defp request(api, method, path, body, deadline) do
    options = [
      method: method,
      url: api.url <> path,
      auth: {:bearer, Agent.get(api.state, & &1.token)},
      retry: false,
      receive_timeout: 60_000
    ]

    options = if body, do: Keyword.put(options, :json, body), else: options

    case Req.request(options) do
      {:ok, %{status: status, body: body}} when status in 200..299 ->
        {:ok, body}

      {:ok, %{status: 401}} ->
        {:error, :ended}

      {:ok, %{status: status, body: body}} when status in 400..499 ->
        {:error, {:failed, "The app refused a report: #{inspect(body)}"}}

      _unreachable ->
        wait(api, method, path, body, deadline)
    end
  end

  defp wait(api, method, path, body, deadline) do
    if System.monotonic_time(:millisecond) < deadline do
      Process.sleep(api.pause)
      request(api, method, path, body, deadline)
    else
      {:error, {:interrupted, "The app could not be reached for five minutes."}}
    end
  end
end
