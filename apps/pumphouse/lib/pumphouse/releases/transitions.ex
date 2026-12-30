defmodule Pumphouse.Releases.Transitions do
  @moduledoc """
  The only rules for how a release's state changes. `next/2` takes the state, which is nil before
  the release exists, and an event.
  """

  @states [:building, :waiting, :live, :retired, :failed]
  @events [
    :created,
    :staging_healthy,
    :build_failed,
    :staging_failed,
    :newer_created,
    :retried,
    :production_healthy,
    :replaced
  ]

  def states, do: @states
  def events, do: @events

  def next(nil, :created), do: {:ok, :building}
  def next(:building, :staging_healthy), do: {:ok, :waiting}
  def next(:building, :build_failed), do: {:ok, :failed}
  def next(:building, :staging_failed), do: {:ok, :failed}
  def next(:building, :newer_created), do: {:ok, :failed}
  def next(:failed, :retried), do: {:ok, :building}
  def next(:waiting, :production_healthy), do: {:ok, :live}
  def next(:waiting, :newer_created), do: {:ok, :retired}
  def next(:live, :replaced), do: {:ok, :retired}
  # A rollback, or a deployment that was approved before the release was retired.
  def next(:retired, :production_healthy), do: {:ok, :live}

  def next(state, event) when state in [nil | @states] and event in @events,
    do: {:error, :not_allowed}
end
