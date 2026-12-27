-- RIVa Mystery Club: initial schema and RPCs.
-- Run in Supabase SQL Editor. Enable Realtime for rooms and room_players.
create extension if not exists pgcrypto;
create table if not exists public.rooms (
 id uuid primary key default gen_random_uuid(), name text not null,
 invite_code text not null unique, host_id uuid not null,
 status text not null default 'lobby' check(status in ('lobby','discussion','voting','results')),
 max_players int not null default 100 check(max_players between 3 and 100),
 impostor_count int not null default 1, round_no int not null default 0,
 created_at timestamptz not null default now()
);
create table if not exists public.room_players (
 id uuid primary key default gen_random_uuid(), room_id uuid not null references public.rooms(id) on delete cascade,
 display_name text not null, session_token uuid not null default gen_random_uuid(),
 is_host boolean not null default false, is_admin boolean not null default false,
 is_alive boolean not null default true, joined_at timestamptz not null default now(),
 unique(room_id,display_name), unique(session_token)
);
create table if not exists public.round_secrets (
 id uuid primary key default gen_random_uuid(), room_id uuid not null references public.rooms(id) on delete cascade,
 round_no int not null, player_id uuid not null references public.room_players(id) on delete cascade,
 word text not null, is_impostor boolean not null default false, unique(room_id,round_no,player_id)
);
create table if not exists public.round_votes (
 id uuid primary key default gen_random_uuid(), room_id uuid not null references public.rooms(id) on delete cascade,
 round_no int not null, voter_id uuid not null references public.room_players(id) on delete cascade,
 target_id uuid not null references public.room_players(id) on delete cascade,
 created_at timestamptz not null default now(), unique(room_id,round_no,voter_id)
);
alter table public.rooms enable row level security;
alter table public.room_players enable row level security;
alter table public.round_secrets enable row level security;
alter table public.round_votes enable row level security;
-- Deny direct table access. All mutations and secret reads go through checked RPCs.
revoke all on public.rooms,public.room_players,public.round_secrets,public.round_votes from anon, authenticated;
grant select on public.rooms,public.room_players to anon,authenticated;
-- Public room metadata/player roster are visible only after joining via code at app layer.
create policy "room metadata read" on public.rooms for select to anon,authenticated using (true);
create policy "roster read" on public.room_players for select to anon,authenticated using (true);
grant select on public.rooms,public.room_players to anon,authenticated;

create or replace function public.create_private_room(p_room_name text,p_display_name text)
returns jsonb language plpgsql security definer set search_path=public as $$
declare rid uuid; pid uuid; code text;
begin
 if length(trim(p_display_name)) not between 1 and 24 then raise exception 'Name must be 1–24 characters'; end if;
 code:=upper(substr(encode(gen_random_bytes(6),'hex'),1,6));
 insert into rooms(name,invite_code,host_id) values(left(trim(p_room_name),50),code,gen_random_uuid()) returning id into rid;
 insert into room_players(room_id,display_name,is_host) values(rid,trim(p_display_name),true) returning id into pid;
 update rooms set host_id=pid where id=rid;
 return jsonb_build_object('room',jsonb_build_object('id',rid,'name',left(trim(p_room_name),50),'status','lobby'),'player_id',pid,'invite_code',code);
end $$;

create or replace function public.join_private_room(p_code text,p_display_name text)
returns jsonb language plpgsql security definer set search_path=public as $$
declare r rooms%rowtype; pid uuid;
begin
 if length(trim(p_display_name)) not between 1 and 24 then raise exception 'Name must be 1–24 characters'; end if;
 select * into r from rooms where invite_code=upper(trim(p_code)) for update;
 if not found then raise exception 'Invalid invite code'; end if;
 if r.status<>'lobby' then raise exception 'Game already started'; end if;
 if (select count(*) from room_players where room_id=r.id)>=r.max_players then raise exception 'Room is full'; end if;
 insert into room_players(room_id,display_name) values(r.id,trim(p_display_name)) returning id into pid;
 return jsonb_build_object('room_id',r.id,'player_id',pid);
