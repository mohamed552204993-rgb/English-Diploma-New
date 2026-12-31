-- 2026-12-30 — Security hardening for English Diploma (seerwlfzfbiunhghynch)
-- Covers AUDIT_20261230.md §1.1, §1.2, §1.3, §2.4, §2.5, §2.6 and §2.10.
--
-- Verified before writing (live, 2026-12-30):
--   * docs/app/index.html never calls grant_coins, add_league_points, claim_weekly_reward,
--     ed_ensure_profile or ed_sync_profile (0 references).
--   * docs/app/index.html never reads or writes ed_profiles / ed_friend_requests directly
--     (0 references to either table name); all access goes through SECURITY DEFINER RPCs.
--   * authenticated/anon currently have NO table privileges on ed_profiles or
--     ed_friend_requests (only SELECT on the latter); these policy changes are defence in
--     depth so a future GRANT can never reopen the holes.

-- ---------------------------------------------------------------------------
-- §1.1 grant_coins — internal coin ledger writer
-- ---------------------------------------------------------------------------
revoke execute on function public.grant_coins(uuid, integer, text, text) from public, anon, authenticated;
grant execute on function public.grant_coins(uuid, integer, text, text) to service_role;
-- NOT dropped: claim_weekly_reward() calls it internally (as the function owner, which keeps
-- working after the revoke). No client role can call it over REST any more.

-- ---------------------------------------------------------------------------
-- §1.3 add_league_points — legacy league points writer (no callers anywhere)
-- ---------------------------------------------------------------------------
revoke execute on function public.add_league_points(integer, text) from public, anon, authenticated;
grant execute on function public.add_league_points(integer, text) to service_role;

-- ---------------------------------------------------------------------------
-- §1.3 claim_weekly_reward — keep for signed-in students, close anon, make claim atomic
-- ---------------------------------------------------------------------------
revoke execute on function public.claim_weekly_reward() from public, anon;
grant execute on function public.claim_weekly_reward() to authenticated;

create or replace function public.claim_weekly_reward()
returns jsonb
language plpgsql
security definer
set search_path = public
as $fn$
declare
  v_uid uuid := auth.uid();
  v_week text := public.current_week_key();
  v_profile public.profiles%rowtype;
  v_rank bigint;
  v_coins int := 0;
  v_bonus int := 0;
  v_badge text;
  v_existing public.leaderboard_rewards%rowtype;
begin
  if v_uid is null then return jsonb_build_object('ok', false, 'error', 'not_authenticated'); end if;
  select * into v_existing from public.leaderboard_rewards where week_key = v_week and user_id = v_uid;
  if found and v_existing.claimed_at is not null then
    return jsonb_build_object('ok', false, 'error', 'already_claimed', 'week', v_week,
                              'coins_awarded', v_existing.coins_awarded, 'rank', v_existing.rank);
  end if;
  select * into v_profile from public.profiles where id = v_uid;
  if not found then return jsonb_build_object('ok', false, 'error', 'profile_not_found'); end if;
  select r.rank into v_rank from public.leaderboard_v2(200) r where r.user_id = v_uid;
  v_rank := coalesce(v_rank, 999);
  v_coins := case when v_rank = 1 then 500 when v_rank = 2 then 300 when v_rank = 3 then 200
                  when v_rank <= 10 then 100 when v_rank <= 25 then 50 else 20 end;
  select coalesce(weekly_coin_bonus, 0) into v_bonus from public.leagues
   where tier = coalesce(v_profile.league_tier, 'bronze');
  v_coins := v_coins + coalesce(v_bonus, 0);
  v_badge := case when v_rank = 1 then 'weekly_champion' when v_rank <= 3 then 'weekly_podium'
                  when v_rank <= 10 then 'weekly_top10' else null end;
  -- Only the call that flips claimed_at from NULL to a timestamp gets to pay out.
  insert into public.leaderboard_rewards as lr(week_key, user_id, rank, tier, coins_awarded, badge_key, claimed_at)
  values (v_week, v_uid, v_rank::int, coalesce(v_profile.league_tier, 'bronze'), v_coins, v_badge, now())
  on conflict (week_key, user_id) do update set
    rank = excluded.rank, tier = excluded.tier, coins_awarded = excluded.coins_awarded,
    badge_key = excluded.badge_key, claimed_at = now()
  where lr.claimed_at is null;
  if not found then
    select * into v_existing from public.leaderboard_rewards where week_key = v_week and user_id = v_uid;
    return jsonb_build_object('ok', false, 'error', 'already_claimed', 'week', v_week,
                              'coins_awarded', v_existing.coins_awarded, 'rank', v_existing.rank);
  end if;
  perform public.grant_coins(v_uid, v_coins, 'weekly_leaderboard', v_week);
  if v_badge is not null then
    insert into public.user_badges(user_id, badge_key) values (v_uid, v_badge) on conflict do nothing;
  end if;
  update public.profiles set league_last_claim = v_week where id = v_uid;
  return jsonb_build_object('ok', true, 'week', v_week, 'rank', v_rank,
                            'tier', coalesce(v_profile.league_tier, 'bronze'),
                            'coins_awarded', v_coins, 'badge', v_badge);
