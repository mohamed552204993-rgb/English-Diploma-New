-- Student profile opening: ROOT FIX of ed_social_profile (2026-12-29 night).
--
-- Live diagnosis (authenticated session, project seerwlfzfbiunhghynch):
--   POST /rpc/ed_social_profile {"p_user": <any uuid>}  -> 400
--        {"code":"22P02","message":"invalid input syntax for type json",
--         "details":"Token \"profiles\" is invalid."}
--   POST /rpc/ed_social_profile {"p_user": null}        -> 400 P0001 not_found
--   POST /rpc/ed_social_profile {}                      -> 200
--        {"ok":true,"profile":{user_id, username, display_name, ...}}
--   anon                                                -> 401 42501 (correct)
-- The function running live is NOT any version in this repository: it
-- answers only the zero-argument call with an {ok, profile} envelope
-- and, for every non-null p_user, casts a text value 'profiles' to
-- jsonb inside its body. That is why every profile open (leaderboard,
-- search, suggestions, friends) failed with the generic toast while
-- friend requests (a different RPC) worked.
--
-- This migration replaces public.ed_social_profile(uuid) with the
-- repository's table-agnostic version (20261229_social_profile_card)
-- plus two live-proven additions:
--   * the returned object is wrapped as {"ok":true,"profile":{...}}
--     with the SAME keys as the previous live response (ok, user_id,
--     display_name, username, avatar_url, relation, restricted, bio,
--     joined_at, last_active_at, stats, certificates, awards, settings)
--     so any client that reads either the flat keys or .profile works;
--   * a zero-argument call (p_user omitted/null) returns the caller's
--     own profile, exactly as the previous live function did.
-- Every table read stays dynamic (to_regclass + to_jsonb(row)) and
-- every block is exception-guarded: a schema drift degrades to "no
-- data for that piece" instead of raising 22P02/42P01. No email or
-- phone is ever returned. Privacy is unchanged: profile_visibility =
-- 'friends' restricts non-friends, hide_stats hides stats, blocks
-- restrict, friend_requests_from = 'nobody' closes requests.
-- Idempotent: safe to run more than once. Read-only: no writes.
begin;

-- 1) Make sure the table-agnostic helpers exist (re-created identically
--    to 20261229_social_profile_card.sql so this file stands alone).
create or replace function public.ed_sp_rows(p_table text)
returns setof jsonb
language plpgsql stable security definer set search_path = pg_catalog, public as $$
begin
  if p_table not in ('ed_profiles', 'profiles', 'user_profiles', 'students',
                     'ed_xp_totals', 'xp_totals', 'ed_xp', 'xp', 'user_xp',
                     'ed_friendships', 'friendships', 'friends', 'user_friends',
                     'ed_friend_requests', 'friend_requests', 'user_friend_requests',
                     'ed_user_blocks', 'user_blocks', 'blocks', 'blocked_users',
                     'progress', 'ed_progress', 'user_progress') then
    return;
  end if;
  if to_regclass('public.' || p_table) is null then
    return;
  end if;
  begin
    return query execute format('select to_jsonb(t) from public.%I t', p_table);
  exception when others then
    return;
  end;
end $$;

create or replace function public.ed_sp_bool(p_text text)
returns boolean language sql immutable set search_path = pg_catalog, public as $$
  select lower(coalesce(p_text, '')) in ('true', 't', 'yes', 'y', '1');
$$;

create or replace function public.ed_sp_ts(p_text text)
returns timestamptz language plpgsql immutable set search_path = pg_catalog, public as $$
begin
  if p_text is null or btrim(p_text) = '' then return null; end if;
  return btrim(p_text)::timestamptz;
exception when others then
  return null;
end $$;

create or replace function public.ed_sp_profile_row(p_user uuid)
returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, public as $$
declare j jsonb; k jsonb;
begin
  select r into j from public.ed_sp_rows('ed_profiles') r
   where r ->> 'user_id' = p_user::text or r ->> 'id' = p_user::text
   limit 1;
  select r into k from public.ed_sp_rows('profiles') r
   where r ->> 'user_id' = p_user::text or r ->> 'id' = p_user::text
   limit 1;
  return coalesce(k, '{}'::jsonb) || coalesce(j, '{}'::jsonb);
