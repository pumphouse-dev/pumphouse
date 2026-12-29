// Checks what a script in a preview can do to the app in the same person's browser.
//   node acceptance/check_preview.mjs <project> <change>
import { readFileSync } from "node:fs";
import { createRequire } from "node:module";

const root = new URL("..", import.meta.url);
const { chromium } = createRequire(new URL("apps/pumphouse/test/browser/package.json", root))("playwright");
const domain = readFileSync(new URL("installation.yaml", root), "utf8").match(/^domain: *(\S+)/m)[1];
const app = `https://app.${domain}`;
const preview = `https://${process.argv[2]}--${process.argv[3]}.${domain}`;
const value = readFileSync(new URL("_build/acceptance-session", root), "utf8").trim();
let failed = 0;
const check = (name, passed, detail = "") => {
  if (!passed) failed++;
  console.log(`${passed ? "PASS" : "FAIL"}  ${name}${passed ? "" : `  [${detail}]`}`);
};

const browser = await chromium.launch();
const signedIn = async () => {
  const context = await browser.newContext();
  await context.addCookies([{ name: "__Host-pumphouse", value, url: app, secure: true, httpOnly: true, sameSite: "Lax" }]);
  return context;
};
const session = async (context) => (await context.cookies(app)).filter((cookie) => cookie.name === "__Host-pumphouse");

const visitor = await browser.newContext();
const stranger = await visitor.newPage();
check("a preview opens without a session", (await stranger.goto(preview)).status() === 200);
for (const path of ["/projects", "/projects/new", `/projects/${process.argv[2]}`]) {
  await stranger.goto(app + path);
  check(`${path} needs a session`, new URL(stranger.url()).pathname === "/session", stranger.url());
}
const socket = (page, url) =>
  page.evaluate((url) => new Promise((done) => {
    const socket = new WebSocket(url);
    socket.onopen = () => done("open");
    socket.onerror = () => done("refused");
  }), url);
const live = `wss://app.${domain}/live/websocket?vsn=2.0.0`;

const context = await signedIn();
const page = await context.newPage();
await page.goto(preview);
await page.evaluate((domain) => {
  for (const attributes of [`; Domain=${domain}`, `; Domain=app.${domain}`, ""])
    for (const name of ["__Host-pumphouse", "__host-pumphouse", "_pumphouse_key"]) document.cookie = `${name}=stolen; Path=/; Secure${attributes}`;
}, domain);
const kept = await session(context);
check("a preview's script cannot set or replace the session cookie", kept.length === 1 && kept[0].value === value, JSON.stringify(kept.map((c) => c.domain)));

// The same attempt in a response, as the preview's own server could make it.
await page.route(preview + "/set", (route) =>
  route.fulfill({ status: 200, contentType: "text/html", headers: { "set-cookie": `__Host-pumphouse=stolen; Domain=${domain}; Path=/; Secure` }, body: "x" }));
await page.goto(preview + "/set");
const still = await session(context);
check("a preview's response cannot set or replace the session cookie", still.length === 1 && still[0].value === value);
await page.goto(app + "/projects");
check("the person is still signed in", new URL(page.url()).pathname === "/projects", page.url());

await page.goto(preview);
check("a preview cannot read the app's pages", (await page.evaluate((url) => fetch(url, { credentials: "include" }).then((r) => r.text().then(() => "read"), () => "refused"), app + "/projects")) === "refused");
check("a preview cannot open a live connection to the app", (await socket(page, live)) === "refused");
for (const path of ["/projects", "/session"]) {
  const frame = await page.evaluateHandle((url) => new Promise((done) => {
    const frame = document.createElement("iframe");
    frame.src = url;
    frame.onload = () => done(frame);
    setTimeout(() => done(frame), 5000);
    document.body.append(frame);
  }), app + path);
  const inside = await (await frame.asElement().contentFrame())?.evaluate(() => document.body?.innerText ?? "").catch(() => "");
  check(`a preview cannot show ${path} in a frame`, !/Pumphouse|Projects/.test(inside ?? ""), inside);
}
// This form would sign the person out if the app took it.
const [answer] = await Promise.all([
  page.waitForResponse((response) => response.url() === app + "/api/session" && response.request().method() === "POST"),
  page.evaluate((url) => {
    const form = Object.assign(document.createElement("form"), { method: "post", action: url });
    form.append(Object.assign(document.createElement("input"), { name: "_method", value: "delete" }));
    document.body.append(form);
    form.submit();
  }, app + "/api/session"),
]);
check("a preview cannot send a form to the app", answer.status() === 403, answer.status());
await page.waitForURL(app + "/api/session");
await page.goto(app + "/projects");
check("the person is still signed in after that", new URL(page.url()).pathname === "/projects", page.url());
check("the app's own page can open a live connection", (await page.waitForSelector(".phx-connected", { timeout: 10000 }).then(() => true, () => false)));

await browser.close();
console.log(`${failed} failed`);
process.exit(failed ? 1 : 0);