end $fn$;

-- ---------------------------------------------------------------------------
-- §2.6 ed_ensure_profile(p_user uuid, p_email text) — must only ensure the caller's own row
-- ---------------------------------------------------------------------------
revoke execute on function public.ed_ensure_profile(uuid, text) from public, anon;
grant execute on function public.ed_ensure_profile(uuid, text) to authenticated, service_role;

create or replace function public.ed_ensure_profile(p_user uuid, p_email text)
returns void
language plpgsql
security definer
set search_path = public
as $fn$
begin
  if p_user is null then return; end if;
  -- Signed-in clients may only ensure their own profile. service_role (admin/edge functions)
  -- keeps full access. auth.role() reads the JWT role claim, which stays 'service_role' even
  -- inside a SECURITY DEFINER function.
  if coalesce(auth.role(), '') <> 'service_role' and auth.uid() is distinct from p_user then
    raise exception 'forbidden';
  end if;
  perform public.ed_ensure_profile(p_user);
  update public.profiles set id = user_id, email = coalesce(email, p_email) where user_id = p_user;
end $fn$;

-- ---------------------------------------------------------------------------
-- §2.4 ed_sync_profile — ignore client supplied xp / level / streak
-- ---------------------------------------------------------------------------
revoke execute on function public.ed_sync_profile(text, text, text, text, integer, text, integer) from public, anon;
grant execute on function public.ed_sync_profile(text, text, text, text, integer, text, integer) to authenticated, service_role;

create or replace function public.ed_sync_profile(
  p_username text default null,
  p_display_name text default null,
  p_avatar text default null,
  p_bio text default null,
  p_xp integer default null,
  p_level text default null,
  p_streak integer default null)
returns jsonb
language plpgsql
security definer
set search_path = public
as $fn$
declare
  v_uid uuid := auth.uid();
  v_user text := nullif(lower(trim(coalesce(p_username, ''))), '');
begin
  if v_uid is null then raise exception 'not authenticated'; end if;
  perform public.ed_ensure_profile();
  if v_user is not null then
    if v_user !~ '^[a-z0-9_]{3,24}$' then raise exception 'invalid username'; end if;
    if exists (select 1 from public.ed_profiles where lower(username) = v_user and user_id <> v_uid) then
      raise exception 'username taken';
    end if;
  end if;
  -- p_xp, p_level and p_streak are still accepted (same signature, no client breakage) but
  -- IGNORED: xp/level/streak are server-owned statistics and are no longer writable from the client.
  update public.ed_profiles set
    username = coalesce(v_user, username),
    display_name = coalesce(nullif(trim(coalesce(p_display_name, '')), ''), display_name),
    avatar = coalesce(nullif(trim(coalesce(p_avatar, '')), ''), avatar),
    bio = coalesce(nullif(trim(coalesce(p_bio, '')), ''), bio),
    last_active = now(),
    updated_at = now()
  where user_id = v_uid;
  return public.ed_social_card(v_uid);
end $fn$;

-- ---------------------------------------------------------------------------
-- §1.2 ed_profiles — no public read, no unconstrained self-write
-- ---------------------------------------------------------------------------
-- The app never reads ed_profiles directly (verified: 0 references in index.html); every
-- public profile read goes through ed_social_profile()/ed_social_search() (SECURITY DEFINER),
-- so the table itself only needs "own row" access.
drop policy if exists ed_profiles_select on public.ed_profiles;
drop policy if exists ed_profiles_update_own on public.ed_profiles;
drop policy if exists ed_profiles_insert_own on public.ed_profiles;

create policy ed_profiles_select_own on public.ed_profiles
  for select to authenticated
  using (auth.uid() = user_id);

create policy ed_profiles_update_own on public.ed_profiles
  for update to authenticated
  using (auth.uid() = user_id)
  with check (auth.uid() = user_id);

create policy ed_profiles_insert_own on public.ed_profiles
  for insert to authenticated
  with check (auth.uid() = user_id);

-- Keep direct table access closed for anon (it already had no privileges) and never grant
-- INSERT/UPDATE/DELETE on ed_profiles to client roles: all writes go through the RPCs.
revoke all on table public.ed_profiles from anon;

