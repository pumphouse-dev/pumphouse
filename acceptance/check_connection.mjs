// Keeps a page open and reports each time its live connection closes and comes back.
//   node acceptance/check_connection.mjs <minutes>
import { readFileSync } from "node:fs";
import { createRequire } from "node:module";

const root = new URL("..", import.meta.url);
const { chromium } = createRequire(new URL("apps/pumphouse/test/browser/package.json", root))("playwright");
const domain = readFileSync(new URL("installation.yaml", root), "utf8").match(/^domain: *(\S+)/m)[1];
const url = `https://app.${domain}`;
const value = readFileSync(new URL("_build/acceptance-session", root), "utf8").trim();
const browser = await chromium.launch();
const context = await browser.newContext();
await context.addCookies([{ name: "__Host-pumphouse", value, url, secure: true, httpOnly: true, sameSite: "Lax" }]);
const page = await context.newPage();
let opened = Date.now();
let longest = 0;
const age = () => (Date.now() - opened) / 60000;
const say = (text) => console.log(`${new Date().toISOString().slice(11, 19)} ${text}`);
page.on("websocket", (socket) => {
  opened = Date.now();
  say("connected");
  socket.on("close", () => {
    longest = Math.max(longest, age());
    say(`closed after ${age().toFixed(1)} minutes`);
  });
});
await page.goto(`${url}/projects`);
await page.waitForSelector(".phx-connected");
await page.waitForTimeout(Number(process.argv[2]) * 60000);
const connected = (await page.locator(".phx-connected").count()) > 0;
longest = Math.max(longest, connected ? age() : 0);
say(`${connected ? "connected" : "not connected"} at the end, longest connection ${longest.toFixed(1)} minutes`);
await browser.close();
