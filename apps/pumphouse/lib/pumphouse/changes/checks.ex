defmodule Pumphouse.Changes.Checks do
  @moduledoc "What has to be finished for a change's latest commit before its last two gates can be decided."
  alias Pumphouse.Changes.Change
  alias Pumphouse.{CI, Repo, Reviews}
  alias Pumphouse.CI.Result
  alias Pumphouse.Releases.Environment

  @doc "The checks that are not finished, in the order in which they usually finish."
  def missing(%Change{} = change) do
    result = CI.result(change)

    [
      pull: change.pull_state == :open,
      ci: match?(%Result{state: :passed}, result),
      preview: preview?(change, result),
      review: Reviews.current(change) != nil,
      fix_pass: Reviews.pending_fix(change) == nil
    ]
    |> Enum.reject(fn {_check, done?} -> done? end)
    |> Keyword.keys()
  end

  # The preview has to run the image from the latest commit, and not an earlier one.
  defp preview?(change, %Result{state: :passed, digest: digest}) when is_binary(digest) do
    match?(
      %Environment{state: :healthy, digest: ^digest},
      Repo.get_by(Environment, change_id: change.id)
    )
  end

  defp preview?(_change, _result), do: false
end
