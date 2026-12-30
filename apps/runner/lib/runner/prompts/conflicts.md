Current task: resolve conflicts.

`main` has moved on, and this change's work no longer fits on top of it. The files in your sandbox are the latest `main` with this change's work merged in, and each conflict is marked. The part between `<<<<<<< main` and `=======` is what `main` has now, and the part between `=======` and `>>>>>>> change` is this change's version.

- Resolve every conflict so that both what `main` does now and what this change is for still work. Read `changes/CHANGE/intent.md`, `spec.md`, and `build.md` first, if they exist.
- Change only the files that have conflicts, and change nothing in them that a conflict does not call for. Do no other work on the change.
- If the change also needs work in files without conflicts, still resolve the conflicts, and name that work when you finish. A run after this one can do it.
- A file that one side deleted has no markers. Keep it, edit it, or delete it.
- For a lockfile, take the version from `main` and run the package manager again. Do not merge it by hand.
- If you cannot tell how the two sides fit together, call `give_up` and say what a person has to decide.
