// English Diploma — subscriptions/referrals Edge Function (clean rewrite).
//
// ACTUAL live schema in project seerwlfzfbiunhghynch — this function reads
// ONLY these columns; do not add others without checking the live DB first:
//   profiles(user_id, display_name, referral_code, referred_by,
//            created_at, id, email)
//   subscriptions(user_id, plan, status, current_period_end, source,
//                 updated_at, id, started_at, expires_at)
//   referrals(id, inviter_id, invitee_id, code_used, status, reject_reason,
//             device_hash, platform, created_at, rewarded_at)
//   reward_claims(id, user_id, referral_id, kind, days, created_at)
//   devices(id, install_hash, user_id, platform, welcome_reward_claimed,
//           welcome_user_id, first_seen, last_seen)
//   ai_usage(user_id, day, count)
//   app_settings(key, value, updated_at)
// RPCs (service_role only, exact signatures from the migrations):
//   ed_ensure_profile(p_user uuid) -> profiles row
//   ed_claim_referral(p_invitee uuid, p_code text, p_device_hash text,
//                     p_platform text) -> jsonb {ok,status,reason,...}
//   ed_register_device(p_user uuid, p_hash text, p_platform text) -> jsonb
// Grants happen only inside those Postgres RPCs; the client can never
// grant itself days. SUPABASE_URL / SUPABASE_ANON_KEY /
// SUPABASE_SERVICE_ROLE_KEY are injected by Supabase — never commit them.
//
// Actions: status | claim | register_device. Any other/missing action is
// treated as claim when an invite code is present, otherwise as status —
// this endpoint never rejects a request for its action spelling, so old
// and new UI builds keep working against either function build.
const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (b: unknown, s = 200) =>
  new Response(JSON.stringify(b), {
    status: s,
    headers: { ...cors, "Content-Type": "application/json" },
  });

type RestResult = { ok: boolean; status: number; j: unknown };
const firstRow = (r: RestResult): Record<string, unknown> | null =>
  Array.isArray(r.j) ? ((r.j[0] as Record<string, unknown>) ?? null) : null;
