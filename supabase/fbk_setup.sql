-- ===== 0001_equipos.sql =====
-- ============================================================
--  Arzea - migracion 0001: cuentas, equipos, ingresos y plantilla
-- ============================================================

-- Configuracion (datos, no codigo): plantillas de ejes y posiciones
create table public.axis_templates (
  key  text primary key,
  name text not null
);

create table public.axes (
  template_key text not null references public.axis_templates(key) on delete cascade,
  sort         int  not null,
  key          text not null,
  label        text not null,
  low          text not null,   -- descripcion de la nota 1
  high         text not null,   -- descripcion de la nota 10
  primary key (template_key, key)
);

create table public.positions (
  key           text primary key,
  label         text not null,
  plural        text not null,
  sort          int  not null,
  axis_template text not null references public.axis_templates(key)
);

-- Perfil publico minimo de cada cuenta
create table public.profiles (
  id           uuid primary key references auth.users(id) on delete cascade,
  display_name text not null default '' check (char_length(display_name) <= 40),
  created_at   timestamptz not null default now()
);

create table public.teams (
  id         uuid primary key default gen_random_uuid(),
  name       text not null check (char_length(name) between 2 and 60),
  code       text not null unique,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now()
);

create table public.memberships (
  team_id      uuid not null references public.teams(id) on delete cascade,
  user_id      uuid not null references public.profiles(id) on delete cascade,
  role         text not null check (role in ('coach', 'player')),
  status       text not null check (status in ('pending', 'active', 'rejected')),
  position     text references public.positions(key),
  requested_at timestamptz not null default now(),
  decided_at   timestamptz,
  primary key (team_id, user_id)
);
create index memberships_user_idx on public.memberships (user_id);

-- Intentos de unirse con codigo (para limitar fuerza bruta)
create table public.join_attempts (
  id      bigint generated always as identity primary key,
  user_id uuid not null references auth.users(id) on delete cascade,
  at      timestamptz not null default now(),
  ok      boolean not null
);
create index join_attempts_user_idx on public.join_attempts (user_id, at);

alter table public.axis_templates enable row level security;
alter table public.axes           enable row level security;
alter table public.positions      enable row level security;
alter table public.profiles       enable row level security;
alter table public.teams          enable row level security;
alter table public.memberships    enable row level security;
alter table public.join_attempts  enable row level security;

revoke all on all tables in schema public from anon;
revoke all on public.join_attempts from authenticated;
-- El codigo del equipo solo se lee con get_team_code (solo entrenador)
revoke all on public.teams from authenticated;
grant select (id, name, created_by, created_at) on public.teams to authenticated;

-- Perfil automatico al registrarse
create or replace function public.handle_new_user() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into public.profiles (id, display_name)
  values (new.id, left(trim(coalesce(nullif(new.raw_user_meta_data ->> 'display_name', ''), split_part(new.email, '@', 1))), 40))
  on conflict do nothing;
  return new;
end $$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users
  for each row execute function public.handle_new_user();

-- Ayudas de permisos (security definer para evitar recursion en las politicas)
create or replace function public.is_team_member(t uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.memberships
                 where team_id = t and user_id = auth.uid() and status = 'active')
$$;

create or replace function public.is_team_coach(t uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.memberships
                 where team_id = t and user_id = auth.uid() and status = 'active' and role = 'coach')
$$;

create or replace function public.my_team_status(t uuid) returns text
language sql stable security definer set search_path = public as $$
  select status from public.memberships where team_id = t and user_id = auth.uid()
$$;

create or replace function public.shares_team_with(u uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (
    select 1
    from public.memberships a
    join public.memberships b on b.team_id = a.team_id
    where a.user_id = auth.uid() and a.status = 'active'
      and b.user_id = u
      and (b.status = 'active' or a.role = 'coach')
  )
$$;

-- Politicas de lectura
create policy config_read_templates on public.axis_templates for select to authenticated using (true);
create policy config_read_axes      on public.axes           for select to authenticated using (true);
create policy config_read_positions on public.positions      for select to authenticated using (true);

create policy profiles_read on public.profiles for select to authenticated
  using (id = auth.uid() or public.shares_team_with(id));
create policy profiles_update_own on public.profiles for update to authenticated
  using (id = auth.uid()) with check (id = auth.uid());

create policy teams_read on public.teams for select to authenticated
  using (public.my_team_status(id) in ('pending', 'active'));

create policy memberships_read on public.memberships for select to authenticated
  using (user_id = auth.uid() or public.is_team_coach(team_id)
         or (status = 'active' and public.is_team_member(team_id)));

-- ------------------------------------------------------------
-- Operaciones (las unicas que escriben en equipos y plantilla)
-- ------------------------------------------------------------
create or replace function public.gen_team_code() returns text
language sql volatile as $$
  select upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 10))
$$;

