-- Admin moderation (Mohammed 2026-12-27): warn/ban 3 days or a week,
-- unban, permanent account deletion with the email blocked from
-- re-registering (email or Google). Service-role only; the support
-- function checks the admin email first and drives GoTrue ban/delete.
-- Live schema note: there is NO public.ed_admins table; the admin
-- allowlist is public.ed_support_admins(email). Ensure it exists, seed
-- the owner, and (re)define ed_is_admin() against it so community
-- moderation never fails on a missing ed_admins relation.
create table if not exists public.ed_support_admins(
  email text primary key, created_at timestamptz not null default now());
insert into public.ed_support_admins(email) values('mohamed552204993@gmail.com')
  on conflict(email) do nothing;
alter table public.ed_support_admins enable row level security;
revoke all on public.ed_support_admins from anon,authenticated;
grant all on public.ed_support_admins to service_role;
create or replace function public.ed_is_admin() returns boolean
language sql stable security definer set search_path=public as $$
  select exists(select 1 from public.ed_support_admins
    where lower(email)=lower(coalesce(auth.jwt()->>'email','')));
$$;
revoke all on function public.ed_is_admin() from public,anon;
grant execute on function public.ed_is_admin() to authenticated,service_role;
create table if not exists public.ed_user_bans(
  user_id uuid primary key,
  email text,
  banned_until timestamptz,
  warnings int not null default 0,
  reason text,
  updated_at timestamptz not null default now());
create table if not exists public.ed_banned_emails(
  email text primary key,
  reason text,
  created_at timestamptz not null default now());
create table if not exists public.ed_moderation_log(
  id bigint generated always as identity primary key,
  admin_email text,
  target_user_id uuid,
  target_email text,
  action text not null,
  detail text,
  created_at timestamptz not null default now());
alter table public.ed_user_bans enable row level security;
alter table public.ed_banned_emails enable row level security;
alter table public.ed_moderation_log enable row level security;
revoke all on public.ed_user_bans,public.ed_banned_emails,public.ed_moderation_log
  from anon,authenticated;
grant all on public.ed_user_bans,public.ed_banned_emails,public.ed_moderation_log
  to service_role;

-- Block re-registration with a permanently deleted email, any provider.
create or replace function public.ed_block_banned_email()
returns trigger language plpgsql security definer set search_path=public as $$
begin
  if new.email is not null and exists(
    select 1 from public.ed_banned_emails where email=lower(new.email)) then
    raise exception 'email_banned';
  end if;
  return new;
end $$;
drop trigger if exists ed_block_banned_email_trg on auth.users;
create trigger ed_block_banned_email_trg
  before insert on auth.users
  for each row execute function public.ed_block_banned_email();

-- Students list now carries user_id + ban state for the admin panel.
create or replace function public.ed_admin_students(p_pro_only boolean default false)
returns jsonb language sql security definer set search_path=public,auth as $$
  select coalesce(jsonb_agg(row_to_json(x) order by x.joined_at desc),'[]'::jsonb)
  from (
    select
      u.id as user_id,
      coalesce(nullif(p.display_name,''), nullif(u.raw_user_meta_data->>'full_name',''),
               nullif(u.raw_user_meta_data->>'name',''), split_part(u.email,'@',1)) as name,
      u.email as email,
      case when s.plan='pro' and s.current_period_end>now() then 'pro' else 'free' end as plan,
      u.created_at as joined_at,
      case when s.plan='pro' and s.current_period_end>now() then s.current_period_end end as pro_until,
      case when s.plan='pro' and s.current_period_end>now()
           then greatest(0,ceil(extract(epoch from (s.current_period_end-now()))/86400)::int) end as days_left,
      case when b.banned_until>now() then b.banned_until end as banned_until,
      coalesce(b.warnings,0) as warnings
    from auth.users u
    left join public.ed_profiles p on p.user_id=u.id
    left join lateral (
      select plan,current_period_end from public.subscriptions
      where user_id=u.id order by current_period_end desc nulls last limit 1
    ) s on true
    left join public.ed_user_bans b on b.user_id=u.id
    where (not coalesce(p_pro_only,false))
       or (s.plan='pro' and s.current_period_end>now())
  ) x;
