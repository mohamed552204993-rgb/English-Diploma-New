-- Social system (نظام اجتماعي متكامل), Mohammed 2026-12-27.
-- Friends (search/requests/accept/reject/cancel/remove/block/report),
-- public profiles with stats, post audience (public / friends only)
-- enforced in RPCs AND storage RLS (direct link + signed URL), privacy
-- settings, and notifications (friend request/accept, friend post,
-- friend achievement). No email/phone is ever returned. All tables are
-- reachable only through security-definer RPCs (RLS on, no direct
-- grants), mirroring the community design. Idempotent.
create extension if not exists pgcrypto;

-- ---------- profile fields (self-healing) ----------
-- Live ed_profiles may be missing entirely or lack base columns from
-- 20261227_display_name.sql, so create/complete it before anything
-- below reads it. Existing rows and values are preserved; only null
-- or invalid values are backfilled to the documented defaults.
create table if not exists public.ed_profiles(
  user_id uuid primary key references auth.users(id) on delete cascade,
  display_name text not null default 'طالب',
  name_changes int not null default 0,
  name_changed_at timestamptz,
  updated_at timestamptz not null default now());
alter table public.ed_profiles add column if not exists user_id uuid;
alter table public.ed_profiles add column if not exists display_name text;
alter table public.ed_profiles add column if not exists name_changes int;
alter table public.ed_profiles add column if not exists name_changed_at timestamptz;
alter table public.ed_profiles add column if not exists updated_at timestamptz;
alter table public.ed_profiles add column if not exists username text;
alter table public.ed_profiles add column if not exists bio text;
alter table public.ed_profiles add column if not exists avatar_url text;
alter table public.ed_profiles add column if not exists friend_requests_from text
  not null default 'everyone' check(friend_requests_from in('everyone','nobody'));
alter table public.ed_profiles add column if not exists profile_visibility text
  not null default 'everyone' check(profile_visibility in('everyone','friends'));
alter table public.ed_profiles add column if not exists recordings_visibility text
  not null default 'public' check(recordings_visibility in('public','friends'));
alter table public.ed_profiles add column if not exists hide_stats boolean
  not null default false;
-- Backfill rows written before some columns/defaults existed, and
-- normalise privacy values that predate the check constraints.
update public.ed_profiles set
  display_name=case when display_name is null or trim(display_name)=''
    then 'طالب' else display_name end,
  name_changes=coalesce(name_changes,0),
  updated_at=coalesce(updated_at,now()),
  friend_requests_from=case
    when friend_requests_from in('everyone','nobody')
    then friend_requests_from else 'everyone' end,
  profile_visibility=case
    when profile_visibility in('everyone','friends')
    then profile_visibility else 'everyone' end,
  recordings_visibility=case
    when recordings_visibility in('public','friends')
    then recordings_visibility else 'public' end,
  hide_stats=coalesce(hide_stats,false);
-- on conflict(user_id) below needs a unique index on user_id even if
-- the live table was created without its primary key. Duplicate rows
-- for one user (only possible without that key) keep the first row.
delete from public.ed_profiles a using public.ed_profiles b
 where a.user_id is not null and a.user_id=b.user_id and a.ctid>b.ctid;
-- Same for pre-existing duplicate usernames (case-insensitive): keep
-- the first, clear the rest; ed_ensure_social_profile regenerates a unique
-- username for cleared rows on next use.
update public.ed_profiles a set username=null
 where a.username is not null and exists(
   select 1 from public.ed_profiles b
    where b.username is not null
      and lower(b.username)=lower(a.username) and b.ctid<a.ctid);
create unique index if not exists ed_profiles_user_id_uidx
  on public.ed_profiles(user_id);
create unique index if not exists ed_profiles_username_uidx
  on public.ed_profiles(lower(username)) where username is not null;
alter table public.ed_profiles enable row level security;
revoke all on public.ed_profiles from anon,authenticated;
grant all on public.ed_profiles to service_role;

-- ed_current_display_name (from 20261227_display_name.sql) reads
-- ed_profiles.display_name; redefine it identically now that the
-- column is guaranteed, in case that migration never reached live.
create or replace function public.ed_current_display_name(p_uid uuid)
returns text language sql stable security definer set search_path=public as $$
  select coalesce(
    (select display_name from public.ed_profiles where user_id=p_uid),
    nullif(trim((select raw_user_meta_data->>'full_name' from auth.users where id=p_uid)),''),
    nullif(trim((select raw_user_meta_data->>'name' from auth.users where id=p_uid)),''),
    'طالب');
$$;
revoke all on function public.ed_current_display_name(uuid)
  from public,anon,authenticated;

-- ---------- social tables ----------
create table if not exists public.ed_friend_requests(
  id uuid primary key default gen_random_uuid(),
  requester_id uuid not null references auth.users(id) on delete cascade,
  addressee_id uuid not null references auth.users(id) on delete cascade,
  status text not null default 'pending'
    check(status in('pending','accepted','rejected','cancelled')),
  created_at timestamptz not null default now(),
  responded_at timestamptz,
  check(requester_id<>addressee_id));
create unique index if not exists ed_friend_req_pending_pair_uidx
  on public.ed_friend_requests(least(requester_id,addressee_id),
                                greatest(requester_id,addressee_id))
  where status='pending';
create index if not exists ed_friend_req_addressee_idx
  on public.ed_friend_requests(addressee_id,status,created_at desc);
create index if not exists ed_friend_req_requester_idx
  on public.ed_friend_requests(requester_id,status,created_at desc);

create table if not exists public.ed_friendships(
  user_low uuid not null references auth.users(id) on delete cascade,
  user_high uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key(user_low,user_high),
  check(user_low<user_high));

