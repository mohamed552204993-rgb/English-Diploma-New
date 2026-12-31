-- 20270101_07: P0-1 referral / device hardening
--  * device fingerprint must be server-derived ("srv:" prefix computed by the
--    subscriptions Edge Function from the request IP + user agent). A raw client
--    device_hash is no longer accepted for a referral claim.
--  * ed_register_device never transfers a device to another account.
--  * the inviter row is locked (FOR UPDATE) before counting today's rewards.
--  * lifetime cap on referral Pro days per inviter (referral_lifetime_days, 180).
--  * the inviter reward is deferred until the invitee shows real activity
--    (a server-verified attempt with >= 3 answers, or a 2-day-old confirmed account).

create or replace function public.ed_register_device(p_user uuid, p_hash text, p_platform text)
returns jsonb language plpgsql security definer set search_path to 'public' as $function$
declare d public.devices; v_uid uuid := auth.uid();
begin
  if p_hash is null or length(p_hash) < 16 or length(p_hash) > 160 then
    return jsonb_build_object('ok', false, 'reason', 'bad_device'); end if;
  if v_uid is not null and v_uid <> p_user then
    return jsonb_build_object('ok', false, 'reason', 'not_allowed'); end if;
  select * into d from public.devices where install_hash = p_hash for update;
  if found then
    if d.user_id is not null and d.user_id <> p_user then
      return jsonb_build_object('ok', true, 'owned', false, 'reason', 'device_other_user');
    end if;
    update public.devices set user_id = p_user, last_seen = now(),
      platform = left(coalesce(p_platform,'web'),20) where id = d.id;
    return jsonb_build_object('ok', true, 'owned', true, 'reused', true);
  end if;
  insert into public.devices(install_hash, user_id, platform)
  values (p_hash, p_user, left(coalesce(p_platform,'web'),20));
  return jsonb_build_object('ok', true, 'owned', true, 'reused', false);
end $function$;

create or replace function public.ed_claim_referral(p_invitee uuid, p_code text, p_device_hash text, p_platform text)
returns jsonb language plpgsql security definer set search_path to 'public' as $function$
declare inv public.profiles; ref public.referrals; days int; dev public.devices;
        confirmed timestamptz; today_count int; claim_id uuid;
        total_count int; days_30d int; max_total int; max_days int;
        v_life int; v_cap int; v_active boolean; v_code text := upper(trim(coalesce(p_code,'')));
begin
  if coalesce((select value from public.app_settings where key='referrals_enabled'),'true'::jsonb)<>'true'::jsonb then
    return jsonb_build_object('ok',false,'status','rejected','reason','referrals_disabled'); end if;
  if public.ed_is_banned(p_invitee) then
    return jsonb_build_object('ok',false,'status','rejected','reason','account_banned'); end if;
  if p_device_hash is null or p_device_hash not like 'srv:%' or length(p_device_hash) < 24
     or length(p_device_hash) > 160 then
    return jsonb_build_object('ok',false,'status','rejected','reason','device_unverified'); end if;
  if not public.ed_rate_hit('referral_claim',p_invitee::text,10,86400) then
    return jsonb_build_object('ok',false,'status','rejected','reason','rate_limited'); end if;
  if not public.ed_rate_hit('referral_code',md5(v_code),60,86400) then
    return jsonb_build_object('ok',false,'status','rejected','reason','rate_limited'); end if;
  select email_confirmed_at into confirmed from auth.users where id=p_invitee;
  if confirmed is null then
    return jsonb_build_object('ok',false,'status','pending','reason','email_not_confirmed'); end if;
  perform public.ed_ensure_profile(p_invitee);
  select * into ref from public.referrals where invitee_id=p_invitee;
  if found then
    return jsonb_build_object('ok',ref.status in ('rewarded','pending'),'status',ref.status,
      'reason',coalesce(ref.reject_reason,'already_claimed')); end if;
  -- lock the inviter row, then re-check its code under the lock
  select * into inv from public.profiles where referral_code=v_code for update;
  if not found then
    return jsonb_build_object('ok',false,'status','rejected','reason','code_not_found'); end if;
  if inv.user_id=p_invitee then
    return jsonb_build_object('ok',false,'status','rejected','reason','self_referral'); end if;
  if public.ed_is_banned(inv.user_id) then
    return jsonb_build_object('ok',false,'status','rejected','reason','account_banned'); end if;

  perform pg_advisory_xact_lock(hashtext('ed_ref:' || inv.user_id::text));

  select count(*), count(*) filter (where rewarded_at>now()-interval '30 days')
    into total_count, days_30d
    from public.referrals
   where inviter_id=inv.user_id and status='rewarded';
  select count(*) into today_count from public.referrals
   where inviter_id=inv.user_id and status='rewarded'
     and rewarded_at>now()-interval '1 day';
  days:=public.ed_setting_int('referral_reward_days',7);
  max_total:=public.ed_setting_int('referral_max_total',50);
  max_days:=public.ed_setting_int('referral_max_days_30d',60);
  v_cap:=public.ed_setting_int('referral_lifetime_days',180);

  -- the inviter must not claim with a device that is already theirs
  if exists (select 1 from public.devices where user_id=inv.user_id and install_hash=p_device_hash) then
    insert into public.referrals(inviter_id,invitee_id,code_used,status,reject_reason,device_hash,platform)
    values(inv.user_id,p_invitee,v_code,'rejected','device_already_rewarded',p_device_hash,p_platform)
    returning * into ref;
    return jsonb_build_object('ok',false,'status','rejected','reason','device_already_rewarded');
  end if;

  -- inspect the fingerprint before registering it to the invitee
  select * into dev from public.devices where install_hash=p_device_hash for update;
  if found and ((dev.welcome_reward_claimed and dev.welcome_user_id is distinct from p_invitee)
                or dev.user_id=inv.user_id) then
    insert into public.referrals(inviter_id,invitee_id,code_used,status,reject_reason,device_hash,platform)
    values(inv.user_id,p_invitee,v_code,'rejected','device_already_rewarded',p_device_hash,p_platform)
    returning * into ref;
    return jsonb_build_object('ok',false,'status','rejected','reason','device_already_rewarded');
  end if;
  perform public.ed_register_device(p_invitee,p_device_hash,p_platform);

  if today_count>=public.ed_setting_int('referral_max_per_day',20) then
    return jsonb_build_object('ok',false,'status','pending','reason','daily_referral_limit'); end if;
  if total_count>=max_total then
    return jsonb_build_object('ok',false,'status','pending','reason','total_referral_limit'); end if;
  if days_30d*days + days > max_days then
    return jsonb_build_object('ok',false,'status','pending','reason','referral_days_limit'); end if;
  select coalesce(sum(days),0) into v_life from public.reward_claims
   where user_id=inv.user_id and kind='inviter';
  if v_life + days > v_cap then
    return jsonb_build_object('ok',false,'status','pending','reason','referral_lifetime_limit'); end if;

  -- inviter reward waits for real invitee activity
  v_active := exists(select 1 from public.ed_attempts a
                      where a.user_id=p_invitee and a.finished_at is not null and a.total>=3)
              or coalesce((select created_at < now()-interval '2 days' from auth.users where id=p_invitee), false);

  insert into public.referrals(inviter_id,invitee_id,code_used,status,device_hash,platform,rewarded_at)
  values(inv.user_id,p_invitee,v_code, case when v_active then 'rewarded' else 'pending' end,
         p_device_hash,p_platform, case when v_active then now() else null end)
  returning * into ref;
  update public.profiles set referred_by=inv.user_id
   where user_id=p_invitee and referred_by is null;

  insert into public.reward_claims(user_id,referral_id,kind,days)
  values(p_invitee,ref.id,'invitee',days)
  on conflict(referral_id,kind) do nothing returning id into claim_id;
  if claim_id is not null then
    perform public.ed_grant_days(p_invitee,days,'grant_referral_invitee',ref.id::text); end if;

  if v_active then
    claim_id:=null;
    insert into public.reward_claims(user_id,referral_id,kind,days)
    values(inv.user_id,ref.id,'inviter',days)
    on conflict(referral_id,kind) do nothing returning id into claim_id;
    if claim_id is not null then
      perform public.ed_grant_days(inv.user_id,days,'grant_referral_inviter',ref.id::text); end if;
  end if;

  update public.devices set welcome_reward_claimed=true,welcome_user_id=p_invitee
   where install_hash=p_device_hash;
  return jsonb_build_object('ok',true,'status',case when v_active then 'rewarded' else 'pending' end,
    'days',days,'inviter_pending',not v_active,
    'invitee_period_end',(select current_period_end from public.subscriptions
                           where user_id=p_invitee));
