-- Community extension (مجتمع دبلوم إنجليزي), Mohammed 2026-12-27.
-- Extends the existing ed_voice_* tables from 20261227_student_voices.sql
-- (already live in seerwlfzfbiunhghynch): likes, notifications, post
-- body/description, avatar snapshot, community posts (voice and/or text),
-- single-post deep link. Idempotent; no duplicate tables.
create extension if not exists pgcrypto;

alter table public.ed_voice_posts   add column if not exists body text;
alter table public.ed_voice_posts   add column if not exists avatar_url text;
alter table public.ed_voice_replies add column if not exists avatar_url text;
alter table public.ed_voice_posts   alter column audio_path drop not null;
alter table public.ed_voice_posts   drop constraint if exists ed_voice_posts_kind_check;
alter table public.ed_voice_posts   add constraint ed_voice_posts_kind_check
  check(kind in('shadow','answer','community'));
alter table public.ed_voice_posts   drop constraint if exists ed_voice_posts_content_check;
alter table public.ed_voice_posts   add constraint ed_voice_posts_content_check
  check(audio_path is not null or length(trim(coalesce(body,'')))>0);

create table if not exists public.ed_voice_likes(
  post_id uuid not null references public.ed_voice_posts(id) on delete cascade,
  user_id uuid not null,
  created_at timestamptz not null default now(),
  primary key(post_id,user_id));
create table if not exists public.ed_voice_notifications(
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null,
  actor_id uuid not null,
  actor_name text not null default 'طالب',
  actor_avatar_url text,
  type text not null check(type in('like','reply')),
  post_id uuid not null references public.ed_voice_posts(id) on delete cascade,
  reply_id uuid references public.ed_voice_replies(id) on delete cascade,
  is_read boolean not null default false,
  created_at timestamptz not null default now());
create unique index if not exists ed_voice_notif_like_uniq
  on public.ed_voice_notifications(user_id,actor_id,post_id) where type='like';
create index if not exists ed_voice_notif_user_idx
  on public.ed_voice_notifications(user_id,is_read,created_at desc);
alter table public.ed_voice_likes enable row level security;
alter table public.ed_voice_notifications enable row level security;
revoke all on public.ed_voice_likes,public.ed_voice_notifications from anon,authenticated;
grant all on public.ed_voice_likes,public.ed_voice_notifications to service_role;

create or replace function public.ed_voice_avatar_url() returns text
language sql stable security definer set search_path=public as $$
  select case when u like 'https://%' then left(u,500) end from (
    select coalesce(nullif(trim(auth.jwt()->'user_metadata'->>'avatar_url'),''),
                    nullif(trim(auth.jwt()->'user_metadata'->>'picture'),'')) as u) s;
$$;
revoke all on function public.ed_voice_avatar_url() from public,anon;

drop function if exists public.ed_voice_publish(text,text,text,text,text,text,text,int);
create or replace function public.ed_voice_publish(
  p_audio_path text,p_level text,p_lesson_id text,p_lesson_title text,
  p_kind text,p_prompt text,p_transcript text,p_duration_sec int,
  p_body text default null)
returns jsonb language plpgsql security definer set search_path=public as $$
declare uid uuid:=auth.uid(); new_id uuid; today_count int;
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
  perform public.ed_voice_cleanup();
  insert into public.ed_voice_posts(user_id,display_name,avatar_url,level,lesson_id,
      lesson_title,kind,prompt,transcript,body,audio_path,duration_sec)
    values(uid,public.ed_voice_display_name(),public.ed_voice_avatar_url(),
      case when p_level in('A1','A2','B1','B2','C1','C2') then p_level else 'A1' end,
      left(p_lesson_id,80),left(p_lesson_title,160),k,
      left(p_prompt,600),left(p_transcript,1000),
      nullif(left(trim(coalesce(p_body,'')),1000),''),
      p_audio_path,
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
  return jsonb_build_object('is_admin',public.ed_is_admin(),
    'posts',coalesce((select jsonb_agg(row_to_json(t)) from (
      select p.id,p.display_name,p.avatar_url,p.level,p.lesson_title,p.kind,
             p.prompt,p.transcript,p.body,p.audio_path,p.duration_sec,p.created_at,
             (p.user_id=uid) as mine,
             (select count(*) from public.ed_voice_replies r where r.post_id=p.id) as reply_count,
             (select count(*) from public.ed_voice_likes l where l.post_id=p.id) as like_count,
             exists(select 1 from public.ed_voice_likes l
                     where l.post_id=p.id and l.user_id=uid) as liked_by_me
        from public.ed_voice_posts p
       where p.status='published' and p.created_at>now()-interval '30 days'
         and (p_level is null or p_level='' or p.level=p_level)
       order by p.created_at desc
       limit least(greatest(coalesce(p_limit,30),1),50)) t),'[]'::jsonb));
end $$;

create or replace function public.ed_voice_admin_list()
returns jsonb language plpgsql stable security definer set search_path=public as $$
begin
  if not public.ed_is_admin() then raise exception 'forbidden'; end if;
  return coalesce((select jsonb_agg(row_to_json(t)) from (
    select p.id,p.display_name,p.avatar_url,p.level,p.lesson_title,p.kind,p.prompt,
           p.transcript,p.body,p.audio_path,p.duration_sec,p.created_at,p.status,
           p.report_count,false as mine,
           (select count(*) from public.ed_voice_replies r where r.post_id=p.id) as reply_count,
           (select count(*) from public.ed_voice_likes l where l.post_id=p.id) as like_count,
           false as liked_by_me
      from public.ed_voice_posts p
     where p.status='hidden' or p.report_count>0
     order by p.report_count desc,p.created_at desc limit 100) t),'[]'::jsonb);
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
    select r.id,r.display_name,r.avatar_url,r.kind,r.body,r.audio_path,r.created_at,
           (r.user_id=uid) as mine
      from public.ed_voice_replies r where r.post_id=p_post
     order by r.created_at asc limit 200) t),'[]'::jsonb);
