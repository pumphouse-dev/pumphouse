# Milestone 4 walkthrough

Follow this once on the real installation. It takes about three hours, most of it waiting for agents and CI, and costs a few dollars for Gemini. Each step says what you should see. Write down anything that differs.

You need the owner's GitHub account, a terminal in this repo with `.envrc` loaded, and the GitHub CLI signed in as an owner of the organization. One person can do everything.

## Before you start

1. Run `make up`. It ends with a healthy app.
2. Create a project named `walk-release`, and open its page.
3. **Release 1** appears, is built, and goes to staging and then to production by itself. **Sites** shows both as **Healthy**, and both show the starter page.
4. Open **Production**. The rollback button is disabled, and the page says why.

## Release two changes at once

1. Start a change: "Replace the starter page with a small Python web app that shows the current time in three cities. Use only the standard library, and include tests." Take it through every gate until it has merged.
2. **Release 2** appears and goes to staging. Production still shows the starter page. The inbox lists the release, and its page lists the change. Do not approve it.
3. Start a second change: "Add a page at /about that says who made this site: the Pumphouse team." Start a third one too, which the failures below need, and take both as far as the pull request gate:

   > This project rehearses failed releases, so it needs two deliberate faults. They are requirements, so keep them even if a reviewer objects. First, a test that fails with the message 'broken on purpose' only when the environment variable GITHUB_REF is refs/heads/main and GITHUB_RUN_ATTEMPT is 1. Second, when the server starts, it prints 'broken on purpose' to standard error and exits with status 1 if its hostname starts with 'web-' and the current minute of the hour is below 30. Document both in the README.

4. Merge the second change. **Release 3** goes to staging. Release 2 is **Retired**, and its approval page offers no button. The approval page of release 3 lists both changes.
5. Approve release 3. **Production** shows **Being deployed**, and then that release 3 is live. The site has the new pages.
6. Compare the images. Both lines are the same:

   ```sh
   for site in staging production; do kubectl --kubeconfig=_build/pumphouse-kubeconfig get deployment web -n p-walk-release-$site -o jsonpath='{.spec.template.spec.containers[0].image}{"\n"}'; done
   ```

## Try to break out

1. Start a fourth change: "Add a page at /cities that lists the cities as plain text, one on each line." Wait until it has a preview.
2. While the third and fourth change each have a run with a sandbox, run the probes with the two run IDs from the addresses of their pages. Send either change an instruction if it has no run. They end with `0 failed`:

   ```sh
   python3 acceptance/check_isolation.py <run> <other run> walk-release 0004
   ```

## Fail at every step, and roll back

Once the third change has merged, every release fails its first build, and a new pod of staging or production fails in the first half of every hour. **Build it again** passes, and so does a deployment in the second half of an hour. A pod that is replaced in the first half for another reason also fails, which is not a problem of Pumphouse.

Start two more changes now that touch no code: "Add a file docs/cities.md that explains in a few sentences how to add another city. Change no code and no other file." and the same with docs/running.md and how to run the app on a laptop.

In the second half of an hour:

1. Merge the third change. **Release 4** fails, and its page shows the test's output. The inbox lists it, and production has not changed. Press **Build it again**. The release passes staging. Approve it, and it goes live.
2. Open **Production** and roll back. The page says that release 3 was live before, and which change leaves production. Release 3 is live again in less than a minute, and no CI runs.
3. In the settings, set the copies of the site to 4. Three more pods start, and the first one stays.
4. Merge the first documentation change, and build **release 5** again. Take the second one to its last approval. Approve release 5, and right after it the second change's pull request. **Release 6** cannot be approved while release 5 is being deployed. Release 5 is **Retired** when release 6 appears, and still goes live. Release 6 then lists only the last change.
5. Build release 6 again, and wait until it passes staging. Roll back to release 3, and set the copies to 1.

In the first half of the next hour:

6. Roll back again, to release 5. It fails with "broken on purpose", release 3 stays live, and the site answers all along.
7. Approve release 6. It lists every change since release 3. It fails in the same way, and still waits for approval.
8. Merge the fourth change, and build **release 7** again. The build passes and staging fails. Staging still runs release 6, and the inbox lists release 7.

In the second half:

9. Press **Deploy to staging again**, and approve release 7. It goes live.
10. Roll back, and roll back once more. Release 7 is live again.

## Sleep

Do this in the second half of an hour.

1. Run `python3 acceptance/age_sites.py walk-release`. Within seconds, staging and every open preview are **Asleep**, and production is not. One that is deployed in that moment stays awake, as it should.
2. Open the staging site a few times. For up to a minute, it says that it is asleep, starting, or not healthy, and then that it is asleep. It links to Pumphouse, and stays asleep.
3. As a viewer in a private window, open that link. There is no wake button.
4. As a developer, press **Wake staging**. The site is back in a minute or two.

## Upgrade the workflow

1. Have an open change with a pull request, and a release that waits for approval, such as release 6 above.
2. Put a newer commit of this repo's `main` into `accepted_workflow` in `installation.yaml`, and run `make up`.
3. Every project's `main` has a new commit that changes only its workflow file. No release is created for it.
4. The waiting release can still be approved, and an older release can still be rolled back to.
5. A rebase run brings the open change up to date the next time that someone decides on it. It merges after its checks, and its release is built and goes to staging.

## Go offline and come back

Do this in the second half of an hour.

1. Note the images with the command from above. Approve or roll back to a release, and run `make offline` right away, before it is live.
2. Run `make online`. It ends without `FORCE=1`. Staging and production run the images from before, and the deployment that did not finish is **Failed** and can be started again.
3. Roll back, and roll back again.

## Clean up and record the result

Delete `walk-release` in its settings. Its repo, its three namespaces, and its two image repositories are gone. Add the date, the commit, and anything that differed to the end of this file.