create table if not exists public.ed_user_blocks(
  blocker_id uuid not null references auth.users(id) on delete cascade,
  blocked_id uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key(blocker_id,blocked_id),
  check(blocker_id<>blocked_id));

create table if not exists public.ed_user_reports(
  id uuid primary key default gen_random_uuid(),
  reporter_id uuid not null references auth.users(id) on delete cascade,
  reported_id uuid not null references auth.users(id) on delete cascade,
  reason text,
  created_at timestamptz not null default now(),
  unique(reporter_id,reported_id));

alter table public.ed_friend_requests enable row level security;
alter table public.ed_friendships enable row level security;
alter table public.ed_user_blocks enable row level security;
alter table public.ed_user_reports enable row level security;
revoke all on public.ed_friend_requests,public.ed_friendships,
  public.ed_user_blocks,public.ed_user_reports from anon,authenticated;
grant all on public.ed_friend_requests,public.ed_friendships,
  public.ed_user_blocks,public.ed_user_reports to service_role;

-- ---------- post audience + notification types ----------
alter table public.ed_voice_posts add column if not exists audience text
  not null default 'public' check(audience in('public','friends'));
alter table public.ed_voice_notifications
  alter column post_id drop not null;
alter table public.ed_voice_notifications
  drop constraint if exists ed_voice_notifications_type_check;
alter table public.ed_voice_notifications
  add constraint ed_voice_notifications_type_check
  check(type in('like','reply','friend_request','friend_accept',
                'friend_post','friend_achievement'));

-- Live ed_profiles carries extra columns from an earlier divergent
-- social version (xp/level/streak/created_at/hide_stats). If any is
-- NOT NULL without a default, ed_ensure_social_profile's insert fails and
-- search dies with it, so give each a default and backfill nulls.
do $$
declare c text; d text;
begin
  foreach c in array array['xp','level','streak','created_at','hide_stats'] loop
    if exists(select 1 from information_schema.columns
               where table_schema='public' and table_name='ed_profiles'
                 and column_name=c) then
      d:=case c when 'xp' then '0' when 'streak' then '0'
                when 'level' then '''A1''' when 'hide_stats' then 'false'
                else 'now()' end;
      execute format('alter table public.ed_profiles alter column %I set default %s',c,d);
      execute format('update public.ed_profiles set %I=%s where %I is null',c,d,c);
    end if;
  end loop;
end $$;

-- ---------- helpers ----------
-- Live already has a divergent social version whose helper signatures
-- differ (ed_ensure_social_profile(p_uid), ed_social_card(p_user) one-arg,
-- ed_search_users(p_query), ed_friend_request(p_target)...).
-- CREATE OR REPLACE cannot rename an input parameter, so replacing
-- the social helper signature aborted this whole migration
-- live and canonical search was never created. Drop the social-owned
-- helpers first (cascade only removes the storage policy, triggers
-- and divergent functions, all recreated below).
drop function if exists public.ed_social_card(uuid) cascade;
drop function if exists public.ed_social_card(uuid,uuid) cascade;
drop function if exists public.ed_are_friends(uuid,uuid) cascade;
drop function if exists public.ed_blocked_either(uuid,uuid) cascade;
drop function if exists public.ed_can_view_post(uuid,uuid) cascade;
drop function if exists public.ed_social_avatar(uuid) cascade;
drop function if exists public.ed_notify_friends_of(uuid) cascade;
drop function if exists public.ed_can_read_voice_file(text) cascade;
create or replace function public.ed_are_friends(a uuid,b uuid)
returns boolean language sql stable security definer set search_path=public as $$
  select exists(select 1 from public.ed_friendships
    where user_low=least(a,b) and user_high=greatest(a,b));
$$;

create or replace function public.ed_blocked_either(a uuid,b uuid)
returns boolean language sql stable security definer set search_path=public as $$
  select exists(select 1 from public.ed_user_blocks
    where (blocker_id=a and blocked_id=b)
       or (blocker_id=b and blocked_id=a));
$$;

-- A post is visible to p_uid when: it is theirs, or they are admin, or
-- (published, not blocked either way, and audience allows them:
--  public -> any signed-in student unless the owner's recordings
--            setting is friends-only; friends -> accepted friends).
create or replace function public.ed_can_view_post(p_post uuid,p_uid uuid)
returns boolean language sql stable security definer set search_path=public as $$
  select exists(
    select 1 from public.ed_voice_posts p
     where p.id=p_post
       and (p.user_id=p_uid
         or (p.status='published'
             and not public.ed_blocked_either(p.user_id,p_uid)
             and (public.ed_are_friends(p.user_id,p_uid)
               or (p.audience='public'
                   and coalesce((select recordings_visibility
                                   from public.ed_profiles
                                  where user_id=p.user_id),
                                'public')='public')))));
$$;

create or replace function public.ed_social_avatar(p_uid uuid)
returns text language sql stable security definer set search_path=public as $$
  select coalesce(
    (select avatar_url from public.ed_profiles where user_id=p_uid),
    case when u like 'https://%' then left(u,500) end)
  from (select coalesce(
      nullif(trim((select raw_user_meta_data->>'avatar_url'
                     from auth.users where id=p_uid)),''),
      nullif(trim((select raw_user_meta_data->>'picture'
                     from auth.users where id=p_uid)),'')) as u) s;
$$;

-- Ensure a profile row (with a generated unique username) exists.
create or replace function public.ed_ensure_social_profile(p_uid uuid)
returns void language plpgsql security definer set search_path=public as $$
declare base text; cand text; n int:=0;
begin
  if exists(select 1 from public.ed_profiles
             where user_id=p_uid and username is not null) then return; end if;
  base:='diploma_'||substr(md5(p_uid::text),1,8);
  cand:=base;
  while exists(select 1 from public.ed_profiles
                where lower(username)=cand and user_id<>p_uid) loop
    n:=n+1; cand:=base||'_'||n;
  end loop;
  insert into public.ed_profiles(user_id,display_name,username)
  values(p_uid,public.ed_current_display_name(p_uid),cand)
  on conflict(user_id) do update
    set username=coalesce(public.ed_profiles.username,excluded.username);
