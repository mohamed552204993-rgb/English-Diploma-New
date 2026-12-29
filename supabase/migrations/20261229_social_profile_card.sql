-- Student profile opening fix (2026-12-29 evening).
--
-- Second, fully table-agnostic revision.
--
-- The first revision failed live with:
--   relation "public.friendships" does not exist
-- That name is not referenced by the first revision at all (it read
-- ed_friendships dynamically), so the failing text was a stale copy
-- left in the SQL Editor. Regardless, this revision assumes NOTHING:
-- no table, no column, no helper function, no role is required.
--
-- Every read goes through ed_sp_rows(): the table name is checked
-- against a whitelist, existence is checked with to_regclass, and
-- rows are read dynamically as to_jsonb(row) ->> 'key'. A missing
-- table (friendships, ed_friendships, profiles, progress, ...)
-- simply contributes no rows. Both naming variants are probed, so
-- whichever the live schema actually has is the one that is used.
-- Read-only: no writes, no calls to live helper functions.
-- No email/phone is ever returned. Privacy: profile_visibility=
-- 'friends' restricts non-friends, hide_stats hides stats, blocks
-- restrict. Idempotent: safe to run twice.
begin;

-- If an older ed_social_profile(uuid) exists with a different return
-- type, CREATE OR REPLACE would fail; drop only that exact overload.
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

