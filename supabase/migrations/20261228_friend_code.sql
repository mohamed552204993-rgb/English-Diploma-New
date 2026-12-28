-- Friend code + code lookup + friend suggestions (رمز الصداقة واقتراح
-- الأصدقاء), Mohammed 2026-12-28. Additive only: one new column on
-- ed_profiles, one rate-limit table, three new RPCs. Existing social
-- tables/functions/UI are untouched. friend_code is SEPARATE from
-- profiles.referral_code (invite rewards) so the two never mix.
-- Format ABC-7K92X: 3 letters + 5 symbols from an alphabet without
-- look-alikes (no I, L, O, 0, 1). Generated server-side once, stable
-- forever, collision-retried, backfilled for current users.
-- No email/phone is ever returned. Idempotent.
-- (gen_random_uuid() is core PostgreSQL; no extension needed.)

-- ---------- self-healing profile/social shape (mirrors 20261227_social) ----------
create table if not exists public.ed_profiles(
  user_id uuid primary key references auth.users(id) on delete cascade,
  display_name text not null default 'طالب',
  updated_at timestamptz not null default now());
alter table public.ed_profiles add column if not exists display_name text;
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
alter table public.ed_profiles add column if not exists friend_code text;

create table if not exists public.ed_friend_requests(
  id uuid primary key default gen_random_uuid(),
  requester_id uuid not null references auth.users(id) on delete cascade,
  addressee_id uuid not null references auth.users(id) on delete cascade,
  status text not null default 'pending'
    check(status in('pending','accepted','rejected','cancelled')),
  created_at timestamptz not null default now(),
  responded_at timestamptz,
  check(requester_id<>addressee_id));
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

-- Divergent live columns that are NOT NULL without defaults would break
-- profile inserts below; give the known ones defaults (as social did).
do $$
declare c text; d text;
begin
  foreach c in array array['xp','level','streak','created_at','hide_stats',
                           'name_changes','updated_at'] loop
    if exists(select 1 from information_schema.columns
               where table_schema='public' and table_name='ed_profiles'
                 and column_name=c) then
      d:=case c when 'xp' then '0' when 'streak' then '0'
                when 'name_changes' then '0'
                when 'level' then '''A1''' when 'hide_stats' then 'false'
                else 'now()' end;
      execute format('alter table public.ed_profiles alter column %I set default %s',c,d);
      execute format('update public.ed_profiles set %I=%s where %I is null',c,d,c);
    end if;
  end loop;
end $$;

-- Normalise privacy values, drop invalid/duplicate codes before the
-- unique index (regenerated below / on next use).
update public.ed_profiles set
  friend_requests_from=case when friend_requests_from in('everyone','nobody')
    then friend_requests_from else 'everyone' end,
  profile_visibility=case when profile_visibility in('everyone','friends')
    then profile_visibility else 'everyone' end,
  hide_stats=coalesce(hide_stats,false),
  friend_code=case when friend_code ~
      '^[ABCDEFGHJKMNPQRSTUVWXYZ]{3}-[ABCDEFGHJKMNPQRSTUVWXYZ23456789]{5}$'
    then friend_code else null end;
update public.ed_profiles a set friend_code=null
 where a.friend_code is not null and exists(
   select 1 from public.ed_profiles b
    where b.friend_code=a.friend_code and b.ctid<a.ctid);
create unique index if not exists ed_profiles_user_id_uidx
  on public.ed_profiles(user_id);
create unique index if not exists ed_profiles_friend_code_uidx
  on public.ed_profiles(friend_code) where friend_code is not null;
do $$ begin
  if not exists(select 1 from pg_constraint
                 where conname='ed_profiles_friend_code_format') then
    alter table public.ed_profiles
      add constraint ed_profiles_friend_code_format
      check(friend_code is null or friend_code ~
        '^[ABCDEFGHJKMNPQRSTUVWXYZ]{3}-[ABCDEFGHJKMNPQRSTUVWXYZ23456789]{5}$');
  end if;
end $$;
alter table public.ed_profiles enable row level security;
revoke all on public.ed_profiles from anon,authenticated;
grant all on public.ed_profiles to service_role;

-- ---------- rate-limit log for code lookups (anti-enumeration) ----------
create table if not exists public.ed_friend_code_lookups(
  user_id uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now());
create index if not exists ed_friend_code_lookups_idx
  on public.ed_friend_code_lookups(user_id,created_at desc);
alter table public.ed_friend_code_lookups enable row level security;
revoke all on public.ed_friend_code_lookups from anon,authenticated;
grant all on public.ed_friend_code_lookups to service_role;