end $$;

create or replace function public.ed_voice_post(p_post uuid)
returns jsonb language plpgsql stable security definer set search_path=public as $$
declare uid uuid:=auth.uid(); row jsonb;
begin
  if uid is null then raise exception 'login_required'; end if;
  select row_to_json(t) into row from (
    select p.id,p.display_name,p.avatar_url,p.level,p.lesson_title,p.kind,p.prompt,
           p.transcript,p.body,p.audio_path,p.duration_sec,p.created_at,p.status,
           (p.user_id=uid) as mine,
           (select count(*) from public.ed_voice_replies r where r.post_id=p.id) as reply_count,
           (select count(*) from public.ed_voice_likes l where l.post_id=p.id) as like_count,
           exists(select 1 from public.ed_voice_likes l
                   where l.post_id=p.id and l.user_id=uid) as liked_by_me
      from public.ed_voice_posts p
     where p.id=p_post and p.created_at>now()-interval '30 days'
       and (p.status='published' or p.user_id=uid or public.ed_is_admin())) t;
  if row is null then raise exception 'not_found'; end if;
  return row;
end $$;

create or replace function public.ed_voice_reply(
  p_post uuid,p_kind text,p_body text,p_audio_path text)
returns jsonb language plpgsql security definer set search_path=public as $$
declare uid uuid:=auth.uid(); new_id uuid; today_count int; owner uuid;
begin
  if uid is null then raise exception 'login_required'; end if;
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

create or replace function public.ed_voice_toggle_like(p_post uuid)
returns jsonb language plpgsql security definer set search_path=public as $$
declare uid uuid:=auth.uid(); owner uuid; liked boolean; cnt int;
begin
  if uid is null then raise exception 'login_required'; end if;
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

create or replace function public.ed_voice_notifications_list(p_limit int default 30)
returns jsonb language plpgsql stable security definer set search_path=public as $$
declare uid uuid:=auth.uid();
begin
  if uid is null then raise exception 'login_required'; end if;
  return jsonb_build_object(
    'unread',(select count(*) from public.ed_voice_notifications
               where user_id=uid and not is_read),
    'items',coalesce((select jsonb_agg(row_to_json(t)) from (
      select n.id,n.actor_name,n.actor_avatar_url,n.type,n.post_id,n.reply_id,
             n.is_read,n.created_at,
             left(coalesce(p.body,p.lesson_title,p.prompt,''),120) as post_snippet
        from public.ed_voice_notifications n
        join public.ed_voice_posts p on p.id=n.post_id
       where n.user_id=uid
       order by n.created_at desc
       limit least(greatest(coalesce(p_limit,30),1),50)) t),'[]'::jsonb));
end $$;

create or replace function public.ed_voice_notifications_mark_read(p_id uuid default null)
returns jsonb language plpgsql security definer set search_path=public as $$
declare uid uuid:=auth.uid();
begin
  if uid is null then raise exception 'login_required'; end if;
  update public.ed_voice_notifications set is_read=true
   where user_id=uid and not is_read and (p_id is null or id=p_id);
  return jsonb_build_object('ok',true,'unread',
    (select count(*) from public.ed_voice_notifications
      where user_id=uid and not is_read));
end $$;

create or replace function public.ed_voice_cleanup()
returns int language plpgsql security definer set search_path=public as $$
declare n int;
begin
  delete from public.ed_voice_notifications
   where created_at<now()-interval '30 days';
  delete from storage.objects o
   where o.bucket_id='student-voices'
     and (o.name in (select audio_path from public.ed_voice_posts
                      where created_at<now()-interval '30 days')
       or o.name in (select audio_path from public.ed_voice_replies
                      where audio_path is not null
                        and created_at<now()-interval '30 days'));
  delete from public.ed_voice_replies where created_at<now()-interval '30 days';
  delete from public.ed_voice_posts   where created_at<now()-interval '30 days';
  get diagnostics n=row_count;
  return n;
end $$;

revoke all on function public.ed_voice_publish(text,text,text,text,text,text,text,int,text) from public,anon;
revoke all on function public.ed_voice_post(uuid) from public,anon;
revoke all on function public.ed_voice_toggle_like(uuid) from public,anon;
revoke all on function public.ed_voice_notifications_list(int) from public,anon;
revoke all on function public.ed_voice_notifications_mark_read(uuid) from public,anon;
grant execute on function public.ed_voice_publish(text,text,text,text,text,text,text,int,text) to authenticated;
grant execute on function public.ed_voice_post(uuid) to authenticated;
grant execute on function public.ed_voice_toggle_like(uuid) to authenticated;
grant execute on function public.ed_voice_notifications_list(int) to authenticated;
grant execute on function public.ed_voice_notifications_mark_read(uuid) to authenticated;
notify pgrst,'reload schema';
