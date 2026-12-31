-- Phase 2 (performance): typed leaderboard functions.
-- Before: every leaderboard call serialised whole tables to jsonb (ed_lb_rows -> to_jsonb(t)) and re-scanned
-- ed_profiles/profiles/auth.users for every returned row (ed_display_name / ed_avatar_url each did that),
-- which is O(N^2) work in the number of players and touches ~1.7k shared buffers even with 37 users.
-- After: direct typed SELECTs (index lookups), a single ranked CTE, and display name/avatar resolved only
-- for the rows that are actually returned (top N + me). Response shape, keys, ordering, visibility rules
-- (ed_lb_visible / hide_stats / profile_visibility='friends') and tie-breaking are unchanged.
-- ed_lb_rows() is kept untouched for older callers.

create index if not exists ed_xp_totals_rank_order_idx
  on public.ed_xp_totals (total_xp desc, updated_at, user_id);

-- ---------------------------------------------------------------- ed_display_name
create or replace function public.ed_display_name(p_user uuid)
returns text
language plpgsql
stable
security definer
set search_path to 'pg_catalog', 'public'
as $function$
declare
  n text;
begin
  select nullif(btrim(coalesce(ep.display_name, '')), '') into n
    from public.ed_profiles ep
   where ep.user_id = p_user
   limit 1;
  if n is not null then return left(n, 40); end if;

  select nullif(btrim(coalesce(pr.display_name, '')), '') into n
    from public.profiles pr
   where pr.user_id = p_user or pr.id = p_user
   limit 1;
  if n is not null then return left(n, 40); end if;

  begin
    select nullif(btrim(coalesce(
             u.raw_user_meta_data ->> 'full_name',
             u.raw_user_meta_data ->> 'name',
             u.raw_user_meta_data ->> 'display_name', '')), '') into n
      from auth.users u
     where u.id = p_user
     limit 1;
  exception when others then
    n := null;
  end;
  if n is not null then return left(n, 40); end if;

  select nullif(btrim(coalesce(ep.username, '')), '') into n
    from public.ed_profiles ep
   where ep.user_id = p_user
   limit 1;
  if n is not null then return left(n, 40); end if;

  return 'متعلّم ' || upper(substr(md5(p_user::text), 1, 4));
end $function$;

-- ---------------------------------------------------------------- ed_avatar_url
create or replace function public.ed_avatar_url(p_user uuid)
returns text
language plpgsql
stable
security definer
set search_path to 'pg_catalog', 'public'
as $function$
declare
  n text;
begin
  select nullif(btrim(coalesce(ep.avatar_url, ep.avatar, '')), '') into n
    from public.ed_profiles ep
   where ep.user_id = p_user
   limit 1;
  if n is not null then return n; end if;

  -- public.profiles has no avatar columns in this schema (same result as the old jsonb lookup: null)
  return null;
end $function$;

-- ---------------------------------------------------------------- ed_lb_totals
create or replace function public.ed_lb_totals()
returns table(user_id uuid, total_xp integer, updated_at text)
language sql
stable
security definer
set search_path to 'pg_catalog', 'public'
as $function$
  select distinct on (t.user_id)
         t.user_id,
         greatest(0, coalesce(t.total_xp, 0)) as total_xp,
         coalesce(t.updated_at::text, '') as updated_at
    from public.ed_xp_totals t
   where t.user_id is not null
   order by t.user_id,
            greatest(0, coalesce(t.total_xp, 0)) desc,
            t.updated_at desc nulls last;
$function$;

-- ---------------------------------------------------------------- ed_lb_members
create or replace function public.ed_lb_members()
returns table(user_id uuid, season_id uuid, group_id uuid, weekly_xp integer, tier integer, joined_at text)
language sql
stable
security definer
set search_path to 'pg_catalog', 'public'
as $function$
  select m.user_id,
         m.season_id,
         m.group_id,
         greatest(0, coalesce(m.weekly_xp, 0)) as weekly_xp,
         least(7, greatest(0, coalesce(m.tier, 0))) as tier,
         coalesce(m.joined_at::text, '') as joined_at
    from public.ed_league_members m
   where m.user_id is not null;
$function$;

-- ---------------------------------------------------------------- ed_lb_current_season
create or replace function public.ed_lb_current_season()
returns jsonb
language plpgsql
stable
security definer
set search_path to 'pg_catalog', 'public'
as $function$
declare
  ws date := public.ed_lb_week_start();
  we date := public.ed_lb_week_start() + 6;
  sid uuid;
begin
  select s.id into sid
    from public.ed_league_seasons s
   where s.week_start = ws and s.id is not null
   limit 1;
  if sid is not null then
    return jsonb_build_object('id', sid, 'week_start', ws, 'week_end', we);
  end if;

  -- same date basis as the old text->date parse of to_jsonb(timestamptz) (session time zone = UTC)
  select m.season_id into sid
    from public.ed_league_members m
   where m.season_id is not null
     and (m.joined_at at time zone 'UTC')::date between ws and we
   order by m.joined_at desc
   limit 1;

  return jsonb_build_object('id', sid, 'week_start', ws, 'week_end', we);
