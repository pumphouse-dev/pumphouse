defmodule PumphouseWeb.AccessTest do
  use Pumphouse.Case
  alias Pumphouse.{Accounts, Changes, Runs}
  alias PumphouseWeb.Access

  # These work without a session. Every other route must refuse a visitor who has none.
  @open [
    {:get, "/session"},
    {:post, "/api/session"},
    {:delete, "/api/session"},
    {:post, "/session/github"},
    {:get, "/session/github"}
  ]
  # A viewer may never open these, including the ones that later steps add.
  @private ["/approvals", "/invitations", "/projects/new", "/projects/:project/settings"]

  setup do
    project = project()
    change = agent_finishes(change(project), %{"changes/0001/intent.md" => "# Intent"})
    %{project: project, change: change, run: Runs.latest(change)}
  end

  defp fill(path, run) do
    path
    |> String.replace(":project", "shop")
    |> String.replace(":change", "0001")
    |> String.replace(":run", "#{run.id}")
    |> String.replace(":release", String.duplicate("a", 40))
  end

  defp routes(router),
    do: for(route <- Phoenix.Router.routes(router), do: {route.verb, route.path})

  test "every route on the main listener needs a session or a machine identity", %{run: run} do
    for {verb, path} <- routes(PumphouseWeb.Router), {verb, path} not in @open do
      conn = dispatch(visit(), @endpoint, verb, fill(path, run))

      if String.starts_with?(path, "/api/") do
        assert conn.status == 401, "#{verb} #{path} answered #{conn.status}"
      else
        assert redirected_to(conn) == "/session", "#{verb} #{path}"
      end
    end
  end

  test "every route on the internal listener needs the right machine identity", %{run: run} do
    tokens = %{
      owner: Keys.issue(:owner),
      controller: Keys.issue(:controller),
      ci: Keys.issue(:ci)
    }

    for {verb, path} <- routes(PumphouseWeb.InternalRouter) do
      allowed =
        cond do
          path =~ "/runs/" -> :runner
          path =~ "cluster-state" -> :controller
          true -> :owner
        end

      assert dispatch(build_conn(), PumphouseWeb.InternalEndpoint, verb, fill(path, run)).status ==
               401

      for {kind, token} <- tokens, kind != allowed do
        assert dispatch(json(token), PumphouseWeb.InternalEndpoint, verb, fill(path, run), "{}").status ==
                 401,
               "#{kind} reached #{verb} #{path}"
      end
    end
  end

  test "no route is reachable without the Worker's secret, including LiveView connections" do
    for path <- [
          "/session",
          "/projects",
          "/assets/app.css",
          "/live/websocket",
          "/api/github-events"
        ] do
      assert build_conn() |> get(path) |> response(403)

      assert build_conn()
             |> put_req_header("x-pumphouse-worker", "wrong")
             |> get(path)
             |> response(403)
    end
  end

  test "a viewer can open every page except the private ones", %{run: run} do
    for {:get, path} <- routes(PumphouseWeb.Router), {:get, path} not in @open, path != "/" do
      conn = get(viewer(), fill(path, run))

      if path in @private,
        do: assert(redirected_to(conn) == "/projects", path),
        else: assert(html_response(conn, 200) =~ "Viewer", path)
    end
  end

  test "the owner can open every page", %{run: run} do
    for {:get, path} <- routes(PumphouseWeb.Router), {:get, path} not in @open, path != "/" do
      assert html_response(get(signed_in(), fill(path, run)), 200) =~ "Owner"
    end
  end

  # One page and one set of values for each event. An event that is missing here fails the test below.
  defp samples(run, commit) do
    change = "/projects/shop/changes/0001"
    run_page = "#{change}/runs/#{run.id}"

    %{
      {PumphouseWeb.ProjectLive, "create_change"} => {"/projects/shop", %{"text" => "x"}},
      {PumphouseWeb.ChangesLive, "create_change"} => {"/projects/shop/changes", %{"text" => "x"}},
      {PumphouseWeb.ChangeLive, "instruct"} => {change, %{"text" => "x"}},
      {PumphouseWeb.ChangeLive, "continue"} => {change, %{}},
      {PumphouseWeb.ChangeLive, "stop"} => {change, %{}},
      {PumphouseWeb.StageLive, "approve"} => {change <> "/intent", %{"commit" => commit}},
      {PumphouseWeb.StageLive, "reject"} =>
        {change <> "/intent", %{"commit" => commit, "text" => "x"}},
      {PumphouseWeb.RunLive, "instruct"} => {run_page, %{"text" => "x"}},
      {PumphouseWeb.RunLive, "continue"} => {run_page, %{}},
      {PumphouseWeb.RunLive, "stop"} => {run_page, %{}},
      # A viewer cannot even open these pages.
      {PumphouseWeb.NewProjectLive, "validate"} => :private,
      {PumphouseWeb.NewProjectLive, "create"} => :private,
      {PumphouseWeb.SettingsLive, "delete"} => :private
    }
  end

  defp everything,
    do:
      for(
        table <- ["changes", "gates", "runs", "instructions", "approvals", "history", "projects"],
        do: Repo.query!("SELECT * FROM #{table}").rows
      )

  test "every LiveView event is refused for a viewer", %{run: run, change: change} do
    samples = samples(run, change.head_commit)
    listed = for {view, events} <- Access.events(), {event, _role} <- events, do: {view, event}

    assert Enum.sort(listed) == Enum.sort(Map.keys(samples)),
           "each event in PumphouseWeb.Access needs a sample here"

    before = everything()

    for {{_view, event}, {path, params}} <- samples do
      {:ok, view, _html} = live(viewer(), path)
      assert render_hook(view, event, params) =~ "You cannot do that."
      assert everything() == before
    end

    # Someone who signed in without an invitation is a viewer too.
    {:ok, view, _html} = live(signed_in(55, "stranger"), "/projects/shop/changes/0001/intent")

    assert render_hook(view, "approve", %{"commit" => change.head_commit}) =~
             "You cannot do that."

    assert everything() == before
  end

  test "events that nobody listed are refused for everyone" do
    {:ok, view, _html} = live(signed_in(), "/projects/shop")
    assert render_hook(view, "unknown", %{}) =~ "You cannot do that."
  end

  test "an open page stops working when its session ends" do
    conn = signed_in()
    {:ok, view, _html} = live(conn, "/projects/shop/changes/0001")
    {:ok, actor} = Accounts.actor(Plug.Conn.get_session(conn, "token"))
    @endpoint.subscribe(Accounts.socket_id(actor.session.id))
    Accounts.end_session(actor.session)
    assert_receive %Phoenix.Socket.Broadcast{event: "disconnect"}
    render_hook(view, "instruct", %{"text" => "x"})
    assert_redirect(view, "/session")
    {:ok, view, _html} = live(signed_in(), "/projects/shop")
    send(view.pid, :session_expired)
    assert_redirect(view, "/session")
  end

  test "a visitor starts a viewer session with the captcha", _context do
    assert visit()
           |> post("/api/session", %{"cf-turnstile-response" => "wrong"})
           |> html_response(422) =~ "captcha"

    conn = post(visit(), "/api/session", %{"cf-turnstile-response" => "passed"})
    assert redirected_to(conn) == "/projects"
    [cookie] = conn |> get_resp_header("set-cookie")
    assert cookie =~ "__Host-pumphouse="

    for flag <- ["path=/", "secure", "HttpOnly", "SameSite=Lax"],
        do: assert(String.downcase(cookie) =~ String.downcase(flag))

    refute String.downcase(cookie) =~ "domain="
    assert conn |> recycle_worker() |> get("/projects") |> html_response(200) =~ "Viewer"
  end

  test "a session cookie without the prefix is ignored" do
    conn = post(visit(), "/api/session", %{"cf-turnstile-response" => "passed"})
    %{value: value} = conn.resp_cookies["__Host-pumphouse"]

    assert visit() |> put_req_cookie("pumphouse", value) |> get("/projects") |> redirected_to() ==
             "/session"

    assert visit()
           |> put_req_cookie("__Host-pumphouse", value)
           |> get("/projects")
           |> html_response(200)
  end

  defp recycle_worker(conn),
    do:
      conn
      |> recycle()
      |> put_req_header("x-pumphouse-worker", "worker-secret")
      |> put_req_header("origin", "http://localhost:4102")

  test "the owner signs in with GitHub, and a callback works once and only in the same browser" do
    start = post(visit(), "/session/github")
    location = redirected_to(start)

    %{"state" => state, "code_challenge_method" => "S256", "code_challenge" => _} =
      location |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query()

    refute location =~ "scope"
    callback = "/session/github?" <> URI.encode_query(state: state, code: "1:owner")

    assert visit() |> get(callback) |> html_response(403)
    assert start |> recycle_worker() |> get("/session/github?code=1:owner") |> html_response(403)

    assert start
           |> recycle_worker()
           |> get("/session/github?state=wrong&code=1:owner")
           |> html_response(403)

    done = start |> recycle_worker() |> get(callback)
    assert redirected_to(done) == "/projects"
    assert done |> recycle_worker() |> get("/projects") |> html_response(200) =~ "Owner"
    # The browser still holds the old cookie, but the attempt is spent.
    assert start |> recycle_worker() |> get(callback) |> html_response(403)
  end

  test "changes must come from the app's own origin and carry its token" do
    for origin <- ["https://shop.example.com", "null", "http://localhost:4102.evil.example"] do
      assert visit()
             |> put_req_header("origin", origin)
             |> post("/api/session", %{"cf-turnstile-response" => "passed"})
             |> response(403)
    end

    assert visit() |> delete_req_header("origin") |> post("/api/session", %{}) |> response(403)
  end

  test "no page can be framed, and scripts come only from the app" do
    for conn <- [
          get(visit(), "/session"),
          get(viewer(), "/projects/shop"),
          get(visit(), "/projects")
        ] do
      [policy] = get_resp_header(conn, "content-security-policy")
      assert policy =~ "frame-ancestors 'none'"
      refute policy =~ "unsafe"
      assert get_resp_header(conn, "x-frame-options") == ["DENY"]
    end

    [policy] = viewer() |> get("/projects/shop") |> get_resp_header("content-security-policy")
    assert policy =~ "script-src 'self';"
    [policy] = visit() |> get("/session") |> get_resp_header("content-security-policy")
    assert policy =~ "script-src 'self' https://challenges.cloudflare.com;"
  end

  test "sign in attempts are limited for each address" do
    attempt = fn address ->
      (visit()
       |> put_req_header("x-pumphouse-address", address)
       |> post("/api/session", %{})).status
    end

    for _ <- 1..20, do: attempt.("192.0.2.1")
    assert attempt.("192.0.2.1") == 429
    assert attempt.("192.0.2.2") == 422
  end

  test "actions on a page are limited for each session" do
    {:ok, view, _html} = live(signed_in(), "/projects/new")
    for _ <- 1..120, do: render_hook(view, "validate", %{"name" => "abc"})
    assert render_hook(view, "validate", %{"name" => "abc"}) =~ "Too many actions"
  end

  test "the owner drives a change from the browser", %{change: change} do
    {:ok, view, html} = live(signed_in(), "/projects/shop/changes/0001/intent")
    assert html =~ "This is public."
    view |> element("button", "Accept the intent") |> render_click()
    assert_redirect(view, "/projects/shop/changes/0001")
    assert gate(change, :intent) == :approved

    {:ok, view, _html} = live(signed_in(), "/projects/shop/changes/0001")
    Runs.start_queued()
    run = Runs.active(change)
    Runs.finish(run, :interrupted, "The runner was evicted or stopped.")
    assert render(view) =~ "Interrupted"
    view |> element("button", "Continue the run") |> render_click()
    assert Runs.active(change).stage == :spec
    view |> element("button", "Stop") |> render_click()
    assert Runs.active(change) == nil
    view |> form("#instruct", %{"text" => "  "}) |> render_submit()
    refute_push_event(view, "reset", %{}, 50)
    view |> form("#instruct", %{"text" => "Keep it small"}) |> render_submit()
    assert_push_event(view, "reset", %{id: "instruct"})
    assert Runs.active(change)
  end

  test "controls stay disabled until the page connects", %{run: run} do
    change = "/projects/shop/changes/0001"

    for path <-
          ["/projects/new", "/projects/shop", "/projects/shop/settings"] ++
            [change, change <> "/intent", "#{change}/runs/#{run.id}"] do
      conn = get(signed_in(), path)
      assert html_response(conn, 200) =~ ~r/<fieldset class="controls" disabled/, path
      {:ok, _view, html} = live(conn)
      refute html =~ ~r/<fieldset[^>]* disabled/, path
    end
  end

  test "a run's page follows it live", %{change: change} do
    :ok = Changes.instruct(actor(), change, "Go")
    {run, _token} = start_run(change)
    {:ok, view, _html} = live(viewer(), "/projects/shop/changes/0001/runs/#{run.id}")
    event = %Protocol.RunEvent{sequence: 1, kind: :output, text: "\e[31m<b>built</b>\e[0m"}
    :ok = Runs.update(run, %Protocol.RunUpdate{state: :running, events: [event], costs: []})
    html = render(view)
    assert html =~ "&lt;b&gt;built&lt;/b&gt;"
    refute html =~ "[31m"
  end
end
