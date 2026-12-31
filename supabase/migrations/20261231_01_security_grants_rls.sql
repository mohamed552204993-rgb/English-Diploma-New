-- 2026-12-31 — Security hardening phase 1 (P0-1..P2-12), part 1 of N
-- 1) Table privileges: strip TRUNCATE / REFERENCES / TRIGGER / MAINTAIN
--    from anon, authenticated and PUBLIC on every public table, and stop
--    default privileges from granting them again to future tables.
-- 2) Function privileges: no function in public is executable by PUBLIC or
--    anon any more (Supabase grants EXECUTE on new functions to PUBLIC by
--    default). authenticated keeps exactly the functions it had before,
--    anon keeps only ed_verify_certificate (public certificate verification
--    page: docs/verify.html).
-- 3) Fixed search_path on the nine functions that had none.
-- 4) Study-room tables: open SELECT (qual=true, anon included) replaced by
--    a members-only policy (the app reads rooms through RPCs).
-- 5) Duplicate indexes removed (no query change: identical definitions).

-- ---------- 1. table privileges -------------------------------------------
revoke truncate, references, trigger, maintain on all tables in schema public from anon, authenticated, public;
revoke all on all sequences in schema public from anon, authenticated, public;

alter default privileges for role postgres in schema public
  revoke truncate, references, trigger, maintain on tables from anon, authenticated, public;

do $$
begin
  execute 'alter default privileges for role supabase_admin in schema public revoke truncate, references, trigger, maintain on tables from anon, authenticated';
exception when others then
  raise notice 'default privileges for supabase_admin skipped: %', sqlerrm;
end $$;

-- ---------- 2. function privileges ----------------------------------------
do $$
declare
  r record;
  v_sig text;
  keep text[] := '{}';
begin
  -- functions authenticated is allowed to execute today (directly or via PUBLIC)
  for r in
    select p.oid, p.oid::regprocedure::text as sig
      from pg_proc p join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public'
       and has_function_privilege('authenticated', p.oid, 'EXECUTE')
  loop
    keep := array_append(keep, r.sig);
  end loop;

  execute 'revoke execute on all functions in schema public from public, anon';
  execute 'revoke execute on all routines in schema public from public, anon';

  foreach v_sig in array keep loop
    begin
      execute 'grant execute on function ' || v_sig || ' to authenticated';
    exception when others then
      raise notice 'grant skipped %: %', v_sig, sqlerrm;
    end;
  end loop;
end $$;

-- Guest surface: only the public certificate verification lookup.
grant execute on function public.ed_verify_certificate(text) to anon;

-- service_role keeps everything it needs (explicit grants already exist for
-- the service-only functions; re-assert on all of them to be safe).
grant execute on all functions in schema public to service_role;

-- ---------- 3. fixed search_path ------------------------------------------
alter function public.certificate_level_name(integer) set search_path = public, pg_temp;
alter function public.current_week_key() set search_path = public, pg_temp;
alter function public.ed_profile_json(public.ed_profiles) set search_path = public, pg_temp;
alter function public.ed_sync_sub_expiry() set search_path = public, pg_temp;
alter function public.ed_tier_name(integer, text) set search_path = public, pg_temp;
alter function public.ed_week_start(timestamptz) set search_path = public, pg_temp;
alter function public.generate_unique_referral_code() set search_path = public, pg_temp;
alter function public.tier_from_rank(integer) set search_path = public, pg_temp;
alter function public.tier_rank(text) set search_path = public, pg_temp;

-- ---------- 4. study rooms: members only ---------------------------------
create or replace function public.ed_room_is_member(p_room uuid)
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select exists (
    select 1 from public.ed_room_members m
     where m.room_id = p_room and m.user_id = auth.uid()
  );
$$;
revoke all on function public.ed_room_is_member(uuid) from public, anon;
grant execute on function public.ed_room_is_member(uuid) to authenticated, service_role;

drop policy if exists ed_study_rooms_select on public.ed_study_rooms;
drop policy if exists ed_room_members_select on public.ed_room_members;
drop policy if exists ed_room_messages_select on public.ed_room_messages;

create policy ed_study_rooms_select on public.ed_study_rooms
  for select to authenticated
  using (public.ed_room_is_member(id));

create policy ed_room_members_select on public.ed_room_members
  for select to authenticated
  using (public.ed_room_is_member(room_id));

create policy ed_room_messages_select on public.ed_room_messages
  for select to authenticated
  using (public.ed_room_is_member(room_id));

revoke all on public.ed_study_rooms, public.ed_room_members, public.ed_room_messages from anon;
grant select on public.ed_study_rooms, public.ed_room_members, public.ed_room_messages to authenticated;

-- ---------- 5. duplicate indexes ------------------------------------------
drop index if exists public.certificates_code_idx;
drop index if exists public.ed_profiles_user_id_uidx;
drop index if exists public.ed_profiles_username_key;
drop index if exists public.ed_profiles_username_uidx;
