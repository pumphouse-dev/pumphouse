defmodule Pumphouse.RateLimit do
  @moduledoc "Counts attempts in fixed windows. The counts are kept in memory, so a restart clears them."
  use GenServer

  def start_link(_options), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  def allow?(key, limit, seconds) when is_integer(limit) and is_integer(seconds) do
    window = div(System.system_time(:second), seconds)
    expires_at = (window + 1) * seconds

    :ets.update_counter(__MODULE__, {key, window}, {2, 1}, {{key, window}, 0, expires_at}) <=
      limit
  end

  @impl true
  def init(nil) do
    :ets.new(__MODULE__, [:named_table, :public, write_concurrency: true])
    Process.send_after(self(), :clean, 60_000)
    {:ok, nil}
  end

  @impl true
  def handle_info(:clean, state) do
    :ets.select_delete(__MODULE__, [
      {{:_, :_, :"$1"}, [{:<, :"$1", System.system_time(:second)}], [true]}
    ])

    Process.send_after(self(), :clean, 60_000)
    {:noreply, state}
  end
end
