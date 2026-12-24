-- Energy / gems / answer-streak / chests / shop (Mohammed spec 2026-12-24)
-- Energy: max 100, -1 per answered question, +10/hour (1 per 6 min) by SERVER time.
-- All mutations are RPC-only (security definer), idempotent by event/source keys.
-- Existing tables inspected first: no energy/gems/wallet/chest tables existed
-- (progress, profiles, subscriptions, referrals, ed_certificates, ai_usage, ...).

create table if not exists public.ed_wallet (
  user_id uuid primary key references auth.users(id) on delete cascade,
  energy int not null default 100 check (energy between 0 and 100),
  gems int not null default 0 check (gems >= 0),
  answer_streak int not null default 0 check (answer_streak >= 0),
  energy_updated_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create table if not exists public.ed_wallet_events (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  event_key text not null,
  kind text not null,
  energy_delta int not null default 0,
  gems_delta int not null default 0,
  meta jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  unique (user_id, event_key)
);
create table if not exists public.ed_chests (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  chest_type text not null check (chest_type in ('normal','rare','legendary')),
  source_key text not null,
  status text not null default 'unopened' check (status in ('unopened','opened')),
  gems_awarded int,
  created_at timestamptz not null default now(),
  opened_at timestamptz,
  unique (user_id, source_key)
);
alter table public.ed_wallet enable row level security;
alter table public.ed_wallet_events enable row level security;
alter table public.ed_chests enable row level security;
revoke all on public.ed_wallet, public.ed_wallet_events, public.ed_chests from anon, authenticated;
-- read-own only for transparency; writes happen solely inside the RPCs below
drop policy if exists ed_wallet_select_own on public.ed_wallet;
create policy ed_wallet_select_own on public.ed_wallet for select to authenticated using (auth.uid() = user_id);
drop policy if exists ed_chests_select_own on public.ed_chests;
create policy ed_chests_select_own on public.ed_chests for select to authenticated using (auth.uid() = user_id);
grant select on public.ed_wallet, public.ed_chests to authenticated;

-- ensure wallet + apply server-time regeneration (1 point / 360s = 10/hour)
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
      update public.ed_wallet set energy = w.energy, energy_updated_at = w.energy_updated_at,
             updated_at = now() where user_id = p_uid;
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
  return jsonb_build_object(
    'ok', true, 'energy', w.energy, 'gems', w.gems, 'streak', w.answer_streak,
    'next_in_seconds', nxt, 'server_now', now(),
    'chests', coalesce((select jsonb_agg(jsonb_build_object(
        'id', c.id, 'type', c.chest_type, 'status', c.status,
        'gems_awarded', c.gems_awarded, 'created_at', c.created_at) order by c.created_at)
      from public.ed_chests c where c.user_id = p_uid and c.status = 'unopened'), '[]'::jsonb)
  ) || coalesce(p_extra, '{}'::jsonb);
end $$;

create or replace function public.ed_wallet_status()
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then return jsonb_build_object('ok', false, 'error', 'not_authenticated'); end if;
  return public.ed_wallet_json(auth.uid());
end $$;

-- one answered question: -1 energy, streak, every 5 correct in a row = +1..5 energy (cap 100)
create or replace function public.ed_answer(p_event_key text, p_correct boolean)
returns jsonb language plpgsql security definer set search_path = public as $$
declare w public.ed_wallet; award int := 0;
begin
  if auth.uid() is null then return jsonb_build_object('ok', false, 'error', 'not_authenticated'); end if;
  if p_event_key is null or length(p_event_key) < 8 or length(p_event_key) > 120 then
    return jsonb_build_object('ok', false, 'error', 'invalid_event_key'); end if;
  if exists (select 1 from public.ed_wallet_events
             where user_id = auth.uid() and event_key = p_event_key) then
    return public.ed_wallet_json(auth.uid(), jsonb_build_object('duplicate', true));
  end if;
  w := public.ed_wallet_ensure(auth.uid());
  if w.energy <= 0 then
    return public.ed_wallet_json(auth.uid(), jsonb_build_object('ok', false, 'error', 'no_energy'));
  end if;
  w.energy := w.energy - 1;
  if coalesce(p_correct, false) then w.answer_streak := w.answer_streak + 1;
  else w.answer_streak := 0; end if;
  if w.answer_streak >= 5 then
    award := 1 + floor(random() * 5)::int;
    w.energy := least(100, w.energy + award); w.answer_streak := 0;
  end if;
  insert into public.ed_wallet_events(user_id, event_key, kind, energy_delta, gems_delta, meta)
  values (auth.uid(), p_event_key, 'answer', -1 + award, 0,
          jsonb_build_object('correct', coalesce(p_correct, false)));
  update public.ed_wallet set energy = w.energy, gems = w.gems,
    answer_streak = w.answer_streak, updated_at = now() where user_id = auth.uid();
  return public.ed_wallet_json(auth.uid(),
    jsonb_build_object('award_energy', award, 'correct', coalesce(p_correct, false)));
end $$;

create or replace function public.ed_grant_chest(p_source_key text, p_type text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare c public.ed_chests; today_count int;
begin
  if auth.uid() is null then return jsonb_build_object('ok', false, 'error', 'not_authenticated'); end if;
  if p_type not in ('normal','rare','legendary')
     or p_source_key is null or length(p_source_key) < 4 or length(p_source_key) > 160 then
    return jsonb_build_object('ok', false, 'error', 'invalid_chest'); end if;
  select * into c from public.ed_chests
   where user_id = auth.uid() and source_key = p_source_key;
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
  values (auth.uid(), p_type, p_source_key) returning * into c;
  insert into public.ed_wallet_events(user_id, event_key, kind, meta)
  values (auth.uid(), 'chest-grant:' || p_source_key, 'chest_grant',
          jsonb_build_object('type', p_type)) on conflict do nothing;
  return public.ed_wallet_json(auth.uid(), jsonb_build_object('granted', true,
    'chest', jsonb_build_object('id', c.id, 'type', c.chest_type, 'status', c.status)));
end $$;

create or replace function public.ed_open_chest(p_chest_id uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare c public.ed_chests; award int;
begin
  if auth.uid() is null then return jsonb_build_object('ok', false, 'error', 'not_authenticated'); end if;
  select * into c from public.ed_chests
   where id = p_chest_id and user_id = auth.uid() for update;
  if not found then return jsonb_build_object('ok', false, 'error', 'chest_not_found'); end if;
  if c.status = 'opened' then
    return public.ed_wallet_json(auth.uid(), jsonb_build_object('duplicate', true,
      'award_gems', c.gems_awarded, 'chest_type', c.chest_type));
  end if;
  award := case c.chest_type
             when 'legendary' then 30 + floor(random() * 31)::int
             when 'rare'      then 10 + floor(random() * 16)::int
             else                   3 + floor(random() * 8)::int end;
  update public.ed_chests set status = 'opened', gems_awarded = award, opened_at = now()
   where id = c.id;
  perform public.ed_wallet_ensure(auth.uid());
  update public.ed_wallet set gems = gems + award, updated_at = now() where user_id = auth.uid();
  insert into public.ed_wallet_events(user_id, event_key, kind, gems_delta, meta)
  values (auth.uid(), 'chest-open:' || c.id::text, 'chest_open', award,
          jsonb_build_object('type', c.chest_type)) on conflict do nothing;
  return public.ed_wallet_json(auth.uid(),
    jsonb_build_object('award_gems', award, 'chest_type', c.chest_type));
end $$;

-- shop: 20 energy/10 gems, 50/20, 100/35. Never exceed 100, never deduct on failure.
create or replace function public.ed_buy_energy(p_pack int, p_event_key text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare w public.ed_wallet; price int;
begin
  if auth.uid() is null then return jsonb_build_object('ok', false, 'error', 'not_authenticated'); end if;
  price := case p_pack when 20 then 10 when 50 then 20 when 100 then 35 else null end;
  if price is null or p_event_key is null or length(p_event_key) < 8 then
    return jsonb_build_object('ok', false, 'error', 'invalid_pack'); end if;
  if exists (select 1 from public.ed_wallet_events
             where user_id = auth.uid() and event_key = p_event_key) then
    return public.ed_wallet_json(auth.uid(), jsonb_build_object('duplicate', true));
  end if;
  w := public.ed_wallet_ensure(auth.uid());
  if w.energy + p_pack > 100 then
    return public.ed_wallet_json(auth.uid(), jsonb_build_object('ok', false, 'error', 'energy_full'));
  end if;
  if w.gems < price then
    return public.ed_wallet_json(auth.uid(), jsonb_build_object('ok', false, 'error', 'not_enough_gems'));
  end if;
  insert into public.ed_wallet_events(user_id, event_key, kind, energy_delta, gems_delta, meta)
  values (auth.uid(), p_event_key, 'buy_energy', p_pack, -price,
          jsonb_build_object('pack', p_pack, 'price', price));
  update public.ed_wallet set energy = energy + p_pack, gems = gems - price,
    updated_at = now() where user_id = auth.uid();
  return public.ed_wallet_json(auth.uid(),
    jsonb_build_object('bought', p_pack, 'price', price));
end $$;

revoke all on function public.ed_wallet_ensure(uuid), public.ed_wallet_json(uuid, jsonb) from public, anon, authenticated;
revoke all on function public.ed_wallet_status(), public.ed_answer(text, boolean),
  public.ed_grant_chest(text, text), public.ed_open_chest(uuid),
  public.ed_buy_energy(int, text) from public, anon;
grant execute on function public.ed_wallet_status(), public.ed_answer(text, boolean),
  public.ed_grant_chest(text, text), public.ed_open_chest(uuid),
  public.ed_buy_energy(int, text) to authenticated;
notify pgrst, 'reload schema';
