# Arzea FBK

Version de Arzea solo para el equipo **Fondo de bikini**. Al entrar sale el login; en el primer acceso cada persona elige quien es de una lista y queda vinculada a ese jugador.

## Puesta en marcha (una sola vez)

1. Crea un proyecto **nuevo** en Supabase (por ejemplo `arzea-fbk`).
2. En *SQL Editor* pega y ejecuta **todo** el archivo `supabase/fbk_setup.sql` (crea las tablas, el equipo, los jugadores y el creador).
3. En *Authentication → Sign In / Providers → Email* apaga **Confirm email**.
4. Crea el proyecto en Vercel desde este repositorio y define estas variables:
   - `NEXT_PUBLIC_SUPABASE_URL`
   - `NEXT_PUBLIC_SUPABASE_ANON_KEY` (la clave publishable)
   - `NEXT_PUBLIC_SITE_URL` (la direccion de la web)
5. Para que cargue rapido, en Vercel (*Settings → Functions*) elige la region mas cercana a la de Supabase.

## Importante

- `supabase/fbk_setup.sql` y `supabase/migrations/0007_fbk_jugadores.sql` contienen nombres de jugadores: mantén el repositorio **privado**.
- Para dar permisos de entrenador a alguien, despues de que se haya vinculado:
  `update public.memberships set role = 'coach' where user_id = (select id from public.profiles where display_name = 'NOMBRE');`
