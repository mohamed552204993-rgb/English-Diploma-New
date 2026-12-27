-- Admin students/pro lists. Service-role only; support function checks admin email first.
create or replace function public.ed_admin_users_count()
returns bigint language sql security definer set search_path=public,auth as $$
  select count(*) from auth.users;
$$;
revoke all on function public.ed_admin_users_count() from public,anon,authenticated;
grant execute on function public.ed_admin_users_count() to service_role;

create or replace function public.ed_admin_students(p_pro_only boolean default false)
returns jsonb language sql security definer set search_path=public,auth as $$
  select coalesce(jsonb_agg(row_to_json(x) order by x.joined_at desc),'[]'::jsonb)
  from (
    select
      coalesce(nullif(p.display_name,''), nullif(u.raw_user_meta_data->>'full_name',''),
               nullif(u.raw_user_meta_data->>'name',''), split_part(u.email,'@',1)) as name,
      u.email as email,
      case when s.plan='pro' and s.current_period_end>now() then 'pro' else 'free' end as plan,
      u.created_at as joined_at,
      case when s.plan='pro' and s.current_period_end>now() then s.current_period_end end as pro_until,
      case when s.plan='pro' and s.current_period_end>now()
           then greatest(0,ceil(extract(epoch from (s.current_period_end-now()))/86400)::int) end as days_left
    from auth.users u
    left join public.ed_profiles p on p.user_id=u.id
    left join public.subscriptions s on s.user_id=u.id
    where (not coalesce(p_pro_only,false))
       or (s.plan='pro' and s.current_period_end>now())
  ) x;
$$;
revoke all on function public.ed_admin_students(boolean) from public,anon,authenticated;
grant execute on function public.ed_admin_students(boolean) to service_role;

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
revoke all on function public.ed_admin_referrals(text) from public,anon,authenticated;
grant execute on function public.ed_admin_referrals(text) to service_role;
