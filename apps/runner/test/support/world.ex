defmodule Runner.World do
  @moduledoc "A real sandbox server and a real Git repo in a temporary folder, with a fake app and a fake Gemini over HTTP."
  import ExUnit.Callbacks

  defmodule FakeApp do
    @behaviour Plug
    import Plug.Conn
    def init(agent), do: agent

    def call(conn, agent) do
      {:ok, body, conn} = read_body(conn, length: 10_000_000)
      body = if body == "", do: nil, else: JSON.decode!(body)
      conn = fetch_query_params(conn)

      {status, reply} =
        Agent.get_and_update(
          agent,
          &answer(&1, conn.method, conn.path_info, conn.query_params, body)
        )

      conn |> put_resp_content_type("application/json") |> send_resp(status, JSON.encode!(reply))
    end

    defp answer(%{down: down} = state, _method, _path, _query, _body) when down > 0,
      do: {{503, %{}}, %{state | down: down - 1}}

    # The app is back just in time to hear that the run was interrupted.
    defp answer(%{outage: :now} = state, method, path, query, body) do
      if body["state"] == "interrupted",
        do: answer(%{state | outage: nil}, method, path, query, body),
        else: {{503, %{}}, state}
    end

    defp answer(%{ended: true} = state, _method, _path, _query, _body), do: {{401, %{}}, state}

    defp answer(state, "GET", _path, query, _body) do
      [run | rest] = state.runs
      run = if query["history"] == "true", do: run, else: %{run | history: nil}
      {{200, Protocol.Codec.encode(run)}, %{state | runs: if(rest == [], do: [run], else: rest)}}
    end

    defp answer(state, "PATCH", _path, _query, body) do
      {:ok, update} = Protocol.Codec.decode(Protocol.RunUpdate, body)

      state =
        if state.outage == :after_first_cost and update.costs != [],
          do: %{state | outage: :now},
          else: state

      {{200, %{}}, %{state | updates: [update | state.updates]}}
    end

    defp answer(state, "POST", ["github-tokens"], _query, _body),
      do: {{201, %{token: "ghs_runner", expires_at: "2030-01-01T00:00:00Z"}}, state}
  end

  defmodule FakeGemini do
    @moduledoc "Gives out scripted replies in order. A number is an error status."
    @behaviour Plug
    import Plug.Conn
    def init(agent), do: agent

    def call(conn, agent) do
      {:ok, body, conn} = read_body(conn, length: 20_000_000)
      request = JSON.decode!(body)

      reply =
        Agent.get_and_update(agent, fn %{script: [next | rest]} = state ->
          {next,
           %{
             state
             | script: if(rest == [] and is_integer(next), do: [next], else: rest),
               requests: [request | state.requests]
           }}
        end)

      {status, body} =
        case reply do
          status when is_integer(status) ->
            {status, %{error: %{message: "refused"}}}

          steps ->
            {200,
             %{
               steps: steps,
               usage: %{
                 total_input_tokens: 100,
                 total_cached_tokens: 10,
                 total_output_tokens: 20,
                 total_thought_tokens: 5
               }
             }}
        end

      conn |> put_resp_content_type("application/json") |> send_resp(status, JSON.encode!(body))
    end
  end

  def start(options) do
    root =
      Path.join(
        System.tmp_dir!(),
        "runner-#{Base.url_encode64(:crypto.strong_rand_bytes(12), padding: false)}"
      )

    File.mkdir_p!(root <> "/sandbox")

    on_exit(fn ->
      # A review leaves files that cannot be deleted as they are.
      System.cmd("chmod", ["-R", "u+w", root])
      File.rm_rf!(root)
    end)

    files =
      Map.merge(
        %{"README.md" => "hello\n", "changes/0002/intent.md" => "another change\n"},
        options[:files] || %{}
      )

    {remote, base} = remote(root, files)

    run = %Protocol.Run{
      id: 1,
      project: "shop",
      change: "0001",
      stage: options[:stage] || :intent,
      active: true,
      budget_left: true,
      repository: "org/shop",
      branch: "changes/0001",
      base: base,
      model: "gemini-3.8-flash",
      title: "Add a page",
      instructions: [%Protocol.Instruction{id: 1, author: "jo", text: "Add a page"}],
      findings: [],
      history: ""
    }

    {:ok, app} =
      Agent.start_link(fn -> %{runs: [run], updates: [], down: 0, outage: nil, ended: false} end)

    {:ok, gemini} = Agent.start_link(fn -> %{script: options[:script] || [], requests: []} end)

    %{
      root: root,
      remote: remote,
      run: run,
      app: app,
      gemini: gemini,
      api: Runner.Api.new(serve({FakeApp, app}), "token", patience: 300, pause: 20),
      sandbox: Runner.Sandbox.new(serve(CommandServer.Router), root: root <> "/sandbox"),
      client: Runner.Gemini.new("key", url: serve({FakeGemini, gemini}), patience: 300, pause: 20)
    }
  end

  defp serve(plug) do
    server =
      start_supervised!({Bandit, plug: plug, port: 0, ip: {127, 0, 0, 1}, startup_log: false},
        id: make_ref()
      )

    {:ok, {_, port}} = ThousandIsland.listener_info(server)
    "http://127.0.0.1:#{port}"
  end

  defp remote(root, files) do
    work = root <> "/work"
    remote = root <> "/remote.git"
    git(root, ["init", "-q", "--template=", "--bare", "-b", "main", remote])
    git(root, ["init", "-q", "--template=", "-b", "main", work])

    for {path, text} <- files do
      File.mkdir_p!(Path.dirname(Path.join(work, path)))
      File.write!(Path.join(work, path), text)
    end

    git(work, ["add", "-A", "-f"])
    git(work, ["commit", "-qm", "start"])
    git(work, ["push", "-q", remote, "main"])
    {remote, git(work, ["rev-parse", "HEAD"])}
  end

  @doc "Someone commits to a branch on GitHub. A file without text is deleted."
  def commit(world, branch, files, message) do
    work = world.root <> "/work"
    git(work, ["fetch", "-q", world.remote, "+refs/heads/*:refs/remotes/origin/*"])

    start =
      if git(work, ["branch", "-r", "--list", "origin/#{branch}"]) == "",
        do: "origin/main",
        else: "origin/#{branch}"

    git(work, ["checkout", "-q", "-B", "work", start])

    for {path, text} <- files do
      path = Path.join(work, path)
      File.mkdir_p!(Path.dirname(path))
      if text, do: File.write!(path, text), else: File.rm!(path)
    end

    git(work, ["add", "-A", "-f"])
    git(work, ["commit", "-qm", message])
    git(work, ["push", "-q", world.remote, "HEAD:refs/heads/#{branch}"])
    git(work, ["rev-parse", "HEAD"])
  end

  @doc "Starts the next run of the change's branch as it is now."
  def next_run(world, fields) do
    head = git(world.remote, ["rev-parse", "changes/0001"])
    run = struct!(%{world.run | base: head}, fields)
    Agent.update(world.app, &%{&1 | runs: [run]})
    %{world | run: run}
  end

  @doc "The text of a file on the change's branch."
  def file(world, path), do: git(world.remote, ["show", "changes/0001:#{path}"])

  def git(folder, arguments) do
    {output, 0} =
      System.cmd(
        "git",
        [
          "-c",
          "user.name=t",
          "-c",
          "user.email=t@example.com",
          "-c",
          "commit.gpgsign=false" | arguments
        ],
        cd: folder,
        env: [{"GIT_CONFIG_GLOBAL", "/dev/null"}, {"GIT_CONFIG_NOSYSTEM", "1"}],
        stderr_to_stdout: true
      )

    String.trim(output)
  end

  def go(world) do
    {sandbox, client} =
      if world.run.stage == :rebase, do: {nil, nil}, else: {world.sandbox, world.client}

    Runner.Main.run(world.api, sandbox, client, world.root <> "/clone.git", fn "org/shop" ->
      world.remote
    end)
  end

  def updates(world), do: Agent.get(world.app, &Enum.reverse(&1.updates))
  def ended(world), do: world |> updates() |> List.last()

  def events(world, kind),
    do: for(update <- updates(world), event <- update.events, event.kind == kind, do: event.text)

  def requests(world), do: Agent.get(world.gemini, &Enum.reverse(&1.requests))

  @doc "The files on the change's branch, or nil if it was never pushed."
  def pushed(world) do
    case System.cmd(
           "git",
           ["--git-dir=" <> world.remote, "ls-tree", "-r", "--name-only", "changes/0001"],
           stderr_to_stdout: true
         ) do
      {output, 0} -> String.split(output, "\n", trim: true)
      _ -> nil
    end
  end

  # Shortcuts for the model's side of the conversation.
  def command(text), do: call("run_command", %{command: text})
  def finish, do: call("finish", %{summary: "Do the work"})

  def call(name, arguments),
    do: [
      %{
        type: "function_call",
        id: "c#{System.unique_integer([:positive])}",
        name: name,
        arguments: arguments
      }
    ]

  def text(text), do: [%{type: "model_output", content: [%{type: "text", text: text}]}]
end