create or replace function public.create_team(p_name text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare tid uuid; n text := trim(coalesce(p_name, ''));
begin
  if auth.uid() is null then return jsonb_build_object('ok', false, 'error', 'Inicia sesion'); end if;
  if char_length(n) < 2 or char_length(n) > 60 then
    return jsonb_build_object('ok', false, 'error', 'El nombre debe tener entre 2 y 60 caracteres');
  end if;
  if (select count(*) from public.teams where created_by = auth.uid()) >= 5 then
    return jsonb_build_object('ok', false, 'error', 'Has llegado al maximo de 5 equipos');
  end if;
  insert into public.teams (name, code, created_by) values (n, public.gen_team_code(), auth.uid()) returning id into tid;
  insert into public.memberships (team_id, user_id, role, status, decided_at)
  values (tid, auth.uid(), 'coach', 'active', now());
  return jsonb_build_object('ok', true, 'team_id', tid);
end $$;

create or replace function public.request_join(p_code text, p_position text default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare t public.teams%rowtype; m public.memberships%rowtype; c text;
begin
  if auth.uid() is null then return jsonb_build_object('ok', false, 'error', 'Inicia sesion'); end if;
  if (select count(*) from public.join_attempts
      where user_id = auth.uid() and ok = false and at > now() - interval '1 hour') >= 10 then
    return jsonb_build_object('ok', false, 'error', 'Demasiados intentos. Prueba dentro de una hora.');
  end if;
  c := upper(regexp_replace(coalesce(p_code, ''), '[^A-Za-z0-9]', '', 'g'));
  select * into t from public.teams where code = c;
  if not found then
    insert into public.join_attempts (user_id, ok) values (auth.uid(), false);
    return jsonb_build_object('ok', false, 'error', 'Codigo no valido');
  end if;
  if p_position is not null and p_position <> '' and not exists (select 1 from public.positions where key = p_position) then
    return jsonb_build_object('ok', false, 'error', 'Posicion no valida');
  end if;
  insert into public.join_attempts (user_id, ok) values (auth.uid(), true);
  select * into m from public.memberships where team_id = t.id and user_id = auth.uid();
  if found then
    if m.status = 'rejected' then
      update public.memberships set status = 'pending', requested_at = now(), decided_at = null,
        position = nullif(p_position, '') where team_id = t.id and user_id = auth.uid();
      return jsonb_build_object('ok', true, 'status', 'pending', 'team_id', t.id);
    end if;
    return jsonb_build_object('ok', true, 'status', m.status, 'team_id', t.id);
  end if;
  insert into public.memberships (team_id, user_id, role, status, position)
  values (t.id, auth.uid(), 'player', 'pending', nullif(p_position, ''));
  return jsonb_build_object('ok', true, 'status', 'pending', 'team_id', t.id);
end $$;

create or replace function public.review_member(p_team uuid, p_user uuid, p_approve boolean, p_position text default null) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_team_coach(p_team) then return jsonb_build_object('ok', false, 'error', 'Solo el entrenador puede hacerlo'); end if;
  if p_position is not null and p_position <> '' and not exists (select 1 from public.positions where key = p_position) then
    return jsonb_build_object('ok', false, 'error', 'Posicion no valida');
  end if;
  update public.memberships
     set status = case when p_approve then 'active' else 'rejected' end,
         decided_at = now(),
         position = case when p_approve and coalesce(p_position, '') <> '' then p_position else position end
   where team_id = p_team and user_id = p_user and status = 'pending';
  if not found then return jsonb_build_object('ok', false, 'error', 'No hay solicitud pendiente'); end if;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.set_member_position(p_team uuid, p_user uuid, p_position text) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_team_coach(p_team) then return jsonb_build_object('ok', false, 'error', 'Solo el entrenador puede hacerlo'); end if;
  if coalesce(p_position, '') <> '' and not exists (select 1 from public.positions where key = p_position) then
    return jsonb_build_object('ok', false, 'error', 'Posicion no valida');
  end if;
  update public.memberships set position = nullif(p_position, '')
   where team_id = p_team and user_id = p_user and status = 'active';
  if not found then return jsonb_build_object('ok', false, 'error', 'Jugador no encontrado'); end if;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.remove_member(p_team uuid, p_user uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare tgt public.memberships%rowtype;
begin
  if not public.is_team_coach(p_team) then return jsonb_build_object('ok', false, 'error', 'Solo el entrenador puede hacerlo'); end if;
  select * into tgt from public.memberships where team_id = p_team and user_id = p_user;
  if not found then return jsonb_build_object('ok', false, 'error', 'Jugador no encontrado'); end if;
  if tgt.role = 'coach' and (select count(*) from public.memberships
       where team_id = p_team and role = 'coach' and status = 'active') <= 1 then
    return jsonb_build_object('ok', false, 'error', 'No puedes quitar al unico entrenador');
  end if;
  delete from public.memberships where team_id = p_team and user_id = p_user;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.regenerate_code(p_team uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare c text := public.gen_team_code();
begin
  if not public.is_team_coach(p_team) then return jsonb_build_object('ok', false, 'error', 'Solo el entrenador puede hacerlo'); end if;
  update public.teams set code = c where id = p_team;
  return jsonb_build_object('ok', true, 'code', c);
end $$;

create or replace function public.get_team_code(p_team uuid) returns text
language sql stable security definer set search_path = public as $$
  select code from public.teams where id = p_team and public.is_team_coach(p_team)
$$;

revoke execute on all functions in schema public from public, anon;
grant execute on function
  public.is_team_member(uuid), public.is_team_coach(uuid), public.my_team_status(uuid), public.shares_team_with(uuid),
  public.create_team(text), public.request_join(text, text), public.review_member(uuid, uuid, boolean, text),
  public.set_member_position(uuid, uuid, text), public.remove_member(uuid, uuid),
  public.regenerate_code(uuid), public.get_team_code(uuid)
  to authenticated;


-- ===== 0002_configuracion_ejes.sql =====
-- ============================================================
--  Arzea - migracion 0002: plantillas de ejes y posiciones (datos)
--  Se pueden editar sin tocar el codigo.
-- ============================================================

insert into public.axis_templates (key, name) values
  ('campo',  'Jugador de campo'),
  ('libero', 'Libero');

insert into public.positions (key, label, plural, sort, axis_template) values
  ('polivalente', 'Polivalente', 'Polivalentes', 1, 'campo'),
  ('colocador',   'Colocador',   'Colocadores',  2, 'campo'),
  ('receptor',    'Receptor',    'Receptores',   3, 'campo'),
  ('opuesto',     'Opuesto',     'Opuestos',     4, 'campo'),
  ('central',     'Central',     'Centrales',    5, 'campo'),
  ('libero',      'Líbero',      'Líberos',      6, 'libero');

insert into public.axes (template_key, sort, key, label, low, high) values
  ('campo', 1, 'salto',      'Salto',      'Apenas despega del suelo', 'Salta muy alto y llega por encima de la red'),
  ('campo', 2, 'potencia',   'Potencia',   'Golpea sin fuerza y la defensa rival lo controla fácil', 'Remata con mucha fuerza y cuesta muchísimo defenderlo'),
  ('campo', 3, 'bloqueo',    'Bloqueo',    'Casi nunca llega a tocar el balón en el bloqueo', 'Bloquea con buen tiempo y manos firmes; frena ataques y puntúa'),
  ('campo', 4, 'recepcion',  'Recepción',  'Recibe el saque sin control y el balón se va', 'Recibe casi siempre el balón perfecto para colocar'),
  ('campo', 5, 'saque',      'Saque',      'Le cuesta meter el balón en el campo', 'Saca con fuerza y colocación; incomoda al rival y puntúa'),
  ('campo', 6, 'recursos',   'Recursos',   'Se queda sin soluciones cuando el balón sale mal', 'Siempre encuentra una salida, incluso en balones imposibles'),
  ('campo', 7, 'colocacion', 'Colocación', 'Pases imprecisos que obligan a atacar mal', 'Deja el balón perfecto al rematador aunque llegue mal'),
  ('campo', 8, 'tecnica',    'Técnica',    'Gestos poco pulidos y errores básicos', 'Gestos limpios y consistentes en todos los fundamentos'),

  ('libero', 1, 'recepcion',     'Recepción',            'Recibe el saque sin control y el balón se va', 'Recibe casi siempre el balón perfecto para colocar'),
  ('libero', 2, 'defensa',       'Defensa',              'Le cuesta levantar balones de ataque', 'Levanta ataques fuertes y deja el balón jugable'),
  ('libero', 3, 'tecnica',       'Técnica',              'Gestos poco pulidos y errores básicos', 'Gestos limpios y consistentes en todos los fundamentos'),
  ('libero', 4, 'posicionamiento','Posicionamiento',     'Suele estar mal colocado y llega tarde', 'Siempre está en el sitio justo antes de que caiga el balón'),
  ('libero', 5, 'recursos',      'Recursos',             'Se queda sin soluciones cuando el balón sale mal', 'Siempre encuentra una salida, incluso en balones imposibles'),
  ('libero', 6, 'vision',        'Visión de campo',      'Solo ve el balón y no lee el juego rival', 'Ve toda la pista y avisa de bloqueos, huecos y cambios'),
  ('libero', 7, 'anticipacion',  'Anticipación',         'Reacciona cuando el balón ya está encima', 'Se adelanta a la jugada antes de que ocurra'),
  ('libero', 8, 'reaccion',      'Reacción y movilidad', 'Lento para arrancar y desplazarse', 'Explosivo y ágil; llega a balones que parecen perdidos');


-- ===== 0003_roles_borrar_salir_ejes.sql =====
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


-- ===== 0004_encuestas_y_renombrar.sql =====
-- Arzea 0004: encuestas (rondas de votacion entre companeros) y cambiar nombre del equipo.
-- Ejecutar despues de 0001, 0002 y 0003.

create table public.rounds (
  id        uuid primary key default gen_random_uuid(),
  team_id   uuid not null references public.teams(id) on delete cascade,
  number    int  not null,
  name      text not null default '' check (char_length(name) <= 60),
  status    text not null default 'open' check (status in ('open', 'closed')),
  opened_at timestamptz not null default now(),
  closed_at timestamptz,
  created_by uuid references auth.users(id) on delete set null,
  unique (team_id, number)
);
create unique index rounds_one_open_idx on public.rounds (team_id) where status = 'open';

create table public.round_votes (
  round_id   uuid not null references public.rounds(id) on delete cascade,
  voter_id   uuid not null references public.profiles(id) on delete cascade,
  target_id  uuid not null references public.profiles(id) on delete cascade,
  scores     jsonb not null,
  updated_at timestamptz not null default now(),
  primary key (round_id, voter_id, target_id),
  check (voter_id <> target_id)
);

alter table public.rounds      enable row level security;
alter table public.round_votes enable row level security;

revoke all on public.rounds, public.round_votes from anon, authenticated;
grant select on public.rounds to authenticated;
grant select on public.round_votes to authenticated;

create policy rounds_read on public.rounds for select to authenticated
  using (public.is_team_member(team_id));
-- Cada jugador solo puede leer SUS propios votos (el voto es secreto para todos los demas)
create policy votes_read_own on public.round_votes for select to authenticated
  using (voter_id = auth.uid());

-- Ayuda interna: ¿ha votado esta persona a todos los companeros que debia votar?
create or replace function public.has_completed_round(p_round uuid, p_user uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.rounds where id = p_round)
    and not exists (
      select 1
      from public.rounds r
      join public.memberships m on m.team_id = r.team_id and m.status = 'active' and m.role = 'player'
                               and m.user_id <> p_user
                               and coalesce(m.decided_at, 'epoch'::timestamptz) <= coalesce(r.closed_at, now())
      where r.id = p_round
        and not exists (select 1 from public.round_votes v
                        where v.round_id = r.id and v.voter_id = p_user and v.target_id = m.user_id)
    )
$$;

create or replace function public.open_round(p_team uuid, p_name text default '') returns jsonb
language plpgsql security definer set search_path = public as $$
declare rid uuid;
begin
  if not public.is_team_coach(p_team) then return jsonb_build_object('ok', false, 'error', 'Solo el entrenador puede hacerlo'); end if;
  if exists (select 1 from public.rounds where team_id = p_team and status = 'open') then
    return jsonb_build_object('ok', false, 'error', 'Ya hay una encuesta abierta');
  end if;
  insert into public.rounds (team_id, number, name, created_by)
  values (p_team, coalesce((select max(number) from public.rounds where team_id = p_team), 0) + 1,
          left(trim(coalesce(p_name, '')), 60), auth.uid())
  returning id into rid;
  return jsonb_build_object('ok', true, 'round_id', rid);
end $$;

create or replace function public.close_round(p_round uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r public.rounds%rowtype;
begin
  select * into r from public.rounds where id = p_round;
  if not found then return jsonb_build_object('ok', false, 'error', 'Encuesta no encontrada'); end if;
  if not public.is_team_coach(r.team_id) then return jsonb_build_object('ok', false, 'error', 'Solo el entrenador puede hacerlo'); end if;
  if r.status <> 'open' then return jsonb_build_object('ok', false, 'error', 'La encuesta ya estaba cerrada'); end if;
  update public.rounds set status = 'closed', closed_at = now() where id = p_round;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.save_vote(p_round uuid, p_target uuid, p_scores jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r public.rounds%rowtype; tpl text; k text; v jsonb; clean jsonb := '{}'::jsonb;
begin
  select * into r from public.rounds where id = p_round;
  if not found then return jsonb_build_object('ok', false, 'error', 'Encuesta no encontrada'); end if;
  if r.status <> 'open' then return jsonb_build_object('ok', false, 'error', 'La encuesta esta cerrada'); end if;
  if not exists (select 1 from public.memberships
                 where team_id = r.team_id and user_id = auth.uid() and status = 'active' and role = 'player') then
    return jsonb_build_object('ok', false, 'error', 'Solo los jugadores del equipo pueden votar');
  end if;
  if p_target = auth.uid() then return jsonb_build_object('ok', false, 'error', 'No puedes votarte a ti mismo'); end if;
  select coalesce(pos.axis_template, 'campo') into tpl
  from public.memberships m left join public.positions pos on pos.key = m.position
  where m.team_id = r.team_id and m.user_id = p_target and m.status = 'active' and m.role = 'player';
  if not found then return jsonb_build_object('ok', false, 'error', 'Jugador no encontrado'); end if;
  if p_scores is null or jsonb_typeof(p_scores) <> 'object' then
    return jsonb_build_object('ok', false, 'error', 'Puntuaciones no validas');
  end if;
  for k in select key from public.axes where template_key = tpl loop
    if not (p_scores ? k) then return jsonb_build_object('ok', false, 'error', 'Faltan ejes por puntuar'); end if;
    v := p_scores -> k;
    if jsonb_typeof(v) = 'null' then
      clean := clean || jsonb_build_object(k, 'null'::jsonb);
    elsif jsonb_typeof(v) = 'number' and v::text ~ '^(10|[1-9])$' then
      clean := clean || jsonb_build_object(k, v);
    else
      return jsonb_build_object('ok', false, 'error', 'Cada eje debe valer de 1 a 10');
    end if;
  end loop;
  insert into public.round_votes (round_id, voter_id, target_id, scores)
  values (p_round, auth.uid(), p_target, clean)
  on conflict (round_id, voter_id, target_id) do update set scores = excluded.scores, updated_at = now();
  return jsonb_build_object('ok', true);
end $$;

-- Progreso: todos ven cuantos han terminado; solo el entrenador ve quien
create or replace function public.round_progress(p_round uuid) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare r public.rounds%rowtype; total int; done int; voters jsonb := null;
begin
  select * into r from public.rounds where id = p_round;
  if not found or not public.is_team_member(r.team_id) then
    return jsonb_build_object('ok', false, 'error', 'Encuesta no encontrada');
  end if;
  select count(*), count(*) filter (where public.has_completed_round(p_round, m.user_id))
    into total, done
  from public.memberships m where m.team_id = r.team_id and m.status = 'active' and m.role = 'player';
  if public.is_team_coach(r.team_id) then
    select coalesce(jsonb_agg(jsonb_build_object('user_id', m.user_id, 'name', p.display_name,
             'done', public.has_completed_round(p_round, m.user_id)) order by p.display_name), '[]'::jsonb)
      into voters
    from public.memberships m join public.profiles p on p.id = m.user_id
    where m.team_id = r.team_id and m.status = 'active' and m.role = 'player';
  end if;
  return jsonb_build_object('ok', true, 'total', total, 'done', done, 'voters', voters);
end $$;

-- Resultados (solo medias): encuesta cerrada, y haber votado a todos (el entrenador siempre puede verlas).
-- Una media solo se muestra si hay al menos 3 votos.
create or replace function public.round_results(p_round uuid) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare r public.rounds%rowtype; min_votes int := 3; res jsonb;
begin
  select * into r from public.rounds where id = p_round;
  if not found or not public.is_team_member(r.team_id) then
    return jsonb_build_object('ok', false, 'error', 'Encuesta no encontrada');
  end if;
  if r.status <> 'closed' then
    return jsonb_build_object('ok', false, 'error', 'Los resultados se ven cuando el entrenador cierra la encuesta');
  end if;
  if not public.is_team_coach(r.team_id) and not public.has_completed_round(p_round, auth.uid()) then
    return jsonb_build_object('ok', false, 'error', 'Para ver los resultados tienes que haber votado a todos tus companeros en esta encuesta');
  end if;
  with v as (
    select target_id, scores from public.round_votes where round_id = p_round
  ), per_axis as (
    select v.target_id, e.key as axis, avg(e.value::numeric) as a, count(e.value) as c
    from v, lateral jsonb_each_text(v.scores) e
    group by v.target_id, e.key
  ), per_target as (
    select target_id, count(*) as n from v group by target_id
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'user_id', t.target_id,
      'name', p.display_name,
      'position', m.position,
      'template', coalesce(pos.axis_template, 'campo'),
      'n', t.n,
      'scores', case when t.n >= min_votes then
                  (select coalesce(jsonb_object_agg(pa.axis, round(pa.a, 1)) filter (where pa.c >= min_votes), '{}'::jsonb)
                   from per_axis pa where pa.target_id = t.target_id)
                else null end
    ) order by coalesce(pos.sort, 99), p.display_name), '[]'::jsonb)
  into res
  from per_target t
  join public.profiles p on p.id = t.target_id
  left join public.memberships m on m.team_id = r.team_id and m.user_id = t.target_id
  left join public.positions pos on pos.key = m.position;
  return jsonb_build_object('ok', true, 'min_votes', min_votes, 'results', res);
end $$;

-- Cambiar el nombre del equipo (entrenador o creador)
create or replace function public.rename_team(p_team uuid, p_name text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare n text := trim(coalesce(p_name, '')); team_owner uuid;
begin
  if not public.is_team_coach(p_team) then return jsonb_build_object('ok', false, 'error', 'Solo el entrenador puede hacerlo'); end if;
  if char_length(n) < 2 or char_length(n) > 60 then
    return jsonb_build_object('ok', false, 'error', 'El nombre debe tener entre 2 y 60 caracteres');
  end if;
  select created_by into team_owner from public.teams where id = p_team;
  if exists (select 1 from public.teams t
             where t.id <> p_team and t.created_by is not distinct from team_owner and lower(t.name) = lower(n)) then
    return jsonb_build_object('ok', false, 'error', 'Ya tienes un equipo con ese nombre');
  end if;
  update public.teams set name = n where id = p_team;
  return jsonb_build_object('ok', true);
end $$;

-- Permisos: solo usuarios con sesion; la ayuda interna no se expone
revoke execute on function public.has_completed_round(uuid, uuid) from public, anon, authenticated;
revoke execute on function
  public.open_round(uuid, text), public.close_round(uuid), public.save_vote(uuid, uuid, jsonb),
  public.round_progress(uuid), public.round_results(uuid), public.rename_team(uuid, text)
  from public, anon;
grant execute on function
  public.open_round(uuid, text), public.close_round(uuid), public.save_vote(uuid, uuid, jsonb),
  public.round_progress(uuid), public.round_results(uuid), public.rename_team(uuid, text)
  to authenticated;


-- ===== 0005_tipos_de_encuesta.sql =====
-- Arzea 0005: dos tipos de encuesta (general y autoevaluacion) y quien jugo el partido.
-- Ejecutar despues de 0001, 0002, 0003 y 0004. Se puede ejecutar mas de una vez sin problema.

alter table public.rounds
  add column if not exists kind text not null default 'peer' check (kind in ('peer', 'self'));

-- La numeracion y la encuesta abierta pasan a ser por tipo
alter table public.rounds drop constraint if exists rounds_team_id_number_key;
drop index if exists public.rounds_one_open_idx;
create unique index if not exists rounds_one_open_per_kind_idx on public.rounds (team_id, kind) where status = 'open';
create unique index if not exists rounds_number_per_kind_idx on public.rounds (team_id, kind, number);

-- En la autoevaluacion el votante y el evaluado son la misma persona
do $$
declare c record;
begin
  for c in
    select conname from pg_constraint
    where conrelid = 'public.round_votes'::regclass and contype = 'c'
      and pg_get_constraintdef(oid) like '%voter_id <> target_id%'
  loop
    execute format('alter table public.round_votes drop constraint %I', c.conname);
  end loop;
end $$;

-- Quien jugo el partido: solo ellos reciben la autoevaluacion
create table if not exists public.round_participants (
  round_id uuid not null references public.rounds(id) on delete cascade,
  user_id  uuid not null references public.profiles(id) on delete cascade,
  primary key (round_id, user_id)
);
alter table public.round_participants enable row level security;
revoke all on public.round_participants from anon, authenticated;
grant select on public.round_participants to authenticated;
drop policy if exists participants_read on public.round_participants;
create policy participants_read on public.round_participants for select to authenticated
  using (user_id = auth.uid()
         or exists (select 1 from public.rounds r where r.id = round_id and public.is_team_coach(r.team_id)));

drop function if exists public.open_round(uuid, text);
drop function if exists public.open_round(uuid, text, text);
create or replace function public.open_round(p_team uuid, p_name text default '', p_kind text default 'peer', p_players uuid[] default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare rid uuid; k text := case when p_kind = 'self' then 'self' else 'peer' end;
begin
  if not public.is_team_coach(p_team) then return jsonb_build_object('ok', false, 'error', 'Solo el entrenador puede hacerlo'); end if;
  if exists (select 1 from public.rounds where team_id = p_team and kind = k and status = 'open') then
    return jsonb_build_object('ok', false, 'error', 'Ya hay una encuesta de ese tipo abierta');
  end if;
  if k = 'self' and (p_players is null or not exists (
       select 1 from public.memberships m
       where m.team_id = p_team and m.status = 'active' and m.role = 'player' and m.user_id = any(p_players))) then
    return jsonb_build_object('ok', false, 'error', 'Marca al menos a un jugador que haya jugado');
  end if;
  insert into public.rounds (team_id, kind, number, name, created_by)
  values (p_team, k, coalesce((select max(number) from public.rounds where team_id = p_team and kind = k), 0) + 1,
          left(trim(coalesce(p_name, '')), 60), auth.uid())
  returning id into rid;
  if k = 'self' then
    insert into public.round_participants (round_id, user_id)
    select rid, m.user_id from public.memberships m
    where m.team_id = p_team and m.status = 'active' and m.role = 'player' and m.user_id = any(p_players);
  end if;
  return jsonb_build_object('ok', true, 'round_id', rid);
end $$;

create or replace function public.has_completed_round(p_round uuid, p_user uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select case
    when (select kind from public.rounds where id = p_round) = 'self' then
      exists (select 1 from public.round_participants rp where rp.round_id = p_round and rp.user_id = p_user)
      and exists (select 1 from public.round_votes v
                  where v.round_id = p_round and v.voter_id = p_user and v.target_id = p_user)
    else
      exists (select 1 from public.rounds where id = p_round)
      and not exists (
        select 1
        from public.rounds r
        join public.memberships m on m.team_id = r.team_id and m.status = 'active' and m.role = 'player'
                                 and m.user_id <> p_user
                                 and coalesce(m.decided_at, 'epoch'::timestamptz) <= coalesce(r.closed_at, now())
        where r.id = p_round
          and not exists (select 1 from public.round_votes v
                          where v.round_id = r.id and v.voter_id = p_user and v.target_id = m.user_id)
      )
  end
$$;

create or replace function public.save_vote(p_round uuid, p_target uuid, p_scores jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r public.rounds%rowtype; tpl text; k text; v jsonb; clean jsonb := '{}'::jsonb;
begin
  select * into r from public.rounds where id = p_round;
  if not found then return jsonb_build_object('ok', false, 'error', 'Encuesta no encontrada'); end if;
  if r.status <> 'open' then return jsonb_build_object('ok', false, 'error', 'La encuesta esta cerrada'); end if;
  if not exists (select 1 from public.memberships
                 where team_id = r.team_id and user_id = auth.uid() and status = 'active' and role = 'player') then
    return jsonb_build_object('ok', false, 'error', 'Solo los jugadores del equipo pueden votar');
  end if;
  if r.kind = 'self' then
    if p_target <> auth.uid() then
      return jsonb_build_object('ok', false, 'error', 'En la autoevaluacion solo puedes valorarte a ti mismo');
    end if;
    if not exists (select 1 from public.round_participants where round_id = p_round and user_id = auth.uid()) then
      return jsonb_build_object('ok', false, 'error', 'Esta autoevaluacion es solo para quienes jugaron el partido');
    end if;
  elsif p_target = auth.uid() then
    return jsonb_build_object('ok', false, 'error', 'No puedes votarte a ti mismo');
  end if;
  select coalesce(pos.axis_template, 'campo') into tpl
  from public.memberships m left join public.positions pos on pos.key = m.position
  where m.team_id = r.team_id and m.user_id = p_target and m.status = 'active' and m.role = 'player';
  if not found then return jsonb_build_object('ok', false, 'error', 'Jugador no encontrado'); end if;
  if p_scores is null or jsonb_typeof(p_scores) <> 'object' then
    return jsonb_build_object('ok', false, 'error', 'Puntuaciones no validas');
  end if;
  for k in select key from public.axes where template_key = tpl loop
    if not (p_scores ? k) then return jsonb_build_object('ok', false, 'error', 'Faltan habilidades por puntuar'); end if;
    v := p_scores -> k;
    if jsonb_typeof(v) = 'null' then
      clean := clean || jsonb_build_object(k, 'null'::jsonb);
    elsif jsonb_typeof(v) = 'number' and v::text ~ '^(10|[1-9])$' then
      clean := clean || jsonb_build_object(k, v);
    else
      return jsonb_build_object('ok', false, 'error', 'Cada habilidad debe valer de 1 a 10');
    end if;
  end loop;
  insert into public.round_votes (round_id, voter_id, target_id, scores)
  values (p_round, auth.uid(), p_target, clean)
  on conflict (round_id, voter_id, target_id) do update set scores = excluded.scores, updated_at = now();
  return jsonb_build_object('ok', true);
end $$;

-- Progreso: en la autoevaluacion solo cuentan quienes jugaron
create or replace function public.round_progress(p_round uuid) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare r public.rounds%rowtype; total int; done int; voters jsonb := null;
begin
  select * into r from public.rounds where id = p_round;
  if not found or not public.is_team_member(r.team_id) then
    return jsonb_build_object('ok', false, 'error', 'Encuesta no encontrada');
  end if;
  select count(*), count(*) filter (where public.has_completed_round(p_round, m.user_id))
    into total, done
  from public.memberships m
  where m.team_id = r.team_id and m.status = 'active' and m.role = 'player'
    and (r.kind = 'peer' or exists (select 1 from public.round_participants rp where rp.round_id = r.id and rp.user_id = m.user_id));
  if public.is_team_coach(r.team_id) then
    select coalesce(jsonb_agg(jsonb_build_object('user_id', m.user_id, 'name', p.display_name,
             'done', public.has_completed_round(p_round, m.user_id)) order by p.display_name), '[]'::jsonb)
      into voters
    from public.memberships m join public.profiles p on p.id = m.user_id
    where m.team_id = r.team_id and m.status = 'active' and m.role = 'player'
      and (r.kind = 'peer' or exists (select 1 from public.round_participants rp where rp.round_id = r.id and rp.user_id = m.user_id));
  end if;
  return jsonb_build_object('ok', true, 'total', total, 'done', done, 'voters', voters);
end $$;

-- Resultados. General: medias con minimo 3 votos. Autoevaluacion: cada jugador solo ve la suya; el entrenador, todas.
create or replace function public.round_results(p_round uuid) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare r public.rounds%rowtype; min_votes int; res jsonb; is_coach boolean;
begin
  select * into r from public.rounds where id = p_round;
  if not found or not public.is_team_member(r.team_id) then
    return jsonb_build_object('ok', false, 'error', 'Encuesta no encontrada');
  end if;
  if r.status <> 'closed' then
    return jsonb_build_object('ok', false, 'error', 'Los resultados se ven cuando el entrenador cierra la encuesta');
  end if;
  is_coach := public.is_team_coach(r.team_id);
  min_votes := case when r.kind = 'self' then 1 else 3 end;
  if not is_coach and not public.has_completed_round(p_round, auth.uid()) then
    return jsonb_build_object('ok', false, 'error', 'Para ver los resultados tienes que haber votado en esta encuesta');
  end if;
  with v as (
    select target_id, scores from public.round_votes where round_id = p_round
  ), per_axis as (
    select v.target_id, e.key as axis, avg(e.value::numeric) as a, count(e.value) as c
    from v, lateral jsonb_each_text(v.scores) e
    group by v.target_id, e.key
  ), per_target as (
    select target_id, count(*) as n from v group by target_id
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'user_id', t.target_id,
      'name', p.display_name,
      'position', m.position,
      'template', coalesce(pos.axis_template, 'campo'),
      'n', t.n,
      'scores', case when t.n >= min_votes then
                  (select coalesce(jsonb_object_agg(pa.axis, round(pa.a, 1)) filter (where pa.c >= min_votes), '{}'::jsonb)
                   from per_axis pa where pa.target_id = t.target_id)
                else null end
    ) order by coalesce(pos.sort, 99), p.display_name), '[]'::jsonb)
  into res
  from per_target t
  join public.profiles p on p.id = t.target_id
  left join public.memberships m on m.team_id = r.team_id and m.user_id = t.target_id
  left join public.positions pos on pos.key = m.position
  where r.kind = 'peer' or is_coach or t.target_id = auth.uid();
  return jsonb_build_object('ok', true, 'min_votes', min_votes, 'results', res);
end $$;

-- Permisos de la funcion nueva (open_round cambio de firma)
revoke execute on function public.open_round(uuid, text, text, uuid[]) from public, anon;
grant execute on function public.open_round(uuid, text, text, uuid[]) to authenticated;


-- ===== 0006_participantes_y_entrenadores.sql =====
-- Arzea 0006: participantes en las dos encuestas (jugadores y entrenadores que quieran).
-- Ejecutar despues de 0005. Se puede ejecutar mas de una vez sin problema.

-- La lista de participantes de una encuesta la puede ver todo el equipo (no es secreta)
drop policy if exists participants_read on public.round_participants;
create policy participants_read on public.round_participants for select to authenticated
  using (exists (select 1 from public.rounds r where r.id = round_id and public.is_team_member(r.team_id)));

-- Abrir encuesta: el entrenador marca quien participa (en la general votan y son votados; en la autoevaluacion, quien jugo)
create or replace function public.open_round(p_team uuid, p_name text default '', p_kind text default 'peer', p_players uuid[] default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare rid uuid; k text := case when p_kind = 'self' then 'self' else 'peer' end; n int;
begin
  if not public.is_team_coach(p_team) then return jsonb_build_object('ok', false, 'error', 'Solo el entrenador puede hacerlo'); end if;
  if exists (select 1 from public.rounds where team_id = p_team and kind = k and status = 'open') then
    return jsonb_build_object('ok', false, 'error', 'Ya hay una encuesta de ese tipo abierta');
  end if;
  select count(*) into n from public.memberships m
   where m.team_id = p_team and m.status = 'active' and m.user_id = any(coalesce(p_players, '{}'::uuid[]));
  if k = 'self' and n < 1 then
    return jsonb_build_object('ok', false, 'error', 'Marca al menos a una persona que haya jugado');
  end if;
  if k = 'peer' and n < 2 then
    return jsonb_build_object('ok', false, 'error', 'Marca al menos a dos personas para que puedan votarse');
  end if;
  insert into public.rounds (team_id, kind, number, name, created_by)
  values (p_team, k, coalesce((select max(number) from public.rounds where team_id = p_team and kind = k), 0) + 1,
          left(trim(coalesce(p_name, '')), 60), auth.uid())
  returning id into rid;
  insert into public.round_participants (round_id, user_id)
  select rid, m.user_id from public.memberships m
  where m.team_id = p_team and m.status = 'active' and m.user_id = any(p_players);
  return jsonb_build_object('ok', true, 'round_id', rid);
end $$;

-- ¿Ha terminado esta persona? (si la encuesta es antigua y no tiene participantes, cuentan los jugadores)
create or replace function public.has_completed_round(p_round uuid, p_user uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select case
    when (select kind from public.rounds where id = p_round) = 'self' then
      exists (select 1 from public.round_participants rp where rp.round_id = p_round and rp.user_id = p_user)
      and exists (select 1 from public.round_votes v
                  where v.round_id = p_round and v.voter_id = p_user and v.target_id = p_user)
    when exists (select 1 from public.round_participants rp where rp.round_id = p_round) then
      exists (select 1 from public.round_participants rp where rp.round_id = p_round and rp.user_id = p_user)
      and not exists (
        select 1 from public.round_participants rp
        where rp.round_id = p_round and rp.user_id <> p_user
          and not exists (select 1 from public.round_votes v
                          where v.round_id = p_round and v.voter_id = p_user and v.target_id = rp.user_id)
      )
    else
      exists (select 1 from public.rounds where id = p_round)
      and not exists (
        select 1
        from public.rounds r
        join public.memberships m on m.team_id = r.team_id and m.status = 'active' and m.role = 'player'
                                 and m.user_id <> p_user
                                 and coalesce(m.decided_at, 'epoch'::timestamptz) <= coalesce(r.closed_at, now())
        where r.id = p_round
          and not exists (select 1 from public.round_votes v
                          where v.round_id = r.id and v.voter_id = p_user and v.target_id = m.user_id)
      )
  end
$$;

create or replace function public.save_vote(p_round uuid, p_target uuid, p_scores jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r public.rounds%rowtype; tpl text; k text; v jsonb; clean jsonb := '{}'::jsonb; has_parts boolean;
begin
  select * into r from public.rounds where id = p_round;
  if not found then return jsonb_build_object('ok', false, 'error', 'Encuesta no encontrada'); end if;
  if r.status <> 'open' then return jsonb_build_object('ok', false, 'error', 'La encuesta esta cerrada'); end if;
  select exists (select 1 from public.round_participants where round_id = p_round) into has_parts;
  if r.kind = 'self' then
    if p_target <> auth.uid() then
      return jsonb_build_object('ok', false, 'error', 'En la autoevaluacion solo puedes valorarte a ti mismo');
    end if;
    if not exists (select 1 from public.round_participants where round_id = p_round and user_id = auth.uid()) then
      return jsonb_build_object('ok', false, 'error', 'Esta autoevaluacion es solo para quienes jugaron el partido');
    end if;
  else
    if p_target = auth.uid() then return jsonb_build_object('ok', false, 'error', 'No puedes votarte a ti mismo'); end if;
    if has_parts then
      if not exists (select 1 from public.round_participants where round_id = p_round and user_id = auth.uid())
         or not exists (select 1 from public.round_participants where round_id = p_round and user_id = p_target) then
        return jsonb_build_object('ok', false, 'error', 'Esta encuesta es solo para las personas marcadas por el entrenador');
      end if;
    elsif not exists (select 1 from public.memberships
                      where team_id = r.team_id and user_id = auth.uid() and status = 'active' and role = 'player') then
      return jsonb_build_object('ok', false, 'error', 'Solo los jugadores del equipo pueden votar');
    end if;
  end if;
  select coalesce(pos.axis_template, 'campo') into tpl
  from public.memberships m left join public.positions pos on pos.key = m.position
  where m.team_id = r.team_id and m.user_id = p_target and m.status = 'active'
    and (has_parts or r.kind = 'self' or m.role = 'player');
  if not found then return jsonb_build_object('ok', false, 'error', 'Jugador no encontrado'); end if;
  if p_scores is null or jsonb_typeof(p_scores) <> 'object' then
    return jsonb_build_object('ok', false, 'error', 'Puntuaciones no validas');
  end if;
  for k in select key from public.axes where template_key = tpl loop
    if not (p_scores ? k) then return jsonb_build_object('ok', false, 'error', 'Faltan habilidades por puntuar'); end if;
    v := p_scores -> k;
    if jsonb_typeof(v) = 'null' then
      clean := clean || jsonb_build_object(k, 'null'::jsonb);
    elsif jsonb_typeof(v) = 'number' and v::text ~ '^(10|[1-9])$' then
      clean := clean || jsonb_build_object(k, v);
    else
      return jsonb_build_object('ok', false, 'error', 'Cada habilidad debe valer de 1 a 10');
    end if;
  end loop;
  insert into public.round_votes (round_id, voter_id, target_id, scores)
  values (p_round, auth.uid(), p_target, clean)
  on conflict (round_id, voter_id, target_id) do update set scores = excluded.scores, updated_at = now();
  return jsonb_build_object('ok', true);
end $$;

-- Progreso: cuentan los participantes (en encuestas antiguas sin lista, los jugadores)
create or replace function public.round_progress(p_round uuid) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare r public.rounds%rowtype; total int; done int; voters jsonb := null; has_parts boolean;
begin
  select * into r from public.rounds where id = p_round;
  if not found or not public.is_team_member(r.team_id) then
    return jsonb_build_object('ok', false, 'error', 'Encuesta no encontrada');
  end if;
  select exists (select 1 from public.round_participants where round_id = p_round) into has_parts;
  select count(*), count(*) filter (where public.has_completed_round(p_round, m.user_id))
    into total, done
  from public.memberships m
  where m.team_id = r.team_id and m.status = 'active'
    and (case when has_parts then exists (select 1 from public.round_participants rp where rp.round_id = r.id and rp.user_id = m.user_id)
              else m.role = 'player' end);
  if public.is_team_coach(r.team_id) then
    select coalesce(jsonb_agg(jsonb_build_object('user_id', m.user_id, 'name', p.display_name,
             'done', public.has_completed_round(p_round, m.user_id)) order by p.display_name), '[]'::jsonb)
      into voters
    from public.memberships m join public.profiles p on p.id = m.user_id
    where m.team_id = r.team_id and m.status = 'active'
      and (case when has_parts then exists (select 1 from public.round_participants rp where rp.round_id = r.id and rp.user_id = m.user_id)
                else m.role = 'player' end);
  end if;
  return jsonb_build_object('ok', true, 'total', total, 'done', done, 'voters', voters);
end $$;


-- ===== 0007_fbk_jugadores.sql =====
-- Arzea FBK 0007: solo el equipo "Fondo de bikini", con los jugadores ya creados.
-- Ejecutar despues de 0001..0006 (o usar fbk_setup.sql, que ya lo incluye todo).

-- 1) Los jugadores aun sin cuenta existen como perfiles "reservados" (sin usuario detras)
do $$
declare c record;
begin
  for c in
    select conname from pg_constraint
    where conrelid = 'public.profiles'::regclass and contype = 'f' and confrelid = 'auth.users'::regclass
  loop
    execute format('alter table public.profiles drop constraint %I', c.conname);
  end loop;
end $$;
alter table public.profiles add column if not exists is_ghost boolean not null default false;

-- 2) El equipo y su plantilla (la persona que lo vincula hereda posicion y rol)
do $$
declare tid uuid; gid uuid; r record;
begin
  select id into tid from public.teams where name = 'Fondo de bikini' limit 1;
  if tid is null then
    insert into public.teams (name, code, created_by) values ('Fondo de bikini', public.gen_team_code(), null) returning id into tid;
  end if;
  for r in select * from (values
    ('Pino', 'receptor', 'player'),
    ('Nico', 'receptor', 'player'),
    ('Jose', 'receptor', 'player'),
    ('Sam', 'polivalente', 'player'),
    ('Polaco', 'colocador', 'player'),
    ('Diego', 'colocador', 'player'),
    ('Samu', 'receptor', 'player'),
    ('Lozano', 'receptor', 'player'),
    ('Marco', 'opuesto', 'player'),
    ('Alvaro', 'opuesto', 'player'),
    ('Josefu', 'central', 'player'),
    ('Fran', 'central', 'player'),
    ('Luis', 'central', 'player'),
    ('Paco', 'polivalente', 'player'),
    ('Entrenador', null, 'coach')
  ) as t(n, pos, rol) loop
    if not exists (select 1 from public.profiles p join public.memberships m on m.user_id = p.id
                   where m.team_id = tid and p.display_name = r.n) then
      gid := gen_random_uuid();
      insert into public.profiles (id, display_name, is_ghost) values (gid, r.n, true);
      insert into public.memberships (team_id, user_id, role, status, position, decided_at)
      values (tid, gid, r.rol, 'active', r.pos, now());
    end if;
  end loop;
end $$;

-- 3) Lista de jugadores libres (se puede consultar antes de tener cuenta)
create or replace function public.fbk_roster_free() returns table (id uuid, name text, position_label text, role text)
language sql stable security definer set search_path = public as $$
  select p.id, p.display_name, pos.label, m.role
  from public.profiles p
  join public.memberships m on m.user_id = p.id and m.status = 'active'
  left join public.positions pos on pos.key = m.position
  where p.is_ghost
  order by (m.role = 'coach'), p.display_name
$$;

-- 4) Elegir quien eres: te vincula al jugador reservado (votos, posicion y rol incluidos)
create or replace function public.fbk_claim(p_ghost uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); gname text;
begin
  if me is null then return jsonb_build_object('ok', false, 'error', 'Inicia sesion'); end if;
  if exists (select 1 from public.memberships where user_id = me) then
    return jsonb_build_object('ok', false, 'error', 'Ya estas vinculado a un jugador');
  end if;
  select display_name into gname from public.profiles where id = p_ghost and is_ghost for update;
  if not found then
    return jsonb_build_object('ok', false, 'error', 'Ese jugador ya lo ha elegido otra persona. Elige otro.');
  end if;
  update public.memberships set user_id = me where user_id = p_ghost;
  update public.round_votes set voter_id = me where voter_id = p_ghost;
  update public.round_votes set target_id = me where target_id = p_ghost;
  update public.round_participants set user_id = me where user_id = p_ghost;
  update public.profiles set display_name = gname where id = me;
  delete from public.profiles where id = p_ghost;
  return jsonb_build_object('ok', true);
end $$;

-- 5) El entrenador puede desvincular a alguien que eligio un nombre equivocado
create or replace function public.fbk_unlink(p_user uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare tid uuid; nm text; gid uuid := gen_random_uuid();
begin
  select m.team_id into tid from public.memberships m where m.user_id = p_user and m.status = 'active' limit 1;
  if not found then return jsonb_build_object('ok', false, 'error', 'Jugador no encontrado'); end if;
  if not public.is_team_coach(tid) then return jsonb_build_object('ok', false, 'error', 'Solo el entrenador puede hacerlo'); end if;
  if p_user = auth.uid() then return jsonb_build_object('ok', false, 'error', 'No puedes desvincularte a ti mismo'); end if;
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

-- 6) Si se borra una cuenta desde Supabase, su nombre vuelve a quedar libre
create or replace function public.fbk_user_deleted() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  delete from public.round_votes where voter_id = old.id;
  update public.profiles set is_ghost = true where id = old.id;
  return old;
end $$;
drop trigger if exists fbk_on_user_deleted on auth.users;
create trigger fbk_on_user_deleted after delete on auth.users
  for each row execute function public.fbk_user_deleted();

-- 7) Permisos: la lista la puede ver cualquiera; vincular y desvincular, solo con sesion
revoke execute on function public.fbk_roster_free() from public;
grant execute on function public.fbk_roster_free() to anon, authenticated;
revoke execute on function public.fbk_claim(uuid), public.fbk_unlink(uuid) from public, anon;
grant execute on function public.fbk_claim(uuid), public.fbk_unlink(uuid) to authenticated;
-- Esta version tiene un solo equipo: nadie puede crear otros ni pedir unirse con codigo
revoke execute on function public.create_team(text, text, text) from public, anon, authenticated;
revoke execute on function public.request_join(text, text) from public, anon, authenticated;


-- ===== 0008_fbk_creador_y_jugadores.sql =====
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


-- ===== 0009_cierre_automatico_y_fotos.sql =====
-- Arzea: cierre automatico de encuestas y fotos de jugadores (parte 1: tablas y funciones).
-- Se puede ejecutar mas de una vez sin problema.

alter table public.profiles add column if not exists photo_url text;

create or replace function public.is_any_coach() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.memberships m
                 where m.user_id = auth.uid() and m.status = 'active' and public.is_team_coach(m.team_id))
$$;

-- Guardar la foto de un jugador (solo entrenadores; la direccion tiene que ser de nuestro almacenamiento)
create or replace function public.set_player_photo(p_user uuid, p_url text) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  if p_url is null or p_url !~ '^https://[^ ]+/storage/v1/object/public/player-photos/[^ ]+$' then
    return jsonb_build_object('ok', false, 'error', 'Direccion de foto no valida');
  end if;
  if not exists (
    select 1 from public.memberships t join public.memberships c on c.team_id = t.team_id
    where t.user_id = p_user and t.status = 'active' and c.user_id = auth.uid() and c.status = 'active'
      and public.is_team_coach(c.team_id)) then
    return jsonb_build_object('ok', false, 'error', 'Solo un entrenador puede cambiar fotos');
  end if;
  update public.profiles set photo_url = p_url where id = p_user;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.save_vote(p_round uuid, p_target uuid, p_scores jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r public.rounds%rowtype; tpl text; k text; v jsonb; clean jsonb := '{}'::jsonb; has_parts boolean;
begin
  select * into r from public.rounds where id = p_round;
  if not found then return jsonb_build_object('ok', false, 'error', 'Encuesta no encontrada'); end if;
  if r.status <> 'open' then return jsonb_build_object('ok', false, 'error', 'La encuesta esta cerrada'); end if;
  select exists (select 1 from public.round_participants where round_id = p_round) into has_parts;
  if r.kind = 'self' then
    if p_target <> auth.uid() then
      return jsonb_build_object('ok', false, 'error', 'En la autoevaluacion solo puedes valorarte a ti mismo');
    end if;
    if not exists (select 1 from public.round_participants where round_id = p_round and user_id = auth.uid()) then
      return jsonb_build_object('ok', false, 'error', 'Esta autoevaluacion es solo para quienes jugaron el partido');
    end if;
  else
    if p_target = auth.uid() then return jsonb_build_object('ok', false, 'error', 'No puedes votarte a ti mismo'); end if;
    if has_parts then
      if not exists (select 1 from public.round_participants where round_id = p_round and user_id = auth.uid())
         or not exists (select 1 from public.round_participants where round_id = p_round and user_id = p_target) then
        return jsonb_build_object('ok', false, 'error', 'Esta encuesta es solo para las personas marcadas por el entrenador');
      end if;
    elsif not exists (select 1 from public.memberships
                      where team_id = r.team_id and user_id = auth.uid() and status = 'active' and role = 'player') then
      return jsonb_build_object('ok', false, 'error', 'Solo los jugadores del equipo pueden votar');
    end if;
  end if;
  select coalesce(pos.axis_template, 'campo') into tpl
  from public.memberships m left join public.positions pos on pos.key = m.position
  where m.team_id = r.team_id and m.user_id = p_target and m.status = 'active'
    and (has_parts or r.kind = 'self' or m.role = 'player');
  if not found then return jsonb_build_object('ok', false, 'error', 'Jugador no encontrado'); end if;
  if p_scores is null or jsonb_typeof(p_scores) <> 'object' then
    return jsonb_build_object('ok', false, 'error', 'Puntuaciones no validas');
  end if;
  for k in select key from public.axes where template_key = tpl loop
    if not (p_scores ? k) then return jsonb_build_object('ok', false, 'error', 'Faltan habilidades por puntuar'); end if;
    v := p_scores -> k;
    if jsonb_typeof(v) = 'null' then
      clean := clean || jsonb_build_object(k, 'null'::jsonb);
    elsif jsonb_typeof(v) = 'number' and v::text ~ '^(10|[1-9])$' then
      clean := clean || jsonb_build_object(k, v);
    else
      return jsonb_build_object('ok', false, 'error', 'Cada habilidad debe valer de 1 a 10');
    end if;
  end loop;
  insert into public.round_votes (round_id, voter_id, target_id, scores)
  values (p_round, auth.uid(), p_target, clean)
  on conflict (round_id, voter_id, target_id) do update set scores = excluded.scores, updated_at = now();
  -- Cierre automatico: si todas las personas marcadas ya han terminado, se cierra la encuesta
  if exists (select 1 from public.round_participants rp where rp.round_id = p_round)
     and not exists (select 1 from public.round_participants rp
                     where rp.round_id = p_round and not public.has_completed_round(p_round, rp.user_id)) then
    update public.rounds set status = 'closed', closed_at = now() where id = p_round and status = 'open';
    return jsonb_build_object('ok', true, 'closed', true);
  end if;
  return jsonb_build_object('ok', true, 'closed', false);
end $$;

-- Resultados en directo: se ven tambien mientras la encuesta esta abierta (provisionales).
-- Cada jugador necesita votos de al menos 3 personas distintas para que salga su octogono.
create or replace function public.round_results(p_round uuid) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare r public.rounds%rowtype; min_votes int; res jsonb; is_coach boolean;
begin
  select * into r from public.rounds where id = p_round;
  if not found or not public.is_team_member(r.team_id) then
    return jsonb_build_object('ok', false, 'error', 'Encuesta no encontrada');
  end if;
  is_coach := public.is_team_coach(r.team_id);
  min_votes := case when r.kind = 'self' then 1 else 3 end;
  if not is_coach and not public.has_completed_round(p_round, auth.uid()) then
    return jsonb_build_object('ok', false, 'error', 'Para ver los resultados tienes que haber votado a todas las personas de esta encuesta');
  end if;
  with v as (
    select target_id, scores from public.round_votes where round_id = p_round
  ), per_axis as (
    select v.target_id, e.key as axis, avg(e.value::numeric) as a, count(e.value) as c
    from v, lateral jsonb_each_text(v.scores) e
    group by v.target_id, e.key
  ), per_target as (
    select target_id, count(*) as n from v group by target_id
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'user_id', t.target_id,
      'name', p.display_name,
      'position', m.position,
      'template', coalesce(pos.axis_template, 'campo'),
      'n', t.n,
      'scores', case when t.n >= min_votes then
                  (select coalesce(jsonb_object_agg(pa.axis, round(pa.a, 1)) filter (where pa.c >= min_votes), '{}'::jsonb)
                   from per_axis pa where pa.target_id = t.target_id)
                else null end
    ) order by coalesce(pos.sort, 99), p.display_name), '[]'::jsonb)
  into res
  from per_target t
  join public.profiles p on p.id = t.target_id
  left join public.memberships m on m.team_id = r.team_id and m.user_id = t.target_id
  left join public.positions pos on pos.key = m.position
  where r.kind = 'peer' or is_coach or t.target_id = auth.uid();
  return jsonb_build_object('ok', true, 'min_votes', min_votes, 'status', r.status, 'results', res);
end $$;

revoke execute on function public.is_any_coach(), public.set_player_photo(uuid, text) from public, anon;
grant execute on function public.is_any_coach(), public.set_player_photo(uuid, text) to authenticated;


-- FBK: la foto se mantiene al elegir nombre y al desvincular
create or replace function public.fbk_claim(p_ghost uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); gname text; gphoto text;
begin
  if me is null then return jsonb_build_object('ok', false, 'error', 'Inicia sesion'); end if;
  if exists (select 1 from public.memberships where user_id = me) then
    return jsonb_build_object('ok', false, 'error', 'Ya estas vinculado a un jugador');
  end if;
  select display_name, photo_url into gname, gphoto from public.profiles where id = p_ghost and is_ghost for update;
  if not found then
    return jsonb_build_object('ok', false, 'error', 'Ese jugador ya lo ha elegido otra persona. Elige otro.');
  end if;
  update public.memberships set user_id = me where user_id = p_ghost;
  update public.round_votes set voter_id = me where voter_id = p_ghost;
  update public.round_votes set target_id = me where target_id = p_ghost;
  update public.round_participants set user_id = me where user_id = p_ghost;
  update public.profiles set display_name = gname, photo_url = coalesce(gphoto, photo_url) where id = me;
  delete from public.profiles where id = p_ghost;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.fbk_unlink(p_user uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare tid uuid; nm text; ph text; gid uuid := gen_random_uuid();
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
  select display_name, photo_url into nm, ph from public.profiles where id = p_user;
  insert into public.profiles (id, display_name, is_ghost, photo_url) values (gid, nm, true, ph);
  update public.memberships set user_id = gid where user_id = p_user;
  delete from public.round_votes where voter_id = p_user;
  update public.round_votes set target_id = gid where target_id = p_user;
  update public.round_participants set user_id = gid where user_id = p_user;
  return jsonb_build_object('ok', true);
end $$;


-- ===== 0010_fotos_almacenamiento.sql =====
-- Arzea: fotos de jugadores (parte 2: almacenamiento). Ejecutar despues de la parte 1.
-- Si este archivo da error, avisame con el mensaje: el resto de la web funciona igual, solo faltan las fotos.

insert into storage.buckets (id, name, public) values ('player-photos', 'player-photos', true)
on conflict (id) do update set public = true;

drop policy if exists player_photos_insert on storage.objects;
create policy player_photos_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'player-photos' and public.is_any_coach());

drop policy if exists player_photos_read on storage.objects;
create policy player_photos_read on storage.objects for select to anon, authenticated
  using (bucket_id = 'player-photos');


-- ===== 0011_resultados_provisionales.sql =====
-- Arzea: resultados provisionales. Las medias se pueden ver mientras la encuesta sigue abierta
-- (quien no sea entrenador tiene que haber terminado de votar). Cada jugador sigue necesitando
-- votos de al menos 3 personas para que se muestre su media.
-- Se puede ejecutar mas de una vez sin problema.

create or replace function public.round_results(p_round uuid) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare r public.rounds%rowtype; min_votes int; res jsonb; is_coach boolean;
begin
  select * into r from public.rounds where id = p_round;
  if not found or not public.is_team_member(r.team_id) then
    return jsonb_build_object('ok', false, 'error', 'Encuesta no encontrada');
  end if;
  is_coach := public.is_team_coach(r.team_id);
  min_votes := case when r.kind = 'self' then 1 else 3 end;
  if not is_coach and not public.has_completed_round(p_round, auth.uid()) then
    return jsonb_build_object('ok', false, 'error', 'Para ver los resultados tienes que haber votado en esta encuesta');
  end if;
  with v as (
    select target_id, scores from public.round_votes where round_id = p_round
  ), per_axis as (
    select v.target_id, e.key as axis, avg(e.value::numeric) as a, count(e.value) as c
    from v, lateral jsonb_each_text(v.scores) e
    group by v.target_id, e.key
  ), per_target as (
    select target_id, count(*) as n from v group by target_id
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'user_id', t.target_id,
      'name', p.display_name,
      'position', m.position,
      'template', coalesce(pos.axis_template, 'campo'),
      'n', t.n,
      'scores', case when t.n >= min_votes then
                  (select coalesce(jsonb_object_agg(pa.axis, round(pa.a, 1)) filter (where pa.c >= min_votes), '{}'::jsonb)
                   from per_axis pa where pa.target_id = t.target_id)
                else null end
    ) order by coalesce(pos.sort, 99), p.display_name), '[]'::jsonb)
  into res
  from per_target t
  join public.profiles p on p.id = t.target_id
  left join public.memberships m on m.team_id = r.team_id and m.user_id = t.target_id
  left join public.positions pos on pos.key = m.position
  where r.kind = 'peer' or is_coach or t.target_id = auth.uid();
  return jsonb_build_object('ok', true, 'min_votes', min_votes, 'status', r.status, 'results', res);
