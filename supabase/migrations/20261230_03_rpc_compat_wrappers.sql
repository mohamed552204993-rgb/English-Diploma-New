-- 2026-12-30 — RPC compatibility with docs/app/index.html (seerwlfzfbiunhghynch)
-- Covers AUDIT_20261230.md §2.1 and §2.2. No change to the app is needed: every function
-- below matches the exact name and named arguments the app sends (read from index.html
-- @ 64966ce). Live probe before this migration returned PGRST202 (404) for all of them.
--
--   ed_user_report(p_user, p_reason)              index.html 22402, 22591, 32259
--   ed_friend_request_cancel(p_request)           index.html 22433
--   ed_voice_set_audience(p_post, p_audience)     index.html 22742
--   ed_buy_energy(p_pack, p_event_key)            index.html 15847
--   ed_wallet_status()                            index.html 15741
--   ed_social_update_profile(..., p_recordings_visibility)  index.html 22638
--   ed_voice_publish(..., p_audience)             index.html 22706 (fetch wrapper always adds it)

-- ---------------------------------------------------------------------------
-- 1) ed_user_report(p_user uuid, p_reason text)
-- ---------------------------------------------------------------------------
create table if not exists public.ed_user_reports (
  id uuid primary key default gen_random_uuid(),
  reporter_id uuid not null,
  reported_id uuid not null,
  reason text,
  created_at timestamptz not null default now(),
  unique (reporter_id, reported_id)
);
create index if not exists ed_user_reports_reported_idx on public.ed_user_reports (reported_id, created_at desc);

alter table public.ed_user_reports enable row level security;
revoke all on table public.ed_user_reports from public, anon, authenticated;
grant all on table public.ed_user_reports to service_role;
-- No RLS policies on purpose: only the SECURITY DEFINER function below writes, and only
-- service_role (admin tools / edge functions) can read.

create or replace function public.ed_user_report(p_user uuid, p_reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = public
as $fn$
declare
  v_uid uuid := auth.uid();
  v_recent int;
begin
  if v_uid is null then return jsonb_build_object('ok', false, 'error', 'login_required'); end if;
  if p_user is null then return jsonb_build_object('ok', false, 'error', 'invalid_user'); end if;
  if p_user = v_uid then return jsonb_build_object('ok', false, 'error', 'self_report'); end if;
  if not exists (select 1 from auth.users where id = p_user) then
    return jsonb_build_object('ok', false, 'error', 'not_found');
  end if;
  if exists (select 1 from public.ed_user_reports where reporter_id = v_uid and reported_id = p_user) then
    return jsonb_build_object('ok', true, 'duplicate', true);
  end if;
  select count(*) into v_recent from public.ed_user_reports
   where reporter_id = v_uid and created_at > now() - interval '24 hours';
  if v_recent >= 30 then return jsonb_build_object('ok', false, 'error', 'rate_limited'); end if;
  insert into public.ed_user_reports(reporter_id, reported_id, reason)
  values (v_uid, p_user, nullif(left(trim(coalesce(p_reason, '')), 300), ''))
  on conflict (reporter_id, reported_id) do nothing;
  return jsonb_build_object('ok', true);
end $fn$;

revoke execute on function public.ed_user_report(uuid, text) from public, anon;
grant execute on function public.ed_user_report(uuid, text) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 2) ed_friend_request_cancel(p_request uuid) — sender cancels own pending request
-- ---------------------------------------------------------------------------
create or replace function public.ed_friend_request_cancel(p_request uuid)
returns jsonb
language plpgsql
security definer
set search_path = public
as $fn$
declare v_uid uuid := auth.uid();
begin
  if v_uid is null then return jsonb_build_object('ok', false, 'error', 'login_required'); end if;
  delete from public.ed_friend_requests
   where id = p_request and requester_id = v_uid and status = 'pending';
  if not found then return jsonb_build_object('ok', false, 'error', 'not_found'); end if;
  return jsonb_build_object('ok', true);
end $fn$;

revoke execute on function public.ed_friend_request_cancel(uuid) from public, anon;
grant execute on function public.ed_friend_request_cancel(uuid) to authenticated;

