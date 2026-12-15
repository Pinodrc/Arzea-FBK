import { redirect } from 'next/navigation';
import { currentUser } from '../lib/auth';
import { createClient } from '../lib/supabase/server';

// Arzea FBK: al entrar va directo al login; con sesion, directo al equipo.
export default async function Inicio() {
  const supabase = await createClient();
  const user = await currentUser(supabase);
  if (!user) redirect('/entrar');
  const { data: ms } = await supabase.from('memberships').select('team_id').eq('user_id', user.id).eq('status', 'active').limit(1);
  const teamId = ((ms ?? [])[0] as { team_id: string } | undefined)?.team_id;
  redirect(teamId ? `/equipos/${teamId}` : '/vincular');
}