-- ---------- helpers (self-contained: live social helpers diverged) ----------
create or replace function public.ed_friend_code_candidate()
returns text language plpgsql volatile security definer
set search_path=public as $$
declare letters constant text:='ABCDEFGHJKMNPQRSTUVWXYZ';
        symbols constant text:='ABCDEFGHJKMNPQRSTUVWXYZ23456789';
        out text:=''; i int;
begin
  for i in 1..3 loop
    out:=out||substr(letters,1+floor(random()*length(letters))::int,1);
  end loop;
  out:=out||'-';
  for i in 1..5 loop
    out:=out||substr(symbols,1+floor(random()*length(symbols))::int,1);
  end loop;
  return out;
end $$;

-- Ensure the profile row exists and owns a stable friend code.
-- Returns the code. Collision-safe: unique index + retry loop.
create or replace function public.ed_ensure_friend_code(p_uid uuid)
returns text language plpgsql security definer set search_path=public as $$
declare code text; n int:=0;
begin
  insert into public.ed_profiles(user_id,display_name)
  values(p_uid,coalesce(
    nullif(trim((select raw_user_meta_data->>'full_name'
                   from auth.users where id=p_uid)),''),
    nullif(trim((select raw_user_meta_data->>'name'
                   from auth.users where id=p_uid)),''),
    'طالب'))
  on conflict(user_id) do nothing;
  select friend_code into code from public.ed_profiles where user_id=p_uid;
  if code is not null then return code; end if;
  while n<50 loop
    n:=n+1;
    begin
      update public.ed_profiles
         set friend_code=public.ed_friend_code_candidate()
       where user_id=p_uid and friend_code is null
       returning friend_code into code;
      if code is not null then return code; end if;
      -- lost a race: another session set it first
      select friend_code into code from public.ed_profiles where user_id=p_uid;
      if code is not null then return code; end if;
    exception when unique_violation then
      code:=null; -- candidate collided; retry with a fresh one
    end;
  end loop;
  raise exception 'friend_code_generation_failed';
end $$;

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

-- Card shape mirrors ed_social_card + level/last_active_at as rendered
-- by the existing friends/search UI. Never includes email/phone/code.
create or replace function public.ed_friend_card(p_uid uuid,p_me uuid)
returns jsonb language plpgsql stable security definer set search_path=public as $$
declare rel text; lessons int:=0; last_active timestamptz; hide boolean;
begin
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

-- ---------- backfill: every current user gets a stable code ----------
do $$
declare u uuid;
begin
  for u in select id from auth.users loop
    perform public.ed_ensure_friend_code(u);
  end loop;
end $$;

-- ---------- RPCs ----------
drop function if exists public.ed_my_friend_code();
create or replace function public.ed_my_friend_code()
returns jsonb language plpgsql security definer set search_path=public as $$
declare uid uuid:=auth.uid();
begin
  if uid is null then raise exception 'login_required'; end if;
  return jsonb_build_object('ok',true,
    'friend_code',public.ed_ensure_friend_code(uid));
end $$;

drop function if exists public.ed_friend_code_lookup(text);
create or replace function public.ed_friend_code_lookup(p_code text)
returns jsonb language plpgsql security definer set search_path=public as $$
declare uid uuid:=auth.uid(); code text; target uuid; card jsonb;
        attempts int;
begin
  if uid is null then raise exception 'login_required'; end if;
  -- anti-enumeration: at most 30 lookups per user per hour
  delete from public.ed_friend_code_lookups
   where user_id=uid and created_at<now()-interval '1 day';
  select count(*) into attempts from public.ed_friend_code_lookups
   where user_id=uid and created_at>now()-interval '1 hour';
  -- Errors are RETURNED, not raised: a raised exception would roll
  -- back the attempt-log insert and enumeration would never be counted.
  if attempts>=30 then
    return jsonb_build_object('ok',false,'error','rate_limited');
  end if;
  insert into public.ed_friend_code_lookups(user_id) values(uid);
  code:=upper(regexp_replace(coalesce(p_code,''),'[^A-Za-z0-9]','','g'));
  if char_length(code)=8 then
    code:=substr(code,1,3)||'-'||substr(code,4,5);
  end if;
  if code !~ '^[ABCDEFGHJKMNPQRSTUVWXYZ]{3}-[ABCDEFGHJKMNPQRSTUVWXYZ23456789]{5}$'
  then return jsonb_build_object('ok',false,'error','invalid_code'); end if;
  perform public.ed_ensure_friend_code(uid);
  select user_id into target from public.ed_profiles where friend_code=code;
  -- unknown code and blocked-either-way look identical: no oracle
  if target is null
     or (target<>uid and public.ed_friends_blocked(target,uid)) then
    return jsonb_build_object('ok',false,'error','not_found');
  end if;
  card:=public.ed_friend_card(target,uid);
  -- friends-only profile: minimal card until they accept you
  if target<>uid and not public.ed_friends_are(target,uid)
     and coalesce((select profile_visibility from public.ed_profiles
                    where user_id=target),'everyone')='friends' then
    card:=jsonb_build_object(
      'user_id',card->'user_id','display_name',card->'display_name',
      'username',card->'username','avatar_url',card->'avatar_url',
      'relation',card->'relation','requests_closed',card->'requests_closed',
      'restricted',true,'level',null,'xp',0,'friends_count',0,
      'last_active_at',null);
  else
    card:=card||jsonb_build_object('restricted',false);
  end if;
  return jsonb_build_object('ok',true,'user',card);
