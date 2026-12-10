// GIF search for myfyp comments. The app calls GET /gifs?q=&page=&cid=, this calls KLIPY with the
// secret key (env KLIPY_KEY) and returns KLIPY's JSON. No dependencies: Node 18+ has fetch built in.
const http = require("node:http");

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
module.exports = { klipyURL, server };