end $$;

create or replace function public.ed_social_card(p_uid uuid,p_me uuid)
returns jsonb language plpgsql stable security definer set search_path=public as $$
declare rel text;
begin
  rel:=case
    when p_uid=p_me then 'self'
    when exists(select 1 from public.ed_user_blocks
                 where blocker_id=p_me and blocked_id=p_uid) then 'blocked_by_me'
    when public.ed_are_friends(p_uid,p_me) then 'friend'
    when exists(select 1 from public.ed_friend_requests
                 where requester_id=p_me and addressee_id=p_uid
                   and status='pending') then 'request_sent'
    when exists(select 1 from public.ed_friend_requests
                 where requester_id=p_uid and addressee_id=p_me
                   and status='pending') then 'request_received'
    else 'none' end;
  return jsonb_build_object(
    'user_id',p_uid,
    'display_name',public.ed_current_display_name(p_uid),
    'username',(select username from public.ed_profiles where user_id=p_uid),
    'avatar_url',public.ed_social_avatar(p_uid),
    'relation',rel,
    'xp',coalesce((select total_xp from public.ed_xp_totals
                    where user_id=p_uid),0),
    'friends_count',(select count(*) from public.ed_friendships
                      where user_low=p_uid or user_high=p_uid));
end $$;

-- ---------- search / profile / settings ----------
drop function if exists public.ed_search_users(text);
drop function if exists public.ed_social_search(text);
create or replace function public.ed_social_search(p_q text)
returns jsonb language plpgsql security definer set search_path=public as $$
declare uid uuid:=auth.uid(); q text:=trim(coalesce(p_q,''));
begin
  if uid is null then raise exception 'login_required'; end if;
  if char_length(q)<2 then return '[]'::jsonb; end if;
  perform public.ed_ensure_social_profile(uid);
  -- Return the same card shape the UI renders for friends/search
  -- (userRow): card + level + last_active_at (hidden when the student
  -- hid their stats), matching ed_friends_list exactly.
  return coalesce((select jsonb_agg(
      public.ed_social_card(u.id,uid)||jsonb_build_object(
        'level',case when l.lessons>=140 then 'C2' when l.lessons>=113 then 'C1'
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
     and (public.ed_current_display_name(u.id) ilike '%'||q||'%'
       or exists(select 1 from public.ed_profiles p2
                  where p2.user_id=u.id and p2.username ilike '%'||q||'%'))
   limit 30),'[]'::jsonb);
end $$;

drop function if exists public.ed_social_profile(uuid);
create or replace function public.ed_social_profile(p_user uuid default null)
returns jsonb language plpgsql security definer set search_path=public as $$
declare uid uuid:=auth.uid(); target uuid; card jsonb; prof public.ed_profiles;
  is_friend boolean; can_see boolean; hide boolean;
  lessons int:=0; xp int:=0; streak int:=0; lvl text:='A1';
  mins jsonb; d date; certs jsonb; awards jsonb; last_active timestamptz;
begin
  if uid is null then raise exception 'login_required'; end if;
  target:=coalesce(p_user,uid);
  if not exists(select 1 from auth.users where id=target) then
    raise exception 'not_found'; end if;
  perform public.ed_ensure_social_profile(uid);
  perform public.ed_ensure_social_profile(target);
  select * into prof from public.ed_profiles where user_id=target;
  is_friend:=public.ed_are_friends(target,uid);
  can_see:=target=uid or is_friend or public.ed_is_admin()
    or coalesce(prof.profile_visibility,'everyone')='everyone';
  if public.ed_blocked_either(target,uid) and target<>uid
     and not public.ed_is_admin() then can_see:=false; end if;
  card:=public.ed_social_card(target,uid);
  if not can_see then
    return card||jsonb_build_object('restricted',true,
      'bio',null,'stats',null,'certificates','[]'::jsonb,
      'awards','[]'::jsonb,'joined_at',null,'last_active_at',null);
  end if;
  hide:=coalesce(prof.hide_stats,false) and target<>uid
        and not public.ed_is_admin();
  select case when jsonb_typeof(data->'done')='object'
              then (select count(*) from jsonb_object_keys(data->'done'))
              else 0 end,
         updated_at
    into lessons,last_active
    from public.progress where user_id=target;
  lessons:=coalesce(lessons,0);
  xp:=coalesce((select total_xp from public.ed_xp_totals
                 where user_id=target),0);
  lvl:=case when lessons>=140 then 'C2' when lessons>=113 then 'C1'
            when lessons>=86 then 'B2' when lessons>=58 then 'B1'
            when lessons>=28 then 'A2' else 'A1' end;
  select data->'plan'->'minutes' into mins
    from public.progress where user_id=target;
  if mins is not null and jsonb_typeof(mins)='object' then
    d:=current_date;
    if coalesce((mins->>d::text)::numeric,0)<=0 then d:=d-1; end if;
    while coalesce((mins->>d::text)::numeric,0)>0 loop
      streak:=streak+1; d:=d-1;
      if streak>365 then exit; end if;
    end loop;
  end if;
  select coalesce(jsonb_agg(jsonb_build_object(
           'level',level,'issued_at',issued_at) order by issued_at),'[]'::jsonb)
    into certs
    from (select distinct on(level) level,issued_at
            from public.ed_certificates
           where owner=target and status='valid'
           order by level,issued_at) c;
  select coalesce(jsonb_agg(jsonb_build_object(
           'kind',kind,'title_ar',title_ar,'created_at',created_at)
           order by created_at desc),'[]'::jsonb)
    into awards
    from (select kind,title_ar,created_at from public.ed_awards
           where user_id=target order by created_at desc limit 30) a;
  return card||jsonb_build_object(
    'restricted',false,
    'bio',prof.bio,
    'joined_at',(select created_at from auth.users where id=target),
    'last_active_at',case when hide then null else last_active end,
    'stats',case when hide then null else jsonb_build_object(
      'level',lvl,'xp',xp,'lessons_done',lessons,
      'levels_passed',(select count(distinct level)
                          from public.ed_certificates
                         where owner=target and status='valid'),
      'streak_days',streak,
      'friends_count',(card->>'friends_count')::int) end,
    'certificates',case when hide then '[]'::jsonb else certs end,
    'awards',case when hide then '[]'::jsonb else awards end,
    'settings',case when target=uid then jsonb_build_object(
      'friend_requests_from',prof.friend_requests_from,
      'profile_visibility',prof.profile_visibility,
      'recordings_visibility',prof.recordings_visibility,
      'hide_stats',prof.hide_stats) else null end);
end $$;

drop function if exists public.ed_social_update_profile(text,text,text,text,text,boolean);
create or replace function public.ed_social_update_profile(
  p_username text default null,p_bio text default null,
  p_friend_requests_from text default null,
  p_profile_visibility text default null,
  p_recordings_visibility text default null,
  p_hide_stats boolean default null)
returns jsonb language plpgsql security definer set search_path=public as $$
declare uid uuid:=auth.uid(); un text;
begin
  if uid is null then raise exception 'login_required'; end if;
  perform public.ed_ensure_social_profile(uid);
  if p_username is not null then
    un:=lower(trim(p_username));
    if un !~ '^[a-z0-9_]{3,24}$' then
      return jsonb_build_object('ok',false,'error','invalid_username'); end if;
    if exists(select 1 from public.ed_profiles
               where lower(username)=un and user_id<>uid) then
      return jsonb_build_object('ok',false,'error','username_taken'); end if;
  end if;
  update public.ed_profiles set
    username=coalesce(un,username),
    bio=case when p_bio is null then bio
             else nullif(left(trim(p_bio),160),'') end,
    friend_requests_from=case when p_friend_requests_from in('everyone','nobody')
      then p_friend_requests_from else friend_requests_from end,
    profile_visibility=case when p_profile_visibility in('everyone','friends')
      then p_profile_visibility else profile_visibility end,
    recordings_visibility=case when p_recordings_visibility in('public','friends')
      then p_recordings_visibility else recordings_visibility end,
    hide_stats=coalesce(p_hide_stats,hide_stats),
    updated_at=now()
   where user_id=uid;
  return jsonb_build_object('ok',true)||
    (select jsonb_build_object('username',username,'bio',bio)
       from public.ed_profiles where user_id=uid);
end $$;

-- ---------- friend requests / friendships / block / report ----------
drop function if exists public.ed_friend_request_send(uuid);
create or replace function public.ed_friend_request_send(p_user uuid)
returns jsonb language plpgsql security definer set search_path=public as $$
declare uid uuid:=auth.uid(); rid uuid;
begin
  if uid is null then raise exception 'login_required'; end if;
  if p_user=uid then raise exception 'self'; end if;
  if not exists(select 1 from auth.users where id=p_user) then
    raise exception 'not_found'; end if;
  if public.ed_blocked_either(uid,p_user) then raise exception 'blocked'; end if;
  if public.ed_are_friends(uid,p_user) then raise exception 'already_friends'; end if;
  if coalesce((select friend_requests_from from public.ed_profiles
                where user_id=p_user),'everyone')='nobody' then
    raise exception 'requests_closed'; end if;
  if exists(select 1 from public.ed_friend_requests
             where requester_id=p_user and addressee_id=uid
               and status='pending') then
    raise exception 'request_received_already'; end if;
  insert into public.ed_friend_requests(requester_id,addressee_id)
  values(uid,p_user)
  on conflict(least(requester_id,addressee_id),
              greatest(requester_id,addressee_id)) where status='pending'
  do nothing
  returning id into rid;
  if rid is null then raise exception 'already_sent'; end if;
  insert into public.ed_voice_notifications
    (user_id,actor_id,actor_name,actor_avatar_url,type,post_id)
  values(p_user,uid,public.ed_current_display_name(uid),
         public.ed_social_avatar(uid),'friend_request',null);
  return jsonb_build_object('ok',true,'id',rid);
end $$;

drop function if exists public.ed_friend_request_respond(uuid,boolean);
create or replace function public.ed_friend_request_respond(
  p_request uuid,p_accept boolean)
returns jsonb language plpgsql security definer set search_path=public as $$
declare uid uuid:=auth.uid(); r public.ed_friend_requests;
begin
  if uid is null then raise exception 'login_required'; end if;
  select * into r from public.ed_friend_requests
   where id=p_request and addressee_id=uid and status='pending' for update;
  if not found then raise exception 'not_found'; end if;
  update public.ed_friend_requests
     set status=case when p_accept then 'accepted' else 'rejected' end,
         responded_at=now()
   where id=p_request;
  if p_accept then
    if public.ed_blocked_either(uid,r.requester_id) then
      raise exception 'blocked'; end if;
    insert into public.ed_friendships(user_low,user_high)
    values(least(uid,r.requester_id),greatest(uid,r.requester_id))
    on conflict do nothing;
    insert into public.ed_voice_notifications
      (user_id,actor_id,actor_name,actor_avatar_url,type,post_id)
    values(r.requester_id,uid,public.ed_current_display_name(uid),
           public.ed_social_avatar(uid),'friend_accept',null);
  end if;
  return jsonb_build_object('ok',true,'accepted',p_accept);
end $$;

drop function if exists public.ed_friend_request_cancel(uuid);
create or replace function public.ed_friend_request_cancel(p_request uuid)
returns jsonb language plpgsql security definer set search_path=public as $$
declare uid uuid:=auth.uid();
begin
  if uid is null then raise exception 'login_required'; end if;
  update public.ed_friend_requests
     set status='cancelled',responded_at=now()
   where id=p_request and requester_id=uid and status='pending';
  if not found then raise exception 'not_found'; end if;
  return jsonb_build_object('ok',true);
end $$;

drop function if exists public.ed_friend_requests_list();
create or replace function public.ed_friend_requests_list()
returns jsonb language plpgsql security definer set search_path=public as $$
declare uid uuid:=auth.uid();
begin
  if uid is null then raise exception 'login_required'; end if;
  return jsonb_build_object(
    'incoming',coalesce((select jsonb_agg(jsonb_build_object(
        'id',r.id,'created_at',r.created_at,
        'user',public.ed_social_card(r.requester_id,uid))
        order by r.created_at desc)
      from public.ed_friend_requests r
     where r.addressee_id=uid and r.status='pending'),'[]'::jsonb),
    'outgoing',coalesce((select jsonb_agg(jsonb_build_object(
        'id',r.id,'created_at',r.created_at,
        'user',public.ed_social_card(r.addressee_id,uid))
        order by r.created_at desc)
      from public.ed_friend_requests r
     where r.requester_id=uid and r.status='pending'),'[]'::jsonb));
end $$;

drop function if exists public.ed_friends_list();
create or replace function public.ed_friends_list()
returns jsonb language plpgsql security definer set search_path=public as $$
declare uid uuid:=auth.uid();
begin
  if uid is null then raise exception 'login_required'; end if;
  return coalesce((select jsonb_agg(
      public.ed_social_card(f.other,uid)||jsonb_build_object(
        'level',case when l.lessons>=140 then 'C2' when l.lessons>=113 then 'C1'
                     when l.lessons>=86 then 'B2' when l.lessons>=58 then 'B1'
                     when l.lessons>=28 then 'A2' else 'A1' end,
        'last_active_at',case when coalesce(p.hide_stats,false) then null
                              else l.updated_at end,
        'friends_since',f.created_at)
      order by public.ed_current_display_name(f.other))
    from (select case when user_low=uid then user_high else user_low end as other,
                 created_at
            from public.ed_friendships
           where user_low=uid or user_high=uid) f
    left join public.ed_profiles p on p.user_id=f.other
    left join lateral (
      select case when jsonb_typeof(data->'done')='object'
                  then (select count(*) from jsonb_object_keys(data->'done'))
                  else 0 end as lessons, updated_at
        from public.progress where user_id=f.other) l on true),
    '[]'::jsonb);
end $$;

drop function if exists public.ed_friend_remove(uuid);
create or replace function public.ed_friend_remove(p_user uuid)
returns jsonb language plpgsql security definer set search_path=public as $$
declare uid uuid:=auth.uid();
begin
  if uid is null then raise exception 'login_required'; end if;
  delete from public.ed_friendships
   where user_low=least(uid,p_user) and user_high=greatest(uid,p_user);
  if not found then raise exception 'not_friends'; end if;
  return jsonb_build_object('ok',true);
end $$;

drop function if exists public.ed_user_block(uuid,boolean);
create or replace function public.ed_user_block(p_user uuid,p_block boolean)
returns jsonb language plpgsql security definer set search_path=public as $$
declare uid uuid:=auth.uid();
begin
  if uid is null then raise exception 'login_required'; end if;
  if p_user=uid then raise exception 'self'; end if;
  if p_block then
    insert into public.ed_user_blocks(blocker_id,blocked_id)
    values(uid,p_user) on conflict do nothing;
    delete from public.ed_friendships
     where user_low=least(uid,p_user) and user_high=greatest(uid,p_user);
    update public.ed_friend_requests
       set status='cancelled',responded_at=now()
     where status='pending'
       and ((requester_id=uid and addressee_id=p_user)
         or (requester_id=p_user and addressee_id=uid));
  else
    delete from public.ed_user_blocks
     where blocker_id=uid and blocked_id=p_user;
  end if;
  return jsonb_build_object('ok',true,'blocked',p_block);
end $$;

drop function if exists public.ed_user_report(uuid,text);
create or replace function public.ed_user_report(p_user uuid,p_reason text)
returns jsonb language plpgsql security definer set search_path=public as $$
declare uid uuid:=auth.uid();
begin
  if uid is null then raise exception 'login_required'; end if;
  if p_user=uid then raise exception 'self'; end if;
  insert into public.ed_user_reports(reporter_id,reported_id,reason)
  values(uid,p_user,left(p_reason,300))
  on conflict(reporter_id,reported_id)
  do update set reason=excluded.reason,created_at=now();
  return jsonb_build_object('ok',true);
end $$;

-- ---------- community audience enforcement ----------
drop function if exists public.ed_voice_publish(text,text,text,text,text,text,text,int,text);
drop function if exists public.ed_voice_publish(text,text,text,text,text,text,text,int,text,text);
create or replace function public.ed_voice_publish(
  p_audio_path text,p_level text,p_lesson_id text,p_lesson_title text,
  p_kind text,p_prompt text,p_transcript text,p_duration_sec int,
  p_body text default null,p_audience text default 'public')
returns jsonb language plpgsql security definer set search_path=public as $$
declare uid uuid:=auth.uid(); new_id uuid; today_count int; aud text;
  k text:=case when p_kind in('shadow','community') then p_kind else 'answer' end;
begin
  if uid is null then raise exception 'login_required'; end if;
  if p_audio_path is not null and (split_part(p_audio_path,'/',1)<>uid::text
     or p_audio_path like '%..%') then raise exception 'bad_path'; end if;
  if p_audio_path is null and (k<>'community'
     or length(trim(coalesce(p_body,'')))=0) then raise exception 'empty_post'; end if;
  select count(*) into today_count from public.ed_voice_posts
    where user_id=uid and created_at>now()-interval '24 hours';
  if today_count>=10 then raise exception 'daily_limit'; end if;
  perform public.ed_ensure_social_profile(uid);
  aud:=case when p_audience='friends' then 'friends'
            when p_audience='public' then 'public'
            else coalesce((select recordings_visibility
                             from public.ed_profiles where user_id=uid),
                          'public') end;
  perform public.ed_voice_cleanup();
  insert into public.ed_voice_posts(user_id,display_name,avatar_url,level,lesson_id,
      lesson_title,kind,prompt,transcript,body,audio_path,duration_sec,audience)
    values(uid,public.ed_voice_display_name(),public.ed_voice_avatar_url(),
      case when p_level in('A1','A2','B1','B2','C1','C2') then p_level else 'A1' end,
      left(p_lesson_id,80),left(p_lesson_title,160),k,
      left(p_prompt,600),left(p_transcript,1000),
      nullif(left(trim(coalesce(p_body,'')),1000),''),
      p_audio_path,
      case when p_duration_sec between 1 and 300 then p_duration_sec end,
      aud)
    returning id into new_id;
  -- notify friends who may see it
  insert into public.ed_voice_notifications
    (user_id,actor_id,actor_name,actor_avatar_url,type,post_id)
  select f.other,uid,public.ed_current_display_name(uid),
         public.ed_social_avatar(uid),'friend_post',new_id
    from (select case when user_low=uid then user_high else user_low end as other
            from public.ed_friendships
           where user_low=uid or user_high=uid) f
   where not public.ed_blocked_either(uid,f.other);
  return jsonb_build_object('ok',true,'id',new_id,'audience',aud);
end $$;

drop function if exists public.ed_voice_set_audience(uuid,text);
create or replace function public.ed_voice_set_audience(
  p_post uuid,p_audience text)
returns jsonb language plpgsql security definer set search_path=public as $$
declare uid uuid:=auth.uid();
begin
  if uid is null then raise exception 'login_required'; end if;
  if p_audience not in('public','friends') then
    raise exception 'bad_audience'; end if;
  update public.ed_voice_posts set audience=p_audience
   where id=p_post and user_id=uid;
  if not found then raise exception 'not_found_or_forbidden'; end if;
  return jsonb_build_object('ok',true,'audience',p_audience);
end $$;

drop function if exists public.ed_voice_feed(text,int);
create or replace function public.ed_voice_feed(
  p_level text default null,p_limit int default 30)
returns jsonb language plpgsql stable security definer set search_path=public as $$
declare uid uuid:=auth.uid();
begin
  if uid is null then raise exception 'login_required'; end if;
  return jsonb_build_object('is_admin',public.ed_is_admin(),
    'posts',coalesce((select jsonb_agg(row_to_json(t)) from (
      select p.id,p.user_id,p.display_name,p.avatar_url,p.level,p.lesson_title,
             p.kind,p.prompt,p.transcript,p.body,p.audio_path,p.duration_sec,
             p.audience,p.created_at,
             (p.user_id=uid) as mine,
             (select count(*) from public.ed_voice_replies r where r.post_id=p.id) as reply_count,
             (select count(*) from public.ed_voice_likes l where l.post_id=p.id) as like_count,
             exists(select 1 from public.ed_voice_likes l
                     where l.post_id=p.id and l.user_id=uid) as liked_by_me
        from public.ed_voice_posts p
       where p.status='published' and p.created_at>now()-interval '30 days'
         and (p_level is null or p_level='' or p.level=p_level)
         and public.ed_can_view_post(p.id,uid)
       order by p.created_at desc
       limit least(greatest(coalesce(p_limit,30),1),50)) t),'[]'::jsonb));
end $$;

drop function if exists public.ed_voice_post(uuid);
create or replace function public.ed_voice_post(p_post uuid)
returns jsonb language plpgsql stable security definer set search_path=public as $$
declare uid uuid:=auth.uid(); row jsonb;
begin
  if uid is null then raise exception 'login_required'; end if;
  select row_to_json(t) into row from (
    select p.id,p.user_id,p.display_name,p.avatar_url,p.level,p.lesson_title,
           p.kind,p.prompt,p.transcript,p.body,p.audio_path,p.duration_sec,
           p.audience,p.created_at,p.status,
           (p.user_id=uid) as mine,
           (select count(*) from public.ed_voice_replies r where r.post_id=p.id) as reply_count,
           (select count(*) from public.ed_voice_likes l where l.post_id=p.id) as like_count,
           exists(select 1 from public.ed_voice_likes l
                   where l.post_id=p.id and l.user_id=uid) as liked_by_me
      from public.ed_voice_posts p
     where p.id=p_post and p.created_at>now()-interval '30 days'
       and (public.ed_can_view_post(p.id,uid) or public.ed_is_admin())) t;
  if row is null then raise exception 'not_found'; end if;
  return row;
end $$;

drop function if exists public.ed_voice_replies_list(uuid);
create or replace function public.ed_voice_replies_list(p_post uuid)
returns jsonb language plpgsql stable security definer set search_path=public as $$
declare uid uuid:=auth.uid();
begin
  if uid is null then raise exception 'login_required'; end if;
  if not (public.ed_can_view_post(p_post,uid) or public.ed_is_admin())
    then raise exception 'not_found'; end if;
  return coalesce((select jsonb_agg(row_to_json(t)) from (
    select r.id,r.user_id,r.display_name,r.avatar_url,r.kind,r.body,
           r.audio_path,r.created_at,(r.user_id=uid) as mine
      from public.ed_voice_replies r
     where r.post_id=p_post
       and not public.ed_blocked_either(r.user_id,uid)
     order by r.created_at asc limit 200) t),'[]'::jsonb);
end $$;

drop function if exists public.ed_voice_reply(uuid,text,text,text);
create or replace function public.ed_voice_reply(
  p_post uuid,p_kind text,p_body text,p_audio_path text)
returns jsonb language plpgsql security definer set search_path=public as $$
declare uid uuid:=auth.uid(); new_id uuid; today_count int; owner uuid;
begin
  if uid is null then raise exception 'login_required'; end if;
  if not public.ed_can_view_post(p_post,uid) then
    raise exception 'not_found'; end if;
  select user_id into owner from public.ed_voice_posts
   where id=p_post and status='published';
  if owner is null then raise exception 'not_found'; end if;
  if p_kind='voice' then
    if p_audio_path is null or split_part(p_audio_path,'/',1)<>uid::text
       or p_audio_path like '%..%' then raise exception 'bad_path'; end if;
  elsif p_body is null or length(trim(p_body))=0 then raise exception 'empty_body';
  end if;
  select count(*) into today_count from public.ed_voice_replies
    where user_id=uid and created_at>now()-interval '24 hours';
  if today_count>=50 then raise exception 'daily_limit'; end if;
  perform public.ed_voice_cleanup();
  insert into public.ed_voice_replies(post_id,user_id,display_name,avatar_url,kind,body,audio_path)
    values(p_post,uid,public.ed_voice_display_name(),public.ed_voice_avatar_url(),
      case when p_kind='voice' then 'voice' else 'text' end,
      case when p_kind='voice' then null else left(trim(p_body),1000) end,
      case when p_kind='voice' then p_audio_path end)
    returning id into new_id;
  if owner<>uid then
    insert into public.ed_voice_notifications(user_id,actor_id,actor_name,actor_avatar_url,type,post_id,reply_id)
    values(owner,uid,public.ed_voice_display_name(),public.ed_voice_avatar_url(),'reply',p_post,new_id);
  end if;
  return jsonb_build_object('ok',true,'id',new_id);
end $$;

drop function if exists public.ed_voice_toggle_like(uuid);
create or replace function public.ed_voice_toggle_like(p_post uuid)
returns jsonb language plpgsql security definer set search_path=public as $$
declare uid uuid:=auth.uid(); owner uuid; liked boolean; cnt int;
begin
  if uid is null then raise exception 'login_required'; end if;
  if not public.ed_can_view_post(p_post,uid) then
    raise exception 'not_found'; end if;
  select user_id into owner from public.ed_voice_posts
   where id=p_post and status='published';
  if owner is null then raise exception 'not_found'; end if;
  delete from public.ed_voice_likes where post_id=p_post and user_id=uid;
  if found then
    liked:=false;
    delete from public.ed_voice_notifications
     where type='like' and post_id=p_post and actor_id=uid;
  else
    insert into public.ed_voice_likes(post_id,user_id) values(p_post,uid)
      on conflict do nothing;
    liked:=true;
    if owner<>uid then
      insert into public.ed_voice_notifications(user_id,actor_id,actor_name,actor_avatar_url,type,post_id)
      values(owner,uid,public.ed_voice_display_name(),public.ed_voice_avatar_url(),'like',p_post)
      on conflict(user_id,actor_id,post_id) where type='like'
      do update set is_read=false,created_at=now(),
                    actor_name=excluded.actor_name,actor_avatar_url=excluded.actor_avatar_url;
    end if;
  end if;
  select count(*) into cnt from public.ed_voice_likes where post_id=p_post;
  return jsonb_build_object('ok',true,'liked',liked,'like_count',cnt);
end $$;

-- notifications: include social types (post may be null)
drop function if exists public.ed_voice_notifications_list(int);
create or replace function public.ed_voice_notifications_list(p_limit int default 30)
returns jsonb language plpgsql stable security definer set search_path=public as $$
declare uid uuid:=auth.uid();
begin
  if uid is null then raise exception 'login_required'; end if;
  return jsonb_build_object(
    'unread',(select count(*) from public.ed_voice_notifications
               where user_id=uid and not is_read),
    'items',coalesce((select jsonb_agg(row_to_json(t)) from (
      select n.id,n.actor_id,n.actor_name,n.actor_avatar_url,n.type,
             n.post_id,n.reply_id,n.is_read,n.created_at,
             left(coalesce(p.body,p.lesson_title,p.prompt,''),120) as post_snippet
        from public.ed_voice_notifications n
        left join public.ed_voice_posts p on p.id=n.post_id
       where n.user_id=uid
       order by n.created_at desc
       limit least(greatest(coalesce(p_limit,30),1),50)) t),'[]'::jsonb));
end $$;

-- friend achievement notifications (awards + certificates)
create or replace function public.ed_notify_friends_of(p_who uuid)
returns void language plpgsql security definer set search_path=public as $$
begin
  insert into public.ed_voice_notifications
    (user_id,actor_id,actor_name,actor_avatar_url,type,post_id)
  select f.other,p_who,public.ed_current_display_name(p_who),
         public.ed_social_avatar(p_who),'friend_achievement',null
    from (select case when user_low=p_who then user_high else user_low end as other
            from public.ed_friendships
           where user_low=p_who or user_high=p_who) f
   where not public.ed_blocked_either(p_who,f.other);
exception when others then null;
end $$;
create or replace function public.ed_award_notify_friends()
returns trigger language plpgsql security definer set search_path=public as $$
begin perform public.ed_notify_friends_of(new.user_id); return new; end $$;
create or replace function public.ed_certificate_notify_friends()
returns trigger language plpgsql security definer set search_path=public as $$
begin perform public.ed_notify_friends_of(new.owner); return new; end $$;
drop trigger if exists ed_awards_notify_friends on public.ed_awards;
create trigger ed_awards_notify_friends
  after insert on public.ed_awards
  for each row execute function public.ed_award_notify_friends();
drop trigger if exists ed_certificates_notify_friends on public.ed_certificates;
create trigger ed_certificates_notify_friends
  after insert on public.ed_certificates
  for each row execute function public.ed_certificate_notify_friends();

-- storage: friends-only audio cannot be signed/read by non-friends,
-- even with a direct path. Owner and admin keep access; replies follow
-- their parent post visibility.
create or replace function public.ed_can_read_voice_file(p_name text)
returns boolean language sql stable security definer set search_path=public as $$
  select exists(select 1 from public.ed_voice_posts p
                 where p.audio_path=p_name
                   and public.ed_can_view_post(p.id,auth.uid()))
      or exists(select 1 from public.ed_voice_replies r
                 where r.audio_path=p_name
                   and public.ed_can_view_post(r.post_id,auth.uid()));
$$;
revoke all on function public.ed_can_read_voice_file(text) from public,anon;
grant execute on function public.ed_can_read_voice_file(text) to authenticated;
drop policy if exists ed_voice_storage_select_auth on storage.objects;
drop policy if exists ed_voice_storage_select_social on storage.objects;
create policy ed_voice_storage_select_social on storage.objects
  for select to authenticated
  using(bucket_id='student-voices'
    and ((storage.foldername(name))[1]=auth.uid()::text
      or public.ed_is_admin()
      or public.ed_can_read_voice_file(name)));

-- ---------- grants ----------
revoke all on function public.ed_are_friends(uuid,uuid) from public,anon,authenticated;
revoke all on function public.ed_blocked_either(uuid,uuid) from public,anon,authenticated;
revoke all on function public.ed_can_view_post(uuid,uuid) from public,anon;
-- storage RLS policy evaluates this as the signed-in user
grant execute on function public.ed_can_view_post(uuid,uuid) to authenticated;
revoke all on function public.ed_social_avatar(uuid) from public,anon,authenticated;
revoke all on function public.ed_ensure_social_profile(uuid) from public,anon,authenticated;
grant execute on function public.ed_ensure_social_profile(uuid) to service_role;
revoke all on function public.ed_social_card(uuid,uuid) from public,anon,authenticated;
revoke all on function public.ed_social_search(text) from public,anon;
revoke all on function public.ed_social_profile(uuid) from public,anon;
revoke all on function public.ed_social_update_profile(text,text,text,text,text,boolean) from public,anon;
revoke all on function public.ed_friend_request_send(uuid) from public,anon;
revoke all on function public.ed_friend_request_respond(uuid,boolean) from public,anon;
revoke all on function public.ed_friend_request_cancel(uuid) from public,anon;
revoke all on function public.ed_friend_requests_list() from public,anon;
revoke all on function public.ed_friends_list() from public,anon;
revoke all on function public.ed_friend_remove(uuid) from public,anon;
revoke all on function public.ed_user_block(uuid,boolean) from public,anon;
revoke all on function public.ed_user_report(uuid,text) from public,anon;
revoke all on function public.ed_voice_publish(text,text,text,text,text,text,text,int,text,text) from public,anon;
revoke all on function public.ed_voice_set_audience(uuid,text) from public,anon;
grant execute on function public.ed_social_search(text) to authenticated;
grant execute on function public.ed_social_profile(uuid) to authenticated;
grant execute on function public.ed_social_update_profile(text,text,text,text,text,boolean) to authenticated;
grant execute on function public.ed_friend_request_send(uuid) to authenticated;
grant execute on function public.ed_friend_request_respond(uuid,boolean) to authenticated;
grant execute on function public.ed_friend_request_cancel(uuid) to authenticated;
grant execute on function public.ed_friend_requests_list() to authenticated;
grant execute on function public.ed_friends_list() to authenticated;
grant execute on function public.ed_friend_remove(uuid) to authenticated;
grant execute on function public.ed_user_block(uuid,boolean) to authenticated;
grant execute on function public.ed_user_report(uuid,text) to authenticated;
grant execute on function public.ed_voice_publish(text,text,text,text,text,text,text,int,text,text) to authenticated;
grant execute on function public.ed_voice_set_audience(uuid,text) to authenticated;
-- Legacy alias: older deployed builds call ed_search_users(p_q);
-- canonical name is ed_social_search(p_q) above. Same body, same grant.
create or replace function public.ed_search_users(p_q text)
returns jsonb language sql security definer set search_path=public as $$
  select public.ed_social_search(p_q);
$$;
revoke all on function public.ed_search_users(text) from public,anon;
grant execute on function public.ed_search_users(text) to authenticated;
-- Grants for the community RPCs redefined above (drop+recreate loses
-- the grants the earlier community migration gave them).
revoke all on function public.ed_voice_feed(text,int) from public,anon;
revoke all on function public.ed_voice_post(uuid) from public,anon;
revoke all on function public.ed_voice_replies_list(uuid) from public,anon;
revoke all on function public.ed_voice_reply(uuid,text,text,text) from public,anon;
revoke all on function public.ed_voice_toggle_like(uuid) from public,anon;
revoke all on function public.ed_voice_notifications_list(int) from public,anon;
grant execute on function public.ed_voice_feed(text,int) to authenticated;
grant execute on function public.ed_voice_post(uuid) to authenticated;
grant execute on function public.ed_voice_replies_list(uuid) to authenticated;
grant execute on function public.ed_voice_reply(uuid,text,text,text) to authenticated;
grant execute on function public.ed_voice_toggle_like(uuid) to authenticated;
grant execute on function public.ed_voice_notifications_list(int) to authenticated;
notify pgrst,'reload schema';
