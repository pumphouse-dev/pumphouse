defmodule Pumphouse.Releases.ReleaseChange do
  @moduledoc "The first release that contains a change. Every later release contains it too."
  use Pumphouse.Schema

  schema "release_changes" do
    belongs_to :release, Pumphouse.Releases.Release
    belongs_to :change, Pumphouse.Changes.Change
  end
end
