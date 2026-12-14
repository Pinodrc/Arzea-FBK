'use server';

import { redirect } from 'next/navigation';
import { createClient } from '../../lib/supabase/server';
import { go, text, UUID } from '../../lib/util';
import type { Result } from '../../lib/types';

const ES: Record<string, string> = {
  'Invalid login credentials': 'Correo o contraseña incorrectos.',
  'Email not confirmed': 'Tu correo aún no está confirmado. Díselo al entrenador: hay que desactivar la confirmación de correo.',
  'User already registered': 'Ese correo ya tiene cuenta. Prueba a entrar.',
};
const tr = (m: string) => ES[m] ?? (/at least|weak/i.test(m) ? 'La contraseña es demasiado débil.' : /rate limit/i.test(m) ? 'Demasiados intentos. Espera un poco.' : 'No se ha podido completar. Inténtalo de nuevo.');

export async function login(fd: FormData) {
  const email = text(fd, 'email');
  const password = String(fd.get('password') ?? '');
  if (!email || !password) go('/entrar', { error: 'Escribe tu correo y tu contraseña.' });
  const supabase = await createClient();
  const { error } = await supabase.auth.signInWithPassword({ email, password });
  if (error) go('/entrar', { error: tr(error.message) });
  redirect('/');
}

export async function signup(fd: FormData) {
  const email = text(fd, 'email');
  const password = String(fd.get('password') ?? '');
  const jugador = text(fd, 'jugador');
  const back = { modo: 'registro' };
  if (!UUID.test(jugador)) go('/entrar', { ...back, error: 'Elige quién eres en la lista.' });
  if (!email) go('/entrar', { ...back, error: 'Escribe tu correo.' });
  if (password.length < 8) go('/entrar', { ...back, error: 'La contraseña debe tener al menos 8 caracteres.' });
  if (fd.get('acepto') !== 'on') go('/entrar', { ...back, error: 'Debes aceptar el aviso de privacidad.' });

  const supabase = await createClient();
  const { data, error } = await supabase.auth.signUp({ email, password });
  if (error) go('/entrar', { ...back, error: tr(error.message) });
  if (!data.session) {
    const r = await supabase.auth.signInWithPassword({ email, password });
    if (r.error) go('/entrar', { ...back, error: 'Tu cuenta se ha creado, pero hay que desactivar la confirmación de correo para poder entrar. Díselo al entrenador.' });
  }
  const { data: res } = await supabase.rpc('fbk_claim', { p_ghost: jugador });
  const r = res as Result;
  if (!r?.ok) go('/vincular', { error: r?.error ?? 'No se ha podido vincular tu nombre. Elige otro.' });
  redirect('/');
}

export async function claimRoster(fd: FormData) {
  const jugador = text(fd, 'jugador');
  if (!UUID.test(jugador)) go('/vincular', { error: 'Elige quién eres en la lista.' });
  const supabase = await createClient();
  const { data: res } = await supabase.rpc('fbk_claim', { p_ghost: jugador });
  const r = res as Result;
  if (!r?.ok) go('/vincular', { error: r?.error ?? 'No se ha podido vincular tu nombre. Elige otro.' });
  redirect('/');
}

export async function logout() {
  const supabase = await createClient();
  await supabase.auth.signOut();
  redirect('/entrar');
}
