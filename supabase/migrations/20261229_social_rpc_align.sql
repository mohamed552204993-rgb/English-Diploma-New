-- Social RPC alignment (مواءمة دوال الأصدقاء), Mohammed 2026-12-29.
-- Live probe: canonical ed_friend_request_send(p_user),
-- ed_social_profile(p_user) and ed_friend_requests_list() are missing
-- live (404 PGRST202) while divergent ed_friend_request(p_target),
-- ed_friend_respond, ed_friend_remove(p_other), ed_block_user and
-- ed_social_card(p_user) exist. The client now retries the divergent
-- names on 404; this migration additionally creates the missing
-- canonical functions so the full cycle (send -> list -> accept/
-- reject/cancel, profile, report, profile/privacy update) works
-- server-side. Additive only: no existing live function or table is
-- dropped or replaced except the canonical names created here.
-- No email/phone is ever returned. Privacy (profile_visibility,
-- hide_stats, friend_requests_from) and blocks are enforced.
-- Idempotent.

-- ---------- self-healing shape (mirrors friend-code migration) ----------
alter table public.ed_profiles add column if not exists username text;
alter table public.ed_profiles add column if not exists bio text;
alter table public.ed_profiles add column if not exists avatar_url text;
alter table public.ed_profiles add column if not exists friend_requests_from text
  not null default 'everyone';
alter table public.ed_profiles add column if not exists profile_visibility text
  not null default 'everyone';
alter table public.ed_profiles add column if not exists recordings_visibility text
  not null default 'public';
alter table public.ed_profiles add column if not exists hide_stats boolean
  not null default false;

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
  reporter_id uuid not null references auth.users(id) on delete cascade,
  reported_id uuid not null references auth.users(id) on delete cascade,
  reason text,
  created_at timestamptz not null default now(),
  primary key(reporter_id,reported_id),
  check(reporter_id<>reported_id));
alter table public.ed_friend_requests enable row level security;
alter table public.ed_friendships enable row level security;
alter table public.ed_user_blocks enable row level security;
alter table public.ed_user_reports enable row level security;
revoke all on public.ed_friend_requests from anon,authenticated;
revoke all on public.ed_friendships from anon,authenticated;
revoke all on public.ed_user_blocks from anon,authenticated;
revoke all on public.ed_user_reports from anon,authenticated;

-- Helpers (same semantics as the friend-code migration; recreated
-- identically so this file stands alone if run on a fresh project).
create or replace function public.ed_friends_are(a uuid,b uuid)
returns boolean language sql stable security definer set search_path=public as $$
  select exists(select 1 from public.ed_friendships
    where user_low=least(a,b) and user_high=greatest(a,b));
$$;
create or replace function public.ed_friends_blocked(a uuid,b uuid)
returns boolean language sql stable security definer set search_path=public as $$
  select exists(select 1 from public.ed_user_blocks
    where (blocker_id=a and blocked_id=b)
       or (blocker_id=b and blocked_id=a));
$$;
revoke all on function public.ed_friends_are(uuid,uuid) from public,anon,authenticated;
revoke all on function public.ed_friends_blocked(uuid,uuid) from public,anon,authenticated;

-- Ensure a profile row exists (username generated like friend-code).
create or replace function public.ed_align_ensure_profile(p_uid uuid)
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
  values(p_uid,coalesce(
    nullif(trim((select raw_user_meta_data->>'full_name'
                   from auth.users where id=p_uid)),''),
    nullif(trim((select raw_user_meta_data->>'name'
                   from auth.users where id=p_uid)),''),
    'طالب'),cand)
  on conflict(user_id) do update
    set username=coalesce(public.ed_profiles.username,excluded.username);
end $$;
revoke all on function public.ed_align_ensure_profile(uuid)
  from public,anon,authenticated;

