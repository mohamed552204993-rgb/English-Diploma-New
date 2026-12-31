-- 20261231_02_security_functions.sql
-- Phase 1 security hardening (P0-2, P0-3, P0-4, P1-7): server-side validation,
-- locking, rate limits and privacy fixes for the live RPC surface.
-- Honest behaviour (rewards, prices, caps, UI) is intentionally unchanged.

-- =====================================================================
-- 6) ed_issue_certificate: course name is no longer free text (only the
--    app's own course "English Diploma"), and issuance is serialized.
-- =====================================================================
create or replace function public.ed_issue_certificate(p_course text, p_level text)
returns table(code text, student_name text, level text, course text, status text, issued_at timestamp with time zone)
language plpgsql
security definer
set search_path to 'public'
as $fn$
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
  if v_course <> 'English Diploma' then raise exception 'bad_course'; end if;
  if v_level not in ('A1','A2','B1','B2','C1','C2','DIPLOMA') then
    raise exception 'bad_level';
  end if;
  perform pg_advisory_xact_lock(hashtext('ed_cert:' || v_user::text));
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
end $fn$;

-- =====================================================================
-- 7) ed_claim_referral (service_role only): per-inviter lock so the daily
--    limit is atomic, plus a lifetime invite cap and a rolling 30-day cap
--    on referral Pro days (stops invite farming into endless free Pro).
--    Tunable through app_settings: referral_max_total (default 50),
--    referral_max_days_30d (default 60).
-- =====================================================================
create or replace function public.ed_claim_referral(p_invitee uuid, p_code text, p_device_hash text, p_platform text)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $fn$
declare inv public.profiles; ref public.referrals; days int; dev public.devices;
        confirmed timestamptz; today_count int; claim_id uuid;
        total_count int; days_30d int; max_total int; max_days int;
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

  -- serialize every claim for the same inviter (daily/total/day caps)
  perform pg_advisory_xact_lock(hashtext('ed_ref:' || inv.user_id::text));

  select count(*),
         count(*) filter (where rewarded_at>now()-interval '30 days')
    into total_count, days_30d
    from public.referrals
   where inviter_id=inv.user_id and status='rewarded';
  select count(*) into today_count from public.referrals
   where inviter_id=inv.user_id and status='rewarded'
     and rewarded_at>now()-interval '1 day';
  days:=public.ed_setting_int('referral_reward_days',7);
  max_total:=public.ed_setting_int('referral_max_total',50);
  max_days:=public.ed_setting_int('referral_max_days_30d',60);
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
  if total_count>=max_total then
    return jsonb_build_object('ok',false,'status','pending','reason','total_referral_limit'); end if;
  if days_30d*days + days > max_days then
    return jsonb_build_object('ok',false,'status','pending','reason','referral_days_limit'); end if;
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
end $fn$;
