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
  @owners @private -- ["/approvals"]

  setup do
    project = project()
    change = agent_finishes(change(project), %{"changes/0001/intent.md" => "# Intent"})

    # The pages of a review need one to show.
    Repo.insert!(%Pumphouse.Reviews.Review{
      id: 7,
      change_id: change.id,
      run_id: Runs.latest(change).id,
      commit: change.head_commit
    })

    %{project: project, change: change, run: Runs.latest(change)}
  end

  defp fill(path, run) do
    path
    |> String.replace(":project", "shop")
    |> String.replace(":change", "0001")
    |> String.replace(":run", "#{run.id}")
    |> String.replace(":review", "7")
    |> String.replace(":release", "1")
    |> String.replace(":environment", "production")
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

  test "the share image and the home screen icon load without a session" do
    page = html_response(get(visit(), "/session"), 200)
    assert [_, image] = Regex.run(~r/property="og:image" content="([^"]+)"/, page)
    assert %URI{scheme: "http" <> _, path: "/og.png"} = URI.parse(image)

    for path <- ["/og.png", "/apple-touch-icon.png"] do
      conn = get(visit(), path)
      assert conn.status == 200
      assert get_resp_header(conn, "content-type") == ["image/png"]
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

  # Someone who passed the captcha, someone who was never invited, and someone who no longer is.
  defp viewers,
    do: %{captcha: viewer(), stranger: signed_in(55, "stranger"), revoked: revoked()}

  # Only the owner's role is named in the header. The links tell the other roles apart.
  defp header_role(html) do
    [header] = Regex.run(~r{<header class="top">.*?</header>}s, html)

    case {header =~ "Inbox", header =~ "Invitations", header =~ ">Owner</span>"} do
      {true, true, true} -> :owner
      {true, false, false} -> :developer
      {false, false, false} -> :viewer
    end
  end

  test "the header links everyone to the projects" do
    for browser <- [viewer(), developer(), signed_in()] do
      page = browser |> get("/projects") |> html_response(200)
      assert page =~ ~s(<a href="/projects">Projects</a>)
    end
  end

  test "a viewer of any kind can open every page except the private ones", %{run: run} do
    for {kind, browser} <- viewers(),
        {:get, path} <- routes(PumphouseWeb.Router),
        {:get, path} not in @open,
        path != "/" do
      conn = get(browser, fill(path, run))

      if path in @private,
        do: assert(redirected_to(conn) == "/projects", "#{kind} #{path}"),
        else: assert(header_role(html_response(conn, 200)) == :viewer, "#{kind} #{path}")
    end
  end

  test "a developer can open every page except the owner's", %{run: run} do
    browser = developer()

    for {:get, path} <- routes(PumphouseWeb.Router), {:get, path} not in @open, path != "/" do
      conn = get(browser, fill(path, run))

      if path in @owners,
        do: assert(redirected_to(conn) == "/projects", path),
        else: assert(header_role(html_response(conn, 200)) == :developer, path)
    end
  end

  test "the owner can open every page", %{run: run} do
    for {:get, path} <- routes(PumphouseWeb.Router), {:get, path} not in @open, path != "/" do
      assert header_role(html_response(get(signed_in(), fill(path, run)), 200)) == :owner, path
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
      {PumphouseWeb.ChangeLive, "send_failure"} => {change, %{"commit" => commit}},
      {PumphouseWeb.ChangeLive, "rerun"} => {change, %{}},
      {PumphouseWeb.ChangeLive, "close"} => {change, %{"confirm" => "0001"}},
      {PumphouseWeb.ChangeLive, "approve"} => {change, %{"commit" => commit}},
      {PumphouseWeb.ChangeLive, "reject"} => {change, %{"commit" => commit, "text" => "x"}},
      {PumphouseWeb.PreviewLive, "approve"} => {change <> "/preview", %{"commit" => commit}},
      {PumphouseWeb.PreviewLive, "reject"} =>
        {change <> "/preview", %{"commit" => commit, "text" => "x"}},
      {PumphouseWeb.PreviewLive, "wake"} => {change <> "/preview", %{}},
      {PumphouseWeb.ReleaseLive, "retry"} => {"/projects/shop/releases/1", %{}},
      {PumphouseWeb.ReleaseApprovalsLive, "approve"} =>
        {"/projects/shop/releases/1/approvals", %{"changes" => ""}},
      {PumphouseWeb.EnvironmentLive, "wake"} => {"/projects/shop/environments/staging", %{}},
      {PumphouseWeb.EnvironmentLive, "rollback"} =>
        {"/projects/shop/environments/production", %{"release" => "1"}},
      {PumphouseWeb.CommentsLive, "comment"} => {change <> "/comments", %{"text" => "x"}},
      {PumphouseWeb.StageLive, "approve"} => {change <> "/intent", %{"commit" => commit}},
      {PumphouseWeb.StageLive, "reject"} =>
        {change <> "/intent", %{"commit" => commit, "text" => "x"}},
      {PumphouseWeb.RunLive, "instruct"} => {run_page, %{"text" => "x"}},
      {PumphouseWeb.RunLive, "continue"} => {run_page, %{}},
      {PumphouseWeb.RunLive, "stop"} => {run_page, %{}},
      # A viewer cannot even open these pages.
      {PumphouseWeb.InboxLive, "continue"} => :private,
      {PumphouseWeb.InboxLive, "send_failure"} => :private,
      {PumphouseWeb.InboxLive, "rerun"} => :private,
      {PumphouseWeb.InvitationsLive, "invite"} => :private,
      {PumphouseWeb.InvitationsLive, "revoke"} => :private,
      {PumphouseWeb.NewProjectLive, "validate"} => :private,
      {PumphouseWeb.NewProjectLive, "create"} => :private,
      {PumphouseWeb.SettingsLive, "set_limits"} => :private,
      {PumphouseWeb.SettingsLive, "delete"} => :private
    }
  end

  defp everything,
    do:
      for(
        table <-
          ~w(changes gates comments runs instructions approvals history projects invitations project_limits) ++
            ~w(releases deployments environments),
        do: Repo.query!("SELECT * FROM #{table}").rows
      )

  test "every LiveView event is refused for a viewer", %{run: run, change: change} do
    samples = samples(run, change.head_commit)
    listed = for {view, events} <- Access.events(), {event, _role} <- events, do: {view, event}

    assert Enum.sort(listed) == Enum.sort(Map.keys(samples)),
           "each event in PumphouseWeb.Access needs a sample here"

    viewers = viewers()
    before = everything()

    for {kind, browser} <- viewers, {{_view, event}, {path, params}} <- samples do
      {:ok, view, _html} = live(browser, path)
      assert render_hook(view, event, params) =~ "You cannot do that.", "#{kind} #{event}"
      assert everything() == before, "#{kind} #{event}"
    end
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

  test "revoking an invitation closes the person's open pages and leaves everyone else's" do
    revoked = developer()
    other = developer(4, "other")
    {:ok, view, _html} = live(revoked, "/projects/shop/changes/0001")
    {:ok, kept, _html} = live(other, "/projects/shop/changes/0001")
    {:ok, actor} = Accounts.actor(Plug.Conn.get_session(revoked, "token"))
    {:ok, other} = Accounts.actor(Plug.Conn.get_session(other, "token"))
    @endpoint.subscribe(Accounts.socket_id(actor.session.id))
    @endpoint.subscribe(Accounts.socket_id(other.session.id))

    {:ok, owner, _html} = live(signed_in(), "/invitations")
    owner |> element("button[aria-label='Revoke the invitation of dev']") |> render_click()

    mine = Accounts.socket_id(actor.session.id)
    assert_receive %Phoenix.Socket.Broadcast{event: "disconnect", topic: ^mine}
    refute_receive %Phoenix.Socket.Broadcast{event: "disconnect"}, 50
    render_hook(view, "instruct", %{"text" => "x"})
    assert_redirect(view, "/session")
    refute render_hook(kept, "instruct", %{"text" => "x"}) =~ "You cannot do that."
  end

  test "the owner invites people from the browser" do
    Fake.set_user("sam", 9)
    Fake.set_user("owner", 1)
    {:ok, view, html} = live(signed_in(), "/invitations")
    assert html =~ "Nobody is invited yet."
    invite = &(view |> form("#invite", %{"username" => &1}) |> render_submit())

    assert invite.("nobody") =~ "GitHub has no person named nobody."
    assert invite.("../orgs/x") =~ "This is not a GitHub username."
    assert invite.("owner") =~ "The owner needs no invitation."
    refute_push_event(view, "reset", %{}, 20)
    assert invite.("@sam") =~ "GitHub ID 9"
    assert_push_event(view, "reset", %{id: "invite"})
    assert invite.("sam") =~ "sam is already invited."

    assert html_response(get(signed_in(9, "sam"), "/projects/shop"), 200) =~ "Start a change"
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

    page = conn |> recycle_worker() |> get("/projects") |> html_response(200)
    assert header_role(page) == :viewer
    assert page =~ "Sign in"
    refute page =~ "Sign out"
    assert html_response(get(signed_in(9, "sam"), "/projects"), 200) =~ "Sign out"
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

    assert done |> recycle_worker() |> get("/projects") |> html_response(200) |> header_role() ==
             :owner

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
            ["/projects/shop/releases/1/approvals", "/projects/shop/environments/production"] ++
            [change, change <> "/intent", "#{change}/runs/#{run.id}"] do
      conn = get(signed_in(), path)
      assert html_response(conn, 200) =~ ~r/<fieldset class="controls" disabled/, path
      {:ok, _view, html} = live(conn)
      refute html =~ ~r/<fieldset[^>]* disabled/, path
    end
  end

  test "two people watch and instruct one run", %{change: change} do
    :ok = Changes.instruct(actor(), change, "Go")
    {run, _token} = start_run(change)
    page = "/projects/shop/changes/0001/runs/#{run.id}"
    {:ok, owner, _html} = live(signed_in(), page)
    {:ok, dev, _html} = live(developer(), page)
    say = &(&1 |> form("#instruct", %{"text" => &2}) |> render_submit())
    {:ok, _} = Runs.describe(run, false)

    say.(owner, "Use blue")
    say.(dev, "Add a test")
    say.(owner, "Keep it small")

    for view <- [owner, dev] do
      html = render(view)
      assert html =~ ~r/owner.*Go.*owner.*Use blue.*dev.*Add a test.*owner.*Keep it small/s
      assert html =~ "Waiting"
    end

    # Both pages show when the agent has read them, and both show what it does next.
    {:ok, described} = Runs.describe(run, false)
    assert Enum.map(described.instructions, & &1.author) == ["owner", "owner", "dev", "owner"]
    event = %Protocol.RunEvent{sequence: 1, kind: :message, text: "Painting it blue"}
    :ok = Runs.update(run, %Protocol.RunUpdate{state: :running, events: [event], costs: []})

    for view <- [owner, dev] do
      html = render(view)
      refute html =~ "Waiting"
      assert html =~ "Painting it blue"
    end

    dev |> element("button", "Stop") |> render_click()
    for view <- [owner, dev], do: assert(render(view) =~ "Stopped")
    assert Runs.active(change) == nil
  end

  test "a developer finds waiting work in the inbox and continues it there", %{change: change} do
    {:ok, view, html} = live(developer(), "/approvals")
    assert html =~ "Review the intent"
    :ok = Changes.instruct(actor(), change, "Go")
    assert render(view) =~ "Nothing is waiting for a person."
    Runs.finish(Runs.active(change), :interrupted, "The runner was evicted or stopped.")
    assert render(view) =~ "The runner was evicted or stopped."
    view |> element("button", "Continue the run") |> render_click()
    assert Runs.active(change).person_id == person(2, "dev").id
    assert render(view) =~ "Nothing is waiting for a person."
    render_hook(view, "continue", %{"id" => "#{change.id}"})
    assert Repo.aggregate(Runs.Run, :count) == 3
  end

  test "the owner changes the limits in the settings" do
    {:ok, view, html} = live(signed_in(), "/projects/shop/settings")
    assert html =~ ~s(value="20.00")

    good = %{
      "dollars" => "35.5",
      "active_runs" => "2",
      "site_size" => "medium",
      "replicas" => "2"
    }

    save = &(view |> element("#limits") |> render_submit(Map.merge(good, &1)))

    assert save.(%{"dollars" => "-1"}) =~ "Write the spending limit in dollars"
    assert save.(%{"active_runs" => "0"}) =~ "from 1 to 10 active runs"
    assert save.(%{"site_size" => "huge"}) =~ "Choose one of the sizes."
    assert Pumphouse.Projects.limits(Pumphouse.Projects.get("shop")).active_runs == 3

    html = save.(%{})
    assert html =~ "The limits are saved."
    assert html =~ ~s(value="35.50")
    {:ok, _view, html} = live(viewer(), "/projects/shop")
    assert html =~ "of this month&#39;s $35.50"
  end

  test "only the latest run offers to continue", %{change: change} do
    :ok = Changes.instruct(actor(), change, "Go")
    old = Runs.active(change)
    Runs.finish(old, :interrupted, "Evicted.")
    {:ok, view, _html} = live(developer(), "/projects/shop/changes/0001/runs/#{old.id}")
    assert has_element?(view, "button", "Continue the run")
    :ok = Changes.continue(actor(), change)
    refute has_element?(view, "button", "Continue the run")
  end

  test "people comment on a change, and others see it without reloading" do
    {:ok, viewer, _html} = live(viewer(), "/projects/shop/changes/0001/comments")
    refute has_element?(viewer, "#comment")
    {:ok, dev, _html} = live(developer(), "/projects/shop/changes/0001/comments")
    dev |> form("#comment", %{"text" => "Looks <b>right</b>"}) |> render_submit()
    assert_push_event(dev, "reset", %{id: "comment"})
    assert render(viewer) =~ "Looks &lt;b&gt;right&lt;/b&gt;"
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
