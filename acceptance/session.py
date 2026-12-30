"""Starts or ends a session for the live tests, which cannot sign in to GitHub as a person.

python3 acceptance/session.py start|end. It needs the owner's access to the cluster. The session acts
as the owner but is shown as acceptance-test, and its cookie is written to _build/acceptance-session.
"""
import os, pathlib, subprocess, sys

ROOT = pathlib.Path(__file__).resolve().parents[1]
FILE = ROOT / "_build/acceptance-session"
SETUP = """
Logger.configure(level: :error)
{:ok, _} = Application.ensure_all_started(:req)
{:ok, _} = Application.ensure_all_started(:ecto_sqlite3)
import Ecto.Query
alias Pumphouse.{Accounts, Config, Repo}
alias Pumphouse.Accounts.{Person, Session}
{:ok, _} = Repo.start_link(pool_size: 1)
"""
START = SETUP + """
Pumphouse.Secrets.load()
owner = Config.get().owner_github_id
Repo.insert!(%Person{github_id: owner, username: "acceptance-test"}, on_conflict: [set: [username: "acceptance-test"]], conflict_target: :github_id)
person = Repo.get_by!(Person, github_id: owner)
{token, session} = Accounts.start_viewer_session()
Repo.update_all(from(s in Session, where: s.id == ^session.id), set: [person_id: person.id])
key = Application.fetch_env!(:pumphouse, PumphouseWeb.Endpoint)[:secret_key_base]
options = Plug.Session.COOKIE.init(PumphouseWeb.Endpoint.session_options())
data = %{"token" => token, "live_socket_id" => Accounts.socket_id(session.id)}
IO.puts("COOKIE " <> Plug.Session.COOKIE.put(%Plug.Conn{secret_key_base: key}, nil, data, options))
"""
END = SETUP + """
people = from(p in Person, where: p.username == "acceptance-test", select: p.id)
{count, _} = Repo.delete_all(from(s in Session, where: s.person_id in subquery(people)))
# Once the owner signs in, this person becomes them. Their name is not left on what a test did.
used = fn table, field -> Repo.exists?(from(r in table, where: field(r, ^field) in subquery(people))) end
left = for table <- ["history", "approvals", "instructions", "runs", "deployments"], used.(table, :person_id), do: table
if left == [], do: Repo.delete_all(from(p in Person, where: p.username == "acceptance-test"))
IO.puts("COOKIE #{count} sessions ended, " <> if(left == [], do: "and the test person is gone", else: "but the test person stays, because projects still mention them"))
"""

code = {"start": START, "end": END}[sys.argv[1]]
done = subprocess.run(["kubectl", f"--kubeconfig={ROOT / '_build/pumphouse-kubeconfig'}", "exec", "-n", "app", "deployment/app", "--", "/opt/pumphouse/bin/pumphouse", "eval", code], capture_output=True, text=True)
answer = next((line[7:] for line in done.stdout.splitlines() if line.startswith("COOKIE ")), None)
if answer is None:
    sys.exit(f"The session could not be changed: {(done.stdout + done.stderr)[-1500:]}")
if sys.argv[1] == "start":
    FILE.unlink(missing_ok=True)
    with os.fdopen(os.open(FILE, os.O_WRONLY | os.O_CREAT, 0o600), "w") as file:
        file.write(answer)
    print("started")
else:
    FILE.unlink(missing_ok=True)
    print(answer)
