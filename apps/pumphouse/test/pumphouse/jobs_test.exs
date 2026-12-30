defmodule Pumphouse.JobsTest do
  use Pumphouse.Case

  test "a job that was cut off when the app stopped is tried again" do
    job = Oban.insert!(Pumphouse.Changes.Sync.new(%{change_id: 1}))

    cut_off = fn minutes ->
      Repo.update_all(Oban.Job,
        set: [
          state: "executing",
          attempt: 1,
          attempted_at: DateTime.add(DateTime.utc_now(), -minutes, :minute)
        ]
      )

      lifeline = Application.fetch_env!(:pumphouse, Oban)[:lifeline]
      rescue_after = Oban.Period.to_milliseconds(lifeline[:rescue_after])
      Oban.Engine.rescue_jobs(Oban.config(), Oban.Job, rescue_after: rescue_after)
      Repo.get!(Oban.Job, job.id).state
    end

    # A job that is still within its time limit is left alone.
    assert cut_off.(2) == "executing"
    assert cut_off.(6) == "available"
  end
end
