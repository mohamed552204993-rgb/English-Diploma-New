-- 20270101_10_audio_new_list_grant.sql
-- The audio-extra GitHub workflow (audio-extra/build_extra.py) reads the queue
-- of newly generated English clips through ed_audio_new_list() using the public
-- anon key. 20261231_02_security_surface.sql revoked EXECUTE from anon, so the
-- workflow started failing with 401 "permission denied for function".
-- The function only returns public clip metadata (storage key, English text,
-- voice, slow flag, created_at) from ed_audio_new; it exposes no user data.
-- Grant EXECUTE back to anon only (authenticated does not need it).
grant execute on function public.ed_audio_new_list() to anon;
notify pgrst, 'reload schema';
