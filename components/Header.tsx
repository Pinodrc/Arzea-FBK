import Link from 'next/link';
import { createClient } from '../lib/supabase/server';
import { logout } from '../app/auth/actions';

export default async function Header() {
  let signedIn = false;
  try {
    const supabase = await createClient();
    const { data } = await supabase.auth.getUser();
    signedIn = !!data.user;
  } catch {
    signedIn = false;
  }
  return (
    <header className="site-header">
      <div className="wrap bar">
        <Link href="/" className="brand" aria-label="Arzea, inicio">
          {/* eslint-disable-next-line @next/next/no-img-element */}
          <img src="/logo.png" alt="" width={40} height={40} />
          <span>Arzea · Fondo de bikini</span>
        </Link>
        <nav className="nav" aria-label="Principal">
          {signedIn && (
            <form action={logout}>
              <button className="btn btn-sm btn-blue" type="submit">Salir</button>
            </form>
          )}
        </nav>
      </div>
    </header>
  );
}
