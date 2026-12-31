-- 20261231_02_security_functions.sql
-- Phase 1 security hardening (P0-2, P0-3, P0-4, P1-7): server-side validation,
-- locking, rate limits and privacy fixes for the live RPC surface.
-- Honest behaviour (rewards, prices, caps, UI) is intentionally unchanged.

-- =====================================================================
-- 8) ed_verify_certificate (the only anon-callable RPC): rate limit keyed
--    by the requested code (cannot be spoofed) + a global ceiling, instead
--    of the client-controlled x-forwarded-for header.
-- =====================================================================
create or replace function public.ed_verify_certificate(p_code text)
returns table(code text, student_name text, level text, course text, status text, issued_at timestamp with time zone)
language plpgsql
security definer
set search_path to 'public'
as $fn$
declare v_code text := upper(trim(coalesce(p_code,'')));
begin
  if char_length(v_code) < 6 or char_length(v_code) > 64 then return; end if;
  if not public.ed_rate_hit('cert_verify_all', 'all', 600, 60) then
    raise exception 'rate_limited';
  end if;
  if not public.ed_rate_hit('cert_verify', md5(v_code), 30, 60) then
    raise exception 'rate_limited';
  end if;
  return query
    select c.code,c.student_name,c.level,c.course,
           coalesce(nullif(trim(c.status),''),'valid'),c.issued_at
      from public.ed_certificates c
     where c.code = v_code
     limit 1;
end $fn$;

-- =====================================================================
-- 9) Privacy: hide_stats / friends-only profiles.
-- =====================================================================
create or replace function public.ed_lb_visible(p_user uuid, p_viewer uuid)
returns boolean
language sql
stable
security definer
set search_path to 'public'
as $fn$
  select case
    when p_user is null or p_viewer is null then false
    when p_user = p_viewer then true
    else coalesce((
      select case
        when coalesce(p.hide_stats,false) then false
        when coalesce(p.profile_visibility,'everyone') = 'friends'
          then coalesce(public.ed_are_friends(p_user, p_viewer), false)
        else true end
      from (select 1) x
      left join public.ed_profiles p on p.user_id = p_user), true)
  end
$fn$;
revoke all on function public.ed_lb_visible(uuid, uuid) from public, anon, authenticated;

create or replace function public.ed_leaderboard_global(p_limit integer default 50)
returns jsonb
language plpgsql
stable
security definer
set search_path to 'pg_catalog', 'public'
as $fn$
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
    select t.* from public.ed_lb_totals() t
     where t.total_xp > 0 and public.ed_lb_visible(t.user_id, uid)
  ),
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
end $fn$;

create or replace function public.ed_leaderboard_weekly(p_limit integer default 50)
returns jsonb
language plpgsql
stable
security definer
set search_path to 'pg_catalog', 'public'
as $fn$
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
end $fn$;

