-- 20270101_15_cefr_server_results.sql
-- Third security audit (2027-01-01), item M-1 (certificate eligibility is
-- decided from client-written data).
--
-- Before: ed_issue_certificate read progress.data->'cefr'->[level] (pass,
-- score, speaking, writing). progress is written by the client itself
-- (POST /rest/v1/progress, merge-duplicates), so any student could PATCH
-- {"cefr":{"A1":{"pass":true,"score":95,...}}} and satisfy the CEFR gate
-- without ever doing the speaking/writing assessment (only the level exam
-- result was server-side). Nobody currently has a 'cefr' key in progress
-- (checked: 0 rows), so there is no legacy data to migrate.
--
-- Fix: the CEFR assessment is scored on the server.
--   * new table ed_cefr_results (one row per user+level, RLS: read own only,
--     writes only through the SECURITY DEFINER RPC);
--   * ed_cefr_rubric(text, target_words): SQL port of the app's local CEFR
--     rubric (length, range, coherence, accuracy; cap 92; implausible text
--     capped at 35) — the same numbers the app already computed locally;
--   * ed_cefr_submit(level, speak_text, write_text): checks the same minimum
--     lengths the app checks, rate-limits (30/hour), scores both texts,
--     stores the best result (pass first, then score) and returns the
--     authoritative speaking / writing / total / pass;
--   * ed_issue_certificate now requires ed_cefr_results (pass, score>=70,
--     speaking>=60, writing>=60) AND ed_exam_results for L<level> with
--     ratio>=0.6 and total>=3 (a server-graded attempt, not a backfill row).
-- The web client (docs/app/index.html) calls ed_cefr_submit on submit and
-- shows the server verdict; the AI tutor reply stays as qualitative feedback.

create table if not exists public.ed_cefr_results (
  user_id uuid not null references auth.users(id) on delete cascade,
  level text not null check (level in ('A1','A2','B1','B2','C1','C2')),
  pass boolean not null default false,
  score int not null default 0,
  speaking int not null default 0,
  writing int not null default 0,
  method text not null default 'server_rubric',
  speak_words int not null default 0,
  write_words int not null default 0,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  primary key (user_id, level)
);

alter table public.ed_cefr_results enable row level security;
revoke all on table public.ed_cefr_results from public, anon, authenticated;
grant select on table public.ed_cefr_results to authenticated;
drop policy if exists ed_cefr_results_select_own on public.ed_cefr_results;
create policy ed_cefr_results_select_own on public.ed_cefr_results
  for select to authenticated using (user_id = auth.uid());

