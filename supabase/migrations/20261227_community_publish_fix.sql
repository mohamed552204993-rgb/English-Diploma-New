-- Community publish fix (Mohammed 2026-12-27): publishing failed with a
-- generic error. Hardening so publish/reply can never be blocked by the
-- 30-day cleanup, and recorder mime types from Android WebViews are accepted.
-- Idempotent; extends ed_voice_* only, no duplicate tables.

-- Accept the mime types real Android recorders report (3gpp/amr/opus/x-wav).
update storage.buckets
   set allowed_mime_types=array['audio/webm','audio/mp4','audio/mpeg','audio/ogg',
     'audio/wav','audio/x-wav','audio/x-m4a','audio/aac','audio/3gpp',
     'audio/amr','audio/opus']
 where id='student-voices';

-- Cleanup must never delete directly from storage.objects (Supabase protects
-- that table; a direct delete raises and would fail the whole publish).
-- Delete only our rows; orphaned audio files are removed through the
-- Storage API by the client/admin delete paths. Feed already hides >30d.
create or replace function public.ed_voice_cleanup()
returns int language plpgsql security definer set search_path=public as $$
declare n int:=0;
begin
  begin
    delete from public.ed_voice_notifications
     where created_at<now()-interval '30 days';
    delete from public.ed_voice_replies where created_at<now()-interval '30 days';
    delete from public.ed_voice_posts   where created_at<now()-interval '30 days';
    get diagnostics n=row_count;
  exception when others then
    return 0; -- retention is opportunistic; never block publish/reply
  end;
  return n;
end $$;
revoke all on function public.ed_voice_cleanup() from public,anon,authenticated;
grant execute on function public.ed_voice_cleanup() to service_role;

notify pgrst,'reload schema';
