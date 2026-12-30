import assert from "node:assert/strict";
import { after, before, beforeEach, test } from "node:test";
import { convertV4MiniflareOptions, Miniflare, Response, type Request } from "miniflare";

const SECRET = "the-real-secret";
let origin: Request[] = [];
let answer = () => new Response("from the origin");
let worker: Miniflare;

before(async () => {
  worker = new Miniflare(convertV4MiniflareOptions({
    modules: true,
    scriptPath: "dist/worker.js",
    compatibilityDate: "2026-12-01",
    bindings: { DOMAIN: "example.com", WORKER_SECRET: SECRET },
    kvNamespaces: ["SETTINGS"],
    // This stands in for the tunnel.
    outboundService: (request: Request) => {
      origin.push(request);
      return answer();
    },
  }));
  await worker.ready;
});
after(() => worker.dispose());

async function setting(value: string | null) {
  const settings = await worker.getKVNamespace("SETTINGS");
  if (value === null) await settings.delete("state");
  else await settings.put("state", value);
}

beforeEach(async () => {
  origin = [];
  answer = () => new Response("from the origin");
  await setting("online");
});

const get = (url: string, headers: Record<string, string> = {}) =>
  worker.dispatchFetch(url, { headers, redirect: "manual" });

test("the app gets the secret and the visitor's address, and a forged copy is replaced", async () => {
  const forged = { "X-Pumphouse-Worker": "guess", "X-Pumphouse-Address": "1.1.1.1" };
  const response = await get("https://app.example.com/projects", { ...forged, "cf-connecting-ip": "203.0.113.9" });
  assert.equal(await response.text(), "from the origin");
  assert.equal(origin[0]?.headers.get("x-pumphouse-worker"), SECRET);
  assert.equal(origin[0]?.headers.get("x-pumphouse-address"), "203.0.113.9");
});

for (const host of ["shop", "shop--staging", "shop--0042", "www", "app--0001", "xapp"]) {
  test(`${host} never gets the secret or a forged copy`, async () => {
    await get(`https://${host}.example.com/`, { "x-pumphouse-worker": "guess", "x-pumphouse-address": "1.1.1.1" });
    assert.equal(origin.length, 1);
    assert.equal(origin[0]?.headers.get("x-pumphouse-worker"), null);
    assert.equal(origin[0]?.headers.get("x-pumphouse-address"), null);
  });
}

for (const value of ["online", "offline", null]) {
  test(`the bare domain leads to www when the setting is ${value}`, async () => {
    await setting(value);
    const response = await get("https://example.com/about?x=1");
    assert.equal(response.status, 301);
    assert.equal(response.headers.get("location"), "https://www.example.com/about?x=1");
  });
}

for (const value of ["offline", null, "", "something else"]) {
  test(`every site shows the offline page when the setting is ${JSON.stringify(value)}`, async () => {
    await setting(value);
    for (const host of ["app", "shop", "shop--0042"]) {
      const response = await get(`https://${host}.example.com/some/page`);
      assert.equal(response.status, 503);
      assert.equal(response.headers.get("location"), null);
      assert.match(await response.text(), /This site is currently offline/);
    }
    assert.equal(origin.length, 0);
  });
}

test("a setting that cannot be read counts as offline", async () => {
  const broken = new Miniflare(convertV4MiniflareOptions({
    modules: true,
    scriptPath: "dist/worker.js",
    compatibilityDate: "2026-12-01",
    // There is no KV namespace, so reading it throws.
    bindings: { DOMAIN: "example.com", WORKER_SECRET: SECRET },
  }));
  const response = await broken.dispatchFetch("https://app.example.com/");
  assert.equal(response.status, 503);
  await broken.dispose();
});

test("plain HTTP leads to HTTPS", async () => {
  const response = await get("http://app.example.com/session");
  assert.equal(response.status, 301);
  assert.equal(response.headers.get("location"), "https://app.example.com/session");
});

test("a request's method, body, and other headers arrive unchanged", async () => {
  await worker.dispatchFetch("https://app.example.com/api/session", {
    method: "POST",
    body: "a=1",
    headers: { cookie: "a=b", origin: "https://app.example.com" },
  });
  assert.equal(origin[0]?.method, "POST");
  assert.equal(await origin[0]?.text(), "a=1");
  assert.equal(origin[0]?.headers.get("cookie"), "a=b");
  assert.equal(origin[0]?.headers.get("origin"), "https://app.example.com");
});

const html = { "content-type": "text/html; charset=utf-8" };

test("Cloudflare is told not to change any site's pages", async () => {
  answer = () => new Response("<p>page</p>", { status: 404, headers: { ...html, "cache-control": "no-store", "x-kept": "yes" } });
  for (const host of ["app", "shop--0042"]) {
    const response = await get(`https://${host}.example.com/`);
    assert.equal(response.status, 404);
    assert.equal(response.headers.get("cache-control"), "no-store, no-transform");
    assert.equal(response.headers.get("x-kept"), "yes");
    assert.equal(await response.text(), "<p>page</p>");
  }
  answer = () => new Response("<p>page</p>", { headers: html });
  assert.equal((await get("https://shop.example.com/")).headers.get("cache-control"), "no-transform");
  await setting("offline");
  assert.equal((await get("https://shop.example.com/")).headers.get("cache-control"), "no-store, no-transform");
});

test("anything that is not a page keeps its headers", async () => {
  answer = () => new Response("a{}", { headers: { "content-type": "text/css", "cache-control": "max-age=60" } });
  assert.equal((await get("https://app.example.com/assets/app.css")).headers.get("cache-control"), "max-age=60");
});
