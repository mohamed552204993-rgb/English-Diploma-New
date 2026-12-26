-- English Diploma: leaderboard + weekly leagues/cups + awards + redeem codes
-- (Mohammed spec 2026-12-26)
--
-- Run ONCE in the Supabase SQL Editor of project seerwlfzfbiunhghynch.
-- Safe to re-run: IF NOT EXISTS / CREATE OR REPLACE / ON CONFLICT DO NOTHING.
-- No secret keys belong in this file.
--
-- Live schema verified 2026-12-26 via the public (publishable) key before
-- writing this: progress, daily_champion_scores, profiles(display_name,
-- referral_code), subscriptions, referrals, ed_certificates,
-- ed_wallets(user_id, gems, energy, updated_at), ed_gem_awards,
-- ed_support_tickets exist; ed_wallet / ed_chests / ed_xp_events /
-- ed_league_members / ed_awards / ed_redeem_codes do NOT. The OpenAPI root
-- now requires a secret key, so columns were probed per-table instead.
-- Gem rewards therefore credit public.ed_wallets.gems (guarded: skipped
-- cleanly if that table is absent). Pro-day codes reuse
-- public.ed_grant_days(uuid,int,text,text) when present.
--
-- Rules implemented:
--   * Real users only. No seeded/fake players, no e-mail ever returned.
--     Display name = profiles.display_name, else auth metadata name,
--     else a stable pseudonym (never the e-mail local part).
--   * XP is server-validated: per-source caps + 500 XP/day cap
--     (Asia/Riyadh day) + idempotency key per user. The client still
--     reports that a lesson happened (lessons are local), so this bounds
--     abuse; it cannot independently verify each answer.
--   * Weekly league: Monday-Sunday (Asia/Riyadh), groups of 30 per tier,
--     exactly 8 tiers (0 Stone .. 7 Champions; Mohammed's list:
--     الحجري، البرونزي، الحديدي، الفضي، الذهبي، البلاتيني، الماسي،
--     دوري الأبطال). Top 10 promoted, bottom 5 relegated
--     (relegation only in groups of 16+, never overlapping promotion,
--     and only players with weekly_xp > 0 move or win).
--   * Weekly cup awards: 1st gold 50 gems, 2nd silver 30, 3rd bronze 20,
--     promoted players +10 gems. Awards are unique per user/season/kind.
--   * Finalisation is lazy (first XP/league call of a new week finalises
--     past weeks) so no cron is required; ed_finalize_week() also exists
--     for the admin / service role.
--   * Existing progress is seeded once: progress.data->>'xp' (the app's
--     S.xp) becomes one 'seed:progress:v1' event per user. It counts to
--     the global total only, NOT to the current week, so nobody starts
--     the league week ahead. Re-running never double-seeds.

create extension if not exists pgcrypto;

-- ---------------------------------------------------------------- tables
create table if not exists public.ed_league_seasons (
  id           uuid primary key default gen_random_uuid(),
  week_start   date not null unique,            -- Monday, Asia/Riyadh
  week_end     date not null,                   -- Sunday
  status       text not null default 'active'
               check (status in ('active','finalized')),
  finalized_at timestamptz,
  created_at   timestamptz not null default now()
);

create table if not exists public.ed_league_groups (
  id         uuid primary key default gen_random_uuid(),
  season_id  uuid not null references public.ed_league_seasons(id) on delete cascade,
  tier       int  not null check (tier between 0 and 7),
  group_no   int  not null check (group_no >= 1),
  created_at timestamptz not null default now(),
  unique (season_id, tier, group_no)
);

create table if not exists public.ed_league_standing (
  user_id    uuid primary key references auth.users(id) on delete cascade,
  tier       int not null default 0 check (tier between 0 and 7),
  updated_at timestamptz not null default now()
);

create table if not exists public.ed_league_members (
  id         uuid primary key default gen_random_uuid(),
  season_id  uuid not null references public.ed_league_seasons(id) on delete cascade,
  group_id   uuid not null references public.ed_league_groups(id) on delete cascade,
  user_id    uuid not null references auth.users(id) on delete cascade,
  tier       int  not null check (tier between 0 and 7),
  weekly_xp  int  not null default 0 check (weekly_xp >= 0),
  final_rank int,
  outcome    text check (outcome in ('promoted','stayed','relegated')),
  joined_at  timestamptz not null default now(),
  unique (season_id, user_id)
);
-- Converge installs that ran an earlier draft of this file (10 tiers,
-- 0..9): clamp any tier above Champions (7) and re-assert the 0..7
-- checks. No-op on a fresh install. Mohammed's 8 tiers only:
-- 0 Stone الحجري, 1 Bronze البرونزي, 2 Iron الحديدي, 3 Silver الفضي,
-- 4 Gold الذهبي, 5 Platinum البلاتيني, 6 Diamond الماسي,
-- 7 Champions دوري الأبطال.
alter table public.ed_league_groups   drop constraint if exists ed_league_groups_tier_check;
alter table public.ed_league_standing drop constraint if exists ed_league_standing_tier_check;
alter table public.ed_league_members  drop constraint if exists ed_league_members_tier_check;
update public.ed_league_groups   set tier = 7 where tier > 7;
update public.ed_league_standing set tier = 7 where tier > 7;
update public.ed_league_members  set tier = 7 where tier > 7;
alter table public.ed_league_groups
  add constraint ed_league_groups_tier_check   check (tier between 0 and 7);
