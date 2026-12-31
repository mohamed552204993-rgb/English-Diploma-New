-- P0-5 (security phase 1): TTS novel-generation gate.
-- 1) One monthly characters cap per paid engine for ALL novel generation
--    (normal + slow), configurable from app_settings, with a global kill
--    switch (app_settings.tts_gen_enabled = 0 stops every paid generation).
-- 2) Reserve / refund pair so a refused or failed generation never eats
--    the monthly cap.
-- 3) Short-lived signed ticket for confirmed accounts: ed_tts_ticket()
--    (authenticated) -> {ticket, exp}; ed_tts_ticket_check(ticket)
--    (service role only) -> user id or null. The Edge function requires a
--    ticket (or a verified Bearer JWT of a confirmed account) for novel
--    text; stored audio stays public for everyone.

create table if not exists public.ed_tts_monthly (
  month text not null,
  kind text not null,
  chars bigint not null default 0,
  updated_at timestamptz not null default now(),
  primary key (month, kind)
);
alter table public.ed_tts_monthly enable row level security;
revoke all on table public.ed_tts_monthly from public, anon, authenticated;
grant select, insert, update on table public.ed_tts_monthly to service_role;

create or replace function public.ed_tts_monthly_reserve(p_kind text, p_chars integer)
returns boolean
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_month text := to_char(now() at time zone 'utc', 'YYYY-MM');
  v_cap bigint;
  v_def integer;
  v_chars bigint;
begin
  if p_kind is null or p_kind not in ('generative', 'neural', 'gemini') then
    return false;
  end if;
  if p_chars is null or p_chars <= 0 or p_chars > 2000 then
    return false;
  end if;
  -- Kill switch: any non-positive value stops every paid generation.
  if coalesce(public.ed_setting_int('tts_gen_enabled', 1), 1) <= 0 then
    return false;
  end if;
  v_def := case p_kind when 'generative' then 100000 when 'neural' then 1000000 else 300000 end;
  v_cap := coalesce(public.ed_setting_int('tts_cap_' || p_kind, v_def), v_def);
  if v_cap <= 0 then
    return false;
  end if;
  perform pg_advisory_xact_lock(hashtext('ed_tts_monthly:' || v_month || ':' || p_kind));
  insert into public.ed_tts_monthly(month, kind, chars)
  values (v_month, p_kind, 0)
  on conflict (month, kind) do nothing;
  update public.ed_tts_monthly
     set chars = chars + p_chars, updated_at = now()
   where month = v_month and kind = p_kind
     and chars + p_chars <= v_cap
  returning chars into v_chars;
  return v_chars is not null;
end $$;
revoke all on function public.ed_tts_monthly_reserve(text, integer) from public, anon, authenticated;
grant execute on function public.ed_tts_monthly_reserve(text, integer) to service_role;

create or replace function public.ed_tts_monthly_refund(p_kind text, p_chars integer)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_month text := to_char(now() at time zone 'utc', 'YYYY-MM');
begin
  if p_kind is null or p_kind not in ('generative', 'neural', 'gemini') then
    return;
  end if;
  if p_chars is null or p_chars <= 0 then
    return;
  end if;
  update public.ed_tts_monthly
     set chars = greatest(0, chars - p_chars), updated_at = now()
   where month = v_month and kind = p_kind;
end $$;
revoke all on function public.ed_tts_monthly_refund(text, integer) from public, anon, authenticated;
grant execute on function public.ed_tts_monthly_refund(text, integer) to service_role;

-- Internal: HMAC secret for tickets, generated once and kept server-side.
create or replace function public.ed_tts_ticket_secret()
returns text
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v text;
begin
  select value::text into v from public.app_settings where key = 'tts_ticket_secret';
  -- jsonb string keeps its quotes when cast to text; strip them.
  v := btrim(coalesce(v, ''), '"');
  if length(v) < 32 then
    v := encode(extensions.gen_random_bytes(32), 'hex');
    insert into public.app_settings(key, value) values ('tts_ticket_secret', to_jsonb(v))
    on conflict (key) do update set value = excluded.value, updated_at = now();
  end if;
  return v;
end $$;
revoke all on function public.ed_tts_ticket_secret() from public, anon, authenticated;

-- Confirmed account -> short-lived ticket (valid through today + tomorrow UTC).
create or replace function public.ed_tts_ticket()
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_uid uuid := auth.uid();
  v_conf boolean;
  v_exp bigint;
  v_sig text;
begin
  if v_uid is null then
    return null;
  end if;
  select (u.email_confirmed_at is not null or u.phone_confirmed_at is not null)
    into v_conf
    from auth.users u where u.id = v_uid;
  if not coalesce(v_conf, false) then
    return null;
  end if;
  v_exp := extract(epoch from (date_trunc('day', now() at time zone 'utc') + interval '2 days'))::bigint;
  v_sig := encode(extensions.hmac(v_uid::text || '.' || v_exp::text, public.ed_tts_ticket_secret(), 'sha256'), 'hex');
  return jsonb_build_object(
    'ticket', 'v1.' || v_uid::text || '.' || v_exp::text || '.' || v_sig,
    'exp', v_exp
  );
end $$;
revoke all on function public.ed_tts_ticket() from public, anon;
grant execute on function public.ed_tts_ticket() to authenticated;

-- Service role only: ticket -> user id (or null).
create or replace function public.ed_tts_ticket_check(p_ticket text)
returns text
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  m text[];
  v_uid uuid;
  v_exp bigint;
  v_sig text;
  v_conf boolean;
begin
  if p_ticket is null or length(p_ticket) > 200 then
    return null;
  end if;
  m := regexp_match(
    p_ticket,
    '^v1\.([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})\.([0-9]{9,11})\.([0-9a-f]{64})$'
  );
  if m is null then
    return null;
  end if;
  v_uid := m[1]::uuid;
  v_exp := m[2]::bigint;
  v_sig := m[3];
  if v_exp < extract(epoch from now()) then
    return null;
  end if;
  if v_sig <> encode(extensions.hmac(v_uid::text || '.' || v_exp::text, public.ed_tts_ticket_secret(), 'sha256'), 'hex') then
    return null;
  end if;
  select (u.email_confirmed_at is not null or u.phone_confirmed_at is not null)
    into v_conf
    from auth.users u where u.id = v_uid;
  if not coalesce(v_conf, false) then
    return null;
  end if;
  return v_uid::text;
end $$;
revoke all on function public.ed_tts_ticket_check(text) from public, anon, authenticated;
grant execute on function public.ed_tts_ticket_check(text) to service_role;