const rows = (r: RestResult): unknown[] => (Array.isArray(r.j) ? r.j : []);
async function sha256Hex(input: string): Promise<string> {
  const d = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(input));
  return Array.from(new Uint8Array(d)).map((b) => b.toString(16).padStart(2, "0")).join("");
}
// Server-derived device fingerprint ("srv:" + sha256(ip|ua|platform)).
// The client cannot choose it; changing device_hash in the request changes nothing.
async function serverDeviceFp(req: Request, platform: string): Promise<string | null> {
  const ip = (req.headers.get("cf-connecting-ip") ??
    req.headers.get("x-real-ip") ??
    (req.headers.get("x-forwarded-for") ?? "").split(",")[0] ?? "").trim();
  const ua = (req.headers.get("user-agent") ?? "").trim().slice(0, 300);
  if (!ip && !ua) return null;
  return "srv:" + (await sha256Hex(`${ip}|${ua}|${platform}`));
}
const cleanCode = (v: unknown): string | null => {
  const c = typeof v === "string" ? v.trim().toUpperCase() : "";
  return c || null;
};

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return json({ ok: false, error: "method_not_allowed" }, 405);

  const url = Deno.env.get("SUPABASE_URL");
  const anon = Deno.env.get("SUPABASE_ANON_KEY");
  const service = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!url || !anon || !service) return json({ ok: false, error: "not_configured" }, 501);

  const auth = req.headers.get("Authorization") ?? "";
  if (!auth.startsWith("Bearer ")) return json({ ok: false, error: "unauthorized" }, 401);
  const userRes = await fetch(`${url}/auth/v1/user`, {
    headers: { apikey: anon, Authorization: auth },
  });
  if (!userRes.ok) {
    return json({ ok: false, error: "unauthorized", detail: userRes.status }, 401);
  }
  const uid = String((await userRes.json())?.id ?? "");
  if (!uid) return json({ ok: false, error: "unauthorized" }, 401);

  const rest = async (path: string, init: RequestInit = {}): Promise<RestResult> => {
    const r = await fetch(`${url}/rest/v1/${path}`, {
      ...init,
      headers: {
        // New sb_secret_ keys are not JWTs: apikey header only. Legacy
        // service_role JWTs go in both headers.
        apikey: service,
        ...(service.startsWith("sb_") ? {} : { Authorization: `Bearer ${service}` }),
        "Content-Type": "application/json",
        ...(init.headers ?? {}),
      },
    });
    const t = await r.text();
    let j: unknown = null;
    try { j = t ? JSON.parse(t) : null; } catch { /* keep null */ }
    return { ok: r.ok, status: r.status, j };
  };
  const rpc = (name: string, args: Record<string, unknown>) =>
    rest(`rpc/${name}`, { method: "POST", body: JSON.stringify(args) });
  const fail = (stage: string, r: RestResult) => {
    console.error(stage, r.status, JSON.stringify(r.j));
    return json({ ok: false, error: stage, stage, detail: r.j }, 502);
  };

  let body: Record<string, unknown> = {};
  try { body = await req.json(); } catch { /* empty body = status */ }

  const inviteCode = cleanCode(
    body.code ?? body.referral_code ?? body.invite_code ?? body.ref ?? body.referralCode,
  );
  const rawAction = String(body.action ?? body.type ?? body.op ?? body.method ?? "")
    .trim().toLowerCase().replace(/[-\s]+/g, "_");
  const action =
    rawAction === "claim" || rawAction === "claim_referral" || rawAction === "redeem" ||
        rawAction === "redeem_code" || rawAction === "apply_code"
      ? "claim"
      : rawAction === "register_device" || rawAction === "device"
      ? "register_device"
      : rawAction === "status" || rawAction === "get_status" || rawAction === ""
      ? "status"
      : inviteCode
      ? "claim"
      : "status";
  const rawHash = body.device_hash ?? body.deviceHash ?? body.install_id ?? body.device_id;
  const clientHash = typeof rawHash === "string" && rawHash ? rawHash.slice(0, 128) : null;
  const platform = typeof body.platform === "string" ? body.platform.slice(0, 20) : "web";
  // P0-1: the referral fingerprint is derived on the server from the request
  // itself (IP + user agent + platform) and never from a client-sent value.
  const deviceHash = await serverDeviceFp(req, platform);

  if (action === "register_device") {
    const r = await rpc("ed_register_device", {
      p_user: uid, p_hash: clientHash ?? deviceHash, p_platform: platform,
    });
    if (!r.ok) return fail("register_device_failed", r);
    const out = r.j && typeof r.j === "object" ? (r.j as Record<string, unknown>) : {};
    return json({ ok: out.ok !== false, ...out });
  }

  if (action === "claim") {
    if (!inviteCode) return json({ ok: false, status: "rejected", reason: "code_not_found" });
    // Device anti-abuse is mandatory (server RPC enforces it too);
    // the app always sends a stable install hash.
    if (!deviceHash) {
      return json({ ok: false, status: "rejected", reason: "device_required" });
    }
    const banR = await rpc("ed_ban_status", { p_user: uid }).catch(() => null);
    if (banR?.ok && (banR.j as { banned?: unknown })?.banned === true) {
      return json({ ok: false, status: "rejected", reason: "account_banned" }, 403);
    }
    // Specific reason instead of a generic failure when this account already
    // received its welcome week (auto-claimed from the invite link, claimed
    // manually before, or is Pro from a referral).
    const [mineR, profR, subR] = await Promise.all([
      rest(`referrals?invitee_id=eq.${uid}&select=status,reject_reason&limit=1`),
      rest(`profiles?user_id=eq.${uid}&select=referred_by`),
      rest(`subscriptions?user_id=eq.${uid}&select=plan,status,current_period_end,source`),
    ]);
    const mine0 = firstRow(mineR), prof0 = firstRow(profR), sub0 = firstRow(subR);
    const proFromReferral = sub0?.plan === "pro" && sub0?.status === "active" &&
      sub0?.source === "referral" && typeof sub0?.current_period_end === "string" &&
      new Date(sub0.current_period_end) > new Date();
    if (mine0?.status === "rewarded" || prof0?.referred_by || proFromReferral) {
      return json({ ok: false, status: "rejected", reason: "already_claimed" });
    }
    const r = await rpc("ed_claim_referral", {
      p_invitee: uid, p_code: inviteCode, p_device_hash: deviceHash, p_platform: platform,
    });
    if (!r.ok) return fail("claim_failed", r);
    const out = r.j && typeof r.j === "object" ? (r.j as Record<string, unknown>) : null;
    if (!out) return fail("claim_failed", r);
    // RPC returns {ok,status,reason?,days?,invitee_period_end?}; the UI
    // branches on status === rewarded|rejected|pending.
    return json({ ...out, ok: out.ok === true || out.status === "rewarded" });
  }

  // status: ensure profile + free subscription exist for ANY authenticated
  // user (email, Google, pre-existing), then read own rows. Errors surface
  // as a clear 502 naming the stage — never an empty "ok" payload.
  const ensured = await rpc("ed_ensure_profile", { p_user: uid });
  if (!ensured.ok) return fail("ensure_profile_failed", ensured);
  if (clientHash || deviceHash) {
    const dev = await rpc("ed_register_device", {
      p_user: uid, p_hash: clientHash ?? deviceHash, p_platform: platform,
    });
    if (!dev.ok) return fail("register_device_failed", dev);
  }

  const today = new Date().toISOString().slice(0, 10);
  const [profile, sub, referrals, claims, usage, myReferral, settings] = await Promise.all([
    rest(`profiles?user_id=eq.${uid}&select=user_id,referral_code,referred_by,created_at`),
    rest(`subscriptions?user_id=eq.${uid}&select=user_id,plan,status,current_period_end,source,updated_at`),
    rest(`referrals?inviter_id=eq.${uid}&select=status,reject_reason,created_at,rewarded_at&order=created_at.desc&limit=100`),
    rest(`reward_claims?user_id=eq.${uid}&select=kind,days,created_at&order=created_at.desc&limit=100`),
    rest(`ai_usage?user_id=eq.${uid}&day=eq.${today}&select=count`),
    rest(`referrals?invitee_id=eq.${uid}&select=status,reject_reason,created_at,rewarded_at&limit=1`),
    rest(`app_settings?select=key,value`),
  ]);
  const named = [
    ["profiles", profile], ["subscriptions", sub], ["referrals", referrals],
    ["reward_claims", claims], ["ai_usage", usage], ["referrals_invitee", myReferral],
  ] as const;
  const bad = named.find(([, r]) => !r.ok);
  if (bad) return fail("status_read_failed", bad[1]);

  const prof = firstRow(profile);
  if (!prof) return json({ ok: false, error: "profile_missing", stage: "profiles" }, 502);

  // Referral code: pre-existing profile rows can have referral_code NULL
  // and older ed_ensure_profile builds returned such rows unchanged, so
  // backfill here (generate + PATCH referral_code only, retry on 409).
  let code = cleanCode(prof.referral_code) ??
    cleanCode((ensured.j as { referral_code?: unknown } | null)?.referral_code);
  for (let attempt = 0; attempt < 5 && !code; attempt++) {
    const candidate = "ED" + crypto.randomUUID().replace(/-/g, "").slice(0, 8).toUpperCase();
    const patched = await rest(`profiles?user_id=eq.${uid}`, {
      method: "PATCH",
      headers: { Prefer: "return=representation" },
      body: JSON.stringify({ referral_code: candidate }),
    });
    if (patched.ok) code = cleanCode(firstRow(patched)?.referral_code) ?? candidate;
    else if (patched.status !== 409) return fail("referral_code_backfill_failed", patched);
  }
  if (!code) {
    return json({ ok: false, error: "referral_code_backfill_failed", stage: "profiles" }, 502);
  }

  const s = firstRow(sub);
  const periodEnd = typeof s?.current_period_end === "string" ? s.current_period_end : null;
  const isPro = s?.plan === "pro" && s?.status === "active" &&
    !!periodEnd && new Date(periodEnd) > new Date();

  const setting = (key: string, dflt: number): number => {
    if (!settings.ok) return dflt;
    const row = rows(settings).find(
      (r) => (r as { key?: string })?.key === key,
    ) as { value?: unknown } | undefined;
    const n = Number(row?.value);
    return Number.isFinite(n) && n > 0 ? n : dflt;
  };

  const mine = firstRow(myReferral);
  const referredBy = typeof prof.referred_by === "string" ? prof.referred_by : null;
  const proFromReferral = isPro && s?.source === "referral";
  const canClaim = !mine && !referredBy && !proFromReferral;
  const referralClaim = mine
    ? {
      status: String(mine.status ?? "pending"),
      reason: (mine.reject_reason as string | null) ??
        (mine.status === "rewarded" ? null : "already_claimed"),
      can_claim: false,
    }
    : referredBy || proFromReferral
    ? { status: "rewarded", reason: "already_claimed", can_claim: false }
    : { status: "none", reason: null, can_claim: true };

  // Canonical shape the UI reads (profile.referral_code,
  // subscription.is_pro/current_period_end, referrals, claims,
  // ai_used_today/ai_daily_limit, referral_claim, can_claim_referral),
  // plus flat aliases and a nested status mirror for older UI builds.
  const profileOut = {
    user_id: uid,
    referral_code: code,
    referralCode: code,
    invite_code: code,
    referred_by: referredBy,
    created_at: prof.created_at ?? null,
  };
  const subscriptionOut = {
    user_id: uid,
    plan: isPro ? "pro" : "free",
    status: typeof s?.status === "string" ? s.status : "active",
    current_period_end: periodEnd,
    expires_at: periodEnd,
    source: s?.source ?? null,
    is_pro: isPro,
    isPremium: isPro,
  };
  const statusOut = {
    ok: true,
    profile: profileOut,
    referral_code: code,
    referralCode: code,
    invite_code: code,
    subscription: subscriptionOut,
    plan: subscriptionOut.plan,
    is_pro: isPro,
    isPremium: isPro,
    current_period_end: periodEnd,
    expires_at: periodEnd,
    referrals: rows(referrals),
    referral_claim: referralClaim,
    can_claim_referral: canClaim,
    claims: rows(claims),
    ai_used_today: Number(firstRow(usage)?.count ?? 0) || 0,
    ai_daily_limit: setting(isPro ? "ai_daily_limit_pro" : "ai_daily_limit_free", isPro ? 100 : 10),
    pro_price_sar_monthly: setting("pro_price_sar_monthly", 20),
    referral_reward_days: setting("referral_reward_days", 7),
  };
  return json({ ...statusOut, status: statusOut });
});
