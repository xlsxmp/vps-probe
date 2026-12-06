import { Hub } from "./hub.js";
import PAGE from "./page.html";
import AGENT from "./agent.sh";
import INSTALL from "./install.sh";

export { Hub };

const enc = new TextEncoder();

function safeEq(a, b) {
  if (!a || !b) return false;
  const x = enc.encode(a);
  const y = enc.encode(b);
  if (x.length !== y.length) return false;
  return crypto.subtle.timingSafeEqual(x, y);
}

const json = (obj, status = 200) =>
  new Response(JSON.stringify(obj), {
    status,
    headers: { "content-type": "application/json", "cache-control": "no-store" },
  });

const text = (body) =>
  new Response(body, {
    headers: { "content-type": "text/plain; charset=utf-8", "cache-control": "no-store" },
  });

export default {
  async fetch(req, env) {
    const url = new URL(req.url);
    const p = url.pathname;

    // 静态资源
    if (p === "/") {
      return new Response(PAGE, { headers: { "content-type": "text/html; charset=utf-8" } });
    }
    if (p === "/agent.sh") return text(AGENT);
    if (p === "/install.sh") return text(INSTALL.replaceAll("__SERVER_URL__", url.origin));

    if (!p.startsWith("/api/")) return new Response("Not found", { status: 404 });

    const stub = env.HUB.get(env.HUB.idFromName("main"));

    // 探针上报：Bearer AGENT_TOKEN
    if (p === "/api/report") {
      if (req.method !== "POST") return json({ error: "method not allowed" }, 405);
      const auth = (req.headers.get("authorization") || "").replace(/^Bearer\s+/i, "");
      if (!safeEq(auth, env.AGENT_TOKEN || "")) return json({ error: "unauthorized" }, 401);
      // 把 Cloudflare 识别的来源国家传给 Durable Object（覆盖客户端自带的同名请求头）
      const h = new Headers(req.headers);
      h.set("x-country", req.cf?.country || req.headers.get("cf-ipcountry") || "");
      return stub.fetch(new Request(req, { headers: h }));
    }

    // 面板访问：x-password = ADMIN_PASSWORD
    const admin = safeEq(req.headers.get("x-password") || "", env.ADMIN_PASSWORD || "");

    if (p === "/api/state" && req.method === "GET") {
      if (!admin && env.PUBLIC_VIEW !== "true") return json({ error: "unauthorized" }, 401);
      const r = new Request(req);
      r.headers.set("x-admin", admin ? "1" : "0");
      return stub.fetch(r);
    }

    if (p === "/api/server" && req.method === "DELETE") {
      if (!admin) return json({ error: "unauthorized" }, 401);
      return stub.fetch(req);
    }

    return json({ error: "not found" }, 404);
  },
};
