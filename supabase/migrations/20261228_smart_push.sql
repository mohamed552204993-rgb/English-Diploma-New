-- Smart push token registry (بنية دفع خادمي — إشعارات ذكية), 2026-12-28.
-- NOT RUN anywhere by this change: file only, awaiting Mohammed's order.
-- Additive only: one new table + two RPCs. No existing table, policy or
-- function is touched. No secret of any kind lives in this file.
--
-- Security model (mirrors the project's no-direct-grant convention):
--   * RLS is enabled and NO policy/grant gives anon/authenticated any
--     direct select/insert/update/delete on ed_push_tokens, so tokens
--     can never be listed or read from the client.
--   * The only client entry points are two SECURITY DEFINER RPCs that
--     act strictly on auth.uid() (the signed-in student themself):
--     register/refresh own token, disable own token.
--   * A future server sender (edge function with the service role,
--     which bypasses RLS) reads enabled tokens; that path does not
--     exist yet and no FCM credential is configured.

create table if not exists public.ed_push_tokens(
  user_id uuid not null references auth.users(id) on delete cascade,
  platform text not null check(platform in('android','ios','web')),
  token text not null check(char_length(token) between 10 and 4096),
  enabled boolean not null default true,
  tz text not null default 'Asia/Riyadh' check(char_length(tz) between 1 and 64),
  updated_at timestamptz not null default now(),
  primary key(user_id, platform, token),
  unique(token)
);
create index if not exists ed_push_tokens_user_idx
  on public.ed_push_tokens(user_id) where enabled;

alter table public.ed_push_tokens enable row level security;
-- Deliberately no policies and no grants to anon/authenticated:
-- direct table access from clients is denied by RLS + missing grants.
revoke all on public.ed_push_tokens from anon, authenticated;

-- Register or refresh the caller's own push token. If the same device
-- token was previously registered to another account (shared phone),
-- ownership moves to the caller, who physically holds the device.
create or replace function public.ed_push_token_register(
  p_platform text, p_token text, p_tz text default 'Asia/Riyadh')
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid uuid := auth.uid();
begin
  if v_uid is null then
    return jsonb_build_object('ok', false, 'error', 'not_signed_in');
  end if;
  if p_platform not in ('android','ios','web')
     or p_token is null or char_length(p_token) not between 10 and 4096 then
    return jsonb_build_object('ok', false, 'error', 'invalid_token');
  end if;
  insert into public.ed_push_tokens(user_id, platform, token, enabled, tz, updated_at)
  values (v_uid, p_platform, p_token, true,
          coalesce(nullif(left(p_tz, 64), ''), 'Asia/Riyadh'), now())
  on conflict (token) do update
    set user_id = excluded.user_id,
        platform = excluded.platform,
        enabled = true,
        tz = excluded.tz,
        updated_at = now();
  return jsonb_build_object('ok', true);
end;
$$;

-- Disable the caller's own token (logout / notifications turned off).
-- Only rows belonging to auth.uid() can be affected.
create or replace function public.ed_push_token_disable(p_token text)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid uuid := auth.uid();
  v_n int;
begin
  if v_uid is null then
    return jsonb_build_object('ok', false, 'error', 'not_signed_in');
  end if;
  update public.ed_push_tokens
     set enabled = false, updated_at = now()
   where user_id = v_uid and token = p_token;
  get diagnostics v_n = row_count;
  return jsonb_build_object('ok', true, 'disabled', v_n);
end;
$$;

revoke all on function public.ed_push_token_register(text, text, text) from public, anon;
revoke all on function public.ed_push_token_disable(text) from public, anon;
grant execute on function public.ed_push_token_register(text, text, text) to authenticated;
grant execute on function public.ed_push_token_disable(text) to authenticated;
