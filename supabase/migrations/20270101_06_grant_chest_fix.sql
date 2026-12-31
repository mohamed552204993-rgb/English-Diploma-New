-- 20270101_06: ed_grant_chest fixes
--  1) plpgsql variable "ref" collided with column ed_chests.ref / ed_lesson_results.ref
--     ("column reference \"ref\" is ambiguous") so every lesson chest call failed with 400.
--  2) chest eligibility now needs server evidence (total answers >= 3 for a lesson result,
--     >= 1 for an exam result) instead of a legacy backfill row that only carries ratio.
create or replace function public.ed_grant_chest(p_source_key text, p_type text)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $function$
declare c public.ed_chests; today_count int; kind text; v_ref text; v_ratio numeric; v_ok boolean := false;
        v_lvl text; v_unit text;
begin
  if auth.uid() is null then
    return jsonb_build_object('ok',false,'error','not_authenticated'); end if;
  perform public.ed_assert_not_banned();
  if p_type not in ('normal','rare','legendary')
     or p_source_key is null or length(p_source_key)<4 or length(p_source_key)>160
     or p_source_key !~ '^(lesson|exam|daily):[A-Za-z0-9._-]+$' then
    return jsonb_build_object('ok',false,'error','invalid_chest'); end if;
  kind:=split_part(p_source_key,':',1); v_ref:=split_part(p_source_key,':',2);
  perform pg_advisory_xact_lock(hashtext('ed_chest:' || auth.uid()::text));
  if kind='lesson' and v_ref !~ '^l[0-9]{1,5}$' then
    return jsonb_build_object('ok',false,'error','invalid_chest'); end if;
  if kind='exam' and v_ref !~ '^(L(A1|A2|B1|B2|C1|C2)|u[A-Z0-9]{1,4}-[0-9]{1,3})$' then
    return jsonb_build_object('ok',false,'error','invalid_chest'); end if;
  if kind='daily' and (p_type<>'normal'
       or v_ref not in (to_char(now() at time zone 'Asia/Riyadh','YYYY-MM-DD'),
                      to_char((now() at time zone 'Asia/Riyadh')-interval '1 day','YYYY-MM-DD'))) then
    return jsonb_build_object('ok',false,'error','invalid_chest'); end if;
  if kind='lesson' and p_type='legendary' then
    return jsonb_build_object('ok',false,'error','invalid_chest'); end if;
  if kind='exam' and ((v_ref ~ '^L(A1|A2|B1|B2|C1|C2)$') <> (p_type='legendary')) then
    return jsonb_build_object('ok',false,'error','invalid_chest'); end if;
  select * into c from public.ed_chests
   where user_id=auth.uid() and source_key=p_source_key;
  if found then
    return public.ed_wallet_json(auth.uid(),jsonb_build_object('duplicate',true,
      'chest',jsonb_build_object('id',c.id,'type',c.chest_type,'status',c.status)));
  end if;
  if kind='lesson' then
    select ratio into v_ratio from public.ed_lesson_results
     where user_id=auth.uid() and ref=v_ref and coalesce(total,0) >= 3;
    if v_ratio is null or v_ratio < 0.6 then
      select level, unit_no into v_lvl, v_unit from public.ed_lessons where ref=v_ref;
      select exists(
        select 1 from public.ed_exam_results e
         where e.user_id=auth.uid()
           and coalesce(e.total,0) >= 1
           and ( (e.ref = 'u' || coalesce(v_unit,'') and e.ratio >= 0.7)
              or (e.ref = 'L' || coalesce(v_lvl,'') and e.ratio >= 0.85)
              or (e.ref ~ '^L(A1|A2|B1|B2|C1|C2)$' and e.ratio >= 0.85
                  and public.ed_level_rank(substr(e.ref,2)) >= public.ed_level_rank(coalesce(v_lvl,''))) )
      ) into v_ok;
      if not v_ok then
        return public.ed_wallet_json(auth.uid(), jsonb_build_object('ok',false,'error','not_in_progress')); end if;
      v_ratio := 0.6;
    end if;
    if p_type='rare' and v_ratio < 0.9 then
      return public.ed_wallet_json(auth.uid(), jsonb_build_object('ok',false,'error','not_in_progress')); end if;
  elsif kind='exam' then
    select ratio into v_ratio from public.ed_exam_results
     where user_id=auth.uid() and ref=v_ref and coalesce(total,0) >= 1;
    v_ok := v_ratio is not null and v_ratio >= case when v_ref ~ '^L' then 0.85 else 0.7 end;
    if not v_ok and v_ref ~ '^L(A1|A2|B1|B2|C1|C2)$' then
      select exists(select 1 from public.ed_exam_results e
                     where e.user_id=auth.uid() and e.ref ~ '^L(A1|A2|B1|B2|C1|C2)$'
                       and coalesce(e.total,0) >= 1
                       and e.ratio >= 0.85
                       and public.ed_level_rank(substr(e.ref,2)) >= public.ed_level_rank(substr(v_ref,2)))
        into v_ok;
    end if;
    if not v_ok and v_ref ~ '^u' then
      select exists(select 1 from public.ed_exam_results e
                     where e.user_id=auth.uid() and e.ref ~ '^L(A1|A2|B1|B2|C1|C2)$'
                       and coalesce(e.total,0) >= 1
                       and e.ratio >= 0.85)
        into v_ok;
    end if;
    if not v_ok then
      return public.ed_wallet_json(auth.uid(), jsonb_build_object('ok',false,'error','not_in_progress')); end if;
  end if;
  select count(*) into today_count from public.ed_chests
   where user_id=auth.uid() and created_at>=date_trunc('day',now());
  if today_count>=30 then
    return public.ed_wallet_json(auth.uid(),
      jsonb_build_object('ok',false,'error','chest_daily_cap')); end if;
  if p_type='rare' and (select count(*) from public.ed_chests
       where user_id=auth.uid() and chest_type='rare'
         and created_at>=date_trunc('day',now()))>=10 then
    return public.ed_wallet_json(auth.uid(),
      jsonb_build_object('ok',false,'error','chest_daily_cap')); end if;
  insert into public.ed_chests(user_id,chest_type,source_key)
  values(auth.uid(),p_type,p_source_key) returning * into c;
  insert into public.ed_wallet_events(user_id,event_key,kind,meta)
  values(auth.uid(),'chest-grant:'||p_source_key,'chest_grant',
         jsonb_build_object('type',p_type)) on conflict do nothing;
  return public.ed_wallet_json(auth.uid(),jsonb_build_object('granted',true,
    'chest',jsonb_build_object('id',c.id,'type',p_type,'status',c.status)));
end $function$;

-- remove the chest that was granted for exam:uA1-1 only because a legacy backfill row
-- (total = 0) satisfied the old check during the live forgery test
delete from public.ed_chests
 where user_id = '735a9185-d577-42f2-942a-2703febdc678'
   and source_key = 'exam:uA1-1'
   and created_at > now() - interval '1 day';

revoke all on function public.ed_grant_chest(text, text) from public;
grant execute on function public.ed_grant_chest(text, text) to authenticated;
