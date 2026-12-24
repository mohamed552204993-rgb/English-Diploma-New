// English Diploma TTS proxy: Google translate_tts rejects browser requests
// carrying our site Referer (404, verified 2026-12-24). Fetch server-side
// (no Referer) and stream audio/mpeg back with CORS.
const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Methods": "GET, OPTIONS",
  "Access-Control-Allow-Headers": "authorization, apikey, content-type",
};
const LANGS = new Set(["en-US","en-GB","en","ar","ar-SA"]);
Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response(null, { headers: cors });
  if (req.method !== "GET") return new Response("method_not_allowed", { status: 405, headers: cors });
  const u = new URL(req.url);
  const text = (u.searchParams.get("text") || "").trim();
  const lang = u.searchParams.get("lang") || "en-US";
  const rate = Math.min(1.5, Math.max(0.3, parseFloat(u.searchParams.get("rate") || "0.85") || 0.85));
  if (!text || text.length > 200) return new Response("invalid_text", { status: 400, headers: cors });
  if (!LANGS.has(lang)) return new Response("invalid_lang", { status: 400, headers: cors });
  const src = "https://translate.google.com/translate_tts?ie=UTF-8&client=tw-ob&tl=" +
    encodeURIComponent(lang) + "&q=" + encodeURIComponent(text);
  try {
    const r = await fetch(src, { headers: { "User-Agent": "Mozilla/5.0" } });
    if (!r.ok || !r.body) return new Response("tts_upstream_" + r.status, { status: 502, headers: cors });
    return new Response(r.body, { headers: { ...cors, "Content-Type": "audio/mpeg", "Cache-Control": "public, max-age=86400", "X-TTS-Rate": String(rate) } });
  } catch { return new Response("tts_fetch_failed", { status: 502, headers: cors }); }
});
