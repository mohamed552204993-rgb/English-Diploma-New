-- 20270101_14_xp_amount_server.sql
-- Third security audit (2027-01-01), item M-2 (client-chosen XP amount).
-- ed_record_xp(p_amount, p_event_id, p_source, p_meta) took the XP amount
-- straight from the client for the generic branch: source 'activity' ->
-- 'other' with v_xp := p_amount (capped at 10 per event by the legacy
-- function, 500/day overall), source 'answer' -> 'answer' (cap 2/event).
-- A script could therefore mint up to 10 XP per call, up to the daily cap.
--
-- What the honest client sends (docs/app/index.html, addXP wrapper):
--   addXP(1)  flashcard grade            -> source 'activity' (other)
--   addXP(2)  AI chat reply              -> source 'activity' (other)
--   addXP(5)  first-time / 5-correct-day -> source 'activity' (other)
--   addXP(10..) with kind lesson_pass / exam_pass / daily_champion /
--   daily_challenge / review / practice  -> handled by their own server-verified
--   branches, untouched here.
-- So honest "other" events are always 1, 2 or 5 XP. Fix:
--   * source 'other'  : v_xp := least(p_amount, 5)   (never above the honest max)
--   * source 'answer' : v_xp := 1                    (legacy cap 2 -> 1)
--   * source 'other'  : extra daily ceiling of 300 XP (reason 'activity_daily_cap')
-- The server-verified branches (lesson_pass, exam_pass, daily_champion,
-- daily_challenge, review, practice) and all energy/subscription/reward rules
-- are unchanged.

create or replace function public.ed_record_xp(p_amount integer, p_event_id text, p_source text, p_meta jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  uid uuid := auth.uid();
  v_kind text := lower(coalesce(p_meta->>'kind',''));
  v_ref text := btrim(coalesce(p_meta->>'ref',''));
  v_src text; v_xp int; v_key text := p_event_id;
  v_ratio numeric; v_total int; v_thr numeric; v_today text;
  v_prac int; v_other int; v_res jsonb;
begin
  if uid is null then return jsonb_build_object('ok', false, 'reason', 'auth_required'); end if;
  perform public.ed_assert_not_banned();
  v_today := to_char(now() at time zone 'Asia/Riyadh','YYYY-MM-DD');

  if v_kind = 'lesson_pass' then
    if v_ref !~ '^l[0-9]{1,5}$' then
      return jsonb_build_object('ok', true, 'xp_granted', 0, 'reason', 'bad_ref');
    end if;
    select ratio, total into v_ratio, v_total from public.ed_lesson_results
     where user_id = uid and ref = v_ref;
    if v_ratio is null or v_ratio < 0.6 or coalesce(v_total,0) < 3 then
      return jsonb_build_object('ok', true, 'xp_granted', 0, 'reason', 'xp_unverified');
    end if;
    v_xp := 10 + (case when v_ratio >= 0.9 then 3 when v_ratio >= 0.7 then 2 else 1 end) * 5;
    v_key := 'lesson-pass:' || v_ref;
    v_src := 'lesson_complete';

  elsif v_kind = 'exam_pass' then
    if v_ref !~ '^(L(A1|A2|B1|B2|C1|C2)|u[A-Z0-9]{1,4}-[0-9]{1,3})$' then
      return jsonb_build_object('ok', true, 'xp_granted', 0, 'reason', 'bad_ref');
    end if;
    select ratio into v_ratio from public.ed_exam_results where user_id = uid and ref = v_ref;
    v_thr := case when v_ref ~ '^L' then 0.85 else 0.7 end;
    if v_ratio is null or v_ratio < v_thr then
      return jsonb_build_object('ok', true, 'xp_granted', 0, 'reason', 'xp_unverified');
    end if;
    v_xp := case when v_ref ~ '^L' then 100 else 40 end;
    v_key := 'exam-pass:' || v_ref;
    v_src := case when v_ref ~ '^L' then 'level_exam' else 'unit_exam' end;

  elsif v_kind = 'daily_champion' then
    if not exists (select 1 from public.ed_daily_champion_claims c
                    where c.user_id = uid
                      and c.claim_date = (now() at time zone 'Asia/Riyadh')::date) then
      return jsonb_build_object('ok', true, 'xp_granted', 0, 'reason', 'xp_unverified');
    end if;
    v_xp := 100; v_key := 'daily-champion:' || v_today; v_src := 'daily_champion';

  elsif v_kind = 'daily_challenge' then
    v_xp := 20; v_key := 'daily-challenge:' || v_today; v_src := 'streak_bonus';

  elsif v_kind = 'review' then
    v_xp := 15; v_key := 'review:' || v_today; v_src := 'streak_bonus';

  elsif v_kind = 'practice' then
    v_xp := least(greatest(coalesce(p_amount, 0), 1), 25);
    select coalesce(sum(xp), 0) into v_prac from public.ed_xp_events
     where user_id = uid and event_key like 'practice:%'
       and (created_at at time zone 'Asia/Riyadh')::date
           = (now() at time zone 'Asia/Riyadh')::date;
    if v_prac >= 250 then
      return jsonb_build_object('ok', true, 'xp_granted', 0, 'reason', 'practice_daily_cap');
    end if;
    v_xp := least(v_xp, 250 - v_prac);
    v_key := 'practice:' || coalesce(nullif(btrim(p_event_id), ''), gen_random_uuid()::text);
    v_src := 'curr_lesson';

  else
    v_src := case p_source
      when 'exam' then 'level_exam'
      when 'lesson_or_quiz' then 'lesson_complete'
      when 'activity' then 'other'
      when 'answer' then 'answer'
      when 'lesson_complete' then 'lesson_complete'
      when 'curr_lesson' then 'curr_lesson'
      when 'unit_exam' then 'unit_exam'
      when 'level_exam' then 'level_exam'
      when 'daily_champion' then 'daily_champion'
      when 'streak_bonus' then 'streak_bonus'
      else 'other' end;
    if v_src not in ('other', 'answer') then
      return jsonb_build_object('ok', true, 'xp_granted', 0, 'reason', 'xp_unverified');
    end if;
    -- M-2: the amount is a hint from the client; clamp it to the honest range.
    if v_src = 'answer' then
      v_xp := 1;
    else
      v_xp := least(greatest(coalesce(p_amount, 0), 0), 5);
      select coalesce(sum(xp), 0) into v_other from public.ed_xp_events
       where user_id = uid and source = 'other'
         and (created_at at time zone 'Asia/Riyadh')::date
             = (now() at time zone 'Asia/Riyadh')::date;
      if v_other >= 300 then
        return jsonb_build_object('ok', true, 'xp_granted', 0, 'reason', 'activity_daily_cap');
      end if;
      v_xp := least(v_xp, 300 - v_other);
    end if;
  end if;

  if v_xp is null or v_xp <= 0 then
    return jsonb_build_object('ok', true, 'xp_granted', 0, 'reason', 'bad_xp');
  end if;

  v_res := public.ed_record_xp(v_key, v_src, v_xp,
             coalesce(p_meta, '{}'::jsonb) || jsonb_build_object('server_derived', true));
  return v_res;
end $function$;

notify pgrst, 'reload schema';
