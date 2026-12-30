defmodule Pumphouse.TransitionsTest do
  use ExUnit.Case, async: true
  alias Pumphouse.Releases.Transitions

  # The table in the spec.
  @allowed %{
    {nil, :created} => :building,
    {:building, :staging_healthy} => :waiting,
    {:building, :build_failed} => :failed,
    {:building, :staging_failed} => :failed,
    {:building, :newer_created} => :failed,
    {:failed, :retried} => :building,
    {:waiting, :production_healthy} => :live,
    {:waiting, :newer_created} => :retired,
    {:live, :replaced} => :retired,
    {:retired, :production_healthy} => :live
  }

  test "every transition in the spec is allowed, and every other pair is refused" do
    for state <- [nil | Transitions.states()], event <- Transitions.events() do
      expected =
        case @allowed do
          %{{^state, ^event} => next} -> {:ok, next}
          _ -> {:error, :not_allowed}
        end

      assert Transitions.next(state, event) == expected, inspect({state, event})
    end
  end
end
