-- Student voice sharing (أصوات الطلاب), approved by Mohammed 2026-12-27.
-- Optional publish only: nothing is shared unless the student taps publish.
-- Audio lives in a PRIVATE storage bucket; playback uses short-lived signed
-- URLs. Tables are reachable only through the security-definer RPCs below
-- (no direct anon/authenticated grants), mirroring the support/admin design.
-- Idempotent; creates only ed_voice_* objects + the student-voices bucket.
create extension if not exists pgcrypto;

create table if not exists public.ed_voice_posts(
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null,
  display_name text not null default 'طالب',
  level text not null default 'A1' check(level in('A1','A2','B1','B2','C1','C2')),
  lesson_id text,
  lesson_title text,
  kind text not null default 'answer' check(kind in('shadow','answer')),
  prompt text,
  transcript text,
  audio_path text not null,
  duration_sec int,
  status text not null default 'published' check(status in('published','hidden')),
  report_count int not null default 0,
  created_at timestamptz not null default now());
create table if not exists public.ed_voice_replies(
  id uuid primary key default gen_random_uuid(),
  post_id uuid not null references public.ed_voice_posts(id) on delete cascade,
  user_id uuid not null,
  display_name text not null default 'طالب',
  kind text not null default 'text' check(kind in('text','voice')),
  body text,
  audio_path text,
  created_at timestamptz not null default now(),
  check((kind='text' and body is not null and length(trim(body))>0)
     or (kind='voice' and audio_path is not null)));
create table if not exists public.ed_voice_reports(
  id uuid primary key default gen_random_uuid(),
  post_id uuid not null references public.ed_voice_posts(id) on delete cascade,
  reporter_id uuid not null,
  reason text,
  created_at timestamptz not null default now(),
  unique(post_id,reporter_id));
create index if not exists ed_voice_posts_feed_idx
  on public.ed_voice_posts(status,created_at desc);
create index if not exists ed_voice_posts_user_idx
  on public.ed_voice_posts(user_id,created_at desc);
create index if not exists ed_voice_replies_post_idx
  on public.ed_voice_replies(post_id,created_at asc);

alter table public.ed_voice_posts enable row level security;
alter table public.ed_voice_replies enable row level security;
alter table public.ed_voice_reports enable row level security;
revoke all on public.ed_voice_posts,public.ed_voice_replies,public.ed_voice_reports
  from anon,authenticated;
grant all on public.ed_voice_posts,public.ed_voice_replies,public.ed_voice_reports
  to service_role;

-- Private bucket for student recordings (5 MB cap, audio only).
insert into storage.buckets(id,name,public,file_size_limit,allowed_mime_types)
values('student-voices','student-voices',false,5242880,
  array['audio/webm','audio/mp4','audio/mpeg','audio/ogg','audio/wav','audio/x-m4a','audio/aac'])
on conflict(id) do update
  set public=false,file_size_limit=5242880,
      allowed_mime_types=excluded.allowed_mime_types;

-- Storage RLS: a student uploads/deletes only inside their own uid folder;
-- any signed-in student may read (signed URLs) so the feed can play;
-- the admin (ed_is_admin, from the support migration) may delete anything.
drop policy if exists ed_voice_storage_insert_own on storage.objects;
create policy ed_voice_storage_insert_own on storage.objects
  for insert to authenticated
  with check(bucket_id='student-voices'
    and (storage.foldername(name))[1]=auth.uid()::text);
drop policy if exists ed_voice_storage_select_auth on storage.objects;
create policy ed_voice_storage_select_auth on storage.objects
  for select to authenticated
  using(bucket_id='student-voices');
drop policy if exists ed_voice_storage_delete_own_admin on storage.objects;
create policy ed_voice_storage_delete_own_admin on storage.objects
  for delete to authenticated
  using(bucket_id='student-voices'
    and ((storage.foldername(name))[1]=auth.uid()::text or public.ed_is_admin()));

