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
