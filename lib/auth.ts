import type { SupabaseClient } from '@supabase/supabase-js';

// Usuario actual comprobando el token en local (sin viajar a Supabase en cada pagina).
export async function currentUser(supabase: SupabaseClient): Promise<{ id: string } | null> {
  try {
    const { data } = await supabase.auth.getClaims();
    const sub = data?.claims?.sub;
    if (sub) return { id: sub };
  } catch {
    // si falla, se usa el metodo clasico
  }
  const { data } = await supabase.auth.getUser();
  return data.user ? { id: data.user.id } : null;
}
