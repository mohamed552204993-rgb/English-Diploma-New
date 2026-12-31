-- 20270101_04_lesson_map.sql
-- Lesson -> level/unit map (from the shipped LESSONS list) so a lesson chest can
-- still be granted when the lesson was filled by a passed skip/unit/level exam.
create table if not exists public.ed_lessons (
  ref      text primary key,
  level    text not null,
  unit_no  text not null
);
alter table public.ed_lessons enable row level security;
revoke all on public.ed_lessons from public, anon, authenticated;
insert into public.ed_lessons(ref, level, unit_no) values
('l1201','A1','A1-1'),
('l1','A1','A1-1'),
('l2','A1','A1-1'),
('l3','A1','A1-2'),
('l503','A1','A1-2'),
('l4','A1','A1-2'),
('l6','A1','A1-3'),
('l507','A1','A1-3'),
('l8','A1','A1-4'),
('l508','A1','A1-4'),
('l1108','A1','A1-4'),
('l504','A1','A1-5'),
('l1107','A1','A1-5'),
('l5','A1','A1-6'),
('l501','A1','A1-6'),
('l502','A1','A1-6'),
('l7','A1','A1-7'),
('l509','A1','A1-7'),
('l510','A1','A1-7'),
('l1101','A1','A1-8'),
('l1102','A1','A1-8'),
('l1103','A1','A1-9'),
('l1104','A1','A1-9'),
('l1105','A1','A1-10'),
('l1106','A1','A1-10'),
('l1202','A1','A1-11'),
('l1203','A1','A1-11'),
('l1204','A1','A1-11'),
('l9','A2','A2-1'),
('l10','A2','A2-1'),
('l11','A2','A2-2'),
('l511','A2','A2-2'),
('l12','A2','A2-2'),
('l512','A2','A2-2'),
('l505','A2','A2-3'),
('l15','A2','A2-3'),
('l506','A2','A2-3'),
('l13','A2','A2-4'),
('l514','A2','A2-4'),
('l14','A2','A2-4'),
('l513','A2','A2-5'),
('l523','A2','A2-5'),
('l524','A2','A2-5'),
('l517','A2','A2-6'),
('l518','A2','A2-6'),
('l519','A2','A2-7'),
('l520','A2','A2-7'),
('l521','A2','A2-8'),
('l522','A2','A2-8'),
('l16','A2','A2-9'),
('l525','A2','A2-9'),
('l526','A2','A2-9'),
('l515','A2','A2-10'),
('l516','A2','A2-10'),
('l527','A2','A2-10'),
('l528','A2','A2-10'),
('l1301','A2','A2-11'),
('l1302','A2','A2-11'),
('l101','B1','B1-1'),
('l102','B1','B1-1'),
('l601','B1','B1-1'),
('l602','B1','B1-1'),
('l103','B1','B1-2'),
('l104','B1','B1-2'),
('l604','B1','B1-2'),
('l603','B1','B1-3'),
('l112','B1','B1-3'),
('l105','B1','B1-4'),
('l108','B1','B1-4'),
('l107','B1','B1-5'),
('l607','B1','B1-5'),
('l608','B1','B1-5'),
('l111','B1','B1-6'),
('l611','B1','B1-6'),
('l612','B1','B1-6'),
('l106','B1','B1-7'),
('l605','B1','B1-7'),
('l606','B1','B1-7'),
('l109','B1','B1-8'),
('l110','B1','B1-8'),
('l609','B1','B1-9'),
('l610','B1','B1-9'),
('l613','B1','B1-10'),
('l614','B1','B1-10'),
('l1401','B1','B1-11'),
('l1402','B1','B1-11'),
('l201','B2','B2-1'),
('l207','B2','B2-1'),
('l202','B2','B2-2'),
('l702','B2','B2-2'),
('l203','B2','B2-3'),
('l204','B2','B2-3'),
('l205','B2','B2-4'),
('l206','B2','B2-4'),
('l208','B2','B2-5'),
('l701','B2','B2-5'),
('l706','B2','B2-5'),
('l703','B2','B2-6'),
('l704','B2','B2-6'),
('l705','B2','B2-6'),
('l209','B2','B2-7'),
('l210','B2','B2-7'),
('l709','B2','B2-7'),
('l710','B2','B2-7'),
('l707','B2','B2-8'),
('l708','B2','B2-8'),
('l711','B2','B2-9'),
('l712','B2','B2-9'),
('l713','B2','B2-10'),
('l714','B2','B2-10'),
('l1501','B2','B2-11'),
('l1502','B2','B2-11'),
('l1503','B2','B2-11'),
('l301','C1','C1-1'),
('l302','C1','C1-1'),
('l303','C1','C1-2'),
('l304','C1','C1-2'),
('l305','C1','C1-3'),
('l306','C1','C1-3'),
('l801','C1','C1-4'),
('l802','C1','C1-4'),
('l307','C1','C1-5'),
('l308','C1','C1-5'),
('l310','C1','C1-5'),
('l309','C1','C1-6'),
('l811','C1','C1-6'),
('l812','C1','C1-6'),
('l803','C1','C1-7'),
('l804','C1','C1-7'),
('l805','C1','C1-8'),
('l806','C1','C1-8'),
('l807','C1','C1-9'),
('l808','C1','C1-9'),
('l809','C1','C1-10'),
('l810','C1','C1-10'),
('l813','C1','C1-11'),
('l814','C1','C1-11'),
('l1601','C1','C1-12'),
('l1602','C1','C1-12'),
('l1603','C1','C1-12'),
('l401','C2','C2-1'),
('l403','C2','C2-1'),
('l404','C2','C2-1'),
('l402','C2','C2-2'),
('l409','C2','C2-2'),
('l914','C2','C2-2'),
('l405','C2','C2-3'),
('l901','C2','C2-3'),
('l902','C2','C2-3'),
('l406','C2','C2-4'),
('l408','C2','C2-4'),
('l913','C2','C2-4'),
('l407','C2','C2-5'),
('l904','C2','C2-5'),
('l903','C2','C2-5'),
('l410','C2','C2-6'),
('l909','C2','C2-6'),
('l910','C2','C2-6'),
('l905','C2','C2-7'),
('l906','C2','C2-7'),
('l907','C2','C2-8'),
('l908','C2','C2-8'),
('l911','C2','C2-9'),
('l912','C2','C2-9'),
('l1701','C2','C2-10'),
('l1702','C2','C2-10'),
('l1703','C2','C2-10')
on conflict (ref) do update set level = excluded.level, unit_no = excluded.unit_no;

