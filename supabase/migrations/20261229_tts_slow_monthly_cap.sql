-- Monthly Amazon free-tier cap for natural-slow TTS generation.
-- Generative: 100k chars/month; Neural: 1M chars/month (caps are
-- passed by the tts function). Stored slow clips are unaffected.
create table if not exists public.ed_tts_slow_monthly (
  month text not null,
  engine text not null,
  chars bigint not null default 0,
  primary key (month, engine)
);
alter table public.ed_tts_slow_monthly enable row level security;
revoke all on public.ed_tts_slow_monthly from anon, authenticated;

create or replace function public.ed_tts_slow_reserve(
  p_engine text, p_chars int, p_cap bigint
) returns boolean
language plpgsql
security definer
set search_path = public
as $$
declare
  v_month text := to_char(now() at time zone 'utc', 'YYYY-MM');
  v_chars bigint;
begin
  if p_engine not in ('generative','neural') or p_chars <= 0 or p_cap <= 0 then
    return false;
  end if;
  insert into public.ed_tts_slow_monthly(month, engine, chars)
  values (v_month, p_engine, 0)
  on conflict (month, engine) do nothing;
  update public.ed_tts_slow_monthly
     set chars = chars + p_chars
   where month = v_month and engine = p_engine
     and chars + p_chars <= p_cap
  returning chars into v_chars;
  return v_chars is not null;
end;
$$;
revoke all on function public.ed_tts_slow_reserve(text,int,bigint) from public, anon, authenticated;
grant execute on function public.ed_tts_slow_reserve(text,int,bigint) to service_role;
