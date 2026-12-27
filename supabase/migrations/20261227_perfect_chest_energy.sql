-- Spec 2026-12-27: pro energy exemption (server-verified), free 5-streak = 1-5 GEMS,
-- perfect-lesson chest with server-random rewards incl. rare pro week.
-- Existing tables reused: ed_wallet, ed_wallet_events, ed_chests, subscriptions.
-- Ensure singular wallet tables exist live (schema drift noted 2026-12-26:
-- live had ed_wallets plural; display-name migration created ed_wallet).
create table if not exists public.ed_wallet (
  user_id uuid primary key references auth.users(id) on delete cascade,
  energy int not null default 100 check (energy between 0 and 100),
  gems int not null default 0 check (gems >= 0),
  answer_streak int not null default 0 check (answer_streak >= 0),
  energy_updated_at timestamptz not null default now(),
  updated_at timestamptz not null default now());
create table if not exists public.ed_wallet_events (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  event_key text not null, kind text not null,
  energy_delta int not null default 0, gems_delta int not null default 0,
  meta jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(), unique (user_id, event_key));
create table if not exists public.ed_chests (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  chest_type text not null, source_key text not null,
  status text not null default 'unopened' check (status in ('unopened','opened')),
  gems_awarded int, created_at timestamptz not null default now(),
  opened_at timestamptz, unique (user_id, source_key));
alter table public.ed_wallet enable row level security;
alter table public.ed_wallet_events enable row level security;
alter table public.ed_chests enable row level security;
revoke all on public.ed_wallet, public.ed_wallet_events, public.ed_chests from anon, authenticated;
drop policy if exists ed_wallet_select_own on public.ed_wallet;
create policy ed_wallet_select_own on public.ed_wallet for select to authenticated using (auth.uid() = user_id);
drop policy if exists ed_chests_select_own on public.ed_chests;
create policy ed_chests_select_own on public.ed_chests for select to authenticated using (auth.uid() = user_id);
grant select on public.ed_wallet, public.ed_chests to authenticated;
create or replace function public.ed_wallet_ensure(p_uid uuid)
returns public.ed_wallet language plpgsql security definer set search_path = public as $$
declare w public.ed_wallet; pts int; elapsed numeric;
begin
  insert into public.ed_wallet(user_id) values (p_uid) on conflict (user_id) do nothing;
  select * into w from public.ed_wallet where user_id = p_uid for update;
  if w.energy < 100 then
    elapsed := extract(epoch from (now() - w.energy_updated_at));
    pts := floor(elapsed / 360)::int;
    if pts > 0 then
      w.energy := least(100, w.energy + pts);
      w.energy_updated_at := case when w.energy >= 100 then now()
        else w.energy_updated_at + (pts * interval '360 seconds') end;
      update public.ed_wallet set energy = w.energy,
        energy_updated_at = w.energy_updated_at, updated_at = now() where user_id = p_uid;
    end if;
  else
    update public.ed_wallet set energy_updated_at = now() where user_id = p_uid;
    w.energy_updated_at := now();
  end if;
  return w;
