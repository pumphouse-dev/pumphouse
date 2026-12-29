defmodule Cli.World do
  @moduledoc "Everything outside the commands themselves. Tests replace it with fakes."

  @enforce_keys [:settings, :root]
  defstruct [
    :settings,
    :root,
    run: &__MODULE__.run/2,
    say: &IO.puts/1,
    ask: &__MODULE__.ask/1,
    ask_secret: &__MODULE__.ask_secret/1,
    env: &System.get_env/1,
    sleep: &Process.sleep/1,
    forward: &Cli.App.forward/1,
    http: []
  ]

  @doc "Loads the settings and gives the command everything it needs, or stops with a clear message."
  def open do
    root = Path.expand("../../../..", __DIR__)
    path = Path.join(root, "installation.yaml")
    {:ok, _} = Application.ensure_all_started([:req, :yaml_elixir])

    if not File.exists?(path),
      do:
        Mix.raise("There is no installation.yaml. Copy installation.example.yaml and fill it in.")

    case Cli.Settings.load(path) do
      {:ok, settings} -> %__MODULE__{settings: settings, root: root}
      {:error, reason} -> Mix.raise(reason)
    end
  end

  @doc "Ends a Mix task with a command's result."
  def close(:ok), do: :ok
  def close({:error, reason}), do: Mix.raise(reason)

  @doc "Runs a program. With `show: true`, its output goes to the terminal as it arrives."
  def run([program | arguments], options) do
    show? = Keyword.get(options, :show, false)

    into = if show?, do: IO.stream(), else: ""

    {output, status} =
      System.cmd(program, arguments,
        env: Keyword.get(options, :env, []),
        cd: Keyword.get(options, :cd, File.cwd!()),
        into: into,
        stderr_to_stdout: Keyword.get(options, :errors, true)
      )

    output = if is_binary(output), do: String.trim(output), else: ""
    if status == 0, do: {:ok, output}, else: {:error, output}
  end

  def ask(question), do: question |> IO.gets() |> to_string() |> String.trim()

  # The terminal hides what is typed, so a secret never appears on the screen.
  def ask_secret(question) do
    IO.write(question)
    :io.setopts(:standard_io, echo: false)
    answer = IO.gets("")
    :io.setopts(:standard_io, echo: true)
    IO.puts("")
    answer |> to_string() |> String.trim()
  end

  def request(%__MODULE__{http: http}, options),
    do: Req.request(Keyword.merge([retry: false], options ++ http))
end
