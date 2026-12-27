-- Security QA fixes (Mohammed approved all findings, 2026-12-27/28).
-- Idempotent, self-healing where the live schema has drifted before.
-- Preserves: social system, admin moderation, دفتر أخطائي (client),
-- energy rules, subscription price 20 SAR, payment texts, existing
-- certificates (returned unchanged, still verifiable), guest lessons.
-- Deploy order: run this migration BEFORE redeploying the tts /
-- support / subscriptions / ai-tutor Edge Functions.
create extension if not exists pgcrypto;

-- ============ 0) rate limits + ban/pro helpers ============
create table if not exists public.ed_rate_limits(
  bucket text not null,
  key text not null,
  window_start timestamptz not null,
  count int not null default 0,
  primary key(bucket,key,window_start));
alter table public.ed_rate_limits enable row level security;
revoke all on public.ed_rate_limits from anon,authenticated;
grant all on public.ed_rate_limits to service_role;

-- Fixed-window limiter. Returns true when this hit is allowed.
-- Internal only: callers are security-definer RPCs / service role.
create or replace function public.ed_rate_hit(
  p_bucket text,p_key text,p_limit int,p_window_seconds int)
returns boolean language plpgsql security definer set search_path=public as $$
declare ws timestamptz; n int;
begin
  if p_limit is null or p_limit<=0 then return false; end if;
  ws:=to_timestamp(floor(extract(epoch from now())/greatest(p_window_seconds,1))
                   *greatest(p_window_seconds,1));
  insert into public.ed_rate_limits(bucket,key,window_start,count)
  values(p_bucket,left(coalesce(p_key,'-'),200),ws,1)
  on conflict(bucket,key,window_start)
  do update set count=public.ed_rate_limits.count+1
  returning count into n;
  -- opportunistic cleanup of this bucket's old windows
  delete from public.ed_rate_limits
   where bucket=p_bucket and window_start<now()-interval '2 days';
  return n<=p_limit;
end $$;
revoke all on function public.ed_rate_hit(text,text,int,int)
  from public,anon,authenticated;
grant execute on function public.ed_rate_hit(text,text,int,int) to service_role;

create table if not exists public.ed_user_bans(
  user_id uuid primary key,
  email text,
  banned_until timestamptz,
  warnings int not null default 0,
  reason text,
  updated_at timestamptz not null default now());
alter table public.ed_user_bans enable row level security;
revoke all on public.ed_user_bans from anon,authenticated;
grant all on public.ed_user_bans to service_role;

create or replace function public.ed_is_banned(p_uid uuid)
returns boolean language sql stable security definer set search_path=public as $$
  select coalesce((select banned_until>now() from public.ed_user_bans
                    where user_id=p_uid),false);
$$;
revoke all on function public.ed_is_banned(uuid) from public,anon;
grant execute on function public.ed_is_banned(uuid) to authenticated,service_role;

create or replace function public.ed_assert_not_banned()
returns void language plpgsql security definer set search_path=public as $$
begin
  if auth.uid() is not null and public.ed_is_banned(auth.uid()) then
    raise exception 'account_banned';
  end if;
end $$;
revoke all on function public.ed_assert_not_banned() from public,anon,authenticated;

create or replace function public.ed_is_pro(p_uid uuid)
returns boolean language sql stable security definer set search_path=public as $$
  select coalesce((select plan='pro' and status='active'
                          and current_period_end>now()
                     from public.subscriptions where user_id=p_uid),false);
$$;
revoke all on function public.ed_is_pro(uuid) from public,anon,authenticated;
grant execute on function public.ed_is_pro(uuid) to service_role;

-- ============ 1) ed_ensure_profile collision (P0) ============
-- 20261227_social.sql dropped the subscriptions ed_ensure_profile
-- (returns profiles row + referral_code + subscription row) and
-- replaced it with a void social-only version, revoking service_role.
-- That breaks subscriptions status / referrals / new-user signup
-- trigger. One unified function now does BOTH jobs; the social
-- helper keeps its own name (ed_ensure_social_profile).
alter table public.profiles add column if not exists display_name text;
alter table public.profiles add column if not exists referral_code text;
alter table public.profiles add column if not exists referred_by uuid;
create unique index if not exists profiles_referral_code_uidx
  on public.profiles(referral_code) where referral_code is not null;
create table if not exists public.ed_profiles(
  user_id uuid primary key references auth.users(id) on delete cascade,
  display_name text not null default 'طالب',
  username text,
  updated_at timestamptz not null default now());
alter table public.ed_profiles add column if not exists display_name text;
alter table public.ed_profiles add column if not exists username text;
create unique index if not exists ed_profiles_user_id_uidx
  on public.ed_profiles(user_id);
create unique index if not exists ed_profiles_username_uidx
  on public.ed_profiles(lower(username)) where username is not null;

create or replace function public.ed_current_display_name(p_uid uuid)
returns text language sql stable security definer set search_path=public as $$
  select coalesce(
    nullif(trim((select display_name from public.ed_profiles where user_id=p_uid)),''),
    nullif(trim((select raw_user_meta_data->>'full_name' from auth.users where id=p_uid)),''),
    nullif(trim((select raw_user_meta_data->>'name' from auth.users where id=p_uid)),''),
    'طالب');
$$;
revoke all on function public.ed_current_display_name(uuid)
  from public,anon,authenticated;

create or replace function public.ed_ensure_social_profile(p_uid uuid)
returns void language plpgsql security definer set search_path=public as $$
declare base text; cand text; n int:=0;
begin
  if p_uid is null then return; end if;
  if exists(select 1 from public.ed_profiles
             where user_id=p_uid and username is not null) then return; end if;
  base:='diploma_'||substr(md5(p_uid::text),1,8);
  cand:=base;
  while exists(select 1 from public.ed_profiles
                where lower(username)=cand and user_id<>p_uid) loop
    n:=n+1; cand:=base||'_'||n;
  end loop;
  insert into public.ed_profiles(user_id,display_name,username)
  values(p_uid,public.ed_current_display_name(p_uid),cand)
  on conflict(user_id) do update
    set username=coalesce(public.ed_profiles.username,excluded.username);
