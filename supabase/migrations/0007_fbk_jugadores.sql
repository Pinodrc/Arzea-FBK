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
