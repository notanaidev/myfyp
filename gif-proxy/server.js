// 4leaf helper service. No dependencies: Node 18+ has fetch built in.
// GET /gifs?q=&page=&cid=  GIF search: calls KLIPY with the secret key (env KLIPY_KEY), returns KLIPY's JSON.
// GET /preview?url=        Link preview: reads a public web page's title, description and image (Open Graph).
const http = require("node:http");
const dns = require("node:dns").promises;
const net = require("node:net");

const KEY = (process.env.KLIPY_KEY || "").trim();
const PORT = process.env.PORT || 10000;
const ORIGINS = (process.env.ALLOWED_ORIGINS || "https://notanaidev.github.io").split(",").map((s) => s.trim());
const TTL = 5 * 60 * 1000; // identical searches within 5 minutes are served from memory to save the rate limit
const cache = new Map();

function klipyURL(query) {
  const q = String(query.get("q") || "").trim().slice(0, 100);
  const page = Math.min(Math.max(parseInt(query.get("page"), 10) || 1, 1), 50);
  const params = new URLSearchParams({ page: String(page), per_page: "24", rating: "pg-13" });
  // KLIPY asks for a per-user id; the app sends the signed-in user's id.
  const cid = String(query.get("cid") || "").replace(/[^a-zA-Z0-9-]/g, "").slice(0, 64);
  if (cid) params.set("customer_id", cid);
  if (q) params.set("q", q);
  return `https://api.klipy.com/api/v1/${encodeURIComponent(KEY)}/gifs/${q ? "search" : "trending"}?${params}`;
}

