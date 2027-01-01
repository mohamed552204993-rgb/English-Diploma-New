-- 20270101_12_storage_admin_grant.sql
-- M-3 (follow-up, found while testing M-3 live): the storage DELETE policy
-- ed_voice_storage_delete_own_admin on storage.objects (bucket student-voices)
-- calls public.ed_is_admin(), whose EXECUTE was revoked from authenticated by
-- 20261231_02_security_surface.sql. Result: deleting your own voice file failed
-- with 403 "permission denied for function ed_is_admin" (same class of bug as
-- M-3, upload). ed_is_admin() is SECURITY DEFINER, takes no arguments and only
-- answers whether the caller's own JWT e-mail is listed in ed_support_admins;
-- it exposes no data. Grant EXECUTE to authenticated only (anon stays revoked).
grant execute on function public.ed_is_admin() to authenticated;
notify pgrst, 'reload schema';
