defmodule Cli.ProjectCiTest do
  @moduledoc "Runs the scripts inside project-ci.yml on this machine, against a fake GitHub and a fake app."
  use ExUnit.Case, async: true

  @root Path.expand("../../..", __DIR__)
  @workflow YamlElixir.read_from_file!(Path.join(@root, ".github/workflows/project-ci.yml"))
  @commit String.duplicate("c", 40)
  @digest "sha256:" <> String.duplicate("d", 64)

  defp script(job, name) do
    step = Enum.find(@workflow["jobs"][job]["steps"], &(&1["name"] == name))
    step["run"]
  end

  defp folder(files \\ %{}) do
    folder =
      Path.join(System.tmp_dir!(), "ci-" <> Base.url_encode64(:crypto.strong_rand_bytes(9)))

    File.mkdir_p!(folder)
    on_exit(fn -> File.rm_rf!(folder) end)

    for {path, text} <- files do
      File.mkdir_p!(Path.dirname(Path.join(folder, path)))
      File.write!(Path.join(folder, path), text)
    end

    folder
  end

  ## Who can get an identity token

  test "only the jobs that never touch project code can get an identity token" do
    assert @workflow["permissions"] == %{}

    assert @workflow["on"] == %{"workflow_call" => nil} or
             @workflow[true] == %{"workflow_call" => nil}

    permissions = Map.new(@workflow["jobs"], fn {name, job} -> {name, job["permissions"]} end)

    assert permissions == %{
             "check" => %{"contents" => "read"},
             "image" => %{"contents" => "read"},
             "publish" => %{"id-token" => "write"},
             "report" => %{"id-token" => "write"}
           }

    for job <- ["publish", "report"] do
      text = inspect(@workflow["jobs"][job], limit: :infinity, printable_limit: :infinity)

      refute text =~ "checkout" or text =~ "docker load" or text =~ "docker run" or
               text =~ "pumphouse.yaml"
    end
  end

  test "nothing from the project is pasted into a script, and every action is pinned to a commit" do
    for {_, job} <- @workflow["jobs"], step <- job["steps"] do
      if step["run"], do: refute(step["run"] =~ "${{")
      if step["uses"], do: assert(step["uses"] =~ ~r/@[0-9a-f]{40}\z/)
    end
  end

  ## Lockfiles

  test "the list of dependency files is the same as the sandbox image's" do
    embedded = JSON.decode!(@workflow["jobs"]["check"]["env"]["DEPENDENCY_FILES"])
    path = Path.join(@root, "images/sandbox/dependency_files.yaml")
    assert embedded == YamlElixir.read_from_file!(path)
  end

  defp locked?(files) do
    folder = folder(files)
    {_, 0} = System.cmd("git", ["init", "-q", "--template="], cd: folder)
    {_, 0} = System.cmd("git", ["add", "-A", "-f"], cd: folder)
    script = Path.join(folder(), "check.py")
    File.write!(script, script("check", "Dependencies are locked"))

    {output, status} =
      System.cmd("python3", [script],
        cd: folder,
        env: [{"DEPENDENCY_FILES", @workflow["jobs"]["check"]["env"]["DEPENDENCY_FILES"]}],
        stderr_to_stdout: true
      )

    refute output =~ "Traceback"
    status == 0
  end

  @hash "--hash=sha256:" <> String.duplicate("0", 64)

  test "a manifest with dependencies needs a lockfile" do
    package = ~s({"dependencies": {"express": "^5"}})
    project = ~s([project]\nname = "x"\ndependencies = ["flask"]\n)

    assert locked?(%{"README.md" => "x"})
    assert locked?(%{"package.json" => package, "package-lock.json" => "{}"})
    assert locked?(%{"package.json" => ~s({"scripts": {"test": "node --test"}})})
    assert locked?(%{"packages/a/package.json" => package, "package-lock.json" => "{}"})
    assert locked?(%{"pyproject.toml" => "[tool.ruff]\nline-length = 100\n"})
    assert locked?(%{"pyproject.toml" => project, "requirements.txt" => "flask==3.1 #{@hash}\n"})

    assert locked?(%{
             "requirements.txt" => "flask==3.1 \\\n    #{@hash} \\\n    #{@hash}\n    # via x\n"
           })

    refute locked?(%{"package.json" => package})
    refute locked?(%{"web/package.json" => package, "other/package-lock.json" => "{}"})
    refute locked?(%{"package.json" => package, "requirements.txt" => "flask==3.1 #{@hash}\n"})
    refute locked?(%{"package.json" => "not json"})
    refute locked?(%{"pyproject.toml" => project})
    refute locked?(%{"setup.py" => "setup()"})
    refute locked?(%{"requirements.txt" => "flask\n"})
    refute locked?(%{"requirements.txt" => "flask==3.1\n"})
    refute locked?(%{"requirements.txt" => "flask>=3.1 #{@hash}\n"})
    refute locked?(%{"requirements-dev.txt" => "pytest==9.*  #{@hash}\n"})
  end

  test "a setup command that changes a lockfile fails" do
    changed? = fn setup ->
      folder = folder(%{"package.json" => "{}", "package-lock.json" => "{}", "app.js" => ""})
      {_, 0} = System.cmd("git", ["init", "-q", "--template="], cd: folder)
      {_, 0} = System.cmd("git", ["add", "-A"], cd: folder)

      identity = [
        "-c",
        "user.name=t",
        "-c",
        "user.email=t@example.com",
        "-c",
        "commit.gpgsign=false"
      ]

      {_, 0} = System.cmd("git", identity ++ ["commit", "-qm", "x"], cd: folder)
      {_, 0} = System.cmd("bash", ["-c", setup], cd: folder)

      {_, status} =
        System.cmd(
          "bash",
          ["-e", "-c", script("check", "Setup did not change what is installed")],
          cd: folder,
          env: [{"DEPENDENCY_FILES", @workflow["jobs"]["check"]["env"]["DEPENDENCY_FILES"]}],
          stderr_to_stdout: true
        )

      status != 0
    end

    refute changed?.("mkdir node_modules && touch node_modules/x")
    assert changed?.("echo '{\"a\": 1}' > package-lock.json")
    assert changed?.("rm package-lock.json")
    assert changed?.("mkdir sub && touch sub/requirements.txt")
  end

  ## Reporting

  defmodule FakeServer do
    @behaviour Plug
    import Plug.Conn
    def init(agent), do: agent

    def call(conn, agent) do
      {:ok, body, conn} = read_body(conn)

      {status, reply} =
        if conn.request_path == "/token" do
          {200, ~s({"value": "identity"})}
        else
          Agent.get_and_update(agent, fn state ->
            [status | rest] = state.statuses

            request =
              {conn.method, conn.request_path, get_req_header(conn, "authorization"), body}

            rest = if rest == [], do: [status], else: rest

            {{status, ~s({"error": "no"})},
             %{state | statuses: rest, requests: [request | state.requests]}}
          end)
        end

      send_resp(conn, status, reply)
    end
  end

  defp report(statuses, options \\ []) do
    {:ok, agent} = Agent.start_link(fn -> %{statuses: statuses, requests: []} end)

    server =
      start_supervised!(
        {Bandit, plug: {FakeServer, agent}, port: 0, ip: {127, 0, 0, 1}, startup_log: false},
        id: make_ref()
      )

    {:ok, {_, port}} = ThousandIsland.listener_info(server)
    url = "http://127.0.0.1:#{port}"

    {output, status} =
      System.cmd("bash", ["-e", "-c", script("report", "Report to Pumphouse")],
        cd: folder(),
        stderr_to_stdout: true,
        env:
          Map.merge(
            %{
              "GITHUB_REPOSITORY" => "org/shop",
              "GITHUB_REF" => "refs/heads/changes/0042",
              "GITHUB_SHA" => @commit,
              "APP_URL" => url,
              "ACTIONS_ID_TOKEN_REQUEST_URL" => url <> "/token?x=1",
              "ACTIONS_ID_TOKEN_REQUEST_TOKEN" => "request",
              "CHECK" => "success",
              "IMAGE" => "success",
              "PUBLISH" => "success",
              "DIGEST" => @digest,
              "PATIENCE" => "3",
              "PAUSE" => "1"
            },
            Map.new(options)
          )
      )

    {status, output, Agent.get(agent, &Enum.reverse(&1.requests))}
  end

  test "a result is reported with GitHub's own record of each job" do
    assert {0, _, [{"POST", path, ["Bearer identity"], body}]} = report([204])
    assert path == "/api/projects/shop/changes/0042/results"
    assert {:ok, result} = Protocol.Codec.decode(Protocol.CiResult, JSON.decode!(body))
    assert Protocol.CiResult.passed?(result)

    failed = [{"CHECK", "failure"}, {"PUBLISH", "skipped"}, {"DIGEST", ""}]
    assert {0, _, [{_, _, _, body}]} = report([204], failed)
    assert {:ok, result} = Protocol.Codec.decode(Protocol.CiResult, JSON.decode!(body))
    refute Protocol.CiResult.passed?(result)

    assert {0, _, [{"PATCH", path, _, _}]} = report([204], [{"GITHUB_REF", "refs/heads/main"}])
    assert path == "/api/projects/shop/releases/#{@commit}"
  end

  test "an app that is down for a moment still gets the result" do
    assert {0, output, requests} = report([503, 502, 204])
    assert output =~ "Pumphouse has the result" and length(requests) == 3
  end

  test "an app that stays down fails the job with a clear message" do
    assert {1, output, requests} = report([503])
    assert output =~ "could not be reached" and output =~ "offline" and length(requests) > 1
  end

  test "a result that is refused is not sent again" do
    assert {1, output, [_one]} = report([403])
    assert output =~ "refused"
  end

  test "the starter project meets its own contract" do
    contract = YamlElixir.read_from_file!(Path.join(@root, "starter/pumphouse.yaml"))
    text = File.read!(Path.join(@root, "starter/public/index.html"))
    folder = folder(%{"public/index.html" => String.replace(text, "PROJECT_NAME", "shop")})

    for name <- ["setup", "lint", "test", "build"] do
      command = String.replace(contract[name], "PROJECT_NAME", "shop")
      assert {_, 0} = System.cmd("bash", ["-c", command], cd: folder)
    end
  end
end
