-- 20270101_18_cefr_cert_rng_fix.sql
-- Fix (found during live verification of M-1): ed_issue_certificate called
-- gen_random_bytes(15) unqualified, but pgcrypto is installed in the
-- `extensions` schema and the function runs with search_path = 'public', so
-- every call failed with 42883 "function gen_random_bytes(integer) does not
-- exist". Replace the RNG source with the built-in gen_random_uuid() (two
-- UUIDs -> 32 random bytes) so the certificate code is still random and
-- unguessable without depending on pgcrypto's schema.
-- Everything else in the function is unchanged from 20270101_15.

create or replace function public.ed_issue_certificate(p_course text, p_level text)
returns table(code text, student_name text, level text, course text, status text, issued_at timestamp with time zone)
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_user uuid:=auth.uid();
  v_course text:=coalesce(nullif(trim(p_course),''),'English Diploma');
  v_level text:=upper(trim(coalesce(p_level,'')));
  v_check text; v_name text; v_code text;
  v_pass boolean; v_score numeric; v_sp numeric; v_wr numeric; v_method text;
  v_exam numeric; v_exam_total int;
  v_alpha text:='ABCDEFGHJKMNPQRSTUVWXYZ23456789';
  v_bytes bytea; i int;
begin
  if v_user is null then raise exception 'not_authenticated'; end if;
  perform public.ed_assert_not_banned();
  if v_course <> 'English Diploma' then raise exception 'bad_course'; end if;
  if v_level not in ('A1','A2','B1','B2','C1','C2','DIPLOMA') then
    raise exception 'bad_level';
  end if;
  perform pg_advisory_xact_lock(hashtext('ed_cert:' || v_user::text));
  select c.code,c.student_name,c.level,c.course,c.status,c.issued_at
    into code,student_name,level,course,status,issued_at
    from public.ed_certificates c
   where c.owner=v_user and c.level=v_level and c.course=v_course
   order by c.issued_at asc nulls last limit 1;
  if found then return next; return; end if;

  if not public.ed_is_pro(v_user) then raise exception 'pro_required'; end if;
  if not public.ed_rate_hit('cert_issue',v_user::text,10,86400) then
    raise exception 'rate_limited';
  end if;

  v_check:=case when v_level='DIPLOMA' then 'C2' else v_level end;
  select r.pass, r.score, r.speaking, r.writing, r.method
    into v_pass, v_score, v_sp, v_wr, v_method
    from public.ed_cefr_results r
   where r.user_id=v_user and r.level=v_check;
  select e.ratio, coalesce(e.total,0) into v_exam, v_exam_total
    from public.ed_exam_results e
   where e.user_id=v_user and e.ref=('L'||v_check);
  if v_pass is not true
     or v_score is null or v_score<70
     or coalesce(v_sp,0)<60
     or coalesce(v_wr,0)<60
     or v_exam is null or v_exam<0.6
     or coalesce(v_exam_total,0)<3 then
    raise exception 'not_eligible';
  end if;

  select coalesce(nullif(trim(pr.display_name),''),
                  nullif(trim(ep.display_name),''),
                  nullif(trim(u.raw_user_meta_data->>'full_name'),''),
                  nullif(trim(u.raw_user_meta_data->>'name'),''),
                  'Student')
    into v_name
    from auth.users u
    left join public.profiles pr on pr.user_id=u.id
    left join public.ed_profiles ep on ep.user_id=u.id
   where u.id=v_user;

  loop
    -- pgcrypto lives in the `extensions` schema on Supabase and is not on this
    -- function's search_path; build the random bytes from the built-in UUID
    -- generator (pg_catalog) instead.
    v_bytes:=decode(replace(gen_random_uuid()::text || gen_random_uuid()::text,'-',''),'hex');
    v_code:='ED-'||v_level||'-';
    for i in 0..19 loop
      v_code:=v_code||substr(v_alpha,1+(get_byte(v_bytes,i*3/4)%31),1);
      if i in (4,9,14) then v_code:=v_code||'-'; end if;
    end loop;
    exit when not exists(select 1 from public.ed_certificates c where c.code=v_code);
  end loop;

  insert into public.ed_certificates(code,student_name,level,course,status,owner,eligibility)
  select v_code,coalesce(v_name,'Student'),v_level,v_course,'valid',v_user,
         jsonb_build_object('cefr',jsonb_build_object('pass',v_pass,'score',v_score,
                             'speaking',v_sp,'writing',v_wr,'method',v_method,'source','server'),
                            'exam',v_exam,'exam_total',v_exam_total,
                            'exam_source','server','pro',true,'at',now())
   where not exists(select 1 from public.ed_certificates c
                     where c.owner=v_user and c.level=v_level
                       and c.course=v_course);

  select c.code,c.student_name,c.level,c.course,c.status,c.issued_at
    into code,student_name,level,course,status,issued_at
    from public.ed_certificates c
   where c.owner=v_user and c.level=v_level and c.course=v_course
   order by c.issued_at asc nulls last limit 1;
  if found then return next; end if;
end $function$;


revoke all on function public.ed_issue_certificate(text, text) from public, anon;
grant execute on function public.ed_issue_certificate(text, text) to authenticated;

notify pgrst, 'reload schema';
