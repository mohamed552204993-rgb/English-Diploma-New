-- =====================================================================
-- Supplementary security pack (2027-01-01) — part 1/3
-- Server-side answer verification (P0-2 / P0-3 / P0-4):
--   ed_qbank            : authoritative question bank (answer never trusted from client)
--   ed_attempts         : one row per lesson/exam/review run started on the server
--   ed_attempt_answers  : every graded answer with the server verdict
--   ed_lesson_results   : per-student lesson ratios derived ONLY from server verdicts
--   ed_exam_results     : per-student exam ratios derived ONLY from server verdicts
--   ed_answer_verified  : replaces ed_answer for the updated client (server verdict + wallet)
--   ed_attempt_start / ed_attempt_finish
--   ed_answer (legacy)  : still consumes energy for old builds but can no longer mint gems
--   ed_grant_chest / ed_grant_perfect_chest / ed_issue_certificate / ed_record_xp
--                        now read the server records instead of client-written progress.data
-- Existing progress (written before this migration) is back-filled once so no
-- honest student loses anything.
-- =====================================================================

-- ---------- helpers ----------
create or replace function public.ed_norm(p text)
returns text language sql immutable as $f$
  select btrim(regexp_replace(
           regexp_replace(replace(replace(lower(coalesce(p,'')), '’', ''''), '‘', ''''),
                          '[.,!?;:"]', '', 'g'),
           '\s+', ' ', 'g'))
$f$;

-- equal-length single-character difference (what the client accepts for typed words)
create or replace function public.ed_lev1(a text, b text)
returns boolean language plpgsql immutable as $f$
declare i int; n int := length(a); diff int := 0;
begin
  if a is null or b is null or length(a) <> length(b) then return false; end if;
  for i in 1..n loop
    if substr(a,i,1) <> substr(b,i,1) then diff := diff + 1; if diff > 1 then return false; end if; end if;
  end loop;
  return diff = 1;
end $f$;

-- word-order rule of the client (altOrder): same words, plus the common
-- time expressions may be moved from the end to the front.
create or replace function public.ed_order_ok(expected text, got text)
returns boolean language plpgsql immutable as $f$
declare a text; b text; w text[]; pw text[];
begin
  if expected is null or got is null then return false; end if;
  select btrim(regexp_replace(regexp_replace(lower(coalesce(expected,'')), '[.,!?]', '', 'g'), '\s+', ' ', 'g')) into a;
  select btrim(regexp_replace(regexp_replace(lower(coalesce(got,'')), '[.,!?]', '', 'g'), '\s+', ' ', 'g')) into b;
  if a = b then return true; end if;
  foreach w in array array['yesterday','tomorrow','today','every day','last night'] loop
    pw := string_to_array(w, ' ');
    if right(b, length(w)) = w
       and a = btrim(array_to_string(pw, ' ') || ' ' || left(b, length(b) - length(w))) then
      return true;
    end if;
  end loop;
  return false;
end $f$;

-- ---------- tables ----------
create table if not exists public.ed_qbank (
  qkey        text primary key,
  kind        text not null,
  ref         text not null default '',
  answer      jsonb not null,
  active      boolean not null default true,
  created_at  timestamptz not null default now()
);

create table if not exists public.ed_attempts (
  id          uuid primary key default gen_random_uuid(),
  user_id     uuid not null,
  kind        text not null check (kind in ('lesson','exam','review','practice')),
  ref         text not null,
  started_at  timestamptz not null default now(),
  expires_at  timestamptz not null default now() + interval '6 hours',
  finished_at timestamptz,
  total       int not null default 0,
  correct     int not null default 0,
  ratio       numeric,
  status      text not null default 'open'
);
create index if not exists ed_attempts_user_idx on public.ed_attempts(user_id, kind, ref, started_at desc);
create index if not exists ed_attempts_open_idx on public.ed_attempts(user_id, finished_at, started_at desc);

create table if not exists public.ed_attempt_answers (
  id          bigserial primary key,
  attempt_id  uuid not null references public.ed_attempts(id) on delete cascade,
  user_id     uuid not null,
  qkey        text not null,
  kind        text,
  correct     boolean not null default false,
  verified    boolean not null default true,
  claimed     boolean,
  created_at  timestamptz not null default now()
);
create index if not exists ed_attempt_answers_att_idx on public.ed_attempt_answers(attempt_id);
create index if not exists ed_attempt_answers_user_idx on public.ed_attempt_answers(user_id, created_at desc);

create table if not exists public.ed_lesson_results (
  user_id     uuid not null,
  ref         text not null,
  ratio       numeric not null,
  total       int not null default 0,
  correct     int not null default 0,
  attempt_id  uuid,
  source      text not null default 'attempt',
  updated_at  timestamptz not null default now(),
  primary key (user_id, ref)
);

create table if not exists public.ed_exam_results (
  user_id     uuid not null,
  ref         text not null,
  ratio       numeric not null,
  total       int not null default 0,
  correct     int not null default 0,
  attempt_id  uuid,
  source      text not null default 'attempt',
  updated_at  timestamptz not null default now(),
  primary key (user_id, ref)
);

alter table public.ed_qbank enable row level security;
alter table public.ed_attempts enable row level security;
alter table public.ed_attempt_answers enable row level security;
alter table public.ed_lesson_results enable row level security;
alter table public.ed_exam_results enable row level security;

revoke all on public.ed_qbank, public.ed_attempts, public.ed_attempt_answers,
              public.ed_lesson_results, public.ed_exam_results from public, anon, authenticated;
revoke all on sequence public.ed_attempt_answers_id_seq from public, anon, authenticated;
revoke all on function public.ed_norm(text), public.ed_lev1(text,text), public.ed_order_ok(text,text) from public, anon, authenticated;

-- ---------- one-time backfill of existing progress (grandfathering) ----------
insert into public.ed_lesson_results(user_id, ref, ratio, total, correct, source, updated_at)
select p.user_id, e.key,
       least(1, greatest(0, case when jsonb_typeof(e.value) = 'object'
                                 then coalesce((e.value->>'score')::numeric, 0)
                                 else coalesce((e.value #>> '{}')::numeric, 0) end)),
       0, 0, 'backfill', coalesce(p.updated_at, now())
  from public.progress p,
       jsonb_each(case when jsonb_typeof(p.data->'done') = 'object' then p.data->'done' else '{}'::jsonb end) e
 where e.key ~ '^l[0-9]{1,5}$'
   and jsonb_typeof(e.value) in ('number','object')
on conflict (user_id, ref) do nothing;

insert into public.ed_exam_results(user_id, ref, ratio, total, correct, source, updated_at)
select p.user_id, e.key,
       least(1, greatest(0, case when jsonb_typeof(e.value) = 'object'
                                 then coalesce((e.value->>'score')::numeric, 0)
                                 else coalesce((e.value #>> '{}')::numeric, 0) end)),
       0, 0, 'backfill', coalesce(p.updated_at, now())
  from public.progress p,
       jsonb_each(case when jsonb_typeof(p.data->'exams') = 'object' then p.data->'exams' else '{}'::jsonb end) e
 where e.key ~ '^(L(A1|A2|B1|B2|C1|C2)|u[A-Z0-9]{1,4}-[0-9]{1,3})$'
   and jsonb_typeof(e.value) in ('number','object')
on conflict (user_id, ref) do nothing;

-- ---------- verdict from the bank ----------
create or replace function public.ed_qverdict(p_kind text, p_answer jsonb, p_choice int, p_text text)
returns boolean language plpgsql immutable as $f$
declare v text; t text; a text; w int; k text;
begin
  if p_kind in ('mc','listen') then
    t := public.ed_norm(p_answer->>'t');
    a := public.ed_norm(p_text);
    if t <> '' and a <> '' then return a = t; end if;
    if p_answer ? 'a' and p_choice is not null then return p_choice = (p_answer->>'a')::int; end if;
    return false;
  elsif p_kind = 'order' then
    return public.ed_order_ok(p_answer->>'s', p_text);
  elsif p_kind in ('type','dict') then
    t := public.ed_norm(p_answer->>'s'); a := public.ed_norm(p_text);
    if a = '' then return false; end if;
    if a = t then return true; end if;
    if jsonb_typeof(p_answer->'alts') = 'array' then
      for v in select jsonb_array_elements_text(p_answer->'alts') loop
        if public.ed_norm(v) = a then return true; end if;
      end loop;
    end if;
    if position(' ' in t) = 0 and length(t) >= 5 and length(a) = length(t)
       and public.ed_lev1(a, t) then return true; end if;
    return false;
  elsif p_kind = 'write' then
    if coalesce(btrim(p_text),'') = '' then return false; end if;
    w := coalesce(array_length(regexp_split_to_array(btrim(p_text), '\s+'), 1), 0);
    if w < coalesce((p_answer->>'min')::int, 1) then return false; end if;
    if jsonb_typeof(p_answer->'kw') = 'array' and jsonb_array_length(p_answer->'kw') > 0 then
      for k in select jsonb_array_elements_text(p_answer->'kw') loop
        if position(lower(k) in lower(p_text)) > 0 then return true; end if;
      end loop;
      return false;
    end if;
    return true;
  end if;
  return false;
end $f$;
revoke all on function public.ed_qverdict(text, jsonb, int, text) from public, anon, authenticated;

-- ---------- start an attempt ----------
create or replace function public.ed_attempt_start(p_kind text, p_ref text)
returns jsonb language plpgsql security definer set search_path = public as $f$
declare uid uuid := auth.uid(); a public.ed_attempts; v_ref text := btrim(coalesce(p_ref,''));
begin
  if uid is null then return jsonb_build_object('ok', false, 'error', 'not_authenticated'); end if;
  perform public.ed_assert_not_banned();
  if p_kind not in ('lesson','exam','review','practice') then
    return jsonb_build_object('ok', false, 'error', 'bad_kind'); end if;
  if p_kind = 'lesson' and v_ref !~ '^l[0-9]{1,5}$' then
    return jsonb_build_object('ok', false, 'error', 'bad_ref'); end if;
  if p_kind = 'exam' and v_ref !~ '^(L(A1|A2|B1|B2|C1|C2)|u[A-Z0-9]{1,4}-[0-9]{1,3})$' then
    return jsonb_build_object('ok', false, 'error', 'bad_ref'); end if;
  if p_kind = 'review' and v_ref not in ('r','') then
    return jsonb_build_object('ok', false, 'error', 'bad_ref'); end if;
  if length(v_ref) > 40 then return jsonb_build_object('ok', false, 'error', 'bad_ref'); end if;
  perform pg_advisory_xact_lock(hashtext('ed_attempt:' || uid::text));
  -- reuse a fresh open attempt for the same target (re-render / refresh / retry)
  select * into a from public.ed_attempts
   where user_id = uid and kind = p_kind and ref = v_ref
     and finished_at is null and expires_at > now()
     and started_at > now() - interval '45 minutes'
   order by started_at desc limit 1;
  if found then
    return jsonb_build_object('ok', true, 'attempt', a.id, 'reused', true,
                              'expires_at', a.expires_at, 'answers', a.total);
  end if;
  if not public.ed_rate_hit('attempt_start', uid::text, 240, 3600) then
    return jsonb_build_object('ok', false, 'error', 'rate_limited'); end if;
  insert into public.ed_attempts(user_id, kind, ref) values (uid, p_kind, v_ref) returning * into a;
  return jsonb_build_object('ok', true, 'attempt', a.id, 'reused', false, 'expires_at', a.expires_at);
end $f$;

-- ---------- server-verified answer + wallet ----------
create or replace function public.ed_answer_verified(
  p_attempt uuid, p_qkey text, p_choice int, p_text text, p_event_key text,
  p_claimed boolean default null)
returns jsonb language plpgsql security definer set search_path = public as $f$
declare
  uid uuid := auth.uid();
  w public.ed_wallet; award int := 0; pro boolean; delta int := 0;
  v_events int; v_gems int;
  q public.ed_qbank; a public.ed_attempts;
  v_verdict boolean; v_verified boolean := true; v_claimed boolean;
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

  if q.kind in ('mc','listen','order','type','dict','write') then
    v_verdict := public.ed_qverdict(q.kind, q.answer, p_choice, p_text);
    v_verified := true;
  else
    -- speaking / self-assessed production: the server has no way to grade audio,
    -- so the claimed result is recorded but never mints gems or moves the streak.
    v_verdict := coalesce(p_claimed, false);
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
                             'qkey', p_qkey, 'kind', q.kind, 'attempt', p_attempt));
  update public.ed_wallet set energy = w.energy, gems = w.gems,
    answer_streak = w.answer_streak, updated_at = now() where user_id = uid;

  insert into public.ed_attempt_answers(attempt_id, user_id, qkey, kind, correct, verified, claimed)
  values (p_attempt, uid, p_qkey, q.kind, v_verdict, v_verified, p_claimed);
  update public.ed_attempts
     set total = total + 1, correct = correct + (case when v_verdict then 1 else 0 end)
   where id = p_attempt;

  return public.ed_wallet_json(uid, jsonb_build_object(
    'award_gems', award, 'award_energy', 0, 'unlimited', pro,
    'correct', v_verdict, 'verified', v_verified, 'kind', q.kind));
end $f$;

-- ---------- legacy ed_answer: energy only, never gems (old builds) ----------
create or replace function public.ed_answer(p_event_key text, p_correct boolean)
returns jsonb language plpgsql security definer set search_path = public as $f$
declare w public.ed_wallet; pro boolean; delta int := 0; v_events int;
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
  select count(*) into v_events from public.ed_wallet_events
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
  insert into public.ed_wallet_events(user_id, event_key, kind, energy_delta, gems_delta, meta)
  values (auth.uid(), p_event_key, 'answer', delta, 0,
          jsonb_build_object('correct', coalesce(p_correct, false), 'pro', pro, 'legacy', true));
  update public.ed_wallet set energy = w.energy, updated_at = now() where user_id = auth.uid();
  return public.ed_wallet_json(auth.uid(), jsonb_build_object(
    'award_gems', 0, 'award_energy', 0, 'unlimited', pro,
    'correct', coalesce(p_correct, false), 'legacy', true));
end $f$;

-- ---------- finish an attempt ----------
create or replace function public.ed_attempt_finish(p_attempt uuid, p_total int default null)
returns jsonb language plpgsql security definer set search_path = public as $f$
declare uid uuid := auth.uid(); a public.ed_attempts; v_total int; v_correct int;
        v_ratio numeric; v_key text; v_xp int := 0;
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
      set ratio = greatest(ed_lesson_results.ratio, excluded.ratio),
          total = case when excluded.ratio >= ed_lesson_results.ratio then excluded.total else ed_lesson_results.total end,
          correct = case when excluded.ratio >= ed_lesson_results.ratio then excluded.correct else ed_lesson_results.correct end,
          attempt_id = case when excluded.ratio >= ed_lesson_results.ratio then excluded.attempt_id else ed_lesson_results.attempt_id end,
          source = case when excluded.ratio >= ed_lesson_results.ratio then 'attempt' else ed_lesson_results.source end,
          updated_at = now();
    select ratio into v_ratio from public.ed_lesson_results where user_id = uid and ref = a.ref;
  else
    insert into public.ed_exam_results(user_id, ref, ratio, total, correct, attempt_id, source, updated_at)
    values (uid, a.ref, v_ratio, v_total, v_correct, p_attempt, 'attempt', now())
    on conflict (user_id, ref) do update
      set ratio = greatest(ed_exam_results.ratio, excluded.ratio),
          total = case when excluded.ratio >= ed_exam_results.ratio then excluded.total else ed_exam_results.total end,
          correct = case when excluded.ratio >= ed_exam_results.ratio then excluded.correct else ed_exam_results.correct end,
          attempt_id = case when excluded.ratio >= ed_exam_results.ratio then excluded.attempt_id else ed_exam_results.attempt_id end,
          source = case when excluded.ratio >= ed_exam_results.ratio then 'attempt' else ed_exam_results.source end,
          updated_at = now();
    select ratio into v_ratio from public.ed_exam_results where user_id = uid and ref = a.ref;
  end if;
  return jsonb_build_object('ok', true, 'duplicate', false, 'ratio', v_ratio,
    'total', v_total, 'correct', v_correct, 'kind', a.kind, 'ref', a.ref);
end $f$;

-- ---------- chests read the server records ----------
create or replace function public.ed_level_rank(p text)
returns int language sql immutable as $f$
  select case p when 'A1' then 1 when 'A2' then 2 when 'B1' then 3 when 'B2' then 4 when 'C1' then 5 when 'C2' then 6 else 0 end
$f$;
revoke all on function public.ed_level_rank(text) from public, anon, authenticated;

create or replace function public.ed_grant_chest(p_source_key text, p_type text)
returns jsonb language plpgsql security definer set search_path = public as $f$
declare c public.ed_chests; today_count int; kind text; ref text; v_ratio numeric; v_ok boolean := false;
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

  -- server-verified results only (client-written progress.data is not trusted)
  if kind='lesson' then
    select ratio into v_ratio from public.ed_lesson_results
     where user_id=auth.uid() and ref=ref;
    if v_ratio is null or v_ratio < 0.6 then
      return public.ed_wallet_json(auth.uid(), jsonb_build_object('ok',false,'error','not_in_progress')); end if;
    if p_type='rare' and v_ratio < 0.9 then
      return public.ed_wallet_json(auth.uid(), jsonb_build_object('ok',false,'error','not_in_progress')); end if;
  elsif kind='exam' then
    select ratio into v_ratio from public.ed_exam_results
     where user_id=auth.uid() and ref=ref;
    v_ok := v_ratio is not null and v_ratio >= case when ref ~ '^L' then 0.85 else 0.7 end;
    if not v_ok and ref ~ '^L(A1|A2|B1|B2|C1|C2)$' then
      -- a higher level exam (or a skip exam) unlocks the lower level exams
      select exists(select 1 from public.ed_exam_results e
                     where e.user_id=auth.uid() and e.ref ~ '^L(A1|A2|B1|B2|C1|C2)$'
                       and e.ratio >= 0.85
                       and public.ed_level_rank(substr(e.ref,2)) >= public.ed_level_rank(substr(ref,2)))
        into v_ok;
    end if;
    if not v_ok and ref ~ '^u' then
      -- a passed level exam fills every unit exam of that level
      select exists(select 1 from public.ed_exam_results e
                     where e.user_id=auth.uid() and e.ref ~ '^L(A1|A2|B1|B2|C1|C2)$'
                       and e.ratio >= 0.85)
        into v_ok;
    end if;
    if not v_ok then
      return public.ed_wallet_json(auth.uid(), jsonb_build_object('ok',false,'error','not_in_progress')); end if;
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
end $f$;

create or replace function public.ed_grant_perfect_chest(p_lesson text)
returns jsonb language plpgsql security definer set search_path = public as $f$
declare c public.ed_chests; src text; today_count int; v_ratio numeric; v_total int;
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
  select ratio, total into v_ratio, v_total from public.ed_lesson_results
   where user_id=auth.uid() and ref=p_lesson;
  if v_ratio is null or v_ratio < 1 or coalesce(v_total,0) < 3 then
    return public.ed_wallet_json(auth.uid(), jsonb_build_object('ok',false,'error','not_in_progress'));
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
end $f$;

-- ---------- certificates: exam score from the server record ----------
create or replace function public.ed_issue_certificate(p_course text, p_level text)
returns table(code text, student_name text, level text, course text, status text, issued_at timestamptz)
language plpgsql security definer set search_path = public as $f$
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
  -- exam score: server record only (written by ed_attempt_finish, back-filled for old progress)
  select e.ratio into v_exam from public.ed_exam_results e
   where e.user_id=v_user and e.ref=('L'||v_check);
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

  insert into public.ed_certificates(code,student_name,level,course,status,owner,eligibility)
  select v_code,coalesce(v_name,'Student'),v_level,v_course,'valid',v_user,
         jsonb_build_object('cefr',v_cefr,'exam',v_exam,'exam_source','server','pro',true,'at',now())
   where not exists(select 1 from public.ed_certificates c
                     where c.owner=v_user and c.level=v_level
                       and c.course=v_course);

  select c.code,c.student_name,c.level,c.course,c.status,c.issued_at
    into code,student_name,level,course,status,issued_at
    from public.ed_certificates c
   where c.owner=v_user and c.level=v_level and c.course=v_course
   order by c.issued_at asc nulls last limit 1;
  if found then return next; end if;
end $f$;

-- ---------- grants ----------
revoke all on function public.ed_attempt_start(text, text) from public, anon;
revoke all on function public.ed_answer_verified(uuid, text, int, text, text, boolean) from public, anon;
revoke all on function public.ed_attempt_finish(uuid, int) from public, anon;
grant execute on function public.ed_attempt_start(text, text) to authenticated;
grant execute on function public.ed_answer_verified(uuid, text, int, text, text, boolean) to authenticated;
grant execute on function public.ed_attempt_finish(uuid, int) to authenticated;