create or replace function public.ed_grant_chest(p_source_key text, p_type text)
returns jsonb language plpgsql security definer set search_path = public as $f$
declare c public.ed_chests; today_count int; kind text; ref text; v_ratio numeric; v_ok boolean := false;
        v_lvl text; v_unit text;
begin
  if auth.uid() is null then
    return jsonb_build_object('ok',false,'error','not_authenticated'); end if;
  perform public.ed_assert_not_banned();
  if p_type not in ('normal','rare','legendary')
     or p_source_key is null or length(p_source_key)<4 or length(p_source_key)>160
     or p_source_key !~ '^(lesson|exam|daily):[A-Za-z0-9._-]+$' then
    return jsonb_build_object('ok',false,'error','invalid_chest'); end if;
  kind:=split_part(p_source_key,':',1); ref:=split_part(p_source_key,':',2);
  perform pg_advisory_xact_lock(hashtext('ed_chest:' || auth.uid()::text));
  if kind='lesson' and ref !~ '^l[0-9]{1,5}$' then
    return jsonb_build_object('ok',false,'error','invalid_chest'); end if;
  if kind='exam' and ref !~ '^(L(A1|A2|B1|B2|C1|C2)|u[A-Z0-9]{1,4}-[0-9]{1,3})$' then
    return jsonb_build_object('ok',false,'error','invalid_chest'); end if;
  if kind='daily' and (p_type<>'normal'
       or ref not in (to_char(now() at time zone 'Asia/Riyadh','YYYY-MM-DD'),
                      to_char((now() at time zone 'Asia/Riyadh')-interval '1 day','YYYY-MM-DD'))) then
    return jsonb_build_object('ok',false,'error','invalid_chest'); end if;
  if kind='lesson' and p_type='legendary' then
    return jsonb_build_object('ok',false,'error','invalid_chest'); end if;
  if kind='exam' and ((ref ~ '^L(A1|A2|B1|B2|C1|C2)$') <> (p_type='legendary')) then
    return jsonb_build_object('ok',false,'error','invalid_chest'); end if;
  select * into c from public.ed_chests
   where user_id=auth.uid() and source_key=p_source_key;
  if found then
    return public.ed_wallet_json(auth.uid(),jsonb_build_object('duplicate',true,
      'chest',jsonb_build_object('id',c.id,'type',c.chest_type,'status',c.status)));
  end if;
  -- server-verified results only (client-written progress.data is not trusted)
  if kind='lesson' then
    select ratio into v_ratio from public.ed_lesson_results
     where user_id=auth.uid() and ref=ref;
    if v_ratio is null or v_ratio < 0.6 then
      -- skip exam: a passed unit exam (>=0.7) or level exam (>=0.85) fills its lessons
      select level, unit_no into v_lvl, v_unit from public.ed_lessons where ref=ref;
      select exists(
        select 1 from public.ed_exam_results e
         where e.user_id=auth.uid()
           and ( (e.ref = 'u' || coalesce(v_unit,'') and e.ratio >= 0.7)
              or (e.ref = 'L' || coalesce(v_lvl,'') and e.ratio >= 0.85)
              or (e.ref ~ '^L(A1|A2|B1|B2|C1|C2)$' and e.ratio >= 0.85
                  and public.ed_level_rank(substr(e.ref,2)) >= public.ed_level_rank(coalesce(v_lvl,'')) )
              )
      ) into v_ok;
      if not v_ok then
        return public.ed_wallet_json(auth.uid(), jsonb_build_object('ok',false,'error','not_in_progress')); end if;
      v_ratio := 0.6;
    end if;
    if p_type='rare' and v_ratio < 0.9 then
      return public.ed_wallet_json(auth.uid(), jsonb_build_object('ok',false,'error','not_in_progress')); end if;
  elsif kind='exam' then
    select ratio into v_ratio from public.ed_exam_results
     where user_id=auth.uid() and ref=ref;
    v_ok := v_ratio is not null and v_ratio >= case when ref ~ '^L' then 0.85 else 0.7 end;
    if not v_ok and ref ~ '^L(A1|A2|B1|B2|C1|C2)$' then
      select exists(select 1 from public.ed_exam_results e
                     where e.user_id=auth.uid() and e.ref ~ '^L(A1|A2|B1|B2|C1|C2)$'
                       and e.ratio >= 0.85
                       and public.ed_level_rank(substr(e.ref,2)) >= public.ed_level_rank(substr(ref,2)))
        into v_ok;
    end if;
    if not v_ok and ref ~ '^u' then
      select exists(select 1 from public.ed_exam_results e
                     where e.user_id=auth.uid() and e.ref ~ '^L(A1|A2|B1|B2|C1|C2)$'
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
  if p_type='legendary' and (select count(*) from public.ed_chests
       where user_id=auth.uid() and chest_type='legendary'
         and created_at>=date_trunc('day',now()))>=1 then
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
end $f$;

notify pgrst, 'reload schema';
