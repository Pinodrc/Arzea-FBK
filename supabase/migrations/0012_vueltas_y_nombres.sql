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
