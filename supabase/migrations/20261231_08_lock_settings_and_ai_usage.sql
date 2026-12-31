-- 20261231_08_lock_settings_and_ai_usage.sql
-- Security phase 1, follow-up to P0-5 (TTS ticket) and P2-12.3 (grant export).
--
-- public.app_settings holds server-side configuration that must never reach
-- a client: the TTS ticket HMAC secret (tts_ticket_secret), monthly TTS caps,
-- AI daily limits, referral caps and feature kill switches. Migration 06
-- created tts_ticket_secret inside this table; until now the table was
-- readable by every signed-in user through the `settings_read` policy
-- (USING true). The app, verify.html, sw.js and both APK builds contain no
-- reference to app_settings, so nothing legitimate reads it from a client.
--
-- public.ai_usage (per-user daily AI counter) is likewise never read by the
-- client; only the server functions ed_ai_consume / ed_why_wrong_* touch it.
--
-- Result: anon and authenticated lose SELECT on both tables; the policies
-- that granted those reads are dropped. service_role (used by Edge
-- Functions) and SECURITY DEFINER functions keep full access, so the tutor,
-- the TTS ticket, the quota and the referral caps keep working unchanged.

revoke all on table public.app_settings from anon, authenticated;
drop policy if exists settings_read on public.app_settings;

revoke all on table public.ai_usage from anon, authenticated;
drop policy if exists ai_usage_own on public.ai_usage;
