-- Admin permanent-delete fix (Mohammed 2026-12-27, Probe Tester
-- «تعذّر الحذف»): ed_admin_delete_user_data assumed every owner column
-- is named user_id/inviter_id/invitee_id/reporter_id/actor_id and that
-- every foreign key to auth.users cascades. The live schema has
-- repeatedly diverged from the migration files (profiles keyed by
-- user_id with no id, ed_support_tickets.id uuid, admin allowlist
-- ed_support_admins(email)), so any surviving NO ACTION reference --
-- ed_certificates.owner, social requester/addressee/blocker/blocked/
-- reported/user_low/user_high, profiles.referred_by,
-- devices.welcome_user_id, storage-style owner columns -- made the
-- final GoTrue DELETE fail and the panel showed only «تعذّر الحذف».
-- The dynamic loop also iterated information_schema.columns, which
-- includes VIEWS: deleting through a view either errors or deletes
-- from the underlying table out of FK order, aborting the cleanup.
--
-- This redefinition, service-role only, for admin_delete_account only:
--   * touches real BASE TABLEs only, never views;
--   * deletes the student's rows for every ownership column name the
--     app uses (uuid or legacy text);
--   * discovers every remaining FK column pointing at auth.users(id)
--     in public and nulls it when nullable (other students' rows are
--     preserved, e.g. profiles.referred_by), deletes the row only
--     when the column cannot be nulled;
--   * retries in passes so inter-table FK order cannot abort it, and
--     raises with the exact table.column + error if anything still
--     blocks, instead of failing silently/generically;
--   * keeps the audit trail (ed_moderation_log) and the banned-email
--     row, which must survive the deletion.
create or replace function public.ed_admin_delete_user_data(p_user uuid)
returns jsonb language plpgsql security definer set search_path=public as $$
declare
  r record;
  pass int;
  pending text[];
  failures text[];
  cleaned int:=0;
  removed bigint:=0;
  n bigint;
begin
  -- Ownership columns: the row belongs to the deleted student.
  -- FK columns to auth.users that are NOT ownership are handled
  -- separately below (null, preserving other students' rows).
  for pass in 1..4 loop
    failures:='{}';
    for r in
      select c.table_name,c.column_name,c.data_type,
             (c.column_name in ('user_id','inviter_id','invitee_id',
                'reporter_id','actor_id','requester_id','addressee_id',
                'blocker_id','blocked_id','reported_id','user_low',
                'user_high','owner')) as owned,
             (c.is_nullable='YES') as nullable
      from information_schema.columns c
      join information_schema.tables t
        on t.table_schema=c.table_schema and t.table_name=c.table_name
       and t.table_type='BASE TABLE'
      where c.table_schema='public'
        and c.table_name not in ('ed_moderation_log','ed_banned_emails',
                                 'ed_support_admins')
        and c.data_type in ('uuid','text')
        and (
          c.column_name in ('user_id','inviter_id','invitee_id',
            'reporter_id','actor_id','requester_id','addressee_id',
            'blocker_id','blocked_id','reported_id','user_low',
            'user_high','owner')
          or exists(
            select 1 from pg_constraint fk
            join pg_class rel on rel.oid=fk.conrelid
            join pg_namespace ns on ns.oid=rel.relnamespace
            join pg_attribute att
              on att.attrelid=rel.oid and att.attnum=any(fk.conkey)
            where fk.contype='f' and ns.nspname='public'
              and rel.relname=c.table_name and att.attname=c.column_name
              and fk.confrelid='auth.users'::regclass)
        )
      order by c.table_name,c.column_name
    loop
      begin
        if r.owned or not r.nullable then
          if r.data_type='uuid' then
            execute format('delete from public.%I where %I=$1',
                           r.table_name,r.column_name) using p_user;
          else
            execute format('delete from public.%I where %I=$1',
                           r.table_name,r.column_name) using p_user::text;
          end if;
        else
          if r.data_type='uuid' then
            execute format('update public.%I set %I=null where %I=$1',
                           r.table_name,r.column_name,r.column_name)
              using p_user;
          else
            execute format('update public.%I set %I=null where %I=$1',
                           r.table_name,r.column_name,r.column_name)
              using p_user::text;
          end if;
        end if;
        get diagnostics n=row_count;
        removed:=removed+n;
        if pass=1 then cleaned:=cleaned+1; end if;
      exception when others then
        failures:=failures||(r.table_name||'.'||r.column_name||': '||sqlerrm);
      end;
    end loop;
    -- profiles variant keyed by id uuid (only if that column really
    -- exists; live profiles is keyed by user_id and has NO id).
    if exists(select 1 from information_schema.columns
              where table_schema='public' and table_name='profiles'
                and column_name='id' and data_type='uuid') then
      begin
        delete from public.profiles where id=p_user;
        get diagnostics n=row_count; removed:=removed+n;
      exception when others then
        failures:=failures||('profiles.id: '||sqlerrm);
      end;
    end if;
    exit when coalesce(array_length(failures,1),0)=0;
    pending:=failures;
  end loop;
  if coalesce(array_length(failures,1),0)>0 then
    raise exception 'delete_user_data_blocked: %',
      array_to_string(pending,'; ');
  end if;
  delete from public.ed_user_bans where user_id=p_user;
  return jsonb_build_object('ok',true,'tables_cleaned',cleaned,
                            'rows_removed',removed);
end $$;
revoke all on function public.ed_admin_delete_user_data(uuid)
  from public,anon,authenticated;
grant execute on function public.ed_admin_delete_user_data(uuid)
  to service_role;
notify pgrst,'reload schema';