-- Display name is derived server-side from the JWT (never the email).
create or replace function public.ed_voice_display_name() returns text
language sql stable security definer set search_path=public as $$
  select left(coalesce(
    nullif(trim(auth.jwt()->'user_metadata'->>'full_name'),''),
    nullif(trim(auth.jwt()->'user_metadata'->>'name'),''),
    'طالب'),60);
$$;

create or replace function public.ed_voice_publish(
  p_audio_path text,p_level text,p_lesson_id text,p_lesson_title text,
  p_kind text,p_prompt text,p_transcript text,p_duration_sec int)
returns jsonb language plpgsql security definer set search_path=public as $$
declare uid uuid:=auth.uid(); new_id uuid; today_count int;
begin
  if uid is null then raise exception 'login_required'; end if;
  if p_audio_path is null or split_part(p_audio_path,'/',1)<>uid::text
     or p_audio_path like '%..%' then raise exception 'bad_path'; end if;
  select count(*) into today_count from public.ed_voice_posts
    where user_id=uid and created_at>now()-interval '24 hours';
  if today_count>=10 then raise exception 'daily_limit'; end if;
  perform public.ed_voice_cleanup(); -- 30-day retention, opportunistic
  insert into public.ed_voice_posts(user_id,display_name,level,lesson_id,
      lesson_title,kind,prompt,transcript,audio_path,duration_sec)
    values(uid,public.ed_voice_display_name(),
      case when p_level in('A1','A2','B1','B2','C1','C2') then p_level else 'A1' end,
      left(p_lesson_id,80),left(p_lesson_title,160),
      case when p_kind='shadow' then 'shadow' else 'answer' end,
      left(p_prompt,600),left(p_transcript,1000),p_audio_path,
      case when p_duration_sec between 1 and 300 then p_duration_sec end)
    returning id into new_id;
  return jsonb_build_object('ok',true,'id',new_id);
end $$;

create or replace function public.ed_voice_feed(
  p_level text default null,p_limit int default 30)
returns jsonb language plpgsql stable security definer set search_path=public as $$
declare uid uuid:=auth.uid();
begin
  if uid is null then raise exception 'login_required'; end if;
  return jsonb_build_object(
    'is_admin',public.ed_is_admin(),
    'posts',coalesce((select jsonb_agg(row_to_json(t)) from (
      select p.id,p.display_name,p.level,p.lesson_title,p.kind,p.prompt,
             p.transcript,p.audio_path,p.duration_sec,p.created_at,
             (p.user_id=uid) as mine,
             (select count(*) from public.ed_voice_replies r where r.post_id=p.id)
               as reply_count
        from public.ed_voice_posts p
       where p.status='published' and p.created_at>now()-interval '30 days'
         and (p_level is null or p_level='' or p.level=p_level)
       order by p.created_at desc
       limit least(greatest(coalesce(p_limit,30),1),50)) t),'[]'::jsonb));
end $$;

create or replace function public.ed_voice_replies_list(p_post uuid)
returns jsonb language plpgsql stable security definer set search_path=public as $$
declare uid uuid:=auth.uid();
begin
  if uid is null then raise exception 'login_required'; end if;
  if not exists(select 1 from public.ed_voice_posts
                 where id=p_post and (status='published' or public.ed_is_admin()))
    then raise exception 'not_found'; end if;
  return coalesce((select jsonb_agg(row_to_json(t)) from (
    select r.id,r.display_name,r.kind,r.body,r.audio_path,r.created_at,
           (r.user_id=uid) as mine
      from public.ed_voice_replies r
     where r.post_id=p_post
     order by r.created_at asc
     limit 200) t),'[]'::jsonb);
end $$;

create or replace function public.ed_voice_reply(
  p_post uuid,p_kind text,p_body text,p_audio_path text)
