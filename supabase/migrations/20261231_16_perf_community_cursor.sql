-- 16: ترقيم بالمؤشر (Cursor Pagination) لخلاصة المجتمع والردود
-- الوضع السابق: ed_voice_feed تُرجع أحدث 30 منشورًا فقط (بحد أقصى 50) بلا طريقة
-- لجلب ما قبلها، وed_voice_replies_list تُرجع أول 200 رد فقط بلا طريقة لما بعدها.
-- الآن تُضاف معلمتان اختياريتان (p_before للخلاصة، p_after للردود) بافتراضي NULL،
-- فتكون كل النداءات الحالية مطابقة تمامًا (نفس الترتيب ونفس المخرجات + مفتاح
-- next_before إضافي يتجاهله العميل الحالي). لا تغيير على الواجهة ولا على الصلاحيات:
-- نفس التوقيع القديم يُحذف ويُعاد إنشاؤه بنفس الاسم ونفس منح authenticated.

drop function if exists public.ed_voice_feed(text, integer);
create function public.ed_voice_feed(p_level text default null, p_limit integer default 30, p_before timestamptz default null)
returns jsonb
language plpgsql
stable
security definer
set search_path to 'public'
as $function$
declare
  uid uuid := auth.uid();
  v_posts jsonb;
  v_next timestamptz;
begin
  if uid is null then raise exception 'login_required'; end if;
  with page as (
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
       and (p_before is null or p.created_at < p_before)
     order by p.created_at desc, p.id desc
     limit least(greatest(coalesce(p_limit, 30), 1), 50)
  )
  select coalesce(jsonb_agg(row_to_json(page) order by page.created_at desc, page.id desc), '[]'::jsonb),
         min(page.created_at)
    into v_posts, v_next
    from page;
  return jsonb_build_object('is_admin', public.ed_is_admin(), 'posts', v_posts, 'next_before', v_next);
end $function$;

drop function if exists public.ed_voice_replies_list(uuid);
create function public.ed_voice_replies_list(p_post uuid, p_after timestamptz default null)
returns jsonb
language plpgsql
stable
security definer
set search_path to 'public'
as $function$
declare uid uuid:=auth.uid();
begin
  if uid is null then raise exception 'login_required'; end if;
  if not exists(select 1 from public.ed_voice_posts
                 where id=p_post and (status='published' or public.ed_is_admin()))
    then raise exception 'not_found'; end if;
  return coalesce((select jsonb_agg(row_to_json(t) order by t.created_at asc, t.id asc) from (
    select r.id,r.display_name,r.avatar_url,r.kind,r.body,r.audio_path,r.created_at,
           (r.user_id=uid) as mine
      from public.ed_voice_replies r
     where r.post_id=p_post
       and (p_after is null or r.created_at > p_after)
     order by r.created_at asc, r.id asc limit 200) t),'[]'::jsonb);
end $function$;

revoke all on function public.ed_voice_feed(text, integer, timestamptz) from public, anon;
grant execute on function public.ed_voice_feed(text, integer, timestamptz) to authenticated, service_role;
revoke all on function public.ed_voice_replies_list(uuid, timestamptz) from public, anon;
grant execute on function public.ed_voice_replies_list(uuid, timestamptz) to authenticated, service_role;
