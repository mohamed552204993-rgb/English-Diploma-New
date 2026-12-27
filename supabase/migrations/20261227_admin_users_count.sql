-- Admin dashboard: students count was blank because GoTrue admin list
-- response has no reliable `total` field. Count auth.users server-side.
-- Service-role only; the support Edge Function is the sole caller and it
-- already verifies the admin allowlist before asking.
create or replace function public.ed_admin_users_count() returns bigint
language sql stable security definer set search_path=public as $$
  select count(*) from auth.users;
$$;
revoke all on function public.ed_admin_users_count() from public,anon,authenticated;
grant execute on function public.ed_admin_users_count() to service_role;
notify pgrst,'reload schema';