end $$;

drop function if exists public.ed_friend_suggestions();
create or replace function public.ed_friend_suggestions()
returns jsonb language plpgsql security definer set search_path=public as $$
declare uid uuid:=auth.uid(); my_lessons int:=0; my_level text;
begin
  if uid is null then raise exception 'login_required'; end if;
  perform public.ed_ensure_friend_code(uid);
  select case when jsonb_typeof(data->'done')='object'
              then (select count(*) from jsonb_object_keys(data->'done'))
              else 0 end
    into my_lessons from public.progress where user_id=uid;
  my_lessons:=coalesce(my_lessons,0);
  my_level:=case when my_lessons>=140 then 'C2' when my_lessons>=113 then 'C1'
                 when my_lessons>=86 then 'B2' when my_lessons>=58 then 'B1'
                 when my_lessons>=28 then 'A2' else 'A1' end;
  return coalesce((select jsonb_agg(
      public.ed_friend_card(c.id,uid)||jsonb_build_object(
        'mutual_friends',c.mutual)
      order by c.mutual desc, c.same_level desc,
               c.last_active desc nulls last, c.xp desc)
    from (
      select u.id,
        (select count(*) from public.ed_friendships f1
          join public.ed_friendships f2
            on (case when f1.user_low=uid then f1.user_high else f1.user_low end)
             = (case when f2.user_low=u.id then f2.user_high else f2.user_low end)
          where (f1.user_low=uid or f1.user_high=uid)
            and (f2.user_low=u.id or f2.user_high=u.id)) as mutual,
        (case when coalesce(l.lessons,0)>=140 then 'C2'
              when coalesce(l.lessons,0)>=113 then 'C1'
              when coalesce(l.lessons,0)>=86 then 'B2'
              when coalesce(l.lessons,0)>=58 then 'B1'
              when coalesce(l.lessons,0)>=28 then 'A2'
              else 'A1' end)=my_level as same_level,
        l.updated_at as last_active,
        coalesce((select total_xp from public.ed_xp_totals
                   where user_id=u.id),0) as xp
        from auth.users u
        join public.ed_profiles p on p.user_id=u.id
        left join lateral (
          select case when jsonb_typeof(data->'done')='object'
                      then (select count(*) from jsonb_object_keys(data->'done'))
                      else 0 end as lessons, updated_at
            from public.progress where user_id=u.id) l on true
       where u.id<>uid
         and coalesce(p.friend_requests_from,'everyone')<>'nobody'
         and coalesce(p.profile_visibility,'everyone')<>'friends'
         and not public.ed_friends_are(u.id,uid)
         and not public.ed_friends_blocked(u.id,uid)
         and not exists(select 1 from public.ed_friend_requests r
                         where r.status='pending'
                           and ((r.requester_id=uid and r.addressee_id=u.id)
                             or (r.requester_id=u.id and r.addressee_id=uid)))
       order by mutual desc, same_level desc,
                last_active desc nulls last, xp desc
       limit 10) c),'[]'::jsonb);
end $$;

-- ---------- grants ----------
revoke all on function public.ed_friend_code_candidate() from public,anon,authenticated;
revoke all on function public.ed_ensure_friend_code(uuid) from public,anon,authenticated;
grant execute on function public.ed_ensure_friend_code(uuid) to service_role;
revoke all on function public.ed_friends_are(uuid,uuid) from public,anon,authenticated;
revoke all on function public.ed_friends_blocked(uuid,uuid) from public,anon,authenticated;
revoke all on function public.ed_friend_card(uuid,uuid) from public,anon,authenticated;
revoke all on function public.ed_my_friend_code() from public,anon;
revoke all on function public.ed_friend_code_lookup(text) from public,anon;
revoke all on function public.ed_friend_suggestions() from public,anon;
grant execute on function public.ed_my_friend_code() to authenticated;
grant execute on function public.ed_friend_code_lookup(text) to authenticated;
grant execute on function public.ed_friend_suggestions() to authenticated;
notify pgrst,'reload schema';
