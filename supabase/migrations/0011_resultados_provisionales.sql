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
