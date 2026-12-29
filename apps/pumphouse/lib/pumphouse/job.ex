defmodule Pumphouse.Job do
  @moduledoc "Work that has to finish eventually, so it is retried at least once a minute until it does."

  defmacro __using__(options) do
    unique = Keyword.get(options, :unique, [:available, :scheduled, :retryable])

    quote do
      use Oban.Worker,
        max_attempts: 1_000_000,
        unique: [period: :infinity, states: unquote(unique)]

      @impl Oban.Worker
      def backoff(%Oban.Job{attempt: attempt}), do: min(5 * attempt, 60)

      @impl Oban.Worker
      def timeout(_job), do: :timer.minutes(2)
    end
  end
end