-- ---------------------------------------------------------------------------
-- 3) Voice post audience: column + setter + publish/fetch support
-- ---------------------------------------------------------------------------
alter table public.ed_voice_posts add column if not exists audience text not null default 'public';
do $do$
begin
  if not exists (select 1 from pg_constraint
                  where conname = 'ed_voice_posts_audience_check'
                    and conrelid = 'public.ed_voice_posts'::regclass) then
    alter table public.ed_voice_posts
      add constraint ed_voice_posts_audience_check check (audience in ('public', 'friends'));
  end if;
end $do$;

create or replace function public.ed_voice_set_audience(p_post uuid, p_audience text)
returns jsonb
language plpgsql
security definer
set search_path = public
as $fn$
declare
  v_uid uuid := auth.uid();
  v_aud text := lower(trim(coalesce(p_audience, '')));
begin
  if v_uid is null then return jsonb_build_object('ok', false, 'error', 'login_required'); end if;
  if v_aud not in ('public', 'friends') then
    return jsonb_build_object('ok', false, 'error', 'invalid_audience');
  end if;
  update public.ed_voice_posts set audience = v_aud where id = p_post and user_id = v_uid;
  if not found then return jsonb_build_object('ok', false, 'error', 'not_found'); end if;
  return jsonb_build_object('ok', true, 'audience', v_aud);
end $fn$;

revoke execute on function public.ed_voice_set_audience(uuid, text) from public, anon;
grant execute on function public.ed_voice_set_audience(uuid, text) to authenticated;

-- ed_voice_publish: the app's fetch wrapper always adds p_audience (index.html 22706), so the
-- old 9-argument version answered PGRST202 and publishing a recording failed. p_audience is
-- added with a default; when it is empty/invalid the author's saved recordings_visibility is
-- used (the label in the app says "default when publishing").
drop function if exists public.ed_voice_publish(text, text, text, text, text, text, text, integer, text);

create function public.ed_voice_publish(
  p_audio_path text,
  p_level text,
  p_lesson_id text,
  p_lesson_title text,
  p_kind text,
  p_prompt text,
  p_transcript text,
  p_duration_sec integer,
  p_body text default null,
  p_audience text default null)
returns jsonb
language plpgsql
security definer
set search_path = public
as $fn$
declare
  uid uuid := auth.uid();
  new_id uuid;
  today_count int;
  k text := case when p_kind in ('shadow', 'community') then p_kind else 'answer' end;
  aud text;
begin
  if uid is null then raise exception 'login_required'; end if;
  if p_audio_path is not null and (split_part(p_audio_path, '/', 1) <> uid::text
     or p_audio_path like '%..%') then raise exception 'bad_path'; end if;
  if p_audio_path is null and (k <> 'community'
     or length(trim(coalesce(p_body, ''))) = 0) then raise exception 'empty_post'; end if;
  select count(*) into today_count from public.ed_voice_posts
    where user_id = uid and created_at > now() - interval '24 hours';
  if today_count >= 10 then raise exception 'daily_limit'; end if;
  aud := lower(trim(coalesce(p_audience, '')));
  if aud not in ('public', 'friends') then
    aud := coalesce((select recordings_visibility from public.ed_profiles where user_id = uid), 'public');
  end if;
  if aud not in ('public', 'friends') then aud := 'public'; end if;
  perform public.ed_voice_cleanup();
  insert into public.ed_voice_posts(user_id, display_name, avatar_url, level, lesson_id,
      lesson_title, kind, prompt, transcript, body, audio_path, duration_sec, audience)
    values (uid, public.ed_voice_display_name(), public.ed_voice_avatar_url(),
      case when p_level in ('A1', 'A2', 'B1', 'B2', 'C1', 'C2') then p_level else 'A1' end,
      left(p_lesson_id, 80), left(p_lesson_title, 160), k,
      left(p_prompt, 600), left(p_transcript, 1000),
      nullif(left(trim(coalesce(p_body, '')), 1000), ''),
      p_audio_path,
      case when p_duration_sec between 1 and 300 then p_duration_sec end,
      aud)
    returning id into new_id;
  return jsonb_build_object('ok', true, 'id', new_id, 'audience', aud);
end $fn$;

revoke execute on function public.ed_voice_publish(text, text, text, text, text, text, text, integer, text, text) from public, anon;
grant execute on function public.ed_voice_publish(text, text, text, text, text, text, text, integer, text, text) to authenticated;

