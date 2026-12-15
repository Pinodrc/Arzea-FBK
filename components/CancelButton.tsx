'use client';

// Cierra el desplegable (<details>) donde esta el formulario, sin enviar nada.
export default function CancelButton({ label = 'Cancelar' }: { label?: string }) {
  return (
    <button
      type="button"
      className="btn btn-danger btn-sm"
      onClick={(e) => e.currentTarget.closest('details')?.removeAttribute('open')}
    >
      {label}
    </button>
  );
}
