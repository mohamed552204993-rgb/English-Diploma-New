// English Diploma TTS with a permanent server-side audio cache.
//
// Every phrase is generated ONCE, stored in the public Supabase
// Storage bucket "tts-audio" (project seerwlfzfbiunhghynch), and
// then served from storage to every student forever after. The
// bucket is created automatically on first use via the Storage API
// with the SUPABASE_URL / SUPABASE_SERVICE_ROLE_KEY env vars that
// Supabase injects into every edge function; no manual setup and
// no storage policies are needed (service role bypasses RLS for
// read/write here, public=true makes objects publicly readable).
//
// Storage key: v1/<voice>-<engine>/<sha256(lang|voice|text)>.mp3
// with the language normalized (en-US/en-GB/en -> "en", so British
// requests share the same Ruth/Stephen audio; ar/ar-SA -> "ar")
// and .wav for Arabic. Normal audio is generated at one fixed pace
// (Generative SSML prosody 90%, Neural plain text, Arabic Gemini
// fixed style). pace=slow generates a separate NATURAL slow variant
// (Generative prosody 50% = 0.55x of the 90% pace, Neural SSML word
// breaks, Arabic slower style), stored under a -slow key, so slow
// playback is clear speech instead of a stretched clip.
//
// English is Amazon Polly ONLY (Generative Ruth/Stephen mains,
// Neural age voices Ivy/Justin/Kimberly/Kevin/Joanna/Matthew;
// Neural rejects SSML prosody, so Neural is always plain text).
// There are deliberately no Gemini/Cloud/translate fallbacks for
// English any more: a Polly failure returns 502 instead of a
// different voice that could then be cached permanently.
// Arabic is Gemini TTS natural voice (Kore female / Charon male)
// via the AI_API_KEY secret shared with ai-tutor, cached the same
// way. A Gemini failure also returns 502.
//
// Abuse protection (security phase 1, P0-5): stored audio stays free
// for everyone (guests learn with the full stored curriculum, no
// auth). NOVEL text generation (cache miss = paid Polly/Gemini call)
// is account-only and runs through this order:
//   1. canonical text (NFKC, no zero-width chars, collapsed spaces)
//   2. caller identity: signed ticket &tk= from ed_tts_ticket()
//      (confirmed accounts, valid through today+tomorrow UTC) or a
//      verified Bearer JWT of a confirmed account; guests get 403
//      tts_auth_required for novel text only
//   3. rate limit: 120/hour/user + 1000/day global (local + DB);
//      a limiter outage fails closed (503 tts_guard_unavailable)
//   4. monthly chars cap per engine, reserved before the paid call
//      (ed_tts_monthly_reserve): Generative 100k, Neural 1M, Gemini
//      300k, tunable in app_settings tts_cap_<kind>; kill switch
//      app_settings.tts_gen_enabled = 0 stops all novel generation
//   5. the reserved characters are refunded when the paid call fails
//      or the clip could not be stored
// Stored clips stay free forever; when the monthly cap is used, novel
// English slow requests return 429 slow_cap (the client plays the
// normal clip stretched 0.55) and other novel requests 429
// tts_monthly_cap until next month.
//
// Cache hits carry X-TTS-Engine: stored; fresh generations carry
// polly-generative / polly / gemini. Only stored audio gets the
// one-year immutable Cache-Control; a fresh clip that could not be
// stored is served once with no-store. Stored uploads never overwrite
// an existing object (409 = already stored).
const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Methods": "GET, OPTIONS",
  "Access-Control-Allow-Headers": "authorization, apikey, content-type, if-none-match",
  "Access-Control-Expose-Headers": "x-tts-engine, x-tts-voice, etag",
};
const LANGS = new Set(["en-US", "en-GB", "en", "ar", "ar-SA"]);
const GEMINI_MODELS = ["gemini-3.8-flash-tts", "gemini-3.8-flash-lite-tts"];
// Gemini prebuilt voices are language-independent; accent is guided
// by the style annotation below.
const GEMINI_VOICES = { female: "Kore", male: "Charon" };
const CACHE = "public, max-age=31536000, immutable";
const BUCKET = "tts-audio";

function base64ToBytes(b64: string): Uint8Array {
  const bin = atob(b64.replace(/\s+/g, ""));
  const bytes = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
  return bytes;
}

