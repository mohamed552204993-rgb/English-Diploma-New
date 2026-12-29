-- Leaderboard redesign (2026-12-29): rows carry user_id + avatar_url so a
-- tap opens the real student profile / add-friend. No email/phone exposed.
--
-- Fifth, read-only revision.
--
-- Live failures so far:
--   * "column p.student_name does not exist"
--   * "column p.full_name does not exist"
--   * "relation public.xp_events does not exist"
--   * "null value in column user_id of relation profiles violates
--     not-null constraint" -- this file never inserts into profiles,
--     but the fourth revision still CALLED live helper functions
--     (ed_finalize_due / ed_ensure_season / ed_join_league) from inside
--     the leaderboard functions. Those helpers write (season creation /
--     league joining backfills profile rows), and because the season
--     was computed in a DECLARE initializer -- which runs before the
--     auth check in the function body -- even a verification call from
--     the SQL Editor, where auth.uid() is null, triggered the write
--     and produced a profiles row with a null user_id.
--
-- This revision is therefore strictly read-only:
--   * No live helper function is called at all. The current season is
--     derived by reading ed_league_seasons (if present) or this week's
--     ed_league_members rows; league membership is read, never joined.
--     Season creation/finalising and league joining stay wherever the
--     existing app/server code already does them; this migration and
--     every function it defines only read.
--   * Every function defined here is marked STABLE (or IMMUTABLE), so
--     Postgres itself rejects any data modification attempted inside
--     them, including through a trigger on a table they touch.
--   * The season is computed inside the function body, after the auth
--     check, never in a DECLARE initializer.
--
-- Confirmed live / used as the core data source:
--   * public.ed_xp_totals      (verified live with real rows)
--   * public.ed_league_members (confirmed; weekly XP / tier / group)
--   * public.ed_profiles       (verified live, 35 profiles)
--   * public.profiles          (keyed by user_id; columns drift)
--   * auth.users / auth.uid()  (Supabase Auth)
--
-- Optional, checked for existence at runtime and read dynamically only
-- if present (missing => clean fallback, never an error):
--   * public.ed_league_seasons, public.ed_league_standing,
--     public.ed_awards
--
-- Never called or referenced, directly or indirectly:
--   * public.ed_finalize_due(), public.ed_ensure_season(),
--     public.ed_join_league(...)  (live helpers that write)
--   * public.xp_events / public.ed_xp_events
--   * public.ed_tier_name(...)  (tier names are computed locally below)
--   * composite row types such as public.ed_league_seasons as a
--     DECLARE type (that fails at CREATE time if the table is absent)
--
-- Every table read goes through to_jsonb(row) ->> 'key' after a
-- to_regclass existence check, so a missing table or a missing/renamed
-- column degrades to "no data for that piece" instead of breaking the
-- whole leaderboard. Display name tries, in order: display_name,
-- full_name, name, student_name, username (ed_profiles first, then
-- profiles), then auth metadata, then a neutral fallback. Avatar tries
-- avatar_url, avatar, photo_url, picture.
begin;

-- ---------------------------------------------------------------- helpers
create or replace function public.ed_lb_week_start()
returns date language sql stable set search_path = pg_catalog, public as $$
  select date_trunc('week', (now() at time zone 'Asia/Riyadh')::timestamp)::date;
$$;

create or replace function public.ed_lb_tier_name(p_tier int, p_lang text default 'ar')
returns text language sql immutable set search_path = pg_catalog, public as $$
  select case least(7, greatest(0, coalesce(p_tier, 0)))
    when 0 then case when p_lang = 'en' then 'Stone'    else 'الحجري'       end
    when 1 then case when p_lang = 'en' then 'Bronze'   else 'البرونزي'     end
    when 2 then case when p_lang = 'en' then 'Iron'     else 'الحديدي'      end
    when 3 then case when p_lang = 'en' then 'Silver'   else 'الفضي'        end
    when 4 then case when p_lang = 'en' then 'Gold'     else 'الذهبي'       end
    when 5 then case when p_lang = 'en' then 'Platinum' else 'البلاتيني'    end
    when 6 then case when p_lang = 'en' then 'Diamond'  else 'الماسي'       end
    else        case when p_lang = 'en' then 'Champions' else 'دوري الأبطال' end
  end;
$$;

create or replace function public.ed_lb_uuid(p_text text)
returns uuid language plpgsql immutable set search_path = pg_catalog, public as $$
begin
  if p_text is null or p_text !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' then
    return null;
  end if;
  return p_text::uuid;
exception when others then
  return null;
end $$;

create or replace function public.ed_lb_int(p_text text)
returns int language plpgsql immutable set search_path = pg_catalog, public as $$
begin
  if p_text is null or p_text !~ '^-?[0-9]+(\.[0-9]+)?$' then
    return null;
  end if;
  return floor(p_text::numeric)::int;
