-- English Diploma: subscriptions + referrals (phase 2-5)
-- Safe to re-run. Does not touch progress/daily_champion_scores or auth data.
create extension if not exists pgcrypto;

create table if not exists public.app_settings(
  key text primary key, value jsonb not null, updated_at timestamptz not null default now());
insert into public.app_settings(key,value) values
 ('referrals_enabled','true'::jsonb),('referral_reward_days','7'::jsonb),
 ('ai_daily_limit_free','10'::jsonb),('ai_daily_limit_pro','100'::jsonb),
 ('pro_price_sar_monthly','20'::jsonb),('referral_max_per_day','20'::jsonb)
on conflict(key) do nothing;

create table if not exists public.profiles(
  user_id uuid primary key references auth.users(id) on delete cascade,
  display_name text, referral_code text not null unique,
  referred_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now());
create table if not exists public.subscriptions(
  user_id uuid primary key references auth.users(id) on delete cascade,
  plan text not null default 'free' check(plan in('free','pro')),
  status text not null default 'active' check(status in('active','expired','canceled')),
  current_period_end timestamptz, source text,
  updated_at timestamptz not null default now());
create table if not exists public.subscription_events(
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  kind text not null, days int not null default 0,
  period_end_before timestamptz, period_end_after timestamptz,
  ref_id text, created_at timestamptz not null default now());
create unique index if not exists subscription_events_once
  on public.subscription_events(user_id,kind,ref_id) where ref_id is not null;
create table if not exists public.referrals(
  id uuid primary key default gen_random_uuid(),
  inviter_id uuid not null references auth.users(id) on delete cascade,
  invitee_id uuid not null unique references auth.users(id) on delete cascade,
  code_used text not null,
  status text not null default 'pending' check(status in('pending','rewarded','rejected')),
  reject_reason text, device_hash text, platform text,
  created_at timestamptz not null default now(), rewarded_at timestamptz,
  check(inviter_id<>invitee_id));
create table if not exists public.reward_claims(
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  referral_id uuid not null references public.referrals(id) on delete cascade,
  kind text not null check(kind in('inviter','invitee')), days int not null,
  created_at timestamptz not null default now(), unique(referral_id,kind));
create table if not exists public.devices(
  id uuid primary key default gen_random_uuid(),
  install_hash text not null unique,
  user_id uuid references auth.users(id) on delete set null,
  platform text, welcome_reward_claimed boolean not null default false,
  welcome_user_id uuid references auth.users(id) on delete set null,
  first_seen timestamptz not null default now(), last_seen timestamptz not null default now());
create table if not exists public.ai_usage(
  user_id uuid not null references auth.users(id) on delete cascade,
  day date not null default current_date, count int not null default 0,
  primary key(user_id,day));
create table if not exists public.admins(
  user_id uuid primary key references auth.users(id) on delete cascade,
  created_at timestamptz not null default now());
create table if not exists public.admin_audit_log(
  id uuid primary key default gen_random_uuid(),
  admin_id uuid references auth.users(id) on delete set null,
  action text not null, details jsonb, created_at timestamptz not null default now());

alter table public.app_settings enable row level security;
alter table public.profiles enable row level security;
alter table public.subscriptions enable row level security;
alter table public.subscription_events enable row level security;
alter table public.referrals enable row level security;
alter table public.reward_claims enable row level security;
alter table public.devices enable row level security;
alter table public.ai_usage enable row level security;
alter table public.admins enable row level security;
alter table public.admin_audit_log enable row level security;

drop policy if exists settings_read on public.app_settings;
create policy settings_read on public.app_settings for select to authenticated using(true);
drop policy if exists profiles_own on public.profiles;
create policy profiles_own on public.profiles for select to authenticated using(user_id=auth.uid());
drop policy if exists subs_own on public.subscriptions;
create policy subs_own on public.subscriptions for select to authenticated using(user_id=auth.uid());
drop policy if exists events_own on public.subscription_events;
create policy events_own on public.subscription_events for select to authenticated using(user_id=auth.uid());
drop policy if exists referrals_own on public.referrals;
create policy referrals_own on public.referrals for select to authenticated
  using(inviter_id=auth.uid() or invitee_id=auth.uid());
drop policy if exists claims_own on public.reward_claims;
create policy claims_own on public.reward_claims for select to authenticated using(user_id=auth.uid());
drop policy if exists devices_own on public.devices;
create policy devices_own on public.devices for select to authenticated using(user_id=auth.uid());
drop policy if exists ai_usage_own on public.ai_usage;
create policy ai_usage_own on public.ai_usage for select to authenticated using(user_id=auth.uid());
-- admins/audit: no client policy = no client access.

