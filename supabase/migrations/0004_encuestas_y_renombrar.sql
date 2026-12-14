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