exception when others then
  return null;
end $$;

create or replace function public.ed_lb_date(p_text text)
returns date language plpgsql immutable set search_path = pg_catalog, public as $$
begin
  if p_text is null or left(p_text, 10) !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then
    return null;
  end if;
  return left(p_text, 10)::date;
exception when others then
  return null;
end $$;

-- Whitelisted, existence-checked dynamic table read. Returns no rows
-- (instead of raising) when the table is absent or unreadable.
create or replace function public.ed_lb_rows(p_table text)
returns setof jsonb
language plpgsql stable security definer set search_path = pg_catalog, public as $$
begin
  if p_table not in ('ed_xp_totals', 'ed_league_members', 'ed_league_seasons',
                     'ed_league_standing', 'ed_awards',
                     'ed_profiles', 'profiles') then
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

create or replace function public.ed_lb_totals()
returns table(user_id uuid, total_xp int, updated_at text)
language sql stable security definer set search_path = pg_catalog, public as $$
  select distinct on (public.ed_lb_uuid(j ->> 'user_id'))
         public.ed_lb_uuid(j ->> 'user_id'),
         greatest(0, coalesce(public.ed_lb_int(j ->> 'total_xp'), 0)),
         coalesce(j ->> 'updated_at', '')
    from public.ed_lb_rows('ed_xp_totals') j
   where public.ed_lb_uuid(j ->> 'user_id') is not null
   order by public.ed_lb_uuid(j ->> 'user_id'),
            greatest(0, coalesce(public.ed_lb_int(j ->> 'total_xp'), 0)) desc,
            coalesce(j ->> 'updated_at', '') desc;
$$;

create or replace function public.ed_lb_members()
returns table(user_id uuid, season_id uuid, group_id uuid,
              weekly_xp int, tier int, joined_at text)
language sql stable security definer set search_path = pg_catalog, public as $$
  select public.ed_lb_uuid(j ->> 'user_id'),
         public.ed_lb_uuid(j ->> 'season_id'),
         public.ed_lb_uuid(j ->> 'group_id'),
         greatest(0, coalesce(public.ed_lb_int(j ->> 'weekly_xp'), 0)),
         least(7, greatest(0, coalesce(public.ed_lb_int(j ->> 'tier'), 0))),
         coalesce(j ->> 'joined_at', '')
    from public.ed_lb_rows('ed_league_members') j
   where public.ed_lb_uuid(j ->> 'user_id') is not null;
$$;

-- Current season as jsonb {id, week_start, week_end}; id may be null.
-- Read-only derivation: the seasons table is consulted if it exists,
-- otherwise the season is derived from this week's league members.
-- No live helper (ed_ensure_season / ed_finalize_due) is called, so
-- reading the leaderboard can never create a season or a profile row.
create or replace function public.ed_lb_current_season()
returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, public as $$
declare
  ws date := public.ed_lb_week_start();
  we date := public.ed_lb_week_start() + 6;
  sid uuid;
begin
  select public.ed_lb_uuid(r ->> 'id') into sid
    from public.ed_lb_rows('ed_league_seasons') r
   where public.ed_lb_date(r ->> 'week_start') = ws
     and public.ed_lb_uuid(r ->> 'id') is not null
   limit 1;
  if sid is not null then
    return jsonb_build_object('id', sid, 'week_start', ws, 'week_end', we);
  end if;

  select m.season_id into sid
    from public.ed_lb_members() m
   where m.season_id is not null
     and public.ed_lb_date(m.joined_at) between ws and we
   order by m.joined_at desc
   limit 1;

  return jsonb_build_object('id', sid, 'week_start', ws, 'week_end', we);
end $$;

revoke all on function public.ed_lb_week_start() from public, anon, authenticated;
revoke all on function public.ed_lb_tier_name(int, text) from public, anon, authenticated;
revoke all on function public.ed_lb_uuid(text) from public, anon, authenticated;
revoke all on function public.ed_lb_int(text) from public, anon, authenticated;
revoke all on function public.ed_lb_date(text) from public, anon, authenticated;
revoke all on function public.ed_lb_rows(text) from public, anon, authenticated;
revoke all on function public.ed_lb_totals() from public, anon, authenticated;
revoke all on function public.ed_lb_members() from public, anon, authenticated;
revoke all on function public.ed_lb_current_season() from public, anon, authenticated;