-- Feed: return the audience flag and hide friends-only recordings from non-friends.
create or replace function public.ed_voice_feed(p_level text default null, p_limit integer default 30)
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $fn$
declare uid uuid := auth.uid();
begin
  if uid is null then raise exception 'login_required'; end if;
  return jsonb_build_object('is_admin', public.ed_is_admin(),
    'posts', coalesce((select jsonb_agg(row_to_json(t)) from (
      select p.id, p.display_name, p.avatar_url, p.level, p.lesson_title, p.kind,
             p.prompt, p.transcript, p.body, p.audio_path, p.duration_sec, p.created_at,
             p.audience,
             (p.user_id = uid) as mine,
             (select count(*) from public.ed_voice_replies r where r.post_id = p.id) as reply_count,
             (select count(*) from public.ed_voice_likes l where l.post_id = p.id) as like_count,
             exists(select 1 from public.ed_voice_likes l
                     where l.post_id = p.id and l.user_id = uid) as liked_by_me
        from public.ed_voice_posts p
       where p.status = 'published' and p.created_at > now() - interval '30 days'
         and (p_level is null or p_level = '' or p.level = p_level)
         and (p.audience = 'public' or p.user_id = uid or public.ed_are_friends(uid, p.user_id))
       order by p.created_at desc
       limit least(greatest(coalesce(p_limit, 30), 1), 50)) t), '[]'::jsonb));
end $fn$;

create or replace function public.ed_voice_post(p_post uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $fn$
declare uid uuid := auth.uid(); row jsonb;
begin
  if uid is null then raise exception 'login_required'; end if;
  select row_to_json(t) into row from (
    select p.id, p.display_name, p.avatar_url, p.level, p.lesson_title, p.kind, p.prompt,
           p.transcript, p.body, p.audio_path, p.duration_sec, p.created_at, p.status,
           p.audience,
           (p.user_id = uid) as mine,
           (select count(*) from public.ed_voice_replies r where r.post_id = p.id) as reply_count,
           (select count(*) from public.ed_voice_likes l where l.post_id = p.id) as like_count,
           exists(select 1 from public.ed_voice_likes l
                   where l.post_id = p.id and l.user_id = uid) as liked_by_me
      from public.ed_voice_posts p
     where p.id = p_post and p.created_at > now() - interval '30 days'
       and (p.status = 'published' or p.user_id = uid or public.ed_is_admin())
       and (p.audience = 'public' or p.user_id = uid or public.ed_is_admin()
            or public.ed_are_friends(uid, p.user_id))) t;
  if row is null then raise exception 'not_found'; end if;
  return row;
end $fn$;

create or replace function public.ed_voice_admin_list()
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $fn$
begin
  if not public.ed_is_admin() then raise exception 'forbidden'; end if;
  return coalesce((select jsonb_agg(row_to_json(t)) from (
    select p.id, p.display_name, p.avatar_url, p.level, p.lesson_title, p.kind, p.prompt,
           p.transcript, p.body, p.audio_path, p.duration_sec, p.created_at, p.status,
           p.report_count, p.audience, false as mine,
           (select count(*) from public.ed_voice_replies r where r.post_id = p.id) as reply_count,
           (select count(*) from public.ed_voice_likes l where l.post_id = p.id) as like_count,
           false as liked_by_me
      from public.ed_voice_posts p
     where p.status = 'hidden' or p.report_count > 0
     order by p.report_count desc, p.created_at desc limit 100) t), '[]'::jsonb);
end $fn$;

-- ---------------------------------------------------------------------------
-- 4) ed_wallet_status() / ed_buy_energy(p_pack, p_event_key) — wrappers over the live wallet
-- ---------------------------------------------------------------------------
-- Live energy model (ed_wallets): max 5 energy, ed_refill_with_gems() costs 5 gems and fills
-- energy to 5. These wrappers keep that behaviour exactly; they only expose the names the app
-- calls. p_pack / p_event_key are accepted for signature compatibility and ignored.
create or replace function public.ed_wallet_status()
returns jsonb
language plpgsql
security definer
set search_path = public
as $fn$
begin
  return public.ed_get_wallet();
end $fn$;

revoke execute on function public.ed_wallet_status() from public, anon;
grant execute on function public.ed_wallet_status() to authenticated;

