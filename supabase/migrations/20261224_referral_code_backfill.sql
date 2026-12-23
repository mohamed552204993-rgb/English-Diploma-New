-- Referral-code backfill. Live profiles pre-existed this system, so rows
-- can have referral_code NULL/empty; the old ed_ensure_profile returned
-- such rows unchanged and the invites page showed a blank code / ?ref=.
-- Safe to re-run. Does not touch progress, lessons, or auth data.
create extension if not exists pgcrypto;

create or replace function public.ed_ensure_profile(p_user uuid)
returns public.profiles language plpgsql security definer set search_path=public as $$
declare r public.profiles; code text; nm text;
begin
 select * into r from public.profiles where user_id=p_user;
 if found then
   -- Backfill a missing code on a pre-existing row instead of returning it blank.
   if r.referral_code is null or btrim(r.referral_code)='' then
     loop
       code:='ED'||upper(substr(replace(gen_random_uuid()::text,'-',''),1,8));
       begin
         update public.profiles set referral_code=code
          where user_id=p_user
            and (referral_code is null or btrim(referral_code)='')
          returning * into r;
         exit;
       exception when unique_violation then
         select * into r from public.profiles where user_id=p_user;
         if r.referral_code is not null and btrim(r.referral_code)<>'' then exit; end if;
       end;
     end loop;
   end if;
   insert into public.subscriptions(user_id) values(p_user) on conflict(user_id) do nothing;
   return r;
 end if;
 select coalesce(raw_user_meta_data->>'full_name',split_part(email,'@',1)) into nm
   from auth.users where id=p_user;
 loop
   code:='ED'||upper(substr(replace(gen_random_uuid()::text,'-',''),1,8));
   begin
     insert into public.profiles(user_id,display_name,referral_code)
     values(p_user,nm,code) returning * into r; exit;
   exception when unique_violation then
     select * into r from public.profiles where user_id=p_user;
     if found then exit; end if;
   end;
 end loop;
 insert into public.subscriptions(user_id) values(p_user) on conflict(user_id) do nothing;
 return r;
end $$;

-- Backfill every existing account (codes + free subscription rows only).
do $$ declare u record; begin
 for u in select id from auth.users loop perform public.ed_ensure_profile(u.id); end loop;
end $$;

grant execute on function public.ed_ensure_profile(uuid) to service_role;
notify pgrst, 'reload schema';