returns jsonb language plpgsql security definer set search_path=public as $$
declare uid uuid:=auth.uid(); new_id uuid; today_count int;
begin
  if uid is null then raise exception 'login_required'; end if;
  if not exists(select 1 from public.ed_voice_posts
                 where id=p_post and status='published')
    then raise exception 'not_found'; end if;
  if p_kind='voice' then
    if p_audio_path is null or split_part(p_audio_path,'/',1)<>uid::text
       or p_audio_path like '%..%' then raise exception 'bad_path'; end if;
  elsif p_body is null or length(trim(p_body))=0 then
    raise exception 'empty_body';
  end if;
  select count(*) into today_count from public.ed_voice_replies
    where user_id=uid and created_at>now()-interval '24 hours';
  if today_count>=50 then raise exception 'daily_limit'; end if;
  perform public.ed_voice_cleanup(); -- 30-day retention, opportunistic
  insert into public.ed_voice_replies(post_id,user_id,display_name,kind,body,audio_path)
    values(p_post,uid,public.ed_voice_display_name(),
      case when p_kind='voice' then 'voice' else 'text' end,
      case when p_kind='voice' then null else left(trim(p_body),1000) end,
      case when p_kind='voice' then p_audio_path end)
    returning id into new_id;
  return jsonb_build_object('ok',true,'id',new_id);
end $$;

-- Delete returns the storage paths so the client removes the audio files
-- (storage RLS allows the owner, or the admin, to delete them).
create or replace function public.ed_voice_delete_post(p_post uuid)
returns jsonb language plpgsql security definer set search_path=public as $$
declare uid uuid:=auth.uid(); paths text[];
begin
  if uid is null then raise exception 'login_required'; end if;
  select array_agg(x) into paths from (
    select audio_path as x from public.ed_voice_posts
     where id=p_post and (user_id=uid or public.ed_is_admin())
    union all
    select r.audio_path from public.ed_voice_replies r
     where r.post_id=p_post and r.audio_path is not null
       and exists(select 1 from public.ed_voice_posts p
                   where p.id=p_post and (p.user_id=uid or public.ed_is_admin()))
  ) s;
  delete from public.ed_voice_posts
   where id=p_post and (user_id=uid or public.ed_is_admin());
  if not found then raise exception 'not_found_or_forbidden'; end if;
  return jsonb_build_object('ok',true,'paths',coalesce(to_jsonb(paths),'[]'::jsonb));
end $$;

create or replace function public.ed_voice_delete_reply(p_reply uuid)
returns jsonb language plpgsql security definer set search_path=public as $$
declare uid uuid:=auth.uid(); paths text[];
begin
  if uid is null then raise exception 'login_required'; end if;
  select array_agg(audio_path) into paths from public.ed_voice_replies
   where id=p_reply and audio_path is not null
     and (user_id=uid or public.ed_is_admin());
  delete from public.ed_voice_replies
   where id=p_reply and (user_id=uid or public.ed_is_admin());
  if not found then raise exception 'not_found_or_forbidden'; end if;
  return jsonb_build_object('ok',true,'paths',coalesce(to_jsonb(paths),'[]'::jsonb));
end $$;

create or replace function public.ed_voice_report(p_post uuid,p_reason text)
returns jsonb language plpgsql security definer set search_path=public as $$
declare uid uuid:=auth.uid(); cnt int;
begin
  if uid is null then raise exception 'login_required'; end if;
  if exists(select 1 from public.ed_voice_posts where id=p_post and user_id=uid)
    then raise exception 'own_post'; end if;
  insert into public.ed_voice_reports(post_id,reporter_id,reason)
    values(p_post,uid,left(p_reason,300))
    on conflict(post_id,reporter_id) do nothing;
  select count(*) into cnt from public.ed_voice_reports where post_id=p_post;
  -- Three distinct reports hide the post until the admin reviews it.
  update public.ed_voice_posts
     set report_count=cnt,
         status=case when cnt>=3 then 'hidden' else status end
   where id=p_post;
  return jsonb_build_object('ok',true,'reports',cnt);
end $$;