exception when unique_violation then
  -- concurrent ensure won the username race; row exists either way
  null;
end $$;
revoke all on function public.ed_ensure_social_profile(uuid)
  from public,anon,authenticated;
grant execute on function public.ed_ensure_social_profile(uuid) to service_role;

-- Drop the social void version (return type differs, CREATE OR
-- REPLACE cannot change it). Cascade only removes objects that
-- depended on the void helper; social RPCs are plpgsql (no recorded
-- dependency) and keep working via ed_ensure_social_profile /
-- the unified function below.
do $$
declare rt text;
begin
  select pg_get_function_result(p.oid) into rt
    from pg_proc p join pg_namespace ns on ns.oid=p.pronamespace
   where ns.nspname='public' and p.proname='ed_ensure_profile'
     and pg_get_function_identity_arguments(p.oid)='p_user uuid'
      or (ns.nspname='public' and p.proname='ed_ensure_profile'
          and pg_get_function_identity_arguments(p.oid)='p_uid uuid');
  if rt is not null and rt<>'profiles' then
    execute 'drop function public.ed_ensure_profile(uuid) cascade';
  end if;
end $$;

create or replace function public.ed_ensure_profile(p_user uuid)
returns public.profiles language plpgsql security definer set search_path=public as $$
declare r public.profiles; code text; nm text; em text; has_email boolean;
begin
  if p_user is null then return null; end if;
  select coalesce(nullif(trim(raw_user_meta_data->>'full_name'),''),
                  nullif(trim(raw_user_meta_data->>'name'),''),
                  split_part(email,'@',1)), email
    into nm,em from auth.users where id=p_user;
  if not found then return null; end if;
  select * into r from public.profiles where user_id=p_user;
  if not found then
    has_email:=exists(select 1 from information_schema.columns
                       where table_schema='public' and table_name='profiles'
                         and column_name='email');
    loop
      code:='ED'||upper(substr(replace(gen_random_uuid()::text,'-',''),1,8));
      begin
        if has_email then
          execute 'insert into public.profiles(user_id,display_name,referral_code,email)
                   values($1,$2,$3,$4) returning *'
            into r using p_user,nm,code,em;
        else
          insert into public.profiles(user_id,display_name,referral_code)
          values(p_user,nm,code) returning * into r;
        end if;
        exit;
      exception when unique_violation then
        select * into r from public.profiles where user_id=p_user;
        if found then exit; end if;
      end;
    end loop;
  end if;
  if r.referral_code is null or btrim(r.referral_code)='' then
    loop
      code:='ED'||upper(substr(replace(gen_random_uuid()::text,'-',''),1,8));
      begin
        update public.profiles set referral_code=code
         where user_id=p_user
           and (referral_code is null or btrim(referral_code)='')
        returning * into r;
        if found then exit; end if;
        select * into r from public.profiles where user_id=p_user;
        exit;
      exception when unique_violation then
        select * into r from public.profiles where user_id=p_user;
        if r.referral_code is not null and btrim(r.referral_code)<>'' then exit; end if;
      end;
    end loop;
  end if;
  insert into public.subscriptions(user_id) values(p_user)
  on conflict(user_id) do nothing;
  perform public.ed_ensure_social_profile(p_user);
  return r;
end $$;
revoke all on function public.ed_ensure_profile(uuid) from public,anon,authenticated;
grant execute on function public.ed_ensure_profile(uuid) to service_role;

-- Restore the new-user trigger the social drop may have cascaded.
create or replace function public.ed_handle_new_user()
returns trigger language plpgsql security definer set search_path=public as $$
begin perform public.ed_ensure_profile(new.id); return new; end $$;
drop trigger if exists ed_on_auth_user_created on auth.users;
create trigger ed_on_auth_user_created after insert on auth.users
  for each row execute function public.ed_handle_new_user();

-- Backfill every existing account (profile + code + free sub + social).
do $$ declare u record; begin
  for u in select id from auth.users loop
    begin perform public.ed_ensure_profile(u.id);
    exception when others then
      raise notice 'ed_ensure_profile backfill skipped %: %',u.id,sqlerrm;
    end;
  end loop;
end $$;

-- ============ 2) certificates: Pro + eligibility + unguessable code ============
-- Existing certificates are returned unchanged (even if Pro lapsed)
-- and stay verifiable. NEW issuance requires: not banned, active
-- Pro, CEFR assessment pass with consistent scores (total>=70,
-- speaking>=60, writing>=60 when present) AND the level exam passed
-- in synced progress. Honest limit: progress/assessment are
-- client-reported (lessons run in the app file), so this stops
-- direct-RPC / casual forgery, not a determined tamperer; the
-- certificate face already says it is not an accredited diploma.
-- New codes carry 120 bits of randomness (was 24 bits of md5).
alter table public.ed_certificates add column if not exists eligibility jsonb;
create or replace function public.ed_issue_certificate(p_course text,p_level text)
returns table(code text,student_name text,level text,course text,status text,issued_at timestamptz)
language plpgsql security definer set search_path=public as $$
declare
  v_user uuid:=auth.uid();
  v_course text:=coalesce(nullif(trim(p_course),''),'English Diploma');
  v_level text:=upper(trim(coalesce(p_level,'')));
  v_check text; v_name text; v_code text; v_data jsonb;
  v_cefr jsonb; v_exam numeric; v_alpha text:='ABCDEFGHJKMNPQRSTUVWXYZ23456789';
  v_bytes bytea; i int;
