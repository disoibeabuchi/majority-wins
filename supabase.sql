-- Majority Wins MVP schema. Run this in Supabase SQL Editor.
create extension if not exists pgcrypto;

create table if not exists public.rooms (
  room_code text primary key,
  status text not null default 'lobby' check (status in ('lobby','playing','finished')),
  game_state jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
create table if not exists public.room_hosts (
  room_code text primary key references public.rooms(room_code) on delete cascade,
  host_token text not null
);
create table if not exists public.players (
  id uuid primary key,
  room_code text not null references public.rooms(room_code) on delete cascade,
  name text not null,
  avatar text not null default '🎮',
  score integer not null default 0,
  created_at timestamptz not null default now()
);
create table if not exists public.round_votes (
  room_code text not null references public.rooms(room_code) on delete cascade,
  player_id uuid not null references public.players(id) on delete cascade,
  round_index integer not null,
  vote text not null check (vote in ('A','B')),
  prediction text not null check (prediction in ('A','B')),
  primary key(room_code, player_id, round_index)
);

alter table public.rooms enable row level security;
alter table public.players enable row level security;
alter table public.room_hosts enable row level security;
alter table public.round_votes enable row level security;

drop policy if exists "rooms visible to guests" on public.rooms;
create policy "rooms visible to guests" on public.rooms for select to anon, authenticated using (true);
drop policy if exists "players visible to guests" on public.players;
create policy "players visible to guests" on public.players for select to anon, authenticated using (true);
-- Mutations are performed by security-definer RPCs, not direct client writes.

create or replace function public.mw_create_room(p_name text, p_avatar text, p_player_id uuid)
returns jsonb language plpgsql security definer set search_path=public as $$
declare v_code text; v_token text; v_room jsonb;
begin
  loop
    v_code := upper(substr(encode(gen_random_bytes(4),'hex'),1,6));
    exit when not exists(select 1 from rooms where room_code=v_code);
  end loop;
  v_token := encode(gen_random_bytes(24),'hex');
  insert into rooms(room_code,status,game_state) values(v_code,'lobby','{}'::jsonb);
  insert into room_hosts(room_code,host_token) values(v_code,v_token);
  insert into players(id,room_code,name,avatar) values(p_player_id,v_code,left(trim(p_name),18),p_avatar);
  select to_jsonb(r) into v_room from rooms r where room_code=v_code;
  return jsonb_build_object('room',v_room,'host_token',v_token);
end $$;

create or replace function public.mw_join_room(p_code text,p_name text,p_avatar text,p_player_id uuid)
returns jsonb language plpgsql security definer set search_path=public as $$
declare v_room rooms%rowtype;
begin
  select * into v_room from rooms where room_code=upper(trim(p_code));
  if not found then raise exception 'Room code not found'; end if;
  if v_room.status <> 'lobby' then raise exception 'This game has already started'; end if;
  if (select count(*) from players where room_code=v_room.room_code) >= 20 then raise exception 'Room is full (20 players max)'; end if;
  insert into players(id,room_code,name,avatar) values(p_player_id,v_room.room_code,left(trim(p_name),18),p_avatar);
  return to_jsonb(v_room);
end $$;

create or replace function public.mw_host_update(p_code text,p_token text,p_state jsonb,p_status text)
returns jsonb language plpgsql security definer set search_path=public as $$
declare v_room rooms%rowtype;
begin
  if not exists(select 1 from room_hosts where room_code=upper(trim(p_code)) and host_token=p_token) then raise exception 'Host authorization failed'; end if;
  if p_status not in ('lobby','playing','finished') then raise exception 'Invalid room status'; end if;
  if p_status='playing' and p_state->>'index'='0' and p_state->>'stage'='vote' and (select status from rooms where room_code=upper(trim(p_code)))='finished' then
    update players set score=0 where room_code=upper(trim(p_code));
  end if;
  update rooms set game_state=p_state,status=p_status where room_code=upper(trim(p_code)) returning * into v_room;
  if not found then raise exception 'Room not found'; end if;
  return to_jsonb(v_room);
end $$;

create or replace function public.mw_submit_vote(p_code text,p_player_id uuid,p_round integer,p_vote text,p_prediction text)
returns boolean language plpgsql security definer set search_path=public as $$
declare v_room rooms%rowtype;
begin
  select * into v_room from rooms where room_code=upper(trim(p_code));
  if not found or v_room.status <> 'playing' then raise exception 'Game is not active'; end if;
  if (v_room.game_state->>'index')::integer <> p_round then raise exception 'Round mismatch'; end if;
  if v_room.game_state->>'stage' <> 'vote' then raise exception 'Voting is closed'; end if;
  if p_vote not in ('A','B') or p_prediction not in ('A','B') then raise exception 'Invalid choice'; end if;
  if not exists(select 1 from players where id=p_player_id and room_code=v_room.room_code) then raise exception 'Player not found in room'; end if;
  insert into round_votes(room_code,player_id,round_index,vote,prediction)
  values(v_room.room_code,p_player_id,p_round,p_vote,p_prediction)
  on conflict(room_code,player_id,round_index) do update set vote=excluded.vote,prediction=excluded.prediction;
  return true;
end $$;

create or replace function public.mw_reveal_round(p_code text,p_token text,p_round integer)
returns jsonb language plpgsql security definer set search_path=public as $$
declare v_room rooms%rowtype; v_a integer; v_b integer; v_majority text; v_scores jsonb; v_submitted integer;
begin
  if not exists(select 1 from room_hosts where room_code=upper(trim(p_code)) and host_token=p_token) then raise exception 'Host authorization failed'; end if;
  select * into v_room from rooms where room_code=upper(trim(p_code));
  if not found or v_room.status <> 'playing' then raise exception 'Game is not active'; end if;
  if (v_room.game_state->>'index')::integer <> p_round then raise exception 'Round mismatch'; end if;
  if v_room.game_state->>'stage' <> 'vote' then raise exception 'Round has already been revealed'; end if;
  select count(*) filter(where vote='A'),count(*) filter(where vote='B'),count(*) into v_a,v_b,v_submitted
  from round_votes where room_code=v_room.room_code and round_index=p_round;
  v_majority := case when v_a>v_b then 'A' when v_b>v_a then 'B' else 'TIE' end;
  update players p set score=p.score+
    (case when v_majority='TIE' then 1 else case when rv.vote=v_majority then 2 else 0 end end)+
    (case when v_majority='TIE' then 1 else case when rv.prediction=v_majority then 1 else 0 end end)
  from round_votes rv where rv.room_code=v_room.room_code and rv.round_index=p_round and rv.player_id=p.id;
  select coalesce(jsonb_object_agg(id::text,score),'{}'::jsonb) into v_scores from players where room_code=v_room.room_code;
  return jsonb_build_object('results',jsonb_build_object('A',v_a,'B',v_b,'submitted',v_submitted),'majority',v_majority,'scores',v_scores);
end $$;

-- Realtime publication for room state and player list.
do $$ begin
  alter publication supabase_realtime add table public.rooms;
exception when duplicate_object then null; end $$;
do $$ begin
  alter publication supabase_realtime add table public.players;
exception when duplicate_object then null; end $$;

-- Allow guest clients to read public lobby/game state only. RPCs are the write path.
grant select on public.rooms,public.players to anon, authenticated;
grant execute on function public.mw_create_room(text,text,uuid) to anon, authenticated;
grant execute on function public.mw_join_room(text,text,text,uuid) to anon, authenticated;
grant execute on function public.mw_host_update(text,text,jsonb,text) to anon, authenticated;
grant execute on function public.mw_submit_vote(text,uuid,integer,text,text) to anon, authenticated;
grant execute on function public.mw_reveal_round(text,text,integer) to anon, authenticated;