-- Card: reuse ed_friend_card when present (it is live), else build the
-- same shape here. Resolved dynamically so this file never depends on
-- a helper that a divergent live schema might lack.
create or replace function public.ed_align_card(p_uid uuid,p_me uuid)
returns jsonb language plpgsql stable security definer set search_path=public as $$
declare rel text; lessons int:=0; last_active timestamptz; hide boolean;
begin
  if to_regprocedure('public.ed_friend_card(uuid,uuid)') is not null then
    return public.ed_friend_card(p_uid,p_me);
  end if;
  rel:=case
    when p_uid=p_me then 'self'
    when exists(select 1 from public.ed_user_blocks
                 where blocker_id=p_me and blocked_id=p_uid) then 'blocked_by_me'
    when public.ed_friends_are(p_uid,p_me) then 'friend'
    when exists(select 1 from public.ed_friend_requests
                 where requester_id=p_me and addressee_id=p_uid
                   and status='pending') then 'request_sent'
    when exists(select 1 from public.ed_friend_requests
                 where requester_id=p_uid and addressee_id=p_me
                   and status='pending') then 'request_received'
    else 'none' end;
  select case when jsonb_typeof(data->'done')='object'
              then (select count(*) from jsonb_object_keys(data->'done'))
              else 0 end, updated_at
    into lessons,last_active
    from public.progress where user_id=p_uid;
  lessons:=coalesce(lessons,0);
  hide:=coalesce((select hide_stats from public.ed_profiles
                   where user_id=p_uid),false) and p_uid<>p_me;
  return jsonb_build_object(
    'user_id',p_uid,
    'display_name',coalesce(
      nullif(trim((select display_name from public.ed_profiles
                    where user_id=p_uid)),''),
      nullif(trim((select raw_user_meta_data->>'full_name'
                     from auth.users where id=p_uid)),''),
      'طالب'),
    'username',(select username from public.ed_profiles where user_id=p_uid),
    'avatar_url',(select avatar_url from public.ed_profiles where user_id=p_uid),
    'relation',rel,
    'level',case when lessons>=140 then 'C2' when lessons>=113 then 'C1'
                 when lessons>=86 then 'B2' when lessons>=58 then 'B1'
                 when lessons>=28 then 'A2' else 'A1' end,
    'xp',case when hide then 0 else coalesce(
      (select total_xp from public.ed_xp_totals where user_id=p_uid),0) end,
    'friends_count',(select count(*) from public.ed_friendships
                      where user_low=p_uid or user_high=p_uid),
    'last_active_at',case when hide then null else last_active end,
    'requests_closed',coalesce(
      (select friend_requests_from from public.ed_profiles
        where user_id=p_uid),'everyone')='nobody');
end $$;
revoke all on function public.ed_align_card(uuid,uuid)
  from public,anon,authenticated;

-- Best-effort in-app notification; never blocks the social action and
-- never assumes the notifications table shape beyond the known one.
create or replace function public.ed_align_notify(
  p_to uuid,p_actor uuid,p_type text)
returns void language plpgsql security definer set search_path=public as $$
begin
  if to_regclass('public.ed_voice_notifications') is null then return; end if;
  begin
    execute 'insert into public.ed_voice_notifications
               (user_id,actor_id,actor_name,actor_avatar_url,type,post_id)
             values($1,$2,$3,$4,$5,null)'
      using p_to,p_actor,
        coalesce(nullif(trim((select display_name from public.ed_profiles
                               where user_id=p_actor)),''),'طالب'),
        (select avatar_url from public.ed_profiles where user_id=p_actor),
        p_type;
  exception when others then null;
  end;
end $$;
revoke all on function public.ed_align_notify(uuid,uuid,text)
  from public,anon,authenticated;

-- ---------- canonical RPCs the UI calls ----------
drop function if exists public.ed_friend_request_send(uuid);
create or replace function public.ed_friend_request_send(p_user uuid)
returns jsonb language plpgsql security definer set search_path=public as $$
declare uid uuid:=auth.uid(); rid uuid;
begin
  if uid is null then raise exception 'login_required'; end if;
  if p_user=uid then raise exception 'self'; end if;
  if not exists(select 1 from auth.users where id=p_user) then
    raise exception 'not_found'; end if;
  if public.ed_friends_blocked(uid,p_user) then
    raise exception 'blocked'; end if;
  if public.ed_friends_are(uid,p_user) then
    raise exception 'already_friends'; end if;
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
  perform public.ed_align_notify(p_user,uid,'friend_request');
  return jsonb_build_object('ok',true,'id',rid);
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
        'user',public.ed_align_card(r.requester_id,uid))
        order by r.created_at desc)
      from public.ed_friend_requests r
     where r.addressee_id=uid and r.status='pending'),'[]'::jsonb),
    'outgoing',coalesce((select jsonb_agg(jsonb_build_object(
        'id',r.id,'created_at',r.created_at,
        'user',public.ed_align_card(r.addressee_id,uid))
        order by r.created_at desc)
      from public.ed_friend_requests r
     where r.requester_id=uid and r.status='pending'),'[]'::jsonb));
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
  if p_accept and public.ed_friends_blocked(uid,r.requester_id) then
    raise exception 'blocked'; end if;
  update public.ed_friend_requests
     set status=case when p_accept then 'accepted' else 'rejected' end,
         responded_at=now()
   where id=p_request;
  if p_accept then
    insert into public.ed_friendships(user_low,user_high)
    values(least(uid,r.requester_id),greatest(uid,r.requester_id))
    on conflict do nothing;
    perform public.ed_align_notify(r.requester_id,uid,'friend_accept');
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

