-- Leaderboard redesign (2026-12-29): rows carry user_id + avatar_url so a
-- tap opens the real student profile / add-friend. No email/phone exposed.
-- Additive only: same ranking, weekly season (Mon, Asia/Riyadh), XP totals.
--
-- Drift-proof (2026-12-29, third revision): live runs failed first with
-- "column p.student_name does not exist" and then "column p.full_name
-- does not exist" (in get_leaderboard). The live profiles/ed_profiles
-- schema does not match any single assumed column set, so EVERY read
-- from profiles/ed_profiles below -- including matching the user row
-- itself -- goes through to_jsonb(row) ->> 'key'. No column of those
-- two tables is ever referenced directly, so a missing/renamed column
-- can never break the leaderboard again. Display name tries, in order:
-- display_name, full_name, name, student_name, username (ed_profiles
-- first, then profiles), then auth metadata, then a neutral fallback.
-- Avatar tries avatar_url, avatar, photo_url, picture.
begin;

create or replace function public.ed_display_name(p_user uuid)
returns text language plpgsql stable security definer set search_path = public as $$
declare n text; j jsonb;
begin
  begin
    select to_jsonb(ep) into j from public.ed_profiles ep
     where to_jsonb(ep) ->> 'user_id' = p_user::text
        or to_jsonb(ep) ->> 'id' = p_user::text
     limit 1;
    n := nullif(btrim(coalesce(j ->> 'display_name', j ->> 'full_name',
                               j ->> 'name', j ->> 'student_name', '')), '');
  exception when others then n := null;
  end;
  if n is not null then return left(n, 40); end if;
  begin
    select to_jsonb(p) into j from public.profiles p
     where to_jsonb(p) ->> 'user_id' = p_user::text
        or to_jsonb(p) ->> 'id' = p_user::text
     limit 1;
    n := nullif(btrim(coalesce(j ->> 'display_name', j ->> 'full_name',
                               j ->> 'name', j ->> 'student_name', '')), '');
  exception when others then n := null;
  end;
  if n is not null then return left(n, 40); end if;
  begin
    select nullif(btrim(coalesce(
             to_jsonb(u) -> 'raw_user_meta_data' ->> 'full_name',
             to_jsonb(u) -> 'raw_user_meta_data' ->> 'name',
             to_jsonb(u) -> 'raw_user_meta_data' ->> 'display_name', '')), '')
      into n from auth.users u
     where to_jsonb(u) ->> 'id' = p_user::text
     limit 1;
  exception when others then n := null;
  end;
  if n is not null then return left(n, 40); end if;
  begin
    select nullif(btrim(to_jsonb(ep) ->> 'username'), '') into n
      from public.ed_profiles ep
     where to_jsonb(ep) ->> 'user_id' = p_user::text
        or to_jsonb(ep) ->> 'id' = p_user::text
     limit 1;
  exception when others then n := null;
  end;
  if n is not null then return left(n, 40); end if;
  return 'متعلّم ' || upper(substr(md5(p_user::text), 1, 4));
end $$;
revoke all on function public.ed_display_name(uuid) from public, anon;

create or replace function public.ed_avatar_url(p_user uuid)
returns text language plpgsql stable security definer set search_path = public as $$
declare n text; j jsonb;
begin
  begin
    select to_jsonb(ep) into j from public.ed_profiles ep
     where to_jsonb(ep) ->> 'user_id' = p_user::text
        or to_jsonb(ep) ->> 'id' = p_user::text
     limit 1;
    n := nullif(btrim(coalesce(j ->> 'avatar_url', j ->> 'avatar',
                               j ->> 'photo_url', j ->> 'picture', '')), '');
  exception when others then n := null;
  end;
  if n is not null then return n; end if;
  begin
    select to_jsonb(p) into j from public.profiles p
     where to_jsonb(p) ->> 'user_id' = p_user::text
        or to_jsonb(p) ->> 'id' = p_user::text
     limit 1;
    n := nullif(btrim(coalesce(j ->> 'avatar_url', j ->> 'avatar',
                               j ->> 'photo_url', j ->> 'picture', '')), '');
  exception when others then n := null;
  end;
  return n;