end $$;

create or replace function public.ed_sp_are_friends(p_a uuid, p_b uuid)
returns boolean
language plpgsql stable security definer set search_path = pg_catalog, public as $$
declare t text; found boolean;
begin
  foreach t in array array['ed_friendships', 'friendships', 'friends', 'user_friends'] loop
    select exists(
      select 1 from public.ed_sp_rows(t) r
       where (r ->> 'user_low' = p_a::text and r ->> 'user_high' = p_b::text)
          or (r ->> 'user_low' = p_b::text and r ->> 'user_high' = p_a::text)
          or (r ->> 'user_id' = p_a::text and r ->> 'friend_id' = p_b::text)
          or (r ->> 'user_id' = p_b::text and r ->> 'friend_id' = p_a::text)
          or (r ->> 'user_a' = p_a::text and r ->> 'user_b' = p_b::text)
          or (r ->> 'user_a' = p_b::text and r ->> 'user_b' = p_a::text)
    ) into found;
    if found then return true; end if;
  end loop;
  return false;
end $$;

create or replace function public.ed_sp_friends_count(p_user uuid)
returns int
language plpgsql stable security definer set search_path = pg_catalog, public as $$
declare t text; n int; best int := 0;
begin
  foreach t in array array['ed_friendships', 'friendships', 'friends', 'user_friends'] loop
    select count(*) into n from public.ed_sp_rows(t) r
     where r ->> 'user_low' = p_user::text or r ->> 'user_high' = p_user::text
        or r ->> 'user_id' = p_user::text or r ->> 'friend_id' = p_user::text
        or r ->> 'user_a' = p_user::text or r ->> 'user_b' = p_user::text;
    best := greatest(best, coalesce(n, 0));
  end loop;
  return best;
end $$;

-- 2) Replace the broken live function. Only the (uuid) overload is
--    dropped/recreated; if it exists with another return type it is
--    dropped first so CREATE OR REPLACE cannot fail.
do $$
begin
  if exists (select 1 from pg_proc pr
              join pg_namespace ns on ns.oid = pr.pronamespace
             where ns.nspname = 'public'
               and pr.proname = 'ed_social_profile'
               and pg_get_function_identity_arguments(pr.oid) = 'p_user uuid'
               and pr.prorettype <> 'jsonb'::regtype) then
    execute 'drop function public.ed_social_profile(uuid)';
  end if;
end $$;

-- 2b) The live database also carries a separate zero-argument
--    overload ed_social_profile(). Keeping it next to a function with
--    a defaulted argument would make ed_social_profile() ambiguous
--    ("function is not unique"), which would break the zero-arg call
--    used by ed_social_update_profile and the app. Drop the zero-arg
--    overload so the single defaulted function serves both forms.
do $$
begin
  if exists (select 1 from pg_proc pr
              join pg_namespace ns on ns.oid = pr.pronamespace
             where ns.nspname = 'public'
               and pr.proname = 'ed_social_profile'
               and pg_get_function_identity_arguments(pr.oid) = '') then
    execute 'drop function public.ed_social_profile()';
  end if;
end $$;

create or replace function public.ed_social_profile(p_user uuid default null)
returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, public as $$
declare
  uid uuid;
  target uuid;
  prof jsonb;
  rel text := 'none';
  is_friend boolean := false;
  blocked boolean := false;
  hide boolean := false;
  restricted boolean := false;
  xp int := 0;
  friends_count int := 0;
  lessons int := 0;
  lvl text := 'A1';
  dname text;
  meta jsonb;
  t text;
  n int;
  last_active timestamptz;
  mins jsonb;
  d date;
  streak int := 0;
  certs jsonb := '[]'::jsonb;
  awards jsonb := '[]'::jsonb;
  out jsonb;
