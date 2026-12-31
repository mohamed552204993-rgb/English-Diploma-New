-- 20261230_04_restore_can_view_post.sql
-- Restores public.ed_can_view_post(uuid, uuid), which exists in the repo
-- migrations (20261227_social.sql) but is missing from the live database.
-- Live ed_voice_notifications_list() calls it, so the notifications list RPC
-- answered 404 "function public.ed_can_view_post(uuid, uuid) does not exist".
-- The definition below is the repo's own, unchanged; it relies on the
-- ed_voice_posts.audience column added in 20261230_03_rpc_compat_wrappers.sql.
-- Access rules: own post always visible; otherwise published, not blocked
-- either way, and either accepted friends or (audience = 'public' AND the
-- author's recordings_visibility is 'public').

create or replace function public.ed_can_view_post(p_post uuid, p_uid uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists(
    select 1 from public.ed_voice_posts p
     where p.id = p_post
       and (p.user_id = p_uid
         or (p.status = 'published'
             and not public.ed_blocked_either(p.user_id, p_uid)
             and (public.ed_are_friends(p.user_id, p_uid)
               or (p.audience = 'public'
                   and coalesce((select recordings_visibility
                                   from public.ed_profiles
                                  where user_id = p.user_id),
                                'public') = 'public')))));
$$;

revoke all on function public.ed_can_view_post(uuid, uuid) from public, anon;
grant execute on function public.ed_can_view_post(uuid, uuid) to authenticated, service_role;

notify pgrst, 'reload schema';