end $$;
revoke all on function public.ed_avatar_url(uuid) from public, anon;

create or replace function public.ed_leaderboard_global(p_limit int default 50)
returns jsonb language plpgsql security definer set search_path = public as $$
declare uid uuid := auth.uid(); lim int := least(100, greatest(1, coalesce(p_limit, 50)));
  s public.ed_league_seasons; rows jsonb; me jsonb; total_players int;
begin
  if uid is null then
    return jsonb_build_object('ok', false, 'reason', 'auth_required');
  end if;
  perform public.ed_finalize_due();
  s := public.ed_ensure_season();
  select count(*) into total_players from public.ed_xp_totals where total_xp > 0;
  with ranked as (
    select t.user_id, t.total_xp,
           coalesce(m.weekly_xp, 0) as weekly_xp,
           coalesce(st.tier, 0) as tier,
           row_number() over (order by t.total_xp desc, t.updated_at, t.user_id) as rnk
      from public.ed_xp_totals t
      left join public.ed_league_members m
        on m.user_id = t.user_id and m.season_id = s.id
      left join public.ed_league_standing st on st.user_id = t.user_id
     where t.total_xp > 0)
  select coalesce(jsonb_agg(jsonb_build_object(
           'rank', rnk, 'user_id', user_id, 'display_name', public.ed_display_name(user_id),
           'avatar_url', public.ed_avatar_url(user_id),
           'total_xp', total_xp, 'weekly_xp', weekly_xp, 'tier', tier,
           'tier_name_ar', public.ed_tier_name(tier, 'ar'),
           'is_me', user_id = uid) order by rnk), '[]'::jsonb)
    into rows from ranked where rnk <= lim;
  with ranked as (
    select t.user_id, t.total_xp,
           row_number() over (order by t.total_xp desc, t.updated_at, t.user_id) as rnk
      from public.ed_xp_totals t where t.total_xp > 0)
  select jsonb_build_object('rank', rnk, 'total_xp', total_xp,
           'display_name', public.ed_display_name(user_id))
    into me from ranked where user_id = uid;
  return jsonb_build_object('ok', true, 'rows', rows, 'me', me,
    'total_players', total_players, 'week_start', s.week_start);
end $$;

create or replace function public.ed_leaderboard_weekly(p_limit int default 50)
returns jsonb language plpgsql security definer set search_path = public as $$
declare uid uuid := auth.uid(); lim int := least(100, greatest(1, coalesce(p_limit, 50)));
  s public.ed_league_seasons; rows jsonb; me jsonb; total_players int;
begin
  if uid is null then
    return jsonb_build_object('ok', false, 'reason', 'auth_required');
  end if;
  perform public.ed_finalize_due();
  s := public.ed_ensure_season();
  select count(*) into total_players from public.ed_league_members
   where season_id = s.id and weekly_xp > 0;
  with ranked as (
    select m.user_id, m.weekly_xp, m.tier,
           row_number() over (order by m.weekly_xp desc, m.joined_at, m.user_id) as rnk
      from public.ed_league_members m
     where m.season_id = s.id and m.weekly_xp > 0)
  select coalesce(jsonb_agg(jsonb_build_object(
           'rank', rnk, 'user_id', user_id, 'display_name', public.ed_display_name(user_id),
           'avatar_url', public.ed_avatar_url(user_id),
           'weekly_xp', weekly_xp, 'tier', tier,
           'tier_name_ar', public.ed_tier_name(tier, 'ar'),
           'is_me', user_id = uid) order by rnk), '[]'::jsonb)
    into rows from ranked where rnk <= lim;
  with ranked as (
    select m.user_id, m.weekly_xp, m.tier,
           row_number() over (order by m.weekly_xp desc, m.joined_at, m.user_id) as rnk
      from public.ed_league_members m
     where m.season_id = s.id and m.weekly_xp > 0)
  select jsonb_build_object('rank', rnk, 'weekly_xp', weekly_xp, 'tier', tier)
    into me from ranked where user_id = uid;
  return jsonb_build_object('ok', true, 'rows', rows, 'me', me,
    'total_players', total_players,
    'week_start', s.week_start, 'week_end', s.week_end);
