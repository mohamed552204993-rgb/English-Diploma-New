-- Queue of English clips generated for the first time and stored in
-- tts-audio. The tts function inserts one row per newly stored clip;
-- the audio-extra GitHub workflow reads ed_audio_new_list() and packs
-- those clips into the "audio-extra" Release so they reach the app.
create table if not exists public.ed_audio_new (
  key text primary key,
  text text not null,
  voice text not null,
  slow boolean not null default false,
  created_at timestamptz not null default now()
);
alter table public.ed_audio_new enable row level security;
revoke all on public.ed_audio_new from anon, authenticated;
grant select, insert, update, delete on public.ed_audio_new to service_role;
create index if not exists ed_audio_new_created_idx on public.ed_audio_new(created_at);

create or replace function public.ed_audio_new_list()
returns table(key text, text text, voice text, slow boolean, created_at timestamptz)
language sql stable security definer set search_path = public as $$
  select k.key, k.text, k.voice, k.slow, k.created_at
  from public.ed_audio_new k
  order by k.created_at asc
  limit 20000;
$$;
revoke all on function public.ed_audio_new_list() from public;
grant execute on function public.ed_audio_new_list() to anon, authenticated, service_role;

notify pgrst, 'reload schema';
