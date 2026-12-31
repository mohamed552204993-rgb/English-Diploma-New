-- 20270101_05: lesson/exam result upsert keeps the best attempt, and on equal ratio
-- prefers the attempt with more answers (evidence). Also repairs existing rows that
-- were overwritten by a short 100% attempt (e.g. total 14 -> total 1).
create or replace function public.ed_attempt_finish(p_attempt uuid, p_total integer default null)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $function$
declare uid uuid := auth.uid(); a public.ed_attempts; v_total int; v_correct int;
        v_ratio numeric;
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
  select count(*), count(*) filter (where correct) into v_total, v_correct
    from public.ed_attempt_answers where attempt_id = p_attempt;
  if v_total = 0 then
    return jsonb_build_object('ok', false, 'error', 'no_answers'); end if;
  v_ratio := round(v_correct::numeric / v_total::numeric, 4);
  update public.ed_attempts
     set finished_at = now(), status = 'finished', total = v_total, correct = v_correct, ratio = v_ratio
   where id = p_attempt;

  if a.kind = 'lesson' then
    insert into public.ed_lesson_results(user_id, ref, ratio, total, correct, attempt_id, source, updated_at)
    values (uid, a.ref, v_ratio, v_total, v_correct, p_attempt, 'attempt', now())
    on conflict (user_id, ref) do update
      set ratio = excluded.ratio,
          total = excluded.total,
          correct = excluded.correct,
          attempt_id = excluded.attempt_id,
          source = 'attempt',
          updated_at = now()
      where excluded.ratio > ed_lesson_results.ratio
         or (excluded.ratio = ed_lesson_results.ratio
             and excluded.total > coalesce(ed_lesson_results.total, 0));
    select ratio into v_ratio from public.ed_lesson_results where user_id = uid and ref = a.ref;
  else
    insert into public.ed_exam_results(user_id, ref, ratio, total, correct, attempt_id, source, updated_at)
    values (uid, a.ref, v_ratio, v_total, v_correct, p_attempt, 'attempt', now())
    on conflict (user_id, ref) do update
      set ratio = excluded.ratio,
          total = excluded.total,
          correct = excluded.correct,
          attempt_id = excluded.attempt_id,
          source = 'attempt',
          updated_at = now()
      where excluded.ratio > ed_exam_results.ratio
         or (excluded.ratio = ed_exam_results.ratio
             and excluded.total > coalesce(ed_exam_results.total, 0));
    select ratio into v_ratio from public.ed_exam_results where user_id = uid and ref = a.ref;
  end if;
  return jsonb_build_object('ok', true, 'duplicate', false, 'ratio', v_ratio,
    'total', v_total, 'correct', v_correct, 'kind', a.kind, 'ref', a.ref);
end $function$;

-- one-off repair: rebuild stored lesson/exam results from the best finished attempt
with best as (
  select distinct on (user_id, ref) user_id, ref, ratio, total, correct, id
    from public.ed_attempts
   where kind = 'lesson' and finished_at is not null and total > 0
   order by user_id, ref, ratio desc, total desc, finished_at desc
)
update public.ed_lesson_results r
   set ratio = b.ratio, total = b.total, correct = b.correct, attempt_id = b.id,
       source = 'attempt', updated_at = now()
  from best b
 where b.user_id = r.user_id and b.ref = r.ref
   and (r.total is distinct from b.total or r.ratio is distinct from b.ratio);

with best as (
  select distinct on (user_id, ref) user_id, ref, ratio, total, correct, id
    from public.ed_attempts
   where kind in ('exam','review') and finished_at is not null and total > 0
   order by user_id, ref, ratio desc, total desc, finished_at desc
)
update public.ed_exam_results r
   set ratio = b.ratio, total = b.total, correct = b.correct, attempt_id = b.id,
       source = 'attempt', updated_at = now()
  from best b
 where b.user_id = r.user_id and b.ref = r.ref
   and (r.total is distinct from b.total or r.ratio is distinct from b.ratio);

revoke all on function public.ed_attempt_finish(uuid, integer) from public;
grant execute on function public.ed_attempt_finish(uuid, integer) to authenticated;
