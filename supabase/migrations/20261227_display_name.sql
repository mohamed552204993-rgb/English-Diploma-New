-- Display name (Mohammed 2026-12-27): first set free, later changes cost
-- 50 gems and only after 1 month from the last change. Server-enforced.
create table if not exists public.ed_profiles(
  user_id uuid primary key references auth.users(id) on delete cascade,
  display_name text not null,
  name_changes int not null default 0,
  name_changed_at timestamptz,
  updated_at timestamptz not null default now());
alter table public.ed_profiles enable row level security;
revoke all on public.ed_profiles from anon,authenticated;
-- wallet must exist for gem deduction (same shape as energy migration)
create table if not exists public.ed_wallet(
  user_id uuid primary key references auth.users(id) on delete cascade,
  energy int not null default 100 check(energy between 0 and 100),
  gems int not null default 0 check(gems>=0),
  answer_streak int not null default 0 check(answer_streak>=0),
  energy_updated_at timestamptz not null default now(),
  updated_at timestamptz not null default now());

create or replace function public.ed_current_display_name(p_uid uuid)
returns text language sql stable security definer set search_path=public as $$
  select coalesce(
    (select display_name from public.ed_profiles where user_id=p_uid),
    nullif(trim((select raw_user_meta_data->>'full_name' from auth.users where id=p_uid)),''),
    nullif(trim((select raw_user_meta_data->>'name' from auth.users where id=p_uid)),''),
    'طالب');
$$;

create or replace function public.ed_profile_name_status()
returns jsonb language plpgsql stable security definer set search_path=public as $$
declare uid uuid:=auth.uid(); p public.ed_profiles; g int;
begin
  if uid is null then return jsonb_build_object('ok',false,'error','login_required'); end if;
  select * into p from public.ed_profiles where user_id=uid;
  select gems into g from public.ed_wallet where user_id=uid;
  return jsonb_build_object('ok',true,
    'display_name',public.ed_current_display_name(uid),
    'changes',coalesce(p.name_changes,0),
    'free',coalesce(p.name_changes,0)=0,
    'cost',case when coalesce(p.name_changes,0)=0 then 0 else 50 end,
    'gems',coalesce(g,0),
    'next_at',case when p.name_changed_at is null then null
      else p.name_changed_at+interval '30 days' end,
    'can_change',coalesce(p.name_changes,0)=0
      or p.name_changed_at is null
      or now()>=p.name_changed_at+interval '30 days');
end $$;

create or replace function public.ed_set_display_name(p_name text)
returns jsonb language plpgsql security definer set search_path=public as $$
declare uid uuid:=auth.uid(); nm text; p public.ed_profiles; w public.ed_wallet;
  cost int:=0; nxt timestamptz;
begin
  if uid is null then return jsonb_build_object('ok',false,'error','login_required'); end if;
  nm:=trim(regexp_replace(coalesce(p_name,''),'\s+',' ','g'));
  if char_length(nm)<2 or char_length(nm)>40
     or nm ~ '[<>@]' or nm ~* '(https?://|www\.)' then
    return jsonb_build_object('ok',false,'error','invalid_name'); end if;
  select * into p from public.ed_profiles where user_id=uid for update;
  if found and p.display_name=nm then
    return jsonb_build_object('ok',false,'error','same_name','display_name',nm); end if;
  if found and coalesce(p.name_changes,0)>0 then
    nxt:=p.name_changed_at+interval '30 days';
    if p.name_changed_at is not null and now()<nxt then
      return jsonb_build_object('ok',false,'error','cooldown','next_at',nxt); end if;
    cost:=50;
    insert into public.ed_wallet(user_id) values(uid) on conflict(user_id) do nothing;
    select * into w from public.ed_wallet where user_id=uid for update;
    if coalesce(w.gems,0)<cost then
      return jsonb_build_object('ok',false,'error','insufficient_gems',
        'gems',coalesce(w.gems,0),'cost',cost); end if;
    update public.ed_wallet set gems=gems-cost,updated_at=now() where user_id=uid;
    begin
      insert into public.ed_wallet_events(user_id,event_key,kind,gems_delta,meta)
      values(uid,'name-change:'||extract(epoch from now())::bigint||':'||uid,
        'display_name',-cost,jsonb_build_object('name',nm));
    exception when others then null; end;
  end if;
  insert into public.ed_profiles(user_id,display_name,name_changes,name_changed_at,updated_at)
  values(uid,nm,1,now(),now())
  on conflict(user_id) do update set display_name=excluded.display_name,
    name_changes=public.ed_profiles.name_changes+1,
    name_changed_at=now(),updated_at=now();
  -- propagate everywhere the name is shown
  update auth.users set raw_user_meta_data=
    coalesce(raw_user_meta_data,'{}'::jsonb)
    ||jsonb_build_object('full_name',nm,'name',nm,'display_name',nm)
    where id=uid;
  begin update public.ed_voice_posts set display_name=nm where user_id=uid;
  exception when others then null; end;
  begin update public.ed_voice_replies set display_name=nm where user_id=uid;
  exception when others then null; end;
  begin update public.ed_voice_notifications set actor_name=nm where actor_id=uid;
  exception when others then null; end;
  -- leaderboard / legacy profile tables, only if the columns exist
  declare t text; c text;
  begin
    foreach t in array array['ed_xp_totals','profiles','ed_league_members'] loop
      foreach c in array array['display_name','full_name','name'] loop
        if exists(select 1 from information_schema.columns
          where table_schema='public' and table_name=t and column_name=c)
           and exists(select 1 from information_schema.columns
          where table_schema='public' and table_name=t
            and column_name in('user_id','id')) then
          begin
            execute format('update public.%I set %I=$1 where %I=$2',t,c,
              case when exists(select 1 from information_schema.columns
                where table_schema='public' and table_name=t and column_name='user_id')
                then 'user_id' else 'id' end) using nm,uid;
          exception when others then null; end;
        end if;
      end loop;
    end loop;
  end;
  select gems into w.gems from public.ed_wallet where user_id=uid;
  return jsonb_build_object('ok',true,'display_name',nm,'cost',cost,
    'gems',coalesce(w.gems,0),'next_at',now()+interval '30 days');
end $$;

-- community name source now prefers the chosen display name
create or replace function public.ed_voice_display_name() returns text
language sql stable security definer set search_path=public as $$
  select left(public.ed_current_display_name(auth.uid()),60);
$$;

revoke all on function public.ed_current_display_name(uuid) from public,anon,authenticated;
revoke all on function public.ed_profile_name_status() from public,anon;
revoke all on function public.ed_set_display_name(text) from public,anon;
grant execute on function public.ed_profile_name_status() to authenticated;
grant execute on function public.ed_set_display_name(text) to authenticated;
notify pgrst,'reload schema';