end $$;


-- ===== 0012_vueltas_y_nombres.sql =====
-- Arzea: vueltas en las autoevaluaciones, nombre de encuesta editable y vueltas visibles para los jugadores.
-- Se puede ejecutar mas de una vez sin problema.

alter table public.rounds add column if not exists phase text not null default 'suelta' check (phase in ('ida', 'vuelta', 'suelta'));
alter table public.teams add column if not exists visible_phases text[] not null default array['ida', 'vuelta', 'suelta'];
grant select (visible_phases) on public.teams to authenticated;

drop function if exists public.open_round(uuid, text, text, uuid[]);
create or replace function public.open_round(p_team uuid, p_name text default '', p_kind text default 'peer', p_players uuid[] default null, p_phase text default 'suelta') returns jsonb
language plpgsql security definer set search_path = public as $$
declare rid uuid; k text := case when p_kind = 'self' then 'self' else 'peer' end; n int;
begin
  if not public.is_team_coach(p_team) then return jsonb_build_object('ok', false, 'error', 'Solo el entrenador puede hacerlo'); end if;
  if exists (select 1 from public.rounds where team_id = p_team and kind = k and status = 'open') then
    return jsonb_build_object('ok', false, 'error', 'Ya hay una encuesta de ese tipo abierta');
  end if;
  select count(*) into n from public.memberships m
   where m.team_id = p_team and m.status = 'active' and m.user_id = any(coalesce(p_players, '{}'::uuid[]));
  if k = 'self' and n < 1 then
    return jsonb_build_object('ok', false, 'error', 'Marca al menos a una persona que haya jugado');
  end if;
  if k = 'peer' and n < 2 then
    return jsonb_build_object('ok', false, 'error', 'Marca al menos a dos personas para que puedan votarse');
  end if;
  insert into public.rounds (team_id, kind, number, name, phase, created_by)
  values (p_team, k, coalesce((select max(number) from public.rounds where team_id = p_team and kind = k), 0) + 1,
          left(trim(coalesce(p_name, '')), 60),
          case when k = 'self' and p_phase in ('ida', 'vuelta') then p_phase else 'suelta' end, auth.uid())
  returning id into rid;
  insert into public.round_participants (round_id, user_id)
  select rid, m.user_id from public.memberships m
  where m.team_id = p_team and m.status = 'active' and m.user_id = any(p_players);
  return jsonb_build_object('ok', true, 'round_id', rid);
