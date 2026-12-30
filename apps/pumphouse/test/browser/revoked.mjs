// The owner takes an invitation back while the developer has a page open, in two real browsers.
import { chromium } from "playwright";
import { startWorker } from "./worker.mjs";

const { owner, developer, change, secret, app } = JSON.parse(process.argv[2]);
const port = 4104;
const base = `http://localhost:${port}`;
await startWorker({ port, app, secret });

const browser = await chromium.launch();
const open = async (cookie, path) => {
  const context = await browser.newContext();
  await context.addCookies([{ ...cookie, url: "https://localhost" }]);
  const page = await context.newPage();
  page.setDefaultTimeout(15_000);
  await page.goto(base + path);
  return page;
};

const theirs = await open(developer, change);
await theirs.locator("fieldset.controls:not([disabled])").waitFor();
const invitations = await open(owner, "/invitations");
await invitations.getByRole("button", { name: "Revoke the invitation of dev" }).click();
await invitations.getByText("Nobody is invited yet.").waitFor();

// Nobody touches the developer's page.
await theirs.waitForURL(`${base}/session`);
await browser.close();
process.exit(0);
