-- 20270101_13_attempt_integrity.sql
-- Third security audit (2027-01-01), items H-1 and H-2.
--
-- H-1 (client-claimed correctness): ed_answer_verified graded every open-ended
--   answer (speak / writing / extended) from p_claimed, which the web client
--   sends as `!!res.ok` — always true. So a script could mark any number of
--   such answers "correct" and inflate the attempt score (chests, XP, pass).
--   Fix: only the six machine-checkable kinds (mc, listen, order, type, dict,
--   write) are graded by the server through ed_qverdict(). Any other kind is
--   stored with correct = false, verified = false and never increments
--   ed_attempts.correct; the response carries verified=false and
--   pending_review=true. Energy/streak/gem logic is unchanged (gems and streak
--   already only moved for verified answers).
--
-- H-2 (duplicate answers / unverified denominator): ed_attempt_answers had no
--   unique key on (attempt_id, qkey), so the same question could be answered
--   again and again, and ed_attempt_finish divided by all rows. Fix:
--     1. remove existing duplicates (keep the lowest id per attempt/qkey);
--     2. unique index on (attempt_id, qkey);
--     3. ed_answer_verified returns duplicate_question (ok:true, no energy
--        charge, no new row) when the question was already answered in this
--        attempt;
--     4. ed_attempt_finish counts only verified answers:
--        ratio = correct_verified / greatest(verified, 6), and results are only
--        written when at least 3 verified answers exist (lessons have >= 9
--        graded items, unit exams >= 5, level exams >= 15 — measured).
--     5. existing attempt-based results are recomputed with the same formula
--        (verified-only counts; in practice identical, every existing
--        attempt-based row is already 100% verified).
-- Backfill rows (attempt_id is null, source = 'backfill') are not touched.

-- 1) de-duplicate (keep the first row of each attempt/question pair)
delete from public.ed_attempt_answers a
 using public.ed_attempt_answers b
 where a.attempt_id = b.attempt_id
   and a.qkey = b.qkey
   and a.id > b.id;

-- 2) one answer per question per attempt
create unique index if not exists ed_attempt_answers_attempt_qkey_uidx
  on public.ed_attempt_answers (attempt_id, qkey);

-- 3) graded answers only (H-1) + duplicate guard (H-2)
create or replace function public.ed_answer_verified(p_attempt uuid, p_qkey text, p_choice integer, p_text text, p_event_key text, p_claimed boolean default null)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  uid uuid := auth.uid();
  w public.ed_wallet; award int := 0; pro boolean; delta int := 0;
  v_events int; v_gems int;
  q public.ed_qbank; a public.ed_attempts;
  v_verdict boolean; v_verified boolean := true;
