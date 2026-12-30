# Milestone 2 walkthrough

Follow this once on the real installation, with two people or one person with two GitHub accounts. It takes about 45 minutes, most of it waiting for agents, and costs a few dollars for Gemini. Each step says what you should see. Write down anything that differs.

You need the owner's GitHub account, and a second account that has never been invited. Use a separate browser or profile for each, called the owner's and the developer's below. You also need a terminal in this repo with `.envrc` loaded and `kubectl` signed in to the cluster.

## Before you start

1. Finish the idle day in the [milestone 1 walkthrough](milestone-1.md#measure-a-day-of-idle-cost) first. The next step restarts the pods that it measures.
2. Run `make up`. It ends with a healthy app. Projects that exist keep their history, and each preview restarts once.
3. As the owner, create a project named `walk-team`.

## Invite someone

1. In the developer's browser, sign in with GitHub. The header says **Viewer**, there is no **Inbox**, and `walk-team` has no box to start a change.
2. As the owner, open **Invitations** and invite the second account by its username. It appears with its GitHub ID and **Has signed in**.
3. In the developer's browser, reload the page. The header says **Developer**, and there was no captcha. **Inbox** appears, **Invitations** does not, and `/invitations` leads back to the projects.

## Share a run

1. As the developer, start a change in `walk-team`: "Replace the starter page with a small Python web app that shows the current time in three cities. Include tests."
2. Open the run in both browsers. Its activity appears in both without reloading.
3. Send an instruction from each browser. Both pages list them in the same order with their authors, and both change from **Waiting** to **Read by the agent**.
4. When the intent is ready, it appears in both inboxes. Open it in both browsers. Accept it in one, and then press **Accept the intent** in the other if it still can be. The second person is told that someone else has already acted.
5. Reject the spec once with a comment. The change leaves the inbox, and the agent answers the comment.
6. Leave a comment on the change from **Comments**. It appears in the other browser and in the project's history, and nothing else happens.

## See a collision

1. Start a second change: "Show the date under each time." Take it to a build plan.
2. Once both changes have a build plan that lists the same file, each shows **Other open changes touch the same files**, and the list of changes says which ones overlap.

## Interrupt a run

1. While an agent is working, delete its runner: `kubectl delete pod -n runs run-<number>-runner`, with the number in the run's URL.
2. The run becomes **Interrupted** and the change appears in the inbox. `kubectl get pods -n runs` shows that its sandbox is gone too. Nothing starts again by itself.
3. As the developer, press **Continue the run** in the inbox. The new run starts from the last pushed commit.

## Reach a limit

1. As the owner, open the settings of `walk-team`. Set the active runs to 1 and save.
2. Start runs in both changes. The second is **Queued** and says why. It starts when the first one ends.
3. Set the monthly spending to less than the project has already used. An active run ends with **Limit reached** before its next call to the model, and appears in the inbox.
4. Raise the limit again. Nothing starts until someone presses **Continue the run**.
5. If a change has a preview, set the size of each site to **Medium**. The preview restarts, and `kubectl get pods -n p-walk-team-preview -o yaml` shows the new requests. Set it back to **Small**.

## Take the invitation back

1. In the developer's browser, leave a change's page open.
2. As the owner, revoke the invitation. The developer's page goes to the sign-in page by itself within a few seconds.
3. Sign in again as the developer. The header says **Viewer**, and there is nothing to press.

## Clean up and record the result

Delete `walk-team` in its settings. Add the date, the commit, and anything that differed to the end of this file.
