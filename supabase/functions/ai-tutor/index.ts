// English Diploma — AI tutor Edge Function.
// The app POSTs { messages, level, scenario, mode, ui_lang } with the
// learner's Supabase access token and expects
// { reply, corrections: [{original, better, why}], improved, score }.
//
// Language rule (Mohammed 2026-12-28): an A1 learner understands nothing
// when the correction is all English. In Arabic UI mode (ui_lang "ar",
// the default) every explanation, score label and encouragement is in
// simple Arabic suited to the learner's level, while the corrected /
// improved English text itself stays English. In English UI mode
// (ui_lang "en") everything stays English. This covers writing_check,
// speaking_check (incl. the CEFR certificate assessment), dictionary /
// word translation, and tutor chat corrections; the chat role-play reply
// itself stays simple English so the learner keeps practising.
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

/* «ليش غلط؟» helpers (ed-why-wrong-v1, Mohammed 2026-12-31). */
function cleanText(v: unknown, max: number): string {
  return String(v ?? "").replace(/\s+/g, " ").trim().slice(0, max);
}
function normKey(v: string): string {
  return v.toLowerCase().replace(/[«»"'`.,!?؟:;()[\]{}]/g, " ")
    .replace(/\s+/g, " ").trim();
}
async function sha256Hex(s: string): Promise<string> {
  const buf = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(s));
  return [...new Uint8Array(buf)].map((b) => b.toString(16).padStart(2, "0")).join("");
}
async function svcRpc(
  supabaseUrl: string, svc: string, fn: string, args: Record<string, unknown>,
): Promise<{ ok: boolean; status: number; data: any }> {
  try {
    const r = await fetch(`${supabaseUrl}/rest/v1/rpc/${fn}`, {
      method: "POST",
      headers: {
        apikey: svc,
        ...(svc.startsWith("sb_") ? {} : { Authorization: `Bearer ${svc}` }),
        "Content-Type": "application/json",
      },
      signal: AbortSignal.timeout(10000),
      body: JSON.stringify(args),
    });
    const data = await r.json().catch(() => null);
    return { ok: r.ok, status: r.status, data };
  } catch {
    return { ok: false, status: 0, data: null };
  }
}

/* ميزانية الذكاء لكل ميزة (migration 15): عدّاد يومي على مستوى المشروع
   بسقوف في app_settings (0 = بلا سقف) وتنبيهات 50/80/95%. حماية تكلفة لا
   حماية أمان: إن تعذّر نداء الدالة نكمل (fail-open) حتى لا يتوقف المدرس
   الذكي كله بسبب مشكلة مؤقتة في العدّاد. */
function aiFeatureOf(mode: string, scenario: string): string {
  if (mode === "check") {
    if (scenario === "writing_check") return "writing_check";
    if (scenario === "speaking_check") return "speaking_check";
    if (scenario.startsWith("exam_")) return "exam";
    if (scenario === "dictionary_search" || scenario === "word_translate") return "dictionary";
    return "tutor_chat";
  }
  if (scenario.startsWith("voice_chat_")) return "voice_chat";
  return "tutor_chat";
}
async function aiBudgetHit(
  supabaseUrl: string, svc: string, feature: string,
): Promise<{ allowed: boolean; alerts: Array<Record<string, unknown>> }> {
  const r = await svcRpc(supabaseUrl, svc, "ed_ai_budget_hit", { p_feature: feature });
  if (!r.ok || !r.data || typeof r.data.allowed !== "boolean") {
    console.error("ai_budget_rpc_failed", r.status);
    return { allowed: true, alerts: [] };
  }
  return {
    allowed: r.data.allowed !== false,
    alerts: Array.isArray(r.data.alerts) ? r.data.alerts : [],
  };
}
// تنبيه بريديّ عند أول بلوغ 50% أو 80% أو 95% من سقف ميزة/السقف الكلي.
// يحتاج سر RESEND_API_KEY (نفس سر دالة support)؛ بدونه يبقى التنبيه مسجّلًا
// في جدول ed_ai_alerts فقط.
async function aiBudgetAlertEmail(alerts: Array<Record<string, unknown>>) {
  const key = env("RESEND_API_KEY");
  if (!key || !alerts.length) return;
  try {
    const lines = alerts.map((a) =>
      `- ${a.feature}: ${a.threshold}% (${a.used}/${a.cap})`).join("\n");
    const r = await fetch("https://api.resend.com/emails", {
      method: "POST",
      headers: { Authorization: `Bearer ${key}`, "Content-Type": "application/json" },
      body: JSON.stringify({
        from: env("SUPPORT_FROM") || "English Diploma <onboarding@resend.dev>",
        to: ["mohamed552204993@gmail.com"],
        subject: "[English Diploma] تنبيه ميزانية الذكاء اليومية",
        text: `بلغ استهلاك الذكاء الاصطناعي اليوم عتبة تنبيه:\n${lines}\n\nالتاريخ: ${new Date().toISOString()}\nيمكن تعديل السقوف من app_settings (ai_budget_*) أو عرضها بـ ed_ai_budget_today().`,
      }),
    });
    if (!r.ok) console.error("ai_budget_alert_email_failed", r.status);
  } catch (e) {
    console.error("ai_budget_alert_email_error", e instanceof Error ? e.name : String(e));
  }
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

/* P0-6 (security phase 1): every scenario the app may send is listed
   here. Anything else is rejected (400 unknown_scenario), so a client
   can never turn the tutor into a general-purpose assistant, and the
   chat scenario interpolated into the prompt is always one of ours. */
const CHECK_SCENARIOS = new Set([
  "writing_check",
  "speaking_check",
  "dictionary_search",
  "word_translate",
  "exam_writing",
  "exam_speaking",
  "exam_explain",
  "exam_coach",
]);
// Exam-prep check modes: free for signed-in learners (Mohammed's rule),
// only these exact names bypass the Pro gate.
const EXAM_SCENARIOS = new Set([
  "exam_writing",
  "exam_speaking",
  "exam_explain",
  "exam_coach",
]);
const CHAT_SCENARIOS = new Set([
  "free",
  "job_interview",
  "travel",
  "restaurant",
  "shopping",
  "university",
  "business_meeting",
  "daily",
  "professional",
]);
const VOICE_CHAT_RE = /^voice_chat_(meet|restaurant|airport|doctor|interview)(_new)?$/;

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
  // P0-6: fails CLOSED - if the ban RPC cannot be reached the tutor
  // refuses to generate (503) rather than serving a possibly banned account.
  ctx.stage = "ban_check";
  {
    const svc0 = env("SUPABASE_SERVICE_ROLE_KEY");
    if (!svc0) {
      console.error("ban_check_not_configured");
      return json({ error: "ban_guard_unavailable" }, 503);
    }
    const ban = await svcRpc(supabaseUrl, svc0, "ed_ban_status", { p_user: user.id });
    if (!ban.ok || !ban.data || typeof ban.data.banned !== "boolean") {
      console.error("ban_check_failed", ban.status);
      return json({ error: "ban_guard_unavailable" }, 503);
    }
    if (ban.data.banned === true) return json({ error: "account_banned" }, 403);
  }

  // MADAR: the AI tutor is closed to everyone except the owner's admin
  // account (public.ed_support_admins). This is a server-side gate: the app
  // only hides the buttons. Fails CLOSED — a missing service key, an
  // unreachable table or any read error refuses the request (403).
  ctx.stage = "admin_gate";
  {
    const svcA = env("SUPABASE_SERVICE_ROLE_KEY");
    const rawEmail = (user as { email?: unknown }).email;
    const email = typeof rawEmail === "string" ? rawEmail.trim().toLowerCase() : "";
    let allowed = false;
    if (!svcA) {
      console.error("admin_gate_not_configured");
    } else if (email) {
      try {
        const admRes = await fetch(
          `${supabaseUrl}/rest/v1/ed_support_admins?select=email&email=ilike.${encodeURIComponent(email)}&limit=1`,
          {
            headers: { apikey: svcA, Authorization: `Bearer ${svcA}`, Accept: "application/json" },
            signal: AbortSignal.timeout(10000),
          },
        );
        if (admRes.ok) {
          const rows = await admRes.json().catch(() => null);
          if (Array.isArray(rows)) {
            allowed = rows.some(
              (r) => String((r as { email?: unknown })?.email ?? "").trim().toLowerCase() === email,
            );
          }
        } else {
          console.error("admin_gate_failed", admRes.status);
        }
      } catch (e) {
        console.error("admin_gate_unavailable", e instanceof Error ? e.name : String(e));
      }
    }
    if (!allowed) return json({ error: "ai_tutor_soon", coming_soon: true }, 403);
  }

  ctx.stage = "payload";
  let payload: {
    messages?: Array<{ role: string; content: string }>;
    level?: string;
    scenario?: string;
    mode?: string;
    ui_lang?: string;
    why_wrong?: Record<string, unknown>;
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
  const isWhyWrong = payload.mode === "why_wrong" || payload.scenario === "why_wrong";
  if (!history.length && !isWhyWrong) return json({ error: "no_messages" }, 400);

  const level = ["A1", "A2", "B1", "B2", "C1", "C2"].includes(payload.level ?? "")
    ? payload.level
    : "A2";
  const mode = payload.mode === "check" ? "check" : "chat";
  const scenario = String(payload.scenario ?? "free").slice(0, 60);
  // P0-6: strict scenario whitelist (why_wrong is handled on its own path).
  if (!isWhyWrong) {
    const allowed = mode === "check"
      ? CHECK_SCENARIOS.has(scenario)
      : (CHAT_SCENARIOS.has(scenario) || VOICE_CHAT_RE.test(scenario));
    if (!allowed) return json({ error: "unknown_scenario" }, 400);
  }
  // P0-6: a check task is one learner message; never a client-supplied
  // conversation history or role.
  if (mode === "check" && !isWhyWrong) {
    const last = [...history].reverse().find((m) => m.role === "user");
    history.length = 0;
    if (last) history.push({ role: "user", content: last.content });
  }
  // Exam-prep tutor modes (exam_writing, exam_speaking, exam_explain,
  // exam_coach): free for every signed-in learner for now (Mohammed
  // 2026-12-30), still bounded by the same daily ed_ai_consume quota so
  // the AI cost stays capped. Only the four exact names above count
  // (P0-6: no startsWith("exam_") bypass any more). Every other
  // scenario keeps the pro gate.
  const isExamMode = mode === "check" && EXAM_SCENARIOS.has(scenario);
  // Pro-only (Mohammed 2026-12-24): free plan is A1-C2 lessons only, so the
  // AI tutor requires an active pro subscription (100/day). Checked
  // server-side through ed_is_pro() - the same single definition that
  // ed_ai_consume() uses for the plan name and daily limit (P0-6).
  // A free user gets 403 pro_required even if they bypass the app UI.
  ctx.stage = "pro_check";
  const svc = env("SUPABASE_SERVICE_ROLE_KEY");
  if (!svc || !user?.id) {
    console.error("pro_check_not_configured");
    return json({ error: "pro_check_not_configured" }, 501);
  }
  const proRes = await svcRpc(supabaseUrl, svc, "ed_is_pro", { p_uid: user.id });
  if (!proRes.ok || typeof proRes.data !== "boolean") {
    console.error("pro_check_failed", proRes.status);
    return json({ error: "pro_check_failed", status: proRes.status }, 502);
  }
  const isPro = proRes.data === true;
  if (!isPro && !isExamMode) return json({ error: "pro_required", plan: "free" }, 403);
  // P0-6: the free exam modes stay free, but only for confirmed accounts.
  if (isExamMode && !isPro) {
    const confirmed = !!(user.email_confirmed_at || user.phone_confirmed_at);
    if (!confirmed) return json({ error: "email_unverified" }, 403);
  }

  // P0-6: per-IP and global daily caps on top of the per-account quota,
  // so many accounts (or one script) cannot drain the shared AI budget.
  // The limiter is authoritative and fails closed (503).
  ctx.stage = "rate_limit";
  {
    const ip = (req.headers.get("cf-connecting-ip") ||
      (req.headers.get("x-forwarded-for") || "").split(",")[0] || "unknown").trim();
    const ipKey = (await sha256Hex(ip)).slice(0, 32);
    const ipLimit = isPro ? 200 : (isExamMode ? 30 : 15);
    const globalLimit = 2000;
    const ipHit = await svcRpc(supabaseUrl, svc, "ed_rate_hit", {
      p_bucket: "ai_ip", p_key: ipKey, p_limit: ipLimit, p_window_seconds: 86400,
    });
    if (!ipHit.ok || typeof ipHit.data !== "boolean") {
      console.error("ai_rate_guard_failed", ipHit.status);
      return json({ error: "ai_guard_unavailable" }, 503);
    }
    if (ipHit.data === false) return json({ error: "ai_rate_limited" }, 429);
    const gHit = await svcRpc(supabaseUrl, svc, "ed_rate_hit", {
      p_bucket: "ai_global", p_key: "all", p_limit: globalLimit, p_window_seconds: 86400,
    });
    if (!gHit.ok || typeof gHit.data !== "boolean") {
      console.error("ai_rate_guard_failed", gHit.status);
      return json({ error: "ai_guard_unavailable" }, 503);
    }
    if (gHit.data === false) return json({ error: "ai_global_limit" }, 429);
  }

  /* «ليش غلط؟» (ed-why-wrong-v1): Pro already enforced above for every
     non-exam mode, and this mode is never an exam mode, so free/guest
     can never generate. Cache lookup happens BEFORE ed_ai_consume, so a
     cached explanation consumes no generation allowance. A first
     generation claims one slot under a shared daily cap, then counts
     against the student's existing AI-tutor allowance (fail-closed).
     Any failure returns a structured error and the app falls back to
     the explanation it already shows. */
  if (isWhyWrong) {
    ctx.stage = "why_wrong";
    const w = (payload.why_wrong ?? {}) as Record<string, unknown>;
    const wwLevel = ["A1", "A2", "B1", "B2", "C1", "C2"].includes(String(w.level ?? payload.level ?? ""))
      ? String(w.level ?? payload.level) : "A2";
    const wwLang = (w.ui_lang ?? payload.ui_lang) === "en" ? "en" : "ar";
    const question = cleanText(w.question, 800);
    const context = cleanText(w.context, 1600);
    const chosen = cleanText(w.chosen, 300);
    let correct = cleanText(w.correct, 300);
    const existing = cleanText(w.explanation, 900);
    const wQkey = cleanText(w.qkey, 64);
    const options = (Array.isArray(w.options) ? w.options : [])
      .map((o) => cleanText(o, 300)).filter(Boolean).slice(0, 8);
    if (!question || !chosen || !correct || normKey(chosen) === normKey(correct)) {
      return json({ error: "why_wrong_bad_input" }, 400);
    }
    const svcWw = env("SUPABASE_SERVICE_ROLE_KEY");
    if (!svcWw) return json({ error: "why_wrong_not_configured" }, 501);
    // P1-10: إذا أرسل التطبيق معرف السؤال المنهجي (qkey) نأخذ الإجابة
    // الصحيحة من بنك الأسئلة في الخادم (ed_qbank) بدلاً من الثقة بنص العميل.
    if (/^q[0-9a-f]{8,16}$/.test(wQkey)) {
      const bk = await svcRpc(supabaseUrl, svcWw, "ed_why_wrong_bank", { p_qkey: wQkey });
      const bankAns = bk.ok && bk.data ? cleanText((bk.data as any).answer, 300) : "";
      if (bankAns) correct = bankAns;
    }
    if (!correct || normKey(chosen) === normKey(correct)) {
      return json({ error: "why_wrong_bad_input" }, 400);
    }
    const hash = await sha256Hex(JSON.stringify({
      q: normKey(question), c: normKey(context),
      o: options.map(normKey).sort(), chosen: normKey(chosen),
      correct: normKey(correct), level: wwLevel, lang: wwLang,
    }));
    const dailyCap = Math.min(2000, Math.max(1,
      Number(env("WHY_WRONG_DAILY_CAP") ?? "300") || 300));
    const claim = await svcRpc(supabaseUrl, svcWw, "ed_why_wrong_claim", {
      p_hash: hash, p_question: question, p_context: context,
      p_options: options, p_chosen: chosen, p_correct: correct,
      p_level: wwLevel, p_ui_lang: wwLang, p_daily_cap: dailyCap,
    });
    if (!claim.ok || !claim.data?.state) {
      console.error("why_wrong_claim_failed", claim.status);
      return json({ error: "why_wrong_not_configured" }, 501);
    }
    if (claim.data.state === "cached" && claim.data.explanation) {
      return json({
        reply: String(claim.data.explanation),
        explanation: String(claim.data.explanation),
        cached: true, version: "ed-why-wrong-v1",
      });
    }
    if (claim.data.state === "cap" || claim.data.state === "busy") {
      return json({ error: "why_wrong_daily_cap", state: claim.data.state }, 429);
    }
    if (claim.data.state !== "claim") {
      return json({ error: "why_wrong_not_configured" }, 501);
    }
    // P1-10: سقف يومي ذرّي لكل مستخدم على التوليد الأول (الكاش لا يُحسب).
    const wwUserHit = await svcRpc(supabaseUrl, svcWw, "ed_rate_hit", {
      p_bucket: "why_wrong_user", p_key: user.id, p_limit: 15, p_window_seconds: 86400 });
    if (wwUserHit.ok && wwUserHit.data === false) {
      await svcRpc(supabaseUrl, svcWw, "ed_why_wrong_release", { p_hash: hash, p_refund: true });
      return json({ error: "why_wrong_daily_cap", state: "user_cap" }, 429);
    }
    // ميزانية «ليش غلط؟» اليومية على مستوى المشروع (migration 15)
    const wwBudget = await aiBudgetHit(supabaseUrl, svcWw, "why_wrong");
    if (wwBudget.alerts.length) await aiBudgetAlertEmail(wwBudget.alerts);
    if (!wwBudget.allowed) {
      await svcRpc(supabaseUrl, svcWw, "ed_why_wrong_release",
        { p_hash: hash, p_refund: true });
      return json({ error: "ai_busy", feature: "why_wrong" }, 429);
    }
    // First generation counts against the student's existing allowance.
    const quota = await svcRpc(supabaseUrl, svcWw, "ed_ai_consume", { p_user: user.id });
    if (!quota.ok || !quota.data || quota.data.allowed === false) {
      await svcRpc(supabaseUrl, svcWw, "ed_why_wrong_release",
        { p_hash: hash, p_refund: true });
      return json({
        error: quota.data?.allowed === false ? "ai_daily_limit" : "why_wrong_not_configured",
        plan: quota.data?.plan, used: quota.data?.used, limit: quota.data?.limit,
      }, quota.data?.allowed === false ? 429 : 501);
    }
    const baseUrlWw = (env("AI_BASE_URL") ?? "https://api.openai.com/v1").replace(/\/+$/, "");
    const modelWw = env("AI_MODEL") ?? "gpt-4o-mini";
    const fallbackEnvWw = env("AI_MODEL_FALLBACKS");
    const fallbacksWw = fallbackEnvWw
      ? fallbackEnvWw.split(",").map((s) => s.trim()).filter(Boolean)
      : baseUrlWw.includes("generativelanguage.googleapis.com")
      ? ["gemini-3.1-flash-lite", "gemini-3.8-flash"] : [];
    const arWw = wwLang === "ar";
    const systemWw = [
      "You explain ONE wrong answer to an Arabic-speaking English learner",
      "at CEFR level " + wwLevel + " in the English Diploma app.",
      arWw
        ? "Write in VERY simple, short Arabic sentences with everyday words. " +
          "Quote the learner's chosen answer and the correct answer exactly. " +
          "Explain specifically why the CHOSEN answer is wrong here (its " +
          "meaning or grammar), not only why the correct one is right. " +
          "Then give the correct form and exactly ONE tiny English example " +
          "with its Arabic meaning. Maximum 90 Arabic words. No long grammar " +
          "lecture, no invented context, do not dispute the given correct answer."
        : "Write in simple, short English suited to level " + wwLevel + ". " +
          "Quote the chosen and correct answers exactly, explain specifically " +
          "why the CHOSEN answer is wrong here, give the correct form and " +
          "exactly ONE tiny example. Maximum 90 words, no invented context.",
      'Respond with ONLY a JSON object: {"explanation":"..."}',
    ].join(" ");
    const userWw = JSON.stringify({
      question, context, options, chosen_answer: chosen,
      correct_answer: correct, existing_explanation: existing,
    });
    let explanation = "";
    let usedModel = "";
    for (const candidate of [...new Set([modelWw, ...fallbacksWw])]) {
      try {
        const r = await fetch(`${baseUrlWw}/chat/completions`, {
          method: "POST",
          headers: { "Content-Type": "application/json", Authorization: `Bearer ${aiKey}` },
          signal: AbortSignal.timeout(30000),
          body: JSON.stringify({
            model: candidate, temperature: 0.3, max_tokens: 500,
            response_format: { type: "json_object" },
            messages: [
              { role: "system", content: systemWw },
              { role: "user", content: userWw },
            ],
          }),
        });
        if (!r.ok) {
          const st = r.status;
          await r.body?.cancel().catch(() => {});
          if (![404, 429, 500, 502, 503].includes(st)) break;
          continue;
        }
        const data = await r.json().catch(() => null);
        const raw = data?.choices?.[0]?.message?.content;
        let parsed: any = {};
        try { parsed = JSON.parse(typeof raw === "string" ? raw : ""); }
        catch { parsed = { explanation: String(raw ?? "").trim() }; }
        explanation = cleanText(parsed?.explanation ?? parsed?.reply, 1200);
        usedModel = candidate;
        break;
      } catch (e) {
        console.error("why_wrong_provider_error", candidate,
          e instanceof Error ? e.name : String(e));
      }
    }
    const mentions = explanation &&
      (normKey(explanation).includes(normKey(chosen)) ||
       normKey(explanation).includes(normKey(correct)));
    if (!explanation || explanation.length < 20 || !mentions) {
      await svcRpc(supabaseUrl, svcWw, "ed_why_wrong_release",
        { p_hash: hash, p_refund: false });
      return json({ error: "why_wrong_provider_error" }, 502);
    }
    const done = await svcRpc(supabaseUrl, svcWw, "ed_why_wrong_complete",
      { p_hash: hash, p_explanation: explanation, p_model: usedModel });
    if (!done.ok) console.error("why_wrong_complete_failed", done.status);
    return json({
      reply: explanation, explanation, cached: false,
      model: usedModel, version: "ed-why-wrong-v1",
    });
  }

  // Per-plan daily limit, enforced server-side (pro 100/day, free 10/day,
  // configurable in app_settings). Exam-prep modes for free learners count
  // against this same daily cap. P0-6: fails CLOSED - if the quota RPC is
  // unavailable or answers something unexpected, generation stops with
  // 503 ai_quota_unavailable instead of running uncounted.
  // ميزانية الميزة اليومية (migration 15). عند بلوغ السقف تُرجع رسالة انشغال
  // صادقة (ai_busy) بدل خطأ المزوّد؛ والافتراضي في app_settings سخي جدًا.
  ctx.stage = "budget";
  {
    const feature = aiFeatureOf(mode, scenario);
    const budget = await aiBudgetHit(supabaseUrl, svc, feature);
    if (budget.alerts.length) await aiBudgetAlertEmail(budget.alerts);
    if (!budget.allowed) return json({ error: "ai_busy", feature }, 429);
  }
  ctx.stage = "quota";
  const serviceKey = env("SUPABASE_SERVICE_ROLE_KEY");
  if (!serviceKey || !user?.id) {
    console.error("ai_quota_not_configured");
    return json({ error: "ai_quota_unavailable" }, 503);
  }
  const quota = await svcRpc(supabaseUrl, serviceKey, "ed_ai_consume", { p_user: user.id });
  if (!quota.ok || !quota.data || typeof quota.data.allowed !== "boolean") {
    console.error("ed_ai_consume_failed", quota.status);
    return json({ error: "ai_quota_unavailable" }, 503);
  }
  if (quota.data.allowed === false) {
    return json({
      error: "ai_daily_limit",
      plan: quota.data.plan,
      used: quota.data.used,
      limit: quota.data.limit,
    }, 429);
  }

  // Explanation language follows the app UI: English mode stays fully
  // English; Arabic mode (and any missing/unknown value, since the
  // learners are Arabic speakers) explains in Arabic.
  // Voice chat trial: one session/day, max 12 turns, enforced here.
  // Fail closed for voice_chat if the cap RPC is unavailable.
  if (scenario.startsWith("voice_chat_")) {
    ctx.stage = "voice_chat_cap";
    const svcVc = env("SUPABASE_SERVICE_ROLE_KEY");
    if (!svcVc) return json({ error: "voice_chat_not_configured" }, 501);
    try {
      const r = await fetch(`${supabaseUrl}/rest/v1/rpc/ed_voice_chat_turn`, {
        method: "POST",
        headers: { apikey: svcVc,
          ...(svcVc.startsWith("sb_") ? {} : { Authorization: `Bearer ${svcVc}` }),
          "Content-Type": "application/json" },
        signal: AbortSignal.timeout(10000),
        body: JSON.stringify({ p_user: user.id, p_new: scenario.endsWith("_new") }),
      });
      const q = r.ok ? await r.json().catch(() => null) : null;
      if (!q) return json({ error: "voice_chat_not_configured" }, 501);
      if (q.allowed === false) return json({ error: "voice_chat_daily_limit", turns: q.turns }, 429);
    } catch { return json({ error: "voice_chat_not_configured" }, 501); }
  }
  const uiLang = payload.ui_lang === "en" ? "en" : "ar";
  const ar = uiLang === "ar";
  const isWriting = mode === "check" && scenario === "writing_check";
  // How simple the Arabic must be, by level: an A1 learner must
  // understand every word of the explanation.
  const arStyle = level === "A1" || level === "A2"
    ? "Use VERY simple, short Arabic sentences with everyday words only, " +
      "as if explaining to a complete beginner. Avoid grammar terms; if " +
      "you must use one, explain it in plain Arabic with a tiny example. " +
      "One idea per sentence."
    : level === "B1" || level === "B2"
    ? "Use simple, clear Arabic with short sentences. Explain any grammar " +
      "term in plain Arabic the first time you use it."
    : "Use clear, precise Arabic; you may use grammar terms but keep " +
      "sentences short and explanations concrete.";
  const explainLang = ar
    ? "ALL explanations, labels, reasons and encouragement MUST be in " +
      "Arabic (never English). " + arStyle +
      " Only the learner's quoted English, the corrected English text and " +
      "English examples stay in English."
    : "ALL explanations, labels, reasons and encouragement MUST be in " +
      "English (never Arabic), in simple words suited to level " + level + ".";

  let task: string[];
  if (isWriting) {
    // Structured exactly like the free local check the student already
    // knows: score, each error quoted with why it is wrong, corrected
    // version, encouragement.
    task = ar
      ? [
        "You are a real, kind English teacher correcting the learner's",
        "writing. FIRST understand the topic and the learner's intent",
        "from their own context. NEVER change the topic, names or facts,",
        "and never invent a different topic: if they write about their",
        "father, correct the father text — do not switch to their mother",
        "or anything else. If the context is truly missing or unclear,",
        "add one short clarification question in Arabic under",
        "\"سؤال للتوضيح:\" and still correct what is clear.",
        "Put in \"reply\" ONLY these sections, in this exact order, each",
        "heading on its own line:",
        "النتيجة: <number>/100",
        "نقاط القوة: <1-3 short lines in simple Arabic: what the learner did well>",
        "الأخطاء: a numbered list; for EACH error quote its exact place",
        "from the learner's text, then the correction, then why it is",
        "wrong in simple Arabic, like:",
        "1. «what is your father name» ← «What is your father's name?» — نبدأ السؤال بحرف كبير، ونضيف 's بعد father لأن الاسم يخص الأب، ونضع علامة استفهام في النهاية.",
        "If there are no errors write: الأخطاء: لا توجد أخطاء. أحسنت!",
        "أخطاء إملائية: ALWAYS check spelling separately, even when the",
        "grammar is correct. For EACH misspelled word, one numbered line:",
        "«freind» ← «friend» /frend/ — السبب بالعربية بالتفصيل (مثلاً: حرفا i و e مقلوبان، والترتيب الصحيح ie)؛ مثال: He is my friend.؛ كلمات تتشابه معها: fiend, fried",
        "Include the IPA pronunciation between slashes, one short English",
        "example, and similar/confusable words when they exist.",
        "If spelling is all correct write: أخطاء إملائية: لا توجد أخطاء إملائية. أحسنت!",
        "النص المصحّح: <the learner's whole text corrected, in English, same topic and meaning>",
        "صياغة أفضل: <a natural English version a native speaker would write, same topic and meaning>",
        "تفصيل الدرجات: three lines exactly: المفردات: <number>/100 then القواعد: <number>/100 then الترابط: <number>/100, each followed by a very short Arabic reason",
        "كلمات جديدة: 2-4 useful English words or phrases from or for this text, each line: word — معناها بالعربية ومثال قصير بالإنجليزية",
        "تمارين من أخطائك: 2-3 short exercises built from THIS learner's own errors, including at least one spelling drill from their misspelled words when there are any (e.g. اكتب الكلمة الصحيحة: freind ← ___ (friend)); Arabic instruction, English sentence with a blank ___, and the answer in brackets, like: أكمل: My father ___ Ahmed. (is)",
        "نصيحة للمستوى التالي: <one practical Arabic tip that moves the learner toward the next level>",
        "تشجيع: <one warm encouragement sentence in Arabic>",
        "The score must be fair for level " + level + " and always present.",
      ]
      : [
        "You are a real, kind English teacher correcting the learner's",
        "writing. FIRST understand the topic and the learner's intent",
        "from their own context. NEVER change the topic, names or facts,",
        "and never invent a different topic: if they write about their",
        "father, correct the father text — do not switch to their mother",
        "or anything else. If the context is truly missing or unclear,",
        "add one short clarification question under",
        "\"Clarification question:\" and still correct what is clear.",
        "Put in \"reply\" ONLY these sections, in this exact order, each",
        "heading on its own line:",
        "Score: <number>/100",
        "Strengths: <1-3 short lines: what the learner did well>",
        "Mistakes: a numbered list; for EACH error quote its exact place",
        "from the learner's text, then the correction, then why it is",
        "wrong in simple English, like:",
        "1. \"what is your father name\" -> \"What is your father's name?\" - start with a capital letter, add 's after father because the name belongs to the father, and end with a question mark.",
        "If there are no errors write: Mistakes: No mistakes. Well done!",
        "Spelling mistakes: ALWAYS check spelling separately, even when",
        "the grammar is correct. For EACH misspelled word, one numbered line:",
        "\"freind\" -> \"friend\" /frend/ - the detailed reason (e.g. the i and e are swapped; the correct order is ie); example: He is my friend.; similar words: fiend, fried",
        "Include the IPA pronunciation between slashes, one short example,",
        "and similar/confusable words when they exist.",
        "If spelling is all correct write: Spelling mistakes: None. Well done!",
        "Corrected text: <the learner's whole text corrected, same topic and meaning>",
        "Better version: <a natural English version a native speaker would write, same topic and meaning>",
        "Detailed scores: three lines exactly: Vocabulary: <number>/100 then Grammar: <number>/100 then Coherence: <number>/100, each followed by a very short reason",
        "New vocabulary: 2-4 useful English words or phrases from or for this text, each line: word - meaning and a short example",
        "Exercises from your mistakes: 2-3 short exercises built from THIS learner's own errors, including at least one spelling drill from their misspelled words when there are any (e.g. Write the correct spelling: freind -> ___ (friend)); an English sentence with a blank ___ and the answer in brackets, like: Complete: My father ___ Ahmed. (is)",
        "Next-level tip: <one practical tip that moves the learner toward the next level>",
        "Encouragement: <one warm encouragement sentence>",
        "The score must be fair for level " + level + " and always present.",
      ];
  } else if (mode === "check") {
    // speaking_check (incl. CEFR assessment), dictionary_search,
    // word_translate, and the exam-prep modes (exam_writing,
    // exam_speaking, exam_explain, exam_coach): the app prompt already
    // names the exact sections and language; follow it exactly instead
    // of overriding it.
    task = [
      ...(isExamMode ? ["This is an international-exam preparation task (IELTS, TOEFL, PTE, Duolingo English Test, Cambridge or TOEIC). Coach the learner for that exam: be concrete, exam-focused and honest about the indicative nature of any estimate."] : []),
      "The learner's message is a task with its own requested format.",
      "Follow that format and its section headings EXACTLY as asked,",
      "in the order asked, and put the whole answer in \"reply\".",
      "Any score the task asks for must be present and clear (number/100).",
    ];
  } else {
    task = [
      "Role-play the scenario '" + scenario + "' and keep the conversation going.",
      ...(scenario.startsWith("voice_chat_") ? ["This is a spoken conversation: reply in 1-2 short sentences at the learner level, react to what they actually said, and always end with one follow-up question. Never interrupt to correct grammar inside reply; put corrections only in the corrections array."] : []),
      "The \"reply\" itself is the role-play: simple English suited to",
      "level " + level + ", short (2-4 sentences), ending with a question",
      "so the learner keeps practising.",
      ar
        ? "If the learner writes in Arabic or asks what something means, " +
          "answer that part in simple Arabic first, then continue the " +
          "role-play in simple English."
        : "If the learner asks what something means, explain it in simple English.",
    ];
  }

  const system = [
    "You are a friendly English tutor for Arabic-speaking learners in the",
    "English Diploma app. The learner's CEFR level is " + level + ".",
    ...task,
    explainLang,
    "Respond with ONLY a JSON object, no markdown, in this exact shape:",
    '{"reply":"...","corrections":[{"original":"...","better":"...","why":"..."}],"improved":"..."}',
    "corrections: up to " + (isWriting ? "5" : "3") +
      " real mistakes from the learner's last message, empty array if none.",
    "original: the learner's exact wrong words, quoted. better: the",
    "corrected English. why: why it is wrong, in " +
      (ar ? "simple Arabic suited to level " + level : "simple English") + ".",
    "improved: the corrected English version of the learner's last",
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
          // A structured writing correction (corrected text + better
          // version + Arabic explanations) needs more room than a chat
          // reply, or it truncates mid-section for longer texts.
          max_tokens: isWriting ? 2200 : mode === "check" ? 1600 : 700,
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

  // Surface the writing score as a number too, so the app can show it
  // clearly without re-parsing; the labelled score stays in the reply.
  const scoreMatch = isWriting
    ? String(parsed.reply).match(/(\d{1,3})\s*\/\s*100/)
    : null;
  return json({
    reply: String(parsed.reply),
    corrections: Array.isArray(parsed.corrections)
      ? parsed.corrections.slice(0, isWriting ? 5 : 3)
      : [],
    improved: typeof parsed.improved === "string" ? parsed.improved : "",
    score: scoreMatch ? Math.min(100, Number(scoreMatch[1])) : null,
  });
}
