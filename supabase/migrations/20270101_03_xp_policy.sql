-- 20270101_03_xp_policy.sql
-- Final policy for ed_record_xp(amount, event_id, source, meta):
--   * the client can no longer choose the XP of a real reward: the server
--     derives it from its own records and keys it server-side (idempotent);
--   * small activity XP (1..25) stays as before but is clamped by the server;
--   * the internal 4-arg overload is closed so nobody can pass a raw amount.
create or replace function public.ed_record_xp(p_amount integer, p_event_id text, p_source text, p_meta jsonb default '{}'::jsonb)
returns jsonb language plpgsql security definer set search_path = public as $f$
declare
  uid uuid := auth.uid();
  v_kind text := lower(coalesce(p_meta->>'kind',''));
  v_ref text := btrim(coalesce(p_meta->>'ref',''));
  v_src text; v_xp int; v_key text := p_event_id;
  v_ratio numeric; v_total int; v_thr numeric; v_today text;
  v_prac int; v_res jsonb;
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
    v_xp := coalesce(p_amount, 0);
  end if;

  if v_xp is null or v_xp <= 0 then
    return jsonb_build_object('ok', true, 'xp_granted', 0, 'reason', 'bad_xp');
  end if;

  v_res := public.ed_record_xp(v_key, v_src, v_xp,
             coalesce(p_meta, '{}'::jsonb) || jsonb_build_object('server_derived', true));
  return v_res;
end $f$;

revoke all on function public.ed_record_xp(integer, text, text, jsonb) from public, anon;
grant execute on function public.ed_record_xp(integer, text, text, jsonb) to authenticated;

-- close the internal overload: only server code (security definer owner) may call it
revoke all on function public.ed_record_xp(text, text, integer, jsonb) from public, anon, authenticated;

notify pgrst, 'reload schema';