end $$;

create or replace function public.round_results(p_round uuid) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare r public.rounds%rowtype; min_votes int; res jsonb; is_coach boolean;
begin
  select * into r from public.rounds where id = p_round;
  if not found or not public.is_team_member(r.team_id) then
    return jsonb_build_object('ok', false, 'error', 'Encuesta no encontrada');
  end if;
  is_coach := public.is_team_coach(r.team_id);
  min_votes := case when r.kind = 'self' then 1 else 3 end;
  if r.kind = 'self' and not is_coach
     and not exists (select 1 from public.teams t where t.id = r.team_id and r.phase = any (t.visible_phases)) then
    return jsonb_build_object('ok', false, 'error', 'El entrenador aun no ha publicado los resultados de esta vuelta');
  end if;
  if not is_coach and not public.has_completed_round(p_round, auth.uid()) then
    return jsonb_build_object('ok', false, 'error', 'Para ver los resultados tienes que haber votado en esta encuesta');
  end if;
  with v as (
    select target_id, scores from public.round_votes where round_id = p_round
  ), per_axis as (
    select v.target_id, e.key as axis, avg(e.value::numeric) as a, count(e.value) as c
    from v, lateral jsonb_each_text(v.scores) e
    group by v.target_id, e.key
  ), per_target as (
    select target_id, count(*) as n from v group by target_id
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'user_id', t.target_id,
      'name', p.display_name,
      'position', m.position,
      'template', coalesce(pos.axis_template, 'campo'),
      'n', t.n,
      'scores', case when t.n >= min_votes then
                  (select coalesce(jsonb_object_agg(pa.axis, round(pa.a, 1)) filter (where pa.c >= min_votes), '{}'::jsonb)
                   from per_axis pa where pa.target_id = t.target_id)
                else null end
    ) order by coalesce(pos.sort, 99), p.display_name), '[]'::jsonb)
  into res
  from per_target t
  join public.profiles p on p.id = t.target_id
  left join public.memberships m on m.team_id = r.team_id and m.user_id = t.target_id
  left join public.positions pos on pos.key = m.position
  where r.kind = 'peer' or is_coach or t.target_id = auth.uid();
  return jsonb_build_object('ok', true, 'min_votes', min_votes, 'status', r.status, 'results', res);