// ---------- Link previews ----------
// Only public http(s) pages: anything resolving to a private, loopback or link-local address is refused,
// checked again on every redirect, so this can't be used to reach internal services.
function privateIP(ip) {
  if (net.isIPv4(ip)) {
    const [a, b] = ip.split(".").map(Number);
    return a === 0 || a === 10 || a === 127 || a >= 224 || (a === 169 && b === 254) ||
      (a === 172 && b >= 16 && b <= 31) || (a === 192 && b === 168) || (a === 100 && b >= 64 && b <= 127);
  }
  const v = ip.toLowerCase();
  if (v.startsWith("::ffff:")) return privateIP(v.slice(7));
  return v === "::" || v === "::1" || /^f[cd]/.test(v) || /^fe[89ab]/.test(v);
}
async function publicURL(raw) {
  let u;
  try { u = new URL(raw); } catch { return null; }
  if (!/^https?:$/.test(u.protocol) || u.username || u.password) return null;
  if (u.port && u.port !== "80" && u.port !== "443") return null;
  const host = u.hostname.replace(/^\[|\]$/g, "");
  const addrs = net.isIP(host) ? [{ address: host }] : await dns.lookup(host, { all: true }).catch(() => []);
  if (!addrs.length || addrs.some((a) => privateIP(a.address))) return null;
  return u;
}
const UA = "Mozilla/5.0 (compatible; 4leafBot/1.0; +https://notanaidev.github.io/myfyp/)";
async function fetchPage(raw) {
  let next = raw;
  for (let hop = 0; hop < 4; hop++) {
    const u = await publicURL(next);
    if (!u) throw new Error("blocked");
    const r = await fetch(u, { redirect: "manual", signal: AbortSignal.timeout(6000),
      headers: { "User-Agent": UA, Accept: "text/html,application/xhtml+xml", "Accept-Language": "en" } });
    const loc = r.headers.get("location");
    if (r.status >= 300 && r.status < 400 && loc) { next = new URL(loc, u).href; continue; }
    if (!r.ok) throw new Error("status " + r.status);
    const type = r.headers.get("content-type") || "";
    if (!/text\/html|application\/xhtml/i.test(type)) { r.body?.cancel().catch(() => {}); return { url: u.href, type, html: "" }; }
    // The tags we need live in <head>: read at most 500 KB and stop once </head> has arrived.
    const reader = r.body.getReader(), dec = new TextDecoder();
    let html = "", bytes = 0;
    while (bytes < 500000) {
      const { done, value } = await reader.read();
      if (done) break;
      bytes += value.length; html += dec.decode(value, { stream: true });
      if (/<\/head>/i.test(html)) break;
    }
    reader.cancel().catch(() => {});
    return { url: u.href, type, html };
  }
  throw new Error("too many redirects");
}
const unescape = (s) => s.replace(/&(#x[0-9a-f]+|#\d+|amp|quot|apos|#39|lt|gt|nbsp);/gi, (m, e) => {
  e = e.toLowerCase();
  if (e[0] === "#") { const n = e[1] === "x" ? parseInt(e.slice(2), 16) : parseInt(e.slice(1), 10); return n > 0 && n < 0x110000 ? String.fromCodePoint(n) : ""; }
  return { amp: "&", quot: '"', apos: "'", "#39": "'", lt: "<", gt: ">", nbsp: " " }[e] ?? m;
});
function metaContent(html, names) {
  for (const n of names) {
    const tag = html.match(new RegExp(`<meta[^>]+(?:property|name)=["']${n}["'][^>]*>`, "i"))?.[0];
    const c = tag?.match(/content=["']([^"']*)["']/i)?.[1] ?? tag?.match(/content=([^\s>]+)/i)?.[1];
    if (c && c.trim()) return unescape(c).replace(/\s+/g, " ").trim();
  }
  return "";
}
function parsePreview(page) {
  const { url, type, html } = page;
  if (/^image\//i.test(type)) return { url, title: "", description: "", image: url, site: new URL(url).hostname };
  const title = metaContent(html, ["og:title", "twitter:title"]) ||
    unescape((html.match(/<title[^>]*>([^<]*)<\/title>/i)?.[1] || "").replace(/\s+/g, " ").trim());
  let image = metaContent(html, ["og:image:secure_url", "og:image", "twitter:image", "twitter:image:src"]);
  try { image = image ? new URL(image, url).href : ""; } catch { image = ""; }
  if (image && !/^https?:/i.test(image)) image = "";
  return {
    url,
    title: title.slice(0, 200),
    description: metaContent(html, ["og:description", "twitter:description", "description"]).slice(0, 300),
    image,
    site: (metaContent(html, ["og:site_name", "application-name"]) || new URL(url).hostname.replace(/^www\./, "")).slice(0, 80),
  };
}
// YouTube and TikTok block server-side page reads, but publish official oEmbed previews.
const OEMBED = [
  [/^(www\.|m\.|music\.)?youtube\.com$|^youtu\.be$/i, "https://www.youtube.com/oembed?format=json&url=", "YouTube"],
  [/^(www\.|m\.|vm\.|vt\.)?tiktok\.com$/i, "https://www.tiktok.com/oembed?url=", "TikTok"],
];
async function oembed(raw) {
  let host;
  try { host = new URL(raw).hostname; } catch { return null; }
  const hit = OEMBED.find(([re]) => re.test(host));
  if (!hit) return null;
  const r = await fetch(hit[1] + encodeURIComponent(raw), { signal: AbortSignal.timeout(6000), headers: { "User-Agent": UA } });
  if (!r.ok) return null;
  const j = await r.json();
  const image = /^https:\/\//.test(j.thumbnail_url || "") ? j.thumbnail_url : "";
  return { url: raw, title: String(j.title || "").slice(0, 200), description: j.author_name ? String(j.author_name).slice(0, 300) : "", image, site: hit[2] };
}
const previewCache = new Map();
async function preview(raw) {
  const hit = previewCache.get(raw);
  if (hit && Date.now() - hit.at < (hit.ok ? 6 * 3600e3 : 10 * 60e3)) return hit;
  let entry;
  try { entry = { ok: true, data: (await oembed(raw).catch(() => null)) || parsePreview(await fetchPage(raw)) }; }
  catch { entry = { ok: false, data: null }; }
  entry.at = Date.now();
  if (previewCache.size > 1000) previewCache.delete(previewCache.keys().next().value);
  previewCache.set(raw, entry);
  return entry;
}

function send(res, status, headers, body) {
  res.writeHead(status, headers);
  res.end(body);
}

const server = http.createServer(async (req, res) => {
  const origin = req.headers.origin;
  const cors = {
    "Access-Control-Allow-Origin": ORIGINS.includes(origin) ? origin : ORIGINS[0],
    "Access-Control-Allow-Methods": "GET, OPTIONS",
    Vary: "Origin",
  };
  const url = new URL(req.url, "http://localhost");
  if (req.method === "OPTIONS") return send(res, 204, cors, "");
  if (url.pathname === "/health") return send(res, 200, cors, "ok");
  if (url.pathname === "/preview" && req.method === "GET") {
    const raw = String(url.searchParams.get("url") || "").slice(0, 2000);
    if (!/^https?:\/\//i.test(raw)) return send(res, 400, { ...cors, "Content-Type": "application/json" }, '{"error":"url must be http(s)"}');
    const p = await preview(raw);
    return send(res, p.ok ? 200 : 422, { ...cors, "Content-Type": "application/json", "Cache-Control": p.ok ? "public, max-age=21600" : "public, max-age=600" },
      JSON.stringify(p.ok ? p.data : { error: "No preview" }));
  }
  if (url.pathname !== "/gifs" || req.method !== "GET") return send(res, 404, cors, "");
  if (!KEY) return send(res, 503, { ...cors, "Content-Type": "application/json" }, '{"error":"KLIPY_KEY is not set"}');

  const target = klipyURL(url.searchParams);
  const cacheKey = target.replace(/customer_id=[^&]*&?/, "");
  const hit = cache.get(cacheKey);
  if (hit && Date.now() - hit.at < TTL) {
    return send(res, 200, { ...cors, "Content-Type": "application/json", "X-Cache": "hit" }, hit.body);
  }
  try {
    const r = await fetch(target);
    const body = await r.text();
    if (r.ok) {
      if (cache.size > 500) cache.delete(cache.keys().next().value);
      cache.set(cacheKey, { at: Date.now(), body });
    }
    send(res, r.status, { ...cors, "Content-Type": "application/json", "Cache-Control": "public, max-age=300" }, body);
  } catch {
    send(res, 502, { ...cors, "Content-Type": "application/json" }, '{"error":"The GIF library could not be reached"}');
  }
});

if (require.main === module) server.listen(PORT, () => console.log(`myfyp-gifs on :${PORT}`));
module.exports = { klipyURL, server, privateIP, publicURL, parsePreview };
