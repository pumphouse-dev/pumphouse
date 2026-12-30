defmodule Runner.Loop do
  @moduledoc "The agent loop. Before every model call it asks the app whether the run may go on."
  alias Protocol.Run
  alias Runner.{Api, Gemini, Git, Prompts, Sandbox, Tools}

  @enforce_keys [:api, :sandbox, :gemini, :git, :run]
  defstruct [:api, :sandbox, :gemini, :git, :run, history: [], seen: 0, turns: 0, idle: 0]

  @max_turns 300

  @doc "Returns `{:finished, commit}`, `{:reviewed, findings}`, or an error that says how the run ended."
  def run(%__MODULE__{run: run} = loop, opening) when is_binary(opening) do
    turn(%{loop | history: [Gemini.user(opening)], seen: last_id(run.instructions)})
  end

  defp turn(%__MODULE__{turns: @max_turns}),
    do: {:error, {:failed, "The agent did not finish within #{@max_turns} turns."}}

  defp turn(%__MODULE__{} = loop) do
    with {:ok, run} <- Api.describe(loop.api),
         :ok <- if(run.budget_left, do: :ok, else: {:error, :over_budget}),
         loop = hear(%{loop | run: %{run | history: loop.run.history}}),
         {:ok, steps, usage} <-
           Gemini.call(
             loop.gemini,
             run.model,
             Prompts.system(run),
             Tools.definitions(run),
             loop.history
           ),
         :ok <- Api.cost(loop.api, usage),
         :ok <- say(loop, Gemini.text(steps)) do
      act(%{loop | history: loop.history ++ steps, turns: loop.turns + 1}, Gemini.calls(steps))
    end
  end

  # Nobody can influence a review.
  defp hear(%__MODULE__{run: %Run{stage: :review}} = loop), do: loop

  # Instructions that arrived since the last call join the conversation in the order the app received them.
  defp hear(loop) do
    new = Enum.filter(loop.run.instructions, &(&1.id > loop.seen))

    %{
      loop
      | history: loop.history ++ Enum.map(new, &Gemini.user(Prompts.instruction(&1))),
        seen: max(loop.seen, last_id(new))
    }
  end

  defp last_id(instructions), do: instructions |> Enum.map(& &1.id) |> Enum.max(fn -> 0 end)

  defp say(_loop, ""), do: :ok
  defp say(loop, text), do: Api.event(loop.api, :message, text)

  defp act(%__MODULE__{idle: 3}, []),
    do: {:error, {:failed, "The agent stopped without finishing its work."}}

  defp act(loop, []) do
    turn(%{
      loop
      | idle: loop.idle + 1,
        history:
          loop.history ++
            [
              Gemini.user(
                "If your work is done, call `#{Tools.last(loop.run)}`. Otherwise, continue."
              )
            ]
    })
  end

  defp act(loop, calls) do
    calls
    |> Enum.reduce_while(%{loop | idle: 0}, fn call, loop ->
      case Tools.call(loop, call) do
        {:ok, loop, text} ->
          {:cont, %{loop | history: loop.history ++ [Gemini.result(call, text)]}}

        other ->
          {:halt, other}
      end
    end)
    |> case do
      %__MODULE__{} = loop -> turn(loop)
      ended -> ended
    end
  end

  @doc "Takes the sandbox's work, checks it, and pushes it. A refusal is meant for the agent."
  def push(%__MODULE__{git: git, run: %Run{} = run} = loop, message) when is_binary(message) do
    with {:ok, claimed_base, patch} <- Sandbox.export(loop.sandbox),
         {:ok, commit} <- Git.commit(git, run, claimed_base, patch, message),
         {:ok, git} <- Git.push(git, commit),
         :ok <- Sandbox.pushed(loop.sandbox, commit) do
      {:ok, %{loop | git: git}, commit}
    end
  end
end