// Wrap headerless 16-bit mono PCM in a WAV container.
function pcmToWav(pcm: Uint8Array, sampleRate: number): Uint8Array {
  const out = new Uint8Array(44 + pcm.length);
  const v = new DataView(out.buffer);
  const tag = (off: number, s: string) => {
    for (let i = 0; i < s.length; i++) out[off + i] = s.charCodeAt(i);
  };
  tag(0, "RIFF");
  v.setUint32(4, 36 + pcm.length, true);
  tag(8, "WAVE");
  tag(12, "fmt ");
  v.setUint32(16, 16, true);
  v.setUint16(20, 1, true); // PCM
  v.setUint16(22, 1, true); // mono
  v.setUint32(24, sampleRate, true);
  v.setUint32(28, sampleRate * 2, true);
  v.setUint16(32, 2, true);
  v.setUint16(34, 16, true);
  tag(36, "data");
  v.setUint32(40, pcm.length, true);
  out.set(pcm, 44);
  return out;
}

// Pull base64 audio out of either response shape: Interactions API
// (steps[].content[] type=audio) or generateContent
// (candidates[].content.parts[].inlineData).
function extractAudio(j: unknown): { data: string; mime: string } | null {
  const root = j as Record<string, unknown> | null;
  if (!root || typeof root !== "object") return null;
  const steps = root.steps;
  if (Array.isArray(steps)) {
    for (let i = steps.length - 1; i >= 0; i--) {
      const content = (steps[i] as Record<string, unknown>)?.content;
      if (!Array.isArray(content)) continue;
      for (let k = content.length - 1; k >= 0; k--) {
        const c = content[k] as Record<string, unknown>;
        if (c?.type === "audio" && typeof c.data === "string" && c.data.length > 100) {
          return { data: c.data, mime: String(c.mime_type || c.mimeType || "audio/wav") };
        }
      }
    }
  }
  const candidates = root.candidates;
  if (Array.isArray(candidates)) {
    for (const cand of candidates) {
      const parts = (cand as Record<string, unknown>)?.content as
        | Record<string, unknown>
        | undefined;
      const list = parts?.parts;
      if (!Array.isArray(list)) continue;
      for (const part of list) {
        const inline = (part as Record<string, unknown>)?.inlineData as
          | Record<string, unknown>
          | undefined;
        if (inline && typeof inline.data === "string" && inline.data.length > 100) {
          return { data: inline.data, mime: String(inline.mimeType || "audio/wav") };
        }
      }
    }
  }
  return null;
}

function audioResponse(
  bytes: Uint8Array,
  mime: string,
  etag: string,
  engine: string,
  voice: string,
  stored = true,
): Response {
  return new Response(bytes, {
    headers: {
      ...cors,
      "Content-Type": mime,
      // P0-5: only audio that is safely in the permanent store may be
      // cached for a year; a freshly generated clip that could not be
      // stored is served once with no-store so a transient storage
      // error never pins an un-stored clip in browser caches.
      "Cache-Control": stored ? CACHE : "no-store",
      ETag: etag,
      "X-TTS-Engine": engine,
      "X-TTS-Voice": voice,
      "X-TTS-Stored": stored ? "1" : "0",
    },
  });
}

function hex(bytes: Uint8Array): string {
  return [...bytes].map((b) => b.toString(16).padStart(2, "0")).join("");
}
async function sha256Hex(data: string): Promise<string> {
  return hex(new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(data))));
}

// --- Supabase Storage cache -------------------------------------
type StorageCfg = { url: string; key: string };

