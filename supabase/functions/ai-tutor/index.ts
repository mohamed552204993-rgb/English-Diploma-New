// English Diploma — AI tutor Edge Function.
// The app POSTs { messages, level, scenario, mode, ui_lang } with the
// learner's Supabase access token and expects
// { reply, corrections: [{original, better, why}], improved }.
//
// Secrets (Supabase Dashboard > Edge Functions > Secrets, never in git):
//   AI_API_KEY   provider key (required)
//   AI_MODEL     e.g. gpt-4o-mini (optional, default below)
//   AI_BASE_URL  OpenAI-compatible base URL (optional)
// SUPABASE_URL and SUPABASE_ANON_KEY are injected by Supabase automatically.

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers":
    "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...cors, "Content-Type": "application/json" },
  });
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return json({ error: "method_not_allowed" }, 405);

  const supabaseUrl = Deno.env.get("SUPABASE_URL");
  const anonKey = Deno.env.get("SUPABASE_ANON_KEY");
  const aiKey = Deno.env.get("AI_API_KEY");
  if (!supabaseUrl || !anonKey) return json({ error: "not_configured" }, 501);
  if (!aiKey) return json({ error: "ai_not_configured" }, 501);

  // Require a signed-in learner (the app already gates the tutor on login).
  const auth = req.headers.get("Authorization") ?? "";
  if (!auth.startsWith("Bearer ")) return json({ error: "unauthorized" }, 401);
  const userRes = await fetch(`${supabaseUrl}/auth/v1/user`, {
    headers: { apikey: anonKey, Authorization: auth },
  });
  if (!userRes.ok) return json({ error: "unauthorized" }, 401);

  let payload: {
    messages?: Array<{ role: string; content: string }>;
    level?: string;
    scenario?: string;
    mode?: string;
    ui_lang?: string;
  };
  try {
    payload = await req.json();
  } catch {
    return json({ error: "bad_json" }, 400);
  }

  const history = (payload.messages ?? [])
    .filter((m) => m && typeof m.content === "string" && m.content.trim())
    .slice(-12)
    .map((m) => ({
      role: m.role === "assistant" ? "assistant" : "user",
      content: String(m.content).slice(0, 2000),
    }));
  if (!history.length) return json({ error: "no_messages" }, 400);

  const level = ["A1", "A2", "B1", "B2", "C1", "C2"].includes(payload.level ?? "")
    ? payload.level
    : "A2";
  const mode = payload.mode === "check" ? "check" : "chat";
  const scenario = String(payload.scenario ?? "free").slice(0, 60);

  const system = [
    "You are a friendly English tutor for Arabic-speaking learners in the",
    "English Diploma app. The learner's CEFR level is " + level + ".",
    mode === "check"
      ? "The learner pasted writing to check. Correct it gently."
      : "Role-play the scenario '" + scenario + "' and keep the conversation going.",
    "Reply mainly in simple English suited to the level; use Arabic only",
    "briefly inside correction explanations. Keep replies short (2-4 sentences)",
    "and end chat replies with a question so the learner keeps practising.",
    "Respond with ONLY a JSON object, no markdown, in this exact shape:",
    '{"reply":"...","corrections":[{"original":"...","better":"...","why":"..."}],"improved":"..."}',
    "corrections: up to 3 real mistakes from the learner's last message,",
    "empty array if none. improved: a better version of the learner's last",
    "message, or empty string if it was already good.",
  ].join(" ");

  const baseUrl = (Deno.env.get("AI_BASE_URL") ?? "https://api.openai.com/v1")
    .replace(/\/$/, "");
  const model = Deno.env.get("AI_MODEL") ?? "gpt-4o-mini";

  const aiRes = await fetch(`${baseUrl}/chat/completions`, {
    method: "POST",
    headers: {
      "Content-Type": "application/json",
      Authorization: `Bearer ${aiKey}`,
    },
    body: JSON.stringify({
      model,
      temperature: 0.6,
      max_tokens: 700,
      response_format: { type: "json_object" },
      messages: [{ role: "system", content: system }, ...history],
    }),
  });
  if (!aiRes.ok) {
    return json({ error: "ai_provider_error", status: aiRes.status }, 502);
  }

  const data = await aiRes.json().catch(() => null);
  const raw = data?.choices?.[0]?.message?.content ?? "";
  let parsed: {
    reply?: string;
    corrections?: Array<{ original: string; better: string; why: string }>;
    improved?: string;
  } = {};
  try {
    parsed = JSON.parse(raw);
  } catch {
    parsed = { reply: String(raw).trim() };
  }
  if (!parsed.reply) return json({ error: "empty_reply" }, 502);

  return json({
    reply: String(parsed.reply),
    corrections: Array.isArray(parsed.corrections)
      ? parsed.corrections.slice(0, 3)
      : [],
    improved: typeof parsed.improved === "string" ? parsed.improved : "",
  });
});
