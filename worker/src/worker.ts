import offlinePage from "./offline.html";

export interface Env {
  DOMAIN: string;
  WORKER_SECRET: string;
  SETTINGS: KVNamespace;
}

// The app trusts these headers, so a visitor's own copies are always removed.
const SECRET_HEADER = "x-pumphouse-worker";
const ADDRESS_HEADER = "x-pumphouse-address";

function redirect(url: URL): Response {
  return new Response(null, {
    status: 301,
    headers: { location: url.toString(), "cache-control": "public, max-age=3600" },
  });
}

// A setting that is missing or cannot be read counts as offline.
async function isOnline(env: Env): Promise<boolean> {
  try {
    return (await env.SETTINGS.get("state", { cacheTtl: 60 })) === "online";
  } catch {
    return false;
  }
}

function offline(method: string): Response {
  return new Response(method === "HEAD" ? null : offlinePage, {
    status: 503,
    headers: {
      "content-type": "text/html; charset=utf-8",
      "cache-control": "no-store",
      "retry-after": "300",
      "content-security-policy": "default-src 'none'; style-src 'unsafe-inline'; frame-ancestors 'none'",
      "x-content-type-options": "nosniff",
    },
  });
}

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    const url = new URL(request.url);

    if (url.hostname === env.DOMAIN) {
      url.protocol = "https:";
      url.hostname = `www.${env.DOMAIN}`;
      return redirect(url);
    }
    if (url.protocol === "http:") {
      url.protocol = "https:";
      return redirect(url);
    }
    if (!(await isOnline(env))) return offline(request.method);

    const headers = new Headers(request.headers);
    headers.delete(SECRET_HEADER);
    headers.delete(ADDRESS_HEADER);
    if (url.hostname === `app.${env.DOMAIN}`) {
      headers.set(SECRET_HEADER, env.WORKER_SECRET);
      headers.set(ADDRESS_HEADER, request.headers.get("cf-connecting-ip") ?? "unknown");
    }
    return fetch(new Request(request, { headers, redirect: "manual" }));
  },
} satisfies ExportedHandler<Env>;