end $function$;

-- ---------------------------------------------------------------- ed_leaderboard_global
create or replace function public.ed_leaderboard_global(p_limit integer default 50)
returns jsonb
language plpgsql
stable
security definer
set search_path to 'pg_catalog', 'public'
as $function$
declare
  uid uuid := auth.uid();
  lim int := least(100, greatest(1, coalesce(p_limit, 50)));
  season jsonb;
  sid uuid;
  rows jsonb; me jsonb; total_players int;
begin
  if uid is null then
    return jsonb_build_object('ok', false, 'reason', 'auth_required');
  end if;
  season := public.ed_lb_current_season();
  sid := public.ed_lb_uuid(season ->> 'id');

  with totals as (
    select t.user_id, t.total_xp, t.updated_at
      from public.ed_lb_totals() t
     where t.total_xp > 0 and public.ed_lb_visible(t.user_id, uid)
  ),
  members as (
    select distinct on (m.user_id) m.user_id, m.weekly_xp, m.tier
      from public.ed_lb_members() m
     where sid is not null and m.season_id = sid
     order by m.user_id, m.weekly_xp desc, m.joined_at desc
  ),
  standing as (
    select distinct on (s.user_id) s.user_id,
           least(7, greatest(0, coalesce(s.tier, 0))) as tier
      from public.ed_league_standing s
     where s.user_id is not null
     order by s.user_id
  ),
  ranked as (
    select t.user_id, t.total_xp,
           coalesce(m.weekly_xp, 0) as weekly_xp,
           coalesce(st.tier, m.tier, 0) as tier,
           row_number() over (order by t.total_xp desc, t.updated_at, t.user_id) as rnk,
           count(*) over () as n
      from totals t
      left join members m on m.user_id = t.user_id
      left join standing st on st.user_id = t.user_id
  )
  select
    (select coalesce(jsonb_agg(jsonb_build_object(
              'rank', r.rnk, 'user_id', r.user_id,
              'display_name', public.ed_display_name(r.user_id),
              'avatar_url', public.ed_avatar_url(r.user_id),
              'total_xp', r.total_xp, 'weekly_xp', r.weekly_xp, 'tier', r.tier,
              'tier_name_ar', public.ed_lb_tier_name(r.tier, 'ar'),
              'is_me', r.user_id = uid) order by r.rnk), '[]'::jsonb)
       from (select * from ranked order by rnk limit lim) r),
    (select jsonb_build_object('rank', rnk, 'total_xp', total_xp,
              'display_name', public.ed_display_name(user_id))
       from ranked where user_id = uid),
    (select coalesce(max(n), 0) from ranked)
    into rows, me, total_players;

  return jsonb_build_object('ok', true, 'rows', coalesce(rows, '[]'::jsonb),
    'me', me, 'total_players', coalesce(total_players, 0),
    'week_start', season ->> 'week_start');
end $function$;

-- ---------------------------------------------------------------- ed_leaderboard_weekly
create or replace function public.ed_leaderboard_weekly(p_limit integer default 50)
returns jsonb
language plpgsql
stable
security definer
set search_path to 'pg_catalog', 'public'
as $function$
declare
  uid uuid := auth.uid();
  lim int := least(100, greatest(1, coalesce(p_limit, 50)));
  season jsonb;
  sid uuid;
  rows jsonb; me jsonb; total_players int;
begin
  if uid is null then
    return jsonb_build_object('ok', false, 'reason', 'auth_required');
  end if;
  season := public.ed_lb_current_season();
  sid := public.ed_lb_uuid(season ->> 'id');

  with members as (
    select distinct on (m.user_id) m.user_id, m.weekly_xp, m.tier, m.joined_at
      from public.ed_lb_members() m
     where sid is not null and m.season_id = sid and m.weekly_xp > 0
       and public.ed_lb_visible(m.user_id, uid)
     order by m.user_id, m.weekly_xp desc, m.joined_at desc
  ),
  ranked as (
    select user_id, weekly_xp, tier,
           row_number() over (order by weekly_xp desc, joined_at, user_id) as rnk,
           count(*) over () as n
      from members
  )
  select
    (select coalesce(jsonb_agg(jsonb_build_object(
              'rank', r.rnk, 'user_id', r.user_id,
              'display_name', public.ed_display_name(r.user_id),
              'avatar_url', public.ed_avatar_url(r.user_id),
              'weekly_xp', r.weekly_xp, 'tier', r.tier,
              'tier_name_ar', public.ed_lb_tier_name(r.tier, 'ar'),
              'is_me', r.user_id = uid) order by r.rnk), '[]'::jsonb)
       from (select * from ranked order by rnk limit lim) r),
    (select jsonb_build_object('rank', rnk, 'weekly_xp', weekly_xp, 'tier', tier)
       from ranked where user_id = uid),
    (select coalesce(max(n), 0) from ranked)
    into rows, me, total_players;

  return jsonb_build_object('ok', true, 'rows', coalesce(rows, '[]'::jsonb),
    'me', me, 'total_players', coalesce(total_players, 0),
    'week_start', season ->> 'week_start',
    'week_end', season ->> 'week_end');