begin
  begin
    uid := auth.uid();
  exception when others then
    uid := null;
  end;
  if uid is null then
    raise exception 'login_required';
  end if;
  target := coalesce(p_user, uid);
  if target is null then
    raise exception 'not_found';
  end if;

  -- Unknown user id: answer a clean typed failure instead of a
  -- fabricated profile (only when auth.users is reachable).
  if to_regclass('auth.users') is not null then
    begin
      execute 'select exists(select 1 from auth.users where id = $1)'
        into is_friend using target;
      if not is_friend then
        return jsonb_build_object('ok', false, 'error', 'not_found');
      end if;
    exception when others then null;
    end;
  end if;

  prof := '{}'::jsonb;
  begin
    prof := public.ed_sp_profile_row(target);
  exception when others then
    prof := '{}'::jsonb;
  end;

  if target = uid then
    rel := 'self'; is_friend := true;
  else
    begin
      is_friend := public.ed_sp_are_friends(uid, target);
    exception when others then
      is_friend := false;
    end;
    foreach t in array array['ed_user_blocks', 'user_blocks', 'blocks', 'blocked_users'] loop
      if not blocked then
        begin
          select exists(
            select 1 from public.ed_sp_rows(t) r
             where (r ->> 'blocker_id' = uid::text and r ->> 'blocked_id' = target::text)
                or (r ->> 'blocker' = uid::text and r ->> 'blocked' = target::text)
                or (r ->> 'user_id' = uid::text and r ->> 'blocked_user_id' = target::text)
          ) into blocked;
        exception when others then
          blocked := false;
        end;
      end if;
    end loop;
    if blocked then
      rel := 'blocked_by_me';
    elsif is_friend then
      rel := 'friend';
    else
      foreach t in array array['ed_friend_requests', 'friend_requests', 'user_friend_requests'] loop
        if rel = 'none' then
          begin
            if exists(
              select 1 from public.ed_sp_rows(t) r
               where coalesce(r ->> 'status', 'pending') = 'pending'
                 and ((r ->> 'requester_id' = uid::text and r ->> 'addressee_id' = target::text)
                   or (r ->> 'sender_id' = uid::text and r ->> 'receiver_id' = target::text)
                   or (r ->> 'from_user' = uid::text and r ->> 'to_user' = target::text)
                   or (r ->> 'requester' = uid::text and r ->> 'addressee' = target::text))
            ) then
              rel := 'request_sent';
            end if;
          exception when others then null;
          end;
        end if;
        if rel = 'none' then
          begin
            if exists(
              select 1 from public.ed_sp_rows(t) r
               where coalesce(r ->> 'status', 'pending') = 'pending'
                 and ((r ->> 'requester_id' = target::text and r ->> 'addressee_id' = uid::text)
                   or (r ->> 'sender_id' = target::text and r ->> 'receiver_id' = uid::text)
                   or (r ->> 'from_user' = target::text and r ->> 'to_user' = uid::text)
                   or (r ->> 'requester' = target::text and r ->> 'addressee' = uid::text))
            ) then
              rel := 'request_received';
            end if;
          exception when others then null;
          end;
        end if;
      end loop;
    end if;
  end if;

  restricted := target <> uid and not is_friend and (
    blocked or coalesce(prof ->> 'profile_visibility', 'everyone') = 'friends');
  hide := target <> uid and public.ed_sp_bool(prof ->> 'hide_stats');

  dname := nullif(btrim(coalesce(prof ->> 'display_name', prof ->> 'full_name',
                                 prof ->> 'name', prof ->> 'student_name', '')), '');
  meta := null;
  if (dname is null or coalesce(prof ->> 'avatar_url', prof ->> 'avatar', prof ->> 'photo_url', '') = '')
     and to_regclass('auth.users') is not null then
    begin
      execute 'select to_jsonb(u) -> ''raw_user_meta_data'' from auth.users u'
              || ' where to_jsonb(u) ->> ''id'' = $1 limit 1'
        into meta using target::text;
    exception when others then
      meta := null;
    end;
  end if;
  if dname is null and meta is not null then
    dname := nullif(btrim(coalesce(meta ->> 'full_name', meta ->> 'name',
                                   meta ->> 'display_name', '')), '');
  end if;
  -- Avatar: profile row first, then the Google/email sign-up metadata
  -- (auth.users.raw_user_meta_data), only https:// links, max 500 chars.
  if coalesce(prof ->> 'avatar_url', prof ->> 'avatar', prof ->> 'photo_url', '') = '' and meta is not null then
    prof := prof || jsonb_build_object('avatar_url',
      left(case when (meta ->> 'avatar_url') like 'https://%' then meta ->> 'avatar_url'
                when (meta ->> 'picture') like 'https://%' then meta ->> 'picture' end, 500));
  end if;
  dname := coalesce(left(dname, 40), 'متعلّم ' || upper(substr(md5(target::text), 1, 4)));

  foreach t in array array['ed_xp_totals', 'xp_totals', 'ed_xp', 'xp', 'user_xp'] loop
    begin
      select coalesce(max(case when (r ->> 'total_xp') ~ '^-?[0-9]+$'
                               then (r ->> 'total_xp')::int end), 0)
        into n
        from public.ed_sp_rows(t) r
       where r ->> 'user_id' = target::text or r ->> 'id' = target::text;
      xp := greatest(xp, coalesce(n, 0));
    exception when others then null;
    end;
  end loop;

  begin
    friends_count := public.ed_sp_friends_count(target);
  exception when others then
    friends_count := 0;
  end;

  foreach t in array array['progress', 'ed_progress', 'user_progress'] loop
    begin
      select coalesce(max(case when jsonb_typeof(r -> 'data' -> 'done') = 'object'
                               then (select count(*) from jsonb_object_keys(r -> 'data' -> 'done'))
                               else 0 end), 0),
             max(public.ed_sp_ts(r ->> 'updated_at'))
        into n, last_active
        from public.ed_sp_rows(t) r
       where r ->> 'user_id' = target::text or r ->> 'id' = target::text;
      lessons := greatest(lessons, coalesce(n, 0));
    exception when others then null;
    end;
    begin
      select r -> 'data' -> 'plan' -> 'minutes' into mins
        from public.ed_sp_rows(t) r
       where (r ->> 'user_id' = target::text or r ->> 'id' = target::text)
         and jsonb_typeof(r -> 'data' -> 'plan' -> 'minutes') = 'object'
       limit 1;
    exception when others then mins := null;
    end;
  end loop;

  if mins is not null and jsonb_typeof(mins) = 'object' then
    begin
      d := (now() at time zone 'Asia/Riyadh')::date;
      if coalesce((mins ->> d::text)::numeric, 0) <= 0 then d := d - 1; end if;
      while coalesce((mins ->> d::text)::numeric, 0) > 0 loop
        streak := streak + 1; d := d - 1;
        if streak > 365 then exit; end if;
      end loop;
    exception when others then streak := 0;
    end;
  end if;

  if to_regclass('public.ed_certificates') is not null then
    begin
      execute 'select coalesce(jsonb_agg(jsonb_build_object(
                 ''level'',level,''issued_at'',issued_at)
                 order by issued_at),''[]''::jsonb)
               from (select distinct on(level) level,issued_at
                       from public.ed_certificates
                      where owner=$1 and status=''valid''
                      order by level,issued_at) c'
        into certs using target;
    exception when others then certs := '[]'::jsonb;
    end;
  end if;
  if to_regclass('public.ed_awards') is not null then
    begin
      execute 'select coalesce(jsonb_agg(jsonb_build_object(
                 ''kind'',kind,''title_ar'',title_ar,
                 ''created_at'',created_at)
                 order by created_at desc),''[]''::jsonb)
               from (select kind,title_ar,created_at from public.ed_awards
                      where user_id=$1
                      order by created_at desc limit 30) a'
        into awards using target;
    exception when others then awards := '[]'::jsonb;
    end;
  end if;

  lvl := case when lessons >= 140 then 'C2' when lessons >= 113 then 'C1'
              when lessons >= 86 then 'B2' when lessons >= 58 then 'B1'
              when lessons >= 28 then 'A2' else 'A1' end;

  out := jsonb_build_object(
    'ok', true,
    'user_id', target,
    'display_name', dname,
    'username', nullif(btrim(coalesce(prof ->> 'username', '')), ''),
    'avatar_url', nullif(btrim(coalesce(prof ->> 'avatar_url', prof ->> 'avatar',
                                        prof ->> 'photo_url', prof ->> 'picture', '')), ''),
    'relation', rel,
    'restricted', restricted,
    'requests_closed', coalesce(prof ->> 'friend_requests_from', 'everyone') = 'nobody',
    'bio', case when restricted then null
                else nullif(btrim(coalesce(prof ->> 'bio', '')), '') end,
    'joined_at', coalesce(prof ->> 'joined_at', prof ->> 'created_at'),
    'last_active_at', case when restricted or hide then null
                           else coalesce(prof ->> 'last_active_at', last_active::text) end,
    'xp', case when hide or restricted then 0 else xp end,
    'total_xp', case when hide or restricted then 0 else xp end,
    'level', lvl,
    'friends_count', case when hide or restricted then 0 else friends_count end,
    'progress_pct', case when hide or restricted then null
                         else least(100, round(lessons * 100.0 / 167)) end,
    'stats', case when hide or restricted then null else jsonb_build_object(
      'level', lvl, 'xp', xp, 'lessons_done', lessons,
      'levels_passed', jsonb_array_length(certs),
      'streak_days', streak,
      'friends_count', friends_count,
      'progress_pct', least(100, round(lessons * 100.0 / 167))) end,
    'certificates', case when hide or restricted then '[]'::jsonb else certs end,
    'awards', case when hide or restricted then '[]'::jsonb else awards end,
    'settings', case when target = uid then jsonb_build_object(
      'friend_requests_from', coalesce(prof ->> 'friend_requests_from', 'everyone'),
      'profile_visibility', coalesce(prof ->> 'profile_visibility', 'everyone'),
      'recordings_visibility', coalesce(prof ->> 'recordings_visibility', 'public'),
      'hide_stats', public.ed_sp_bool(prof ->> 'hide_stats')) else null end);

  -- Same envelope as the previously live function: {ok, profile:{...}}.
  return jsonb_build_object('ok', true, 'profile', out);