create or replace function public.ed_voice_admin_list()
returns jsonb language plpgsql stable security definer set search_path=public as $$
begin
  if not public.ed_is_admin() then raise exception 'forbidden'; end if;
  return coalesce((select jsonb_agg(row_to_json(t)) from (
    select p.id,p.display_name,p.level,p.lesson_title,p.kind,p.prompt,
           p.transcript,p.audio_path,p.duration_sec,p.created_at,p.status,
           p.report_count,false as mine,
           (select count(*) from public.ed_voice_replies r where r.post_id=p.id)
             as reply_count
      from public.ed_voice_posts p
     where p.status='hidden' or p.report_count>0
     order by p.report_count desc,p.created_at desc
     limit 100) t),'[]'::jsonb);
end $$;

create or replace function public.ed_voice_admin_set_status(p_post uuid,p_status text)
returns jsonb language plpgsql security definer set search_path=public as $$
begin
  if not public.ed_is_admin() then raise exception 'forbidden'; end if;
  if p_status not in('published','hidden') then raise exception 'bad_status'; end if;
  update public.ed_voice_posts
     set status=p_status,
         report_count=case when p_status='published' then 0 else report_count end
   where id=p_post;
  if not found then raise exception 'not_found'; end if;
  if p_status='published' then
    delete from public.ed_voice_reports where post_id=p_post;
  end if;
  return jsonb_build_object('ok',true);
end $$;

revoke all on function public.ed_voice_display_name() from public,anon;
revoke all on function public.ed_voice_publish(text,text,text,text,text,text,text,int) from public,anon;
revoke all on function public.ed_voice_feed(text,int) from public,anon;
revoke all on function public.ed_voice_replies_list(uuid) from public,anon;
revoke all on function public.ed_voice_reply(uuid,text,text,text) from public,anon;
revoke all on function public.ed_voice_delete_post(uuid) from public,anon;
revoke all on function public.ed_voice_delete_reply(uuid) from public,anon;
revoke all on function public.ed_voice_report(uuid,text) from public,anon;
revoke all on function public.ed_voice_admin_list() from public,anon;
revoke all on function public.ed_voice_admin_set_status(uuid,text) from public,anon;
grant execute on function public.ed_voice_publish(text,text,text,text,text,text,text,int) to authenticated;
grant execute on function public.ed_voice_feed(text,int) to authenticated;
grant execute on function public.ed_voice_replies_list(uuid) to authenticated;
grant execute on function public.ed_voice_reply(uuid,text,text,text) to authenticated;
grant execute on function public.ed_voice_delete_post(uuid) to authenticated;
grant execute on function public.ed_voice_delete_reply(uuid) to authenticated;
grant execute on function public.ed_voice_report(uuid,text) to authenticated;
grant execute on function public.ed_voice_admin_list() to authenticated;
grant execute on function public.ed_voice_admin_set_status(uuid,text) to authenticated;

-- Retention (Mohammed 2026-12-27): published posts/replies auto-delete
-- after 30 days initially; adjustable later by changing this interval.
-- Cleanup removes the audio files from storage as well as the rows.
create or replace function public.ed_voice_cleanup()
returns int language plpgsql security definer set search_path=public as $$
declare n int;
begin
  delete from storage.objects o
   where o.bucket_id='student-voices'
     and (o.name in (select audio_path from public.ed_voice_posts
                      where created_at<now()-interval '30 days')
       or o.name in (select audio_path from public.ed_voice_replies
                      where audio_path is not null
                        and created_at<now()-interval '30 days'));
  delete from public.ed_voice_replies
   where created_at<now()-interval '30 days';
  delete from public.ed_voice_posts
   where created_at<now()-interval '30 days';
  get diagnostics n=row_count;
  return n;
end $$;
revoke all on function public.ed_voice_cleanup() from public,anon,authenticated;
grant execute on function public.ed_voice_cleanup() to service_role;

-- Schedule daily when pg_cron is available; harmless when it is not
-- (publish/reply also run the cleanup opportunistically, see below).
do $$
begin
  if exists(select 1 from pg_extension where extname='pg_cron') then
    perform cron.unschedule(jobid) from cron.job
     where jobname='ed-voice-cleanup-30d';
    perform cron.schedule('ed-voice-cleanup-30d','17 3 * * *',
      'select public.ed_voice_cleanup()');
  end if;
exception when others then null;
end $$;

notify pgrst,'reload schema';
