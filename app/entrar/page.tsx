import Link from 'next/link';
import { redirect } from 'next/navigation';
import Notices from '../../components/Notices';
import RosterSelect from '../../components/RosterSelect';
import { currentUser } from '../../lib/auth';
import { createClient } from '../../lib/supabase/server';
import { login, signup } from '../auth/actions';

export const metadata = { title: 'Entrar' };

export default async function Entrar({ searchParams }: { searchParams: Promise<Record<string, string | undefined>> }) {
  const sp = await searchParams;
  const supabase = await createClient();
  if (await currentUser(supabase)) redirect('/');
  const registro = sp.modo === 'registro';
  const free = registro ? ((await supabase.rpc('fbk_roster_free')).data ?? []) as { id: string; name: string; position_label: string | null; role: string }[] : [];

  return (
    <div className="wrap">
      <div className="auth card">
        <h1 style={{ fontSize: '1.8rem' }}>{registro ? 'Primera vez' : 'Entrar'}</h1>
        <p className="muted" style={{ marginTop: 0 }}>Fondo de bikini</p>
        <Notices error={sp.error} aviso={sp.aviso} />
        {registro ? (
          <form action={signup}>
            {free.length > 0 ? <RosterSelect list={free} /> : <p className="notice notice-error">Ya no queda ningún jugador libre en la lista. Si te equivocaste de nombre, díselo al entrenador.</p>}
            <label className="field">Correo
              <input type="email" name="email" autoComplete="email" required />
            </label>
            <label className="field">Contraseña
              <input type="password" name="password" autoComplete="new-password" minLength={8} required />
              <span className="hint">Mínimo 8 caracteres. Apúntala: no hay recuperación de contraseña todavía.</span>
            </label>
            <label className="check">
              <input type="checkbox" name="acepto" required />
              <span>He leído el <Link href="/privacidad">aviso de privacidad</Link> y acepto que se guarden mis datos para usar la web.</span>
            </label>
            <button className="btn" type="submit" style={{ width: '100%' }} disabled={free.length === 0}>Crear mi cuenta</button>
            <p className="muted small" style={{ marginTop: 16 }}>¿Ya tienes cuenta? <Link href="/entrar">Entrar</Link></p>
          </form>
        ) : (
          <>
            <form action={login}>
              <label className="field">Correo
                <input type="email" name="email" autoComplete="email" required />
              </label>
              <label className="field">Contraseña
                <input type="password" name="password" autoComplete="current-password" required />
              </label>
              <button className="btn" type="submit" style={{ width: '100%' }}>Entrar</button>
            </form>
            <p className="muted small" style={{ marginTop: 16 }}>
              ¿Primera vez? <Link href="/entrar?modo=registro">Elige quién eres y crea tu cuenta</Link>
            </p>
          </>
        )}
      </div>
    </div>
  );
}
