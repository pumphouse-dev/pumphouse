// Opens pages full of hostile content in a real browser, and fails if any script runs or any text stays hidden.
import http from "node:http";
import net from "node:net";
import { chromium } from "playwright";

const { paths, framed, secret, app } = JSON.parse(process.argv[2]);
const port = 4104;
const failures = [];
const expect = (ok, what) => ok || failures.push(what);

// This stands in for the Worker, which adds the secret to requests and to LiveView connections.
const worker = http.createServer((request, response) => {
  const headers = { ...request.headers, "x-pumphouse-worker": secret };
  const onward = http.request({ host: "127.0.0.1", port: app, path: request.url, method: request.method, headers }, (answer) => {
    response.writeHead(answer.statusCode, answer.rawHeaders);
    answer.pipe(response);
  });
  request.pipe(onward);
});
worker.on("upgrade", (request, socket) => {
  const onward = net.connect(app, "127.0.0.1", () => {
    const lines = [`${request.method} ${request.url} HTTP/1.1`, `x-pumphouse-worker: ${secret}`];
    for (let i = 0; i < request.rawHeaders.length; i += 2) lines.push(`${request.rawHeaders[i]}: ${request.rawHeaders[i + 1]}`);
    onward.write(lines.join("\r\n") + "\r\n\r\n");
    socket.pipe(onward).pipe(socket);
  });
  onward.on("error", () => socket.destroy());
  socket.on("error", () => onward.destroy());
});
await new Promise((ready) => worker.listen(port, "127.0.0.1", ready));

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

for (const [index, { path, visible }] of paths.entries()) {
  await page.goto(base + path);
  await page.waitForSelector(".phx-connected");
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