end $$;

-- Cambiar el nombre de una encuesta (entrenador)
create or replace function public.rename_round(p_round uuid, p_name text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r public.rounds%rowtype;
begin
  select * into r from public.rounds where id = p_round;
  if not found then return jsonb_build_object('ok', false, 'error', 'Encuesta no encontrada'); end if;
  if not public.is_team_coach(r.team_id) then return jsonb_build_object('ok', false, 'error', 'Solo el entrenador puede hacerlo'); end if;
  update public.rounds set name = left(trim(coalesce(p_name, '')), 60) where id = p_round;
  return jsonb_build_object('ok', true);
end $$;

-- Que vueltas de autoevaluacion pueden ver los jugadores (el entrenador las ve todas)
create or replace function public.set_visible_phases(p_team uuid, p_phases text[]) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_team_coach(p_team) then return jsonb_build_object('ok', false, 'error', 'Solo el entrenador puede hacerlo'); end if;
  update public.teams
     set visible_phases = coalesce((select array_agg(distinct x) from unnest(coalesce(p_phases, '{}'::text[])) x
                                    where x in ('ida', 'vuelta', 'suelta')), '{}'::text[])
   where id = p_team;
  return jsonb_build_object('ok', true);
end $$;

revoke execute on function public.open_round(uuid, text, text, uuid[], text), public.rename_round(uuid, text), public.set_visible_phases(uuid, text[]) from public, anon;
grant execute on function public.open_round(uuid, text, text, uuid[], text), public.rename_round(uuid, text), public.set_visible_phases(uuid, text[]) to authenticated;


-- ===== 0013_comparar_avisos_clasificar.sql =====
-- Arzea: comparar estadisticas, clasificar encuestas, avisos de jornada y cambio de habilidad del libero.
-- Se puede ejecutar mas de una vez sin problema.

-- 1) Libero: "Vision de campo" pasa a ser "Colocacion" (clave nueva, para no mezclar los votos antiguos)
insert into public.axes (template_key, sort, key, label, low, high) values
  ('libero', 6, 'colocacion', 'Colocación', 'Sus colocaciones son imprecisas y obligan al atacante a corregir', 'Coloca con precisión y deja al atacante en la mejor situación')