end $$;
create or replace function public.ed_wallet_json(p_uid uuid, p_extra jsonb default '{}'::jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare w public.ed_wallet; nxt int;
begin
  w := public.ed_wallet_ensure(p_uid);
  nxt := case when w.energy >= 100 then 0
    else greatest(0, 360 - floor(extract(epoch from (now() - w.energy_updated_at)))::int % 360) end;
  return jsonb_build_object('ok', true, 'energy', w.energy, 'gems', w.gems,
    'streak', w.answer_streak, 'next_in_seconds', nxt, 'server_now', now(),
    'chests', coalesce((select jsonb_agg(jsonb_build_object(
        'id', c.id, 'type', c.chest_type, 'status', c.status,
        'gems_awarded', c.gems_awarded, 'created_at', c.created_at) order by c.created_at)
      from public.ed_chests c where c.user_id = p_uid and c.status = 'unopened'), '[]'::jsonb))
    || coalesce(p_extra, '{}'::jsonb);
end $$;
revoke all on function public.ed_wallet_ensure(uuid) from public, anon, authenticated;
revoke all on function public.ed_wallet_json(uuid, jsonb) from public, anon, authenticated;

alter table public.ed_chests drop constraint if exists ed_chests_chest_type_check;
alter table public.ed_chests add constraint ed_chests_chest_type_check
  check (chest_type in ('normal','rare','legendary','perfect'));
alter table public.ed_chests add column if not exists reward jsonb;

create table if not exists public.ed_pro_week_grants (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  chest_id uuid references public.ed_chests(id) on delete set null,
  granted_at timestamptz not null default now(),
  expires_at timestamptz not null
);
alter table public.ed_pro_week_grants enable row level security;
revoke all on public.ed_pro_week_grants from anon, authenticated;
drop policy if exists ed_pro_week_select_own on public.ed_pro_week_grants;
create policy ed_pro_week_select_own on public.ed_pro_week_grants
  for select to authenticated using (auth.uid() = user_id);
grant select on public.ed_pro_week_grants to authenticated;

create or replace function public.ed_is_pro(p_uid uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce((select plan='pro' and status='active' and current_period_end > now()
                   from public.subscriptions where user_id = p_uid), false)
$$;
revoke all on function public.ed_is_pro(uuid) from public, anon, authenticated;

-- ed_answer v2: pro = no energy deduction (server check), streak gems for both;
-- free = -1/attempt, 5 correct in a row = 1-5 gems (was energy). Skip never calls this.
create or replace function public.ed_answer(p_event_key text, p_correct boolean)
returns jsonb language plpgsql security definer set search_path = public as $$
declare w public.ed_wallet; award int := 0; pro boolean; delta int := 0;
begin
  if auth.uid() is null then return jsonb_build_object('ok', false, 'error', 'not_authenticated'); end if;
  if p_event_key is null or length(p_event_key) < 8 or length(p_event_key) > 120 then
    return jsonb_build_object('ok', false, 'error', 'invalid_event_key'); end if;
  if exists (select 1 from public.ed_wallet_events
             where user_id = auth.uid() and event_key = p_event_key) then
    return public.ed_wallet_json(auth.uid(), jsonb_build_object('duplicate', true));
  end if;
  pro := public.ed_is_pro(auth.uid());
  w := public.ed_wallet_ensure(auth.uid());
  if not pro and w.energy <= 0 then
    return public.ed_wallet_json(auth.uid(), jsonb_build_object('ok', false, 'error', 'no_energy'));
  end if;
  if not pro then w.energy := w.energy - 1; delta := -1; end if;
  if coalesce(p_correct, false) then w.answer_streak := w.answer_streak + 1;
  else w.answer_streak := 0; end if;
  if w.answer_streak >= 5 then
    award := 1 + floor(random() * 5)::int;
    w.gems := w.gems + award; w.answer_streak := 0;
  end if;
  insert into public.ed_wallet_events(user_id, event_key, kind, energy_delta, gems_delta, meta)
  values (auth.uid(), p_event_key, 'answer', delta, award,
          jsonb_build_object('correct', coalesce(p_correct, false), 'pro', pro));
  update public.ed_wallet set energy = w.energy, gems = w.gems,
    answer_streak = w.answer_streak, updated_at = now() where user_id = auth.uid();
  return public.ed_wallet_json(auth.uid(), jsonb_build_object(
    'award_gems', award, 'award_energy', 0, 'unlimited', pro,
    'correct', coalesce(p_correct, false)));
end $$;

-- Perfect-lesson chest grant: one per lesson per day (server date), unique source,
-- daily cap shared with other chests. Eligibility (all first-try, no skip) is
-- attested by the client attempt tracker; rewards are decided only here.
create or replace function public.ed_grant_perfect_chest(p_lesson text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare c public.ed_chests; src text; today_count int;
begin
  if auth.uid() is null then return jsonb_build_object('ok', false, 'error', 'not_authenticated'); end if;
  if p_lesson is null or length(p_lesson) < 1 or length(p_lesson) > 80 then
    return jsonb_build_object('ok', false, 'error', 'invalid_lesson'); end if;
  src := 'perfect:' || p_lesson || ':' || to_char(now() at time zone 'Asia/Riyadh', 'YYYY-MM-DD');
  select * into c from public.ed_chests where user_id = auth.uid() and source_key = src;
  if found then
    return public.ed_wallet_json(auth.uid(), jsonb_build_object('duplicate', true,
      'chest', jsonb_build_object('id', c.id, 'type', c.chest_type, 'status', c.status)));
  end if;
  select count(*) into today_count from public.ed_chests
   where user_id = auth.uid() and created_at >= date_trunc('day', now());
  if today_count >= 30 then
    return public.ed_wallet_json(auth.uid(), jsonb_build_object('ok', false, 'error', 'chest_daily_cap'));
  end if;
  insert into public.ed_chests(user_id, chest_type, source_key)
  values (auth.uid(), 'perfect', src) returning * into c;
  insert into public.ed_wallet_events(user_id, event_key, kind, meta)
  values (auth.uid(), 'chest-grant:' || src, 'chest_grant',
          jsonb_build_object('type', 'perfect', 'lesson', p_lesson)) on conflict do nothing;
  return public.ed_wallet_json(auth.uid(), jsonb_build_object('granted', true,
    'chest', jsonb_build_object('id', c.id, 'type', 'perfect', 'status', c.status)));
end $$;

-- Chest opening: existing types unchanged (gems). Perfect chest server-random:
-- gems / energy 10,20,30,50,full (free; pro gets gems instead) / rare pro week.
-- Rare week: ~1% of eligible non-pro opens, 6-month per-user cooldown, logged,
-- never for current pro, 7 days, no auto-conversion to paid.
create or replace function public.ed_open_chest(p_chest_id uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare c public.ed_chests; award int := 0; eaward int := 0; pro boolean;
        roll numeric; kind text; pro_until timestamptz; w public.ed_wallet;
begin
  if auth.uid() is null then return jsonb_build_object('ok', false, 'error', 'not_authenticated'); end if;
  select * into c from public.ed_chests
   where id = p_chest_id and user_id = auth.uid() for update;
  if not found then return jsonb_build_object('ok', false, 'error', 'chest_not_found'); end if;
  if c.status = 'opened' then
    return public.ed_wallet_json(auth.uid(), jsonb_build_object('duplicate', true,
      'award_gems', coalesce(c.gems_awarded, 0), 'chest_type', c.chest_type,
      'reward', coalesce(c.reward, '{}'::jsonb)));
  end if;
  pro := public.ed_is_pro(auth.uid());
  w := public.ed_wallet_ensure(auth.uid());
  if c.chest_type = 'perfect' then
    roll := random();
    if not pro and roll < 0.01
       and not exists (select 1 from public.ed_pro_week_grants
                       where user_id = auth.uid()
                         and granted_at > now() - interval '6 months') then
      kind := 'pro_week';
      pro_until := public.ed_grant_days(auth.uid(), 7, 'perfect_chest_pro_week', c.id::text);
      insert into public.ed_pro_week_grants(user_id, chest_id, expires_at)
      values (auth.uid(), c.id, pro_until);
    elsif roll < 0.55 then
      kind := 'gems'; award := 5 + floor(random() * 26)::int;          -- 5..30 gems
    else
      kind := 'energy';
      eaward := (array[10,20,30,50,100])[1 + floor(random() * 5)::int];
      if pro then kind := 'gems'; award := 10 + floor(random() * 16)::int; eaward := 0; end if;
    end if;
  else
    kind := 'gems';
    award := case c.chest_type
               when 'legendary' then 30 + floor(random() * 31)::int
               when 'rare'      then 10 + floor(random() * 16)::int
               else                   3 + floor(random() * 8)::int end;
  end if;
  if eaward > 0 then
    eaward := least(eaward, 100 - w.energy);
    update public.ed_wallet set energy = least(100, energy + eaward),
      gems = gems + award, updated_at = now() where user_id = auth.uid();
  else
    update public.ed_wallet set gems = gems + award, updated_at = now()
     where user_id = auth.uid();
  end if;
  update public.ed_chests set status = 'opened', gems_awarded = award, opened_at = now(),
    reward = jsonb_build_object('kind', kind, 'gems', award, 'energy', eaward,
                                'pro_until', pro_until)
   where id = c.id;
  insert into public.ed_wallet_events(user_id, event_key, kind, energy_delta, gems_delta, meta)
  values (auth.uid(), 'chest-open:' || c.id::text, 'chest_open', eaward, award,
          jsonb_build_object('type', c.chest_type, 'reward_kind', kind,
                             'pro_until', pro_until))
  on conflict do nothing;
  return public.ed_wallet_json(auth.uid(), jsonb_build_object(
    'award_gems', award, 'award_energy', eaward, 'chest_type', c.chest_type,
    'reward', jsonb_build_object('kind', kind, 'gems', award, 'energy', eaward,
                                 'pro_until', pro_until)));
end $$;

revoke all on function public.ed_answer(text, boolean) from public, anon;
revoke all on function public.ed_grant_perfect_chest(text) from public, anon;
revoke all on function public.ed_open_chest(uuid) from public, anon;
grant execute on function public.ed_answer(text, boolean) to authenticated;
grant execute on function public.ed_grant_perfect_chest(text) to authenticated;
grant execute on function public.ed_open_chest(uuid) to authenticated;
notify pgrst, 'reload schema';
