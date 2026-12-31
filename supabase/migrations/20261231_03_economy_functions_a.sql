-- 20261231_02_security_functions.sql
-- Phase 1 security hardening (P0-2, P0-3, P0-4, P1-7): server-side validation,
-- locking, rate limits and privacy fixes for the live RPC surface.
-- Honest behaviour (rewards, prices, caps, UI) is intentionally unchanged.

-- =====================================================================
-- 2) ed_answer: ban check, per-user serialization, rate limit and daily
--    caps (events + gems). Same rewards, same response shape.
-- =====================================================================
create or replace function public.ed_answer(p_event_key text, p_correct boolean)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $fn$
declare w public.ed_wallet; award int := 0; pro boolean; delta int := 0;
        v_events int; v_gems int;
begin
  if auth.uid() is null then return jsonb_build_object('ok', false, 'error', 'not_authenticated'); end if;
  if p_event_key is null or length(p_event_key) < 8 or length(p_event_key) > 120 then
    return jsonb_build_object('ok', false, 'error', 'invalid_event_key'); end if;
  perform public.ed_assert_not_banned();
  perform pg_advisory_xact_lock(hashtext('ed_answer:' || auth.uid()::text));
  if exists (select 1 from public.ed_wallet_events
             where user_id = auth.uid() and event_key = p_event_key) then
    return public.ed_wallet_json(auth.uid(), jsonb_build_object('duplicate', true));
  end if;
  select count(*), coalesce(sum(gems_delta), 0) into v_events, v_gems
    from public.ed_wallet_events
   where user_id = auth.uid() and kind = 'answer'
     and created_at >= (date_trunc('day', now() at time zone 'Asia/Riyadh') at time zone 'Asia/Riyadh');
  if v_events >= 1500 then
    return public.ed_wallet_json(auth.uid(), jsonb_build_object('ok', false, 'error', 'daily_cap'));
  end if;
  if not public.ed_rate_hit('answer', auth.uid()::text, 120, 60) then
    return public.ed_wallet_json(auth.uid(), jsonb_build_object('ok', false, 'error', 'rate_limited'));
  end if;
  pro := public.ed_is_pro(auth.uid());
  w := public.ed_wallet_ensure(auth.uid());
  if not pro and w.energy <= 0 then
    return public.ed_wallet_json(auth.uid(), jsonb_build_object('ok', false, 'error', 'no_energy'));
  end if;
  if not pro then w.energy := w.energy - 1; delta := -1; end if;
  if coalesce(p_correct, false) then w.answer_streak := w.answer_streak + 1;
  else w.answer_streak := 0; end if;
  if w.answer_streak >= 5 then
    award := 1 + floor(random() * 5)::int;
    if v_gems >= 200 then award := 0; end if;   -- daily gem cap from answers
    w.gems := w.gems + award; w.answer_streak := 0;
  end if;
  insert into public.ed_wallet_events(user_id, event_key, kind, energy_delta, gems_delta, meta)
  values (auth.uid(), p_event_key, 'answer', delta, award,
          jsonb_build_object('correct', coalesce(p_correct, false), 'pro', pro));
  update public.ed_wallet set energy = w.energy, gems = w.gems,
    answer_streak = w.answer_streak, updated_at = now() where user_id = auth.uid();
  return public.ed_wallet_json(auth.uid(), jsonb_build_object(
    'award_gems', award, 'award_energy', 0, 'unlimited', pro,
    'correct', coalesce(p_correct, false)));
end $fn$;