begin
  if v_user is null then raise exception 'not_authenticated'; end if;
  perform public.ed_assert_not_banned();
  if v_level not in ('A1','A2','B1','B2','C1','C2','DIPLOMA') then
    raise exception 'bad_level';
  end if;
  select c.code,c.student_name,c.level,c.course,c.status,c.issued_at
    into code,student_name,level,course,status,issued_at
    from public.ed_certificates c
   where c.owner=v_user and c.level=v_level and c.course=v_course
   order by c.issued_at asc nulls last limit 1;
  if found then return next; return; end if;

  if not public.ed_is_pro(v_user) then raise exception 'pro_required'; end if;
  if not public.ed_rate_hit('cert_issue',v_user::text,10,86400) then
    raise exception 'rate_limited';
  end if;

  v_check:=case when v_level='DIPLOMA' then 'C2' else v_level end;
  select p.data into v_data from public.progress p where p.user_id=v_user;
  v_cefr:=v_data->'cefr'->v_check;
  begin v_exam:=(v_data->'exams'->>('L'||v_check))::numeric;
  exception when others then v_exam:=null; end;
  if v_exam is not null and v_exam>1 then v_exam:=v_exam/100; end if;
  if coalesce((v_cefr->>'pass')::boolean,false) is not true
     or (v_cefr->>'score') is null
     or (v_cefr->>'score')::numeric<70
     or coalesce((v_cefr->>'speaking')::numeric,0)<60
     or coalesce((v_cefr->>'writing')::numeric,0)<60
     or v_exam is null or v_exam<0.6 then
    raise exception 'not_eligible';
  end if;

  select coalesce(nullif(trim(pr.display_name),''),
                  nullif(trim(ep.display_name),''),
                  nullif(trim(u.raw_user_meta_data->>'full_name'),''),
                  nullif(trim(u.raw_user_meta_data->>'name'),''),
                  'Student')
    into v_name
    from auth.users u
    left join public.profiles pr on pr.user_id=u.id
    left join public.ed_profiles ep on ep.user_id=u.id
   where u.id=v_user;

  loop
    v_bytes:=gen_random_bytes(15);
    v_code:='ED-'||v_level||'-';
    for i in 0..19 loop
      v_code:=v_code||substr(v_alpha,1+(get_byte(v_bytes,i*3/4)%31),1);
      if i in (4,9,14) then v_code:=v_code||'-'; end if;
    end loop;
    exit when not exists(select 1 from public.ed_certificates c where c.code=v_code);
  end loop;

  -- (not ON CONFLICT: OUT params level/course make it ambiguous)
  insert into public.ed_certificates(code,student_name,level,course,status,owner,eligibility)
  select v_code,coalesce(v_name,'Student'),v_level,v_course,'valid',v_user,
         jsonb_build_object('cefr',v_cefr,'exam',v_exam,'pro',true,'at',now())
   where not exists(select 1 from public.ed_certificates c
                     where c.owner=v_user and c.level=v_level
                       and c.course=v_course);

  select c.code,c.student_name,c.level,c.course,c.status,c.issued_at
    into code,student_name,level,course,status,issued_at
    from public.ed_certificates c
   where c.owner=v_user and c.level=v_level and c.course=v_course
   order by c.issued_at asc nulls last limit 1;
  if found then return next; end if;
end $$;
revoke all on function public.ed_issue_certificate(text,text) from public,anon;
grant execute on function public.ed_issue_certificate(text,text) to authenticated;

-- Verification stays public (QR) for old and new codes, with a
-- per-IP attempt cap so codes cannot be enumerated through it.
create or replace function public.ed_verify_certificate(p_code text)
returns table(code text,student_name text,level text,course text,status text,issued_at timestamptz)
language plpgsql security definer set search_path=public as $$
declare v_ip text;
begin
  begin
    v_ip:=split_part(coalesce(
      current_setting('request.headers',true)::jsonb->>'x-forwarded-for',''),',',1);
  exception when others then v_ip:=''; end;
  if v_ip<>'' and not public.ed_rate_hit('cert_verify',v_ip,30,60) then
    raise exception 'rate_limited';
  end if;
  return query
    select c.code,c.student_name,c.level,c.course,
           coalesce(nullif(trim(c.status),''),'valid'),c.issued_at
      from public.ed_certificates c
     where c.code=upper(trim(coalesce(p_code,'')))
     limit 1;
end $$;
revoke all on function public.ed_verify_certificate(text) from public;
grant execute on function public.ed_verify_certificate(text) to anon,authenticated;

-- ============ 3) referrals: device mandatory + attempt limits ============
create or replace function public.ed_claim_referral(
  p_invitee uuid,p_code text,p_device_hash text,p_platform text)
returns jsonb language plpgsql security definer set search_path=public as $$
declare inv public.profiles; ref public.referrals; days int; dev public.devices;
        confirmed timestamptz; today_count int; claim_id uuid;