on conflict (template_key, key) do update
  set sort = excluded.sort, label = excluded.label, low = excluded.low, high = excluded.high;
delete from public.axes where template_key = 'libero' and key = 'vision';

-- 2) El entrenador activa o desactiva las comparaciones entre jugadores
alter table public.teams add column if not exists allow_compare boolean not null default true;
grant select (allow_compare) on public.teams to authenticated;

create or replace function public.set_allow_compare(p_team uuid, p_allow boolean) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_team_coach(p_team) then return jsonb_build_object('ok', false, 'error', 'Solo el entrenador puede hacerlo'); end if;
  update public.teams set allow_compare = coalesce(p_allow, true) where id = p_team;
  return jsonb_build_object('ok', true);
end $$;

-- 3) Clasificar encuestas: etapa de las generales y vuelta/jornada de las autoevaluaciones
alter table public.rounds add column if not exists stage text
  check (stage in ('ida_inicio', 'ida_medio', 'ida_final', 'vuelta_inicio', 'vuelta_medio', 'vuelta_final', 'suelta'));
alter table public.rounds add column if not exists matchday int check (matchday between 1 and 99);

create or replace function public.classify_round(p_round uuid, p_phase text, p_stage text, p_matchday int) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r public.rounds%rowtype;
begin
  select * into r from public.rounds where id = p_round;
  if not found then return jsonb_build_object('ok', false, 'error', 'Encuesta no encontrada'); end if;
  if not public.is_team_coach(r.team_id) then return jsonb_build_object('ok', false, 'error', 'Solo el entrenador puede hacerlo'); end if;
  if r.kind = 'self' then
    update public.rounds
       set phase = case when p_phase in ('ida', 'vuelta', 'suelta') then p_phase else phase end,
           matchday = case when p_matchday between 1 and 99 then p_matchday else null end
     where id = p_round;
  else
    update public.rounds
       set stage = case when p_stage in ('ida_inicio', 'ida_medio', 'ida_final', 'vuelta_inicio', 'vuelta_medio', 'vuelta_final', 'suelta') then p_stage else null end
     where id = p_round;
  end if;
  return jsonb_build_object('ok', true);
