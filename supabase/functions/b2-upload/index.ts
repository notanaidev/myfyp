// Signs direct browser uploads to Backblaze B2 so video files never pass through Supabase.
// Secrets: B2_KEY_ID, B2_APP_KEY, B2_BUCKET, B2_ENDPOINT (e.g. s3.us-west-004.backblazeb2.com)
import { AwsClient } from "npm:aws4fetch@1.0.20";
import { createClient } from "npm:@supabase/supabase-js@2";
import { createHash } from "node:crypto";

const env = Deno.env.toObject();
const aws = new AwsClient({
  accessKeyId: env.B2_KEY_ID,
  secretAccessKey: env.B2_APP_KEY,
  service: "s3",
  region: env.B2_ENDPOINT.split(".")[1],
});
const base = `https://${env.B2_ENDPOINT}/${env.B2_BUCKET}`;
const EXT: Record<string, string> = { "video/mp4": "mp4", "video/webm": "webm", "video/quicktime": "mov", "image/jpeg": "jpg" };
const MAX_VIDEO = 1024 ** 3, MAX_IMAGE = 10 * 1024 ** 2;

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, apikey, content-type, x-client-info",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors, "content-type": "application/json" } });

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  const body = await req.json().catch(() => ({}));

  // One-time setup: let browsers PUT to signed URLs. Idempotent, fixed rules, so no auth needed.
  if (body.action === "setup") {
    const xml = "<CORSConfiguration><CORSRule><AllowedOrigin>*</AllowedOrigin>" +
      "<AllowedMethod>GET</AllowedMethod><AllowedMethod>HEAD</AllowedMethod><AllowedMethod>PUT</AllowedMethod>" +
      "<AllowedHeader>content-type</AllowedHeader><AllowedHeader>range</AllowedHeader>" +
      "<MaxAgeSeconds>86400</MaxAgeSeconds></CORSRule></CORSConfiguration>";
    const md5 = createHash("md5").update(xml).digest("base64");
    const r = await aws.fetch(`${base}?cors`, { method: "PUT", body: xml, headers: { "content-md5": md5 } });
    return json({ ok: r.ok, status: r.status, detail: r.ok ? "CORS rules set." : await r.text() }, r.ok ? 200 : 502);
  }

  const supa = createClient(env.SUPABASE_URL, env.SUPABASE_ANON_KEY);
  const token = (req.headers.get("authorization") || "").replace(/^Bearer /i, "");
  const { data: { user } } = await supa.auth.getUser(token);
  if (!user) return json({ error: "Sign in to upload." }, 401);

  if (body.action === "sign") {
    const type = String(body.type || ""), size = Number(body.size);
    const max = type.startsWith("image/") ? MAX_IMAGE : MAX_VIDEO;
    if (!EXT[type] || !(size > 0 && size <= max)) return json({ error: "Unsupported file type or size." }, 400);
    const path = `${user.id}/b2-${crypto.randomUUID()}.${EXT[type]}`;
    // Type and size are signed, so the URL only accepts exactly this file; it expires in 15 minutes.
    const signed = await aws.sign(`${base}/${path}?X-Amz-Expires=900`, {
      method: "PUT",
      headers: { "content-type": type, "content-length": String(size) },
      aws: { signQuery: true, allHeaders: true },
    });
    return json({ url: signed.url, path });
  }

  if (body.action === "delete") {
    const path = String(body.path || "");
    if (!/^[0-9a-f-]{36}\/b2-[0-9a-f-]{36}\.(mp4|webm|mov|jpg)$/.test(path) || !path.startsWith(user.id + "/")) {
      return json({ error: "Not your file." }, 403);
    }
    const r = await aws.fetch(`${base}/${path}`, { method: "DELETE" });
    return json({ ok: r.ok }, r.ok ? 200 : 502);
  }

  return json({ error: "Unknown action." }, 400);
});
