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
