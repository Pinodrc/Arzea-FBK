'use server';

import { revalidatePath } from 'next/cache';
import { redirect } from 'next/navigation';
import type { SupabaseClient } from '@supabase/supabase-js';
import { createClient } from '../../../lib/supabase/server';
import { go, text, UUID } from '../../../lib/util';
import type { FormState, Result } from '../../../lib/types';

async function run(
  team: string,
  call: (s: SupabaseClient) => PromiseLike<{ data: unknown; error: unknown }>,
  ok: string,
): Promise<FormState> {
  if (!UUID.test(team)) redirect('/equipos');
  const supabase = await createClient();
  const { data, error } = await call(supabase);
  const r = data as Result;
  if (error || !r?.ok) return { ok: false, message: r?.error ?? 'No se ha podido completar.' };
  revalidatePath(`/equipos/${team}`);
  return { ok: true, message: ok };
}

export async function changePosition(_: FormState, fd: FormData): Promise<FormState> {
  const team = text(fd, 'team');
  return run(team, (s) => s.rpc('set_member_position', { p_team: team, p_user: text(fd, 'user'), p_position: text(fd, 'posicion') }), 'Posición actualizada.');
}

export async function openRound(_: FormState, fd: FormData): Promise<FormState> {
  const team = text(fd, 'team');
  const self = text(fd, 'kind') === 'self';
  const players = fd.getAll('players').map(String).filter((u) => UUID.test(u));
  if (self && players.length < 1) return { ok: false, message: 'Marca al menos a una persona que haya jugado.' };
  if (!self && players.length < 2) return { ok: false, message: 'Marca al menos a dos personas para que puedan votarse.' };
  return run(
    team,
    (s) => s.rpc('open_round', { p_team: team, p_name: text(fd, 'nombre'), p_kind: self ? 'self' : 'peer', p_players: players, p_phase: ['ida', 'vuelta'].includes(text(fd, 'phase')) ? text(fd, 'phase') : 'suelta' }),
    'Encuesta abierta. Tus jugadores la verán al entrar en el equipo.',
  );
}

export async function closeRound(_: FormState, fd: FormData): Promise<FormState> {
  const team = text(fd, 'team');
  return run(team, (s) => s.rpc('close_round', { p_round: text(fd, 'round') }), 'Encuesta cerrada. Ya se pueden ver las medias.');
}

export async function saveVote(_: FormState, fd: FormData): Promise<FormState> {
  const team = text(fd, 'team');
  const keys = text(fd, 'axes').split(',').filter((k) => /^[a-z_]+$/.test(k));
  const scores: Record<string, number | null> = {};
  for (const k of keys) {
    if (fd.get(`u_${k}`)) { scores[k] = null; continue; }
    const n = Number(fd.get(`s_${k}`));
    if (!Number.isInteger(n) || n < 1 || n > 10) return { ok: false, message: 'Cada habilidad debe valer de 1 a 10.' };
    scores[k] = n;
  }
  if (!UUID.test(team)) redirect('/equipos');
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('save_vote', { p_round: text(fd, 'round'), p_target: text(fd, 'target'), p_scores: scores });
  const r = data as Result;
  if (error || !r?.ok) return { ok: false, message: r?.error ?? 'No se ha podido completar.' };
  revalidatePath(`/equipos/${team}`);
  if (r.closed === true) go(`/equipos/${team}`, { v: 'medias', aviso: 'Eras la última persona en responder: la encuesta se ha cerrado sola y ya puedes ver los resultados.' });
  return { ok: true, message: 'Guardado ✓' };
}

export async function unlinkMember(_: FormState, fd: FormData): Promise<FormState> {
  const team = text(fd, 'team');
  return run(team, (s) => s.rpc('fbk_unlink', { p_user: text(fd, 'user') }), 'Jugador desvinculado: su nombre vuelve a estar libre.');
}

export async function setCoach(_: FormState, fd: FormData): Promise<FormState> {
  const team = text(fd, 'team');
  const coach = text(fd, 'coach') === '1';
  return run(team, (s) => s.rpc('fbk_set_coach', { p_user: text(fd, 'user'), p_coach: coach }), coach ? 'Ahora es entrenador.' : 'Ya no es entrenador.');
}

export async function addPlayer(_: FormState, fd: FormData): Promise<FormState> {
  const team = text(fd, 'team');
  return run(team, (s) => s.rpc('fbk_add_player', { p_name: text(fd, 'nombre'), p_position: text(fd, 'posicion') || null }), 'Jugador añadido. Ya sale en la lista de quien se registra.');
}

export async function renameRound(_: FormState, fd: FormData): Promise<FormState> {
  const team = text(fd, 'team');
  return run(team, (s) => s.rpc('rename_round', { p_round: text(fd, 'round'), p_name: text(fd, 'nombre') }), 'Nombre cambiado.');
}

export async function setPhases(_: FormState, fd: FormData): Promise<FormState> {
  const team = text(fd, 'team');
  const phases = fd.getAll('phases').map(String).filter((x) => ['ida', 'vuelta', 'suelta'].includes(x));
  return run(team, (s) => s.rpc('set_visible_phases', { p_team: team, p_phases: phases }), 'Guardado ✓');
}

export async function setCompare(_: FormState, fd: FormData): Promise<FormState> {
  const team = text(fd, 'team');
  const allow = text(fd, 'allow') === '1';
  return run(team, (s) => s.rpc('set_allow_compare', { p_team: team, p_allow: allow }), allow ? 'Comparaciones activadas.' : 'Comparaciones desactivadas para los jugadores.');
}

export async function classifyRound(_: FormState, fd: FormData): Promise<FormState> {
  const team = text(fd, 'team');
  const md = Number(text(fd, 'matchday'));
  return run(
    team,
    (s) => s.rpc('classify_round', { p_round: text(fd, 'round'), p_phase: text(fd, 'phase') || null, p_stage: text(fd, 'stage') || null, p_matchday: Number.isInteger(md) && md > 0 ? md : null }),
    'Guardado ✓',
  );
}

export async function createNotice(_: FormState, fd: FormData): Promise<FormState> {
  const team = text(fd, 'team');
  const md = Number(text(fd, 'jornada'));
  return run(
    team,
    (s) => s.rpc('create_notice', { p_team: team, p_matchday: Number.isInteger(md) && md > 0 ? md : null, p_rival: text(fd, 'rival'), p_starts_local: text(fd, 'fecha'), p_place: text(fd, 'lugar'), p_notes: text(fd, 'notas'), p_url: text(fd, 'url') }),
    'Aviso publicado. Lo verá todo el equipo arriba de las pestañas.',
  );
}

export async function deleteNotice(_: FormState, fd: FormData): Promise<FormState> {
  const team = text(fd, 'team');
  return run(team, (s) => s.rpc('delete_notice', { p_notice: text(fd, 'notice') }), 'Aviso borrado.');
}

export async function setAttendance(_: FormState, fd: FormData): Promise<FormState> {
  const team = text(fd, 'team');
  const yes = text(fd, 'status') === 'yes';
  return run(team, (s) => s.rpc('set_attendance', { p_notice: text(fd, 'notice'), p_status: yes ? 'yes' : 'no' }), yes ? 'Apuntado: vas ✓' : 'Apuntado: no vas.');
}