begin
  if uid is null then return jsonb_build_object('ok', false, 'error', 'not_authenticated'); end if;
  if p_event_key is null or length(p_event_key) < 8 or length(p_event_key) > 120 then
    return jsonb_build_object('ok', false, 'error', 'invalid_event_key'); end if;
  perform public.ed_assert_not_banned();
  perform pg_advisory_xact_lock(hashtext('ed_answer:' || uid::text));
  if exists (select 1 from public.ed_wallet_events where user_id = uid and event_key = p_event_key) then
    return public.ed_wallet_json(uid, jsonb_build_object('duplicate', true));
  end if;
  if p_attempt is null then
    return jsonb_build_object('ok', false, 'error', 'attempt_required');
  end if;
  select * into a from public.ed_attempts
   where id = p_attempt and user_id = uid for update;
  if not found or a.finished_at is not null or a.expires_at <= now() then
    return jsonb_build_object('ok', false, 'error', 'attempt_invalid'); end if;
  if a.total >= 400 then
    return public.ed_wallet_json(uid, jsonb_build_object('ok', false, 'error', 'attempt_full')); end if;
  select * into q from public.ed_qbank where qkey = p_qkey and active;
  if not found then
    return jsonb_build_object('ok', false, 'error', 'unknown_question'); end if;

  -- H-2: a question can be answered once per attempt. Repeat = no-op, no charge.
  if exists (select 1 from public.ed_attempt_answers
              where attempt_id = p_attempt and qkey = p_qkey) then
    return public.ed_wallet_json(uid, jsonb_build_object(
      'duplicate_question', true, 'kind', q.kind, 'verified', false, 'correct', false));
  end if;

  if q.kind in ('mc','listen','order','type','dict','write') then
    v_verdict := public.ed_qverdict(q.kind, q.answer, p_choice, p_text);
    v_verified := true;
  else
    -- H-1: open-ended answers are not graded by the server.
    v_verdict := false;
    v_verified := false;
  end if;

  select count(*), coalesce(sum(gems_delta), 0) into v_events, v_gems
    from public.ed_wallet_events
   where user_id = uid and kind = 'answer'
     and created_at >= (date_trunc('day', now() at time zone 'Asia/Riyadh') at time zone 'Asia/Riyadh');
  if v_events >= 1500 then
    return public.ed_wallet_json(uid, jsonb_build_object('ok', false, 'error', 'daily_cap')); end if;
  if not public.ed_rate_hit('answer', uid::text, 120, 60) then
    return public.ed_wallet_json(uid, jsonb_build_object('ok', false, 'error', 'rate_limited')); end if;

  pro := public.ed_is_pro(uid);
  w := public.ed_wallet_ensure(uid);
  if not pro and w.energy <= 0 then
    return public.ed_wallet_json(uid, jsonb_build_object('ok', false, 'error', 'no_energy')); end if;
  if not pro then w.energy := w.energy - 1; delta := -1; end if;

  if v_verified then
    if v_verdict then w.answer_streak := w.answer_streak + 1;
    else w.answer_streak := 0; end if;
    if w.answer_streak >= 5 then
      award := 1 + floor(random() * 5)::int;
      if v_gems >= 200 then award := 0; end if;
      w.gems := w.gems + award; w.answer_streak := 0;
    end if;
  end if;

  insert into public.ed_wallet_events(user_id, event_key, kind, energy_delta, gems_delta, meta)
  values (uid, p_event_key, 'answer', delta, award,
          jsonb_build_object('correct', v_verdict, 'verified', v_verified, 'pro', pro,
                             'qkey', p_qkey, 'kind', q.kind, 'attempt', p_attempt,
                             'claimed', p_claimed));
  update public.ed_wallet set energy = w.energy, gems = w.gems,
    answer_streak = w.answer_streak, updated_at = now() where user_id = uid;

  insert into public.ed_attempt_answers(attempt_id, user_id, qkey, kind, correct, verified, claimed)
  values (p_attempt, uid, p_qkey, q.kind, v_verdict, v_verified, p_claimed);
  update public.ed_attempts
     set total = total + 1, correct = correct + (case when v_verdict then 1 else 0 end)
   where id = p_attempt;

  return public.ed_wallet_json(uid, jsonb_build_object(
    'award_gems', award, 'award_energy', 0, 'unlimited', pro,
    'correct', v_verdict, 'verified', v_verified, 'kind', q.kind,
    'pending_review', (not v_verified)));
end $function$;

-- 4) finish: verified answers only, floor of 6 in the denominator (H-2)
create or replace function public.ed_attempt_finish(p_attempt uuid, p_total integer default null)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $function$
declare uid uuid := auth.uid(); a public.ed_attempts;
        v_total int; v_verified int; v_correct int;
        v_ratio numeric; v_stored numeric; v_saved boolean := false;
