-- Arzea 0003: roles del equipo, borrar equipo, salir del equipo y ajustes de ejes.
-- Ejecutar despues de 0001 y 0002.

-- 1) Configuracion de ejes y nombres de plantilla
update public.axis_templates set name = 'Resto de posiciones' where key = 'campo';
update public.axis_templates set name = 'Líbero' where key = 'libero';
delete from public.axes where template_key = 'libero' and key = 'reaccion';

-- 2) Quien creo el equipo tambien puede gestionarlo, aunque sea jugador
create or replace function public.is_team_coach(t uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.memberships m
    where m.team_id = t and m.user_id = auth.uid() and m.status = 'active'
      and (m.role = 'coach'
           or exists (select 1 from public.teams x where x.id = t and x.created_by = auth.uid()))
  )
$$;

create or replace function public.shares_team_with(u uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (
    select 1
    from public.memberships a
    join public.memberships b on b.team_id = a.team_id
    where a.user_id = auth.uid() and a.status = 'active'
      and b.user_id = u
      and (b.status = 'active' or a.role = 'coach'
           or exists (select 1 from public.teams x where x.id = a.team_id and x.created_by = auth.uid()))
  )
$$;

-- 3) Crear equipo: elegir rol, y no repetir el nombre
drop function if exists public.create_team(text);
create or replace function public.create_team(p_name text, p_role text default 'coach', p_position text default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  tid uuid;
  n text := trim(coalesce(p_name, ''));
  r text := case when p_role = 'player' then 'player' else 'coach' end;
  pos text := nullif(trim(coalesce(p_position, '')), '');
begin
  if auth.uid() is null then return jsonb_build_object('ok', false, 'error', 'Inicia sesion'); end if;
  if char_length(n) < 2 or char_length(n) > 60 then
    return jsonb_build_object('ok', false, 'error', 'El nombre debe tener entre 2 y 60 caracteres');
  end if;
  if exists (select 1 from public.teams where created_by = auth.uid() and lower(name) = lower(n)) then
    return jsonb_build_object('ok', false, 'error', 'Ya tienes un equipo con ese nombre');
  end if;
  if (select count(*) from public.teams where created_by = auth.uid()) >= 5 then
    return jsonb_build_object('ok', false, 'error', 'Has llegado al maximo de 5 equipos');
  end if;
  if pos is not null and not exists (select 1 from public.positions where key = pos) then
    return jsonb_build_object('ok', false, 'error', 'Posicion no valida');
  end if;
  insert into public.teams (name, code, created_by) values (n, public.gen_team_code(), auth.uid()) returning id into tid;
  insert into public.memberships (team_id, user_id, role, status, position, decided_at)
  values (tid, auth.uid(), r, 'active', case when r = 'player' then pos else null end, now());
  return jsonb_build_object('ok', true, 'team_id', tid);
end $$;

-- 4) Nombrar o quitar entrenadores (solo quien creo el equipo)
create or replace function public.set_member_role(p_team uuid, p_user uuid, p_role text) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  if not exists (select 1 from public.teams where id = p_team and created_by = auth.uid()) then
    return jsonb_build_object('ok', false, 'error', 'Solo quien creo el equipo puede cambiar los roles');
  end if;
  if p_role not in ('coach', 'player') then return jsonb_build_object('ok', false, 'error', 'Rol no valido'); end if;
  update public.memberships set role = p_role
   where team_id = p_team and user_id = p_user and status = 'active';
  if not found then return jsonb_build_object('ok', false, 'error', 'Jugador no encontrado'); end if;
  return jsonb_build_object('ok', true);
end $$;

-- 5) Borrar el equipo (solo quien lo creo; si no hay creador, cualquier entrenador)
create or replace function public.delete_team(p_team uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  if not exists (
    select 1 from public.teams
    where id = p_team and (created_by = auth.uid() or (created_by is null and public.is_team_coach(p_team)))
  ) then
    return jsonb_build_object('ok', false, 'error', 'Solo quien creo el equipo puede borrarlo');
  end if;
  delete from public.teams where id = p_team;
  return jsonb_build_object('ok', true);
end $$;

-- 6) Salir del equipo (quien lo creo no puede: tiene que borrarlo)
create or replace function public.leave_team(p_team uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then return jsonb_build_object('ok', false, 'error', 'Inicia sesion'); end if;
  if exists (select 1 from public.teams where id = p_team and created_by = auth.uid()) then
    return jsonb_build_object('ok', false, 'error', 'Creaste este equipo: no puedes salir, pero puedes borrarlo desde Gestion');
  end if;
  delete from public.memberships where team_id = p_team and user_id = auth.uid();
  if not found then return jsonb_build_object('ok', false, 'error', 'No formas parte de este equipo'); end if;
  return jsonb_build_object('ok', true);
end $$;

-- Permisos de las funciones nuevas: solo usuarios con sesion
revoke execute on function
  public.create_team(text, text, text), public.set_member_role(uuid, uuid, text),
  public.delete_team(uuid), public.leave_team(uuid)
  from public, anon;
grant execute on function
  public.create_team(text, text, text), public.set_member_role(uuid, uuid, text),
  public.delete_team(uuid), public.leave_team(uuid)
  to authenticated;