function storageCfg(): StorageCfg | null {
  const url = (Deno.env.get("SUPABASE_URL") || "").trim().replace(/\/+$/, "");
  const key = (Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") || "").trim();
  if (!url || !key) return null;
  return { url, key };
}

function storageHeaders(cfg: StorageCfg): Record<string, string> {
  return { apikey: cfg.key, Authorization: "Bearer " + cfg.key };
}

// Ensure the public bucket exists, once per isolate. The promise
// is cached so concurrent requests share one check; a failure
// clears the cache so the next request retries. Storage problems
// never fail the audio itself: generation still serves uncached.
let bucketReady: Promise<boolean> | null = null;
function ensureBucket(cfg: StorageCfg): Promise<boolean> {
  if (!bucketReady) {
    bucketReady = (async () => {
      try {
        const r = await fetch(`${cfg.url}/storage/v1/bucket/${BUCKET}`, {
          headers: storageHeaders(cfg),
          signal: AbortSignal.timeout(8000),
        });
        if (r.ok) {
          const bucket = await r.json().catch(() => null) as
            | { public?: boolean }
            | null;
          if (bucket && bucket.public !== true) {
            // Exists but private: flip it public per design. Reads
            // below use the service role either way, so a failed
            // update is logged, not fatal.
            const up = await fetch(`${cfg.url}/storage/v1/bucket/${BUCKET}`, {
              method: "PUT",
              headers: { ...storageHeaders(cfg), "Content-Type": "application/json" },
              body: JSON.stringify({ public: true }),
              signal: AbortSignal.timeout(8000),
            });
            if (!up.ok) console.error("tts_bucket_public_update_failed", up.status);
          }
          return true;
        }
        if (r.status !== 404) {
          console.error("tts_bucket_check_failed", r.status);
          return false;
        }
        const created = await fetch(`${cfg.url}/storage/v1/bucket`, {
          method: "POST",
          headers: { ...storageHeaders(cfg), "Content-Type": "application/json" },
          body: JSON.stringify({ id: BUCKET, name: BUCKET, public: true }),
          signal: AbortSignal.timeout(8000),
        });
        // 409: another isolate created it first; that is success.
        if (created.ok || created.status === 409) return true;
        console.error("tts_bucket_create_failed", created.status);
        return false;
      } catch (e) {
        console.error("tts_bucket_ensure_error", String(e).slice(0, 120));
        return false;
      }
    })();
    bucketReady.then((ok) => {
      if (!ok) bucketReady = null;
    });
  }
  return bucketReady;
}

async function storageDownload(cfg: StorageCfg, key: string): Promise<Uint8Array | null> {
  try {
    const r = await fetch(`${cfg.url}/storage/v1/object/${BUCKET}/${key}`, {
      headers: storageHeaders(cfg),
      signal: AbortSignal.timeout(8000),
    });
    if (r.status === 404) return null; // cache miss
    if (!r.ok) {
      console.error("tts_storage_download_failed", r.status);
      return null;
    }
    const bytes = new Uint8Array(await r.arrayBuffer());
    return bytes.length > 100 ? bytes : null;
  } catch (e) {
    console.error("tts_storage_download_error", String(e).slice(0, 120));
    return null;
  }
}

async function storageUpload(
  cfg: StorageCfg,
  key: string,
  bytes: Uint8Array,
  mime: string,
): Promise<boolean> {
  try {
    const r = await fetch(`${cfg.url}/storage/v1/object/${BUCKET}/${key}`, {
      method: "POST",
      headers: {
        ...storageHeaders(cfg),
        "Content-Type": mime,
        // P0-5: never overwrite an existing stored clip. The key is a
        // content hash, so an existing object is the same audio; a 409
        // (already exists) counts as stored.
        "cache-control": "max-age=31536000",
      },
      body: bytes,
      signal: AbortSignal.timeout(8000),
    });
    if (r.status === 409) return true;
    if (!r.ok) {
      console.error("tts_storage_upload_failed", r.status);
      return false;
    }
    return true;
  } catch (e) {
    console.error("tts_storage_upload_error", String(e).slice(0, 120));
    return false;
  }
}

// --- New-clip queue for the GitHub audio packs -------------------
// Every English clip that is generated for the first time and stored
// is also listed in ed_audio_new. The "audio-extra" GitHub workflow
// reads this list (ed_audio_new_list) and packs those clips so they
// reach the offline packs; failures here never block playback.
async function recordNewClip(
  cfg: StorageCfg,
  key: string,
  text: string,
  voice: string,
  slow: boolean,
): Promise<void> {
  try {
    const r = await fetch(`${cfg.url}/rest/v1/ed_audio_new?on_conflict=key`, {
      method: "POST",
      headers: {
        ...storageHeaders(cfg),
        "Content-Type": "application/json",
        Prefer: "resolution=merge-duplicates,return=minimal",
      },
      body: JSON.stringify({ key, text, voice, slow }),
      signal: AbortSignal.timeout(5000),
    });
    if (!r.ok) console.error("tts_new_queue_failed", r.status);
  } catch (e) {
    console.error("tts_new_queue_error", String(e).slice(0, 120));
  }
}
// --- Arabic: Gemini natural voice -------------------------------
// Fixed style at one fixed pace (rate is normalized away; the
// client adjusts playbackRate). The verbatim transcript stays in
// the part `text`; accent and pace go in that part's
// `speech_metadata.style`, never read aloud. The voice is
// generationConfig.speechConfig.voiceConfig.prebuiltVoiceConfig.
// voiceName with responseModalities ["AUDIO"] (documented Gemini
// 3.8 TTS schema). Do NOT use the Interactions annotations shape
// here: live deploy returned 400 Unknown name "speech_metadata"
// at 'generation_config' on 2026-12-25.
const ARABIC_STYLE =
  "clear Modern Standard Arabic pronunciation, speaking slowly and clearly for a language learner, natural friendly teacher pace";

async function geminiTts(
  key: string,
  text: string,
  voiceKind: "female" | "male",
  slow = false,
): Promise<{ bytes: Uint8Array; mime: string; voice: string } | null> {
  const voice = GEMINI_VOICES[voiceKind];
  // languageCode is left to auto-detection plus the style
  // direction (ar-XA is a Cloud TTS code, not sent here).
  const payload = JSON.stringify({
    contents: [{
      parts: [{ text, speech_metadata: { style: slow ? ARABIC_STYLE + ", at about half speed, very slow and extra clear" : ARABIC_STYLE } }],
    }],
    generationConfig: {
      responseModalities: ["AUDIO"],
      speechConfig: {
        voiceConfig: { prebuiltVoiceConfig: { voiceName: voice } },
      },
    },
  });
  for (const model of GEMINI_MODELS) {
    try {
      const r = await fetch(
        "https://generativelanguage.googleapis.com/v1beta/models/" +
          model + ":generateContent",
        {
          method: "POST",
          headers: { "Content-Type": "application/json", "x-goog-api-key": key },
          body: payload,
          signal: AbortSignal.timeout(8000),
        },
      );
      if (!r.ok) {
        // Quota/model errors: try the next model. Log status,
        // model and Google's error message only, never the key
        // or the text, so schema errors are diagnosable.
        const detail = (await r.text().catch(() => "")).slice(0, 300);
        console.error("gemini_tts_failed", model, r.status, detail);
        continue;
      }
      const found = extractAudio(await r.json());
      if (!found) {
        console.error("gemini_tts_no_audio", model);
        continue;
      }
      const raw = base64ToBytes(found.data);
      const mime = found.mime.toLowerCase();
      const isWav = raw.length > 44 &&
        String.fromCharCode(raw[0], raw[1], raw[2], raw[3]) === "RIFF";
      if (isWav || mime.includes("wav")) return { bytes: raw, mime: "audio/wav", voice };
      if (mime.includes("mpeg") || mime.includes("mp3")) {
        return { bytes: raw, mime: "audio/mpeg", voice };
      }
      // Headerless PCM (audio/l16): wrap so browsers can play it.
      const rateMatch = mime.match(/rate=(\d+)/);
      const sampleRate = rateMatch ? parseInt(rateMatch[1], 10) : 24000;
      return { bytes: pcmToWav(raw, sampleRate), mime: "audio/wav", voice };
    } catch (e) {
      console.error("gemini_tts_error", model, String(e).slice(0, 120));
      // A timeout would eat the app's whole fetch budget; do not
      // start a second model call after one.
      if (String(e).includes("Timeout") || String(e).includes("Abort")) return null;
    }
  }
  return null;
}

// --- English: Amazon Polly only ---------------------------------
type PollyVoice = {
  voice: string;
  engine: "neural" | "generative";
};
// Voice parameter -> Polly voice. Mains are Generative (Ruth /
// Stephen); age voices are Neural, the only Polly engine with
// child voices. Elders are plain Joanna/Matthew: Neural rejects
// SSML prosody (pitch and rate alike), so Neural requests below
// always send plain text. Aliases sharing a voice+engine share
// one stored file (female = female2, elder-female = neural-female).
const POLLY_VOICE_MAP: Record<string, PollyVoice> = {
  "female": { voice: "Ruth", engine: "generative" },
  "male": { voice: "Stephen", engine: "generative" },
  "female2": { voice: "Ruth", engine: "generative" },
  "male2": { voice: "Stephen", engine: "generative" },
  "neural-female": { voice: "Joanna", engine: "neural" },
  "neural-male": { voice: "Matthew", engine: "neural" },
  "child-female": { voice: "Ivy", engine: "neural" },
  "child-male": { voice: "Justin", engine: "neural" },
  "youth-female": { voice: "Kimberly", engine: "neural" },
  "youth-male": { voice: "Kevin", engine: "neural" },
  "elder-female": { voice: "Joanna", engine: "neural" },
  "elder-male": { voice: "Matthew", engine: "neural" },
  // Distinct fixed character voices (Mohammed 2027-01-02): each named
  // character keeps one stable voice inside its gender/age category.
  // Storage keys use the real Polly voice name, so variants never
  // overwrite correct existing clips.
  "female-danielle": { voice: "Danielle", engine: "generative" },
  "female-salli": { voice: "Salli", engine: "generative" },
  "female-tiffany": { voice: "Tiffany", engine: "generative" },
  "male-nate": { voice: "Nate", engine: "generative" },
  "male-kenneth": { voice: "Kenneth", engine: "generative" },
  "male-matthew": { voice: "Matthew", engine: "generative" },
  "child-female-kimberly": { voice: "Kimberly", engine: "neural" },
  "child-male-kevin": { voice: "Kevin", engine: "neural" },
  "youth-female-kendra": { voice: "Kendra", engine: "neural" },
  "youth-male-joey": { voice: "Joey", engine: "neural" },
  "elder-female-danielle": { voice: "Danielle", engine: "generative" },
  "elder-male-gregory": { voice: "Gregory", engine: "neural" },
};
const POLLY_REGION = "us-east-1";

async function hmac(key: Uint8Array, data: string): Promise<Uint8Array> {
  const k = await crypto.subtle.importKey("raw", key, { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  return new Uint8Array(await crypto.subtle.sign("HMAC", k, new TextEncoder().encode(data)));
}
function xmlEscape(t: string): string {
  return t.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;").replace(/'/g, "&apos;");
}

async function pollyTts(
  accessKey: string,
  secretKey: string,
  text: string,
  spec: PollyVoice,
  plainText = false,
  slow = false,
): Promise<{ bytes: Uint8Array; mime: string; voice: string; plainFallback: boolean } | null> {
  const voice = spec.voice;
  const engine = spec.engine;
  // Normal pace: Generative SSML prosody 90%; Neural plain text
  // (Neural rejects prosody). Slow pace (pace=slow, natural slow
  // speech instead of client-side stretching): Generative prosody
  // 50% (0.55x of the 90% pace); Neural SSML word breaks, which
  // Neural accepts, giving clear slower speech.
  const useSsml = !plainText && (engine === "generative" || slow);
  const ssml = engine === "generative"
    ? `<speak><prosody rate="${slow ? "50%" : "90%"}">${xmlEscape(text)}</prosody></speak>`
    : `<speak>${text.split(/\s+/).map((w) =>
        xmlEscape(w) + (/[.!?]$/.test(w) ? '<break time="350ms"/>' : '<break time="170ms"/>')
      ).join(" ")}</speak>`;
  const body = JSON.stringify({
    Engine: engine,
    LanguageCode: "en-US",
    OutputFormat: "mp3",
    SampleRate: "24000",
    Text: useSsml ? ssml : text,
    TextType: useSsml ? "ssml" : "text",
    VoiceId: voice,
  });
  const host = `polly.${POLLY_REGION}.amazonaws.com`;
  const now = new Date();
  const amzDate = now.toISOString().replace(/[:-]|\.\d{3}/g, "");
  const dateStamp = amzDate.slice(0, 8);
  const payloadHash = await sha256Hex(body);
  const canonicalHeaders =
    `content-type:application/json\nhost:${host}\nx-amz-content-sha256:${payloadHash}\nx-amz-date:${amzDate}\n`;
  const signedHeaders = "content-type;host;x-amz-content-sha256;x-amz-date";
  const canonicalRequest = ["POST", "/v1/speech", "", canonicalHeaders, signedHeaders, payloadHash].join("\n");
  const scope = `${dateStamp}/${POLLY_REGION}/polly/aws4_request`;
  const stringToSign = ["AWS4-HMAC-SHA256", amzDate, scope, await sha256Hex(canonicalRequest)].join("\n");
  let k: Uint8Array = new TextEncoder().encode("AWS4" + secretKey);
  for (const part of [dateStamp, POLLY_REGION, "polly", "aws4_request"]) k = await hmac(k, part);
  const signature = hex(await hmac(k, stringToSign));
  try {
    const r = await fetch(`https://${host}/v1/speech`, {
      method: "POST",
      headers: {
        "Content-Type": "application/json",
        "X-Amz-Content-Sha256": payloadHash,
        "X-Amz-Date": amzDate,
        Authorization:
          `AWS4-HMAC-SHA256 Credential=${accessKey}/${scope}, SignedHeaders=${signedHeaders}, Signature=${signature}`,
      },
      body,
      signal: AbortSignal.timeout(8000),
    });
    if (!r.ok) {
      const detail = (await r.text().catch(() => "")).slice(0, 300);
      console.error("polly_tts_failed", engine, r.status, detail);
      // Generative SSML support is partial; retry once as plain
      // text before failing. That audio is at natural pace, not
      // the normalized 90%, so the caller serves it but does NOT
      // store it (plainFallback), leaving the next request free
      // to retry SSML instead of caching the wrong pace forever.
      if (useSsml) {
        return pollyTts(accessKey, secretKey, text, spec, true, slow);
      }
      return null;
    }
    const bytes = new Uint8Array(await r.arrayBuffer());
    if (bytes.length < 100) return null;
    return { bytes, mime: "audio/mpeg", voice, plainFallback: plainText };
  } catch (e) {
    console.error("polly_tts_error", String(e).slice(0, 120));
    return null;
  }
}


// --- text normalization (P0-5) -----------------------------------
// One canonical form before hashing, length caps and billing so
// invisible characters / spacing variants cannot mint new cache keys
// or distort billed character counts.
function normalizeText(raw: string): string {
  let t = (raw || "").normalize("NFKC");
  t = t.replace(/[\u200B-\u200D\u2060\uFEFF\u00AD]/g, "");
  t = t.replace(/[\u2018\u2019\u201B]/g, "'").replace(/[\u201C\u201D]/g, '"');
  t = t.replace(/\s+/g, " ").trim();
  return t;
}

// --- novel-generation gate (P0-5, cache misses only) --------------
// Order: identify caller (ticket or verified JWT) -> rate limit ->
// monthly chars reserve -> paid call -> refund on failure / not stored.
const genBuckets = new Map<string, { start: number; n: number }>();
function localGenAllowed(key: string, limit: number, windowMs: number): boolean {
  const now = Date.now();
  const b = genBuckets.get(key);
  if (!b || now - b.start >= windowMs) {
    genBuckets.set(key, { start: now, n: 1 });
    if (genBuckets.size > 5000) genBuckets.clear();
    return true;
  }
  b.n++;
  return b.n <= limit;
}

async function dbRateHit(
  cfg: StorageCfg, bucket: string, key: string, limit: number, windowSeconds: number,
): Promise<boolean | null> {
  try {
    const r = await fetch(`${cfg.url}/rest/v1/rpc/ed_rate_hit`, {
      method: "POST",
      headers: { ...storageHeaders(cfg), "Content-Type": "application/json" },
      body: JSON.stringify({
        p_bucket: bucket, p_key: key, p_limit: limit, p_window_seconds: windowSeconds,
      }),
      signal: AbortSignal.timeout(4000),
    });
    if (!r.ok) return null;
    return (await r.json()) === true;
  } catch {
    return null;
  }
}

// Reserve characters against the single monthly cap (see migration
// 20261231_06_tts_ticket_monthly_cap.sql): kill switch, caps and
// counters live in the database. Returns true (reserved), false
// (cap reached / disabled) or null (guard unavailable -> fail closed).
async function monthlyReserve(
  cfg: StorageCfg | null, kind: string, chars: number,
): Promise<boolean | null> {
  if (!cfg) return null;
  try {
    const r = await fetch(`${cfg.url}/rest/v1/rpc/ed_tts_monthly_reserve`, {
      method: "POST",
      headers: { ...storageHeaders(cfg), "Content-Type": "application/json" },
      body: JSON.stringify({ p_kind: kind, p_chars: chars }),
      signal: AbortSignal.timeout(4000),
    });
    if (!r.ok) return null;
    return (await r.json()) === true;
  } catch {
    return null;
  }
}

async function monthlyRefund(cfg: StorageCfg | null, kind: string, chars: number): Promise<void> {
  if (!cfg) return;
  try {
    await fetch(`${cfg.url}/rest/v1/rpc/ed_tts_monthly_refund`, {
      method: "POST",
      headers: { ...storageHeaders(cfg), "Content-Type": "application/json" },
      body: JSON.stringify({ p_kind: kind, p_chars: chars }),
      signal: AbortSignal.timeout(4000),
    });
  } catch { /* best effort: a failed refund only under-counts once */ }
}

function callerIp(req: Request): string {
  return (req.headers.get("cf-connecting-ip") ||
    (req.headers.get("x-forwarded-for") || "").split(",")[0] || "unknown").trim();
}

// Signed short-lived ticket issued by ed_tts_ticket() to confirmed
// accounts (the app appends it as &tk=). Verified server-side only.
async function ticketUser(cfg: StorageCfg, ticket: string): Promise<string | null> {
  if (!ticket || ticket.length > 200) return null;
  try {
    const r = await fetch(`${cfg.url}/rest/v1/rpc/ed_tts_ticket_check`, {
      method: "POST",
      headers: { ...storageHeaders(cfg), "Content-Type": "application/json" },
      body: JSON.stringify({ p_ticket: ticket }),
      signal: AbortSignal.timeout(4000),
    });
    if (!r.ok) return null;
    const j = await r.json();
    return typeof j === "string" && j.length > 0 ? j : null;
  } catch {
    return null;
  }
}

// Bearer JWT of a confirmed account (optional path; the WebView audio
// element cannot send headers, so the app uses the ticket instead).
async function jwtUser(cfg: StorageCfg, auth: string): Promise<string | null> {
  if (!auth.startsWith("Bearer ") || auth.length < 40) return null;
  try {
    const anon = (Deno.env.get("SUPABASE_ANON_KEY") || "").trim();
    const r = await fetch(`${cfg.url}/auth/v1/user`, {
      headers: { apikey: anon || cfg.key, Authorization: auth },
      signal: AbortSignal.timeout(4000),
    });
    if (!r.ok) return null;
    const u = await r.json().catch(() => null);
    if (!u?.id) return null;
    if (!(u.email_confirmed_at || u.phone_confirmed_at)) return null;
    return String(u.id);
  } catch {
    return null;
  }
}

type GateResult = { ok: true; uid: string } | { ok: false; status: number; body: string };

async function novelGenerationGate(
  req: Request, cfg: StorageCfg | null, ticket: string,
): Promise<GateResult> {
  const ip = callerIp(req);
  const ipKey = "ip:" + (await sha256Hex(ip)).slice(0, 32);
  // Cheap local flood bucket first (applies to every miss, guest or not).
  if (!localGenAllowed("miss:" + ipKey, 180, 3600_000)) {
    return { ok: false, status: 429, body: "tts_rate_limited" };
  }
  if (!cfg) return { ok: false, status: 503, body: "tts_guard_unavailable" };
  let uid: string | null = null;
  if (ticket) uid = await ticketUser(cfg, ticket);
  if (!uid) uid = await jwtUser(cfg, req.headers.get("authorization") || "");
  if (!uid) {
    // Guests keep the whole stored library; novel text is account-only.
    return { ok: false, status: 403, body: "tts_auth_required" };
  }
  const key = "u:" + uid;
  const limit = 120;
  if (!localGenAllowed(key, limit, 3600_000)) {
    return { ok: false, status: 429, body: "tts_rate_limited" };
  }
  if (!localGenAllowed("global", 1000, 86400_000)) {
    return { ok: false, status: 429, body: "tts_rate_limited" };
  }
  // Database limiter is authoritative and fails closed (P0-5).
  const perCaller = await dbRateHit(cfg, "tts_gen", key, limit, 3600);
  if (perCaller === null) return { ok: false, status: 503, body: "tts_guard_unavailable" };
  if (perCaller === false) return { ok: false, status: 429, body: "tts_rate_limited" };
  const global = await dbRateHit(cfg, "tts_gen_global", "all", 1000, 86400);
  if (global === null) return { ok: false, status: 503, body: "tts_guard_unavailable" };
  if (global === false) return { ok: false, status: 429, body: "tts_rate_limited" };
  return { ok: true, uid };
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response(null, { headers: cors });
  if (req.method !== "GET") return new Response("method_not_allowed", { status: 405, headers: cors });
  const u = new URL(req.url);
  // P0-5: canonical text before hashing / length / billing.
  const text = normalizeText(u.searchParams.get("text") || "");
  const lang = u.searchParams.get("lang") || "en-US";
  // `rate` is accepted for client compatibility. pace=slow asks
  // for the natural slow variant (separate stored clip).
  const voiceParam = u.searchParams.get("voice") || "female";
  const slow = u.searchParams.get("pace") === "slow";
  // "female" contains "male", so test it first.
  const voiceKind: "female" | "male" = voiceParam.includes("female")
    ? "female"
    : voiceParam.includes("male")
    ? "male"
    : "female";
  if (!text || text.length > 200) return new Response("invalid_text", { status: 400, headers: cors });
  if (!LANGS.has(lang)) return new Response("invalid_lang", { status: 400, headers: cors });

  const isArabic = lang.startsWith("ar");
  const normLang = isArabic ? "ar" : "en"; // en-GB shares en audio

  if (!(voiceParam in POLLY_VOICE_MAP)) {
    return new Response("invalid_voice", { status: 400, headers: cors });
  }
  let pollySpec: PollyVoice = POLLY_VOICE_MAP[voiceParam];
  // engine=neural|generative still honoured for the main pair.
  const engineParam = u.searchParams.get("engine");
  if ((voiceParam === "female" || voiceParam === "male") && engineParam === "neural") {
    pollySpec = POLLY_VOICE_MAP["neural-" + voiceKind];
  }

  const voiceName = isArabic ? GEMINI_VOICES[voiceKind] : pollySpec.voice;
  const engineKey = isArabic ? "gemini" : pollySpec.engine;
  const engineLabel = isArabic
    ? "gemini"
    : pollySpec.engine === "generative"
    ? "polly-generative"
    : "polly";
  const ext = isArabic ? "wav" : "mp3";
  const mime = isArabic ? "audio/wav" : "audio/mpeg";
  const hash = await sha256Hex(`${normLang}|${voiceName}|${slow ? "slow|" : ""}${text}`);
  const storageKey = `v1/${voiceName}-${engineKey}${slow ? "-slow" : ""}/${hash}.${ext}`;
  // v7: rate-normalized, storage-cached audio identity.
  const etag = `"v8${slow ? "-slow" : ""}-${hash.slice(0, 32)}"`;

  // Cache-first: serve stored bytes when present. Stored audio stays
  // public and free for everyone (guests included).
  const cfg = storageCfg();
  if (cfg) {
    if (await ensureBucket(cfg)) {
      const stored = await storageDownload(cfg, storageKey);
      if (stored) {
        if (req.headers.get("if-none-match") === etag) {
          return new Response(null, {
            status: 304,
            headers: { ...cors, "Cache-Control": CACHE, ETag: etag },
          });
        }
        return audioResponse(stored, mime, etag, "stored", voiceName, true);
      }
    }
  } else {
    console.error("tts_storage_not_configured");
  }

  // Miss = novel text = paid generation. Gate order (P0-5): caller
  // identity + rate limit first, then the monthly chars reserve.
  const gate = await novelGenerationGate(req, cfg, (u.searchParams.get("tk") || "").trim());
  if (!gate.ok) {
    const h: Record<string, string> = { ...cors };
    if (gate.status === 429) h["Retry-After"] = "3600";
    return new Response(gate.body, { status: gate.status, headers: h });
  }

  const engineKind = isArabic ? "gemini" : pollySpec.engine; // generative | neural
  const billedChars = text.length;
  const reserved = await monthlyReserve(cfg, engineKind, billedChars);
  if (reserved !== true) {
    if (reserved === false && slow && !isArabic) {
      // Same signal the client already understands for a capped slow clip.
      return new Response("slow_cap", {
        status: 429,
        headers: { ...cors, "Retry-After": "86400", "X-TTS-Engine": "slow-cap" },
      });
    }
    return new Response(
      reserved === null ? "tts_guard_unavailable" : "tts_monthly_cap",
      {
        status: reserved === null ? 503 : 429,
        headers: { ...cors, ...(reserved === null ? {} : { "Retry-After": "86400" }) },
      },
    );
  }
  const refund = () => monthlyRefund(cfg, engineKind, billedChars);

  // Generate with the one engine for the language. Any failure gives
  // the reserved characters back.
  let got: { bytes: Uint8Array; mime: string; voice: string } | null = null;
  let storable = true;
  if (isArabic) {
    const geminiKey = (Deno.env.get("AI_API_KEY") || "").trim();
    if (!geminiKey) {
      await refund();
      return new Response("gemini_not_configured", { status: 502, headers: cors });
    }
    got = await geminiTts(geminiKey, text, voiceKind, slow);
    if (!got) {
      await refund();
      return new Response("gemini_tts_failed", { status: 502, headers: cors });
    }
    // Only WAV belongs under the .wav key; unexpected MP3 is
    // served once but not stored under a misleading extension.
    storable = got.mime === "audio/wav";
  } else {
    const awsKey = (Deno.env.get("AWS_ACCESS_KEY_ID") || "").trim();
    const awsSecret = (Deno.env.get("AWS_SECRET_ACCESS_KEY") || "").trim();
    if (!awsKey || !awsSecret) {
      await refund();
      return new Response("polly_not_configured", { status: 502, headers: cors });
    }
    const polly = await pollyTts(awsKey, awsSecret, text, pollySpec, false, slow);
    if (!polly) {
      await refund();
      return new Response("polly_tts_failed", { status: 502, headers: cors });
    }
    got = polly;
    storable = !polly.plainFallback;
  }

  // Store before serving so a returned response means the phrase
  // is cached for everyone. A clip that could not be stored is
  // served once with no-store and its reserved characters refunded.
  let storedOk = false;
  if (cfg && storable) {
    storedOk = await storageUpload(cfg, storageKey, got.bytes, got.mime);
    if (storedOk && !isArabic) {
      await recordNewClip(cfg, storageKey, text, voiceParam, slow);
    }
  }
  if (!storedOk) await refund();
  return audioResponse(got.bytes, got.mime, etag, engineLabel, got.voice, storedOk);
});