-- =====================================================================
-- 3) ed_record_xp(4 args): ban check + per-user advisory lock so the
--    daily xp/event caps cannot be raced by parallel calls.
-- =====================================================================
create or replace function public.ed_record_xp(p_event_key text, p_source text, p_xp integer, p_meta jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $fn$
declare
  uid uuid := auth.uid(); cap int; granted int; today_xp int; today_n int;
  ev public.ed_xp_events; s public.ed_league_seasons;
  m public.ed_league_members; tot int;
begin
  if uid is null then
    return jsonb_build_object('ok', false, 'reason', 'auth_required');
  end if;
  perform public.ed_assert_not_banned();
  if p_event_key is null or char_length(btrim(p_event_key)) = 0
     or char_length(p_event_key) > 160 then
    return jsonb_build_object('ok', false, 'reason', 'bad_event_key');
  end if;
  perform pg_advisory_xact_lock(hashtext('ed_xp:' || uid::text));
  cap := case p_source
           when 'answer' then 2
           when 'lesson_complete' then 30
           when 'curr_lesson' then 30
           when 'unit_exam' then 40
           when 'level_exam' then 100
           when 'daily_champion' then 100
           when 'streak_bonus' then 20
           when 'other' then 10
           else null end;
  if cap is null then
    return jsonb_build_object('ok', false, 'reason', 'bad_source');
  end if;
  if p_xp is null or p_xp <= 0 then
    return jsonb_build_object('ok', false, 'reason', 'bad_xp');
  end if;

  -- idempotent replay: same key returns the original grant, adds nothing
  select * into ev from public.ed_xp_events
   where user_id = uid and event_key = p_event_key;
  if found then
    select coalesce(total_xp, 0) into tot from public.ed_xp_totals
     where user_id = uid;
    return jsonb_build_object('ok', true, 'duplicate', true,
      'xp_granted', ev.xp, 'xp_requested', p_xp, 'capped', ev.xp < p_xp,
      'total_xp', coalesce(tot, 0));
  end if;

  perform public.ed_finalize_due();
  s := public.ed_ensure_season();
  m := public.ed_join_league(uid, s.id);

  select coalesce(sum(xp), 0), count(*) into today_xp, today_n
    from public.ed_xp_events
   where user_id = uid and source <> 'seed_progress'
     and (created_at at time zone 'Asia/Riyadh')::date
         = (now() at time zone 'Asia/Riyadh')::date;
  if today_n >= 200 then
    return jsonb_build_object('ok', false, 'reason', 'daily_event_cap');
  end if;
  granted := least(p_xp, cap, greatest(0, 500 - today_xp));
  if granted <= 0 then
    return jsonb_build_object('ok', false, 'reason', 'daily_xp_cap',
      'daily_cap', 500, 'today_xp', today_xp);
  end if;

  insert into public.ed_xp_events (user_id, event_key, source, xp, meta)
  values (uid, p_event_key, p_source, granted, coalesce(p_meta, '{}'::jsonb))
  on conflict (user_id, event_key) do nothing
  returning * into ev;
  if ev.id is null then  -- lost a concurrent race with the same key
    return jsonb_build_object('ok', true, 'duplicate', true,
      'xp_granted', 0, 'xp_requested', p_xp, 'capped', false);
  end if;

  insert into public.ed_xp_totals (user_id, total_xp)
  values (uid, granted)
  on conflict (user_id) do update
    set total_xp = public.ed_xp_totals.total_xp + excluded.total_xp,
        updated_at = now()
  returning total_xp into tot;

  update public.ed_league_members
     set weekly_xp = weekly_xp + granted
   where id = m.id returning weekly_xp into m.weekly_xp;

  return jsonb_build_object('ok', true, 'duplicate', false,
    'xp_granted', granted, 'xp_requested', p_xp,
    'capped', granted < p_xp, 'total_xp', tot,
    'weekly_xp', m.weekly_xp, 'tier', m.tier,
    'tier_name_ar', public.ed_tier_name(m.tier, 'ar'),
    'tier_name_en', public.ed_tier_name(m.tier, 'en'));
end $fn$;

-- =====================================================================
-- 4) ed_grant_chest: per-user advisory lock (caps + duplicate check are
--    now atomic) and strict real-id formats for lesson/exam refs.
-- =====================================================================
create or replace function public.ed_grant_chest(p_source_key text, p_type text)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $fn$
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
  perform pg_advisory_xact_lock(hashtext('ed_chest:' || auth.uid()::text));
  if kind='lesson' and ref !~ '^l[0-9]{1,5}$' then
    return jsonb_build_object('ok',false,'error','invalid_chest'); end if;
  if kind='exam' and ref !~ '^(L(A1|A2|B1|B2|C1|C2)|u[A-Z0-9]{1,4}-[0-9]{1,3})$' then
    return jsonb_build_object('ok',false,'error','invalid_chest'); end if;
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
end $fn$;

-- =====================================================================
-- 5) ed_grant_perfect_chest: same lock + real lesson-id format.
-- =====================================================================
create or replace function public.ed_grant_perfect_chest(p_lesson text)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $fn$
declare c public.ed_chests; src text; today_count int; v_data jsonb;
begin
  if auth.uid() is null then
    return jsonb_build_object('ok',false,'error','not_authenticated'); end if;
  perform public.ed_assert_not_banned();
  if p_lesson is null or p_lesson !~ '^l[0-9]{1,5}$' then
    return jsonb_build_object('ok',false,'error','invalid_lesson'); end if;
  perform pg_advisory_xact_lock(hashtext('ed_chest:' || auth.uid()::text));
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
end $fn$;
