-- Daily champion: server-scored claims (2026-12-27).
-- Scores were client-reported: any signed-in student could POST any
-- score to daily_champion_scores. Now direct writes are revoked and
-- the only write path is ed_daily_champion_claim(), which re-scores
-- today's answers against the server-side answer key (same daily
-- seed and bank as the app) and awards once per student per day.
-- Safe to re-run.

create table if not exists public.ed_daily_champion_claims (
  user_id uuid not null references auth.users(id) on delete cascade,
  claim_date date not null,
  level text not null,
  score integer not null,
  created_at timestamptz not null default now(),
  primary key (user_id, claim_date)
);
alter table public.ed_daily_champion_claims enable row level security;
revoke all on public.ed_daily_champion_claims from anon, authenticated;

create or replace function public.ed_daily_champion_claim(
  p_level text, p_alias text, p_answers jsonb, p_writing text)
returns jsonb
language plpgsql security definer set search_path = public
as $$
declare
  v_uid uuid := auth.uid();
  v_date date := (now() at time zone 'Asia/Riyadh')::date;
  v_levels text[] := array['A1','A2','B1','B2','C1','C2'];
  v_li int; v_seed bigint; v_score int := 0; v_task int; v_variant int;
  -- correct option per level, flattened [variant][g,v,l,r]
  v_keys jsonb := '{
    "A1":[1,0,0,0, 2,0,0,1, 1,1,0,1],
    "A2":[1,0,1,0, 1,0,0,1, 1,0,1,1],
    "B1":[1,0,1,1, 1,0,0,1, 1,1,1,1],
    "B2":[1,1,0,1, 0,0,0,1, 1,0,1,1],
    "C1":[1,1,0,1, 0,1,0,1, 0,0,0,1],
    "C2":[0,0,0,0, 0,1,0,0, 1,0,0,1]}'::jsonb;
  -- writing keywords per level/variant + minimum words
  v_write jsonb := '{
    "A1":[[["am","live","like"],4],[["get","eat","go"],4],[["family","have","live"],4]],
    "A2":[[["tomorrow","going","will"],5],[["visited","because","there"],5],[["than","more","cheaper"],5]],
    "B1":[[["goal","because","achieve"],6],[["flexibility","however","productivity"],6],[["community","support","impact"],6]],
    "B2":[[["automation","whereas","consequently"],7],[["emissions","measure","effectiveness"],7],[["correlation","causation","evidence"],7]],
    "C1":[[["oversight","innovation","nevertheless"],8],[["context","interpretation","evidence"],8],[["volatility","structural","conclusion"],8]],
    "C2":[[["contingency","inevitability","agency"],9],[["institutional","narrative","omission"],9],[["neutrality","selective","perspective"],9]]}'::jsonb;
  v_kw jsonb; v_min int; v_hits int := 0; v_w text; v_words int;
  v_inserted int;
begin
  if v_uid is null then return jsonb_build_object('ok',false,'error','login_required'); end if;
  v_li := array_position(v_levels, p_level);
  if v_li is null then return jsonb_build_object('ok',false,'error','bad_level'); end if;
  v_seed := (v_date - date '1970-01-01') + (v_li - 1) * 7;
  for v_task in 0..3 loop
    v_variant := ((v_seed + v_task * 2) % 3)::int;
    if coalesce((p_answers ->> v_task)::int, -1)
       = (v_keys -> p_level ->> (v_variant * 4 + v_task))::int then
      v_score := v_score + 1;
    end if;
  end loop;
  v_variant := ((v_seed + 8) % 3)::int;
  v_kw := v_write -> p_level -> v_variant -> 0;
  v_min := (v_write -> p_level -> v_variant ->> 1)::int;
  v_w := lower(coalesce(p_writing,''));
  v_words := coalesce(array_length(regexp_split_to_array(trim(v_w), '\s+'),1),0);
  if trim(v_w) = '' then v_words := 0; end if;
  for i in 0..jsonb_array_length(v_kw)-1 loop
    if position(v_kw ->> i in v_w) > 0 then v_hits := v_hits + 1; end if;
  end loop;
  if v_words >= v_min and v_hits >= 2 then v_score := v_score + 1; end if;
  if v_score < 4 then
    return jsonb_build_object('ok',false,'error','score_too_low','score',v_score);
  end if;
  insert into public.ed_daily_champion_claims(user_id,claim_date,level,score)
  values (v_uid, v_date, p_level, v_score)
  on conflict (user_id, claim_date) do nothing;
  get diagnostics v_inserted = row_count;
  if v_inserted = 0 then
    return jsonb_build_object('ok',true,'already_claimed',true,'score',v_score);
  end if;
  insert into public.daily_champion_scores as s
    (user_id,period_type,period_key,display_name,level,score,challenges_completed,updated_at)
  values
    (v_uid,'week',to_char(v_date,'IYYY"-W"IW'),left(coalesce(p_alias,'متعلم'),24),p_level,100,1,now()),
    (v_uid,'month',to_char(v_date,'YYYY-MM'),left(coalesce(p_alias,'متعلم'),24),p_level,100,1,now())
  on conflict (user_id,period_type,period_key) do update
    set score = s.score + 100,
        challenges_completed = s.challenges_completed + 1,
        display_name = excluded.display_name,
        level = excluded.level,
        updated_at = now();
  return jsonb_build_object('ok',true,'score',v_score,'awarded',100);
end $$;
revoke all on function public.ed_daily_champion_claim(text,text,jsonb,text) from public, anon;
grant execute on function public.ed_daily_champion_claim(text,text,jsonb,text) to authenticated;

-- Close the client-reported write path; board stays readable.
drop policy if exists "champion_insert_own" on public.daily_champion_scores;
drop policy if exists "champion_update_own" on public.daily_champion_scores;
revoke insert, update, delete on public.daily_champion_scores from authenticated, anon;
grant select on public.daily_champion_scores to authenticated;
notify pgrst, 'reload schema';
