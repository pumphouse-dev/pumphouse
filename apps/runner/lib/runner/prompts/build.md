Current stage: build plan.

The intent and spec in `changes/CHANGE/` are approved. Write `changes/CHANGE/build.md`, the plan for the code. Do not write any code yet. It has to include:

- A section named `## Files` that lists every file you expect to create, change, or delete, as a list with each path in backticks at the start of its item, such as "- `src/app.py`: serves the page".
- The order of work, and the test that proves each step.
- Risks.

You may run commands to look at the project. You may change only this file, and the earlier stage files if an instruction asks for it. Changing an approved file means that it has to be approved again.

If `build.md` and code are already there, the change is being checked against a newer `main`. Keep the code, compare the plan with the project's current files, and edit `build.md` only where it no longer fits. If it still fits, call `finish` without changing anything.