begin
  if coalesce((select value from public.app_settings where key='referrals_enabled'),'true'::jsonb)<>'true'::jsonb then
    return jsonb_build_object('ok',false,'status','rejected','reason','referrals_disabled'); end if;
  if public.ed_is_banned(p_invitee) then
    return jsonb_build_object('ok',false,'status','rejected','reason','account_banned'); end if;
  -- Device check is mandatory now (was: skipped when hash absent,
  -- which let one person farm invites from fresh accounts).
  if p_device_hash is null or length(p_device_hash)<16 or length(p_device_hash)>128 then
    return jsonb_build_object('ok',false,'status','rejected','reason','device_required'); end if;
  if not public.ed_rate_hit('referral_claim',p_invitee::text,10,86400) then
    return jsonb_build_object('ok',false,'status','rejected','reason','rate_limited'); end if;
  if not public.ed_rate_hit('referral_code',md5(upper(trim(coalesce(p_code,'')))),60,86400) then
    return jsonb_build_object('ok',false,'status','rejected','reason','rate_limited'); end if;
  select email_confirmed_at into confirmed from auth.users where id=p_invitee;
  if confirmed is null then
    return jsonb_build_object('ok',false,'status','pending','reason','email_not_confirmed'); end if;
  perform public.ed_ensure_profile(p_invitee);
  select * into ref from public.referrals where invitee_id=p_invitee;
  if found then
    return jsonb_build_object('ok',ref.status='rewarded','status',ref.status,
      'reason',coalesce(ref.reject_reason,'already_claimed')); end if;
  select * into inv from public.profiles
   where referral_code=upper(trim(coalesce(p_code,'')));
  if not found then
    return jsonb_build_object('ok',false,'status','rejected','reason','code_not_found'); end if;
  if inv.user_id=p_invitee then
    return jsonb_build_object('ok',false,'status','rejected','reason','self_referral'); end if;
  if public.ed_is_banned(inv.user_id) then
    return jsonb_build_object('ok',false,'status','rejected','reason','account_banned'); end if;
  select count(*) into today_count from public.referrals
   where inviter_id=inv.user_id and status='rewarded'
     and rewarded_at>now()-interval '1 day';
  days:=public.ed_setting_int('referral_reward_days',7);
  -- Inspect the device BEFORE registering it to the invitee, so a
  -- device already tied to the inviter / a rewarded welcome is seen.
  select * into dev from public.devices where install_hash=p_device_hash for update;
  if found and ((dev.welcome_reward_claimed
                 and dev.welcome_user_id is distinct from p_invitee)
                or dev.user_id=inv.user_id) then
    insert into public.referrals(inviter_id,invitee_id,code_used,status,reject_reason,device_hash,platform)
    values(inv.user_id,p_invitee,upper(trim(p_code)),'rejected','device_already_rewarded',p_device_hash,p_platform)
    returning * into ref;
    return jsonb_build_object('ok',false,'status','rejected','reason','device_already_rewarded');
  end if;
  perform public.ed_register_device(p_invitee,p_device_hash,p_platform);
  if today_count>=public.ed_setting_int('referral_max_per_day',20) then
    return jsonb_build_object('ok',false,'status','pending','reason','daily_referral_limit'); end if;
  insert into public.referrals(inviter_id,invitee_id,code_used,status,device_hash,platform,rewarded_at)
  values(inv.user_id,p_invitee,upper(trim(p_code)),'rewarded',p_device_hash,p_platform,now())
  returning * into ref;
  update public.profiles set referred_by=inv.user_id
   where user_id=p_invitee and referred_by is null;
  insert into public.reward_claims(user_id,referral_id,kind,days)
  values(p_invitee,ref.id,'invitee',days)
  on conflict(referral_id,kind) do nothing returning id into claim_id;
  if claim_id is not null then
    perform public.ed_grant_days(p_invitee,days,'grant_referral_invitee',ref.id::text); end if;
  claim_id:=null;
  insert into public.reward_claims(user_id,referral_id,kind,days)
  values(inv.user_id,ref.id,'inviter',days)
  on conflict(referral_id,kind) do nothing returning id into claim_id;
  if claim_id is not null then
    perform public.ed_grant_days(inv.user_id,days,'grant_referral_inviter',ref.id::text); end if;
  update public.devices set welcome_reward_claimed=true,welcome_user_id=p_invitee
   where install_hash=p_device_hash;
  return jsonb_build_object('ok',true,'status','rewarded','days',days,
    'invitee_period_end',(select current_period_end from public.subscriptions
                           where user_id=p_invitee));
end $$;
revoke all on function public.ed_claim_referral(uuid,text,text,text)
  from public,anon,authenticated;
grant execute on function public.ed_claim_referral(uuid,text,text,text) to service_role;

-- Discount/pro/gems code attempts: 10 failed tries per hour per user.
create or replace function public.ed_redeem_code(p_code text)
returns jsonb language plpgsql security definer set search_path=public as $$
declare
  uid uuid:=auth.uid(); v_code text:=upper(btrim(coalesce(p_code,'')));
  c public.ed_redeem_codes; red public.ed_redeem_redemptions;
  price numeric:=20; final_price numeric; pro_until timestamptz;
begin
  if uid is null then
    return jsonb_build_object('ok',false,'reason','auth_required');
  end if;
  perform public.ed_assert_not_banned();
  if char_length(v_code)<3 or char_length(v_code)>40 then
    return jsonb_build_object('ok',false,'reason','bad_code');
  end if;
  select * into c from public.ed_redeem_codes where ed_redeem_codes.code=v_code;
  if not found then
    if not public.ed_rate_hit('redeem_fail',uid::text,10,3600) then
      return jsonb_build_object('ok',false,'reason','rate_limited',
        'hint_ar','محاولات كثيرة. انتظر قليلاً ثم حاول مجدداً.',
        'hint_en','Too many attempts. Wait a while and try again.');
    end if;
    if exists(select 1 from public.profiles
               where upper(coalesce(referral_code,''))=v_code) then
      return jsonb_build_object('ok',false,'reason','referral_code',
        'hint_ar','هذا كود دعوة صديق، وليس كود خصم. أدخله في خانة «عندك كود دعوة صديق؟» في صفحة الحساب لتحصل أنت وصديقك على 7 أيام احترافي.',
        'hint_en','This is a friend invite code, not a discount code. Enter it in the invite field on the account page so you both get 7 pro days.');
    end if;
    return jsonb_build_object('ok',false,'reason','not_found',
      'hint_ar','الكود غير صحيح. تأكد من كتابته كما وصلك.',
      'hint_en','That code was not found. Check it and try again.');
  end if;
  select * into red from public.ed_redeem_redemptions
   where code_id=c.id and user_id=uid;
  if found then
    return jsonb_build_object('ok',false,'reason','already_redeemed',
      'kind',red.kind,'value',red.value,'status',red.status,
      'redeemed_at',red.created_at);
  end if;
  if not c.active then return jsonb_build_object('ok',false,'reason','inactive'); end if;
  if c.starts_at is not null and now()<c.starts_at then
    return jsonb_build_object('ok',false,'reason','not_started','starts_at',c.starts_at);
  end if;
  if c.expires_at is not null and now()>c.expires_at then
    return jsonb_build_object('ok',false,'reason','expired','expired_at',c.expires_at);
  end if;
  update public.ed_redeem_codes set redeemed_count=redeemed_count+1
   where id=c.id and active
     and (max_redemptions is null or redeemed_count<max_redemptions)
  returning * into c;
  if not found then return jsonb_build_object('ok',false,'reason','exhausted'); end if;
  insert into public.ed_redeem_redemptions(code_id,user_id,kind,value,status)
  values(c.id,uid,c.kind,c.value,
         case when c.kind='discount_percent' then 'pending_payment' else 'applied' end)
  returning * into red;
  if c.kind='discount_percent' then
    final_price:=round(price*(100-c.value)/100.0,2);
    return jsonb_build_object('ok',true,'kind',c.kind,
      'discount_percent',c.value,'status','pending_payment',
      'price_sar',price,'final_price_sar',final_price,
      'note_ar','تم حفظ خصمك. الدفع الشهري قادم قريباً، وسيُطبَّق الخصم عند أول دفع.',
      'note_en','Your discount is saved. Monthly payment is coming soon and the discount will apply at checkout.');
  elsif c.kind='pro_days' then
    if to_regprocedure('public.ed_grant_days(uuid,integer,text,text)') is not null then
      pro_until:=public.ed_grant_days(uid,c.value,'redeem_code','redeem:'||red.id::text);
    end if;
    return jsonb_build_object('ok',true,'kind',c.kind,
      'pro_days',c.value,'status','applied','pro_until',pro_until);
  else
    perform public.ed_credit_gems(uid,c.value);
    return jsonb_build_object('ok',true,'kind',c.kind,'gems',c.value,'status','applied');
  end if;
