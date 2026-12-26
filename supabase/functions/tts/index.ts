// English Diploma TTS.
//
// Primary: Amazon Polly Generative (Ruth female / Stephen male,
// approved by Mohammed 2026-12-26 as the main voices), us-east-1,
// SigV4-signed with AWS_ACCESS_KEY_ID / AWS_SECRET_ACCESS_KEY
// secrets, for English. Age voices (Polly Neural): child-female
// Ivy, child-male Justin, youth-female Kimberly, youth-male Kevin,
// elder-female Joanna and elder-male Matthew (plain text only:
// Polly Neural rejects SSML prosody entirely, rate included, with
// "Unsupported Neural feature", so no SSML for Neural at all).
// voice=neural-female|neural-male keeps the old
// Joanna/Matthew pair reachable; female2/male2 alias the mains.
// Arabic and any
// Polly failure fall through to Gemini TTS (gemini-3.8-flash-tts, then the flash-lite TTS
// model) using the existing AI_API_KEY secret shared with ai-tutor.
// This needs no Google Cloud billing account and no new key: the same
// free-tier Gemini key that powers the tutor synthesizes natural
// voices (Kore female / Charon male) through generateContent.
// The verbatim transcript stays in the part `text`; accent and pace
// go in that part's `speech_metadata.style`, never read aloud. The
// voice is generationConfig.speechConfig.voiceConfig.
// prebuiltVoiceConfig.voiceName with responseModalities ["AUDIO"]
// (documented Gemini 3.8 TTS schema). Do NOT use the Interactions
// annotations shape here: live deploy returned 400 Unknown name
// "speech_metadata" at 'generation_config' on 2026-12-25.
//
// Fallbacks, in order: Google Cloud Text-to-Speech Neural2 when a
// GOOGLE_TTS_API_KEY secret exists, then the translate_tts proxy
// (it rejects browser requests carrying our site Referer with 404,
// verified 2026-12-24; fetching server-side sends no Referer).
// Nothing breaks if Gemini quota is exhausted: a fallback answers.
//
// Caching: the same text+lang+voice+rate always produces the same
// audio, so natural-voice responses carry a one-year immutable
// Cache-Control plus a deterministic ETag; each phrase is generated
// once per browser. Fallback audio is cached only briefly, so a
// quota-outage voice never blocks the natural voice for a year.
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
// Cloud Neural2 voices, only used when GOOGLE_TTS_API_KEY is set.
const CLOUD_VOICES: Record<string, { female: string; male: string; code: string }> = {
  "en-US": { female: "en-US-Neural2-F", male: "en-US-Neural2-D", code: "en-US" },
  "en": { female: "en-US-Neural2-F", male: "en-US-Neural2-D", code: "en-US" },
  "en-GB": { female: "en-GB-Neural2-C", male: "en-GB-Neural2-B", code: "en-GB" },
  "ar": { female: "ar-XA-Wavenet-A", male: "ar-XA-Wavenet-B", code: "ar-XA" },
  "ar-SA": { female: "ar-XA-Wavenet-A", male: "ar-XA-Wavenet-B", code: "ar-XA" },
};
const CACHE = "public, max-age=31536000, immutable";
const FALLBACK_CACHE = "public, max-age=300";

async function etagFor(parts: string[]): Promise<string> {
  const data = new TextEncoder().encode(parts.join("|"));
  const hash = await crypto.subtle.digest("SHA-256", data);
  const hex = [...new Uint8Array(hash)].map((b) => b.toString(16).padStart(2, "0")).join("");
  return '"' + hex.slice(0, 32) + '"';
}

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

function styleFor(lang: string, rate: number): string {
  const accent = lang === "en-GB"
    ? "clear British English pronunciation"
    : lang.startsWith("ar")
    ? "clear Modern Standard Arabic pronunciation"
    : "clear American English pronunciation";
  const pace = rate <= 0.7
    ? "speaking very slowly and clearly for a language learner, about " +
      Math.round(rate * 100) + "% of normal pace"
    : rate < 0.85
    ? "speaking slowly and clearly for a language learner"
    : rate > 1.05
    ? "speaking briskly"
    : "natural friendly teacher pace";
  return accent + ", " + pace;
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
  cache: string,
): Response {
  return new Response(bytes, {
    headers: {
      ...cors,
      "Content-Type": mime,
      "Cache-Control": cache,
      ETag: etag,
      "X-TTS-Engine": engine,
      "X-TTS-Voice": voice,
    },
  });
}