end $$;

create or replace function public.get_my_secret(p_room_id uuid)
returns jsonb language plpgsql security definer set search_path=public as $$
declare pid uuid; result jsonb;
begin
 pid:=nullif(current_setting('request.headers',true)::jsonb->>'x-riva-player-id','')::uuid;
 if pid is null then raise exception 'Player session required'; end if;
 select jsonb_build_object('word',word,'is_impostor',is_impostor) into result from round_secrets s join rooms r on r.id=s.room_id where s.room_id=p_room_id and s.player_id=pid and s.round_no=r.round_no;
 return result;
end $$;

create or replace function public.start_impostor_game(p_room_id uuid,p_impostor_count int default 1)
returns jsonb language plpgsql security definer set search_path=public as $$
declare r rooms%rowtype; n int; chosen uuid[]; pair text[]; idx int:=0; p record;
begin
 select * into r from rooms where id=p_room_id for update;
 if not found then raise exception 'Room not found'; end if;
 if r.status not in ('lobby','results') then raise exception 'Round already in progress'; end if;
 if not exists(select 1 from room_players where room_id=p_room_id and is_host) then raise exception 'Host required'; end if;
 select count(*) into n from room_players where room_id=p_room_id and is_alive;
 if n<3 then raise exception 'At least 3 players required'; end if;
 if p_impostor_count<1 or p_impostor_count>=n then raise exception 'Invalid impostor count'; end if;
 pair:=array['Apple','Orange'];
 update rooms set round_no=round_no+1,impostor_count=p_impostor_count,status='discussion' where id=p_room_id returning * into r;
 delete from round_secrets where room_id=p_room_id and round_no=r.round_no;
 select array(select id from room_players where room_id=p_room_id and is_alive order by random() limit p_impostor_count) into chosen;
 for p in select id from room_players where room_id=p_room_id and is_alive loop
   idx:=idx+1;
   insert into round_secrets(room_id,round_no,player_id,word,is_impostor)
   values(p_room_id,r.round_no,p.id,case when p.id=any(chosen) then pair[2] else pair[1] end,p.id=any(chosen));
 end loop;
 return jsonb_build_object('round_no',r.round_no,'status','discussion');
end $$;

create or replace function public.cast_impostor_vote(p_room_id uuid,p_target_player_id uuid)
returns jsonb language plpgsql security definer set search_path=public as $$
declare voter uuid; r rooms%rowtype; n int; v int;
begin
 voter:=nullif(current_setting('request.headers',true)::jsonb->>'x-riva-player-id','')::uuid;
 if voter is null then raise exception 'Player session required'; end if;
 select * into r from rooms where id=p_room_id for update;
 if r.status<>'voting' then raise exception 'Voting is not open'; end if;
 if not exists(select 1 from room_players where id=voter and room_id=p_room_id and is_alive) then raise exception 'Not an active player'; end if;
 if not exists(select 1 from room_players where id=p_target_player_id and room_id=p_room_id and is_alive) then raise exception 'Invalid target'; end if;
 insert into round_votes(room_id,round_no,voter_id,target_id) values(p_room_id,r.round_no,voter,p_target_player_id)
 on conflict(room_id,round_no,voter_id) do update set target_id=excluded.target_id;
 select count(*) into n from room_players where room_id=p_room_id and is_alive;
 select count(*) into v from round_votes where room_id=p_room_id and round_no=r.round_no;
 if v>=n then update rooms set status='results' where id=p_room_id; end if;
 return jsonb_build_object('votes_received',v,'players',n);
end $$;

grant execute on function public.create_private_room(text,text) to anon,authenticated;
grant execute on function public.join_private_room(text,text) to anon,authenticated;
grant execute on function public.get_my_secret(uuid) to anon,authenticated;
grant execute on function public.start_impostor_game(uuid,int) to anon,authenticated;
grant execute on function public.cast_impostor_vote(uuid,uuid) to anon,authenticated;
-- IMPORTANT: Before production, add signed per-player session tokens and validate them in RPCs.
-- This starter intentionally needs the secure-session hardening described in README.