alter table public.ed_league_standing
  add constraint ed_league_standing_tier_check check (tier between 0 and 7);
alter table public.ed_league_members
  add constraint ed_league_members_tier_check  check (tier between 0 and 7);
create index if not exists ed_league_members_group_idx
  on public.ed_league_members (group_id, weekly_xp desc);
create index if not exists ed_league_members_season_idx
  on public.ed_league_members (season_id, weekly_xp desc);

create table if not exists public.ed_xp_events (
  id         uuid primary key default gen_random_uuid(),
  user_id    uuid not null references auth.users(id) on delete cascade,
  event_key  text not null check (char_length(event_key) between 1 and 160),
  source     text not null check (source in
               ('answer','lesson_complete','curr_lesson','unit_exam',
                'level_exam','daily_champion','streak_bonus','other',
                'seed_progress')),
  xp         int  not null check (xp between 1 and 100000),
  meta       jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  unique (user_id, event_key)
);
create index if not exists ed_xp_events_user_day_idx
  on public.ed_xp_events (user_id, created_at desc);

create table if not exists public.ed_xp_totals (
  user_id    uuid primary key references auth.users(id) on delete cascade,
  total_xp   int not null default 0 check (total_xp >= 0),
  updated_at timestamptz not null default now()
);
create index if not exists ed_xp_totals_rank_idx
  on public.ed_xp_totals (total_xp desc);

create table if not exists public.ed_awards (
  id         uuid primary key default gen_random_uuid(),
  user_id    uuid not null references auth.users(id) on delete cascade,
  season_id  uuid references public.ed_league_seasons(id) on delete set null,
  kind       text not null check (kind in
               ('weekly_cup_gold','weekly_cup_silver','weekly_cup_bronze',
                'promotion','league_champion')),
  tier       int,
  rank       int,
  gems       int not null default 0 check (gems >= 0),
  title_ar   text not null,
  title_en   text not null,
  created_at timestamptz not null default now(),
  unique (user_id, season_id, kind)
);

create table if not exists public.ed_redeem_codes (
  id               uuid primary key default gen_random_uuid(),
  code             text not null unique
                   check (code = upper(code) and char_length(code) between 3 and 40),
  kind             text not null check (kind in ('discount_percent','pro_days','gems')),
  value            int  not null check (value > 0),
  max_redemptions  int  check (max_redemptions is null or max_redemptions > 0),
  redeemed_count   int  not null default 0 check (redeemed_count >= 0),
  starts_at        timestamptz,
  expires_at       timestamptz,
  active           boolean not null default true,
  note             text,
  created_by       uuid references auth.users(id) on delete set null,
  created_at       timestamptz not null default now(),
  check (kind <> 'discount_percent' or value between 1 and 100),
  check (kind <> 'pro_days' or value between 1 and 365),
  check (kind <> 'gems' or value between 1 and 10000)
);

create table if not exists public.ed_redeem_redemptions (
  id               uuid primary key default gen_random_uuid(),
  code_id          uuid not null references public.ed_redeem_codes(id) on delete cascade,
  user_id          uuid not null references auth.users(id) on delete cascade,
  kind             text not null,
  value            int  not null,
  status           text not null default 'applied'
                   check (status in ('applied','pending_payment')),
  created_at       timestamptz not null default now(),
  unique (code_id, user_id)
);

-- ------------------------------------------------------------------- RLS
-- Writes happen solely inside the SECURITY DEFINER RPCs below. Clients may
-- read only their own rows; boards are served by RPCs that never expose
-- e-mails or user ids of other players. Redeem codes are not readable at
-- all (no enumeration).
alter table public.ed_league_seasons     enable row level security;
alter table public.ed_league_groups      enable row level security;
alter table public.ed_league_standing    enable row level security;
alter table public.ed_league_members     enable row level security;
alter table public.ed_xp_events          enable row level security;
alter table public.ed_xp_totals          enable row level security;
alter table public.ed_awards             enable row level security;
alter table public.ed_redeem_codes       enable row level security;
alter table public.ed_redeem_redemptions enable row level security;

revoke all on public.ed_league_seasons, public.ed_league_groups,
  public.ed_league_standing, public.ed_league_members, public.ed_xp_events,
  public.ed_xp_totals, public.ed_awards, public.ed_redeem_codes,
  public.ed_redeem_redemptions from anon, authenticated;

drop policy if exists ed_seasons_read on public.ed_league_seasons;
create policy ed_seasons_read on public.ed_league_seasons
  for select to authenticated using (true);
drop policy if exists ed_standing_own on public.ed_league_standing;
create policy ed_standing_own on public.ed_league_standing
  for select to authenticated using (auth.uid() = user_id);
drop policy if exists ed_members_own on public.ed_league_members;
create policy ed_members_own on public.ed_league_members
  for select to authenticated using (auth.uid() = user_id);
drop policy if exists ed_xp_events_own on public.ed_xp_events;
create policy ed_xp_events_own on public.ed_xp_events
  for select to authenticated using (auth.uid() = user_id);
drop policy if exists ed_xp_totals_own on public.ed_xp_totals;
create policy ed_xp_totals_own on public.ed_xp_totals
  for select to authenticated using (auth.uid() = user_id);
drop policy if exists ed_awards_own on public.ed_awards;
create policy ed_awards_own on public.ed_awards
  for select to authenticated using (auth.uid() = user_id);