async function geminiTts(
  key: string,
  text: string,
  lang: string,
  rate: number,
  voiceKind: "female" | "male",
): Promise<{ bytes: Uint8Array; mime: string; voice: string } | null> {
  const voice = GEMINI_VOICES[voiceKind];
  // Documented generateContent schema for gemini-3.8-flash-tts:
  // only these fields, no Interactions annotations/response_format.
  // languageCode is BCP-47; Arabic is left to auto-detection plus
  // the style direction (ar-XA is a Cloud TTS code, not sent here).
  const speechConfig: Record<string, unknown> = {
    voiceConfig: { prebuiltVoiceConfig: { voiceName: voice } },
  };
  if (lang === "en-US" || lang === "en") speechConfig.languageCode = "en-US";
  if (lang === "en-GB") speechConfig.languageCode = "en-GB";
  const payload = JSON.stringify({
    contents: [{
      parts: [{ text, speech_metadata: { style: styleFor(lang, rate) } }],
    }],
    generationConfig: {
      responseModalities: ["AUDIO"],
      speechConfig,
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
        // Quota/model errors: try the next model, then fallbacks.
        // Log status, model and Google's error message only, never
        // the key or the text, so schema errors are diagnosable.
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

type PollyVoice = {
  voice: string;
  engine: "neural" | "generative";
};
// Voice parameter -> Polly voice. Mains are Generative (Ruth /
// Stephen); age voices are Neural, the only Polly engine with
// child voices. Elders are plain Joanna/Matthew: Neural rejects
// SSML prosody (pitch and rate alike), so Neural requests below
// always send plain text and rate has no effect on them.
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
};
const POLLY_REGION = "us-east-1";

function hex(bytes: Uint8Array): string {
  return [...bytes].map((b) => b.toString(16).padStart(2, "0")).join("");
}
async function sha256Hex(data: string): Promise<string> {
  return hex(new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(data))));
}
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
  rate: number,
  spec: PollyVoice,
  plainText = false,
): Promise<{ bytes: Uint8Array; mime: string; voice: string } | null> {
  const voice = spec.voice;
  const engine = spec.engine;
  // SSML prosody only for Generative (rate control). Neural
  // rejects prosody outright ("Unsupported Neural feature"), so
  // every Neural voice (child/youth/elder/neural pair) is plain.
  const useSsml = engine === "generative" && !plainText;
  const pct = Math.round(rate * 100);
  const ssml = `<speak><prosody rate="${pct}%">${xmlEscape(text)}</prosody></speak>`;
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
      // text (rate then has no effect) before giving up to Gemini.
      // Neural never sends SSML, so it never reaches this retry.
      if (useSsml) {
        return pollyTts(accessKey, secretKey, text, rate, spec, true);
      }
      return null;
    }
    const bytes = new Uint8Array(await r.arrayBuffer());
    if (bytes.length < 100) return null;
    return { bytes, mime: "audio/mpeg", voice };
  } catch (e) {
    console.error("polly_tts_error", String(e).slice(0, 120));
    return null;
  }
}


Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response(null, { headers: cors });
  if (req.method !== "GET") return new Response("method_not_allowed", { status: 405, headers: cors });
  const u = new URL(req.url);
  const text = (u.searchParams.get("text") || "").trim();
  const lang = u.searchParams.get("lang") || "en-US";
  const rate = Math.min(1.5, Math.max(0.3, parseFloat(u.searchParams.get("rate") || "0.85") || 0.85));
  const voiceParam = u.searchParams.get("voice") || "female";
  // Fallback engines only know female/male; "female" contains
  // "male", so test it first.
  const voiceKind: "female" | "male" = voiceParam.includes("female")
    ? "female"
    : voiceParam.includes("male")
    ? "male"
    : "female";
  let pollySpec: PollyVoice = POLLY_VOICE_MAP[voiceParam] ??
    POLLY_VOICE_MAP[voiceKind];
  // engine=neural|generative still honoured for the main pair.
  const engineParam = u.searchParams.get("engine");
  if ((voiceParam === "female" || voiceParam === "male") && engineParam === "neural") {
    pollySpec = POLLY_VOICE_MAP["neural-" + voiceKind];
  }
  if (!text || text.length > 200) return new Response("invalid_text", { status: 400, headers: cors });
  if (!LANGS.has(lang)) return new Response("invalid_lang", { status: 400, headers: cors });

  const awsKey = (Deno.env.get("AWS_ACCESS_KEY_ID") || "").trim();
  const awsSecret = (Deno.env.get("AWS_SECRET_ACCESS_KEY") || "").trim();
  const pollyReady = !!(awsKey && awsSecret && lang.startsWith("en"));
  const geminiKey = (Deno.env.get("AI_API_KEY") || "").trim();
  const cloudKey = (Deno.env.get("GOOGLE_TTS_API_KEY") || "").trim();
  const intended = pollyReady
    ? (pollySpec.engine === "generative" ? "polly-generative" : "polly")
    : geminiKey ? "gemini" : cloudKey ? "natural" : "translate";
  const voiceName = pollyReady
    ? pollySpec.voice
    : intended === "gemini"
    ? GEMINI_VOICES[voiceKind]
    : CLOUD_VOICES[lang][voiceKind];
  // v6: Neural voices are plain text (no SSML prosody), so elder
  // audio identity changed; bump so no stale elder audio is kept.
  const etag = await etagFor([
    "v6", intended, lang, voiceName, String(rate), text,
  ]);
  if (req.headers.get("if-none-match") === etag) {
    return new Response(null, { status: 304, headers: { ...cors, "Cache-Control": CACHE, ETag: etag } });
  }

  if (pollyReady) {
    const got = await pollyTts(awsKey, awsSecret, text, rate, pollySpec);
    if (got) return audioResponse(got.bytes, got.mime, etag, intended, got.voice, CACHE);
  }

  if (geminiKey) {
    const got = await geminiTts(geminiKey, text, lang, rate, voiceKind);
    if (got) {
      const gEtag = intended === "gemini" ? etag
        : await etagFor(["v6", "gemini", lang, got.voice, String(rate), text]);
      return audioResponse(got.bytes, got.mime, gEtag, "gemini", got.voice,
        intended === "gemini" ? CACHE : FALLBACK_CACHE);
    }
  }

  if (cloudKey) {
    const voice = CLOUD_VOICES[lang];
    try {
      const r = await fetch(
        "https://texttospeech.googleapis.com/v1/text:synthesize?key=" + encodeURIComponent(cloudKey),
        {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({
            input: { text },
            voice: { languageCode: voice.code, name: voice[voiceKind] },
            audioConfig: { audioEncoding: "MP3", speakingRate: rate },
          }),
          signal: AbortSignal.timeout(8000),
        },
      );
      if (r.ok) {
        const j = await r.json();
        if (j && typeof j.audioContent === "string" && j.audioContent.length > 100) {
          const cloudEtag = intended === "natural"
            ? etag
            : await etagFor(["v6", "natural", lang, voice[voiceKind], String(rate), text]);
          return audioResponse(
            base64ToBytes(j.audioContent),
            "audio/mpeg",
            cloudEtag,
            "natural",
            voice[voiceKind],
            intended === "natural" ? CACHE : FALLBACK_CACHE,
          );
        }
      }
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
    const fallbackEtag = intended === "translate"
      ? etag
      : await etagFor(["v6", "translate", lang, voiceName, String(rate), text]);
    return new Response(r.body, {
      headers: {
        ...cors,
        "Content-Type": "audio/mpeg",
        "Cache-Control": intended === "translate" ? CACHE : FALLBACK_CACHE,
        ETag: fallbackEtag,
        "X-TTS-Engine": "translate",
        "X-TTS-Rate": String(rate),
      },
    });
  } catch { return new Response("tts_fetch_failed", { status: 502, headers: cors }); }
});
