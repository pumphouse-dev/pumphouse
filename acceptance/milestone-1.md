# Milestone 1 walkthrough

Follow this once on the real installation, using a browser and the owner's terminal. It takes about an hour, most of it waiting for agents and CI, and costs a few dollars for Gemini. Each step says what you should see. Write down anything that differs.

You need the owner's GitHub account, and a terminal in this repo with `.envrc` loaded.

## Sign in

1. Open `https://app.<domain>` in a private window. You see the sign-in page, not a project.
2. Pass the captcha and look around as a viewer. There are no buttons to create, instruct, or approve. Sign out.
3. Sign in with GitHub as the owner. No captcha or invitation is needed, and **New project** appears.

## Create two projects

1. Create a project named `walk-python`. Its page moves from "Creating" to "Ready" within a few minutes. Its GitHub repo is public and holds the starter page.
2. Create a second one named `walk-typescript`. You can do this while the first is still being created.

## Take a change to a preview in each project

1. In `walk-python`, start a change: "Replace the starter page with a small Python web app that shows a list of today's tasks, with a form to add one. Keep the tasks in memory, and include tests."
2. In `walk-typescript`, start a change: "Replace the starter page with a small TypeScript web app that converts between Celsius and Fahrenheit as you type. Include tests."
3. In each change, wait for the intent, read it, and accept it. Reject one of them first with a comment, and check that the agent answers it.
4. Do the same with the spec and the build plan. Until the build plan is approved, **Files** shows only `intent.md`, `spec.md`, and `build.md`.
5. While an agent is building, open its run. Its activity appears without reloading the page. Send it an instruction, and check that it is marked as read by the agent.
6. Stop one of the build runs, and then press **Continue the run**. The new run starts from the last pushed commit.
7. When CI passes, open the preview in a private window. It opens without signing in, and the app works.

## Check a fork

1. Fork `walk-python` on GitHub, enable Actions in the fork, and push a branch named `changes/0001` with any edit.
2. Open a pull request from it to `walk-python`. It gets no CI run in `walk-python`, no preview, and does not appear in Pumphouse. Close it and delete the fork.

## Measure a day of idle cost

1. Close the change in `walk-typescript` by closing its pull request on GitHub. Its preview disappears.
2. Leave the preview in `walk-python` awake and use nothing for a full day.
3. Record the day's cost by SKU in [docs/costs.md](../docs/costs.md#a-day-of-idle-billing). It has to project to less than $25 per month.

## Take the installation offline and back

1. Run `make offline`. The app and the preview show the offline page, and `https://<domain>` still redirects to `www`.
2. Run `make up`. It says that the installation is offline and changes nothing.
3. Run `make online`. The app returns with both projects and their history, and the preview opens again.

## Delete the projects

1. In the settings of `walk-python`, delete the project. Its page, repo, and preview disappear. `walk-typescript` still works.
2. Run `make destroy PROJECT=walk-typescript`. It has the same result.

## Record the result

Add the date, the commit, and anything that differed to the end of this file.
