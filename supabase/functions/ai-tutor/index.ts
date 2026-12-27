// English Diploma — AI tutor Edge Function.
// The app POSTs { messages, level, scenario, mode, ui_lang } with the
// learner's Supabase access token and expects
// { reply, corrections: [{original, better, why}], improved }.
//
// Secrets (Supabase Dashboard > Edge Functions > Secrets, never in git):
//   AI_API_KEY   provider key (required)
//   AI_MODEL     e.g. gemini-3.5-flash-lite (optional, default below)
//   AI_BASE_URL  OpenAI-compatible base URL (optional)
//   AI_MODEL_FALLBACKS  comma-separated backup models tried when the main
//     model is rate-limited (429) or the provider errors (5xx). Optional:
//     with a Gemini base URL it defaults to the other free-tier models,
//     each with its own daily quota, so one exhausted model does not take
//     the tutor down for every student.
// SUPABASE_URL and SUPABASE_ANON_KEY are injected by Supabase automatically.

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers":
    "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

// Trim pasted secret values: a trailing newline/space in a dashboard
// secret otherwise makes fetch() throw on an invalid header value and
// the runtime answers a bare 500 with no JSON error code at all.
function env(name: string): string | undefined {
  const v = Deno.env.get(name)?.trim();
  return v ? v : undefined;
}

function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...cors, "Content-Type": "application/json" },
  });
}

Deno.serve(async (req: Request) => {
  const ctx = { stage: "start" };
  try {
    return await handle(req, ctx);
  } catch (e) {
    // Never leak a bare runtime 500: name the stage so the next failure
    // is diagnosable from the response alone, without secret values.
    console.error("ai_tutor_internal", ctx.stage, e instanceof Error ? e.name + ": " + e.message : String(e));
    return json({ error: "ai_tutor_internal", stage: ctx.stage }, 500);
  }
});

