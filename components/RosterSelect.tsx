type Free = { id: string; name: string; position_label: string | null; role: string };

export const rosterLabel = (x: Free) => `${x.name}${x.role === 'owner' ? ' · creador' : x.role === 'coach' ? ' · entrenador' : x.position_label ? ` · ${x.position_label}` : ''}`;

// Desplegable con los jugadores que todavia nadie ha elegido.
export default function RosterSelect({ list }: { list: Free[] }) {
  return (
    <label className="field">¿Quién eres?
      <select name="jugador" required defaultValue="">
        <option value="" disabled>Elige tu nombre…</option>
        {list.map((x) => (<option key={x.id} value={x.id}>{rosterLabel(x)}</option>))}
      </select>
      <span className="hint">Cuando eliges tu nombre, quedas vinculado a ese jugador. Los nombres ya elegidos desaparecen de la lista.</span>
    </label>
  );
}