-- Canonical p_user overloads beside the live p_other ones.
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

drop function if exists public.ed_social_profile(uuid);
create or replace function public.ed_social_profile(p_user uuid default null)
returns jsonb language plpgsql security definer set search_path=public as $$
declare uid uuid:=auth.uid(); target uuid; card jsonb;
  prof public.ed_profiles; is_friend boolean; can_see boolean;
  hide boolean; lessons int:=0; xp int:=0; streak int:=0;
  lvl text:='A1'; mins jsonb; d date;
  certs jsonb:='[]'::jsonb; awards jsonb:='[]'::jsonb;
  last_active timestamptz;
begin
  if uid is null then raise exception 'login_required'; end if;
  target:=coalesce(p_user,uid);
  if not exists(select 1 from auth.users where id=target) then
    raise exception 'not_found'; end if;
  perform public.ed_align_ensure_profile(uid);
  perform public.ed_align_ensure_profile(target);
  select * into prof from public.ed_profiles where user_id=target;
  is_friend:=public.ed_friends_are(target,uid);
  can_see:=target=uid or is_friend
    or coalesce(prof.profile_visibility,'everyone')='everyone';
  if public.ed_friends_blocked(target,uid) and target<>uid then
    can_see:=false; end if;
  card:=public.ed_align_card(target,uid);
  if not can_see then
    return card||jsonb_build_object('restricted',true,
      'bio',null,'stats',null,'certificates','[]'::jsonb,
      'awards','[]'::jsonb,'joined_at',null,'last_active_at',null,
      'settings',null);
  end if;
  hide:=coalesce(prof.hide_stats,false) and target<>uid;
  select case when jsonb_typeof(data->'done')='object'
              then (select count(*) from jsonb_object_keys(data->'done'))
              else 0 end, updated_at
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
    exception when others then certs:='[]'::jsonb;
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
    exception when others then awards:='[]'::jsonb;
    end;
  end if;
  return card||jsonb_build_object(
    'restricted',false,
    'bio',prof.bio,
    'joined_at',(select created_at from auth.users where id=target),
    'last_active_at',case when hide then null else last_active end,
    'stats',case when hide then null else jsonb_build_object(
      'level',lvl,'xp',xp,'lessons_done',lessons,
      'levels_passed',jsonb_array_length(certs),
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
  perform public.ed_align_ensure_profile(uid);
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
    friend_requests_from=case
      when p_friend_requests_from in('everyone','nobody')
      then p_friend_requests_from else friend_requests_from end,
    profile_visibility=case
      when p_profile_visibility in('everyone','friends')
      then p_profile_visibility else profile_visibility end,
    recordings_visibility=case
      when p_recordings_visibility in('public','friends')
      then p_recordings_visibility else recordings_visibility end,
    hide_stats=coalesce(p_hide_stats,hide_stats),
    updated_at=now()
   where user_id=uid;
  return jsonb_build_object('ok',true)||
    (select jsonb_build_object('username',username,'bio',bio)
       from public.ed_profiles where user_id=uid);
end $$;

-- ---------- grants: signed-in students only ----------
revoke all on function public.ed_friend_request_send(uuid) from public,anon;
revoke all on function public.ed_friend_requests_list() from public,anon;
revoke all on function public.ed_friend_request_respond(uuid,boolean) from public,anon;
revoke all on function public.ed_friend_request_cancel(uuid) from public,anon;
revoke all on function public.ed_friend_remove(uuid) from public,anon;
revoke all on function public.ed_user_block(uuid,boolean) from public,anon;
revoke all on function public.ed_user_report(uuid,text) from public,anon;
revoke all on function public.ed_social_profile(uuid) from public,anon;
revoke all on function public.ed_social_update_profile(text,text,text,text,text,boolean) from public,anon;
grant execute on function public.ed_friend_request_send(uuid) to authenticated;
grant execute on function public.ed_friend_requests_list() to authenticated;
grant execute on function public.ed_friend_request_respond(uuid,boolean) to authenticated;
grant execute on function public.ed_friend_request_cancel(uuid) to authenticated;
grant execute on function public.ed_friend_remove(uuid) to authenticated;
grant execute on function public.ed_user_block(uuid,boolean) to authenticated;
grant execute on function public.ed_user_report(uuid,text) to authenticated;
grant execute on function public.ed_social_profile(uuid) to authenticated;
grant execute on function public.ed_social_update_profile(text,text,text,text,text,boolean) to authenticated;
notify pgrst,'reload schema';
