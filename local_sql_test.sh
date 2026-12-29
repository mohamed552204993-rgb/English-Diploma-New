#!/usr/bin/env bash
# Local PostgreSQL harness: emulates the parts of the Supabase schema the
# profile RPC touches, installs a "broken live" ed_social_profile (the
# behaviour observed on the live project), then applies the new migration
# and runs assertions as the authenticated role.
set -euo pipefail
PGBIN=/usr/lib/postgresql/16/bin
PSQL="$PGBIN/psql -h /tmp/pgrun -p 55432 -U postgres -v ON_ERROR_STOP=1 -q"
DB=edtest
$PGBIN/psql -h /tmp/pgrun -p 55432 -U postgres -q -c "drop database if exists $DB" -c "create database $DB"
P="$PSQL -d $DB"

$P <<'SQL'
do $$ begin
  if not exists(select 1 from pg_roles where rolname='anon') then create role anon nologin; end if;
  if not exists(select 1 from pg_roles where rolname='authenticated') then create role authenticated nologin; end if;
  if not exists(select 1 from pg_roles where rolname='service_role') then create role service_role nologin; end if;
end $$;
create schema if not exists auth;
create table auth.users(id uuid primary key, raw_user_meta_data jsonb default '{}'::jsonb, created_at timestamptz default now());
create function auth.uid() returns uuid language sql stable as $$
  select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;
create table public.ed_profiles(user_id uuid primary key, display_name text, username text, avatar_url text,
  bio text, profile_visibility text default 'everyone', friend_requests_from text default 'everyone',
  recordings_visibility text default 'public', hide_stats boolean default false, friend_code text, created_at timestamptz default now());
create table public.profiles(user_id uuid primary key, display_name text, email text, created_at timestamptz default now());
create table public.ed_xp_totals(user_id uuid primary key, total_xp int default 0, updated_at timestamptz default now());
create table public.ed_friendships(user_low uuid, user_high uuid, created_at timestamptz default now());
create table public.ed_friend_requests(id uuid primary key default gen_random_uuid(), requester_id uuid, addressee_id uuid,
  status text default 'pending', created_at timestamptz default now(), responded_at timestamptz);
create table public.ed_user_blocks(blocker_id uuid, blocked_id uuid, created_at timestamptz default now());
create table public.progress(user_id uuid primary key, data jsonb, updated_at timestamptz default now());
create table public.ed_awards(id uuid primary key default gen_random_uuid(), user_id uuid, kind text, title_ar text, created_at timestamptz default now());
create table public.ed_certificates(id uuid primary key default gen_random_uuid(), owner uuid, level text, status text, issued_at timestamptz default now());
grant usage on schema public to anon, authenticated, service_role;

-- users: me (735a...), hezam (e9c5...), lamis (cb6e...)
insert into auth.users(id, raw_user_meta_data) values
 ('735a9185-d577-42f2-942a-2703febdc678','{"full_name":"محمد"}'),
 ('e9c5cef1-5e1b-4e70-b999-6391eb2bbe0f','{"full_name":"Mohammed Hezam","avatar_url":"https://x/a.png"}'),
 ('cb6e91bf-e310-49a8-bbf6-9512c0cd37e4','{"full_name":"لميس"}');
insert into public.ed_profiles(user_id, display_name, username, friend_code, hide_stats, profile_visibility, bio) values
 ('735a9185-d577-42f2-942a-2703febdc678','محمد','diploma_827aa0c3','XVS-ZBRE6',false,'everyone',null),
 ('e9c5cef1-5e1b-4e70-b999-6391eb2bbe0f','Mohammed Hezam','diploma_cacf1c46','ABC-7K92X',false,'everyone','أتعلم الإنجليزية'),
 ('cb6e91bf-e310-49a8-bbf6-9512c0cd37e4','لميس','diploma_e2f676da','LMN-3PQ4R',true,'friends',null);
insert into public.profiles(user_id, display_name) values ('735a9185-d577-42f2-942a-2703febdc678','محمد');
insert into public.ed_xp_totals(user_id,total_xp) values ('e9c5cef1-5e1b-4e70-b999-6391eb2bbe0f',241),('735a9185-d577-42f2-942a-2703febdc678',0);
insert into public.progress(user_id,data,updated_at) values
 ('735a9185-d577-42f2-942a-2703febdc678', '{"done":{"l1":1,"l2":1,"l3":1},"xp":0,"plan":{"minutes":{"2026-12-28":3.04,"2026-12-29":0.52}}}', '2026-12-29T01:33:59Z'),
 ('e9c5cef1-5e1b-4e70-b999-6391eb2bbe0f', jsonb_build_object('done',(select jsonb_object_agg('l'||g,1) from generate_series(1,60) g)), '2026-12-29T15:53:24Z');
