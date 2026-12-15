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
