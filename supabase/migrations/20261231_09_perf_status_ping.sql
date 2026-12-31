-- Phase 2 (performance): one lightweight status RPC for the client.
-- Replaces the three separate background polls (support/ban_status, subscriptions/status, ed_friend_requests_list)
-- with a single authenticated call that returns only small scalar fields:
--   banned / banned_until / warnings  (same values as public.ed_ban_status(auth.uid()))
--   is_pro / period_end               (same rule as public.ed_is_pro(auth.uid()) / subscriptions Edge)
--   friend_requests                   (pending incoming requests count, same filter as ed_friend_requests_list incoming)
--   server_time                       (for clock drift / cache decisions)
-- No behaviour is changed; reads only rows belonging to auth.uid().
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

  return jsonb_build_object(
    'ok', true,
    'banned', v_banned,
    'banned_until', v_until,
    'warnings', v_warn,
    'is_pro', v_pro,
    'period_end', v_end,
    'friend_requests', v_req,
    'server_time', now());
end $function$;

revoke all on function public.ed_status_ping() from public, anon;
grant execute on function public.ed_status_ping() to authenticated, service_role;