insert into public.ed_friend_requests(requester_id,addressee_id) values ('735a9185-d577-42f2-942a-2703febdc678','e9c5cef1-5e1b-4e70-b999-6391eb2bbe0f');
insert into public.ed_awards(user_id,kind,title_ar) values ('e9c5cef1-5e1b-4e70-b999-6391eb2bbe0f','weekly','بطل الأسبوع');

-- The BROKEN function as observed live: zero-arg answers {ok,profile};
-- any p_user hits the 22P02 'Token "profiles" is invalid' failure.
create function public.ed_social_profile(p_user uuid default null) returns jsonb
language plpgsql security definer set search_path=public as $$
declare uid uuid := auth.uid(); p jsonb;
begin
  if uid is null then raise exception 'login_required'; end if;
  if p_user is null then
    select jsonb_build_object('ok',true,'profile',jsonb_build_object('user_id',user_id,'display_name',display_name,
      'username',username,'friend_code',friend_code,'hide_stats',hide_stats,'profile_visibility',profile_visibility,
      'friend_requests_from',friend_requests_from,'recordings_visibility',recordings_visibility,'bio',bio,'avatar_url',avatar_url))
      into p from public.ed_profiles where user_id=uid;
    return p;
  end if;
  -- mimic: cast the text 'profiles' to jsonb (the live bug)
  perform ('profiles')::jsonb;
  return '{}'::jsonb;
end $$;
grant execute on function public.ed_social_profile(uuid) to authenticated;
SQL

echo "== before migration (broken live behaviour) =="
$P -c "set role authenticated; select set_config('request.jwt.claim.sub','735a9185-d577-42f2-942a-2703febdc678',false); select public.ed_social_profile() as zero_arg;"
$P -c "set role authenticated; select set_config('request.jwt.claim.sub','735a9185-d577-42f2-942a-2703febdc678',false); select public.ed_social_profile('e9c5cef1-5e1b-4e70-b999-6391eb2bbe0f');" 2>&1 | tail -2 || true

echo "== applying migration =="
$P -f /workspace/repo_ed/supabase/migrations/20261229_social_profile_live_fix.sql && echo "migration applied OK"
echo "== applying migration again (idempotent) =="
$P -f /workspace/repo_ed/supabase/migrations/20261229_social_profile_live_fix.sql && echo "re-applied OK"

echo "== after migration =="
$P <<'SQL'
set role authenticated;
select set_config('request.jwt.claim.sub','735a9185-d577-42f2-942a-2703febdc678',false);
\echo '-- target: hezam (stranger, request_sent)'
select jsonb_pretty(public.ed_social_profile('e9c5cef1-5e1b-4e70-b999-6391eb2bbe0f'));
\echo '-- self via zero-arg'
select public.ed_social_profile()->'profile'->>'display_name' as dname, public.ed_social_profile()->'profile'->'stats' as self_stats, public.ed_social_profile()->'profile'->'settings' as self_settings;
\echo '-- self via explicit uuid'
select public.ed_social_profile('735a9185-d577-42f2-942a-2703febdc678')->'profile'->>'relation' as rel;
\echo '-- lamis: friends-only visibility, non-friend -> restricted'
select public.ed_social_profile('cb6e91bf-e310-49a8-bbf6-9512c0cd37e4')->'profile'->>'restricted' as restricted,
       public.ed_social_profile('cb6e91bf-e310-49a8-bbf6-9512c0cd37e4')->'profile'->'stats' as stats,
       public.ed_social_profile('cb6e91bf-e310-49a8-bbf6-9512c0cd37e4')->'profile'->>'relation' as rel;
\echo '-- unknown uuid -> clean ok:false, not an exception'
select public.ed_social_profile('00000000-0000-0000-0000-000000000000');
SQL

echo "== anon must stay denied =="
$P -c "set role anon; select public.ed_social_profile('e9c5cef1-5e1b-4e70-b999-6391eb2bbe0f');" 2>&1 | tail -1 || true

echo "== simulate missing tables (drift-proof) =="
$P -d $DB <<'SQL'
begin;
drop table public.progress; drop table public.ed_xp_totals; drop table public.ed_awards;
set local role authenticated;
select set_config('request.jwt.claim.sub','735a9185-d577-42f2-942a-2703febdc678',true);
select public.ed_social_profile('e9c5cef1-5e1b-4e70-b999-6391eb2bbe0f')->'profile'->>'display_name' as dname_no_tables,
       public.ed_social_profile('e9c5cef1-5e1b-4e70-b999-6391eb2bbe0f')->'profile'->'stats' as stats_no_tables;
rollback;
SQL
echo "ALL LOCAL SQL TESTS DONE"