$$;
revoke all on function public.ed_admin_students(boolean) from public,anon,authenticated;
grant execute on function public.ed_admin_students(boolean) to service_role;

create or replace function public.ed_admin_resolve_user(p_email text)
returns jsonb language sql security definer set search_path=public,auth as $$
  select jsonb_build_object('user_id',u.id,'email',u.email)
  from auth.users u where lower(u.email)=lower(trim(p_email)) limit 1;
$$;

create or replace function public.ed_admin_record_ban(
  p_user uuid,p_email text,p_days int,p_admin text)
returns jsonb language plpgsql security definer set search_path=public as $$
declare until timestamptz:=now()+make_interval(days=>p_days); w int;
begin
  if exists(select 1 from public.ed_support_admins
            where lower(email)=lower(trim(p_email))) then
    raise exception 'cannot_moderate_admin';
  end if;
  insert into public.ed_user_bans(user_id,email,banned_until,warnings,updated_at)
  values(p_user,lower(p_email),until,1,now())
  on conflict(user_id) do update
    set email=excluded.email,banned_until=excluded.banned_until,
        warnings=public.ed_user_bans.warnings+1,updated_at=now()
  returning warnings into w;
  insert into public.ed_moderation_log(admin_email,target_user_id,target_email,action,detail)
  values(p_admin,p_user,lower(p_email),'warn_ban',p_days||' days');
  return jsonb_build_object('ok',true,'banned_until',until,'warnings',w);
end $$;

create or replace function public.ed_admin_record_unban(
  p_user uuid,p_email text,p_admin text)
returns jsonb language plpgsql security definer set search_path=public as $$
begin
  update public.ed_user_bans set banned_until=null,updated_at=now() where user_id=p_user;
  insert into public.ed_moderation_log(admin_email,target_user_id,target_email,action)
  values(p_admin,p_user,lower(p_email),'unban');
  return jsonb_build_object('ok',true);
end $$;

create or replace function public.ed_ban_status(p_user uuid)
returns jsonb language sql security definer set search_path=public as $$
  select coalesce(
    (select jsonb_build_object('banned',coalesce(banned_until>now(),false),'banned_until',banned_until,
                               'warnings',warnings)
     from public.ed_user_bans where user_id=p_user),
    jsonb_build_object('banned',false,'warnings',0));
$$;

create or replace function public.ed_admin_bans()
returns jsonb language sql security definer set search_path=public as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'email',email,'banned_until',banned_until,'warnings',warnings)),'[]'::jsonb)
  from public.ed_user_bans where warnings>0 or banned_until>now();
$$;

-- Permanent deletion, step 1: block the email forever and return the
-- student's recording paths so the function can remove the files.
create or replace function public.ed_admin_prepare_delete(
  p_user uuid,p_email text,p_admin text)
returns jsonb language plpgsql security definer set search_path=public,auth as $$
declare real_email text; paths jsonb;
begin
  select email into real_email from auth.users where id=p_user;
  if real_email is null then raise exception 'user_not_found'; end if;
  if lower(real_email)<>lower(trim(p_email)) then raise exception 'email_mismatch'; end if;
  if exists(select 1 from public.ed_support_admins
            where lower(email)=lower(real_email)) then
    raise exception 'cannot_delete_admin';
  end if;
  insert into public.ed_banned_emails(email,reason)
  values(lower(real_email),'deleted_by_admin')
  on conflict(email) do nothing;
  select coalesce(jsonb_agg(x),'[]'::jsonb) into paths from (
    select audio_path as x from public.ed_voice_posts
     where user_id=p_user and audio_path is not null
    union all
    select audio_path from public.ed_voice_replies
     where user_id=p_user and audio_path is not null
  ) s;
  insert into public.ed_moderation_log(admin_email,target_user_id,target_email,action)
  values(p_admin,p_user,lower(real_email),'delete_account');
  return jsonb_build_object('ok',true,'email',real_email,'paths',paths);
