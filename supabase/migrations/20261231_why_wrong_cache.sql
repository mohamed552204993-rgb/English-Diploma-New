-- «ليش غلط؟» cache (Mohammed 2026-12-31).
-- One generated explanation per normalized question+chosen-answer, reused
-- for later Pro students. Only the ai-tutor Edge Function (service role)
-- touches these tables: RLS on, no anon/authenticated grants, RPCs are
-- service-role only. Idempotent: safe to run more than once.

create table if not exists public.ed_why_wrong_cache (
  hash text primary key,
  question text not null,
  context text not null default '',
  options jsonb not null default '[]'::jsonb,
  chosen text not null,
  correct text not null,
  level text not null default 'A2',
  ui_lang text not null default 'ar',
  explanation text,
  status text not null default 'generating'
    check (status in ('generating','ready')),
  model text,
  hits integer not null default 0,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.ed_why_wrong_daily (
  day date primary key,
  generations integer not null default 0
);

alter table public.ed_why_wrong_cache enable row level security;
alter table public.ed_why_wrong_daily enable row level security;
revoke all on public.ed_why_wrong_cache from public, anon, authenticated;
revoke all on public.ed_why_wrong_daily from public, anon, authenticated;
grant all on public.ed_why_wrong_cache to service_role;
grant all on public.ed_why_wrong_daily to service_role;

-- Atomically: return the cached explanation, report busy/cap, or claim
-- one generation slot under the shared daily cap.
create or replace function public.ed_why_wrong_claim(
  p_hash text, p_question text, p_context text, p_options jsonb,
  p_chosen text, p_correct text, p_level text, p_ui_lang text,
  p_daily_cap integer default 300
) returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  row public.ed_why_wrong_cache%rowtype;
  today date := (now() at time zone 'Asia/Riyadh')::date;
  used integer;
begin
  insert into public.ed_why_wrong_daily(day, generations)
  values (today, 0) on conflict (day) do nothing;

  select * into row from public.ed_why_wrong_cache where hash = p_hash for update;
  if found and row.status = 'ready' and coalesce(row.explanation,'') <> '' then
    update public.ed_why_wrong_cache
       set hits = hits + 1, updated_at = now()
     where hash = p_hash;
    return jsonb_build_object('state','cached','explanation',row.explanation,
                              'model',row.model);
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
    explanation, status, model, updated_at)
  values (
    p_hash, p_question, coalesce(p_context,''), coalesce(p_options,'[]'::jsonb),
    p_chosen, p_correct, coalesce(p_level,'A2'), coalesce(p_ui_lang,'ar'),
    null, 'generating', null, now())
  on conflict (hash) do update set
    question = excluded.question, context = excluded.context,
    options = excluded.options, chosen = excluded.chosen,
    correct = excluded.correct, level = excluded.level,
    ui_lang = excluded.ui_lang, explanation = null,
    status = 'generating', model = null, updated_at = now();

  return jsonb_build_object('state','claim');
end;
$$;

create or replace function public.ed_why_wrong_complete(
  p_hash text, p_explanation text, p_model text
) returns boolean
language plpgsql
security definer
set search_path = public
as $$
begin
  update public.ed_why_wrong_cache
     set explanation = p_explanation, model = p_model,
         status = 'ready', updated_at = now()
   where hash = p_hash and status = 'generating';
  return found;
end;
$$;

-- Release a claim without a stored explanation. p_refund gives the shared
-- daily slot back (used when the student's own AI allowance is exhausted
-- before any provider call); provider failures keep the slot spent.
create or replace function public.ed_why_wrong_release(
  p_hash text, p_refund boolean default false
) returns boolean
language plpgsql
security definer
set search_path = public
as $$
declare
  today date := (now() at time zone 'Asia/Riyadh')::date;
begin
  delete from public.ed_why_wrong_cache
   where hash = p_hash and status = 'generating';
  if found and coalesce(p_refund,false) then
    update public.ed_why_wrong_daily
       set generations = greatest(0, generations - 1) where day = today;
  end if;
  return found;
end;
$$;

revoke all on function public.ed_why_wrong_claim(text,text,text,jsonb,text,text,text,text,integer)
  from public, anon, authenticated;
revoke all on function public.ed_why_wrong_complete(text,text,text)
  from public, anon, authenticated;
revoke all on function public.ed_why_wrong_release(text,boolean)
  from public, anon, authenticated;
grant execute on function public.ed_why_wrong_claim(text,text,text,jsonb,text,text,text,text,integer)
  to service_role;
grant execute on function public.ed_why_wrong_complete(text,text,text) to service_role;
grant execute on function public.ed_why_wrong_release(text,boolean) to service_role;

-- Verification markers (parent: expect these exact values after running):
select 'ed-why-wrong-cache-v1' as marker,
       (select count(*) from public.ed_why_wrong_cache) as cached_rows,
       (select coalesce(max(generations),0) from public.ed_why_wrong_daily) as max_daily_generations;
