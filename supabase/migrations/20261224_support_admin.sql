-- Support tickets, grouped error log, email queue, admin allowlist.
-- Idempotent; creates only ed_support_* / ed_error_* / ed_email_* objects.
create extension if not exists pgcrypto;
create table if not exists public.ed_support_admins(
  email text primary key, created_at timestamptz not null default now());
insert into public.ed_support_admins(email) values('mohamed552204993@gmail.com')
  on conflict(email) do nothing;
create table if not exists public.ed_support_tickets(
  id uuid primary key default gen_random_uuid(),
  ref text unique not null default ('ED-SUP-'||upper(substr(replace(gen_random_uuid()::text,'-',''),1,8))),
  user_id uuid, user_email text, user_name text,
  category text not null default 'other', title text not null, body text not null,
  status text not null default 'new' check(status in('new','in_progress','resolved','closed')),
  admin_reply text, device text, app_version text, platform text,
  created_at timestamptz not null default now(), updated_at timestamptz not null default now());
create table if not exists public.ed_error_events(
  id uuid primary key default gen_random_uuid(),
  fingerprint text unique not null, kind text not null, message text not null,
  page text, user_id uuid, user_email text, device text, app_version text,
  occurrences int not null default 1, status text not null default 'new'
    check(status in('new','in_progress','resolved')),
  first_seen timestamptz not null default now(), last_seen timestamptz not null default now(),
  alerted_at timestamptz);
create table if not exists public.ed_email_queue(
  id uuid primary key default gen_random_uuid(),
  to_email text not null, subject text not null, body text not null,
  kind text not null default 'ticket', ref text,
  status text not null default 'pending' check(status in('pending','sent','failed')),
  attempts int not null default 0, last_error text,
  created_at timestamptz not null default now(), sent_at timestamptz);
create index if not exists ed_support_tickets_user_idx on public.ed_support_tickets(user_id,created_at desc);
create index if not exists ed_error_events_last_idx on public.ed_error_events(last_seen desc);
alter table public.ed_support_admins enable row level security;
alter table public.ed_support_tickets enable row level security;
alter table public.ed_error_events enable row level security;
alter table public.ed_email_queue enable row level security;
revoke all on public.ed_support_admins,public.ed_support_tickets,public.ed_error_events,public.ed_email_queue from anon,authenticated;
grant all on public.ed_support_admins,public.ed_support_tickets,public.ed_error_events,public.ed_email_queue to service_role;
-- own tickets readable by owner (writes only via Edge Function/service role)
drop policy if exists ed_support_tickets_select_own on public.ed_support_tickets;
create policy ed_support_tickets_select_own on public.ed_support_tickets
  for select to authenticated using(auth.uid()=user_id);
grant select on public.ed_support_tickets to authenticated;
create or replace function public.ed_is_admin() returns boolean
language sql stable security definer set search_path=public as $$
  select exists(select 1 from public.ed_support_admins
    where lower(email)=lower(coalesce(auth.jwt()->>'email','')));
$$;
create or replace function public.ed_admin_stats() returns jsonb
language plpgsql stable security definer set search_path=public as $$
declare r jsonb;
begin
  if not public.ed_is_admin() then raise exception 'forbidden'; end if;
  select jsonb_build_object(
    'users',(select count(*) from auth.users),
    'tickets_new',(select count(*) from public.ed_support_tickets where status='new'),
    'tickets_total',(select count(*) from public.ed_support_tickets),
    'errors_new',(select count(*) from public.ed_error_events where status='new'),
    'errors_total',(select count(*) from public.ed_error_events),
    'email_pending',(select count(*) from public.ed_email_queue where status='pending')
  ) into r; return r;
end $$;
create or replace function public.ed_log_error(p_kind text,p_message text,p_page text default null,
  p_device text default null,p_app_version text default null) returns jsonb
language plpgsql security definer set search_path=public as $$
declare fp text; row public.ed_error_events;
begin
  p_kind:=left(coalesce(nullif(trim(p_kind),''),'error'),60);
  p_message:=left(coalesce(nullif(trim(p_message),''),'unknown'),500);
  fp:=md5(p_kind||'|'||regexp_replace(lower(p_message),'[0-9a-f]{8,}','N','g')||'|'||coalesce(p_page,''));
  insert into public.ed_error_events(fingerprint,kind,message,page,user_id,user_email,device,app_version)
  values(fp,p_kind,p_message,left(p_page,200),auth.uid(),auth.jwt()->>'email',left(p_device,200),left(p_app_version,40))
  on conflict(fingerprint) do update set occurrences=public.ed_error_events.occurrences+1,
    last_seen=now(), status=case when public.ed_error_events.status='resolved' then 'new' else public.ed_error_events.status end
  returning * into row;
  return jsonb_build_object('ok',true,'fingerprint',fp,'occurrences',row.occurrences);
end $$;
revoke all on function public.ed_admin_stats() from public,anon;
grant execute on function public.ed_admin_stats() to authenticated;
revoke all on function public.ed_log_error(text,text,text,text,text) from public;
grant execute on function public.ed_log_error(text,text,text,text,text) to anon,authenticated;
grant execute on function public.ed_is_admin() to authenticated;
notify pgrst,'reload schema';
