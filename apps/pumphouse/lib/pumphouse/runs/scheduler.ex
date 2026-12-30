defmodule Pumphouse.Runs.Scheduler do
  @moduledoc "Starts queued runs, ends runs whose runners are gone, and puts sites to sleep."
  use GenServer
  alias Pumphouse.{Accounts, Runs}
  alias Pumphouse.Releases.Sleep

  @every 2_000

  def start_link(_options), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @doc "Stops every run and starts no more until the app restarts. `make offline` uses this."
  def pause do
    :persistent_term.put({__MODULE__, :paused}, true)
    Runs.end_all(Runs.Run, :interrupted, "Pumphouse was taken offline.")
    :ok
  end

  def paused?, do: :persistent_term.get({__MODULE__, :paused}, false)

  @impl true
  def init(nil) do
    :persistent_term.put({__MODULE__, :paused}, false)
    {:ok, %{booted_at: DateTime.utc_now()}, {:continue, :tick}}
  end

  @impl true
  def handle_continue(:tick, state), do: tick(state)

  @impl true
  def handle_info(:tick, state), do: tick(state)

  defp tick(%{booted_at: booted_at} = state) do
    unless paused?(), do: Runs.start_queued()
    Runs.interrupt_silent(booted_at)
    Accounts.delete_expired()
    Sleep.tick()
    Process.send_after(self(), :tick, @every)
    {:noreply, state}
  end
end