create or replace function public.ed_buy_energy(p_pack integer default null, p_event_key text default null)
returns jsonb
language plpgsql
security definer
set search_path = public
as $fn$
declare
  uid uuid := auth.uid();
  w public.ed_wallets;
  st jsonb;
  res jsonb;
begin
  if uid is null then return jsonb_build_object('ok', false, 'error', 'not_authenticated'); end if;
  w := public.ed_wallet_touch(uid);
  st := public.ed_wallet_state(uid, w);
  -- Do not charge gems when energy is already full (the app shows "energy almost full").
  if w.energy >= coalesce((st ->> 'max_energy')::int, 5) then
    return st || jsonb_build_object('ok', false, 'error', 'energy_full');
  end if;
  res := public.ed_refill_with_gems();
  return res || jsonb_build_object('ok', coalesce((res ->> 'refilled')::boolean, false));
end $fn$;

revoke execute on function public.ed_buy_energy(integer, text) from public, anon;
grant execute on function public.ed_buy_energy(integer, text) to authenticated;

-- ---------------------------------------------------------------------------
-- 5) ed_social_update_profile — add p_recordings_visibility (privacy save was failing PGRST202)
-- ---------------------------------------------------------------------------
drop function if exists public.ed_social_update_profile(text, text, text, text, text, boolean);

create function public.ed_social_update_profile(
  p_display_name text default null,
  p_username text default null,
  p_bio text default null,
  p_friend_requests_from text default null,
  p_profile_visibility text default null,
  p_hide_stats boolean default null,
  p_recordings_visibility text default null)
returns jsonb
language plpgsql
security definer
set search_path = public
as $fn$
declare uid uuid := auth.uid(); uname text;
begin
  if uid is null then return jsonb_build_object('ok', false, 'error', 'login_required'); end if;
  perform public.ed_social_ensure_profile(uid);
  if p_display_name is not null
     and (char_length(trim(p_display_name)) < 2
          or char_length(trim(p_display_name)) > 40) then
    return jsonb_build_object('ok', false, 'error', 'invalid_name');
  end if;
  if p_bio is not null and char_length(p_bio) > 160 then
    return jsonb_build_object('ok', false, 'error', 'invalid_bio');
  end if;
  if p_friend_requests_from is not null
     and p_friend_requests_from not in ('everyone', 'nobody') then
    return jsonb_build_object('ok', false, 'error', 'invalid_setting');
  end if;
  if p_profile_visibility is not null
     and p_profile_visibility not in ('everyone', 'friends') then
    return jsonb_build_object('ok', false, 'error', 'invalid_setting');
  end if;
  if p_recordings_visibility is not null
     and p_recordings_visibility not in ('public', 'friends') then
    return jsonb_build_object('ok', false, 'error', 'invalid_setting');
  end if;
  uname := nullif(lower(trim(coalesce(p_username, ''))), '');
  if p_username is not null and uname is not null
     and uname !~ '^[a-z0-9_.]{3,24}$' then
    return jsonb_build_object('ok', false, 'error', 'invalid_username');
  end if;
  if uname is not null and exists(
       select 1 from public.ed_profiles
       where lower(username) = uname and user_id <> uid) then
    return jsonb_build_object('ok', false, 'error', 'username_taken');
  end if;
  begin
    update public.ed_profiles set
      display_name = coalesce(nullif(trim(p_display_name), ''), display_name),
      username = case when p_username is null then username else uname end,
      bio = case when p_bio is null then bio else nullif(trim(p_bio), '') end,
      friend_requests_from = coalesce(p_friend_requests_from, friend_requests_from),
      profile_visibility = coalesce(p_profile_visibility, profile_visibility),
      hide_stats = coalesce(p_hide_stats, hide_stats),
      recordings_visibility = coalesce(p_recordings_visibility, recordings_visibility),
      updated_at = now()
    where user_id = uid;
  exception when unique_violation then
    return jsonb_build_object('ok', false, 'error', 'username_taken');
  end;
  return public.ed_social_profile();
end $fn$;

revoke execute on function public.ed_social_update_profile(text, text, text, text, text, boolean, text) from public, anon;
grant execute on function public.ed_social_update_profile(text, text, text, text, text, boolean, text) to authenticated, service_role;

notify pgrst, 'reload schema';
