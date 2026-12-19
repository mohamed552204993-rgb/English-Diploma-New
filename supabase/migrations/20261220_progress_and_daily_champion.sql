-- English Diploma: progress sync + daily champion leaderboard.
-- Run once in the Supabase SQL Editor of the CURRENT project
-- (seerwlfzfbiunhghynch). Safe to re-run: everything is IF NOT EXISTS /
-- DROP POLICY IF EXISTS. No secret keys belong in this file.

-- 1) Student progress: one row per user, whole app state as JSONB.
create table if not exists public.progress (
  user_id    uuid primary key references auth.users (id) on delete cascade,
  data       jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now()
);
alter table public.progress add column if not exists data jsonb not null default '{}'::jsonb;
alter table public.progress add column if not exists updated_at timestamptz not null default now();

alter table public.progress enable row level security;

drop policy if exists "progress_select_own" on public.progress;
create policy "progress_select_own" on public.progress
  for select to authenticated using (auth.uid() = user_id);

drop policy if exists "progress_insert_own" on public.progress;
create policy "progress_insert_own" on public.progress
  for insert to authenticated with check (auth.uid() = user_id);

drop policy if exists "progress_update_own" on public.progress;
create policy "progress_update_own" on public.progress
  for update to authenticated
  using (auth.uid() = user_id) with check (auth.uid() = user_id);

-- 2) Daily champion leaderboard (was missing: app got 404 PGRST205).
-- Columns match exactly what www/index.html reads and writes.
create table if not exists public.daily_champion_scores (
  user_id              uuid not null references auth.users (id) on delete cascade,
  period_type          text not null check (period_type in ('week', 'month')),
  period_key           text not null,
  display_name         text,
  level                text,
  score                integer not null default 0,
  challenges_completed integer not null default 0,
  updated_at           timestamptz not null default now(),
  primary key (user_id, period_type, period_key)
);

alter table public.daily_champion_scores enable row level security;

-- Leaderboard is readable by signed-in learners; writes are own-row only.
-- Note: scores are client-reported, so treat the board as motivational,
-- not as a tamper-proof ranking.
drop policy if exists "champion_select_authenticated" on public.daily_champion_scores;
create policy "champion_select_authenticated" on public.daily_champion_scores
  for select to authenticated using (true);

drop policy if exists "champion_insert_own" on public.daily_champion_scores;
create policy "champion_insert_own" on public.daily_champion_scores
  for insert to authenticated with check (auth.uid() = user_id);

drop policy if exists "champion_update_own" on public.daily_champion_scores;
create policy "champion_update_own" on public.daily_champion_scores
  for update to authenticated
  using (auth.uid() = user_id) with check (auth.uid() = user_id);

-- Table privileges for signed-in users (RLS policies above still apply),
-- then refresh the Data API schema cache.
grant select, insert, update on public.progress to authenticated;
grant select, insert, update on public.daily_champion_scores to authenticated;
notify pgrst, 'reload schema';
