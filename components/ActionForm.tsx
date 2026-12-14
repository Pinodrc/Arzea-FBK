'use client';

import { useActionState } from 'react';
import type { FormState } from '../lib/types';

// Formulario que ejecuta una accion del servidor sin recargar la pagina:
// solo se actualiza lo que cambia y el mensaje sale junto al boton.
export default function ActionForm({
  action,
  className,
  children,
}: {
  action: (prev: FormState, fd: FormData) => Promise<FormState>;
  className?: string;
  children: React.ReactNode;
}) {
  const [state, formAction, pending] = useActionState(action, null);
  return (
    <form action={formAction} className={className} aria-busy={pending}>
      <fieldset disabled={pending} className="bare">{children}</fieldset>
      {state?.message ? (
        <p className={`form-msg ${state.ok ? 'ok' : 'err'}`} role={state.ok ? 'status' : 'alert'}>{state.message}</p>
      ) : null}
    </form>
  );
}