end $$;

-- Permanent deletion, step 2: erase the student's rows everywhere.
-- Live schema: every owner column is uuid (auth.users.id); a few legacy
-- tables may carry the same id as text, so match both exactly. NOTE:
-- public.profiles is keyed by user_id uuid, it has NO id column.
create or replace function public.ed_admin_delete_user_data(p_user uuid)
returns jsonb language plpgsql security definer set search_path=public as $$
declare r record; n int:=0;
begin
  for r in
    select table_name,column_name,data_type from information_schema.columns
    where table_schema='public'
      and column_name in ('user_id','inviter_id','invitee_id','reporter_id','actor_id')
      and data_type in ('uuid','text')
    order by table_name,column_name
  loop
    if r.data_type='uuid' then
      execute format('delete from public.%I where %I=$1',r.table_name,r.column_name)
        using p_user;
    else
      execute format('delete from public.%I where %I=$1',r.table_name,r.column_name)
        using p_user::text;
    end if;
    n:=n+1;
  end loop;
  -- profiles variant keyed by id uuid (only if that column really exists)
  if exists(select 1 from information_schema.columns
            where table_schema='public' and table_name='profiles'
              and column_name='id' and data_type='uuid') then
    delete from public.profiles where id=p_user;
  end if;
  delete from public.ed_user_bans where user_id=p_user;
  return jsonb_build_object('ok',true,'tables_cleaned',n);
end $$;

-- Every RPC the support function calls, defined here too so running
-- this one migration leaves the admin panel fully working.
create or replace function public.ed_admin_users_count()
returns bigint language sql security definer set search_path=public,auth as $$
  select count(*) from auth.users;
$$;
create or replace function public.ed_admin_referrals(p_status text)
returns jsonb language sql security definer set search_path=public,auth as $$
  select coalesce(jsonb_agg(row_to_json(x) order by x.created_at desc),'[]'::jsonb)
  from (
    select coalesce(nullif(ip.display_name,''),iu.email) as inviter_name, iu.email as inviter_email,
           coalesce(nullif(ep.display_name,''),eu.email) as invitee_name, eu.email as invitee_email,
           r.status, r.reject_reason, r.created_at, r.rewarded_at
    from public.referrals r
    join auth.users iu on iu.id=r.inviter_id
    join auth.users eu on eu.id=r.invitee_id
    left join public.ed_profiles ip on ip.user_id=r.inviter_id
    left join public.ed_profiles ep on ep.user_id=r.invitee_id
    where r.status=p_status
  ) x;
$$;
revoke all on function public.ed_admin_users_count() from public,anon,authenticated;
revoke all on function public.ed_admin_referrals(text) from public,anon,authenticated;
grant execute on function public.ed_admin_users_count() to service_role;
grant execute on function public.ed_admin_referrals(text) to service_role;

revoke all on function public.ed_admin_resolve_user(text) from public,anon,authenticated;
revoke all on function public.ed_admin_record_ban(uuid,text,int,text) from public,anon,authenticated;
revoke all on function public.ed_admin_record_unban(uuid,text,text) from public,anon,authenticated;
revoke all on function public.ed_ban_status(uuid) from public,anon,authenticated;
revoke all on function public.ed_admin_bans() from public,anon,authenticated;
revoke all on function public.ed_admin_prepare_delete(uuid,text,text) from public,anon,authenticated;
revoke all on function public.ed_admin_delete_user_data(uuid) from public,anon,authenticated;
grant execute on function public.ed_admin_resolve_user(text) to service_role;
grant execute on function public.ed_admin_record_ban(uuid,text,int,text) to service_role;
grant execute on function public.ed_admin_record_unban(uuid,text,text) to service_role;
grant execute on function public.ed_ban_status(uuid) to service_role;
grant execute on function public.ed_admin_bans() to service_role;
grant execute on function public.ed_admin_prepare_delete(uuid,text,text) to service_role;
grant execute on function public.ed_admin_delete_user_data(uuid) to service_role;
