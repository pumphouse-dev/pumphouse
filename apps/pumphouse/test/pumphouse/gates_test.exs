defmodule Pumphouse.Changes.GatesTest do
  use ExUnit.Case, async: true
  alias Pumphouse.Changes.Gates

  defp approved, do: struct!(Gates, Map.new(Gates.names(), &{&1, :approved}))
  defp kept(gates), do: for(name <- Gates.names(), Map.fetch!(gates, name) == :approved, do: name)

  # Each row is an event and the approvals that survive it, in the order of the spec's table.
  @table [
    {{:pushed, [:intent]}, []},
    {{:pushed, [:spec]}, [:intent]},
    {{:pushed, [:build]}, [:intent, :spec]},
    {{:pushed, [:other]}, [:intent, :spec, :build]},
    {{:rebased, :untouched}, [:intent, :spec, :build, :test, :pull_request]},
    {{:rebased, :touched}, [:intent, :spec]},
    {{:rebased, :conflicts}, [:intent, :spec]},
    {:major_finding, [:intent, :spec, :build, :test]}
  ]

  for {event, survivors} <- @table do
    test "#{inspect(event)} keeps #{inspect(survivors)}" do
      {:ok, gates} = Gates.next(approved(), unquote(Macro.escape(event)))
      assert kept(gates) == unquote(survivors)
    end

    test "#{inspect(event)} never changes a gate that was not approved" do
      event = unquote(Macro.escape(event))

      for name <- Gates.names(), state <- [:closed, :waiting] do
        before = Map.replace!(approved(), name, state)
        {:ok, gates} = Gates.next(before, event)
        assert Map.fetch!(gates, name) == state
      end

      assert Gates.next(Gates.new(), event) == {:ok, Gates.new()}
    end
  end

  test "an event that matches several rows reopens from the earliest gate" do
    {:ok, gates} = Gates.next(approved(), {:pushed, [:other, :build, :spec]})
    assert kept(gates) == [:intent]
    assert gates.spec == :waiting
    assert gates.build == :closed
  end

  test "a push that changes nothing Pumphouse tracks still reopens Test" do
    {:ok, gates} = Gates.next(approved(), {:pushed, []})
    assert kept(gates) == [:intent, :spec, :build]
  end

  test "gates are approved in order, once, and only when they wait" do
    gates = Gates.new()
    assert Gates.next(gates, {:approved, :intent}) == {:error, :not_waiting}
    {:ok, gates} = Gates.next(gates, {:ready, :intent})
    assert Gates.next(%{gates | spec: :waiting}, {:approved, :spec}) == {:error, :not_waiting}
    {:ok, gates} = Gates.next(gates, {:approved, :intent})
    assert gates.intent == :approved
    assert Gates.next(gates, {:approved, :intent}) == {:error, :not_waiting}
    assert Gates.next(gates, {:rejected, :intent}) == {:error, :not_waiting}
    assert Gates.next(gates, {:ready, :intent}) == {:ok, gates}
  end

  test "a rejected gate closes until the agent is done again" do
    {:ok, gates} = Gates.next(%{Gates.new() | intent: :waiting}, {:rejected, :intent})
    assert gates.intent == :closed
  end
end