end $function$;

-- settle the deferred inviter reward once the invitee is really active
create or replace function public.ed_settle_referral(p_invitee uuid)
returns jsonb language plpgsql security definer set search_path to 'public' as $function$
declare ref public.referrals; days int; claim_id uuid; v_life int; v_cap int;
begin
  select * into ref from public.referrals
   where invitee_id=p_invitee and status='pending' for update;
  if not found then return jsonb_build_object('ok',true,'settled',false,'reason','no_pending'); end if;
  if not exists(select 1 from public.ed_attempts a
                 where a.user_id=p_invitee and a.finished_at is not null and a.total>=3)
     and not coalesce((select created_at < now()-interval '2 days' from auth.users where id=p_invitee), false) then
    return jsonb_build_object('ok',true,'settled',false,'reason','not_active_yet');
  end if;
  days:=public.ed_setting_int('referral_reward_days',7);
  v_cap:=public.ed_setting_int('referral_lifetime_days',180);
  select coalesce(sum(days),0) into v_life from public.reward_claims
   where user_id=ref.inviter_id and kind='inviter';
  if v_life + days <= v_cap then
    insert into public.reward_claims(user_id,referral_id,kind,days)
    values(ref.inviter_id,ref.id,'inviter',days)
    on conflict(referral_id,kind) do nothing returning id into claim_id;
    if claim_id is not null then
      perform public.ed_grant_days(ref.inviter_id,days,'grant_referral_inviter',ref.id::text); end if;
  end if;
  update public.referrals set status='rewarded', rewarded_at=now() where id=ref.id;
  return jsonb_build_object('ok',true,'settled',true,'days',days);
end $function$;

create or replace function public.ed_attempts_settle_referral()
returns trigger language plpgsql security definer set search_path to 'public' as $function$
begin
  if new.finished_at is not null and coalesce(new.total,0) >= 3 then
    begin
      perform public.ed_settle_referral(new.user_id);
    exception when others then null;
    end;
  end if;
  return new;
end $function$;

drop trigger if exists trg_ed_attempts_settle_referral on public.ed_attempts;
create trigger trg_ed_attempts_settle_referral
after update of finished_at on public.ed_attempts
for each row execute function public.ed_attempts_settle_referral();

revoke all on function public.ed_register_device(uuid, text, text) from public, anon, authenticated;
revoke all on function public.ed_claim_referral(uuid, text, text, text) from public, anon, authenticated;
revoke all on function public.ed_settle_referral(uuid) from public, anon, authenticated;
revoke all on function public.ed_attempts_settle_referral() from public, anon, authenticated;
