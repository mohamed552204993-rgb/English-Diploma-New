-- Streak freeze (2026-12-28): buy one freeze for 20 gems.
-- Freeze count itself lives in the student's synced progress (S.plan.freeze);
-- this RPC only deducts gems server-side, idempotently by event key,
-- reusing ed_wallet / ed_wallet_events / ed_wallet_json.
create or replace function public.ed_buy_streak_freeze(p_event_key text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare w public.ed_wallet; price int := 20;
begin
  if auth.uid() is null then
    return jsonb_build_object('ok', false, 'error', 'not_signed_in');
  end if;
  if p_event_key is null or length(p_event_key) < 8 then
    return jsonb_build_object('ok', false, 'error', 'bad_event_key');
  end if;
  if exists (select 1 from public.ed_wallet_events
             where user_id = auth.uid() and event_key = p_event_key) then
    return public.ed_wallet_json(auth.uid(),
      jsonb_build_object('ok', true, 'duplicate', true));
  end if;
  w := public.ed_wallet_ensure(auth.uid());
  if w.gems < price then
    return public.ed_wallet_json(auth.uid(),
      jsonb_build_object('ok', false, 'error', 'no_gems'));
  end if;
  insert into public.ed_wallet_events(user_id, event_key, kind, energy_delta, gems_delta, meta)
  values (auth.uid(), p_event_key, 'streak_freeze', 0, -price,
          jsonb_build_object('price', price));
  update public.ed_wallet set gems = w.gems - price, updated_at = now()
  where user_id = auth.uid();
  return public.ed_wallet_json(auth.uid(),
    jsonb_build_object('ok', true, 'freeze_purchased', true, 'price', price));
end $$;
revoke all on function public.ed_buy_streak_freeze(text) from public, anon;
grant execute on function public.ed_buy_streak_freeze(text) to authenticated;
notify pgrst, 'reload schema';
