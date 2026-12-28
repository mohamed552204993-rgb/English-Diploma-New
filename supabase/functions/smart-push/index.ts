// Smart push sender skeleton (إشعارات ذكية — دفع خادمي), 2026-12-28.
// NOT DEPLOYED by this change: file only, awaiting Mohammed's order.
//
// There is deliberately NO credential in this file. The FCM service
// account would be supplied later as a Supabase secret (never in app
// code or GitHub), e.g.:
//   supabase secrets set FCM_SERVICE_ACCOUNT_JSON=...   (Mohammed pastes it)
// Until that secret exists this function sends nothing and answers
// { ok:false, error:"not_configured" } with HTTP 503, so a premature
// deploy can never spam students or fail silently.
//
// When configured in a future, separately approved step, the sender
// would: verify the caller, read enabled rows from ed_push_tokens
// with the service role, apply the same planner rules as the client
// (cap, sleep hours, per-type opt-out, no invented events), and post
// to FCM HTTP v1. That sending path is intentionally not implemented
// here — local notifications cover the Android app today.

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers":
    "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

function json(body: unknown, status: number): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...cors, "Content-Type": "application/json" },
  });
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") {
    return json({ ok: false, error: "method_not_allowed" }, 405);
  }

  const fcmSecret = Deno.env.get("FCM_SERVICE_ACCOUNT_JSON");
  if (!fcmSecret) {
    // No secret configured: send nothing, say so plainly.
    return json({ ok: false, error: "not_configured", sent: 0 }, 503);
  }

  // A secret exists but the sending path has not been built/approved
  // yet; still send nothing rather than half-implement FCM auth here.
  return json({ ok: false, error: "sender_not_implemented", sent: 0 }, 501);
});
