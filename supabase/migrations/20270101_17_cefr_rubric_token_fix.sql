-- 20270101_17_cefr_rubric_token_fix.sql
-- Follow-up to 20270101_15: ed_cefr_rubric tokenised with
-- regexp_matches(..., '[a-z]+(''[a-z]+)?') and took m[1]; for every word
-- without an apostrophe the optional group is NULL, so every token was NULL
-- and the function-word ratio was 0 -> honest answers were flagged
-- "no-function-words" (gibberish, capped at 35). Use a non-capturing group so
-- m[1] is always the whole word.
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
  impl int; funcn int; uniqr numeric; nq int; uqn int;
  qwords text[];
  v_conn text[] := array['because','but','and','so','however','although','first','then','finally','for example','in addition','on the other hand','therefore','moreover','nevertheless','consequently','in conclusion','while','whereas','despite','furthermore','in contrast','as a result'];
  v_func text := 'the a an and or but if because although however therefore in on at to for from with by of about into through after before between under over is am are was were be been being have has had do does did will would can could should may might must i you he she it we they my your his her our their this that these those there here as than then so such no not only very also just';
  c text; gib boolean := false; reason text := '';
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

  select coalesce(array_agg(m[1]), '{}') into qwords
    from regexp_matches(replace(replace(lower(t), '’', ''''), '‘', ''''), '[a-z]+(?:''[a-z]+)?', 'g') m;
  nq := coalesce(array_length(qwords, 1), 0);
  if nq >= 8 then
    select count(*) into impl from unnest(qwords) w
     where (length(replace(w, '''', '')) >= 3 and replace(w, '''', '') !~ '[aeiouy]')
        or replace(w, '''', '') ~ '[^aeiouy]{5,}'
        or replace(w, '''', '') ~ '(.)\1\1';
    select count(*) into funcn from unnest(qwords) w
     where w = any(string_to_array(v_func, ' '));
    select count(distinct w) into uqn from unnest(qwords) w;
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

notify pgrst, 'reload schema';