end $$;

-- My league group (joins the current week on first call).
create or replace function public.ed_my_league()
returns jsonb language plpgsql security definer set search_path = public as $$
declare uid uuid := auth.uid(); s public.ed_league_seasons;
  m public.ed_league_members; rows jsonb; my_rank int; group_size int;
  awards jsonb; tot int;
begin
  if uid is null then
    return jsonb_build_object('ok', false, 'reason', 'auth_required');
  end if;
  perform public.ed_finalize_due();
  s := public.ed_ensure_season();
  m := public.ed_join_league(uid, s.id);
  with ranked as (
    select mm.user_id, mm.weekly_xp,
           row_number() over (order by mm.weekly_xp desc, mm.joined_at, mm.user_id) as rnk,
           count(*) over () as n
      from public.ed_league_members mm where mm.group_id = m.group_id)
  select coalesce(jsonb_agg(jsonb_build_object(
           'rank', rnk, 'user_id', user_id, 'display_name', public.ed_display_name(user_id),
           'avatar_url', public.ed_avatar_url(user_id),
           'weekly_xp', weekly_xp, 'is_me', user_id = uid,
           'zone', case when rnk <= 10 then 'promotion'
                        when n >= 16 and rnk > n - 5 then 'relegation'
                        else 'safe' end) order by rnk), '[]'::jsonb),
         max(case when user_id = uid then rnk end), max(n)
    into rows, my_rank, group_size from ranked;
  select coalesce(jsonb_agg(jsonb_build_object(
           'kind', kind, 'title_ar', title_ar, 'title_en', title_en,
           'tier', tier, 'rank', rank, 'gems', gems,
           'created_at', created_at) order by created_at desc), '[]'::jsonb)
    into awards
    from (select * from public.ed_awards where user_id = uid
           order by created_at desc limit 20) a;
  select coalesce(total_xp, 0) into tot from public.ed_xp_totals
   where user_id = uid;
  return jsonb_build_object('ok', true,
    'season', jsonb_build_object('week_start', s.week_start,
      'week_end', s.week_end,
      'ends_at', ((s.week_end + 1)::timestamp at time zone 'Asia/Riyadh')),
    'tier', m.tier,
    'tier_name_ar', public.ed_tier_name(m.tier, 'ar'),
    'tier_name_en', public.ed_tier_name(m.tier, 'en'),
    'group_size', coalesce(group_size, 1), 'group_capacity', 30,
    'promotion_zone', 10, 'relegation_zone', 5,
    'my_rank', my_rank, 'my_weekly_xp', m.weekly_xp,
    'my_total_xp', coalesce(tot, 0),
    'rows', rows, 'awards', awards);
end $$;

-- The live get_leaderboard() is broken (it reads p.full_name, which the
-- live profiles table does not have). Replace the zero-argument version,
-- if present, with a wrapper over the drift-proof global leaderboard.
do $$
begin
  if exists (select 1 from pg_proc pr
              join pg_namespace ns on ns.oid = pr.pronamespace
             where ns.nspname = 'public' and pr.proname = 'get_leaderboard'
               and pr.pronargs = 0) then
    execute 'drop function public.get_leaderboard()';
  end if;
end $$;
create or replace function public.get_leaderboard()
returns jsonb language sql security definer set search_path = public as $$
  select public.ed_leaderboard_global(50);
$$;
revoke all on function public.get_leaderboard() from public, anon;
grant execute on function public.get_leaderboard() to authenticated;

revoke all on function public.ed_leaderboard_global(int) from public, anon;
revoke all on function public.ed_leaderboard_weekly(int) from public, anon;
revoke all on function public.ed_my_league() from public, anon;
grant execute on function public.ed_leaderboard_global(int) to authenticated;
grant execute on function public.ed_leaderboard_weekly(int) to authenticated;
grant execute on function public.ed_my_league() to authenticated;
commit;