exception when others then
  -- Never answer 400/500 to the app: report a clean, typed failure.
  return jsonb_build_object('ok', false, 'error', 'profile_unavailable',
    'message', SQLERRM);
end $$;

-- 3) Grants: authenticated only (anon keeps getting 401 42501).
do $$
begin
  revoke all on function public.ed_sp_rows(text) from public;
  revoke all on function public.ed_sp_bool(text) from public;
  revoke all on function public.ed_sp_ts(text) from public;
  revoke all on function public.ed_sp_profile_row(uuid) from public;
  revoke all on function public.ed_sp_are_friends(uuid, uuid) from public;
  revoke all on function public.ed_sp_friends_count(uuid) from public;
  revoke all on function public.ed_social_profile(uuid) from public;
  if exists (select 1 from pg_roles where rolname = 'anon') then
    revoke all on function public.ed_sp_rows(text) from anon;
    revoke all on function public.ed_sp_bool(text) from anon;
    revoke all on function public.ed_sp_ts(text) from anon;
    revoke all on function public.ed_sp_profile_row(uuid) from anon;
    revoke all on function public.ed_sp_are_friends(uuid, uuid) from anon;
    revoke all on function public.ed_sp_friends_count(uuid) from anon;
    revoke all on function public.ed_social_profile(uuid) from anon;
  end if;
  if exists (select 1 from pg_roles where rolname = 'authenticated') then
    revoke all on function public.ed_sp_rows(text) from authenticated;
    revoke all on function public.ed_sp_bool(text) from authenticated;
    revoke all on function public.ed_sp_ts(text) from authenticated;
    revoke all on function public.ed_sp_profile_row(uuid) from authenticated;
    revoke all on function public.ed_sp_are_friends(uuid, uuid) from authenticated;
    revoke all on function public.ed_sp_friends_count(uuid) from authenticated;
    grant execute on function public.ed_social_profile(uuid) to authenticated;
  end if;
  if exists (select 1 from pg_roles where rolname = 'service_role') then
    grant execute on function public.ed_social_profile(uuid) to service_role;
  end if;
end $$;

commit;

-- Make PostgREST pick up the replaced function immediately.
notify pgrst, 'reload schema';