drop policy if exists ed_redemptions_own on public.ed_redeem_redemptions;
create policy ed_redemptions_own on public.ed_redeem_redemptions
  for select to authenticated using (auth.uid() = user_id);

grant select on public.ed_league_seasons, public.ed_league_standing,
  public.ed_league_members, public.ed_xp_events, public.ed_xp_totals,
  public.ed_awards, public.ed_redeem_redemptions to authenticated;

-- --------------------------------------------------------------- helpers
create or replace function public.ed_week_start(p_ts timestamptz default now())
returns date language sql stable as $$
  select date_trunc('week', (p_ts at time zone 'Asia/Riyadh'))::date
$$;

create or replace function public.ed_tier_name(p_tier int, p_lang text default 'ar')
returns text language sql immutable as $$
  select case when p_lang = 'en' then
    (array['Stone','Bronze','Iron','Silver','Gold','Platinum',
           'Diamond','Champions'])[least(7,greatest(0,p_tier))+1]
  else
    (array['الحجري','البرونزي','الحديدي','الفضي','الذهبي','البلاتيني',
           'الماسي','دوري الأبطال'])[least(7,greatest(0,p_tier))+1]
  end
$$;

-- Public display name. NEVER falls back to the e-mail address.
create or replace function public.ed_display_name(p_user uuid)
returns text language plpgsql stable security definer set search_path = public as $$
declare n text;
begin
  select nullif(btrim(display_name), '') into n
    from public.profiles where user_id = p_user;
  if n is not null then return left(n, 40); end if;
  select nullif(btrim(coalesce(raw_user_meta_data->>'full_name',
                               raw_user_meta_data->>'name', '')), '')
    into n from auth.users where id = p_user;
  if n is not null then return left(n, 40); end if;
  return 'متعلّم ' || upper(substr(md5(p_user::text), 1, 4));
end $$;

create or replace function public.ed_lb_is_admin()
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce(auth.role(), '') = 'service_role'
      or current_user in ('postgres', 'service_role', 'supabase_admin')
      or lower(coalesce(auth.jwt()->>'email', '')) = 'mohamed552204993@gmail.com'
$$;

-- Credit gems to the live wallet (ed_wallets). No-op if it is absent.
create or replace function public.ed_credit_gems(p_user uuid, p_gems int)
returns boolean language plpgsql security definer set search_path = public as $$
begin
  if p_gems <= 0 or to_regclass('public.ed_wallets') is null then
    return false;
  end if;
  insert into public.ed_wallets (user_id, gems) values (p_user, p_gems)
  on conflict (user_id) do update
    set gems = public.ed_wallets.gems + excluded.gems, updated_at = now();
  return true;
exception when others then
  return false;  -- wallet shape drift must not break league finalisation
end $$;

create or replace function public.ed_ensure_season(p_week date default null)
returns public.ed_league_seasons
language plpgsql security definer set search_path = public as $$
declare s public.ed_league_seasons; w date := coalesce(p_week, public.ed_week_start());
begin
  insert into public.ed_league_seasons (week_start, week_end)
  values (w, w + 6) on conflict (week_start) do nothing;
  select * into s from public.ed_league_seasons where week_start = w;
  return s;
end $$;

-- Join (or fetch) the user's group for a season: first group of their tier
-- with a free seat (<30), otherwise a new group.
create or replace function public.ed_join_league(p_user uuid, p_season uuid)
returns public.ed_league_members
language plpgsql security definer set search_path = public as $$
declare m public.ed_league_members; t int; g public.ed_league_groups;
begin
  select * into m from public.ed_league_members
   where season_id = p_season and user_id = p_user;
  if found then return m; end if;
  insert into public.ed_league_standing (user_id) values (p_user)
  on conflict (user_id) do nothing;
  select tier into t from public.ed_league_standing where user_id = p_user;
  -- serialise group assignment per season+tier
  perform pg_advisory_xact_lock(hashtext('ed_league:' || p_season::text || ':' || t));
  select * into m from public.ed_league_members
   where season_id = p_season and user_id = p_user;
  if found then return m; end if;
  select gr.* into g
    from public.ed_league_groups gr
    left join public.ed_league_members mm on mm.group_id = gr.id
   where gr.season_id = p_season and gr.tier = t
   group by gr.id
  having count(mm.id) < 30
   order by gr.group_no
   limit 1;
  if not found then
    insert into public.ed_league_groups (season_id, tier, group_no)
    values (p_season, t,
            coalesce((select max(group_no) from public.ed_league_groups
                       where season_id = p_season and tier = t), 0) + 1)
    returning * into g;
  end if;
  insert into public.ed_league_members (season_id, group_id, user_id, tier)
  values (p_season, g.id, p_user, t)
  on conflict (season_id, user_id) do nothing
  returning * into m;
  if m.id is null then
    select * into m from public.ed_league_members
     where season_id = p_season and user_id = p_user;
  end if;
  return m;
end $$;

