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
3. While it runs, send an instruction: "Add the date under each time." The review goes on, and the instruction waits.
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

## Fail a check

1. Start a third change and take it to an open pull request whose review has finished.
2. In a clone of the project's repo, check out the change's branch, add a file named `tests/test_broken.py` that contains `def test_broken(): assert False`, and push it with your own account.
3. CI fails. The change appears in the inbox with the end of the test's output, and no code run starts.
4. Press **Run CI again**. The failure goes away, and comes back when CI has failed again for the same commit.
5. Press **Send to agent**. A code run starts, its instructions contain the output, and the change leaves the inbox.

## Close a change

1. While that run is active, open the change's page, choose **Close this change**, confirm it, and press **Close the change**.
2. The run is **Stopped**, and the change shows **Being closed** and then **Closed**. Its pull request is closed on GitHub, its branch still exists, and its preview shows the offline page or an error.
3. Its page, comments, approvals, runs, and reviews still open. The project's history names you as the person who closed it.
4. A merged change offers no way to close it.

## Clean up and record the result

Delete `walk-review` in its settings. Add the date, the commit, and anything that differed to the end of this file.
