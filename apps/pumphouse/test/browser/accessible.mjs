// Scans pages in a real browser for accessibility problems, including contrast that WCAG AA does not allow.
import { readFileSync } from "node:fs";
import { createRequire } from "node:module";
import { chromium } from "playwright";
import { startWorker } from "./worker.mjs";

const { cookie, paths, secret, app } = JSON.parse(process.argv[2]);
const axe = readFileSync(createRequire(import.meta.url).resolve("axe-core/axe.min.js"), "utf8");
const port = 4104;
const base = `http://localhost:${port}`;
const failures = [];

await startWorker({ port, app, secret });
const browser = await chromium.launch();

for (const width of [1280, 390]) {
  const context = await browser.newContext({ viewport: { width, height: 900 }, reducedMotion: "reduce" });
  await context.addCookies([{ ...cookie, url: "https://localhost" }]);
  const page = await context.newPage();
  for (const [index, path] of ["/session", ...paths].entries()) {
    const response = await page.goto(base + path);
    if (path !== "/session") await page.waitForSelector(".phx-connected", { timeout: 5000 }).catch(() => failures.push(`${path}: never connected`));
    if (response.status() !== 200 || (path !== "/session" && !page.url().endsWith(path))) failures.push(`${path}: led to ${page.url()} with status ${response.status()}`);
    // A closed section hides its contents from the scan.
    await page.evaluate(() => document.querySelectorAll("details").forEach((details) => (details.open = true)));
    await page.evaluate(axe);
    const { violations } = await page.evaluate(() => window.axe.run(document, { runOnly: ["wcag2a", "wcag2aa", "wcag21a", "wcag21aa", "wcag22aa", "best-practice"] }));
    for (const { id, help, nodes } of violations) failures.push(`${path} at ${width}: ${id}: ${help}\n${nodes.map((node) => `  ${node.html.slice(0, 200)}\n  ${node.failureSummary}`).join("\n")}`);
    const wide = await page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth);
    if (wide > 0) failures.push(`${path} at ${width}: the page scrolls sideways by ${wide} pixels`);
    if (process.env.SCREENSHOTS) await page.screenshot({ path: `${process.env.SCREENSHOTS}/${process.env.SCREENSHOTS_PREFIX ?? ""}${width}-${String(index).padStart(2, "0")}${path.replaceAll("/", "_")}.png`, fullPage: true });
  }
  await context.close();
}

await browser.close();
console.log(failures.join("\n"));
process.exit(failures.length ? 1 : 0);
