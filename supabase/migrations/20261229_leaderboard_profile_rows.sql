-- Leaderboard redesign (2026-12-29): rows carry user_id + avatar_url so a
-- tap opens the real student profile / add-friend. No email/phone exposed.
-- Additive only: same ranking, weekly season (Mon, Asia/Riyadh), XP totals.
-- Fix (2026-12-29): live run failed with "column p.student_name does not
-- exist" -- the live ed_display_name referenced a student_name column that
-- the live profiles table does not have. Redefine it here against the real
-- live columns (ed_profiles.display_name, then profiles.display_name, then
-- auth metadata), reading via to_jsonb so a missing/renamed column can
-- never break the leaderboard again. Avatar is read the same drift-proof way.
begin;
create or replace function public.ed_display_name(p_user uuid)
returns text language plpgsql stable security definer set search_path = public as $$
declare n text;
begin
  begin
    select nullif(btrim(to_jsonb(ep) ->> 'display_name'), '') into n
      from public.ed_profiles ep where ep.user_id = p_user;
  exception when others then n := null;
  end;
  if n is not null then return left(n, 40); end if;
  begin
    select nullif(btrim(to_jsonb(p) ->> 'display_name'), '') into n
      from public.profiles p where p.user_id = p_user;
  exception when others then n := null;
  end;
  if n is not null then return left(n, 40); end if;
  begin
    select nullif(btrim(coalesce(raw_user_meta_data ->> 'full_name',
                                 raw_user_meta_data ->> 'name', '')), '')
      into n from auth.users where id = p_user;
  exception when others then n := null;
  end;
  if n is not null then return left(n, 40); end if;
  return 'متعلّم ' || upper(substr(md5(p_user::text), 1, 4));
end $$;
revoke all on function public.ed_display_name(uuid) from public, anon;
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
           'avatar_url', (select to_jsonb(ep) ->> 'avatar_url' from public.ed_profiles ep where ep.user_id = ranked.user_id),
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
           'avatar_url', (select to_jsonb(ep) ->> 'avatar_url' from public.ed_profiles ep where ep.user_id = ranked.user_id),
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
           'avatar_url', (select to_jsonb(ep) ->> 'avatar_url' from public.ed_profiles ep where ep.user_id = ranked.user_id),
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


revoke all on function public.ed_leaderboard_global(int) from public, anon;
revoke all on function public.ed_leaderboard_weekly(int) from public, anon;
revoke all on function public.ed_my_league() from public, anon;
grant execute on function public.ed_leaderboard_global(int) to authenticated;
grant execute on function public.ed_leaderboard_weekly(int) to authenticated;
grant execute on function public.ed_my_league() to authenticated;
commit;