end $$;

-- 4) Avisos de jornada y asistencia (voy / no voy)
create table if not exists public.match_notices (
  id         uuid primary key default gen_random_uuid(),
  team_id    uuid not null references public.teams(id) on delete cascade,
  matchday   int check (matchday between 1 and 99),
  rival      text not null default '' check (char_length(rival) <= 80),
  starts_at  timestamptz not null,
  place      text not null default '' check (char_length(place) <= 120),
  notes      text not null default '' check (char_length(notes) <= 300),
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now()
);
create table if not exists public.match_attendance (
  notice_id  uuid not null references public.match_notices(id) on delete cascade,
  user_id    uuid not null references public.profiles(id) on delete cascade,
  status     text not null check (status in ('yes', 'no')),
  updated_at timestamptz not null default now(),
  primary key (notice_id, user_id)
);
alter table public.match_notices enable row level security;
alter table public.match_attendance enable row level security;
revoke all on public.match_notices, public.match_attendance from anon, authenticated;
grant select on public.match_notices, public.match_attendance to authenticated;

drop policy if exists notices_read on public.match_notices;
create policy notices_read on public.match_notices for select to authenticated
  using (public.is_team_member(team_id));
-- Cada persona ve solo su respuesta; el entrenador ve todas
drop policy if exists attendance_read on public.match_attendance;
create policy attendance_read on public.match_attendance for select to authenticated
  using (user_id = auth.uid()
         or exists (select 1 from public.match_notices n where n.id = notice_id and public.is_team_coach(n.team_id)));