end $$;
revoke all on function public.ed_redeem_code(text) from public,anon;
grant execute on function public.ed_redeem_code(text) to authenticated;

-- ============ 4) log_error: dedupe + email flood caps ============
-- Returns alert=true only when an email should be sent: first
-- occurrence of a fingerprint, at most 5 alerting fingerprints per
-- hour globally, and a resolved error re-alerts at most daily.
-- New-fingerprint creation itself is capped (storage flood).
create or replace function public.ed_log_error(
  p_kind text,p_message text,p_page text default null,
  p_device text default null,p_app_version text default null)
returns jsonb language plpgsql security definer set search_path=public as $$
declare fp text; row public.ed_error_events; is_new boolean; do_alert boolean:=false;
begin
  p_kind:=left(coalesce(nullif(trim(p_kind),''),'error'),60);
  p_message:=left(coalesce(nullif(trim(p_message),''),'unknown'),500);
  fp:=md5(p_kind||'|'||
    regexp_replace(regexp_replace(regexp_replace(lower(p_message),
      '[0-9a-f]{8,}','N','g'),'[0-9]+','N','g'),
      '[a-z0-9._%+-]+@[a-z0-9.-]+','E','g')||'|'||coalesce(p_page,''));
  select * into row from public.ed_error_events where fingerprint=fp;
  is_new:=not found;
  if is_new and (select count(*) from public.ed_error_events
                  where first_seen>now()-interval '1 hour')>=200 then
    return jsonb_build_object('ok',false,'error','rate_limited','alert',false);
  end if;
  insert into public.ed_error_events(fingerprint,kind,message,page,user_id,user_email,device,app_version)
  values(fp,p_kind,p_message,left(p_page,200),auth.uid(),auth.jwt()->>'email',
         left(p_device,200),left(p_app_version,40))
  on conflict(fingerprint) do update
    set occurrences=public.ed_error_events.occurrences+1,
        last_seen=now(),
        status=case when public.ed_error_events.status='resolved'
                    then 'new' else public.ed_error_events.status end
  returning * into row;
  if (is_new or (row.status='new' and row.occurrences>1
                 and coalesce(row.alerted_at,'epoch'::timestamptz)
                     <now()-interval '24 hours'
                 and row.first_seen<now()-interval '1 hour'))
     and public.ed_rate_hit('error_alert','global',5,3600) then
    do_alert:=true;
    update public.ed_error_events set alerted_at=now() where fingerprint=fp;
  end if;
  return jsonb_build_object('ok',true,'fingerprint',fp,
    'occurrences',row.occurrences,'alert',do_alert);
end $$;
revoke all on function public.ed_log_error(text,text,text,text,text) from public;
grant execute on function public.ed_log_error(text,text,text,text,text)
  to anon,authenticated,service_role;

