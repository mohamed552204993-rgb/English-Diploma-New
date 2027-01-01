-- 20270101_19_voice_storage_privacy.sql
-- M-4 (round-3 audit): the SELECT policy on storage.objects for the private
-- `student-voices` bucket was `bucket_id = 'student-voices'` for every signed-in
-- user. Any student could therefore list another student's folder and mint a
-- signed URL for any voice file whose path they knew (or discovered by listing),
-- even for posts/replies they are not allowed to see (private audience, blocked,
-- not friends, hidden status).
--
-- Fix: a helper decides, per object name, whether the caller may read it:
--   * the owner of the folder (first path segment = auth.uid()), or
--   * an admin, or
--   * the audio belongs to a voice post the caller can view (ed_can_view_post), or
--   * the audio belongs to a voice reply on a post the caller can view.
-- The SELECT policy now calls this helper. INSERT and DELETE policies are
-- unchanged (own folder only). The client only uploads / signs / deletes its own
-- files, so no UI change is needed.

create or replace function public.ed_voice_audio_visible(p_name text, p_uid uuid)
returns boolean
language sql
stable
security definer
set search_path to 'public'
as $function$
  select case
    when p_name is null or p_uid is null then false
    when coalesce((storage.foldername(p_name))[1], '') = p_uid::text then true
    when p_uid = auth.uid() and public.ed_is_admin() then true
    else exists (select 1 from public.ed_voice_posts p
                  where p.audio_path = p_name
                    and public.ed_can_view_post(p.id, p_uid))
      or exists (select 1 from public.ed_voice_replies r
                   join public.ed_voice_posts p on p.id = r.post_id
                  where r.audio_path = p_name
                    and public.ed_can_view_post(p.id, p_uid))
  end;
$function$;

revoke all on function public.ed_voice_audio_visible(text, uuid) from public, anon;
grant execute on function public.ed_voice_audio_visible(text, uuid) to authenticated;

drop policy if exists ed_voice_storage_select_auth on storage.objects;
drop policy if exists ed_voice_storage_select_visible on storage.objects;
create policy ed_voice_storage_select_visible on storage.objects
  for select to authenticated
  using (bucket_id = 'student-voices'
         and public.ed_voice_audio_visible(name, auth.uid()));

notify pgrst, 'reload schema';