create or replace function public.create_notice(p_team uuid, p_matchday int, p_rival text, p_starts_local text, p_place text, p_notes text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare ts timestamptz;
begin
  if not public.is_team_coach(p_team) then return jsonb_build_object('ok', false, 'error', 'Solo el entrenador puede hacerlo'); end if;
  begin
    ts := (replace(trim(coalesce(p_starts_local, '')), 'T', ' ')::timestamp) at time zone 'Europe/Madrid';
  exception when others then
    return jsonb_build_object('ok', false, 'error', 'La fecha no es valida');
  end;
  insert into public.match_notices (team_id, matchday, rival, starts_at, place, notes, created_by)
  values (p_team, case when p_matchday between 1 and 99 then p_matchday else null end,
          left(trim(coalesce(p_rival, '')), 80), ts, left(trim(coalesce(p_place, '')), 120),
          left(trim(coalesce(p_notes, '')), 300), auth.uid());
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.delete_notice(p_notice uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare n public.match_notices%rowtype;
begin
  select * into n from public.match_notices where id = p_notice;
  if not found then return jsonb_build_object('ok', false, 'error', 'Aviso no encontrado'); end if;
  if not public.is_team_coach(n.team_id) then return jsonb_build_object('ok', false, 'error', 'Solo el entrenador puede hacerlo'); end if;
  delete from public.match_notices where id = p_notice;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.set_attendance(p_notice uuid, p_status text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare n public.match_notices%rowtype;
begin
  select * into n from public.match_notices where id = p_notice;
  if not found or not exists (select 1 from public.memberships
                              where team_id = n.team_id and user_id = auth.uid() and status = 'active') then
    return jsonb_build_object('ok', false, 'error', 'Aviso no encontrado');
  end if;
  if p_status not in ('yes', 'no') then return jsonb_build_object('ok', false, 'error', 'Respuesta no valida'); end if;
  insert into public.match_attendance (notice_id, user_id, status) values (p_notice, auth.uid(), p_status)
  on conflict (notice_id, user_id) do update set status = excluded.status, updated_at = now();
  return jsonb_build_object('ok', true);
end $$;

-- Cuantas personas van (todo el equipo lo ve; los nombres solo el entrenador)
create or replace function public.notice_counts(p_notice uuid) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare n public.match_notices%rowtype;
begin
  select * into n from public.match_notices where id = p_notice;
  if not found or not public.is_team_member(n.team_id) then
    return jsonb_build_object('ok', false, 'error', 'Aviso no encontrado');
  end if;
  return jsonb_build_object('ok', true,
    'yes', (select count(*) from public.match_attendance a
            join public.memberships m on m.user_id = a.user_id and m.team_id = n.team_id and m.status = 'active'
            where a.notice_id = n.id and a.status = 'yes'),
    'no', (select count(*) from public.match_attendance a
           join public.memberships m on m.user_id = a.user_id and m.team_id = n.team_id and m.status = 'active'
           where a.notice_id = n.id and a.status = 'no'),
    'total', (select count(*) from public.memberships where team_id = n.team_id and status = 'active'));
end $$;

revoke execute on function
  public.set_allow_compare(uuid, boolean), public.classify_round(uuid, text, text, int),
  public.create_notice(uuid, int, text, text, text, text), public.delete_notice(uuid),
  public.set_attendance(uuid, text), public.notice_counts(uuid)
  from public, anon;
grant execute on function
  public.set_allow_compare(uuid, boolean), public.classify_round(uuid, text, text, int),
  public.create_notice(uuid, int, text, text, text, text), public.delete_notice(uuid),
  public.set_attendance(uuid, text), public.notice_counts(uuid)
  to authenticated;


-- ===== 0014_aviso_enlace.sql =====
-- Arzea: enlace del sitio en los avisos de jornada (boton "Ir al sitio").
-- Se puede ejecutar mas de una vez sin problema.

alter table public.match_notices add column if not exists place_url text not null default '' check (char_length(place_url) <= 500);

drop function if exists public.create_notice(uuid, int, text, text, text, text);
create or replace function public.create_notice(p_team uuid, p_matchday int, p_rival text, p_starts_local text, p_place text, p_notes text, p_url text default '') returns jsonb
language plpgsql security definer set search_path = public as $$
declare ts timestamptz; u text := trim(coalesce(p_url, ''));
begin
  if not public.is_team_coach(p_team) then return jsonb_build_object('ok', false, 'error', 'Solo el entrenador puede hacerlo'); end if;
  if u <> '' and u !~* '^https?://[^ ]+$' then
    return jsonb_build_object('ok', false, 'error', 'El enlace tiene que empezar por http:// o https://');
  end if;
  begin
    ts := (replace(trim(coalesce(p_starts_local, '')), 'T', ' ')::timestamp) at time zone 'Europe/Madrid';
  exception when others then
    return jsonb_build_object('ok', false, 'error', 'La fecha no es valida');
  end;
  insert into public.match_notices (team_id, matchday, rival, starts_at, place, place_url, notes, created_by)
  values (p_team, case when p_matchday between 1 and 99 then p_matchday else null end,
          left(trim(coalesce(p_rival, '')), 80), ts, left(trim(coalesce(p_place, '')), 120), left(u, 500),
          left(trim(coalesce(p_notes, '')), 300), auth.uid());
  return jsonb_build_object('ok', true);
end $$;

revoke execute on function public.create_notice(uuid, int, text, text, text, text, text) from public, anon;
grant execute on function public.create_notice(uuid, int, text, text, text, text, text) to authenticated;