-- Guard trigger: even if a table GRANT is added later, a client role can only change the
-- safe display columns. Server-owned columns are rejected on UPDATE and forced to their
-- defaults on INSERT. SECURITY DEFINER functions run as the owner, so they are unaffected.
create or replace function public.ed_profiles_guard_client_writes()
returns trigger
language plpgsql
set search_path = public
as $fn$
begin
  if current_user not in ('authenticated', 'anon') then
    return new;
  end if;
  if tg_op = 'UPDATE' then
    if new.user_id is distinct from old.user_id
       or new.xp is distinct from old.xp
       or new.level is distinct from old.level
       or new.streak is distinct from old.streak
       or new.username is distinct from old.username
       or new.friend_code is distinct from old.friend_code
       or new.created_at is distinct from old.created_at
       or new.name_changes is distinct from old.name_changes
       or new.name_changed_at is distinct from old.name_changed_at then
      raise exception 'protected_profile_fields' using errcode = '42501';
    end if;
    return new;
  end if;
  new.xp := 0;
  new.level := 'A1';
  new.streak := 0;
  new.username := null;
  new.friend_code := null;
  new.name_changes := 0;
  new.name_changed_at := null;
  return new;
end $fn$;

drop trigger if exists ed_profiles_guard_client_writes on public.ed_profiles;
create trigger ed_profiles_guard_client_writes
  before insert or update on public.ed_profiles
  for each row execute function public.ed_profiles_guard_client_writes();

-- ---------------------------------------------------------------------------
-- §2.5 ed_friend_requests — the sender can never accept/alter a request
-- ---------------------------------------------------------------------------
-- No UPDATE policy at all: status changes happen only inside ed_friend_request_respond()
-- (SECURITY DEFINER, checks addressee_id = auth.uid()). Senders cancel through
-- ed_friend_request_cancel() (see 20261230_03_rpc_compat_wrappers.sql).
drop policy if exists ed_friend_requests_update on public.ed_friend_requests;
drop policy if exists ed_friend_requests_insert on public.ed_friend_requests;
drop policy if exists ed_friend_requests_select on public.ed_friend_requests;

create policy ed_friend_requests_select on public.ed_friend_requests
  for select to authenticated
  using (auth.uid() = requester_id or auth.uid() = addressee_id);

create policy ed_friend_requests_insert on public.ed_friend_requests
  for insert to authenticated
  with check (auth.uid() = requester_id and status = 'pending' and addressee_id <> requester_id);

revoke all on table public.ed_friend_requests from anon;

-- ---------------------------------------------------------------------------
-- §2.10 ed_challenge_submit / ed_room_score — clamp client supplied scores
-- ---------------------------------------------------------------------------
-- Scores are still computed on the client today (the app has no server-side answer log for
-- challenges/rooms yet), so the best safe step without breaking the feature is a hard ceiling
-- of 100 per submission plus no anon execution.
revoke execute on function public.ed_challenge_submit(uuid, integer) from public, anon;
revoke execute on function public.ed_room_score(uuid, integer) from public, anon;
grant execute on function public.ed_challenge_submit(uuid, integer) to authenticated;
grant execute on function public.ed_room_score(uuid, integer) to authenticated;

create or replace function public.ed_challenge_submit(p_id uuid, p_score integer)
returns jsonb
language plpgsql
security definer
set search_path = public
as $fn$
declare v_uid uuid := auth.uid(); c public.ed_challenges;
begin
  if v_uid is null then raise exception 'not authenticated'; end if;
  p_score := greatest(0, least(coalesce(p_score, 0), 100));
  select * into c from public.ed_challenges where id = p_id and v_uid in (challenger, opponent);
  if not found then raise exception 'challenge not found'; end if;
  if c.status not in ('pending', 'active') then raise exception 'challenge closed'; end if;
  if v_uid = c.challenger then
    update public.ed_challenges set challenger_score = p_score,
      status = case when opponent_score is not null then 'done' else 'active' end
     where id = p_id returning * into c;
  else
    update public.ed_challenges set opponent_score = p_score,
      status = case when challenger_score is not null then 'done' else 'active' end
     where id = p_id returning * into c;
  end if;
  if c.status = 'done' then
    update public.ed_challenges set winner = case
        when c.challenger_score > c.opponent_score then c.challenger
        when c.opponent_score > c.challenger_score then c.opponent else null end
     where id = p_id returning * into c;
  end if;
  return to_jsonb(c);
end $fn$;

create or replace function public.ed_room_score(p_room uuid, p_score integer)
returns jsonb
language plpgsql
security definer
set search_path = public
as $fn$
declare v_uid uuid := auth.uid();
begin
  if v_uid is null then raise exception 'not authenticated'; end if;
  p_score := greatest(0, least(coalesce(p_score, 0), 100));
  update public.ed_room_members
     set score = greatest(score, p_score), last_seen_at = now()
   where room_id = p_room and user_id = v_uid;
  if not found then raise exception 'not a member'; end if;
  return jsonb_build_object('ok', true);
end $fn$;

notify pgrst, 'reload schema';
