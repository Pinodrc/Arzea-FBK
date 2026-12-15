import { redirect } from 'next/navigation';
import Notices from '../../components/Notices';
import RosterSelect from '../../components/RosterSelect';
import { currentUser } from '../../lib/auth';
import { createClient } from '../../lib/supabase/server';
import { claimRoster } from '../auth/actions';

export const metadata = { title: 'Elige quién eres' };

export default async function Vincular({ searchParams }: { searchParams: Promise<Record<string, string | undefined>> }) {
  const sp = await searchParams;
  const supabase = await createClient();
  const user = await currentUser(supabase);
  if (!user) redirect('/entrar');
  const { data: ms } = await supabase.from('memberships').select('team_id').eq('user_id', user.id).eq('status', 'active').limit(1);
  const teamId = ((ms ?? [])[0] as { team_id: string } | undefined)?.team_id;
  if (teamId) redirect(`/equipos/${teamId}`);
  const free = ((await supabase.rpc('fbk_roster_free')).data ?? []) as { id: string; name: string; position_label: string | null; role: string }[];
  return (
    <div className="wrap">
      <div className="auth card">
        <h1 style={{ fontSize: '1.8rem' }}>¿Quién eres?</h1>
        <p className="muted" style={{ marginTop: 0 }}>Fondo de bikini</p>
        <Notices error={sp.error} aviso={sp.aviso} />
        {free.length > 0 ? (
          <form action={claimRoster}>
            <RosterSelect list={free} />
            <button className="btn" type="submit" style={{ width: '100%' }}>Vincular mi nombre</button>
          </form>
        ) : (
          <p className="notice notice-error">Ya no queda ningún jugador libre. Si te equivocaste de nombre, díselo al entrenador.</p>
        )}
      </div>
    </div>
  );
}
