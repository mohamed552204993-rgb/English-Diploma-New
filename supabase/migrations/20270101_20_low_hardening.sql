-- 20270101_20_low_hardening.sql
-- Round-3 audit, low-severity items (L-1, L-4, I-2, I-4). No UI change.
--
-- L-1  ed_sync_profile stored p_avatar / p_display_name / p_bio with no checks
--      at all: a client could store a 10 MB string, a javascript:/http link or
--      markup in the avatar column and any display name (links, @handles, < >)
--      that is then rendered in the community/leaderboard. The client only ever
--      sends an https link or a data:image/...;base64 picture (192 px JPEG, well
--      under 200 kB), a 2-40 char name and a <=160 char bio, so those limits are
--      enforced now.
-- L-4  RLS policies that were created FOR PUBLIC (roles {public}) are narrowed
--      to {authenticated}. anon/PUBLIC have no table privileges on these tables,
--      so nothing a guest can do changes; this is defence in depth only.
-- I-2  The five pure helper functions used by grading (ed_norm, ed_lev1,
--      ed_order_ok, ed_level_rank, ed_qverdict) had no fixed search_path. They
--      are now pinned to public.
-- I-4  ed_answer(p_event_key, p_correct) let any signed-in client report its own
--      answer as "correct" (energy/gems credit). The client grades through
--      ed_answer_verified / ed_attempt_finish now, so EXECUTE is revoked from
--      authenticated and anon. The client's rpc() returns the error object (it
--      never throws) and the code simply falls through to its local fallback,
--      the same path it already uses when the RPC is absent.

-- ---------------------------------------------------------------- L-1 -------
create or replace function public.ed_sync_profile(
  p_username text default null, p_display_name text default null,
  p_avatar text default null, p_bio text default null,
  p_xp integer default null, p_level text default null,
  p_streak integer default null)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_uid uuid := auth.uid();
  v_user text := nullif(lower(trim(coalesce(p_username, ''))), '');
  v_name text := nullif(trim(coalesce(p_display_name, '')), '');
  v_avatar text := nullif(trim(coalesce(p_avatar, '')), '');
  v_bio text := nullif(trim(coalesce(p_bio, '')), '');
begin
  if v_uid is null then raise exception 'not authenticated'; end if;
  perform public.ed_ensure_profile();
  if v_user is not null then
    if v_user !~ '^[a-z0-9_]{3,24}$' then raise exception 'invalid username'; end if;
    if exists (select 1 from public.ed_profiles where lower(username) = v_user and user_id <> v_uid) then
      raise exception 'username taken';
    end if;
  end if;
  if v_avatar is not null then
    if char_length(v_avatar) > 200000 then raise exception 'invalid avatar'; end if;
    if v_avatar ~ '^data:image/(png|jpe?g|webp|gif);base64,[A-Za-z0-9+/=]+$' then
      null; -- inline picture produced by the avatar cropper: ok
    elsif v_avatar ~ '^https://[^\s"''<>]+$' and char_length(v_avatar) <= 500 then
      null; -- hosted picture: ok
    else
      raise exception 'invalid avatar';
    end if;
  end if;
  if v_name is not null then
    if char_length(v_name) < 2 or char_length(v_name) > 40 then raise exception 'invalid display_name'; end if;
    if v_name ~ '[<>@]' or v_name ~* 'https?://|www\.' or v_name ~ '[[:cntrl:]]' then
      raise exception 'invalid display_name';
    end if;
  end if;
  if v_bio is not null and char_length(v_bio) > 160 then raise exception 'invalid bio'; end if;
  update public.ed_profiles set
    username = coalesce(v_user, username),
    display_name = coalesce(v_name, display_name),
    avatar = coalesce(v_avatar, avatar),
    bio = coalesce(v_bio, bio),
    last_active = now(),
    updated_at = now()
  where user_id = v_uid;
  return public.ed_social_card(v_uid);
end $function$;

-- ---------------------------------------------------------------- L-4 -------
alter policy ed_wallets_select_own      on public.ed_wallets            to authenticated;
alter policy ed_gem_awards_select_own   on public.ed_gem_awards         to authenticated;
alter policy coin_ledger_self           on public.coin_ledger           to authenticated;
alter policy user_badges_self           on public.user_badges           to authenticated;
alter policy user_badges_read_all       on public.user_badges           to authenticated;
alter policy seasons_read_all           on public.leaderboard_seasons   to authenticated;
alter policy rewards_self               on public.leaderboard_rewards   to authenticated;
alter policy leagues_read_all           on public.leagues               to authenticated;
alter policy ed_user_blocks_insert      on public.ed_user_blocks        to authenticated;
alter policy ed_user_blocks_delete      on public.ed_user_blocks        to authenticated;
alter policy ed_user_blocks_select      on public.ed_user_blocks        to authenticated;
alter policy ed_dm_threads_select       on public.ed_dm_threads         to authenticated;
alter policy ed_dm_messages_select      on public.ed_dm_messages        to authenticated;
alter policy ed_challenges_select       on public.ed_challenges         to authenticated;
alter policy ed_friendships_select      on public.ed_friendships        to authenticated;

-- ---------------------------------------------------------------- I-2 -------
alter function public.ed_norm(text) set search_path to 'public';
alter function public.ed_lev1(text, text) set search_path to 'public';
alter function public.ed_order_ok(text, text) set search_path to 'public';
alter function public.ed_level_rank(text) set search_path to 'public';
alter function public.ed_qverdict(text, jsonb, integer, text) set search_path to 'public';

-- ---------------------------------------------------------------- I-4 -------
revoke all on function public.ed_answer(text, boolean) from public, anon, authenticated;

notify pgrst, 'reload schema';