async function handle(req: Request, ctx: { stage: string }): Promise<Response> {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return json({ error: "method_not_allowed" }, 405);

  ctx.stage = "config";
  const supabaseUrl = env("SUPABASE_URL")?.replace(/\/+$/, "");
  const anonKey = env("SUPABASE_ANON_KEY");
  const aiKey = env("AI_API_KEY");
  if (!supabaseUrl || !anonKey) {
    console.error("ai_tutor_not_configured", !supabaseUrl ? "SUPABASE_URL" : "SUPABASE_ANON_KEY");
    return json({ error: "not_configured" }, 501);
  }
  try { new URL(supabaseUrl); } catch {
    console.error("ai_tutor_bad_supabase_url");
    return json({ error: "not_configured", detail: "SUPABASE_URL" }, 501);
  }
  if (!aiKey) return json({ error: "ai_not_configured" }, 501);

  // Require a signed-in learner (the app already gates the tutor on login).
  ctx.stage = "auth";
  const auth = req.headers.get("Authorization") ?? "";
  if (!auth.startsWith("Bearer ")) return json({ error: "unauthorized" }, 401);
  let userRes: Response;
  try {
    userRes = await fetch(`${supabaseUrl}/auth/v1/user`, {
      headers: { apikey: anonKey, Authorization: auth },
      signal: AbortSignal.timeout(10000),
    });
  } catch (e) {
    console.error("ai_tutor_auth_unavailable", e instanceof Error ? e.name : String(e));
    return json({ error: "auth_unavailable" }, 502);
  }
  if (!userRes.ok) return json({ error: "unauthorized" }, 401);
  const user = await userRes.json().catch(() => null);
  if (!user?.id || typeof user.id !== "string") {
    return json({ error: "unauthorized" }, 401);
  }

  // Banned accounts stop here even with a still-valid access token.
  ctx.stage = "ban_check";
  {
    const svc0 = env("SUPABASE_SERVICE_ROLE_KEY");
    if (svc0) {
      try {
        const r = await fetch(`${supabaseUrl}/rest/v1/rpc/ed_ban_status`, {
          method: "POST",
          headers: { apikey: svc0,
            ...(svc0.startsWith("sb_") ? {} : { Authorization: `Bearer ${svc0}` }),
            "Content-Type": "application/json" },
          signal: AbortSignal.timeout(10000),
          body: JSON.stringify({ p_user: user.id }),
        });
        if (r.ok) {
          const b = await r.json().catch(() => null);
          if (b?.banned === true) return json({ error: "account_banned" }, 403);
        }
      } catch { /* ban check must not take the tutor down */ }
    }
  }

  // Pro-only (Mohammed 2026-12-24): free plan is A1-C2 lessons only, so the
  // AI tutor requires an active pro subscription (100/day). Checked
  // server-side against the live subscriptions table; a free user gets
  // 403 pro_required even if they bypass the app UI.
  ctx.stage = "pro_check";
  const svc = env("SUPABASE_SERVICE_ROLE_KEY");
  if (svc && user?.id) {
    try {
      const r = await fetch(
        `${supabaseUrl}/rest/v1/subscriptions?user_id=eq.${encodeURIComponent(user.id)}&select=plan,status,current_period_end,expires_at`,
        { headers: { apikey: svc,
          ...(svc.startsWith("sb_") ? {} : { Authorization: `Bearer ${svc}` }) },
          signal: AbortSignal.timeout(10000) },
      );
      if (r.ok) {
        const rows = await r.json().catch(() => []);
        const row = Array.isArray(rows) ? rows[0] : null;
        const exp = row?.current_period_end ?? row?.expires_at ?? null;
        const isPro = !!row && row.plan === "pro" &&
          (!row.status || row.status === "active") &&
          (!exp || Date.parse(exp) > Date.now());
        if (!isPro) return json({ error: "pro_required", plan: row?.plan ?? "free" }, 403);
      } else {
        console.error("pro_check_failed", r.status, (await r.text().catch(() => "")).slice(0, 200));
        return json({ error: "pro_check_failed", status: r.status }, 502);
      }
    } catch (e) {
      console.error("pro_check_error", e instanceof Error ? e.name + ": " + e.message : String(e));
      return json({ error: "pro_check_failed" }, 502);
    }
  } else {
    console.error("pro_check_not_configured");
    return json({ error: "pro_check_not_configured" }, 501);
  }

  // Per-plan daily limit, enforced server-side (pro 100/day;
  // configurable in app_settings). If the subscriptions migration has not
  // been applied yet the RPC is missing: fail open so the tutor keeps
  // working exactly as before instead of breaking for every student.
  ctx.stage = "quota";
  const serviceKey = env("SUPABASE_SERVICE_ROLE_KEY");
  if (serviceKey && user?.id) {
    try {
      const r = await fetch(`${supabaseUrl}/rest/v1/rpc/ed_ai_consume`, {
        method: "POST",
        headers: { apikey: serviceKey,
          ...(serviceKey.startsWith("sb_") ? {} : { Authorization: `Bearer ${serviceKey}` }),
          "Content-Type": "application/json" },
        signal: AbortSignal.timeout(10000),
        body: JSON.stringify({ p_user: user.id }),
      });
      if (!r.ok) console.error("ed_ai_consume_failed", r.status, await r.text().catch(() => ""));
      else {
        const q = await r.json().catch(() => null);
        if (q && q.allowed === false) {
          return json({ error: "ai_daily_limit", plan: q.plan, used: q.used, limit: q.limit }, 429);
        }
      }
    } catch (e) { console.error("ed_ai_consume_error", String(e)); /* fail open: quota check must never take the tutor down */ }
  }

  ctx.stage = "payload";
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

  const history = (Array.isArray(payload.messages) ? payload.messages : [])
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

  ctx.stage = "provider";
  const baseUrl = (env("AI_BASE_URL") ?? "https://api.openai.com/v1")
    .replace(/\/+$/, "");
  try { new URL(baseUrl); } catch {
    console.error("ai_tutor_bad_base_url");
    return json({ error: "ai_not_configured", detail: "AI_BASE_URL" }, 501);
  }
  const model = env("AI_MODEL") ?? "gpt-4o-mini";
  const fallbackEnv = env("AI_MODEL_FALLBACKS");
  const fallbacks = fallbackEnv
    ? fallbackEnv.split(",").map((s) => s.trim()).filter(Boolean)
    : baseUrl.includes("generativelanguage.googleapis.com")
    ? ["gemini-3.1-flash-lite", "gemini-3.8-flash"]
    : [];
  const candidates = [...new Set([model, ...fallbacks])];

  let aiRes: Response | null = null;
  let lastStatus = 0;
  for (const candidate of candidates) {
    try {
      aiRes = await fetch(`${baseUrl}/chat/completions`, {
        method: "POST",
        headers: {
          "Content-Type": "application/json",
          Authorization: `Bearer ${aiKey}`,
        },
        signal: AbortSignal.timeout(30000),
        body: JSON.stringify({
          model: candidate,
          temperature: 0.6,
          max_tokens: 700,
          response_format: { type: "json_object" },
          messages: [{ role: "system", content: system }, ...history],
        }),
      });
    } catch (e) {
      console.error("ai_provider_fetch_error", candidate, e instanceof Error ? e.name : String(e));
      aiRes = null;
      lastStatus = 0;
      continue; // network hiccup: try the next model
    }
    if (aiRes.ok) break;
    lastStatus = aiRes.status;
    await aiRes.body?.cancel().catch(() => {});
    aiRes = null;
    // Only a quota/model/provider failure can be fixed by another model.
    // A bad key (401/403) or bad request (400) would fail identically.
    if (![404, 429, 500, 502, 503].includes(lastStatus)) break;
  }
  if (!aiRes) {
    console.error("ai_provider_error", lastStatus);
    return json({ error: "ai_provider_error", status: lastStatus }, 502);
  }
  ctx.stage = "provider_parse";

  const data = await aiRes.json().catch(() => null);
  const rawContent = data?.choices?.[0]?.message?.content;
  const raw = typeof rawContent === "string" ? rawContent : "";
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
}
