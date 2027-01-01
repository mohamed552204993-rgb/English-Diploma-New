-- 20270101_16_cefr_submit_int_fix.sql
-- Follow-up to 20270101_15: ed_cefr_submit called ed_cefr_rubric(text, round(need*0.8))
-- where round() returns numeric, so the call failed with
-- "function public.ed_cefr_rubric(text, numeric) does not exist".
-- Same integer arithmetic, no behaviour change:
--   min speak words = need/2 (A1 20, A2 35, B1 55, B2 80, C1 110, C2 140)
--   speak target    = need*4/5 (32, 56, 88, 128, 176, 224)  == Math.round(words*0.8)
--   total           = (sp+wr+1)/2                            == Math.round((sp+wr)/2)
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
  if sw < (need / 2) then
    return jsonb_build_object('ok', false, 'error', 'speak_too_short', 'need', need / 2, 'words', sw); end if;
  if ww < need then
    return jsonb_build_object('ok', false, 'error', 'write_too_short', 'need', need, 'words', ww); end if;
  if not public.ed_rate_hit('cefr_submit', uid::text, 30, 3600) then
    return jsonb_build_object('ok', false, 'error', 'rate_limited'); end if;

  rs := public.ed_cefr_rubric(sp_txt, (need * 4) / 5);
  rw := public.ed_cefr_rubric(wr_txt, need);
  sp := (rs->>'score')::int; wr := (rw->>'score')::int;
  tot := (sp + wr + 1) / 2;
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

notify pgrst, 'reload schema';
