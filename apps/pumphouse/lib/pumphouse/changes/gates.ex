defmodule Pumphouse.Changes.Gates do
  @moduledoc """
  The only code that changes the state of a change's gates.

  A gate is `:closed` while its work is unfinished, `:waiting` when a person can act on it,
  and `:approved` once they have. `next/2` takes all of a change's gates and an event.
  """

  @names [:intent, :spec, :build, :test, :pull_request]
  @files [:intent, :spec, :build]

  @enforce_keys @names
  defstruct @names

  def names, do: @names

  def new,
    do: %__MODULE__{
      intent: :closed,
      spec: :closed,
      build: :closed,
      test: :closed,
      pull_request: :closed
    }

  @doc "The first gate that is not approved, or nil when all are."
  def current(%__MODULE__{} = gates), do: Enum.find(@names, &(Map.fetch!(gates, &1) != :approved))

  # The agent starts or finishes the work that a gate covers.
  def next(%__MODULE__{} = gates, {:started, gate}) when gate in @names do
    if Map.fetch!(gates, gate) == :waiting,
      do: {:ok, Map.replace!(gates, gate, :closed)},
      else: {:ok, gates}
  end

  def next(%__MODULE__{} = gates, {:ready, gate}) when gate in @names do
    if Map.fetch!(gates, gate) == :closed,
      do: {:ok, Map.replace!(gates, gate, :waiting)},
      else: {:ok, gates}
  end

  # A person decides.
  def next(%__MODULE__{} = gates, {:approved, gate}) when gate in @names do
    if current(gates) == gate and Map.fetch!(gates, gate) == :waiting do
      {:ok, Map.replace!(gates, gate, :approved)}
    else
      {:error, :not_waiting}
    end
  end

  def next(%__MODULE__{} = gates, {:rejected, gate}) when gate in @names do
    if current(gates) == gate and Map.fetch!(gates, gate) == :waiting do
      {:ok, Map.replace!(gates, gate, :closed)}
    else
      {:error, :not_waiting}
    end
  end

  # The branch moves. An edited stage file can be read at once, so its own gate waits for a person.
  def next(%__MODULE__{} = gates, {:pushed, kinds}) when is_list(kinds) do
    case Enum.find(@files, &(&1 in kinds)) do
      nil -> {:ok, reopen(gates, :test, :closed)}
      file -> {:ok, reopen(gates, file, :waiting)}
    end
  end

  def next(%__MODULE__{} = gates, {:rebased, :untouched}), do: {:ok, gates}
  def next(%__MODULE__{} = gates, {:rebased, :touched}), do: {:ok, reopen(gates, :build, :closed)}

  def next(%__MODULE__{} = gates, {:rebased, :conflicts}),
    do: {:ok, reopen(gates, :build, :closed)}

  def next(%__MODULE__{} = gates, :major_finding),
    do: {:ok, reopen(gates, :pull_request, :waiting)}

  # Only approved gates reopen, starting from the earliest one that the event affects.
  defp reopen(gates, first, first_state) do
    @names
    |> Enum.drop_while(&(&1 != first))
    |> Enum.reduce(gates, fn name, gates ->
      case {Map.fetch!(gates, name), name} do
        {:approved, ^first} -> Map.replace!(gates, name, first_state)
        {:approved, _later} -> Map.replace!(gates, name, :closed)
        {_not_approved, _name} -> gates
      end
    end)
  end
end
