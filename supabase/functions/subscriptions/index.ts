// English Diploma — subscriptions/referrals Edge Function.
// Actions: status | claim | register_device. Grants happen only in Postgres
// RPCs (ed_claim_referral) via the service role; the client can never grant
// itself days. SUPABASE_URL / SUPABASE_ANON_KEY / SUPABASE_SERVICE_ROLE_KEY
// are injected by Supabase automatically — never put them in git or the app.
const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (b: unknown, s = 200) =>
  new Response(JSON.stringify(b), { status: s, headers: { ...cors, "Content-Type": "application/json" } });

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return json({ error: "method_not_allowed" }, 405);
  const url = Deno.env.get("SUPABASE_URL");
  const anon = Deno.env.get("SUPABASE_ANON_KEY");
  const service = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!url || !anon || !service) return json({ error: "not_configured" }, 501);
  const auth = req.headers.get("Authorization") ?? "";
  if (!auth.startsWith("Bearer ")) return json({ error: "unauthorized" }, 401);
  const userRes = await fetch(`${url}/auth/v1/user`, { headers: { apikey: anon, Authorization: auth } });
  if (!userRes.ok) return json({ ok: false, error: "unauthorized", detail: userRes.status }, 401);
  const user = await userRes.json();
  const uid: string = user.id;

  const rest = async (path: string, init: RequestInit = {}) => {
    const r = await fetch(`${url}/rest/v1/${path}`, {
      ...init,
      headers: {
        // New sb_secret_ keys are not JWTs: apikey header only. Legacy
        // service_role JWTs go in both headers.
        apikey: service,
        ...(service.startsWith("sb_") ? {} : { Authorization: `Bearer ${service}` }),
        "Content-Type": "application/json", ...(init.headers ?? {}),
      },
    });
    const t = await r.text();
    let j: unknown = null; try { j = t ? JSON.parse(t) : null; } catch { /* keep null */ }
    return { ok: r.ok, status: r.status, j };
  };
  const rpc = (name: string, args: Record<string, unknown>) =>
    rest(`rpc/${name}`, { method: "POST", body: JSON.stringify(args) });

  let body: Record<string, unknown> = {};
  try { body = await req.json(); } catch { /* empty body = status */ }
  // Action aliases: UI builds have used status/claim, other clients may use
  // get_status/redeem/register-device etc. Accept every known spelling (in
  // action/type/op/method) and NEVER return unknown_action: an unrecognised
  // action with a code is a claim, otherwise it is a status read. This keeps
  // old/new UI and function builds interoperable in both directions.
  const rawAction = String(body.action ?? body.type ?? body.op ?? body.method ?? "status")
    .trim().toLowerCase().replace(/[-\s]+/g, "_");
  const ACTION_ALIASES: Record<string, string> = {
    status: "status", get_status: "status", getstatus: "status", me: "status",
    profile: "status", get_profile: "status", subscription: "status",
    get_subscription: "status", check: "status", refresh: "status", "": "status",
    claim: "claim", claim_code: "claim", claim_referral: "claim",
    redeem: "claim", redeem_code: "claim", apply_code: "claim",
    use_code: "claim", activate_code: "claim", referral: "claim",
    register_device: "register_device", registerdevice: "register_device",
    device: "register_device", register_install: "register_device",
  };
  const inviteCode = String(
    body.code ?? body.referral_code ?? body.invite_code ?? body.ref ?? body.referralCode ?? "",
  ).trim().toUpperCase().slice(0, 32);
  const action = ACTION_ALIASES[rawAction] ?? (inviteCode ? "claim" : "status");
  if (!ACTION_ALIASES[rawAction]) console.error("unknown_action_mapped", rawAction, "->", action);
  const rawHash = body.device_hash ?? body.deviceHash ?? body.install_id ?? body.device_id;
  const deviceHash = typeof rawHash === "string" ? rawHash.slice(0, 128) : null;
  const platform = typeof body.platform === "string" ? body.platform.slice(0, 20) : "web";

  if (action === "register_device") {
    const r = await rpc("ed_register_device", { p_user: uid, p_hash: deviceHash, p_platform: platform });
    if (!r.ok) { console.error("register_device_failed", r.status, JSON.stringify(r.j)); return json({ ok: false, error: "register_device_failed", stage: "register_device", detail: r.j }, 502); }
    return json({ ok: true, stage: "register_device", ...(r.j && typeof r.j === "object" ? r.j : {}) });
  }
  if (action === "claim") {
    const code = inviteCode;
    if (!code) return json({ ok: false, status: "rejected", reason: "code_not_found" });
    const r = await rpc("ed_claim_referral", {
      p_invitee: uid, p_code: code, p_device_hash: deviceHash, p_platform: platform,
    });
    if (!r.ok) { console.error("claim_failed", r.status, JSON.stringify(r.j)); return json({ ok: false, error: "claim_failed", stage: "claim_referral", detail: r.j }, 502); }
    return json(r.j && typeof r.j === "object" ? { ok: (r.j as {status?:string}).status === "rewarded", ...r.j } : { ok: false, reason: "server_error", stage: "claim_referral" });
  }
  // status (default): ensure profile/code exists for ANY authenticated user
  // (email, Google, pre-existing), then read own rows. Never swallow errors:
  // a missing profile must surface as a clear 502, not an empty ok response.
  const ensured = await rpc("ed_ensure_profile", { p_user: uid });
  if (!ensured.ok) { console.error("ensure_profile_failed", ensured.status, JSON.stringify(ensured.j)); return json({ ok: false, error: "ensure_profile_failed", stage: "ensure_profile", detail: ensured.j }, 502); }
  if (deviceHash) {
    const dev = await rpc("ed_register_device", { p_user: uid, p_hash: deviceHash, p_platform: platform });
    if (!dev.ok) { console.error("register_device_failed", dev.status, JSON.stringify(dev.j)); return json({ ok: false, error: "register_device_failed", stage: "register_device", detail: dev.j }, 502); }
  }
  const [profile, sub, referrals, claims, usage, myReferral] = await Promise.all([
    rest(`profiles?user_id=eq.${uid}&select=user_id,referral_code,referred_by,created_at`),
    rest(`subscriptions?user_id=eq.${uid}&select=user_id,plan,status,current_period_end,source,updated_at`),
    rest(`referrals?inviter_id=eq.${uid}&select=status,reject_reason,created_at,rewarded_at&order=created_at.desc&limit=100`),
    rest(`reward_claims?user_id=eq.${uid}&select=kind,days,created_at&order=created_at.desc&limit=100`),
    rest(`ai_usage?user_id=eq.${uid}&day=eq.${new Date().toISOString().slice(0, 10)}&select=count`),
    rest(`referrals?invitee_id=eq.${uid}&select=status,reject_reason,created_at,rewarded_at&limit=1`),
  ]);
  const named = [["profiles",profile],["subscriptions",sub],["referrals",referrals],["reward_claims",claims],["ai_usage",usage],["referrals_invitee",myReferral]] as const;
  const bad = named.find(([,r]) => !r.ok);
  if (bad) { console.error("status_read_failed", bad[0], bad[1].status, JSON.stringify(bad[1].j)); return json({ ok: false, error: "status_read_failed", stage: bad[0], detail: bad[1].j }, 502); }
  const first = (r: { j: unknown }) => Array.isArray(r.j) ? (r.j[0] ?? null) : null;
  if (!first(profile)) return json({ ok: false, error: "profile_missing", stage: "profiles" }, 502);
  const s = first(sub) as { plan?: string; status?: string; current_period_end?: string } | null;
  const isPro = !!s && s.plan === "pro" && s.status === "active" &&
    !!s.current_period_end && new Date(s.current_period_end) > new Date();
  const prof = first(profile) as Record<string, unknown> | null;
  const periodEnd = s?.current_period_end ?? null;
  // Referral code: pre-existing profile rows can have referral_code NULL
  // (the table predates this system) and ed_ensure_profile returns such a
  // row unchanged, so the code must be backfilled here, not just read.
  // Sources in order: profile row, ed_ensure_profile return value, then
  // generate + PATCH via service role (retrying on unique conflicts).
  const cleanCode = (v: unknown) => {
    const c = typeof v === "string" ? v.trim().toUpperCase() : "";
    return c || null;
  };
  let code = cleanCode(prof?.referral_code) ??
    cleanCode((ensured.j as { referral_code?: unknown } | null)?.referral_code);
  if (!code) {
    for (let attempt = 0; attempt < 5 && !code; attempt++) {
      const candidate = "ED" + crypto.randomUUID().replace(/-/g, "").slice(0, 8).toUpperCase();
      const patched = await rest(`profiles?user_id=eq.${uid}`, {
        method: "PATCH",
        headers: { Prefer: "return=representation" },
        body: JSON.stringify({ referral_code: candidate }),
      });
      if (patched.ok) {
        code = cleanCode(first(patched)?.referral_code) ?? candidate;
      } else if (patched.status !== 409) {
        console.error("referral_code_backfill_failed", patched.status, JSON.stringify(patched.j));
        return json({ ok: false, error: "referral_code_backfill_failed", stage: "profiles", detail: patched.j }, 502);
      } // 409 = code collision: generate another candidate
    }
    if (!code) return json({ ok: false, error: "referral_code_backfill_failed", stage: "profiles" }, 502);
  }
  // Populate the code in EVERY location any UI build may read: top-level
  // aliases, profile.*, and a nested status.* mirror of the whole payload.
  const profileOut = { ...(prof ?? {}), referral_code: code, referralCode: code, invite_code: code };
  const subscriptionOut = { ...(s ?? { plan: "free", status: "active", current_period_end: null }), is_pro: isPro, isPremium: isPro, expires_at: periodEnd };
  const mine = first(myReferral) as { status?: string; reject_reason?: string } | null;
  const referredBy = (prof as { referred_by?: string } | null)?.referred_by ?? null;
  const canClaim = !mine && !referredBy;
  const referralClaim = mine
    ? { status: mine.status ?? "pending", reason: mine.reject_reason ?? (mine.status === "rewarded" ? null : "already_claimed"), can_claim: false }
    : referredBy
      ? { status: "rewarded", reason: "already_claimed", can_claim: false }
      : { status: "none", reason: null, can_claim: true };
  const statusOut = {
    ok: true,
    profile: profileOut,
    referral_code: code,
    referralCode: code,
    invite_code: code,
    subscription: subscriptionOut,
    plan: isPro ? "pro" : "free",
    is_pro: isPro,
    isPremium: isPro,
    expires_at: periodEnd,
    current_period_end: periodEnd,
    referrals: Array.isArray(referrals.j) ? referrals.j : [],
    referral_claim: referralClaim,
    can_claim_referral: canClaim,
    claims: Array.isArray(claims.j) ? claims.j : [],
    ai_used_today: (first(usage) as { count?: number } | null)?.count ?? 0,
    ai_daily_limit: isPro ? 100 : 10,
    pro_price_sar_monthly: 20,
  };
  return json({ ...statusOut, status: statusOut });
});
