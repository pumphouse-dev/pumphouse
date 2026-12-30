"""Makes every preview and staging site of a project look as if it was last deployed or woken a day ago.

python3 acceptance/age_sites.py <project>. It needs the owner's access to the cluster. The app then puts
them to sleep by itself within a minute.
"""
import pathlib, re, subprocess, sys

ROOT = pathlib.Path(__file__).resolve().parents[1]
project = sys.argv[1]
if not re.fullmatch(r"[a-z][a-z0-9-]*", project):
    sys.exit("That is not the name of a project.")
CODE = f"""
Logger.configure(level: :error)
{{:ok, _}} = Application.ensure_all_started(:ecto_sqlite3)
import Ecto.Query
alias Pumphouse.Repo
{{:ok, _}} = Repo.start_link(pool_size: 1)
sites = from e in Pumphouse.Releases.Environment, join: p in Pumphouse.Projects.Project, on: p.id == e.project_id, where: p.name == "{project}" and e.kind in [:preview, :staging]
{{count, _}} = Repo.update_all(sites, set: [woken_at: DateTime.add(DateTime.utc_now(), -25, :hour)])
IO.puts("COUNT #{{count}} sites")
"""
done = subprocess.run(["kubectl", f"--kubeconfig={ROOT / '_build/pumphouse-kubeconfig'}", "exec", "-n", "app", "deployment/app", "--", "/opt/pumphouse/bin/pumphouse", "eval", CODE], capture_output=True, text=True)
answer = next((line[6:] for line in done.stdout.splitlines() if line.startswith("COUNT ")), None)
sys.exit(f"The sites could not be changed: {(done.stdout + done.stderr)[-1500:]}" if answer is None else print(answer))
