-- P1-10: «ليش غلط؟» — TTL للكاش + إجبار الإجابة الصحيحة من بنك الأسئلة الخادمي.
-- 1) expires_at على جدول الكاش (30 يوماً) فلا يبقى شرح قديم للأبد.
-- 2) ed_why_wrong_bank(p_qkey): يعيد الإجابة الصحيحة من ed_qbank (service_role فقط)
--    ليتحقق السيرفر من صحة الإجابة بدل الثقة بنص العميل.
-- 3) ed_why_wrong_claim: يعيد التوليد إذا انتهى الـTTL ويضبط expires_at عند الحجز.

alter table public.ed_why_wrong_cache add column if not exists expires_at timestamptz;
update public.ed_why_wrong_cache set expires_at = now() + interval '30 days' where expires_at is null;

create or replace function public.ed_why_wrong_bank(p_qkey text)
returns jsonb language sql stable security definer set search_path to 'public' as $$
  select jsonb_build_object('answer', coalesce(answer->>'t',''), 'kind', kind, 'ref', ref)
  from public.ed_qbank where qkey = p_qkey and active = true limit 1;
$$;
revoke all on function public.ed_why_wrong_bank(text) from public, anon, authenticated;
grant execute on function public.ed_why_wrong_bank(text) to service_role;

create or replace function public.ed_why_wrong_claim(
  p_hash text, p_question text, p_context text, p_options jsonb,
  p_chosen text, p_correct text, p_level text, p_ui_lang text,
  p_daily_cap integer default 300)
returns jsonb language plpgsql security definer set search_path to 'public' as $function$
declare
  row public.ed_why_wrong_cache%rowtype;
  today date := (now() at time zone 'Asia/Riyadh')::date;
  used integer;
  ttl interval := interval '30 days';
begin
  insert into public.ed_why_wrong_daily(day, generations)
  values (today, 0) on conflict (day) do nothing;

  select * into row from public.ed_why_wrong_cache where hash = p_hash for update;
  if found and row.status = 'ready' and coalesce(row.explanation,'') <> ''
     and (row.expires_at is null or row.expires_at > now()) then
    update public.ed_why_wrong_cache
       set hits = hits + 1, updated_at = now()
     where hash = p_hash;
    return jsonb_build_object('state','cached','explanation',row.explanation,
                              'model',row.model,'expires_at',row.expires_at);
  end if;
  if found and row.status = 'generating'
     and row.updated_at > now() - interval '3 minutes' then
    return jsonb_build_object('state','busy');
  end if;

  select generations into used from public.ed_why_wrong_daily
   where day = today for update;
  if used >= greatest(1, coalesce(p_daily_cap,300)) then
    return jsonb_build_object('state','cap');
  end if;
  update public.ed_why_wrong_daily
     set generations = generations + 1 where day = today;

  insert into public.ed_why_wrong_cache(
    hash, question, context, options, chosen, correct, level, ui_lang,
    explanation, status, model, updated_at, expires_at)
  values (
    p_hash, p_question, coalesce(p_context,''), coalesce(p_options,'[]'::jsonb),
    p_chosen, p_correct, coalesce(p_level,'A2'), coalesce(p_ui_lang,'ar'),
    null, 'generating', null, now(), now() + ttl)
  on conflict (hash) do update set
    question = excluded.question, context = excluded.context,
    options = excluded.options, chosen = excluded.chosen,
    correct = excluded.correct, level = excluded.level,
    ui_lang = excluded.ui_lang, explanation = null,
    status = 'generating', model = null, updated_at = now(),
    expires_at = excluded.expires_at;

  return jsonb_build_object('state','claim');
end;
$function$;
revoke all on function public.ed_why_wrong_claim(text,text,text,jsonb,text,text,text,text,integer) from public, anon, authenticated;
grant execute on function public.ed_why_wrong_claim(text,text,text,jsonb,text,text,text,text,integer) to service_role;