-- server CEFR rubric (port of the app's localScore + a plausibility check)
create or replace function public.ed_cefr_rubric(p_text text, p_target integer)
returns jsonb
language plpgsql
immutable
set search_path to 'public'
as $function$
declare
  t text := coalesce(p_text, '');
  v_words text[];
  n int; uq int; sents int; conn int; longw int; low text;
  div numeric; len numeric; rng numeric; coh numeric; acc numeric; score numeric;
  impl int; funcn int; uniqr numeric; nq int; uqn int; lsum int;
  qwords text[];
  v_conn text[] := array['because','but','and','so','however','although','first','then','finally','for example','in addition','on the other hand','therefore','moreover','nevertheless','consequently','in conclusion','while','whereas','despite','furthermore','in contrast','as a result'];
  v_func text := 'the a an and or but if because although however therefore in on at to for from with by of about into through after before between under over is am are was were be been being have has had do does did will would can could should may might must i you he she it we they my your his her our their this that these those there here as than then so such no not only very also just';
  c text; q text; bare text; gib boolean := false; reason text := '';
begin
  if btrim(t) <> '' then
    select coalesce(array_agg(x), '{}') into v_words
      from regexp_split_to_table(btrim(t), '\s+') x
     where x ~ '[A-Za-z]';
  else
    v_words := '{}';
  end if;
  n := coalesce(array_length(v_words, 1), 0);
  if n = 0 then
    return jsonb_build_object('score', 0, 'gibberish', false, 'reason', '',
      'parts', jsonb_build_object('length', 0, 'range', 0, 'coherence', 0, 'accuracy', 0));
  end if;

  select count(distinct lower(regexp_replace(x, '[^a-z'']', '', 'g'))) into uq from unnest(v_words) x;
  div := uq::numeric / greatest(n, 1);
  select count(*) into sents from regexp_split_to_table(t, '[.!?]+') s where length(btrim(s)) > 2;
  low := ' ' || lower(t) || ' ';
  conn := 0;
  foreach c in array v_conn loop
    if position(' ' || c || ' ' in low) > 0 or position(' ' || c || ',' in low) > 0 then
      conn := conn + 1;
    end if;
  end loop;
  select count(*) into longw from unnest(v_words) x where length(x) >= 8;

  len := least(1, n::numeric / greatest(coalesce(p_target, 1), 1));
  rng := least(1, div * 1.6 + (longw::numeric / greatest(n, 1)) * 1.2);
  coh := least(1, conn::numeric / 4 + case when sents >= 3 then 0.3 else 0 end);
  acc := 0.55;
  if btrim(t) ~ '[.!?]$' then acc := acc + 0.1; end if;
  if btrim(t) ~ '^[A-Z]' then acc := acc + 0.05; end if;
  score := round(100 * (0.35 * len + 0.25 * rng + 0.2 * coh + 0.2 * acc));

  -- plausibility (port of the app's __edEnglishQuality without its dictionary)
  select coalesce(array_agg(m[1]), '{}') into qwords
    from regexp_matches(replace(replace(lower(t), '’', ''''), '‘', ''''), '[a-z]+(''[a-z]+)?', 'g') m;
  nq := coalesce(array_length(qwords, 1), 0);
  if nq >= 8 then
    select count(*) into impl from unnest(qwords) w
     where (length(replace(w, '''', '')) >= 3 and replace(w, '''', '') !~ '[aeiouy]')
        or replace(w, '''', '') ~ '[^aeiouy]{5,}'
        or replace(w, '''', '') ~ '(.)\1\1';
    select count(*) into funcn from unnest(qwords) w
     where w = any(string_to_array(v_func, ' '));
    select count(distinct w), sum(length(w)) into uqn, lsum from unnest(qwords) w;
    uniqr := uqn::numeric / nq;
    if impl::numeric / nq > 0.25 then gib := true; reason := 'implausible-words';
    elsif nq >= 15 and funcn::numeric / nq < 0.08 then gib := true; reason := 'no-function-words';
    elsif nq >= 25 and uniqr < 0.25 then gib := true; reason := 'repetition';
    end if;
  end if;
  if gib then score := least(score, 35); end if;

  return jsonb_build_object('score', least(92, score)::int, 'gibberish', gib, 'reason', reason,
    'words', n,
    'parts', jsonb_build_object('length', round(len * 100), 'range', round(rng * 100),
                                'coherence', round(coh * 100), 'accuracy', round(acc * 100)));
end $function$;

create or replace function public.ed_cefr_submit(p_level text, p_speak text, p_write text)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  uid uuid := auth.uid();
  lv text := upper(btrim(coalesce(p_level, '')));
  sp_txt text := coalesce(p_speak, '');
  wr_txt text := coalesce(p_write, '');
  need int; sw int; ww int;
  rs jsonb; rw jsonb;
  sp int; wr int; tot int; okp boolean;
  v_best public.ed_cefr_results;
begin
  if uid is null then return jsonb_build_object('ok', false, 'error', 'not_authenticated'); end if;
  perform public.ed_assert_not_banned();
  if lv not in ('A1','A2','B1','B2','C1','C2') then
    return jsonb_build_object('ok', false, 'error', 'bad_level'); end if;
  need := case lv when 'A1' then 40 when 'A2' then 70 when 'B1' then 110
                   when 'B2' then 160 when 'C1' then 220 else 280 end;
  if length(sp_txt) > 8000 or length(wr_txt) > 20000 then
    return jsonb_build_object('ok', false, 'error', 'too_long'); end if;

  if btrim(sp_txt) <> '' then
    select count(*) into sw from regexp_split_to_table(btrim(sp_txt), '\s+') x where x ~ '[A-Za-z]';
  else sw := 0; end if;
  if btrim(wr_txt) <> '' then
    select count(*) into ww from regexp_split_to_table(btrim(wr_txt), '\s+') x where x ~ '[A-Za-z]';
  else ww := 0; end if;
  if sw < round(need * 0.5) then
    return jsonb_build_object('ok', false, 'error', 'speak_too_short', 'need', round(need * 0.5), 'words', sw); end if;
  if ww < need then
    return jsonb_build_object('ok', false, 'error', 'write_too_short', 'need', need, 'words', ww); end if;
  if not public.ed_rate_hit('cefr_submit', uid::text, 30, 3600) then
    return jsonb_build_object('ok', false, 'error', 'rate_limited'); end if;

  rs := public.ed_cefr_rubric(sp_txt, round(need * 0.8));
  rw := public.ed_cefr_rubric(wr_txt, need);
  sp := (rs->>'score')::int; wr := (rw->>'score')::int;
  tot := round((sp + wr) / 2.0);
  okp := (tot >= 70 and sp >= 60 and wr >= 60);

  insert into public.ed_cefr_results(user_id, level, pass, score, speaking, writing, method, speak_words, write_words)
  values (uid, lv, okp, tot, sp, wr, 'server_rubric', sw, ww)
  on conflict (user_id, level) do update
    set pass = excluded.pass, score = excluded.score, speaking = excluded.speaking,
        writing = excluded.writing, method = excluded.method,
        speak_words = excluded.speak_words, write_words = excluded.write_words,
        updated_at = now()
    where (excluded.pass and not ed_cefr_results.pass)
       or (excluded.score > ed_cefr_results.score);

  select * into v_best from public.ed_cefr_results where user_id = uid and level = lv;
  return jsonb_build_object('ok', true, 'level', lv,
    'speaking', sp, 'writing', wr, 'total', tot, 'pass', okp,
    'method', 'server_rubric',
    'gibberish', coalesce((rs->>'gibberish')::boolean, false) or coalesce((rw->>'gibberish')::boolean, false),
    'speak_words', sw, 'write_words', ww,
    'best', jsonb_build_object('pass', v_best.pass, 'score', v_best.score,
                               'speaking', v_best.speaking, 'writing', v_best.writing,
                               'method', v_best.method));
end $function$;

revoke all on function public.ed_cefr_rubric(text, integer) from public, anon;
revoke all on function public.ed_cefr_submit(text, text, text) from public, anon;
grant execute on function public.ed_cefr_submit(text, text, text) to authenticated;

-- certificate gate: server CEFR result + server-graded level exam
create or replace function public.ed_issue_certificate(p_course text, p_level text)
returns table(code text, student_name text, level text, course text, status text, issued_at timestamp with time zone)
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_user uuid:=auth.uid();
  v_course text:=coalesce(nullif(trim(p_course),''),'English Diploma');
  v_level text:=upper(trim(coalesce(p_level,'')));
  v_check text; v_name text; v_code text;
  v_pass boolean; v_score numeric; v_sp numeric; v_wr numeric; v_method text;
  v_exam numeric; v_exam_total int;
  v_alpha text:='ABCDEFGHJKMNPQRSTUVWXYZ23456789';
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
  select r.pass, r.score, r.speaking, r.writing, r.method
    into v_pass, v_score, v_sp, v_wr, v_method
    from public.ed_cefr_results r
   where r.user_id=v_user and r.level=v_check;
  select e.ratio, coalesce(e.total,0) into v_exam, v_exam_total
    from public.ed_exam_results e
   where e.user_id=v_user and e.ref=('L'||v_check);
  if v_pass is not true
     or v_score is null or v_score<70
     or coalesce(v_sp,0)<60
     or coalesce(v_wr,0)<60
     or v_exam is null or v_exam<0.6
     or coalesce(v_exam_total,0)<3 then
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
         jsonb_build_object('cefr',jsonb_build_object('pass',v_pass,'score',v_score,
                             'speaking',v_sp,'writing',v_wr,'method',v_method,'source','server'),
                            'exam',v_exam,'exam_total',v_exam_total,
                            'exam_source','server','pro',true,'at',now())
   where not exists(select 1 from public.ed_certificates c
                     where c.owner=v_user and c.level=v_level
                       and c.course=v_course);

  select c.code,c.student_name,c.level,c.course,c.status,c.issued_at
    into code,student_name,level,course,status,issued_at
    from public.ed_certificates c
   where c.owner=v_user and c.level=v_level and c.course=v_course
   order by c.issued_at asc nulls last limit 1;
  if found then return next; end if;
end $function$;

notify pgrst, 'reload schema';