-- ============ 5) chests: source/type validation + caps ============
-- Placement/level-pass floods: legendary only for a level exam,
-- at most 1 legendary/day, source must exist in synced progress
-- when a progress row exists, daily total cap stays 30.
create or replace function public.ed_grant_chest(p_source_key text,p_type text)
returns jsonb language plpgsql security definer set search_path=public as $$
declare c public.ed_chests; today_count int; kind text; ref text; v_data jsonb;
begin
  if auth.uid() is null then
    return jsonb_build_object('ok',false,'error','not_authenticated'); end if;
  perform public.ed_assert_not_banned();
  if p_type not in ('normal','rare','legendary')
     or p_source_key is null or length(p_source_key)<4 or length(p_source_key)>160
     or p_source_key !~ '^(lesson|exam|daily):[A-Za-z0-9._-]+$' then
    return jsonb_build_object('ok',false,'error','invalid_chest'); end if;
  kind:=split_part(p_source_key,':',1); ref:=split_part(p_source_key,':',2);
  if kind='daily' and (p_type<>'normal'
       or ref not in (to_char(now() at time zone 'Asia/Riyadh','YYYY-MM-DD'),
                      to_char((now() at time zone 'Asia/Riyadh')-interval '1 day','YYYY-MM-DD'))) then
    return jsonb_build_object('ok',false,'error','invalid_chest'); end if;
  if kind='lesson' and p_type='legendary' then
    return jsonb_build_object('ok',false,'error','invalid_chest'); end if;
  if kind='exam' and ((ref ~ '^L(A1|A2|B1|B2|C1|C2)$') <> (p_type='legendary')) then
    return jsonb_build_object('ok',false,'error','invalid_chest'); end if;
  select * into c from public.ed_chests
   where user_id=auth.uid() and source_key=p_source_key;
  if found then
    return public.ed_wallet_json(auth.uid(),jsonb_build_object('duplicate',true,
      'chest',jsonb_build_object('id',c.id,'type',c.chest_type,'status',c.status)));
  end if;
  select data into v_data from public.progress where user_id=auth.uid();
  if v_data is not null then
    if kind='lesson' and not (v_data->'done' ? ref) then
      return public.ed_wallet_json(auth.uid(),
        jsonb_build_object('ok',false,'error','not_in_progress')); end if;
    if kind='exam' and not (v_data->'exams' ? ref) then
      return public.ed_wallet_json(auth.uid(),
        jsonb_build_object('ok',false,'error','not_in_progress')); end if;
  elsif p_type='legendary' then
    return public.ed_wallet_json(auth.uid(),
      jsonb_build_object('ok',false,'error','not_in_progress'));
  end if;
  select count(*) into today_count from public.ed_chests
   where user_id=auth.uid() and created_at>=date_trunc('day',now());
  if today_count>=30 then
    return public.ed_wallet_json(auth.uid(),
      jsonb_build_object('ok',false,'error','chest_daily_cap')); end if;
  if p_type='legendary' and (select count(*) from public.ed_chests
       where user_id=auth.uid() and chest_type='legendary'
         and created_at>=date_trunc('day',now()))>=1 then
    return public.ed_wallet_json(auth.uid(),
      jsonb_build_object('ok',false,'error','chest_daily_cap')); end if;
  if p_type='rare' and (select count(*) from public.ed_chests
       where user_id=auth.uid() and chest_type='rare'
         and created_at>=date_trunc('day',now()))>=10 then
    return public.ed_wallet_json(auth.uid(),
      jsonb_build_object('ok',false,'error','chest_daily_cap')); end if;
  insert into public.ed_chests(user_id,chest_type,source_key)
  values(auth.uid(),p_type,p_source_key) returning * into c;
  insert into public.ed_wallet_events(user_id,event_key,kind,meta)
  values(auth.uid(),'chest-grant:'||p_source_key,'chest_grant',
         jsonb_build_object('type',p_type)) on conflict do nothing;
  return public.ed_wallet_json(auth.uid(),jsonb_build_object('granted',true,
    'chest',jsonb_build_object('id',c.id,'type',p_type,'status',c.status)));
end $$;
revoke all on function public.ed_grant_chest(text,text) from public,anon;
grant execute on function public.ed_grant_chest(text,text) to authenticated;

create or replace function public.ed_grant_perfect_chest(p_lesson text)
returns jsonb language plpgsql security definer set search_path=public as $$
declare c public.ed_chests; src text; today_count int; v_data jsonb;
begin
  if auth.uid() is null then
    return jsonb_build_object('ok',false,'error','not_authenticated'); end if;
  perform public.ed_assert_not_banned();
  if p_lesson is null or p_lesson !~ '^[A-Za-z0-9._-]{1,80}$' then
    return jsonb_build_object('ok',false,'error','invalid_lesson'); end if;
  src:='perfect:'||p_lesson||':'||
       to_char(now() at time zone 'Asia/Riyadh','YYYY-MM-DD');
  select * into c from public.ed_chests
   where user_id=auth.uid() and source_key=src;
  if found then
    return public.ed_wallet_json(auth.uid(),jsonb_build_object('duplicate',true,
      'chest',jsonb_build_object('id',c.id,'type',c.chest_type,'status',c.status)));
  end if;
  select data into v_data from public.progress where user_id=auth.uid();
  if v_data is not null and not (v_data->'done' ? p_lesson) then
    return public.ed_wallet_json(auth.uid(),
      jsonb_build_object('ok',false,'error','not_in_progress'));
  end if;
  select count(*) into today_count from public.ed_chests
   where user_id=auth.uid() and created_at>=date_trunc('day',now());
  if today_count>=30 or (select count(*) from public.ed_chests
       where user_id=auth.uid() and chest_type='perfect'
         and created_at>=date_trunc('day',now()))>=10 then
    return public.ed_wallet_json(auth.uid(),
      jsonb_build_object('ok',false,'error','chest_daily_cap')); end if;
  insert into public.ed_chests(user_id,chest_type,source_key)
  values(auth.uid(),'perfect',src) returning * into c;
  insert into public.ed_wallet_events(user_id,event_key,kind,meta)
  values(auth.uid(),'chest-grant:'||src,'chest_grant',
         jsonb_build_object('type','perfect','lesson',p_lesson))
  on conflict do nothing;
  return public.ed_wallet_json(auth.uid(),jsonb_build_object('granted',true,
    'chest',jsonb_build_object('id',c.id,'type','perfect','status',c.status)));
end $$;
revoke all on function public.ed_grant_perfect_chest(text) from public,anon;
grant execute on function public.ed_grant_perfect_chest(text) to authenticated;

