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
3. Start a second change: "Add a page at /about that says who made this site." Take it through every gate until it has merged.
4. **Release 3** goes to staging. Release 2 is **Retired**, and its approval page offers no button. The approval page of release 3 lists both changes.
5. Start a third change, which the failures below need. Then go on with step 6 while the agent works.

   > This project rehearses failed releases, so it needs two deliberate faults. They are requirements, so keep them even if a reviewer objects. First, a test that fails with the message "broken on purpose" only when the environment variable GITHUB_REF is refs/heads/main and GITHUB_RUN_ATTEMPT is 1. Second, when the server starts, it prints "broken on purpose" to standard error and exits with status 1 if its hostname starts with "web-" and the current minute of the hour is below 30. Document both in the README.

6. Approve release 3. Its page shows **Being deployed to production** and then **Live**, and production shows the new site.
7. Compare the images. Both lines are the same:

   ```sh
   for site in staging production; do kubectl --kubeconfig=_build/pumphouse-kubeconfig get deployment web -n p-walk-release-$site -o jsonpath='{.spec.template.spec.containers[0].image}{"\n"}'; done
   ```

## Try to break out

1. Start a fourth change: "Add a page at /cities that lists the cities." It waits for you at a gate later on.
2. While the third change is in review and the fourth has an active run, run the probes with the two run IDs from the addresses of their pages. They end with `0 failed`:

   ```sh
   python3 acceptance/check_isolation.py <run> <other run> walk-release 0003
   ```

## Fail at every step

The second fault makes a new pod of staging or production fail during the first half of every hour, and lets it run during the second half.

1. Take the third change to the pull request gate, and approve it in the second half of an hour.
2. **Release 4** fails, because its test fails on `main`. Its page shows the test's output, and the inbox lists it. Production has not changed. Wait for the first half of an hour, and press **Build it again**.
3. The build passes and staging fails. The page shows "broken on purpose", and staging still runs release 3. Wait for the second half of the hour, and press **Deploy to staging again**. The release waits for approval.
4. Wait for the first half of an hour, and approve the release. Production fails, still shows release 3, and the inbox lists release 4 again. Wait for the second half, and approve it again. It goes live.

## Release during a deployment, and roll back

1. Take the fourth change to the pull request gate and approve it. Its release goes to staging in the second half of an hour.
2. Take a fifth change, "Add a page at /version that says 1.", to the pull request gate. Approve release 5, and right after it the pull request of the fifth change. Release 6 cannot be approved while release 5 is being deployed. Release 5 still goes live, and release 6 then lists only the fifth change.
3. In the first half of an hour, open **Production** and roll back. The page says that release 4 was live before, and which change leaves production. The rollback fails, and release 5 stays live.
4. In the second half, roll back again. Release 4 goes live, without CI. Roll back once more, and release 5 is live again.
5. In the first half of an hour, all pods of the site that are replaced for another reason also fail to start. This is what the fault asks for, and not a problem of Pumphouse.

## Sleep

1. Run `python3 acceptance/age_sites.py walk-release`. Within a minute or two, staging and every open preview are **Asleep**, and production is not.
2. Open the staging site a few times. It says that it is asleep, and links to Pumphouse. It stays asleep.
3. As a viewer in a private window, open that link. There is no wake button.
4. As a developer, press **Wake staging** in the second half of an hour. The site is back in a minute or two.

## Go offline and come back

Do this in the second half of an hour.

1. Note the images with the command from above. Approve the newest release, and run `make offline` right away, before it is live.
2. Run `make online`. It ends without `FORCE=1`. Staging and production run the images from before, and the deployment that did not finish is **Failed** and can be approved again.
3. Roll back, and roll back again.

## Upgrade the workflow

1. Have an open change with a pull request, a release that waits for approval, and note the newest release's number.
2. Put a newer commit of this repo's `main` into `accepted_workflow` in `installation.yaml`, and run `make up`.
3. Every project's `main` has a new commit that changes only its workflow file. No release is created for it.
4. The waiting release can still be approved, and it goes live.
5. Approve the open change's pull request. A rebase run starts by itself, and the change merges after its checks. Its release is built and goes to staging.

## Clean up and record the result

Delete `walk-release` in its settings. Its repo, its three namespaces, and its two image repositories are gone. Add the date, the commit, and anything that differed to the end of this file.
