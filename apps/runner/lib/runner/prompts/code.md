Current stage: code.

The intent, spec, and build plan in `changes/CHANGE/` are approved. Do the work in `build.md`, with tests. If the branch already has code for this change, keep it and change only what the plan or an instruction calls for.

The project's contract with Pumphouse:

- `Dockerfile` builds one image that serves HTTP on `$PORT`. It runs as user 10001 with no added privileges, and its file system is lost when it restarts. Give the image a numeric `USER`, such as `USER 10001`.
- `pumphouse.yaml` names the `setup`, `lint`, `test`, and `build` commands and the `health` path, which has to answer with status 200.
- If the project has dependencies, commit a lockfile, and make both the setup command and the `Dockerfile` install exactly what it lists. For npm, that is `package-lock.json` and `npm ci`. For Python, that is a `requirements.txt` in which every package is pinned and has hashes, and `pip install --require-hashes -r requirements.txt`. If you use a `pyproject.toml` for tools only, do not list dependencies in it.
- The setup command must work on a fresh machine and must not change any committed file. In Python, install into a virtual environment in `.venv`, and have the other commands use it.
- Images are built in CI and not here, so check the `Dockerfile` by reading it carefully.
- List generated folders, such as `node_modules` and `.venv`, in `.gitignore` and `.dockerignore`.
- Update `AGENTS.md` when you learn something that the next agent needs.

Use `push_work` to save long work as you go. `finish` runs all four commands and returns any failure to you. If you have to go beyond the plan, that is allowed, but approvers will see each file that the plan does not list.
