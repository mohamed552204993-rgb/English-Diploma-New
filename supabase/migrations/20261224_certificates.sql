-- Certificates aligned to the actual live DB (verified 2026-12-24):
--   public.certificates(owner, student_name, level, course, code, issued_at)
--   ed_issue_certificate(p_course text, p_level text)
--     returns code / student_name / level / course / issued_at
--   ed_verify_certificate(p_code text)
-- One certificate per owner+level+course: duplicates are removed keeping the
-- earliest row, a unique index enforces it, and issuing again returns the
-- existing certificate instead of creating a second one.

create table if not exists public.certificates (
  id uuid primary key default gen_random_uuid(),
  owner uuid not null references auth.users(id) on delete cascade,
  student_name text not null,
  level text not null,
  course text not null,
  code text not null unique,
  issued_at timestamptz not null default now()
);

-- Dedupe: keep the earliest issued row per owner+level+course.
delete from public.certificates c
using (
  select ctid,
         row_number() over (
           partition by owner, level, course
           order by issued_at asc nulls last, ctid asc
         ) as rn
  from public.certificates
) d
where c.ctid = d.ctid and d.rn > 1;

create unique index if not exists certificates_owner_level_course_uidx
  on public.certificates (owner, level, course);

alter table public.certificates enable row level security;
drop policy if exists certificates_select_own on public.certificates;
create policy certificates_select_own on public.certificates
  for select to authenticated using (auth.uid() = owner);
-- No client insert/update/delete policies: issuance only via RPC below.

-- Drop earlier wrong-signature overloads so PostgREST resolves unambiguously.
drop function if exists public.ed_issue_certificate(text, text, int);
drop function if exists public.ed_issue_certificate(text, text, text);
drop function if exists public.ed_issue_certificate(text, text);
drop function if exists public.ed_verify_certificate(text);

create function public.ed_issue_certificate(p_course text, p_level text)
returns table (code text, student_name text, level text, course text, issued_at timestamptz)
language plpgsql security definer set search_path = public as $$
declare
  v_user uuid := auth.uid();
  v_course text := coalesce(nullif(trim(p_course), ''), 'English Diploma');
  v_level text := upper(trim(coalesce(p_level, '')));
  v_name text;
  v_code text;
begin
  if v_user is null then raise exception 'not_authenticated'; end if;
  if v_level not in ('A1','A2','B1','B2','C1','C2','DIPLOMA') then
    raise exception 'bad_level';
  end if;

  -- Return the existing certificate; never issue a duplicate.
  select c.code, c.student_name, c.level, c.course, c.issued_at
    into code, student_name, level, course, issued_at
  from public.certificates c
  where c.owner = v_user and c.level = v_level and c.course = v_course
  order by c.issued_at asc nulls last
  limit 1;
  if found then return next; return; end if;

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
    exit when not exists (select 1 from public.certificates c where c.code = v_code);
  end loop;

  insert into public.certificates (owner, student_name, level, course, code)
  values (v_user, coalesce(v_name, 'Student'), v_level, v_course, v_code)
  on conflict (owner, level, course) do nothing;

  -- Whether we inserted or a concurrent call won, return the single row.
  select c.code, c.student_name, c.level, c.course, c.issued_at
    into code, student_name, level, course, issued_at
  from public.certificates c
  where c.owner = v_user and c.level = v_level and c.course = v_course
  order by c.issued_at asc nulls last
  limit 1;
  if found then return next; end if;
end $$;

create function public.ed_verify_certificate(p_code text)
returns table (code text, student_name text, level text, course text, issued_at timestamptz)
language sql security definer set search_path = public as $$
  select c.code, c.student_name, c.level, c.course, c.issued_at
  from public.certificates c
  where c.code = upper(trim(p_code))
  limit 1;
$$;

revoke all on function public.ed_issue_certificate(text, text) from public, anon;
grant execute on function public.ed_issue_certificate(text, text) to authenticated;
revoke all on function public.ed_verify_certificate(text) from public;
grant execute on function public.ed_verify_certificate(text) to anon, authenticated;

notify pgrst, 'reload schema';
