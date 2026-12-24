// English Diploma TTS.
// Primary (when secret GOOGLE_TTS_API_KEY is set): Google Cloud
// Text-to-Speech natural Neural2 voices, generated server-side.
// Fallback: Google translate_tts proxy (it rejects browser requests
// carrying our site Referer with 404, verified 2026-12-24; fetching
// server-side sends no Referer). Nothing breaks before the key exists:
// without the secret, or if Cloud TTS fails, translate_tts answers.
//
// Caching: the same text+lang+voice+rate always produces the same audio,
// so responses carry a one-year immutable Cache-Control plus a
// deterministic ETag. Browsers/CDN reuse the file instead of asking
// again, so each phrase is generated (and billed) once.
const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Methods": "GET, OPTIONS",
  "Access-Control-Allow-Headers": "authorization, apikey, content-type, if-none-match",
  "Access-Control-Expose-Headers": "x-tts-engine, etag",
};
const LANGS = new Set(["en-US", "en-GB", "en", "ar", "ar-SA"]);
// Natural voices per language. The app asks for voice=female|male
// (dialogue speakers); anything else uses the female default.
const VOICES: Record<string, { female: string; male: string; code: string }> = {
  "en-US": { female: "en-US-Neural2-F", male: "en-US-Neural2-D", code: "en-US" },
  "en": { female: "en-US-Neural2-F", male: "en-US-Neural2-D", code: "en-US" },
  "en-GB": { female: "en-GB-Neural2-C", male: "en-GB-Neural2-B", code: "en-GB" },
  "ar": { female: "ar-XA-Wavenet-A", male: "ar-XA-Wavenet-B", code: "ar-XA" },
  "ar-SA": { female: "ar-XA-Wavenet-A", male: "ar-XA-Wavenet-B", code: "ar-XA" },
};
const CACHE = "public, max-age=31536000, immutable";

async function etagFor(parts: string[]): Promise<string> {
  const data = new TextEncoder().encode(parts.join("|"));
  const hash = await crypto.subtle.digest("SHA-256", data);
  const hex = [...new Uint8Array(hash)].map((b) => b.toString(16).padStart(2, "0")).join("");
  return '"' + hex.slice(0, 32) + '"';
}

function base64ToBytes(b64: string): Uint8Array {
  const bin = atob(b64);
  const bytes = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
  return bytes;
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response(null, { headers: cors });
  if (req.method !== "GET") return new Response("method_not_allowed", { status: 405, headers: cors });
  const u = new URL(req.url);
  const text = (u.searchParams.get("text") || "").trim();
  const lang = u.searchParams.get("lang") || "en-US";
  const rate = Math.min(1.5, Math.max(0.3, parseFloat(u.searchParams.get("rate") || "0.85") || 0.85));
  const voiceKind = u.searchParams.get("voice") === "male" ? "male" : "female";
  if (!text || text.length > 200) return new Response("invalid_text", { status: 400, headers: cors });
  if (!LANGS.has(lang)) return new Response("invalid_lang", { status: 400, headers: cors });

  const key = (Deno.env.get("GOOGLE_TTS_API_KEY") || "").trim();
  const voice = VOICES[lang];
  const etag = await etagFor([key ? "natural" : "translate", lang, voice[voiceKind], String(rate), text]);
  if (req.headers.get("if-none-match") === etag) {
    return new Response(null, { status: 304, headers: { ...cors, "Cache-Control": CACHE, ETag: etag } });
  }

  if (key) {
    try {
      const r = await fetch(
        "https://texttospeech.googleapis.com/v1/text:synthesize?key=" + encodeURIComponent(key),
        {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({
            input: { text },
            voice: { languageCode: voice.code, name: voice[voiceKind] },
            audioConfig: { audioEncoding: "MP3", speakingRate: rate },
          }),
        },
      );
      if (r.ok) {
        const j = await r.json();
        if (j && typeof j.audioContent === "string" && j.audioContent.length > 100) {
          return new Response(base64ToBytes(j.audioContent), {
            headers: {
              ...cors,
              "Content-Type": "audio/mpeg",
              "Cache-Control": CACHE,
              ETag: etag,
              "X-TTS-Engine": "natural",
              "X-TTS-Voice": voice[voiceKind],
            },
          });
        }
      }
      // Upstream failed (quota, key, voice): fall through to translate_tts
      // so students still hear audio. Log status only, never the key.
      console.error("cloud_tts_failed", r.status);
    } catch (e) {
      console.error("cloud_tts_error", String(e).slice(0, 120));
    }
  }

  const src = "https://translate.google.com/translate_tts?ie=UTF-8&client=tw-ob&tl=" +
    encodeURIComponent(lang) + "&q=" + encodeURIComponent(text);
  try {
    const r = await fetch(src, { headers: { "User-Agent": "Mozilla/5.0" } });
    if (!r.ok || !r.body) return new Response("tts_upstream_" + r.status, { status: 502, headers: cors });
    return new Response(r.body, {
      headers: {
        ...cors,
        "Content-Type": "audio/mpeg",
        "Cache-Control": CACHE,
        ETag: etag,
        "X-TTS-Engine": "translate",
        "X-TTS-Rate": String(rate),
      },
    });
  } catch { return new Response("tts_fetch_failed", { status: 502, headers: cors }); }
});
