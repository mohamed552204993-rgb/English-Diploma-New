-- Certificates on the ACTUAL live table (verified 2026-12-24):
--   public.ed_certificates(code, student_name, level, course, status, owner, issued_at)
-- The older public.certificates table is a different/legacy table and is
-- NOT touched here. One certificate per owner+level+course: duplicates are
-- removed (earliest valid row kept), unique indexes enforce it, and issuing
-- again returns the existing certificate (with its status) instead of
-- creating a second one. Verification returns status so revoked
-- certificates show as revoked, not valid.

create table if not exists public.ed_certificates (
  code text not null,
  student_name text not null,
  level text not null,
  course text not null,
  status text not null default 'valid',
  owner uuid not null references auth.users(id) on delete cascade,
  issued_at timestamptz not null default now()
);

-- Normalise status values already present.
update public.ed_certificates
set status = 'valid'
where status is null or trim(status) = '';
alter table public.ed_certificates alter column status set default 'valid';

-- Dedupe by code first (keep earliest), so the code unique index can build.
delete from public.ed_certificates c
using (
  select ctid,
         row_number() over (
           partition by code
           order by issued_at asc nulls last, ctid asc
         ) as rn
  from public.ed_certificates
) d
where c.ctid = d.ctid and d.rn > 1;

-- Dedupe per owner+level+course: keep the earliest valid row if any,
-- otherwise the earliest row (so a revoked-only history is preserved).
delete from public.ed_certificates c
using (
  select ctid,
         row_number() over (
           partition by owner, level, course
           order by (status = 'valid') desc, issued_at asc nulls last, ctid asc
         ) as rn
  from public.ed_certificates
) d
where c.ctid = d.ctid and d.rn > 1;

create unique index if not exists ed_certificates_code_uidx
  on public.ed_certificates (code);
create unique index if not exists ed_certificates_owner_level_course_uidx
  on public.ed_certificates (owner, level, course);

alter table public.ed_certificates enable row level security;
drop policy if exists ed_certificates_select_own on public.ed_certificates;
create policy ed_certificates_select_own on public.ed_certificates
  for select to authenticated using (auth.uid() = owner);
-- No client insert/update/delete policies: issuance only via RPC below,
-- revocation only by admin/service role.

-- Drop earlier overloads (incl. wrong-table versions) so PostgREST
-- resolves unambiguously and the new return shape (with status) applies.
drop function if exists public.ed_issue_certificate(text, text, int);
drop function if exists public.ed_issue_certificate(text, text, text);
drop function if exists public.ed_issue_certificate(text, text);
drop function if exists public.ed_verify_certificate(text);

create function public.ed_issue_certificate(p_course text, p_level text)
returns table (code text, student_name text, level text, course text, status text, issued_at timestamptz)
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

  -- Return the existing certificate; never issue a duplicate. A revoked
  -- certificate is returned as revoked, not silently re-issued.
  select c.code, c.student_name, c.level, c.course, c.status, c.issued_at
    into code, student_name, level, course, status, issued_at
  from public.ed_certificates c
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
    exit when not exists (select 1 from public.ed_certificates c where c.code = v_code);
  end loop;

  insert into public.ed_certificates (code, student_name, level, course, status, owner)
  values (v_code, coalesce(v_name, 'Student'), v_level, v_course, 'valid', v_user)
  on conflict (owner, level, course) do nothing;

  -- Whether we inserted or a concurrent call won, return the single row.
  select c.code, c.student_name, c.level, c.course, c.status, c.issued_at
    into code, student_name, level, course, status, issued_at
  from public.ed_certificates c
  where c.owner = v_user and c.level = v_level and c.course = v_course
  order by c.issued_at asc nulls last
  limit 1;
  if found then return next; end if;
end $$;

create function public.ed_verify_certificate(p_code text)
returns table (code text, student_name text, level text, course text, status text, issued_at timestamptz)
language sql security definer set search_path = public as $$
  select c.code, c.student_name, c.level, c.course,
         coalesce(nullif(trim(c.status), ''), 'valid'), c.issued_at
  from public.ed_certificates c
  where c.code = upper(trim(p_code))
  limit 1;
$$;

revoke all on function public.ed_issue_certificate(text, text) from public, anon;
grant execute on function public.ed_issue_certificate(text, text) to authenticated;
revoke all on function public.ed_verify_certificate(text) from public;
grant execute on function public.ed_verify_certificate(text) to anon, authenticated;

notify pgrst, 'reload schema';