create or replace function public.ed_sp_rows(p_table text)
returns setof jsonb
language plpgsql stable security definer set search_path = pg_catalog, public as $$
begin
  if p_table not in ('ed_profiles', 'profiles',
                     'ed_xp_totals', 'xp_totals',
                     'ed_friendships', 'friendships',
                     'ed_friend_requests', 'friend_requests',
                     'ed_user_blocks', 'user_blocks', 'blocks',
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

-- True when a friendship row in either naming variant links a and b.
create or replace function public.ed_sp_are_friends(p_a uuid, p_b uuid)
returns boolean
language plpgsql stable security definer set search_path = pg_catalog, public as $$
declare t text; found boolean;
begin
  foreach t in array array['ed_friendships', 'friendships'] loop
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
  foreach t in array array['ed_friendships', 'friendships'] loop
    select count(*) into n from public.ed_sp_rows(t) r
     where r ->> 'user_low' = p_user::text or r ->> 'user_high' = p_user::text
        or r ->> 'user_id' = p_user::text or r ->> 'friend_id' = p_user::text
        or r ->> 'user_a' = p_user::text or r ->> 'user_b' = p_user::text;
    best := greatest(best, coalesce(n, 0));
  end loop;
  return best;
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
begin
  begin
    uid := auth.uid();
  exception when others then
    uid := null;
  end;
  target := coalesce(p_user, uid);
  if uid is null then
    raise exception 'login_required';
  end if;
  if target is null then
    raise exception 'not_found';
  end if;

  prof := public.ed_sp_profile_row(target);

  if target = uid then
    rel := 'self'; is_friend := true;
  else
    is_friend := public.ed_sp_are_friends(uid, target);

    foreach t in array array['ed_user_blocks', 'user_blocks', 'blocks'] loop
      if not blocked then
        select exists(
          select 1 from public.ed_sp_rows(t) r
           where (r ->> 'blocker_id' = uid::text and r ->> 'blocked_id' = target::text)
              or (r ->> 'blocker' = uid::text and r ->> 'blocked' = target::text)
              or (r ->> 'user_id' = uid::text and r ->> 'blocked_user_id' = target::text)
        ) into blocked;
      end if;
    end loop;

    if blocked then
      rel := 'blocked_by_me';
    elsif is_friend then
      rel := 'friend';
    else
      foreach t in array array['ed_friend_requests', 'friend_requests'] loop
        if rel = 'none' and exists(
          select 1 from public.ed_sp_rows(t) r
           where coalesce(r ->> 'status', 'pending') = 'pending'
             and ((r ->> 'requester_id' = uid::text and r ->> 'addressee_id' = target::text)
               or (r ->> 'sender_id' = uid::text and r ->> 'receiver_id' = target::text)
               or (r ->> 'from_user' = uid::text and r ->> 'to_user' = target::text)
               or (r ->> 'requester' = uid::text and r ->> 'addressee' = target::text))
        ) then
          rel := 'request_sent';
        end if;
        if rel = 'none' and exists(
          select 1 from public.ed_sp_rows(t) r
           where coalesce(r ->> 'status', 'pending') = 'pending'
             and ((r ->> 'requester_id' = target::text and r ->> 'addressee_id' = uid::text)
               or (r ->> 'sender_id' = target::text and r ->> 'receiver_id' = uid::text)
               or (r ->> 'from_user' = target::text and r ->> 'to_user' = uid::text)
               or (r ->> 'requester' = target::text and r ->> 'addressee' = uid::text))
        ) then
          rel := 'request_received';
        end if;
      end loop;
    end if;
  end if;

  restricted := target <> uid and not is_friend and (
    blocked or coalesce(prof ->> 'profile_visibility', 'everyone') = 'friends');
  hide := target <> uid and public.ed_sp_bool(prof ->> 'hide_stats');

  dname := nullif(btrim(coalesce(prof ->> 'display_name', prof ->> 'full_name',
                                 prof ->> 'name', prof ->> 'student_name', '')), '');
  if dname is null and to_regclass('auth.users') is not null then
    begin
      execute 'select to_jsonb(u) -> ''raw_user_meta_data'' from auth.users u'
              || ' where to_jsonb(u) ->> ''id'' = $1 limit 1'
        into meta using target::text;
      dname := nullif(btrim(coalesce(meta ->> 'full_name', meta ->> 'name',
                                     meta ->> 'display_name', '')), '');
    exception when others then
      dname := null;
    end;
  end if;
  dname := coalesce(left(dname, 40), 'متعلّم ' || upper(substr(md5(target::text), 1, 4)));

  foreach t in array array['ed_xp_totals', 'xp_totals'] loop
    select coalesce(max(case when (r ->> 'total_xp') ~ '^-?[0-9]+$'
                             then (r ->> 'total_xp')::int end), 0)
      into n
      from public.ed_sp_rows(t) r
     where r ->> 'user_id' = target::text or r ->> 'id' = target::text;
    xp := greatest(xp, coalesce(n, 0));
  end loop;

  friends_count := public.ed_sp_friends_count(target);

  foreach t in array array['progress', 'ed_progress', 'user_progress'] loop
    select coalesce(max(case when jsonb_typeof(r -> 'data' -> 'done') = 'object'
                             then (select count(*) from jsonb_object_keys(r -> 'data' -> 'done'))
                             else 0 end), 0)
      into n
      from public.ed_sp_rows(t) r
     where r ->> 'user_id' = target::text or r ->> 'id' = target::text;
    lessons := greatest(lessons, coalesce(n, 0));
  end loop;

  lvl := case when lessons >= 140 then 'C2' when lessons >= 113 then 'C1'
              when lessons >= 86 then 'B2' when lessons >= 58 then 'B1'
              when lessons >= 28 then 'A2' else 'A1' end;

  return jsonb_build_object(
    'ok', true,
    'user_id', target,
    'display_name', dname,
    'username', nullif(btrim(coalesce(prof ->> 'username', '')), ''),
    'avatar_url', nullif(btrim(coalesce(prof ->> 'avatar_url', prof ->> 'avatar',
                                        prof ->> 'photo_url', prof ->> 'picture', '')), ''),
    'relation', rel,
    'restricted', restricted,
    'bio', case when restricted then null
                else nullif(btrim(coalesce(prof ->> 'bio', '')), '') end,
    'joined_at', coalesce(prof ->> 'joined_at', prof ->> 'created_at'),
    'xp', case when hide or restricted then 0 else xp end,
    'total_xp', case when hide or restricted then 0 else xp end,
    'level', lvl,
    'friends_count', case when hide or restricted then 0 else friends_count end,
    'progress_pct', case when hide or restricted then null
                         else least(100, round(lessons * 100.0 / 167)) end,
    'stats', case when hide or restricted then null else jsonb_build_object(
      'level', lvl, 'xp', xp, 'friends_count', friends_count,
      'progress_pct', least(100, round(lessons * 100.0 / 167))) end,
    'certificates', '[]'::jsonb,
    'awards', '[]'::jsonb,
    'settings', case when target = uid then jsonb_build_object(
      'friend_requests_from', coalesce(prof ->> 'friend_requests_from', 'everyone'),
      'profile_visibility', coalesce(prof ->> 'profile_visibility', 'everyone'),
      'recordings_visibility', coalesce(prof ->> 'recordings_visibility', 'public'),
      'hide_stats', public.ed_sp_bool(prof ->> 'hide_stats')) else null end);
end $$;

-- Grants only to roles that actually exist (Supabase has both;
-- a bare Postgres may not, and that must not fail the migration).
do $$
begin
  revoke all on function public.ed_sp_rows(text) from public;
  revoke all on function public.ed_sp_bool(text) from public;
  revoke all on function public.ed_sp_profile_row(uuid) from public;
  revoke all on function public.ed_sp_are_friends(uuid, uuid) from public;
  revoke all on function public.ed_sp_friends_count(uuid) from public;
  revoke all on function public.ed_social_profile(uuid) from public;
  if exists (select 1 from pg_roles where rolname = 'anon') then
    revoke all on function public.ed_sp_rows(text) from anon;
    revoke all on function public.ed_sp_bool(text) from anon;
    revoke all on function public.ed_sp_profile_row(uuid) from anon;
    revoke all on function public.ed_sp_are_friends(uuid, uuid) from anon;
    revoke all on function public.ed_sp_friends_count(uuid) from anon;
    revoke all on function public.ed_social_profile(uuid) from anon;
  end if;
  if exists (select 1 from pg_roles where rolname = 'authenticated') then
    revoke all on function public.ed_sp_rows(text) from authenticated;
    revoke all on function public.ed_sp_bool(text) from authenticated;
    revoke all on function public.ed_sp_profile_row(uuid) from authenticated;
    revoke all on function public.ed_sp_are_friends(uuid, uuid) from authenticated;
    revoke all on function public.ed_sp_friends_count(uuid) from authenticated;
    grant execute on function public.ed_social_profile(uuid) to authenticated;
  end if;
end $$;

commit;
