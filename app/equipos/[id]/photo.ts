'use server';

import { revalidatePath } from 'next/cache';
import { createClient } from '../../../lib/supabase/server';
import { UUID } from '../../../lib/util';
import type { Result } from '../../../lib/types';

// Sube la foto de un jugador (la elige el entrenador) y la guarda en su perfil.
export async function uploadPhoto(fd: FormData): Promise<{ ok: boolean; message: string }> {
  const team = String(fd.get('team') ?? '');
  const user = String(fd.get('user') ?? '');
  const file = fd.get('file');
  if (!UUID.test(team) || !UUID.test(user) || !(file instanceof File)) return { ok: false, message: 'Faltan datos.' };
  if (file.size === 0 || file.size > 400_000) return { ok: false, message: 'La foto es demasiado grande.' };
  const supabase = await createClient();
  const path = `${user}/${Date.now()}.jpg`;
  const up = await supabase.storage.from('player-photos').upload(path, file, { contentType: 'image/jpeg', upsert: false });
  if (up.error) return { ok: false, message: 'No se ha podido subir la foto. Comprueba que se ejecutó el SQL de fotos.' };
  const { data: pub } = supabase.storage.from('player-photos').getPublicUrl(path);
  const { data, error } = await supabase.rpc('set_player_photo', { p_user: user, p_url: pub.publicUrl });
  const r = data as Result;
  if (error || !r?.ok) return { ok: false, message: r?.error ?? 'No se ha podido guardar la foto.' };
  revalidatePath(`/equipos/${team}`);
  return { ok: true, message: 'Foto guardada ✓' };
}
