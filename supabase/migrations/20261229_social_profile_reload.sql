-- Student profile opening, third step (2026-12-29 night).
--
-- The table-agnostic ed_social_profile migration ran live with
-- Success and an anon probe now returns 42501 (function exists,
-- permission denied for anon), yet opening a student profile still
-- failed in the app. The client fix (canonical function first,
-- direct fetch with one refresh-token retry) ships in the app;
-- this migration only re-asserts the execute grant for the
-- authenticated role and forces PostgREST to reload its schema
-- cache, in case the cache still served the pre-migration 404.
-- Read-only, idempotent, assumes no table or column.
begin;

do $$
begin
  if exists (select 1 from pg_roles where rolname = 'authenticated')
     and to_regprocedure('public.ed_social_profile(uuid)') is not null then
    grant execute on function public.ed_social_profile(uuid) to authenticated;
  end if;
  if exists (select 1 from pg_roles where rolname = 'anon')
     and to_regprocedure('public.ed_social_profile(uuid)') is not null then
    revoke all on function public.ed_social_profile(uuid) from anon;
  end if;
end $$;

commit;

notify pgrst, 'reload schema';
