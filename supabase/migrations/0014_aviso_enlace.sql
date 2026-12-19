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
