-- 20270101_11_voice_upload_grant.sql
-- M-3 (third security audit, 2027-01-01): voice notes could never be uploaded.
-- The storage INSERT policy ed_voice_storage_insert_own on storage.objects
-- (bucket student-voices) calls public.ed_voice_upload_allowed(), but
-- 20261231_02_security_surface.sql revoked EXECUTE on that function from
-- PUBLIC/anon/authenticated. Every upload of a voice answer or voice post
-- failed with 403 "permission denied for function ed_voice_upload_allowed".
-- The function is SECURITY DEFINER and only checks the caller's own quota
-- (not banned, < 20 uploads/hour, < 200 files in auth.uid()'s folder); it
-- exposes no data. Grant EXECUTE to authenticated only (anon stays revoked).
grant execute on function public.ed_voice_upload_allowed() to authenticated;
notify pgrst, 'reload schema';
