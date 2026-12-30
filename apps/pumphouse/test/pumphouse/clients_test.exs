defmodule Pumphouse.ClientsTest do
  @moduledoc "The real clients, against recorded answers."
  use Pumphouse.Case
  import ExUnit.CaptureLog
  alias Pumphouse.{Accounts, IdentityToken, SignIn}
  alias Pumphouse.GitHub.Client

  setup do
    for key <- [:github_request, :sign_in_request],
        do: Application.put_env(:pumphouse, key, plug: {Req.Test, __MODULE__})

    :persistent_term.erase(Client)

    on_exit(fn ->
      for key <- [:github_request, :sign_in_request], do: Application.delete_env(:pumphouse, key)
    end)

    :ok
  end

  defp stub(answers) do
    test = self()

    Req.Test.stub(__MODULE__, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)

      send(
        test,
        {:request, conn.method, conn.request_path, body,
         Plug.Conn.get_req_header(conn, "authorization")}
      )

      case answers[{conn.method, conn.request_path}] do
        nil when conn.request_path == "/app/installations/20/access_tokens" ->
          conn
          |> Plug.Conn.put_status(201)
          |> Req.Test.json(%{token: "ghs_installation", expires_at: "2030-01-01T00:00:00Z"})

        {status, answer} ->
          conn |> Plug.Conn.put_status(status) |> Req.Test.json(answer)
      end
    end)
  end

  @repo %{id: 7, name: "shop"}

  test "a repo is created public, without issues, and with rebase as the only way to merge" do
    stub(%{{"POST", "/orgs/example-org/repos"} => {201, %{id: 7}}})
    assert Client.create_repo("shop", "d") == {:ok, 7}

    assert_received {:request, "POST", "/orgs/example-org/repos", body,
                     ["Bearer ghs_installation"]}

    body = JSON.decode!(body)

    assert %{
             "private" => false,
             "has_issues" => false,
             "allow_merge_commit" => false,
             "allow_squash_merge" => false
           } = body
  end

  test "a repo that already exists is used only if this project created it" do
    taken = {422, %{message: "name already exists"}}

    stub(%{
      {"POST", "/orgs/example-org/repos"} => taken,
      {"GET", "/repos/example-org/shop"} => {200, %{id: 7, description: "mine"}}
    })

    assert Client.create_repo("shop", "mine") == {:ok, 7}
    assert {:error, "GitHub already has" <> _} = Client.create_repo("shop", "someone else's")
  end

  test "secret scanning must really be on" do
    on = %{
      secret_scanning: %{status: "enabled"},
      secret_scanning_push_protection: %{status: "enabled"}
    }

    stub(%{{"PATCH", "/repos/example-org/shop"} => {200, %{security_and_analysis: on}}})
    assert Client.secure_repo(@repo) == :ok

    stub(%{
      {"PATCH", "/repos/example-org/shop"} =>
        {200, %{security_and_analysis: put_in(on.secret_scanning.status, "disabled")}}
    })

    assert {:error, _} = Client.secure_repo(@repo)
  end

  test "only the App bypasses the first ruleset, and nobody bypasses the second" do
    stub(%{
      {"GET", "/repos/example-org/shop/rulesets"} => {200, []},
      {"POST", "/repos/example-org/shop/rulesets"} => {201, %{}}
    })

    assert Client.protect_main(@repo) == :ok

    rules =
      for _ <- 1..2,
          do:
            (
              assert_receive({:request, "POST", "/repos/example-org/shop/rulesets", body, _})
              JSON.decode!(body)
            )

    assert %{
             "bypass_actors" => [%{"actor_id" => 10, "actor_type" => "Integration"}],
             "rules" => [%{"type" => "update"}]
           } = Enum.find(rules, &(&1["name"] == "updates"))

    checks = Enum.find(rules, &(&1["name"] == "checks"))
    assert checks["bypass_actors"] == []

    assert Enum.map(checks["rules"], & &1["type"]) == [
             "deletion",
             "non_fast_forward",
             "required_linear_history",
             "required_status_checks"
           ]
  end

  test "a runner's token covers one repo and only its contents" do
    stub(%{})
    assert {:ok, %{token: "ghs_installation"}} = Client.runner_token(@repo)

    assert_received {:request, "POST", "/app/installations/20/access_tokens", body,
                     ["Bearer " <> jwt]}

    assert JSON.decode!(body) == %{
             "repository_ids" => [7],
             "permissions" => %{"contents" => "write"}
           }

    assert length(String.split(jwt, ".")) == 3
  end

  test "a repo is deleted by its ID, and one that is already gone counts as deleted" do
    stub(%{{"GET", "/repositories/7"} => {404, %{}}})
    assert Client.delete_repo(7) == :ok
    refute_received {:request, "DELETE", _, _, _}

    stub(%{
      {"GET", "/repositories/7"} => {200, %{id: 7, full_name: "example-org/shop"}},
      {"DELETE", "/repos/example-org/shop"} => {403, %{message: "no"}}
    })

    assert {:error, "GitHub answered 403: no"} = Client.delete_repo(7)
  end

  test "only a person's account can be found by its username" do
    stub(%{
      {"GET", "/users/Sam"} => {200, %{id: 9, login: "sam", type: "User"}},
      {"GET", "/users/org"} => {200, %{id: 8, login: "org", type: "Organization"}},
      {"GET", "/users/none"} => {404, %{message: "Not Found"}},
      {"GET", "/users/down"} => {500, %{}}
    })

    assert Client.find_user("Sam") == {:ok, %{id: 9, username: "sam"}}
    assert Client.find_user("org") == {:ok, nil}
    assert Client.find_user("none") == {:ok, nil}
    assert {:error, _} = Client.find_user("down")
  end

  test "a comparison says where a branch left main, and counts a renamed file twice" do
    base = String.duplicate("a", 40)
    path = "/repos/example-org/shop/compare/main...#{base}"
    reply = &%{behind_by: 2, merge_base_commit: %{sha: "m"}, files: &1}

    files = [
      %{filename: "one", sha: "1", patch: "@@"},
      %{filename: "new", previous_filename: "old", sha: "2"}
    ]

    stub(%{{"GET", path} => {200, reply.(files)}})

    assert {:ok, %{behind: 2, merge_base: "m", files: files}} =
             Client.compare(@repo, "main", base)

    assert files == [
             %{path: "one", sha: "1", patch: "@@"},
             %{path: "new", sha: "2", patch: nil},
             %{path: "old", sha: nil, patch: nil}
           ]

    # GitHub leaves out the rest without saying so.
    stub(%{{"GET", path} => {200, reply.(for(n <- 1..300, do: %{filename: "#{n}"}))}})
    assert {:ok, %{files: :too_many}} = Client.compare(@repo, "main", base)
  end

  test "a merge names the approved commit, and says which commit it became" do
    commit = String.duplicate("a", 40)
    merge = {"PUT", "/repos/example-org/shop/pulls/4/merge"}
    pull = {"GET", "/repos/example-org/shop/pulls/4"}
    stub(%{merge => {200, %{merged: true, sha: "b"}}, pull => {200, %{merged: false}}})
    assert Client.merge_pull(@repo, 4, commit) == {:ok, "b"}
    assert_received {:request, "PUT", _, body, _}
    assert JSON.decode!(body) == %{"merge_method" => "rebase", "sha" => commit}
    assert Client.merge_commit(@repo, 4) == {:ok, nil}

    for status <- [403, 405, 409, 422] do
      stub(%{merge => {status, %{message: "No"}}})
      assert Client.merge_pull(@repo, 4, commit) == {:refused, "No"}
    end

    stub(%{merge => {502, %{}}, pull => {200, %{merged: true, merge_commit_sha: "b"}}})
    assert {:error, _} = Client.merge_pull(@repo, 4, commit)
    assert Client.merge_commit(@repo, 4) == {:ok, "b"}
  end

  test "a report that a commit is ready can be taken back" do
    stub(%{{"POST", "/repos/example-org/shop/check-runs"} => {201, %{}}})

    for {ready?, conclusion} <- [{true, "success"}, {false, "failure"}] do
      assert Client.report_ready(@repo, "abc", ready?) == :ok
      assert_received {:request, "POST", "/repos/example-org/shop/check-runs", body, _}

      assert %{"name" => "pumphouse/ready", "head_sha" => "abc", "conclusion" => ^conclusion} =
               JSON.decode!(body)
    end
  end

  test "the end of a failed job's output is read without sending the token to where it is stored" do
    actions = "/repos/example-org/shop/actions"
    stamp = "2030-01-01T00:00:00.1234567Z "

    log =
      String.duplicate("#{stamp}noise\n", 20_000) <>
        "#{stamp}##[group]Run bash test\n#{stamp}env:\n#{stamp}  KEY: value\n#{stamp}##[endgroup]\n" <>
        "#{stamp}\e[31mFAILED\e[0m tests\n#{stamp}##[error]exit code 1\n#{stamp}cleanup"

    log = start_supervised!({Agent, fn -> log end})
    test = self()

    Req.Test.stub(__MODULE__, fn conn ->
      send(test, {conn.host, Plug.Conn.get_req_header(conn, "authorization")})

      case conn.request_path do
        "/app/" <> _ ->
          conn
          |> Plug.Conn.put_status(201)
          |> Req.Test.json(%{token: "ghs_installation", expires_at: "2030-01-01T00:00:00Z"})

        ^actions <> "/runs/5/jobs" ->
          Req.Test.json(conn, %{
            jobs: [
              %{id: 1, name: "setup", conclusion: "success"},
              %{id: 2, name: "check", conclusion: "failure"},
              %{id: 3, name: "image", conclusion: "skipped"}
            ]
          })

        ^actions <> "/jobs/2/logs" ->
          conn
          |> Plug.Conn.put_resp_header("location", "https://logs.example.com/log")
          |> Plug.Conn.send_resp(302, "")

        "/log" ->
          Plug.Conn.send_resp(conn, 200, Agent.get(log, & &1))
      end
    end)

    assert {:ok, "Job: check\n" <> text} = Client.failure_log(@repo, 5)
    assert text == "$ bash test\nFAILED tests\n##[error]exit code 1"
    assert_received {"logs.example.com", []}

    # A long step keeps only its end.
    Agent.update(log, fn _ -> String.duplicate("noise\n", 20_000) <> "##[error]exit code 2" end)
    assert {:ok, "Job: check\n" <> text} = Client.failure_log(@repo, 5)
    assert String.ends_with?(text, "noise\n##[error]exit code 2")
    assert String.length(text) == 4_000
  end

  test "a person's GitHub token is neither stored nor logged" do
    secret = "gho_person_token"

    stub(%{
      {"POST", "/login/oauth/access_token"} => {200, %{access_token: secret}},
      {"GET", "/user"} => {200, %{id: 1, login: "owner"}}
    })

    Application.put_env(:pumphouse, :sign_in, SignIn.GitHub)
    on_exit(fn -> Application.put_env(:pumphouse, :sign_in, SignIn.Fake) end)

    log =
      capture_log([level: :debug], fn ->
        {_url, state} = Accounts.start_sign_in()
        assert {:ok, {_token, _session}} = Accounts.finish_sign_in(state, state, "code")
      end)

    assert_received {:request, "GET", "/user", _, ["Bearer " <> ^secret]}
    refute log =~ secret

    %{rows: tables} = Repo.query!("SELECT name FROM sqlite_master WHERE type = 'table'")

    for [table] <- tables,
        do:
          refute(inspect(Repo.query!("SELECT * FROM #{table}").rows, limit: :infinity) =~ secret)
  end

  test "identity tokens are refused when forged, expired, or meant for someone else" do
    for kind <- [:ci, :controller, :owner] do
      assert {:ok, _} = IdentityToken.verify(Keys.issue(kind), kind)
      assert {:error, _} = IdentityToken.verify(Keys.issue(kind, %{"aud" => "another"}), kind)

      assert {:error, _} =
               IdentityToken.verify(Keys.issue(kind, %{"iss" => "https://evil.example"}), kind)

      assert {:error, _} =
               IdentityToken.verify(
                 Keys.issue(kind, %{"exp" => System.system_time(:second) - 60}),
                 kind
               )

      assert {:error, _} = IdentityToken.verify(Keys.issue(kind, %{"exp" => nil}), kind)

      assert {:error, _} =
               IdentityToken.verify(
                 Keys.issue(kind, %{}, JOSE.JWK.generate_key({:rsa, 2048})),
                 kind
               )

      for other <- [:ci, :controller, :owner] -- [kind],
          do: assert({:error, _} = IdentityToken.verify(Keys.issue(other), kind))

      assert {:error, _} = IdentityToken.verify("a.b.c", kind)

      unsigned =
        [%{"alg" => "none", "kid" => "test"}, %{}]
        |> Enum.map_join(".", &Base.url_encode64(JSON.encode!(&1), padding: false))

      assert {:error, _} = IdentityToken.verify(unsigned <> ".", kind)
    end

    assert {:error, _} =
             IdentityToken.verify(Keys.issue(:owner, %{"email" => "other@example.com"}), :owner)

    assert {:error, _} =
             IdentityToken.verify(Keys.issue(:owner, %{"email_verified" => false}), :owner)

    assert {:error, _} =
             IdentityToken.verify(
               Keys.issue(:controller, %{"sub" => "system:serviceaccount:runs:runner"}),
               :controller
             )
  end
end