-- ed_social_card: bidirectional block awareness, stats hidden when blocked
-- either way or when hide_stats is set.
create or replace function public.ed_social_card(p_uid uuid, p_me uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path to 'public'
as $fn$
declare rel text; lessons int:=0; last_active timestamptz; hide boolean; blk_me boolean; blk_them boolean;
begin
  blk_them := exists(select 1 from public.ed_user_blocks where blocker_id=p_me and blocked_id=p_uid);
  blk_me   := exists(select 1 from public.ed_user_blocks where blocker_id=p_uid and blocked_id=p_me);
  rel:=case
    when p_uid=p_me then 'self'
    when blk_them then 'blocked_by_me'
    when blk_me then 'none'
    when public.ed_friends_are(p_uid,p_me) then 'friend'
    when exists(select 1 from public.ed_friend_requests
                where requester_id=p_me and addressee_id=p_uid
                  and status='pending') then 'request_sent'
    when exists(select 1 from public.ed_friend_requests
                where requester_id=p_uid and addressee_id=p_me
                  and status='pending') then 'request_received'
    else 'none' end;
  if to_regclass('public.progress') is not null then
    execute 'select case when jsonb_typeof(data->''done'')=''object''
                    then (select count(*) from jsonb_object_keys(data->''done''))
                    else 0 end, updated_at
             from public.progress where user_id=$1'
      into lessons,last_active using p_uid;
  end if;
  lessons:=coalesce(lessons,0);
  hide:= (blk_them or blk_me
          or coalesce((select hide_stats from public.ed_profiles where user_id=p_uid),false))
         and p_uid<>p_me;
  return jsonb_build_object(
    'user_id',p_uid,
    'display_name',coalesce(
      nullif(trim((select display_name from public.ed_profiles
                   where user_id=p_uid)),''),
      nullif(trim((select raw_user_meta_data->>'full_name'
                   from auth.users where id=p_uid)),''),
      nullif(trim((select raw_user_meta_data->>'name'
                   from auth.users where id=p_uid)),''),
      'طالب'),
    'username',(select username from public.ed_profiles where user_id=p_uid),
    'avatar_url',coalesce(
      (select avatar_url from public.ed_profiles where user_id=p_uid),
      case when (select raw_user_meta_data->>'avatar_url'
                 from auth.users where id=p_uid) like 'https://%'
           then left((select raw_user_meta_data->>'avatar_url'
                      from auth.users where id=p_uid),500) end,
      case when (select raw_user_meta_data->>'picture'
                 from auth.users where id=p_uid) like 'https://%'
           then left((select raw_user_meta_data->>'picture'
                      from auth.users where id=p_uid),500) end),
    'relation',rel,
    'level',case when hide then null
                 when lessons>=140 then 'C2' when lessons>=113 then 'C1'
                 when lessons>=86 then 'B2' when lessons>=58 then 'B1'
                 when lessons>=28 then 'A2' else 'A1' end,
    'xp',case when hide then 0
              when to_regclass('public.ed_xp_totals') is null then 0
              else coalesce((select total_xp from public.ed_xp_totals
                             where user_id=p_uid),0) end,
    'friends_count',case when hide then 0 else
                     (select count(*) from public.ed_friendships
                       where user_low=p_uid or user_high=p_uid) end,
    'last_active_at',case when hide then null else last_active end,
    'requests_closed',coalesce(
      (select friend_requests_from from public.ed_profiles
       where user_id=p_uid),'everyone')='nobody');
end $fn$;

-- ed_social_search: escape LIKE wildcards (% _ \) in the search term.
create or replace function public.ed_social_search(p_q text)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $fn$
declare uid uuid:=auth.uid(); q text:=trim(coalesce(p_q,''));
begin
  if uid is null then raise exception 'login_required'; end if;
  perform public.ed_assert_not_banned();
  if char_length(q)<2 then return '[]'::jsonb; end if;
  if char_length(q)>60 then q:=left(q,60); end if;
  if not public.ed_rate_hit('social_search',uid::text,60,60) then
    raise exception 'rate_limited'; end if;
  q := replace(replace(replace(q, '\', '\\'), '%', '\%'), '_', '\_');
  perform public.ed_ensure_social_profile(uid);
  return coalesce((select jsonb_agg(
      public.ed_social_card(u.id,uid)||jsonb_build_object(
        'level',case when coalesce(p.hide_stats,false) then null
                     when l.lessons>=140 then 'C2' when l.lessons>=113 then 'C1'
                     when l.lessons>=86 then 'B2' when l.lessons>=58 then 'B1'
                     when l.lessons>=28 then 'A2' else 'A1' end,
        'last_active_at',case when coalesce(p.hide_stats,false) then null
                              else l.updated_at end)
      order by public.ed_current_display_name(u.id))
    from auth.users u
    left join public.ed_profiles p on p.user_id=u.id
    left join lateral (
      select case when jsonb_typeof(data->'done')='object'
                  then (select count(*) from jsonb_object_keys(data->'done'))
                  else 0 end as lessons, updated_at
        from public.progress where user_id=u.id) l on true
   where u.id<>uid
     and not public.ed_blocked_either(u.id,uid)
     and (coalesce(p.profile_visibility,'everyone')='everyone'
          or public.ed_are_friends(u.id,uid))
     and (public.ed_current_display_name(u.id) ilike '%'||q||'%'
       or exists(select 1 from public.ed_profiles p2
                  where p2.user_id=u.id and p2.username ilike '%'||q||'%'))
   limit 30),'[]'::jsonb);
end $fn$;

-- =====================================================================
-- 10) Small in-place patches (kept textual so the long bodies stay exact).
-- =====================================================================
do $$
declare
  d text;
  n int;
  procedure_hit int;
begin
  -- (a) ed_social_profile: bidirectional block detection, hide level and
  --     joined_at on restricted profiles.
  select pg_get_functiondef('public.ed_social_profile(uuid)'::regprocedure) into d;
  procedure_hit := 0;

  if position('blocked_me boolean := false;' in d) = 0 then
    d := replace(d, 'hide boolean := false; restricted boolean := false;',
                    'hide boolean := false; restricted boolean := false; blocked_me boolean := false;');
    procedure_hit := procedure_hit + 1;
  end if;

  if position('b.blocker_id = target and b.blocked_id = uid' in d) = 0 then
    d := replace(d,
      '    if blocked then rel := ''blocked_by_me'';' || E'\n' ||
      '    elsif is_friend then rel := ''friend'';',
      '    begin select exists(select 1 from public.ed_user_blocks b' || E'\n' ||
      '      where b.blocker_id = target and b.blocked_id = uid) into blocked_me;' || E'\n' ||
      '    exception when others then blocked_me := false; end;' || E'\n' ||
      '    if blocked_me then rel := ''none'';' || E'\n' ||
      '    elsif blocked then rel := ''blocked_by_me'';' || E'\n' ||
      '    elsif is_friend then rel := ''friend'';');
    procedure_hit := procedure_hit + 1;
  end if;

  if position('blocked_me or (not is_friend' in d) = 0 then
    d := replace(d,
      'restricted := target <> uid and not is_friend and (blocked or coalesce(prof ->> ''profile_visibility'', ''everyone'') = ''friends'');',
      'restricted := target <> uid and (blocked or blocked_me or (not is_friend and coalesce(prof ->> ''profile_visibility'', ''everyone'') = ''friends''));');
    procedure_hit := procedure_hit + 1;
  end if;

  if position('''level'', case when restricted then null else lvl end,' in d) = 0 then
    d := replace(d, '''level'', lvl,', '''level'', case when restricted then null else lvl end,');
    procedure_hit := procedure_hit + 1;
  end if;

  if position('''joined_at'', case when restricted then null' in d) = 0 then
    d := replace(d,
      '''joined_at'', coalesce(prof ->> ''joined_at'', prof ->> ''created_at''),',
      '''joined_at'', case when restricted then null else coalesce(prof ->> ''joined_at'', prof ->> ''created_at'') end,');
    procedure_hit := procedure_hit + 1;
  end if;

  if procedure_hit = 5 then
    execute d;
  elsif procedure_hit <> 0 then
    raise exception 'ed_social_profile patch count % (expected 0 or 5)', procedure_hit;
  end if;

  -- (b) ed_open_chest: banned accounts cannot open chests.
  select pg_get_functiondef('public.ed_open_chest(uuid)'::regprocedure) into d;
  if position('ed_assert_not_banned' in d) = 0 then
    d := replace(d,
      'if auth.uid() is null then return jsonb_build_object(''ok'', false, ''error'', ''not_authenticated''); end if;',
      'if auth.uid() is null then return jsonb_build_object(''ok'', false, ''error'', ''not_authenticated''); end if;' || E'\n' ||
      '  perform public.ed_assert_not_banned();');
    if position('ed_assert_not_banned' in d) = 0 then raise exception 'ed_open_chest patch failed'; end if;
    execute d;
  end if;

  -- (c) ed_buy_energy: banned accounts cannot buy energy.
  select pg_get_functiondef('public.ed_buy_energy(integer,text)'::regprocedure) into d;
  if position('ed_assert_not_banned' in d) = 0 then
    d := replace(d,
      'if uid is null then return jsonb_build_object(''ok'', false, ''error'', ''not_authenticated''); end if;',
      'if uid is null then return jsonb_build_object(''ok'', false, ''error'', ''not_authenticated''); end if;' || E'\n' ||
      '  perform public.ed_assert_not_banned();');
    if position('ed_assert_not_banned' in d) = 0 then raise exception 'ed_buy_energy patch failed'; end if;
    execute d;
  end if;
end $$;

-- =====================================================================
-- 11) The public certificate-verification page (anon) keeps its single
--     RPC; nothing else is callable without a signed-in session.
-- =====================================================================
revoke execute on function public.ed_verify_certificate(text) from public;
grant execute on function public.ed_verify_certificate(text) to anon, authenticated, service_role;
revoke execute on all functions in schema public from public;
