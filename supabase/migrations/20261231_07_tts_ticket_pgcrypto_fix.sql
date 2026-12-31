-- P0-5 fix: pgcrypto lives in the `extensions` schema on this project, so
-- hmac()/gen_random_bytes() must be schema-qualified. Recreates the three
-- ticket functions from 20261231_06_tts_ticket_monthly_cap.sql with the
-- qualified calls (06 is corrected too for fresh installs).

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
  v := btrim(coalesce(v, ''), '"');
  if length(v) < 32 then
    v := encode(extensions.gen_random_bytes(32), 'hex');
    insert into public.app_settings(key, value) values ('tts_ticket_secret', to_jsonb(v))
    on conflict (key) do update set value = excluded.value, updated_at = now();
  end if;
  return v;
end $$;
revoke all on function public.ed_tts_ticket_secret() from public, anon, authenticated;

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