end $function$;

-- ---------------------------------------------------------------- ed_my_league
create or replace function public.ed_my_league()
returns jsonb
language plpgsql
stable
security definer
set search_path to 'pg_catalog', 'public'
as $function$
declare
  uid uuid := auth.uid();
  season jsonb;
  sid uuid;
  ws date;
  we date;
  my_group uuid; my_tier int := 0; my_weekly int := 0;
  rows jsonb; my_rank int; group_size int := 0;
  awards jsonb := '[]'::jsonb; tot int := 0;
begin
  if uid is null then
    return jsonb_build_object('ok', false, 'reason', 'auth_required');
  end if;
  season := public.ed_lb_current_season();
  sid := public.ed_lb_uuid(season ->> 'id');
  ws := public.ed_lb_date(season ->> 'week_start');
  we := public.ed_lb_date(season ->> 'week_end');

  if sid is not null then
    select m.group_id,
           least(7, greatest(0, coalesce(m.tier, 0))),
           greatest(0, coalesce(m.weekly_xp, 0))
      into my_group, my_tier, my_weekly
      from public.ed_league_members m
     where m.user_id = uid and m.season_id = sid
     order by greatest(0, coalesce(m.weekly_xp, 0)) desc, m.joined_at desc
     limit 1;
    my_tier := coalesce(my_tier, 0);
    my_weekly := coalesce(my_weekly, 0);
  end if;

  if sid is not null and my_group is not null then
    with members as (
      select distinct on (m.user_id) m.user_id,
             greatest(0, coalesce(m.weekly_xp, 0)) as weekly_xp,
             coalesce(m.joined_at::text, '') as joined_at
        from public.ed_league_members m
       where m.season_id = sid and m.group_id = my_group and m.user_id is not null
       order by m.user_id, greatest(0, coalesce(m.weekly_xp, 0)) desc, m.joined_at desc
    ),
    ranked as (
      select user_id, weekly_xp,
             row_number() over (order by weekly_xp desc, joined_at, user_id) as rnk,
             count(*) over () as n
        from members
    )
    select coalesce(jsonb_agg(jsonb_build_object(
             'rank', r.rnk, 'user_id', r.user_id,
             'display_name', public.ed_display_name(r.user_id),
             'avatar_url', public.ed_avatar_url(r.user_id),
             'weekly_xp', r.weekly_xp, 'is_me', r.user_id = uid,
             'zone', case when r.rnk <= 10 then 'promotion'
                          when r.n >= 16 and r.rnk > r.n - 5 then 'relegation'
                          else 'safe' end) order by r.rnk), '[]'::jsonb),
           max(case when r.user_id = uid then r.rnk end),
           coalesce(max(r.n), 0)
      into rows, my_rank, group_size
      from ranked r;
  end if;

  select coalesce(jsonb_agg(jsonb_build_object(
           'kind', a.kind, 'title_ar', a.title_ar, 'title_en', a.title_en,
           'tier', a.tier, 'rank', a.rank,
           'gems', coalesce(a.gems, 0),
           'created_at', a.created_at)
           order by a.created_at desc nulls last), '[]'::jsonb)
    into awards
    from (select x.kind, x.title_ar, x.title_en, x.tier, x.rank, x.gems, x.created_at
            from public.ed_awards x
           where x.user_id = uid
           order by x.created_at desc nulls last
           limit 20) a;

  select greatest(0, coalesce(total_xp, 0)) into tot
    from public.ed_lb_totals() where user_id = uid;
  tot := coalesce(tot, 0);

  return jsonb_build_object('ok', true,
    'season', jsonb_build_object('week_start', ws, 'week_end', we,
      'ends_at', ((we + 1)::timestamp at time zone 'Asia/Riyadh')),
    'tier', my_tier,
    'tier_name_ar', public.ed_lb_tier_name(my_tier, 'ar'),
    'tier_name_en', public.ed_lb_tier_name(my_tier, 'en'),
    'group_size', coalesce(group_size, 0), 'group_capacity', 30,
    'promotion_zone', 10, 'relegation_zone', 5,
    'my_rank', my_rank, 'my_weekly_xp', my_weekly,
    'my_total_xp', tot,
    'rows', coalesce(rows, '[]'::jsonb),
    'awards', coalesce(awards, '[]'::jsonb));
end $function$;
