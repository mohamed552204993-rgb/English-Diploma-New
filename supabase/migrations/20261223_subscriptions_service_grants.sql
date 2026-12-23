-- Fix: Edge Function reads via service_role; new tables do not always get
-- service_role table privileges by default (RLS bypass != table GRANT).
grant select, insert, update, delete on
  public.app_settings, public.profiles, public.subscriptions,
  public.subscription_events, public.referrals, public.reward_claims,
  public.devices, public.ai_usage, public.admins, public.admin_audit_log
to service_role;
grant execute on function public.ed_ensure_profile(uuid),
  public.ed_grant_days(uuid,int,text,text), public.ed_register_device(uuid,text,text),
  public.ed_claim_referral(uuid,text,text,text), public.ed_ai_consume(uuid)
to service_role;
notify pgrst, 'reload schema';
