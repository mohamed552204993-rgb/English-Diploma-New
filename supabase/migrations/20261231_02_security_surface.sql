-- 20261231_02_security_functions.sql
-- Phase 1 security hardening (P0-2, P0-3, P0-4, P1-7): server-side validation,
-- locking, rate limits and privacy fixes for the live RPC surface.
-- Honest behaviour (rewards, prices, caps, UI) is intentionally unchanged.

-- =====================================================================
-- 1) Attack-surface reduction: functions that no shipped client calls
--    (checked against docs/app/index.html, docs/verify.html, the two APKs
--    in the wild and every Edge Function) lose EXECUTE for authenticated.
--    Internal callers (SECURITY DEFINER owners) and service_role keep it.
--    ed_room_is_member stays: RLS policies call it as the authenticated user.
-- =====================================================================
do $$
declare f record;
begin
  for f in
    select p.oid::regprocedure as sig
      from pg_proc p
      join pg_namespace ns on ns.oid = p.pronamespace
     where ns.nspname = 'public'
       and p.proname = any (array[
         'certificate_level_name','claim_weekly_reward','current_week_key',
         'ed_admin_stats','ed_block_banned_email','ed_can_view_post',
         'ed_challenge_create','ed_challenge_respond','ed_challenge_submit','ed_challenges_list',
         'ed_complete_lesson','ed_create_redeem_code','ed_dm_list','ed_dm_open','ed_dm_send','ed_dm_threads_list',
         'ed_finalize_week','ed_friends_leaderboard','ed_get_wallet','ed_handle_new_user',
         'ed_is_admin','ed_is_banned','ed_profiles_guard_client_writes','ed_refill_with_gems',
         'ed_room_create','ed_room_join','ed_room_leave','ed_room_score','ed_room_send','ed_room_state',
         'ed_social_notifications','ed_spend_energy','ed_sync_sub_expiry','ed_user_search','ed_user_unblock',
         'ed_voice_upload_allowed','generate_unique_referral_code','get_leaderboard','issue_certificate',
         'leaderboard_v2','tier_from_rank','tier_rank','verify_certificate','ed_log_error','ed_claim_referral',
         'ed_audio_new_list','ed_grant_days'
       ])
  loop
    execute format('revoke execute on function %s from public, anon, authenticated', f.sig);
    execute format('grant execute on function %s to service_role', f.sig);
  end loop;
end $$;