-- Finalise one season: ranks, promotion/relegation, cup awards, gems.
-- Idempotent: an already-finalized season is returned unchanged.
create or replace function public.ed_finalize_season(p_season uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  s public.ed_league_seasons;
  r record; promoted int := 0; relegated int := 0; awarded int := 0;
  gems_total int := 0; new_tier int; award_kind text; award_gems int;
begin
  select * into s from public.ed_league_seasons where id = p_season for update;
  if not found then return jsonb_build_object('ok', false, 'reason', 'no_season'); end if;
  if s.status = 'finalized' then
    return jsonb_build_object('ok', true, 'already_finalized', true,
                              'week_start', s.week_start);
  end if;

  for r in
    select m.id, m.user_id, m.tier, m.weekly_xp,
           row_number() over (partition by m.group_id
                              order by m.weekly_xp desc, m.joined_at, m.user_id) as rnk,
           count(*)     over (partition by m.group_id) as group_size
      from public.ed_league_members m
     where m.season_id = p_season
  loop
    new_tier := r.tier;
    if r.weekly_xp > 0 and r.rnk <= 10 and r.tier < 7 then
      new_tier := r.tier + 1; promoted := promoted + 1;
    elsif r.group_size >= 16 and r.rnk > 10 and r.rnk > r.group_size - 5
          and r.tier > 0 then
      new_tier := r.tier - 1; relegated := relegated + 1;
    end if;

    update public.ed_league_members
       set final_rank = r.rnk,
           outcome = case when new_tier > r.tier then 'promoted'
                          when new_tier < r.tier then 'relegated'
                          else 'stayed' end
     where id = r.id;
    insert into public.ed_league_standing (user_id, tier, updated_at)
    values (r.user_id, new_tier, now())
    on conflict (user_id) do update
      set tier = excluded.tier, updated_at = now();

    if r.weekly_xp > 0 and r.rnk <= 3 then
      award_kind := (array['weekly_cup_gold','weekly_cup_silver',
                           'weekly_cup_bronze'])[r.rnk];
      award_gems := (array[50,30,20])[r.rnk];
      insert into public.ed_awards
        (user_id, season_id, kind, tier, rank, gems, title_ar, title_en)
      values (r.user_id, p_season, award_kind, r.tier, r.rnk, award_gems,
              (array['كأس الأسبوع الذهبي','كأس الأسبوع الفضي',
                     'كأس الأسبوع البرونزي'])[r.rnk],
              (array['Weekly Gold Cup','Weekly Silver Cup',
                     'Weekly Bronze Cup'])[r.rnk])
      on conflict (user_id, season_id, kind) do nothing;
      if found then
        awarded := awarded + 1; gems_total := gems_total + award_gems;
        perform public.ed_credit_gems(r.user_id, award_gems);
      end if;
    end if;

    if new_tier > r.tier then
      insert into public.ed_awards
        (user_id, season_id, kind, tier, rank, gems, title_ar, title_en)
      values (r.user_id, p_season, 'promotion', new_tier, r.rnk, 10,
              case when new_tier = 7 then 'صعود إلى دوري الأبطال'
                   else 'صعود إلى الدوري ' || public.ed_tier_name(new_tier, 'ar') end,
              'Promoted to ' || public.ed_tier_name(new_tier, 'en') || ' League')
      on conflict (user_id, season_id, kind) do nothing;
      if found then
        awarded := awarded + 1; gems_total := gems_total + 10;
        perform public.ed_credit_gems(r.user_id, 10);
      end if;
    end if;
  end loop;

  update public.ed_league_seasons
     set status = 'finalized', finalized_at = now() where id = p_season;
  return jsonb_build_object('ok', true, 'week_start', s.week_start,
    'promoted', promoted, 'relegated', relegated,
    'awards', awarded, 'gems_credited', gems_total);
end $$;

-- Lazy finalisation of every past week (no cron needed).
create or replace function public.ed_finalize_due()
returns void language plpgsql security definer set search_path = public as $$
declare s record;
begin
  for s in select id from public.ed_league_seasons
            where status = 'active' and week_start < public.ed_week_start()
            order by week_start
  loop
    perform public.ed_finalize_season(s.id);
  end loop;
end $$;

revoke all on function public.ed_week_start(timestamptz),
  public.ed_tier_name(int, text), public.ed_display_name(uuid),
  public.ed_lb_is_admin(), public.ed_credit_gems(uuid, int),
  public.ed_ensure_season(date), public.ed_join_league(uuid, uuid),
  public.ed_finalize_season(uuid), public.ed_finalize_due()
  from public, anon, authenticated;

-- ------------------------------------------------------------------- RPCs
-- Record XP. p_event_key must be stable per earning event, e.g.
-- 'lesson:A1-l03:2026-12-26' or 'exam:unit:u12:<attempt-id>'.
-- Returns {ok, duplicate, xp_granted, xp_requested, capped, total_xp,
--          weekly_xp, tier, reason?}
create or replace function public.ed_record_xp(
  p_event_key text, p_source text, p_xp int,
  p_meta jsonb default '{}'::jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  uid uuid := auth.uid(); cap int; granted int; today_xp int; today_n int;
  ev public.ed_xp_events; s public.ed_league_seasons;
  m public.ed_league_members; tot int;
begin
  if uid is null then
    return jsonb_build_object('ok', false, 'reason', 'auth_required');
  end if;
  if p_event_key is null or char_length(btrim(p_event_key)) = 0
     or char_length(p_event_key) > 160 then
    return jsonb_build_object('ok', false, 'reason', 'bad_event_key');
  end if;
  cap := case p_source
           when 'answer' then 2
           when 'lesson_complete' then 30
           when 'curr_lesson' then 30
           when 'unit_exam' then 40
           when 'level_exam' then 100
           when 'daily_champion' then 100
           when 'streak_bonus' then 20
           when 'other' then 10
           else null end;
  if cap is null then
    return jsonb_build_object('ok', false, 'reason', 'bad_source');
  end if;
  if p_xp is null or p_xp <= 0 then
    return jsonb_build_object('ok', false, 'reason', 'bad_xp');
  end if;

  -- idempotent replay: same key returns the original grant, adds nothing
  select * into ev from public.ed_xp_events
   where user_id = uid and event_key = p_event_key;
  if found then
    select coalesce(total_xp, 0) into tot from public.ed_xp_totals
     where user_id = uid;
    return jsonb_build_object('ok', true, 'duplicate', true,
      'xp_granted', ev.xp, 'xp_requested', p_xp, 'capped', ev.xp < p_xp,
      'total_xp', coalesce(tot, 0));
  end if;

  perform public.ed_finalize_due();
  s := public.ed_ensure_season();
  m := public.ed_join_league(uid, s.id);

  select coalesce(sum(xp), 0), count(*) into today_xp, today_n
    from public.ed_xp_events
   where user_id = uid and source <> 'seed_progress'
     and (created_at at time zone 'Asia/Riyadh')::date
         = (now() at time zone 'Asia/Riyadh')::date;
  if today_n >= 200 then
    return jsonb_build_object('ok', false, 'reason', 'daily_event_cap');
  end if;
  granted := least(p_xp, cap, greatest(0, 500 - today_xp));
  if granted <= 0 then
    return jsonb_build_object('ok', false, 'reason', 'daily_xp_cap',
      'daily_cap', 500, 'today_xp', today_xp);
  end if;

  insert into public.ed_xp_events (user_id, event_key, source, xp, meta)
  values (uid, p_event_key, p_source, granted, coalesce(p_meta, '{}'::jsonb))
  on conflict (user_id, event_key) do nothing
  returning * into ev;
  if ev.id is null then  -- lost a concurrent race with the same key
    return jsonb_build_object('ok', true, 'duplicate', true,
      'xp_granted', 0, 'xp_requested', p_xp, 'capped', false);
  end if;

  insert into public.ed_xp_totals (user_id, total_xp)
  values (uid, granted)
  on conflict (user_id) do update
    set total_xp = public.ed_xp_totals.total_xp + excluded.total_xp,
        updated_at = now()
  returning total_xp into tot;

  update public.ed_league_members
     set weekly_xp = weekly_xp + granted
   where id = m.id returning weekly_xp into m.weekly_xp;

  return jsonb_build_object('ok', true, 'duplicate', false,
    'xp_granted', granted, 'xp_requested', p_xp,
    'capped', granted < p_xp, 'total_xp', tot,
    'weekly_xp', m.weekly_xp, 'tier', m.tier,
    'tier_name_ar', public.ed_tier_name(m.tier, 'ar'),
    'tier_name_en', public.ed_tier_name(m.tier, 'en'));
end $$;

create or replace function public.ed_leaderboard_global(p_limit int default 50)
returns jsonb language plpgsql security definer set search_path = public as $$
declare uid uuid := auth.uid(); lim int := least(100, greatest(1, coalesce(p_limit, 50)));
  s public.ed_league_seasons; rows jsonb; me jsonb; total_players int;
begin
  if uid is null then
    return jsonb_build_object('ok', false, 'reason', 'auth_required');
  end if;
  perform public.ed_finalize_due();
  s := public.ed_ensure_season();
  select count(*) into total_players from public.ed_xp_totals where total_xp > 0;
  with ranked as (
    select t.user_id, t.total_xp,
           coalesce(m.weekly_xp, 0) as weekly_xp,
           coalesce(st.tier, 0) as tier,
           row_number() over (order by t.total_xp desc, t.updated_at, t.user_id) as rnk
      from public.ed_xp_totals t
      left join public.ed_league_members m
        on m.user_id = t.user_id and m.season_id = s.id
      left join public.ed_league_standing st on st.user_id = t.user_id
     where t.total_xp > 0)
  select coalesce(jsonb_agg(jsonb_build_object(
           'rank', rnk, 'display_name', public.ed_display_name(user_id),
           'total_xp', total_xp, 'weekly_xp', weekly_xp, 'tier', tier,
           'tier_name_ar', public.ed_tier_name(tier, 'ar'),
           'is_me', user_id = uid) order by rnk), '[]'::jsonb)
    into rows from ranked where rnk <= lim;
  with ranked as (
    select t.user_id, t.total_xp,
           row_number() over (order by t.total_xp desc, t.updated_at, t.user_id) as rnk
      from public.ed_xp_totals t where t.total_xp > 0)
  select jsonb_build_object('rank', rnk, 'total_xp', total_xp,
           'display_name', public.ed_display_name(user_id))
    into me from ranked where user_id = uid;
  return jsonb_build_object('ok', true, 'rows', rows, 'me', me,
    'total_players', total_players, 'week_start', s.week_start);
end $$;

create or replace function public.ed_leaderboard_weekly(p_limit int default 50)
returns jsonb language plpgsql security definer set search_path = public as $$
declare uid uuid := auth.uid(); lim int := least(100, greatest(1, coalesce(p_limit, 50)));
  s public.ed_league_seasons; rows jsonb; me jsonb; total_players int;
begin
  if uid is null then
    return jsonb_build_object('ok', false, 'reason', 'auth_required');
  end if;
  perform public.ed_finalize_due();
  s := public.ed_ensure_season();
  select count(*) into total_players from public.ed_league_members
   where season_id = s.id and weekly_xp > 0;
  with ranked as (
    select m.user_id, m.weekly_xp, m.tier,
           row_number() over (order by m.weekly_xp desc, m.joined_at, m.user_id) as rnk
      from public.ed_league_members m
     where m.season_id = s.id and m.weekly_xp > 0)
  select coalesce(jsonb_agg(jsonb_build_object(
           'rank', rnk, 'display_name', public.ed_display_name(user_id),
           'weekly_xp', weekly_xp, 'tier', tier,
           'tier_name_ar', public.ed_tier_name(tier, 'ar'),
           'is_me', user_id = uid) order by rnk), '[]'::jsonb)
    into rows from ranked where rnk <= lim;
  with ranked as (
    select m.user_id, m.weekly_xp, m.tier,
           row_number() over (order by m.weekly_xp desc, m.joined_at, m.user_id) as rnk
      from public.ed_league_members m
     where m.season_id = s.id and m.weekly_xp > 0)
  select jsonb_build_object('rank', rnk, 'weekly_xp', weekly_xp, 'tier', tier)
    into me from ranked where user_id = uid;
  return jsonb_build_object('ok', true, 'rows', rows, 'me', me,
    'total_players', total_players,
    'week_start', s.week_start, 'week_end', s.week_end);
end $$;

-- My league group (joins the current week on first call).
create or replace function public.ed_my_league()
returns jsonb language plpgsql security definer set search_path = public as $$
declare uid uuid := auth.uid(); s public.ed_league_seasons;
  m public.ed_league_members; rows jsonb; my_rank int; group_size int;
  awards jsonb; tot int;
begin
  if uid is null then
    return jsonb_build_object('ok', false, 'reason', 'auth_required');
  end if;
  perform public.ed_finalize_due();
  s := public.ed_ensure_season();
  m := public.ed_join_league(uid, s.id);
  with ranked as (
    select mm.user_id, mm.weekly_xp,
           row_number() over (order by mm.weekly_xp desc, mm.joined_at, mm.user_id) as rnk,
           count(*) over () as n
      from public.ed_league_members mm where mm.group_id = m.group_id)
  select coalesce(jsonb_agg(jsonb_build_object(
           'rank', rnk, 'display_name', public.ed_display_name(user_id),
           'weekly_xp', weekly_xp, 'is_me', user_id = uid,
           'zone', case when rnk <= 10 then 'promotion'
                        when n >= 16 and rnk > n - 5 then 'relegation'
                        else 'safe' end) order by rnk), '[]'::jsonb),
         max(case when user_id = uid then rnk end), max(n)
    into rows, my_rank, group_size from ranked;
  select coalesce(jsonb_agg(jsonb_build_object(
           'kind', kind, 'title_ar', title_ar, 'title_en', title_en,
           'tier', tier, 'rank', rank, 'gems', gems,
           'created_at', created_at) order by created_at desc), '[]'::jsonb)
    into awards
    from (select * from public.ed_awards where user_id = uid
           order by created_at desc limit 20) a;
  select coalesce(total_xp, 0) into tot from public.ed_xp_totals
   where user_id = uid;
  return jsonb_build_object('ok', true,
    'season', jsonb_build_object('week_start', s.week_start,
      'week_end', s.week_end,
      'ends_at', ((s.week_end + 1)::timestamp at time zone 'Asia/Riyadh')),
    'tier', m.tier,
    'tier_name_ar', public.ed_tier_name(m.tier, 'ar'),
    'tier_name_en', public.ed_tier_name(m.tier, 'en'),
    'group_size', coalesce(group_size, 1), 'group_capacity', 30,
    'promotion_zone', 10, 'relegation_zone', 5,
    'my_rank', my_rank, 'my_weekly_xp', m.weekly_xp,
    'my_total_xp', coalesce(tot, 0),
    'rows', rows, 'awards', awards);
end $$;

create or replace function public.ed_my_awards(p_limit int default 50)
returns jsonb language plpgsql security definer set search_path = public as $$
declare uid uuid := auth.uid();
begin
  if uid is null then
    return jsonb_build_object('ok', false, 'reason', 'auth_required');
  end if;
  return jsonb_build_object('ok', true, 'awards', coalesce((
    select jsonb_agg(jsonb_build_object(
             'kind', kind, 'title_ar', title_ar, 'title_en', title_en,
             'tier', tier, 'rank', rank, 'gems', gems,
             'created_at', created_at) order by created_at desc)
      from (select * from public.ed_awards where user_id = uid
             order by created_at desc
             limit least(100, greatest(1, coalesce(p_limit, 50)))) a),
    '[]'::jsonb));
end $$;

-- Admin / service-role only. p_week_start null = finalise all due weeks.
create or replace function public.ed_finalize_week(p_week_start date default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare s public.ed_league_seasons; out jsonb := '[]'::jsonb; r record;
begin
  if not public.ed_lb_is_admin() then
    return jsonb_build_object('ok', false, 'reason', 'forbidden');
  end if;
  if p_week_start is not null then
    select * into s from public.ed_league_seasons where week_start = p_week_start;
    if not found then
      return jsonb_build_object('ok', false, 'reason', 'no_season');
    end if;
    return public.ed_finalize_season(s.id);
  end if;
  for r in select id from public.ed_league_seasons
            where status = 'active' and week_start < public.ed_week_start()
            order by week_start
  loop
    out := out || public.ed_finalize_season(r.id);
  end loop;
  return jsonb_build_object('ok', true, 'finalized', out);
end $$;

-- Redeem a discount / pro-days / gems code. A friend's referral code typed
-- here is recognised and redirected to the invite field (fallback info),
-- it is NOT consumed here.
create or replace function public.ed_redeem_code(p_code text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  uid uuid := auth.uid(); v_code text := upper(btrim(coalesce(p_code, '')));
  c public.ed_redeem_codes; red public.ed_redeem_redemptions;
  price numeric := 20; final_price numeric; pro_until timestamptz;
begin
  if uid is null then
    return jsonb_build_object('ok', false, 'reason', 'auth_required');
  end if;
  if char_length(v_code) < 3 then
    return jsonb_build_object('ok', false, 'reason', 'bad_code');
  end if;

  select * into c from public.ed_redeem_codes where ed_redeem_codes.code = v_code;
  if not found then
    if exists (select 1 from public.profiles
                where upper(coalesce(referral_code, '')) = v_code) then
      return jsonb_build_object('ok', false, 'reason', 'referral_code',
        'hint_ar', 'هذا كود دعوة صديق، وليس كود خصم. أدخله في خانة «عندك كود دعوة صديق؟» في صفحة الحساب لتحصل أنت وصديقك على 7 أيام احترافي.',
        'hint_en', 'This is a friend invite code, not a discount code. Enter it in the invite field on the account page so you both get 7 pro days.');
    end if;
    return jsonb_build_object('ok', false, 'reason', 'not_found',
      'hint_ar', 'الكود غير صحيح. تأكد من كتابته كما وصلك.',
      'hint_en', 'That code was not found. Check it and try again.');
  end if;

  select * into red from public.ed_redeem_redemptions
   where code_id = c.id and user_id = uid;
  if found then
    return jsonb_build_object('ok', false, 'reason', 'already_redeemed',
      'kind', red.kind, 'value', red.value, 'status', red.status,
      'redeemed_at', red.created_at);
  end if;
  if not c.active then
    return jsonb_build_object('ok', false, 'reason', 'inactive');
  end if;
  if c.starts_at is not null and now() < c.starts_at then
    return jsonb_build_object('ok', false, 'reason', 'not_started',
      'starts_at', c.starts_at);
  end if;
  if c.expires_at is not null and now() > c.expires_at then
    return jsonb_build_object('ok', false, 'reason', 'expired',
      'expired_at', c.expires_at);
  end if;

  -- atomic claim of one redemption slot
  update public.ed_redeem_codes
     set redeemed_count = redeemed_count + 1
   where id = c.id and active
     and (max_redemptions is null or redeemed_count < max_redemptions)
  returning * into c;
  if not found then
    return jsonb_build_object('ok', false, 'reason', 'exhausted');
  end if;

  insert into public.ed_redeem_redemptions (code_id, user_id, kind, value, status)
  values (c.id, uid, c.kind, c.value,
          case when c.kind = 'discount_percent'
               then 'pending_payment' else 'applied' end)
  returning * into red;

  if c.kind = 'discount_percent' then
    -- No payment gateway yet: record the entitlement honestly. The UI
    -- shows the discounted price; nothing is charged or granted here.
    final_price := round(price * (100 - c.value) / 100.0, 2);
    return jsonb_build_object('ok', true, 'kind', c.kind,
      'discount_percent', c.value, 'status', 'pending_payment',
      'price_sar', price, 'final_price_sar', final_price,
      'note_ar', 'تم حفظ خصمك. الدفع الشهري قادم قريباً، وسيُطبَّق الخصم عند أول دفع.',
      'note_en', 'Your discount is saved. Monthly payment is coming soon and the discount will apply at checkout.');
  elsif c.kind = 'pro_days' then
    if to_regprocedure('public.ed_grant_days(uuid,integer,text,text)') is not null then
      pro_until := public.ed_grant_days(uid, c.value, 'redeem_code',
                                        'redeem:' || red.id::text);
    end if;
    return jsonb_build_object('ok', true, 'kind', c.kind,
      'pro_days', c.value, 'status', 'applied', 'pro_until', pro_until);
  else  -- gems
    perform public.ed_credit_gems(uid, c.value);
    return jsonb_build_object('ok', true, 'kind', c.kind,
      'gems', c.value, 'status', 'applied');
  end if;
end $$;

-- Admin only: create a code, e.g.
--   select public.ed_create_redeem_code('WELCOME20','discount_percent',20,100,null);
create or replace function public.ed_create_redeem_code(
  p_code text, p_kind text, p_value int,
  p_max_redemptions int default null, p_expires_at timestamptz default null,
  p_note text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare c public.ed_redeem_codes;
begin
  if not public.ed_lb_is_admin() then
    return jsonb_build_object('ok', false, 'reason', 'forbidden');
  end if;
  insert into public.ed_redeem_codes
    (code, kind, value, max_redemptions, expires_at, note, created_by)
  values (upper(btrim(p_code)), p_kind, p_value, p_max_redemptions,
          p_expires_at, p_note, auth.uid())
  on conflict (code) do nothing
  returning * into c;
  if c.id is null then
    return jsonb_build_object('ok', false, 'reason', 'code_exists');
  end if;
  return jsonb_build_object('ok', true, 'code', c.code, 'kind', c.kind,
    'value', c.value, 'max_redemptions', c.max_redemptions,
    'expires_at', c.expires_at);
end $$;

revoke all on function public.ed_record_xp(text, text, int, jsonb),
  public.ed_leaderboard_global(int), public.ed_leaderboard_weekly(int),
  public.ed_my_league(), public.ed_my_awards(int),
  public.ed_finalize_week(date), public.ed_redeem_code(text),
  public.ed_create_redeem_code(text, text, int, int, timestamptz, text)
  from public, anon;
grant execute on function public.ed_record_xp(text, text, int, jsonb),
  public.ed_leaderboard_global(int), public.ed_leaderboard_weekly(int),
  public.ed_my_league(), public.ed_my_awards(int),
  public.ed_finalize_week(date), public.ed_redeem_code(text),
  public.ed_create_redeem_code(text, text, int, int, timestamptz, text)
  to authenticated;

-- ------------------------------------------------- seed from real progress
-- One-time, idempotent: S.xp already synced in progress.data. Counts to
-- the global total only; weekly_xp stays 0 for everyone this week.
insert into public.ed_xp_events (user_id, event_key, source, xp, meta)
select p.user_id, 'seed:progress:v1', 'seed_progress',
       least(100000, floor((p.data->>'xp')::numeric))::int,
       jsonb_build_object('from', 'progress.data.xp')
  from public.progress p
 where p.data ? 'xp'
   and (p.data->>'xp') ~ '^[0-9]+(\.[0-9]+)?$'
   and floor((p.data->>'xp')::numeric) >= 1
on conflict (user_id, event_key) do nothing;

insert into public.ed_xp_totals (user_id, total_xp)
select user_id, sum(xp)::int from public.ed_xp_events group by user_id
on conflict (user_id) do update
  set total_xp = greatest(public.ed_xp_totals.total_xp, excluded.total_xp),
      updated_at = now();

insert into public.ed_league_standing (user_id)
select user_id from public.ed_xp_totals
on conflict (user_id) do nothing;

select public.ed_ensure_season();

notify pgrst, 'reload schema';

-- =====================================================================
-- FIX 2026-12-26: leaderboard live empty.
-- Diagnosis (verified live with publishable key): ed_xp_totals /
-- ed_league_seasons returned PGRST205 and ed_leaderboard_global/weekly,
-- ed_my_league, ed_record_xp returned PGRST202 in project
-- seerwlfzfbiunhghynch -> the original migration is NOT present in this
-- project's schema (ran elsewhere / rolled back), despite "success".
-- This file therefore re-runs the whole idempotent migration above, then:
--  1) adds the ed_record_xp(p_amount,p_event_id,p_source) overload the
--     shipped client actually calls (it never matched p_event_key/p_xp,
--     so no new XP was ever recorded), mapping client source names;
--  2) re-seeds totals from progress.data.xp (idempotent);
--  3) reloads the PostgREST schema cache.
-- Run this ONE file in SQL Editor of seerwlfzfbiunhghynch only.
-- =====================================================================
create or replace function public.ed_record_xp(
  p_amount int, p_event_id text, p_source text)
returns jsonb language sql security definer set search_path = public as $$
  select public.ed_record_xp(
    p_event_id,
    case p_source
      when 'exam' then 'level_exam'
      when 'lesson_or_quiz' then 'lesson_complete'
      when 'activity' then 'other'
      when 'answer' then 'answer'
      when 'lesson_complete' then 'lesson_complete'
      when 'curr_lesson' then 'curr_lesson'
      when 'unit_exam' then 'unit_exam'
      when 'level_exam' then 'level_exam'
      when 'daily_champion' then 'daily_champion'
      when 'streak_bonus' then 'streak_bonus'
      else 'other' end,
    p_amount, '{}'::jsonb)
$$;
revoke all on function public.ed_record_xp(int, text, text) from public, anon;
grant execute on function public.ed_record_xp(int, text, text) to authenticated;

-- Re-seed (covers students whose progress synced after first run; the
-- seed event key makes this a no-op for anyone already seeded).
insert into public.ed_xp_events (user_id, event_key, source, xp, meta)
select p.user_id, 'seed:progress:v1', 'seed_progress',
       least(100000, floor((p.data->>'xp')::numeric))::int,
       jsonb_build_object('from', 'progress.data.xp')
  from public.progress p
 where p.data ? 'xp'
   and (p.data->>'xp') ~ '^[0-9]+(\.[0-9]+)?$'
   and floor((p.data->>'xp')::numeric) >= 1
on conflict (user_id, event_key) do nothing;

insert into public.ed_xp_totals (user_id, total_xp)
select user_id, sum(xp)::int from public.ed_xp_events group by user_id
on conflict (user_id) do update
  set total_xp = greatest(public.ed_xp_totals.total_xp, excluded.total_xp),
      updated_at = now();

insert into public.ed_league_standing (user_id)
select user_id from public.ed_xp_totals
on conflict (user_id) do nothing;

select public.ed_ensure_season();
notify pgrst, 'reload schema';

-- Verification (run after, expect >0 rows if any student has XP):
-- select count(*) as seeded_students, coalesce(sum(total_xp),0) as total_xp
--   from public.ed_xp_totals where total_xp > 0;
