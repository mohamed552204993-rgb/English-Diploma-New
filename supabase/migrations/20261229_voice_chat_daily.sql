-- Voice chat trial: one session per pro student per day (Asia/Riyadh),
-- max 12 turns. Called only by ai-tutor with the service role.
create table if not exists public.ed_voice_chat_days (
  user_id uuid not null,
  day date not null,
  turns int not null default 0,
  primary key (user_id, day)
);
alter table public.ed_voice_chat_days enable row level security;
revoke all on public.ed_voice_chat_days from anon, authenticated;

create or replace function public.ed_voice_chat_turn(p_user uuid, p_new boolean)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  d date := (now() at time zone 'Asia/Riyadh')::date;
  t int;
begin
  insert into public.ed_voice_chat_days(user_id, day, turns)
  values (p_user, d, 0) on conflict (user_id, day) do nothing;
  select turns into t from public.ed_voice_chat_days
   where user_id = p_user and day = d for update;
  if p_new and t > 0 then
    return jsonb_build_object('allowed', false, 'turns', t, 'reason', 'daily_session_used');
  end if;
  if t >= 12 then
    return jsonb_build_object('allowed', false, 'turns', t, 'reason', 'turn_limit');
  end if;
  update public.ed_voice_chat_days set turns = turns + 1
   where user_id = p_user and day = d returning turns into t;
  return jsonb_build_object('allowed', true, 'turns', t);
end $$;
revoke all on function public.ed_voice_chat_turn(uuid, boolean) from public, anon, authenticated;
