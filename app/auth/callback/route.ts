import { NextResponse } from 'next/server';
import { createClient } from '../../../lib/supabase/server';

export async function GET(request: Request) {
  const url = new URL(request.url);
  const code = url.searchParams.get('code');
  if (code) {
    const supabase = await createClient();
    const { error } = await supabase.auth.exchangeCodeForSession(code);
    if (!error) return NextResponse.redirect(new URL('/equipos', url.origin));
  }
  const to = new URL('/entrar', url.origin);
  to.searchParams.set('error', 'El enlace no es válido o ha caducado.');
  return NextResponse.redirect(to);
}