begin
  if uid is null then return jsonb_build_object('ok', false, 'error', 'not_authenticated'); end if;
  perform public.ed_assert_not_banned();
  perform pg_advisory_xact_lock(hashtext('ed_attempt_finish:' || uid::text));
  select * into a from public.ed_attempts where id = p_attempt and user_id = uid for update;
  if not found then return jsonb_build_object('ok', false, 'error', 'attempt_invalid'); end if;
  if a.finished_at is not null then
    return jsonb_build_object('ok', true, 'duplicate', true, 'ratio', a.ratio,
      'total', a.total, 'correct', a.correct, 'kind', a.kind, 'ref', a.ref);
  end if;
  select count(*), count(*) filter (where verified),
         count(*) filter (where verified and correct)
    into v_total, v_verified, v_correct
    from public.ed_attempt_answers where attempt_id = p_attempt;
  if v_total = 0 then
    return jsonb_build_object('ok', false, 'error', 'no_answers'); end if;
  v_ratio := round(v_correct::numeric / greatest(v_verified, 6), 4);
  update public.ed_attempts
     set finished_at = now(), status = 'finished', total = v_total,
         correct = v_correct, ratio = v_ratio
   where id = p_attempt;

  if v_verified >= 3 then
    if a.kind = 'lesson' then
      insert into public.ed_lesson_results(user_id, ref, ratio, total, correct, attempt_id, source, updated_at)
      values (uid, a.ref, v_ratio, v_verified, v_correct, p_attempt, 'attempt', now())
      on conflict (user_id, ref) do update
        set ratio = excluded.ratio, total = excluded.total, correct = excluded.correct,
            attempt_id = excluded.attempt_id, source = 'attempt', updated_at = now()
        where excluded.ratio > ed_lesson_results.ratio
           or (excluded.ratio = ed_lesson_results.ratio
               and excluded.total > coalesce(ed_lesson_results.total, 0));
      select ratio into v_stored from public.ed_lesson_results where user_id = uid and ref = a.ref;
      v_saved := true;
    else
      insert into public.ed_exam_results(user_id, ref, ratio, total, correct, attempt_id, source, updated_at)
      values (uid, a.ref, v_ratio, v_verified, v_correct, p_attempt, 'attempt', now())
      on conflict (user_id, ref) do update
        set ratio = excluded.ratio, total = excluded.total, correct = excluded.correct,
            attempt_id = excluded.attempt_id, source = 'attempt', updated_at = now()
        where excluded.ratio > ed_exam_results.ratio
           or (excluded.ratio = ed_exam_results.ratio
               and excluded.total > coalesce(ed_exam_results.total, 0));
      select ratio into v_stored from public.ed_exam_results where user_id = uid and ref = a.ref;
      v_saved := true;
    end if;
  end if;
  return jsonb_build_object('ok', true, 'duplicate', false,
    'ratio', coalesce(v_stored, v_ratio), 'attempt_ratio', v_ratio,
    'total', v_verified, 'correct', v_correct, 'answers', v_total,
    'saved', v_saved, 'kind', a.kind, 'ref', a.ref);
end $function$;

-- 5) recompute existing attempt-based results with the verified-only formula
update public.ed_lesson_results lr
   set ratio = s.r, total = s.v, correct = s.c
  from (select attempt_id,
               count(*) filter (where verified) as v,
               count(*) filter (where verified and correct) as c,
               round((count(*) filter (where verified and correct))::numeric
                     / greatest(count(*) filter (where verified), 6), 4) as r
          from public.ed_attempt_answers group by attempt_id) s
 where lr.attempt_id = s.attempt_id and s.v >= 3
   and (lr.ratio is distinct from s.r or lr.total is distinct from s.v or lr.correct is distinct from s.c);

update public.ed_exam_results er
   set ratio = s.r, total = s.v, correct = s.c
  from (select attempt_id,
               count(*) filter (where verified) as v,
               count(*) filter (where verified and correct) as c,
               round((count(*) filter (where verified and correct))::numeric
                     / greatest(count(*) filter (where verified), 6), 4) as r
          from public.ed_attempt_answers group by attempt_id) s
 where er.attempt_id = s.attempt_id and s.v >= 3
   and (er.ratio is distinct from s.r or er.total is distinct from s.v or er.correct is distinct from s.c);

update public.ed_attempts a
   set total = s.n, correct = s.c,
       ratio = round(s.c::numeric / greatest(s.v, 6), 4)
  from (select attempt_id, count(*) as n,
               count(*) filter (where verified) as v,
               count(*) filter (where verified and correct) as c
          from public.ed_attempt_answers group by attempt_id) s
 where a.id = s.attempt_id and a.finished_at is not null
   and (a.total is distinct from s.n or a.correct is distinct from s.c
        or a.ratio is distinct from round(s.c::numeric / greatest(s.v, 6), 4));

notify pgrst, 'reload schema';