-- ------------------------------------------------------------- name/avatar
create or replace function public.ed_display_name(p_user uuid)
returns text language plpgsql stable security definer set search_path = pg_catalog, public as $$
declare n text; j jsonb;
begin
  select r into j
    from public.ed_lb_rows('ed_profiles') r
   where r ->> 'user_id' = p_user::text or r ->> 'id' = p_user::text
   limit 1;
  n := nullif(btrim(coalesce(j ->> 'display_name', j ->> 'full_name',
                             j ->> 'name', j ->> 'student_name', '')), '');
  if n is not null then return left(n, 40); end if;

  j := null;
  select r into j
    from public.ed_lb_rows('profiles') r
   where r ->> 'user_id' = p_user::text or r ->> 'id' = p_user::text
   limit 1;
  n := nullif(btrim(coalesce(j ->> 'display_name', j ->> 'full_name',
                             j ->> 'name', j ->> 'student_name', '')), '');
  if n is not null then return left(n, 40); end if;

  if to_regclass('auth.users') is not null then
    begin
      execute 'select to_jsonb(u) from auth.users u where to_jsonb(u) ->> ''id'' = $1 limit 1'
        into j using p_user::text;
      n := nullif(btrim(coalesce(
             j -> 'raw_user_meta_data' ->> 'full_name',
             j -> 'raw_user_meta_data' ->> 'name',
             j -> 'raw_user_meta_data' ->> 'display_name', '')), '');
    exception when others then
      n := null;
    end;
    if n is not null then return left(n, 40); end if;
  end if;

  select nullif(btrim(r ->> 'username'), '') into n
    from public.ed_lb_rows('ed_profiles') r
   where r ->> 'user_id' = p_user::text or r ->> 'id' = p_user::text
   limit 1;
  if n is not null then return left(n, 40); end if;

  return 'متعلّم ' || upper(substr(md5(p_user::text), 1, 4));
end $$;
revoke all on function public.ed_display_name(uuid) from public, anon, authenticated;

create or replace function public.ed_avatar_url(p_user uuid)
returns text language plpgsql stable security definer set search_path = pg_catalog, public as $$
declare n text; j jsonb;
begin
  select r into j
    from public.ed_lb_rows('ed_profiles') r
   where r ->> 'user_id' = p_user::text or r ->> 'id' = p_user::text
   limit 1;
  n := nullif(btrim(coalesce(j ->> 'avatar_url', j ->> 'avatar',
                             j ->> 'photo_url', j ->> 'picture', '')), '');
  if n is not null then return n; end if;

  j := null;
  select r into j
    from public.ed_lb_rows('profiles') r
   where r ->> 'user_id' = p_user::text or r ->> 'id' = p_user::text
   limit 1;
  return nullif(btrim(coalesce(j ->> 'avatar_url', j ->> 'avatar',
                               j ->> 'photo_url', j ->> 'picture', '')), '');
end $$;
revoke all on function public.ed_avatar_url(uuid) from public, anon, authenticated;

-- --------------------------------------------------------------- leaderboards
create or replace function public.ed_leaderboard_global(p_limit int default 50)
returns jsonb language plpgsql stable security definer set search_path = pg_catalog, public as $$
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

  with totals as (select * from public.ed_lb_totals() where total_xp > 0),
  members as (
    select distinct on (m.user_id) m.user_id, m.weekly_xp, m.tier
      from public.ed_lb_members() m
     where sid is not null and m.season_id = sid
     order by m.user_id, m.weekly_xp desc, m.joined_at desc
  ),
  standing as (
    select distinct on (public.ed_lb_uuid(r ->> 'user_id'))
           public.ed_lb_uuid(r ->> 'user_id') as user_id,
           least(7, greatest(0, coalesce(public.ed_lb_int(r ->> 'tier'), 0))) as tier
      from public.ed_lb_rows('ed_league_standing') r
     where public.ed_lb_uuid(r ->> 'user_id') is not null
     order by public.ed_lb_uuid(r ->> 'user_id')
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
  select coalesce(jsonb_agg(jsonb_build_object(
           'rank', rnk, 'user_id', user_id,
           'display_name', public.ed_display_name(user_id),
           'avatar_url', public.ed_avatar_url(user_id),
           'total_xp', total_xp, 'weekly_xp', weekly_xp, 'tier', tier,
           'tier_name_ar', public.ed_lb_tier_name(tier, 'ar'),
           'is_me', user_id = uid) order by rnk)
           filter (where rnk <= lim), '[]'::jsonb),
         (select jsonb_build_object('rank', rnk, 'total_xp', total_xp,
                  'display_name', public.ed_display_name(user_id))
            from ranked where user_id = uid),
         coalesce(max(n), 0)
    into rows, me, total_players
    from ranked;

  return jsonb_build_object('ok', true, 'rows', coalesce(rows, '[]'::jsonb),
    'me', me, 'total_players', coalesce(total_players, 0),
    'week_start', season ->> 'week_start');
end $$;

create or replace function public.ed_leaderboard_weekly(p_limit int default 50)
returns jsonb language plpgsql stable security definer set search_path = pg_catalog, public as $$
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
     order by m.user_id, m.weekly_xp desc, m.joined_at desc
  ),
  ranked as (
    select user_id, weekly_xp, tier,
           row_number() over (order by weekly_xp desc, joined_at, user_id) as rnk,
           count(*) over () as n
      from members
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'rank', rnk, 'user_id', user_id,
           'display_name', public.ed_display_name(user_id),
           'avatar_url', public.ed_avatar_url(user_id),
           'weekly_xp', weekly_xp, 'tier', tier,
           'tier_name_ar', public.ed_lb_tier_name(tier, 'ar'),
           'is_me', user_id = uid) order by rnk)
           filter (where rnk <= lim), '[]'::jsonb),
         (select jsonb_build_object('rank', rnk, 'weekly_xp', weekly_xp, 'tier', tier)
            from ranked where user_id = uid),
         coalesce(max(n), 0)
    into rows, me, total_players
    from ranked;

  return jsonb_build_object('ok', true, 'rows', coalesce(rows, '[]'::jsonb),
    'me', me, 'total_players', coalesce(total_players, 0),
    'week_start', season ->> 'week_start',
    'week_end', season ->> 'week_end');
