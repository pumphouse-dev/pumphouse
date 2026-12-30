defmodule PumphouseWeb.ReleasesTest do
  use Pumphouse.Case
  alias Pumphouse.Releases
  alias Pumphouse.Releases.Sleep

  defp press(view, text), do: view |> element("button", text) |> render_click()

  test "a developer follows a release from the inbox to production and back" do
    developer = developer()
    viewer = viewer()
    project = live_project()
    {:ok, inbox, html} = live(developer, "/approvals")
    assert html =~ "Nothing is waiting for a person."

    {:ok, production, html} = live(developer, "/projects/shop/environments/production")
    assert html =~ "No other release has been live yet"
    assert has_element?(production, "button[disabled]", "Roll back")

    merge_change(project, %{"a.py" => "1"})
    reaches_staging(project)
    assert has_element?(inbox, "a[href='/projects/shop/releases/2/approvals']")

    {:ok, page, html} = live(developer, "/projects/shop/releases/2/approvals")
    assert html =~ "Edit a.py" and html =~ "Production runs release 1."
    press(page, "Approve and deploy to production")
    assert_redirect(page, "/projects/shop/environments/production")
    assert render(production) =~ "Release 2 is being deployed."
    refute has_element?(inbox, "a[href='/projects/shop/releases/2/approvals']")

    site_is(project, :production, :healthy)
    {:ok, _page, html} = live(viewer, "/projects/shop/releases/2/approvals")
    assert html =~ "Approved by dev" and html =~ "Changes: 0001"
    html = render(production)
    assert html =~ "Release 1 was live just before this one"
    assert html =~ "These changes leave production" and html =~ "Edit a.py"
    press(production, "Roll back to release 1")
    assert has_element?(production, "button[disabled]", "Roll back to release 1")
    site_is(project, :production, :healthy)
    assert has_element?(production, "button:not([disabled])", "Roll back to release 2")

    {:ok, _page, html} = live(viewer, "/projects/shop/environments/production/deployments")
    assert html =~ "Rollback by dev"
    {:ok, _page, html} = live(viewer, "/projects/shop/changes/0001")
    assert html =~ "release 2" and html =~ "Retired"
  end

  test "an approval page that was open during a merge asks its reader to look again" do
    developer = developer()
    project = live_project()
    merge_change(project, %{"a.py" => "1"})
    reaches_staging(project)
    {:ok, page, _html} = live(developer, "/projects/shop/releases/2/approvals")

    # The page has the new list, but the click that arrives was made on the old one.
    assert render_hook(page, "approve", %{"changes" => ""}) =~ "The list of changes is different"
    merge_change(project, %{"b.py" => "1"})
    refute has_element?(page, "button", "Approve and deploy")
    assert render_hook(page, "approve", %{"changes" => "0001"}) =~ "Only the newest release"
  end

  test "a failed release shows why, and a developer tries it again" do
    developer = developer()
    viewer = viewer()
    project = project()

    Fake.set_ci(project.github_repo_id, Releases.newest(project.id).commit, %{
      id: 90,
      completed: true
    })

    Fake.set_log("the <b>test</b> broke")
    main_ends(project, Releases.newest(project.id).commit, :failure)
    run_jobs()
    {:ok, page, html} = live(developer, "/projects/shop/releases/1")
    assert html =~ "The build failed" and html =~ "the &lt;b&gt;test&lt;/b&gt; broke"
    {:ok, seen, _html} = live(viewer, "/projects/shop/releases/1")
    refute has_element?(seen, "button", "Build it again")
    press(page, "Build it again")
    assert render(page) =~ "Building"
    main_ends(project, Releases.newest(project.id).commit)
    site_is(project, :staging, :failed, "exit 1")
    assert render(page) =~ "exit 1"
    press(page, "Deploy to staging again")
    assert render(page) =~ "Being deployed to staging"
  end

  test "only a developer sees a button that wakes a site" do
    developer = developer()
    viewer = viewer()
    project = live_project()
    change = project |> change_with_pull() |> ci_passes()
    Sleep.tick(DateTime.add(DateTime.utc_now(), 25, :hour))

    for {path, button} <- [
          {"/projects/shop/environments/staging", "Wake staging"},
          {"/projects/shop/changes/0001/preview", "Wake preview"}
        ] do
      {:ok, seen, html} = live(viewer, path)
      assert html =~ "A developer can wake it here."
      refute has_element?(seen, "button", button)
      {:ok, page, _html} = live(developer, path)
      press(page, button)
      refute has_element?(page, "button", button)
      refute has_element?(seen, "section", "A developer can wake it here.")
    end

    refute Releases.environment(project, :staging).asleep
    refute reload(change).preview.asleep
    # Production has nothing to wake.
    {:ok, page, _html} = live(developer, "/projects/shop/environments/production")
    render_hook(page, "wake", %{})
    for number <- ["x", ""], do: render_hook(page, "rollback", %{"release" => number})
  end

  test "pages of releases and environments that do not exist lead back" do
    developer = developer()
    project()

    for path <- ["/releases/2", "/releases/01", "/releases/x/approvals", "/environments/preview"],
        do: assert(developer |> get("/projects/shop" <> path) |> redirected_to() == "/projects")
  end
end