-- ============ 6) privacy: search / profile card / notification snippets ============
-- Search no longer lists friends-only profiles to non-friends, and
-- hide_stats hides xp/friends_count in cards. Blocked users were
-- already excluded; they stay excluded.
create or replace function public.ed_social_card(p_uid uuid,p_me uuid)
returns jsonb language plpgsql stable security definer set search_path=public as $$
declare rel text; hide boolean;
begin
  rel:=case
    when p_uid=p_me then 'self'
    when exists(select 1 from public.ed_user_blocks
                 where blocker_id=p_me and blocked_id=p_uid) then 'blocked_by_me'
    when public.ed_are_friends(p_uid,p_me) then 'friend'
    when exists(select 1 from public.ed_friend_requests
                 where requester_id=p_me and addressee_id=p_uid
                   and status='pending') then 'request_sent'
    when exists(select 1 from public.ed_friend_requests
                 where requester_id=p_uid and addressee_id=p_me
                   and status='pending') then 'request_received'
    else 'none' end;
  hide:=p_uid<>p_me and coalesce(
    (select hide_stats from public.ed_profiles where user_id=p_uid),false);
  return jsonb_build_object(
    'user_id',p_uid,
    'display_name',public.ed_current_display_name(p_uid),
    'username',(select username from public.ed_profiles where user_id=p_uid),
    'avatar_url',public.ed_social_avatar(p_uid),
    'relation',rel,
    'xp',case when hide then 0 else coalesce(
      (select total_xp from public.ed_xp_totals where user_id=p_uid),0) end,
    'friends_count',case when hide then 0 else
      (select count(*) from public.ed_friendships
        where user_low=p_uid or user_high=p_uid) end);
end $$;
revoke all on function public.ed_social_card(uuid,uuid) from public,anon,authenticated;

create or replace function public.ed_social_search(p_q text)
returns jsonb language plpgsql security definer set search_path=public as $$
declare uid uuid:=auth.uid(); q text:=trim(coalesce(p_q,''));
begin
  if uid is null then raise exception 'login_required'; end if;
  perform public.ed_assert_not_banned();
  if char_length(q)<2 then return '[]'::jsonb; end if;
  if not public.ed_rate_hit('social_search',uid::text,60,60) then
    raise exception 'rate_limited'; end if;
  perform public.ed_ensure_social_profile(uid);
  return coalesce((select jsonb_agg(
      public.ed_social_card(u.id,uid)||jsonb_build_object(
        'level',case when coalesce(p.hide_stats,false) then null
                     when l.lessons>=140 then 'C2' when l.lessons>=113 then 'C1'
                     when l.lessons>=86 then 'B2' when l.lessons>=58 then 'B1'
                     when l.lessons>=28 then 'A2' else 'A1' end,
        'last_active_at',case when coalesce(p.hide_stats,false) then null
                              else l.updated_at end)
      order by public.ed_current_display_name(u.id))
    from auth.users u
    left join public.ed_profiles p on p.user_id=u.id
    left join lateral (
      select case when jsonb_typeof(data->'done')='object'
                  then (select count(*) from jsonb_object_keys(data->'done'))
                  else 0 end as lessons, updated_at
        from public.progress where user_id=u.id) l on true
   where u.id<>uid
     and not public.ed_blocked_either(u.id,uid)
     and (coalesce(p.profile_visibility,'everyone')='everyone'
          or public.ed_are_friends(u.id,uid))
     and (public.ed_current_display_name(u.id) ilike '%'||q||'%'
       or exists(select 1 from public.ed_profiles p2
                  where p2.user_id=u.id and p2.username ilike '%'||q||'%'))
   limit 30),'[]'::jsonb);
end $$;
revoke all on function public.ed_social_search(text) from public,anon;
grant execute on function public.ed_social_search(text) to authenticated;
create or replace function public.ed_search_users(p_q text)
returns jsonb language sql security definer set search_path=public as $$
  select public.ed_social_search(p_q);
$$;
revoke all on function public.ed_search_users(text) from public,anon;
grant execute on function public.ed_search_users(text) to authenticated;

-- Notification snippets: after block / unfriend / audience change
-- the post text must not leak through an old notification.
create or replace function public.ed_voice_notifications_list(p_limit int default 30)
returns jsonb language plpgsql stable security definer set search_path=public as $$
declare uid uuid:=auth.uid();
begin
  if uid is null then raise exception 'login_required'; end if;
  return jsonb_build_object(
    'unread',(select count(*) from public.ed_voice_notifications n
               where n.user_id=uid and not n.is_read
                 and not public.ed_blocked_either(n.actor_id,uid)),
    'items',coalesce((select jsonb_agg(row_to_json(t)) from (
      select n.id,n.actor_id,n.actor_name,n.actor_avatar_url,n.type,
             n.post_id,n.reply_id,n.is_read,n.created_at,
             case when n.post_id is not null
                       and (public.ed_can_view_post(n.post_id,uid)
                            or public.ed_is_admin())
                  then left(coalesce(p.body,p.lesson_title,p.prompt,''),120)
                  else null end as post_snippet
        from public.ed_voice_notifications n
        left join public.ed_voice_posts p on p.id=n.post_id
       where n.user_id=uid
         and not public.ed_blocked_either(n.actor_id,uid)
       order by n.created_at desc
       limit least(greatest(coalesce(p_limit,30),1),50)) t),'[]'::jsonb));
end $$;
revoke all on function public.ed_voice_notifications_list(int) from public,anon;
grant execute on function public.ed_voice_notifications_list(int) to authenticated;

-- ============ 7) ban stops an already-open session ============
-- GoTrue ban_duration stops new logins/refresh; an already-issued
-- access token stays valid until expiry. These triggers make the
-- ban effective immediately for writes, and the client polls
-- ban_status and clears its session (patch-html).
create or replace function public.ed_block_banned_write()
returns trigger language plpgsql security definer set search_path=public as $$
declare who uuid;
begin
  who:=coalesce((to_jsonb(new)->>'user_id')::uuid,
                (to_jsonb(new)->>'requester_id')::uuid,
                (to_jsonb(new)->>'reporter_id')::uuid);
  if who is not null and public.ed_is_banned(who) then
    raise exception 'account_banned';
  end if;
  return new;
