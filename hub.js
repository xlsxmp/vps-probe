// 单例 Durable Object：保存所有服务器的最新状态与近 1 小时历史
const OFFLINE_MS = 90_000; // 超过 90s 未上报视为离线（默认上报间隔 30s）
const HIST_STEP = 30_000; // 历史点间隔 30s
const HIST_MAX = 120; // 最多 120 点 = 1 小时
const SAVE_EVERY = 60_000; // 最多每分钟落盘一次

const json = (obj, status = 200) =>
  new Response(JSON.stringify(obj), {
    status,
    headers: { "content-type": "application/json", "cache-control": "no-store" },
  });

const num = (v) => (Number.isFinite(+v) ? +v : 0);

export class Hub {
  constructor(ctx, env) {
    this.ctx = ctx;
    this.env = env;
    this.servers = null;
    this.lastSave = 0;
    this.alarmArmed = false;
  }

  async load() {
    if (!this.servers) {
      this.servers = (await this.ctx.storage.get("servers")) || {};
    }
  }

  async save() {
    this.lastSave = Date.now();
    await this.ctx.storage.put("servers", this.servers);
  }

  async fetch(req) {
    await this.load();
    const url = new URL(req.url);

    if (req.method === "POST" && url.pathname === "/api/report") return this.report(req);

    if (req.method === "GET" && url.pathname === "/api/state") {
      return this.state(req.headers.get("x-admin") === "1");
    }

    if (req.method === "DELETE" && url.pathname === "/api/server") {
      const id = url.searchParams.get("id");
      if (id && this.servers[id]) {
        delete this.servers[id];
        await this.save();
      }
      return json({ ok: true });
    }

    return json({ error: "not found" }, 404);
  }

  async report(req) {
    let d;
    try {
      d = await req.json();
    } catch {
      return json({ error: "bad json" }, 400);
    }
    const id = String(d?.id || "").slice(0, 64);
    if (!id || typeof d.stats !== "object" || d.stats === null) {
      return json({ error: "bad payload" }, 400);
    }

    const now = Date.now();
    const isNew = !this.servers[id];
    const s = (this.servers[id] ??= { id, hist: [], online: true, since: now });
    const wasOffline = !isNew && s.online === false;

    s.name = String(d.name || id).slice(0, 64);
    // 仅当 SHOW_IP="true" 时才记录 IP，默认不记录
    s.ip = this.env.SHOW_IP === "true" ? req.headers.get("CF-Connecting-IP") || "" : "";
    s.country = (req.headers.get("x-country") || "").toUpperCase().slice(0, 2);
    s.last = now;
    s.online = true;
    s.stats = d.stats;

    const st = d.stats;
    const lastPt = s.hist[s.hist.length - 1];
    if (!lastPt || now - lastPt[0] >= HIST_STEP) {
      const memPct = st.mem?.total > 0 ? (st.mem.used / st.mem.total) * 100 : 0;
      s.hist.push([now, num(st.cpu), +memPct.toFixed(1), num(st.net?.rx_rate), num(st.net?.tx_rate)]);
      if (s.hist.length > HIST_MAX) s.hist.shift();
    }

    if (isNew || wasOffline || now - this.lastSave > SAVE_EVERY) await this.save();
    if (wasOffline) this.ctx.waitUntil(this.notify(`🟢 ${s.name} 已恢复在线`));

    if (!this.alarmArmed) {
      if (!(await this.ctx.storage.getAlarm())) await this.ctx.storage.setAlarm(now + 30_000);
      this.alarmArmed = true;
    }
    return json({ ok: true });
  }

  state(admin) {
    const now = Date.now();
    const servers = Object.values(this.servers).map((s) => ({
      id: s.id,
      name: s.name,
      online: s.online && now - s.last < OFFLINE_MS,
      last: s.last,
      since: s.since,
      country: s.country,
      ip: admin && this.env.SHOW_IP === "true" && s.ip ? s.ip : undefined,
      stats: s.stats,
      hist: s.hist,
    }));
    return json({ now, servers });
  }

  // 定时检查离线并告警
  async alarm() {
    await this.load();
    this.alarmArmed = false;
    const now = Date.now();
    let changed = false;
    let anyOnline = false;

    for (const s of Object.values(this.servers)) {
      if (s.online && now - s.last > OFFLINE_MS) {
        s.online = false;
        changed = true;
        await this.notify(`🔴 ${s.name} 已离线`);
      }
      if (s.online) anyOnline = true;
    }

    if (changed) await this.save();
    if (anyOnline) {
      await this.ctx.storage.setAlarm(now + 30_000);
      this.alarmArmed = true;
    }
  }

  // 可选：Telegram 通知
  async notify(msg) {
    const { TG_BOT_TOKEN: token, TG_CHAT_ID: chat } = this.env;
    if (!token || !chat) return;
    try {
      await fetch(`https://api.telegram.org/bot${token}/sendMessage`, {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: JSON.stringify({ chat_id: chat, text: msg }),
      });
    } catch {}
  }
}
