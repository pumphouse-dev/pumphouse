// Uses the owner's controls in a real browser, before and after the page connects.
import { chromium } from "playwright";
import { startWorker } from "./worker.mjs";

const { cookie, change, secret, app } = JSON.parse(process.argv[2]);
const port = 4104;
const base = `http://localhost:${port}`;
const failures = [];
const expect = (ok, what) => ok || failures.push(what);

let connect;
const held = new Promise((resolve) => (connect = resolve));
await startWorker({ port, app, secret, beforeConnection: () => held });

const browser = await chromium.launch();
const context = await browser.newContext();
await context.addCookies([{ ...cookie, url: "https://localhost" }]);
const page = await context.newPage();
page.setDefaultTimeout(10_000);

await page.goto(`${base}${change}/intent`);
const accept = page.getByRole("button", { name: "Accept the intent" });
expect(await accept.isDisabled(), "the intent can be accepted before the page connects");
expect(await page.getByRole("button", { name: "Sign out" }).isEnabled(), "signing out waits for the page to connect");
connect();
// This waits until the button is enabled.
await accept.click();
await page.waitForURL(`${base}${change}`);

const box = page.getByLabel("Tell the agent something");
const send = page.getByRole("button", { name: "Send", exact: true });
const refused = "   ";
await box.fill(refused);
await send.click();
await page.locator(".flash .error").waitFor();
expect((await box.inputValue()) === refused, "a refused instruction was cleared");
await box.fill("Keep it small");
await send.click();
await page.waitForFunction(() => document.querySelector("#instruct textarea").value === "").catch(() => failures.push("a sent instruction stayed in the box"));

await browser.close();
console.log(failures.join("\n"));
process.exit(failures.length ? 1 : 0);