revoke insert,update,delete on public.app_settings,public.profiles,public.subscriptions,
 public.subscription_events,public.referrals,public.reward_claims,public.devices,
 public.ai_usage,public.admins,public.admin_audit_log from anon,authenticated;
grant select on public.app_settings,public.profiles,public.subscriptions,
 public.subscription_events,public.referrals,public.reward_claims,public.devices,
 public.ai_usage to authenticated;

create or replace function public.ed_setting_int(k text, d int)
returns int language sql stable security definer set search_path=public as $$
 select coalesce((select (value)::text::int from public.app_settings where key=k),d) $$;

create or replace function public.ed_ensure_profile(p_user uuid)
returns public.profiles language plpgsql security definer set search_path=public as $$
declare r public.profiles; code text; nm text;
begin
 select * into r from public.profiles where user_id=p_user;
 if found then
   insert into public.subscriptions(user_id) values(p_user) on conflict(user_id) do nothing;
   return r;
 end if;
 select coalesce(raw_user_meta_data->>'full_name',split_part(email,'@',1)) into nm
   from auth.users where id=p_user;
 loop
   code:='ED'||upper(substr(replace(gen_random_uuid()::text,'-',''),1,8));
   begin
     insert into public.profiles(user_id,display_name,referral_code)
     values(p_user,nm,code) returning * into r; exit;
   exception when unique_violation then
     select * into r from public.profiles where user_id=p_user;
     if found then exit; end if;
   end;
 end loop;
 insert into public.subscriptions(user_id) values(p_user) on conflict(user_id) do nothing;
 return r;
end $$;

create or replace function public.ed_handle_new_user()
returns trigger language plpgsql security definer set search_path=public as $$
begin perform public.ed_ensure_profile(new.id); return new; end $$;
drop trigger if exists ed_on_auth_user_created on auth.users;
create trigger ed_on_auth_user_created after insert on auth.users
 for each row execute function public.ed_handle_new_user();
-- Backfill existing accounts (codes + free subscription rows only).
do $$ declare u record; begin
 for u in select id from auth.users loop perform public.ed_ensure_profile(u.id); end loop;
end $$;

create or replace function public.ed_grant_days(p_user uuid,p_days int,p_kind text,p_ref text)
returns timestamptz language plpgsql security definer set search_path=public as $$
declare before_ts timestamptz; after_ts timestamptz; ev uuid;
begin
 perform public.ed_ensure_profile(p_user);
 select current_period_end into before_ts from public.subscriptions where user_id=p_user for update;
 after_ts:=greatest(now(),coalesce(before_ts,now())) + make_interval(days=>p_days);
 insert into public.subscription_events(user_id,kind,days,period_end_before,period_end_after,ref_id)
 values(p_user,p_kind,p_days,before_ts,after_ts,p_ref)
 on conflict(user_id,kind,ref_id) where ref_id is not null do nothing returning id into ev;
 if ev is null then return before_ts; end if; -- already granted: no double days
 update public.subscriptions set plan='pro',status='active',current_period_end=after_ts,
   source=p_kind,updated_at=now() where user_id=p_user;
 return after_ts;
end $$;

create or replace function public.ed_register_device(p_user uuid,p_hash text,p_platform text)
returns jsonb language plpgsql security definer set search_path=public as $$
begin
 if p_hash is null or length(p_hash)<16 then return jsonb_build_object('ok',false,'reason','bad_device'); end if;
 insert into public.devices(install_hash,user_id,platform)
 values(p_hash,p_user,left(coalesce(p_platform,'web'),20))
 on conflict(install_hash) do update set user_id=excluded.user_id,last_seen=now(),
   platform=excluded.platform;
 return jsonb_build_object('ok',true);
end $$;

create or replace function public.ed_claim_referral(
 p_invitee uuid,p_code text,p_device_hash text,p_platform text)
returns jsonb language plpgsql security definer set search_path=public as $$
declare inv public.profiles; ref public.referrals; days int; dev public.devices;
        confirmed timestamptz; today_count int; claim_id uuid;