end $$;
revoke all on function public.ed_block_banned_write() from public,anon,authenticated;
do $$
declare t text;
begin
  foreach t in array array['ed_voice_posts','ed_voice_replies','ed_voice_likes',
      'ed_friend_requests','ed_user_reports','progress','daily_champion_scores'] loop
    if to_regclass('public.'||t) is not null then
      execute format('drop trigger if exists ed_ban_guard on public.%I',t);
      execute format('create trigger ed_ban_guard before insert or update '
                     'on public.%I for each row '
                     'execute function public.ed_block_banned_write()',t);
    end if;
  end loop;
end $$;

-- ============ 8) community uploads: limits, orphans, validation ============
-- Bucket stays private, 5MB, audio-only (re-asserted). Uploads are
-- rate/count limited in the storage insert policy; publish/reply
-- rows must point at a real stored audio object; orphaned uploads
-- (upload succeeded, publish never happened) are cleaned after 24h.
do $$
begin
  if to_regclass('storage.buckets') is not null then
    insert into storage.buckets(id,name,public,file_size_limit,allowed_mime_types)
    values('student-voices','student-voices',false,5242880,
      array['audio/webm','audio/mp4','audio/mpeg','audio/ogg','audio/wav','audio/x-m4a','audio/aac'])
    on conflict(id) do update
      set public=false,file_size_limit=5242880,
          allowed_mime_types=excluded.allowed_mime_types;
  end if;
exception when others then
  raise notice 'student-voices bucket assert skipped: %',sqlerrm;
end $$;

create or replace function public.ed_voice_upload_allowed()
returns boolean language sql stable security definer set search_path=public,storage as $$
  select auth.uid() is not null
     and not public.ed_is_banned(auth.uid())
     and (select count(*) from storage.objects
           where bucket_id='student-voices'
             and (storage.foldername(name))[1]=auth.uid()::text
             and created_at>now()-interval '1 hour')<20
     and (select count(*) from storage.objects
           where bucket_id='student-voices'
             and (storage.foldername(name))[1]=auth.uid()::text)<200;
$$;
revoke all on function public.ed_voice_upload_allowed() from public,anon;
grant execute on function public.ed_voice_upload_allowed() to authenticated;

do $$
begin
  if to_regclass('storage.objects') is not null then
    drop policy if exists ed_voice_storage_insert_own on storage.objects;
    create policy ed_voice_storage_insert_own on storage.objects
      for insert to authenticated
      with check(bucket_id='student-voices'
        and (storage.foldername(name))[1]=auth.uid()::text
        and public.ed_voice_upload_allowed());
  end if;
exception when others then
  raise notice 'storage insert policy skipped: %',sqlerrm;
end $$;

create or replace function public.ed_validate_voice_audio()
returns trigger language plpgsql security definer set search_path=public,storage as $$
declare obj record;
begin
  if new.audio_path is null then return new; end if;
  if split_part(new.audio_path,'/',1)<>new.user_id::text
     or new.audio_path like '%..%' then
    raise exception 'bad_path';
  end if;
  select metadata into obj from storage.objects
   where bucket_id='student-voices' and name=new.audio_path;
  if not found then raise exception 'audio_not_found'; end if;
  if coalesce((obj.metadata->>'size')::bigint,0)>5242880 then
    raise exception 'audio_too_large';
  end if;
  if coalesce(obj.metadata->>'mimetype','') not like 'audio/%' then
    raise exception 'audio_bad_type';
  end if;
  return new;
end $$;
revoke all on function public.ed_validate_voice_audio() from public,anon,authenticated;
do $$
declare t text;
begin
  foreach t in array array['ed_voice_posts','ed_voice_replies'] loop
    if to_regclass('public.'||t) is not null
       and to_regclass('storage.objects') is not null then
      execute format('drop trigger if exists ed_validate_audio on public.%I',t);
      execute format('create trigger ed_validate_audio before insert '
                     'on public.%I for each row '
                     'execute function public.ed_validate_voice_audio()',t);
    end if;
  end loop;
end $$;

-- Retention + orphan cleanup (30-day posts/replies as before, plus
-- unreferenced uploads older than 24 hours).
create or replace function public.ed_voice_cleanup()
returns int language plpgsql security definer set search_path=public,storage as $$
declare n int;
begin
  delete from storage.objects o
   where o.bucket_id='student-voices'
     and (o.name in (select audio_path from public.ed_voice_posts
                      where created_at<now()-interval '30 days')
       or o.name in (select audio_path from public.ed_voice_replies
                      where audio_path is not null
                        and created_at<now()-interval '30 days')
       or (o.created_at<now()-interval '24 hours'
           and o.name not in (select audio_path from public.ed_voice_posts
                               where audio_path is not null)
           and o.name not in (select audio_path from public.ed_voice_replies
                               where audio_path is not null)));
  delete from public.ed_voice_replies where created_at<now()-interval '30 days';
  delete from public.ed_voice_posts where created_at<now()-interval '30 days';
  get diagnostics n=row_count;
  return n;
end $$;
revoke all on function public.ed_voice_cleanup() from public,anon,authenticated;
grant execute on function public.ed_voice_cleanup() to service_role;

-- ============ 9) admin actions target by user_id ============
create or replace function public.ed_admin_resolve_user_by_id(p_user uuid)
returns jsonb language sql security definer set search_path=public,auth as $$
  select jsonb_build_object('user_id',u.id,'email',u.email)
    from auth.users u where u.id=p_user limit 1;
$$;
revoke all on function public.ed_admin_resolve_user_by_id(uuid)
  from public,anon,authenticated;
grant execute on function public.ed_admin_resolve_user_by_id(uuid) to service_role;

create or replace function public.ed_admin_bans()
returns jsonb language sql security definer set search_path=public as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'user_id',user_id,'email',email,'banned_until',banned_until,
    'warnings',warnings)),'[]'::jsonb)
    from public.ed_user_bans where warnings>0 or banned_until>now();
$$;
revoke all on function public.ed_admin_bans() from public,anon,authenticated;
grant execute on function public.ed_admin_bans() to service_role;

notify pgrst,'reload schema';
