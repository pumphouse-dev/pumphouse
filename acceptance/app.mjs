// Uses the app's pages as a person would, with the session from session.py. Each command prints what the page says.
//   node acceptance/app.mjs create <project>
//   node acceptance/app.mjs change <project> <text>
//   node acceptance/app.mjs settle <project> <change>            waits until no run is active
//   node acceptance/app.mjs approve <project> <change> <stage>
//   node acceptance/app.mjs reject <project> <change> <stage> <text>
//   node acceptance/app.mjs instruct <project> <change> <text>
//   node acceptance/app.mjs click <project> <change> <button>
//   node acceptance/app.mjs press <path> <button>
//   node acceptance/app.mjs until <path> <text> [other text]     waits until the page says one of them
//   node acceptance/app.mjs copies <project> <number>
//   node acceptance/app.mjs delete <project>
//   node acceptance/app.mjs show <path> [screenshot]
import { readFileSync } from "node:fs";
import { createRequire } from "node:module";

const root = new URL("..", import.meta.url);
const { chromium } = createRequire(new URL("apps/pumphouse/test/browser/package.json", root))("playwright");
const domain = readFileSync(new URL("installation.yaml", root), "utf8").match(/^domain: *(\S+)/m)[1];
const base = `https://app.${domain}`;
const [command, ...args] = process.argv.slice(2);

const browser = await chromium.launch();
const context = await browser.newContext({ viewport: { width: 1280, height: 900 } });
const value = readFileSync(new URL("_build/acceptance-session", root), "utf8").trim();
await context.addCookies([{ name: "__Host-pumphouse", value, url: base, secure: true, httpOnly: true, sameSite: "Lax" }]);
const page = await context.newPage();
page.on("pageerror", (error) => console.log(`page error: ${error}`));

const open = async (path) => {
  await page.goto(base + path);
  await page.waitForSelector(".phx-connected", { timeout: 20000 });
};
const change = (project, label) => `/projects/${project}/changes/${label}`;
const arrive = (pattern) => page.waitForURL(pattern, { timeout: 30000 });
const send = async (form, field, text) => {
  await page.fill(`${form} [name=${field}]`, text);
  await page.click(`${form} button[type=submit]`);
};

const commands = {
  async create(project) {
    await open("/projects/new");
    await send("#new-project", "name", project);
    await arrive(`**/projects/${project}`);
  },
  async change(project, text) {
    await open(`/projects/${project}`);
    await send("#new-change", "text", text);
    await arrive(/changes\/\d+$/);
  },
  async settle(project, label) {
    await open(change(project, label));
    await page.waitForFunction(() => document.querySelector(".agent") && !document.querySelector("[phx-click=stop]"), null, { timeout: 1500000, polling: 2000 });
  },
  async approve(project, label, stage) {
    await open(`${change(project, label)}/${stage}`);
    await page.click("[phx-click=approve]");
    await arrive(/changes\/\d+$/);
  },
  async reject(project, label, stage, text) {
    await open(`${change(project, label)}/${stage}`);
    await send("#reject", "text", text);
    await arrive(/changes\/\d+$/);
  },
  async instruct(project, label, text) {
    await open(change(project, label));
    await send("#instruct", "text", text);
    await page.waitForTimeout(1500);
  },
  async click(project, label, button) {
    await open(change(project, label));
    await page.getByRole("button", { name: button }).click();
    await page.waitForTimeout(2000);
  },
  async press(path, button) {
    await open(path);
    await page.getByRole("button", { name: button }).click();
    await page.waitForTimeout(2000);
  },
  async until(path, ...texts) {
    await open(path);
    await page.waitForFunction((texts) => texts.some((text) => document.querySelector("main")?.innerText.includes(text)), texts, { timeout: 1500000, polling: 2000 });
  },
  async copies(project, number) {
    await open(`/projects/${project}/settings`);
    await page.fill("#replicas", number);
    await page.locator("form", { has: page.locator("#replicas") }).locator("button[type=submit]").click();
    await page.waitForTimeout(2000);
  },
  async delete(project) {
    await open(`/projects/${project}/settings`);
    await send("#delete-project", "name", project);
    await arrive(`**/projects/${project}`);
  },
  async show(path, screenshot) {
    await open(path);
    if (screenshot) await page.screenshot({ path: screenshot, fullPage: true });
  },
};
try {
  await commands[command](...args);
  await page.waitForTimeout(500);
  console.log(page.url().slice(base.length));
  console.log((await page.innerText("main")).replace(/\n{2,}/g, "\n").slice(0, 6000));
} catch (error) {
  console.log(`failed at ${page.url()}: ${error.message}\n${(await page.innerText("body")).slice(0, 1500)}`);
  process.exitCode = 1;
}
await browser.close();
