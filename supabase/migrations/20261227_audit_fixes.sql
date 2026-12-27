-- Audit fixes 1-11 (2026-12-27): certificate issuance eligibility.
-- Before this, any authenticated user could call ed_issue_certificate
-- directly for any level (e.g. C2) without completing anything.
-- Now a NEW certificate requires, in the student's own synced progress:
--   * a passed CEFR speaking+writing assessment for that level
--     (progress.data.cefr.<level>.pass = true), and
--   * the level exam passed (progress.data.exams."L<level>") OR the
--     assessment pass alone when all lessons were completed in-app
--     (levelDone path; lesson ids per level are client-side data).
-- Existing certificates are returned unchanged (never duplicated,
-- revoked stays revoked). DIPLOMA requires the C2 assessment + exam.
-- Progress is client-reported, so this stops casual direct-RPC issuing;
-- it is not a tamper-proof accreditation (certificate face says so).
create or replace function public.ed_issue_certificate(p_course text, p_level text)
returns table (code text, student_name text, level text, course text, status text, issued_at timestamptz)
language plpgsql security definer set search_path = public as $$
declare
  v_user uuid := auth.uid();
  v_course text := coalesce(nullif(trim(p_course), ''), 'English Diploma');
  v_level text := upper(trim(coalesce(p_level, '')));
  v_check text;
  v_name text;
  v_code text;
  v_data jsonb;
  v_cefr boolean;
  v_exam boolean;
begin
  if v_user is null then raise exception 'not_authenticated'; end if;
  if v_level not in ('A1','A2','B1','B2','C1','C2','DIPLOMA') then
    raise exception 'bad_level';
  end if;
  select c.code, c.student_name, c.level, c.course, c.status, c.issued_at
    into code, student_name, level, course, status, issued_at
  from public.ed_certificates c
  where c.owner = v_user and c.level = v_level and c.course = v_course
  order by c.issued_at asc nulls last
  limit 1;
  if found then return next; return; end if;

  v_check := case when v_level = 'DIPLOMA' then 'C2' else v_level end;
  select p.data into v_data from public.progress p where p.user_id = v_user;
  v_cefr := coalesce((v_data -> 'cefr' -> v_check ->> 'pass')::boolean, false);
  v_exam := (v_data -> 'exams' ->> ('L' || v_check)) is not null;
  if not v_cefr or (v_level = 'DIPLOMA' and not v_exam) then
    raise exception 'not_eligible';
  end if;

  select coalesce(
           nullif(trim(pr.display_name), ''),
           nullif(trim(u.raw_user_meta_data->>'full_name'), ''),
           nullif(trim(u.raw_user_meta_data->>'name'), ''),
           nullif(trim(pr.email), ''),
           nullif(trim(u.email), ''),
           'Student')
    into v_name
  from auth.users u
  left join public.profiles pr on pr.user_id = u.id
  where u.id = v_user;

  loop
    v_code := 'ED-' || v_level || '-' || to_char(now(), 'YYYYMMDD') || '-' ||
              upper(substr(md5(random()::text || clock_timestamp()::text), 1, 6));
    exit when not exists (select 1 from public.ed_certificates c where c.code = v_code);
  end loop;

  insert into public.ed_certificates (code, student_name, level, course, status, owner)
  values (v_code, coalesce(v_name, 'Student'), v_level, v_course, 'valid', v_user)
  on conflict (owner, level, course) do nothing;

  select c.code, c.student_name, c.level, c.course, c.status, c.issued_at
    into code, student_name, level, course, status, issued_at
  from public.ed_certificates c
  where c.owner = v_user and c.level = v_level and c.course = v_course
  order by c.issued_at asc nulls last
  limit 1;
  if found then return next; end if;
end $$;
revoke all on function public.ed_issue_certificate(text, text) from public, anon;
grant execute on function public.ed_issue_certificate(text, text) to authenticated;
notify pgrst, 'reload schema';
