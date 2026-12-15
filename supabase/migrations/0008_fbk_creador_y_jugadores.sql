-- Arzea FBK 0008: creador del equipo, entrenadores elegidos por el creador y alta de jugadores.
-- Ejecutar despues de 0007. Se puede ejecutar mas de una vez sin problema.

alter table public.memberships add column if not exists is_owner boolean not null default false;

-- El creador es el "Entrenador" que venia por defecto (o, si no existe, el entrenador mas antiguo)
do $$
declare tid uuid; uid uuid;
begin
  select id into tid from public.teams where name = 'Fondo de bikini' limit 1;
  if tid is null then return; end if;
  if exists (select 1 from public.memberships where team_id = tid and is_owner) then return; end if;
  select m.user_id into uid from public.memberships m join public.profiles p on p.id = m.user_id
   where m.team_id = tid and p.display_name = 'Entrenador' limit 1;
  if uid is null then
    select m.user_id into uid from public.memberships m
     where m.team_id = tid and m.role = 'coach' order by m.decided_at nulls last limit 1;
  end if;
  if uid is not null then
    update public.memberships set is_owner = true, role = 'coach' where team_id = tid and user_id = uid;
  end if;
end $$;

-- Jugador nuevo: Nano (libero)
do $$
declare tid uuid; gid uuid;
begin
  select id into tid from public.teams where name = 'Fondo de bikini' limit 1;
  if tid is null then return; end if;
  if not exists (select 1 from public.profiles p join public.memberships m on m.user_id = p.id
                 where m.team_id = tid and lower(p.display_name) = 'nano') then
    gid := gen_random_uuid();
    insert into public.profiles (id, display_name, is_ghost) values (gid, 'Nano', true);
    insert into public.memberships (team_id, user_id, role, status, position, decided_at)
    values (tid, gid, 'player', 'active', 'libero', now());
  end if;
end $$;

-- Lista de jugadores libres: el creador se muestra como "owner"
create or replace function public.fbk_roster_free() returns table (id uuid, name text, position_label text, role text)
language sql stable security definer set search_path = public as $$
  select p.id, p.display_name, pos.label, case when m.is_owner then 'owner' else m.role end
  from public.profiles p
  join public.memberships m on m.user_id = p.id and m.status = 'active'
  left join public.positions pos on pos.key = m.position
  where p.is_ghost
  order by (m.role = 'coach'), p.display_name
$$;

-- Solo el creador nombra (o quita) entrenadores; el creador siempre es entrenador
create or replace function public.fbk_set_coach(p_user uuid, p_coach boolean) returns jsonb
language plpgsql security definer set search_path = public as $$
declare tid uuid;
begin
  select team_id into tid from public.memberships where user_id = auth.uid() and is_owner and status = 'active' limit 1;
  if not found then return jsonb_build_object('ok', false, 'error', 'Solo el creador del equipo puede nombrar entrenadores'); end if;
  if not exists (select 1 from public.memberships where team_id = tid and user_id = p_user and status = 'active') then
    return jsonb_build_object('ok', false, 'error', 'Jugador no encontrado');
  end if;
  if exists (select 1 from public.memberships where team_id = tid and user_id = p_user and is_owner) then
    return jsonb_build_object('ok', false, 'error', 'El creador siempre es entrenador');
  end if;
  update public.memberships set role = case when p_coach then 'coach' else 'player' end
   where team_id = tid and user_id = p_user;
  return jsonb_build_object('ok', true);
end $$;

-- Anadir un jugador nuevo a la lista (queda libre para que alguien lo elija al registrarse)
create or replace function public.fbk_add_player(p_name text, p_position text default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare tid uuid; n text := trim(coalesce(p_name, '')); pos text := nullif(trim(coalesce(p_position, '')), ''); gid uuid := gen_random_uuid();
begin
  select team_id into tid from public.memberships where user_id = auth.uid() and status = 'active' and role = 'coach' limit 1;
  if not found then return jsonb_build_object('ok', false, 'error', 'Solo un entrenador puede agregar jugadores'); end if;
  if char_length(n) < 2 or char_length(n) > 40 then
    return jsonb_build_object('ok', false, 'error', 'El nombre debe tener entre 2 y 40 caracteres');
  end if;
  if pos is not null and not exists (select 1 from public.positions where key = pos) then
    return jsonb_build_object('ok', false, 'error', 'Posicion no valida');
  end if;
  if exists (select 1 from public.profiles p join public.memberships m on m.user_id = p.id
             where m.team_id = tid and lower(p.display_name) = lower(n)) then
    return jsonb_build_object('ok', false, 'error', 'Ya hay alguien con ese nombre');
  end if;
  insert into public.profiles (id, display_name, is_ghost) values (gid, n, true);
  insert into public.memberships (team_id, user_id, role, status, position, decided_at)
  values (tid, gid, 'player', 'active', pos, now());
  return jsonb_build_object('ok', true);
end $$;

-- Desvincular: el creador no se puede desvincular
create or replace function public.fbk_unlink(p_user uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare tid uuid; nm text; gid uuid := gen_random_uuid();
begin
  select m.team_id into tid from public.memberships m where m.user_id = p_user and m.status = 'active' limit 1;
  if not found then return jsonb_build_object('ok', false, 'error', 'Jugador no encontrado'); end if;
  if not public.is_team_coach(tid) then return jsonb_build_object('ok', false, 'error', 'Solo el entrenador puede hacerlo'); end if;
  if p_user = auth.uid() then return jsonb_build_object('ok', false, 'error', 'No puedes desvincularte a ti mismo'); end if;
  if exists (select 1 from public.memberships where team_id = tid and user_id = p_user and is_owner) then
    return jsonb_build_object('ok', false, 'error', 'No se puede desvincular al creador del equipo');
  end if;
  if exists (select 1 from public.profiles where id = p_user and is_ghost) then
    return jsonb_build_object('ok', false, 'error', 'Ese jugador aun no ha entrado en la web');
  end if;
  select display_name into nm from public.profiles where id = p_user;
  insert into public.profiles (id, display_name, is_ghost) values (gid, nm, true);
  update public.memberships set user_id = gid where user_id = p_user;
  delete from public.round_votes where voter_id = p_user;
  update public.round_votes set target_id = gid where target_id = p_user;
  update public.round_participants set user_id = gid where user_id = p_user;
  return jsonb_build_object('ok', true);
end $$;

revoke execute on function public.fbk_set_coach(uuid, boolean), public.fbk_add_player(text, text) from public, anon;
grant execute on function public.fbk_set_coach(uuid, boolean), public.fbk_add_player(text, text) to authenticated;
