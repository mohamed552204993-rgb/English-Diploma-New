-- Student profile opening fix (2026-12-29 evening).
--
-- Live probe (project seerwlfzfbiunhghynch, publishable key):
--   * ed_social_profile(p_user)          -> 404 PGRST202 (does not exist)
--   * ed_social_card(p_user)             -> exists, authenticated only
--   * ed_social_card(p_me, p_uid)        -> exists, but it is the
--     internal helper whose EXECUTE the repo migrations revoke from
--     authenticated, so the app calling it gets 401 42501 and every
--     profile open failed with the generic toast while the friend
--     request (ed_friend_request_send(p_user_id)) worked.
--
-- The client now calls ed_social_card(p_user) first. This migration
-- additionally (re)creates the canonical ed_social_profile(p_user)
-- the UI originally expected, in a schema-drift-proof way: every
-- table read goes through to_jsonb(row) after a to_regclass check,
-- so a missing table/column degrades to "no data for that piece"
-- instead of breaking profile opening. Read-only: no writes, no
-- calls to live helper functions. No email/phone is ever returned.
-- Privacy: profile_visibility='friends' restricts non-friends,
-- hide_stats hides stats, blocks restrict. Idempotent.
begin;

create or replace function public.ed_sp_rows(p_table text)
returns setof jsonb
language plpgsql stable security definer set search_path = pg_catalog, public as $$
begin
  if p_table not in ('ed_profiles', 'profiles', 'ed_xp_totals',
                     'ed_friendships', 'ed_friend_requests',
                     'ed_user_blocks', 'progress') then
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
revoke all on function public.ed_sp_rows(text) from public, anon, authenticated;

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
revoke all on function public.ed_sp_profile_row(uuid) from public, anon, authenticated;

create or replace function public.ed_social_profile(p_user uuid default null)
returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, public as $$
declare
  uid uuid := auth.uid();
  target uuid := coalesce(p_user, auth.uid());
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
begin
  if uid is null then
    raise exception 'login_required';
  end if;
  if target is null then
    raise exception 'not_found';
  end if;

  prof := public.ed_sp_profile_row(target);

  -- relation, tolerant to column-name drift
  if target = uid then
    rel := 'self'; is_friend := true;
  else
    select exists(
      select 1 from public.ed_sp_rows('ed_friendships') r
       where (r ->> 'user_low' = uid::text and r ->> 'user_high' = target::text)
          or (r ->> 'user_low' = target::text and r ->> 'user_high' = uid::text)
          or (r ->> 'user_id' = uid::text and r ->> 'friend_id' = target::text)
          or (r ->> 'user_id' = target::text and r ->> 'friend_id' = uid::text)
    ) into is_friend;
    select exists(
      select 1 from public.ed_sp_rows('ed_user_blocks') r
       where (r ->> 'blocker_id' = uid::text and r ->> 'blocked_id' = target::text)
          or (r ->> 'blocker' = uid::text and r ->> 'blocked' = target::text)
    ) into blocked;
    if blocked then
      rel := 'blocked_by_me';
    elsif is_friend then
      rel := 'friend';
    elsif exists(
      select 1 from public.ed_sp_rows('ed_friend_requests') r
       where coalesce(r ->> 'status', 'pending') = 'pending'
         and ((r ->> 'requester_id' = uid::text and r ->> 'addressee_id' = target::text)
           or (r ->> 'sender_id' = uid::text and r ->> 'receiver_id' = target::text)
           or (r ->> 'from_user' = uid::text and r ->> 'to_user' = target::text))
    ) then
      rel := 'request_sent';
    elsif exists(
      select 1 from public.ed_sp_rows('ed_friend_requests') r
       where coalesce(r ->> 'status', 'pending') = 'pending'
         and ((r ->> 'requester_id' = target::text and r ->> 'addressee_id' = uid::text)
           or (r ->> 'sender_id' = target::text and r ->> 'receiver_id' = uid::text)
           or (r ->> 'from_user' = target::text and r ->> 'to_user' = uid::text))
    ) then
      rel := 'request_received';
    end if;
  end if;

  restricted := target <> uid and not is_friend and (
    blocked or coalesce(prof ->> 'profile_visibility', 'everyone') = 'friends');
  hide := target <> uid and coalesce((prof ->> 'hide_stats')::boolean, false);

  dname := nullif(btrim(coalesce(prof ->> 'display_name', prof ->> 'full_name',
                                 prof ->> 'name', prof ->> 'student_name', '')), '');
  if dname is null and to_regclass('auth.users') is not null then
    begin
      execute 'select raw_user_meta_data from auth.users where id = $1'
        into meta using target;
      dname := nullif(btrim(coalesce(meta ->> 'full_name', meta ->> 'name',
                                     meta ->> 'display_name', '')), '');
    exception when others then
      dname := null;
    end;
  end if;
  dname := coalesce(left(dname, 40), 'متعلّم ' || upper(substr(md5(target::text), 1, 4)));

  select coalesce(max(case when (r ->> 'total_xp') ~ '^-?[0-9]+$'
                           then (r ->> 'total_xp')::int end), 0)
    into xp
    from public.ed_sp_rows('ed_xp_totals') r
   where r ->> 'user_id' = target::text;
  xp := greatest(0, coalesce(xp, 0));

  select count(*) into friends_count
    from public.ed_sp_rows('ed_friendships') r
   where r ->> 'user_low' = target::text or r ->> 'user_high' = target::text
      or r ->> 'user_id' = target::text or r ->> 'friend_id' = target::text;

  select coalesce(max(case when jsonb_typeof(r -> 'data' -> 'done') = 'object'
                           then (select count(*) from jsonb_object_keys(r -> 'data' -> 'done'))
                           else 0 end), 0)
    into lessons
    from public.ed_sp_rows('progress') r
   where r ->> 'user_id' = target::text;
  lessons := coalesce(lessons, 0);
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
      'hide_stats', coalesce((prof ->> 'hide_stats')::boolean, false)) else null end);
end $$;
revoke all on function public.ed_social_profile(uuid) from public, anon;
grant execute on function public.ed_social_profile(uuid) to authenticated;
commit;
