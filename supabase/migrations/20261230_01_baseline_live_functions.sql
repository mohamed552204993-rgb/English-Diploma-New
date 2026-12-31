-- 2026-12-30 — Baseline definitions for live functions that had NO migration file in the repo.
--
-- Source: live database seerwlfzfbiunhghynch, read with pg_get_functiondef on 2026-12-30,
-- BEFORE the security hardening in 20261230_02_security_hardening.sql.
--
-- Each block creates the function ONLY when it does not exist yet. On the live database
-- (where these functions already exist) this file is a no-op, so it can never overwrite the
-- hardened versions applied by the later migrations. It is here so a fresh database can be
-- rebuilt from supabase/migrations/ and the repo becomes the single source of truth.

do $do$
begin
  -- 1) grant_coins(uuid, int, text, text) — internal coin ledger writer (no repo file before).
  if to_regprocedure('public.grant_coins(uuid,integer,text,text)') is null then
    execute $sql$
      create function public.grant_coins(p_user uuid, p_amount integer, p_reason text, p_ref text)
      returns integer language plpgsql security definer set search_path to 'public' as $fn$
      declare v_bal int;
      begin
        if p_amount = 0 then
          select coins into v_bal from public.profiles where id = p_user;
          return coalesce(v_bal, 0);
        end if;
        insert into public.coin_ledger(user_id, amount, reason, ref)
        values (p_user, p_amount, p_reason, p_ref);
        update public.profiles set coins = greatest(0, coalesce(coins, 0) + p_amount)
         where id = p_user returning coins into v_bal;
        return coalesce(v_bal, 0);
      end $fn$;
    $sql$;
  end if;

  -- 2) add_league_points(int, text) — legacy league points writer (no repo file before).
  if to_regprocedure('public.add_league_points(integer,text)') is null then
    execute $sql$
      create function public.add_league_points(p_points integer, p_reason text default 'xp')
      returns jsonb language plpgsql security definer set search_path to 'public' as $fn$
      declare v_uid uuid := auth.uid(); v_week text := public.current_week_key(); v_pts int;
      begin
        if v_uid is null then
          return jsonb_build_object('ok', false, 'error', 'not_authenticated');
        end if;
        update public.profiles set
          league_points = case when league_week is distinct from v_week
                               then greatest(0, coalesce(p_points, 0))
                               else greatest(0, coalesce(league_points, 0) + coalesce(p_points, 0)) end,
          league_week = v_week,
          league_tier = coalesce(league_tier, 'bronze')
         where id = v_uid returning league_points into v_pts;
        return jsonb_build_object('ok', true, 'week', v_week, 'league_points', coalesce(v_pts, 0));
      end $fn$;
    $sql$;
  end if;

  -- 3) claim_weekly_reward() — weekly leaderboard reward claim (no repo file before).
  if to_regprocedure('public.claim_weekly_reward()') is null then
    execute $sql$
      create function public.claim_weekly_reward()
      returns jsonb language plpgsql security definer set search_path to 'public' as $fn$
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
        insert into public.leaderboard_rewards(week_key, user_id, rank, tier, coins_awarded, badge_key, claimed_at)
        values (v_week, v_uid, v_rank::int, coalesce(v_profile.league_tier, 'bronze'), v_coins, v_badge, now())
        on conflict (week_key, user_id) do update set
          rank = excluded.rank, tier = excluded.tier, coins_awarded = excluded.coins_awarded,
          badge_key = excluded.badge_key, claimed_at = now();
        perform public.grant_coins(v_uid, v_coins, 'weekly_leaderboard', v_week);
        if v_badge is not null then
          insert into public.user_badges(user_id, badge_key) values (v_uid, v_badge) on conflict do nothing;
        end if;
        update public.profiles set league_last_claim = v_week where id = v_uid;
        return jsonb_build_object('ok', true, 'week', v_week, 'rank', v_rank,
                                  'tier', coalesce(v_profile.league_tier, 'bronze'),
                                  'coins_awarded', v_coins, 'badge', v_badge);
      end $fn$;
    $sql$;
  end if;

  -- 4) ed_sync_profile(...) — profile sync that used to accept xp/level/streak from the client.
  if to_regprocedure('public.ed_sync_profile(text,text,text,text,integer,text,integer)') is null then
    execute $sql$
      create function public.ed_sync_profile(
        p_username text default null, p_display_name text default null, p_avatar text default null,
        p_bio text default null, p_xp integer default null, p_level text default null,
        p_streak integer default null)
      returns jsonb language plpgsql security definer set search_path to 'public' as $fn$
      declare v_uid uuid := auth.uid();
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
        update public.ed_profiles set
          username = coalesce(v_user, username),
          display_name = coalesce(nullif(trim(coalesce(p_display_name, '')), ''), display_name),
          avatar = coalesce(nullif(trim(coalesce(p_avatar, '')), ''), avatar),
          bio = coalesce(nullif(trim(coalesce(p_bio, '')), ''), bio),
          xp = coalesce(p_xp, xp),
          level = coalesce(nullif(trim(coalesce(p_level, '')), ''), level),
          streak = coalesce(p_streak, streak),
          last_active = now(), updated_at = now()
         where user_id = v_uid;
        return public.ed_social_card(v_uid);
      end $fn$;
    $sql$;
  end if;

  -- 5) ed_challenge_submit(uuid, int) — friend challenge score (no repo file before).
  if to_regprocedure('public.ed_challenge_submit(uuid,integer)') is null then
    execute $sql$
      create function public.ed_challenge_submit(p_id uuid, p_score integer)
      returns jsonb language plpgsql security definer set search_path to 'public' as $fn$
      declare v_uid uuid := auth.uid(); c public.ed_challenges;
      begin
        select * into c from public.ed_challenges where id = p_id and v_uid in (challenger, opponent);
        if not found then raise exception 'challenge not found'; end if;
        if c.status not in ('pending', 'active') then raise exception 'challenge closed'; end if;
        if v_uid = c.challenger then
          update public.ed_challenges set challenger_score = greatest(0, p_score),
            status = case when opponent_score is not null then 'done' else 'active' end
           where id = p_id returning * into c;
        else
          update public.ed_challenges set opponent_score = greatest(0, p_score),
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
    $sql$;
  end if;

  -- 6) ed_room_score(uuid, int) — study room score (no repo file before).
  if to_regprocedure('public.ed_room_score(uuid,integer)') is null then
    execute $sql$
      create function public.ed_room_score(p_room uuid, p_score integer)
      returns jsonb language plpgsql security definer set search_path to 'public' as $fn$
      declare v_uid uuid := auth.uid();
      begin
        update public.ed_room_members
           set score = greatest(score, coalesce(p_score, 0)), last_seen_at = now()
         where room_id = p_room and user_id = v_uid;
        if not found then raise exception 'not a member'; end if;
        return jsonb_build_object('ok', true);
      end $fn$;
    $sql$;
  end if;

  -- 7) ed_social_ensure_profile(uuid) — creates the ed_profiles row for a user (no repo file before).
  if to_regprocedure('public.ed_social_ensure_profile(uuid)') is null then
    execute $sql$
      create function public.ed_social_ensure_profile(p_uid uuid)
      returns void language plpgsql security definer set search_path to 'public' as $fn$
      begin
        insert into public.ed_profiles(user_id, display_name)
        values (p_uid, coalesce(
          nullif(trim((select raw_user_meta_data->>'full_name' from auth.users where id = p_uid)), ''),
          nullif(trim((select raw_user_meta_data->>'name' from auth.users where id = p_uid)), ''),
          'طالب'))
        on conflict (user_id) do nothing;
      end $fn$;
    $sql$;
  end if;
end $do$;
