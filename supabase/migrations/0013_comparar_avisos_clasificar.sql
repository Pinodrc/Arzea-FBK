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
