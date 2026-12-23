-- Align live schema with migration/RPCs. Live profiles pre-existed as
-- (user_id, referral_code, referred_by, created_at, updated_at) with no
-- display_name, so ed_ensure_profile inserts failed for new users and the
-- subscriptions status select of display_name failed. Safe to re-run.
alter table public.profiles add column if not exists display_name text;
alter table public.profiles add column if not exists updated_at timestamptz not null default now();
alter table public.subscriptions add column if not exists source text;
alter table public.subscriptions add column if not exists updated_at timestamptz not null default now();
-- service_role grants on the actual tables only (no plans/admins tables live).
grant select, insert, update, delete on
  public.app_settings, public.profiles, public.subscriptions,
  public.subscription_events, public.referrals, public.reward_claims,
  public.devices, public.ai_usage
to service_role;
grant execute on function public.ed_ensure_profile(uuid),
  public.ed_grant_days(uuid,int,text,text), public.ed_register_device(uuid,text,text),
  public.ed_claim_referral(uuid,text,text,text), public.ed_ai_consume(uuid)
to service_role;
notify pgrst, 'reload schema';