begin
 if coalesce((select value from public.app_settings where key='referrals_enabled'),'true'::jsonb)<>'true'::jsonb then
   return jsonb_build_object('ok',false,'status','rejected','reason','referrals_disabled'); end if;
 select email_confirmed_at into confirmed from auth.users where id=p_invitee;
 if confirmed is null then
   return jsonb_build_object('ok',false,'status','pending','reason','email_not_confirmed'); end if;
 perform public.ed_ensure_profile(p_invitee);
 select * into ref from public.referrals where invitee_id=p_invitee;
 if found then
   return jsonb_build_object('ok',ref.status='rewarded','status',ref.status,
     'reason',coalesce(ref.reject_reason,'already_claimed')); end if;
 select * into inv from public.profiles where referral_code=upper(trim(coalesce(p_code,'')));
 if not found then return jsonb_build_object('ok',false,'status','rejected','reason','code_not_found'); end if;
 if inv.user_id=p_invitee then
   return jsonb_build_object('ok',false,'status','rejected','reason','self_referral'); end if;
 select count(*) into today_count from public.referrals
   where inviter_id=inv.user_id and status='rewarded' and rewarded_at>now()-interval '1 day';
 days:=public.ed_setting_int('referral_reward_days',7);
 -- Device anti-abuse: one welcome reward per install hash; reward only, never account block.
 if p_device_hash is not null and length(p_device_hash)>=16 then
   perform public.ed_register_device(p_invitee,p_device_hash,p_platform);
   select * into dev from public.devices where install_hash=p_device_hash for update;
   if dev.welcome_reward_claimed and dev.welcome_user_id is distinct from p_invitee then
     insert into public.referrals(inviter_id,invitee_id,code_used,status,reject_reason,device_hash,platform)
     values(inv.user_id,p_invitee,upper(trim(p_code)),'rejected','device_already_rewarded',p_device_hash,p_platform)
     returning * into ref;
     return jsonb_build_object('ok',false,'status','rejected','reason','device_already_rewarded');
   end if;
 end if;
 if today_count>=public.ed_setting_int('referral_max_per_day',20) then
   return jsonb_build_object('ok',false,'status','pending','reason','daily_referral_limit'); end if;
 insert into public.referrals(inviter_id,invitee_id,code_used,status,device_hash,platform,rewarded_at)
 values(inv.user_id,p_invitee,upper(trim(p_code)),'rewarded',p_device_hash,p_platform,now())
 returning * into ref;
 update public.profiles set referred_by=inv.user_id where user_id=p_invitee and referred_by is null;
 insert into public.reward_claims(user_id,referral_id,kind,days)
 values(p_invitee,ref.id,'invitee',days) on conflict(referral_id,kind) do nothing returning id into claim_id;
 if claim_id is not null then
   perform public.ed_grant_days(p_invitee,days,'grant_referral_invitee',ref.id::text); end if;
 claim_id:=null;
 insert into public.reward_claims(user_id,referral_id,kind,days)
 values(inv.user_id,ref.id,'inviter',days) on conflict(referral_id,kind) do nothing returning id into claim_id;
 if claim_id is not null then
   perform public.ed_grant_days(inv.user_id,days,'grant_referral_inviter',ref.id::text); end if;
 if p_device_hash is not null and length(p_device_hash)>=16 then
   update public.devices set welcome_reward_claimed=true,welcome_user_id=p_invitee
   where install_hash=p_device_hash; end if;
 return jsonb_build_object('ok',true,'status','rewarded','days',days,
   'invitee_period_end',(select current_period_end from public.subscriptions where user_id=p_invitee));
end $$;

create or replace function public.ed_ai_consume(p_user uuid)
returns jsonb language plpgsql security definer set search_path=public as $$
declare is_pro boolean; lim int; cnt int;
begin
 perform public.ed_ensure_profile(p_user);
 select (plan='pro' and status='active' and current_period_end>now()) into is_pro
   from public.subscriptions where user_id=p_user;
 lim:=public.ed_setting_int(case when is_pro then 'ai_daily_limit_pro' else 'ai_daily_limit_free' end,
                            case when is_pro then 100 else 10 end);
 insert into public.ai_usage(user_id,day,count) values(p_user,current_date,1)
 on conflict(user_id,day) do update set count=public.ai_usage.count+1
   where public.ai_usage.count<lim returning count into cnt;
 if cnt is null then
   select count into cnt from public.ai_usage where user_id=p_user and day=current_date;
   return jsonb_build_object('allowed',false,'plan',case when is_pro then 'pro' else 'free' end,
     'used',coalesce(cnt,lim),'limit',lim);
 end if;
 return jsonb_build_object('allowed',true,'plan',case when is_pro then 'pro' else 'free' end,
   'used',cnt,'limit',lim);
end $$;

-- Sensitive RPCs: service role (Edge Functions) only, never the client.
revoke execute on function public.ed_ensure_profile(uuid),
 public.ed_grant_days(uuid,int,text,text),public.ed_register_device(uuid,text,text),
 public.ed_claim_referral(uuid,text,text,text),public.ed_ai_consume(uuid),
 public.ed_setting_int(text,int) from public,anon,authenticated;
grant execute on function public.ed_ensure_profile(uuid),
 public.ed_grant_days(uuid,int,text,text),public.ed_register_device(uuid,text,text),
 public.ed_claim_referral(uuid,text,text,text),public.ed_ai_consume(uuid)
 to service_role;
notify pgrst,'reload schema';
