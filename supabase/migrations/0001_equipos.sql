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
