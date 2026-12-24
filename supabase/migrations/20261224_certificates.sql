-- Certificates: unique numbered, DB-issued, QR-verifiable, revocable.
create table if not exists public.certificates (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  student_name text not null,
  level text not null check (level in ('A1','A2','B1','B2','C1','C2','DIPLOMA')),
  score int check (score is null or (score >= 0 and score <= 100)),
  cert_no text not null unique,
  status text not null default 'valid' check (status in ('valid','revoked')),
  issued_at timestamptz not null default now(),
  unique (user_id, level)
);
create sequence if not exists public.certificates_seq;
alter table public.certificates enable row level security;
drop policy if exists certificates_select_own on public.certificates;
create policy certificates_select_own on public.certificates
  for select to authenticated using (auth.uid() = user_id);
-- No client insert/update/delete policies: issuance only via RPC below.

create or replace function public.ed_issue_certificate(p_level text, p_name text, p_score int default null)
returns table (cert_no text, student_name text, level text, score int, status text, issued_at timestamptz)
language plpgsql security definer set search_path = public as $$
declare v_user uuid := auth.uid(); v_no text;
begin
  if v_user is null then raise exception 'not_authenticated'; end if;
  if p_level not in ('A1','A2','B1','B2','C1','C2','DIPLOMA') then raise exception 'bad_level'; end if;
  if coalesce(trim(p_name),'') = '' then raise exception 'bad_name'; end if;
  v_no := 'ED-' || p_level || '-' || to_char(now(),'YYYYMMDD') || '-' ||
          lpad(nextval('public.certificates_seq')::text, 4, '0');
  insert into public.certificates (user_id, student_name, level, score, cert_no)
  values (v_user, trim(p_name), p_level, p_score, v_no)
  on conflict (user_id, level) do update
    set student_name = excluded.student_name,
        score = coalesce(excluded.score, public.certificates.score)
  returning certificates.cert_no, certificates.student_name, certificates.level,
            certificates.score, certificates.status, certificates.issued_at
  into cert_no, student_name, level, score, status, issued_at;
  return next;
end $$;

create or replace function public.ed_verify_certificate(p_no text)
returns table (cert_no text, student_name text, level text, score int, status text, issued_at timestamptz)
language sql security definer set search_path = public as $$
  select cert_no, student_name, level, score, status, issued_at
  from public.certificates where cert_no = upper(trim(p_no)) limit 1;
$$;

revoke all on function public.ed_issue_certificate(text,text,int) from public, anon;
grant execute on function public.ed_issue_certificate(text,text,int) to authenticated;
revoke all on function public.ed_verify_certificate(text) from public;
grant execute on function public.ed_verify_certificate(text) to anon, authenticated;

-- Live-DB alignment (2026-12-24): the project already had
-- issue_certificate(p_level_order int) and verify_certificate(p_code)
-- returning jsonb {ok,...}. The app/verify page try ed_* first and fall
-- back to those live names, so certificates register either way.
-- Running this migration adds the ed_* pair above; it does not drop or
-- replace the pre-existing functions.
notify pgrst, 'reload schema';