end $$;

-- My league group: a clean read of the confirmed ed_league_members
-- table. Membership is never created here (no ed_join_league call);
-- a student who has not joined yet simply reads as an empty group.
create or replace function public.ed_my_league()
returns jsonb language plpgsql stable security definer set search_path = pg_catalog, public as $$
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
    select m.group_id, m.tier, m.weekly_xp
      into my_group, my_tier, my_weekly
      from public.ed_lb_members() m
     where m.user_id = uid and m.season_id = sid
     order by m.weekly_xp desc, m.joined_at desc
     limit 1;
    my_tier := coalesce(my_tier, 0);
    my_weekly := coalesce(my_weekly, 0);
  end if;

  if sid is not null and my_group is not null then
    with members as (
      select distinct on (m.user_id) m.user_id, m.weekly_xp, m.joined_at
        from public.ed_lb_members() m
       where m.season_id = sid and m.group_id = my_group
       order by m.user_id, m.weekly_xp desc, m.joined_at desc
    ),
    ranked as (
      select user_id, weekly_xp,
             row_number() over (order by weekly_xp desc, joined_at, user_id) as rnk,
             count(*) over () as n
        from members
    )
    select coalesce(jsonb_agg(jsonb_build_object(
             'rank', rnk, 'user_id', user_id,
             'display_name', public.ed_display_name(user_id),
             'avatar_url', public.ed_avatar_url(user_id),
             'weekly_xp', weekly_xp, 'is_me', user_id = uid,
             'zone', case when rnk <= 10 then 'promotion'
                          when n >= 16 and rnk > n - 5 then 'relegation'
                          else 'safe' end) order by rnk), '[]'::jsonb),
           max(case when user_id = uid then rnk end),
           coalesce(max(n), 0)
      into rows, my_rank, group_size
      from ranked;
  end if;

  select coalesce(jsonb_agg(jsonb_build_object(
           'kind', r ->> 'kind', 'title_ar', r ->> 'title_ar',
           'title_en', r ->> 'title_en',
           'tier', public.ed_lb_int(r ->> 'tier'),
           'rank', public.ed_lb_int(r ->> 'rank'),
           'gems', coalesce(public.ed_lb_int(r ->> 'gems'), 0),
           'created_at', r ->> 'created_at')
           order by coalesce(r ->> 'created_at', '') desc), '[]'::jsonb)
    into awards
    from (select r
            from public.ed_lb_rows('ed_awards') r
           where public.ed_lb_uuid(r ->> 'user_id') = uid
           order by coalesce(r ->> 'created_at', '') desc
           limit 20) a;

  select coalesce(total_xp, 0) into tot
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
end $$;

-- Replace the broken zero-argument get_leaderboard() (whatever its
-- return type or body references) with a wrapper over the global board.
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
returns jsonb language plpgsql stable security definer set search_path = pg_catalog, public as $$
begin
  return public.ed_leaderboard_global(50);
end $$;
revoke all on function public.get_leaderboard() from public, anon;
grant execute on function public.get_leaderboard() to authenticated;

revoke all on function public.ed_leaderboard_global(int) from public, anon;
revoke all on function public.ed_leaderboard_weekly(int) from public, anon;
revoke all on function public.ed_my_league() from public, anon;
grant execute on function public.ed_leaderboard_global(int) to authenticated;
grant execute on function public.ed_leaderboard_weekly(int) to authenticated;
grant execute on function public.ed_my_league() to authenticated;
commit;
