# Milestone 3 walkthrough

Follow this once on the real installation. It takes about an hour and a half, most of it waiting for agents and CI, and costs a few dollars for Gemini. Each step says what you should see. Write down anything that differs.

You need the owner's GitHub account, a terminal in this repo with `.envrc` loaded, and the GitHub CLI signed in as an owner of the organization. One person can do everything.

## Before you start

1. Finish the idle day in the [milestone 1 walkthrough](milestone-1.md#measure-a-day-of-idle-cost) first. The next step restarts the pods that it measures.
2. Run `make up`. It ends with a healthy app.
3. Run `python3 acceptance/check_merging.py`. It creates a repo, tries every merge that GitHub should refuse, and deletes the repo again. It ends with `0 failed` after about a minute.
4. Create a project named `walk-review`.

## Follow a review

1. Start a change: "Replace the starter page with a small Python web app that shows the current time in three cities. Include tests." Accept the intent, and approve the spec and the build plan.
2. When the code is written, the pull request opens and a **Review run** starts without anyone asking for it. Its page says that the reviewing agent sees only the code.
3. While it runs, send an instruction: "Add the date under each time." The review goes on, and the change's page lists the instruction as **Waiting for the next run**.
4. When the review ends, a **Code run** starts by itself. Its page lists your instruction as **Read by the agent**. If the review found anything, the same run also fixes that.
5. The new commit is reviewed again, and **Reviews** lists both reviews with their findings. Nothing more starts by itself.

## Decide on the preview and the pull request

1. Until CI, the preview, and the review have finished, the change's page says what the latest commit still needs, and there is nothing to approve.
2. The change appears in the inbox with **Try the preview**. Open the preview, and accept it.
3. The change appears again with **Review the pull request**. Its page shows the findings with the most severe first, the changed files that the plan does not list, and the files that decide what is installed or built. If the agent added a dependency, its manifest and lockfile are marked.
4. Do not approve it yet.

## Merge two changes

1. Start a second change: "Add a page at /about that says who made this site." Take it to the pull request gate too, and leave both waiting there.
2. Approve both pull requests, one right after the other. If the first has already merged by then, the page says that the second is being moved onto `main`, and you approve it once its checks have finished again.
3. The first one shows **Being merged** and then **Merged**, with the commit that it became on `main`. Its preview goes away. On GitHub, the pull request is merged, and `main` has no merge commit.
4. The second one shows **Waiting to merge**. A **Rebase run** starts by itself, and CI, the preview, and the review run again. If the first change touched none of its files, its approvals stay and it merges without anyone doing anything. Otherwise, the Build gate opens again.
5. If the two changes conflict, a **Conflict fix run** follows. It either resolves the conflict or fails and says what you have to decide. Answer it with an instruction. It can change only the files that have conflicts, so leave any other work to the code run after it.

## Fail a check

1. Start a third change and take it to an open pull request whose review has finished.
2. In a clone of the project's repo, check out the change's branch, add a file named `tests/test_broken.py` that contains `raise AssertionError("broken on purpose")`, and push it with your own account.
3. CI fails. The new commit is also reviewed, and if that is the first review with findings, one code run fixes them by itself and removes the file. Wait for the review after it, and push the file again.
4. The change is in the inbox with the output of the failed test, and no code run starts, even once the review has finished.
5. Press **Run CI again**. The failure goes away, and comes back when CI has failed again for the same commit.
6. Press **Send to agent**. A code run starts, its instructions contain the output, and the change leaves the inbox.

## Close a change

1. While that run is active, open the change's page, choose **Close this change**, confirm it, and press **Close the change**.
2. The run is **Stopped**, and the change shows **Being closed** and then **Closed**. Its pull request is closed on GitHub, its branch still exists, and its preview shows the offline page or an error.
3. Its page, comments, approvals, runs, and reviews still open. The project's history names you as the person who closed it.
4. A merged change offers no way to close it.

## Clean up and record the result

Delete `walk-review` in its settings. Add the date, the commit, and anything that differed to the end of this file.

### 2026-12-29, commit `95b6eff`

An agent followed the steps in the owner's Chrome, signed in as the owner.

| Section | Result |
| ------- | ------ |
| Before you start | Passed, except for the idle day, which the owner postponed. `check_merging.py` passed all 19 checks. |
| Follow a review | Passed. The review found nothing, and the code run that followed it read the waiting instruction. |
| Decide on the preview and the pull request | Passed, but no review of these two changes had findings, and neither added a dependency. |
| Merge two changes | Passed. The first merged about 3 seconds after its approval. The second conflicted with it, went through the Build gate again, and merged 20 minutes after its first approval. |
| Fail a check | Passed on the second try, for the reason below. |
| Close a change | Passed. The change was closed about 20 seconds after the button was pressed. |
| Clean up | Passed |

Gemini cost $1.40, $2.85, and $1.09 for the three changes.

What differed from the steps:

- All three changes were started at once, to wait less.
- The review of the broken commit found the failing test too, and the one code run that follows a review by itself removed it before anyone pressed a button. The same file was pushed again after that, and then nothing started by itself. The steps now say so.
- The first conflict fix run gave up and asked for a decision, because the second change was meant to be a static page and `main` had become a Python app. The next one gave up as well, because the answer asked for work in files that had no conflicts. The third did only the conflict, and the build and code runs after it did the rest.

Problems found. The commit that adds this record fixes them, which takes effect with the next `make up`:

- An instruction sent during a review was not shown anywhere until a run read it. The change's page and the review's page now list it as waiting.
- The output of a failed check began with GitHub's list of the environment, so the test's own error was out of sight. It now begins at the failed step.
- An agent took the owner's real name from the username on the instructions and wrote it into the plan of a public repo. Its prompt now forbids that.
- The prompt for conflicts did not say what to do about work in files that have no conflicts.
- The note on a review called the next code run a build run.
