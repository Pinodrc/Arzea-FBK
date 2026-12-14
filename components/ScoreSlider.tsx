'use client';

import { useState } from 'react';

// Barra deslizante de 1 a 10 con opcion "No lo se".
export default function ScoreSlider({
  id,
  label,
  low,
  high,
  initial,
}: {
  id: string;
  label: string;
  low: string;
  high: string;
  initial?: number | null;
}) {
  const [unknown, setUnknown] = useState(initial === null);
  const [value, setValue] = useState(typeof initial === 'number' ? initial : 5);
  return (
    <div className="slider">
      <div className="slider-head">
        <b>{label}</b>
        <output aria-live="polite">{unknown ? '—' : value}</output>
      </div>
      <input
        type="range"
        name={`s_${id}`}
        min={1}
        max={10}
        step={1}
        value={value}
        disabled={unknown}
        onChange={(e) => setValue(Number(e.target.value))}
        aria-label={`${label}: de 1 a 10`}
      />
      <details className="mini">
        <summary>¿Qué valoro?</summary>
        <span>1 · {low}</span>
        <span>10 · {high}</span>
      </details>
      <label className="unk">
        <input type="checkbox" name={`u_${id}`} checked={unknown} onChange={(e) => setUnknown(e.target.checked)} /> No lo sé
      </label>
    </div>
  );
}
