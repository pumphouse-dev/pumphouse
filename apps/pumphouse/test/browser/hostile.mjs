// Opens pages full of hostile content in a real browser, and fails if any script runs or any text stays hidden.
import http from "node:http";
import { chromium } from "playwright";
import { startWorker } from "./worker.mjs";

const { paths, framed, secret, app } = JSON.parse(process.argv[2]);
const port = 4104;
const failures = [];
const expect = (ok, what) => ok || failures.push(what);

await startWorker({ port, app, secret });

// This stands in for a preview that tries to frame the app.
const preview = http.createServer((_request, response) => {
  response.setHeader("content-type", "text/html");
  response.end(`<iframe src="http://localhost:${port}${framed}"></iframe>`);
});
await new Promise((ready) => preview.listen(port + 1, "127.0.0.1", ready));

const browser = await chromium.launch();
const context = await browser.newContext({ viewport: { width: 1280, height: 900 } });
await context.route(/^https:/, (route) => route.abort());
const page = await context.newPage();
page.on("dialog", (dialog) => {
  failures.push(`a dialog opened: ${dialog.message()}`);
  dialog.dismiss();
});

const base = `http://localhost:${port}`;
await page.goto(`${base}/session`);
if (process.env.SCREENSHOTS) await page.screenshot({ path: `${process.env.SCREENSHOTS}/session.png` });
await page.evaluate(() => {
  const answer = document.createElement("input");
  answer.type = "hidden";
  answer.name = "cf-turnstile-response";
  answer.value = "passed";
  const form = document.querySelector("form[action='/api/session']");
  form.append(answer);
  form.submit();
});
await page.waitForURL(`${base}/projects`);

for (const [index, { path, visible, open }] of paths.entries()) {
  await page.goto(base + path);
  await page.waitForSelector(".phx-connected");
  if (open) await page.evaluate(() => document.querySelectorAll("details").forEach((details) => (details.open = true)));
  const seen = await page.evaluate(() => ({
    text: document.body.innerText,
    ran: window.pwned === true,
    scripts: [...document.scripts].map((script) => script.src),
    active: document.querySelectorAll("iframe, object, embed, img, base, [onerror], [onclick], [onload], [style]").length,
    links: [...document.querySelectorAll("main a")].map((link) => link.protocol),
  }));
  expect(!seen.ran, `${path}: a script ran`);
  expect(seen.active === 0, `${path}: ${seen.active} active elements`);
  expect(seen.scripts.every((src) => src.startsWith(base)), `${path}: scripts ${seen.scripts}`);
  expect(seen.links.every((protocol) => ["http:", "https:", "mailto:"].includes(protocol)), `${path}: links ${seen.links}`);
  for (const text of visible) expect(seen.text.includes(text), `${path}: does not show ${JSON.stringify(text)}`);
  if (process.env.SCREENSHOTS) await page.screenshot({ path: `${process.env.SCREENSHOTS}/${index}.png`, fullPage: true });
}

const frame = await context.newPage();
await frame.goto(`http://127.0.0.1:${port + 1}/`);
await frame.waitForTimeout(500);
const inside = await frame.frames()[1].evaluate(() => document.body?.innerText ?? "").catch(() => "");
expect(!inside.includes("Pumphouse"), "the app was shown in a frame");

await browser.close();
console.log(failures.join("\n"));
process.exit(failures.length ? 1 : 0);
