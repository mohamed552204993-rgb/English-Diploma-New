-- Phase 2 (performance): cheap progress version + include it in the status ping.
-- The client used to download the whole progress row (up to ~120 KB) every 5 minutes just to find out
-- whether anything changed. ed_progress_version() returns a 32-char md5 of the stored jsonb plus its
-- updated_at, so an unchanged row costs a few bytes instead of the full payload.
-- ed_status_ping() now also carries progress_hash/progress_bytes, letting the client drive its sync check
-- from the single 5-minute status call instead of a second polling timer.

create or replace function public.ed_progress_version()
returns jsonb
language plpgsql
stable
security definer
set search_path to 'public'
as $function$
declare
  uid uuid := auth.uid();
  v_hash text;
  v_at timestamptz;
  v_bytes int := 0;
begin
  if uid is null then
    return jsonb_build_object('ok', false, 'reason', 'auth_required');
  end if;
  select md5(coalesce(p.data::text, '')), p.updated_at, pg_column_size(p.data)
    into v_hash, v_at, v_bytes
    from public.progress p
   where p.user_id = uid;
  if v_hash is null then
    return jsonb_build_object('ok', true, 'hash', null, 'updated_at', null, 'bytes', 0);
  end if;
  return jsonb_build_object('ok', true, 'hash', v_hash, 'updated_at', v_at, 'bytes', coalesce(v_bytes, 0));
end $function$;

revoke all on function public.ed_progress_version() from public, anon;
grant execute on function public.ed_progress_version() to authenticated, service_role;

create or replace function public.ed_status_ping()
returns jsonb
language plpgsql
stable
security definer
set search_path to 'public'
as $function$
declare
  uid uuid := auth.uid();
  v_banned boolean := false;
  v_until timestamptz;
  v_warn int := 0;
  v_pro boolean := false;
  v_end timestamptz;
  v_req int := 0;
  v_phash text;
  v_pbytes int := 0;
begin
  if uid is null then
    return jsonb_build_object('ok', false, 'reason', 'auth_required');
  end if;

  select coalesce(b.banned_until > now(), false), b.banned_until, coalesce(b.warnings, 0)
    into v_banned, v_until, v_warn
    from public.ed_user_bans b
   where b.user_id = uid;
  v_banned := coalesce(v_banned, false);
  v_warn := coalesce(v_warn, 0);

  select true, s.current_period_end
    into v_pro, v_end
    from public.subscriptions s
   where s.user_id = uid
     and s.plan = 'pro'
     and s.status = 'active'
     and s.current_period_end > now()
   order by s.current_period_end desc
   limit 1;
  v_pro := coalesce(v_pro, false);
  if not v_pro then
    v_end := null;
  end if;

  select count(*)
    into v_req
    from public.ed_friend_requests r
   where r.addressee_id = uid
     and r.status = 'pending'
     and not public.ed_friends_blocked(r.requester_id, uid);
  v_req := coalesce(v_req, 0);

  select md5(coalesce(p.data::text, '')), pg_column_size(p.data)
    into v_phash, v_pbytes
    from public.progress p
   where p.user_id = uid;

  return jsonb_build_object(
    'ok', true,
    'banned', v_banned,
    'banned_until', v_until,
    'warnings', v_warn,
    'is_pro', v_pro,
    'period_end', v_end,
    'friend_requests', v_req,
    'progress_hash', v_phash,
    'progress_bytes', coalesce(v_pbytes, 0),
    'server_time', now());
end $function$;

revoke all on function public.ed_status_ping() from public, anon;
grant execute on function public.ed_status_ping() to authenticated, service_role;
