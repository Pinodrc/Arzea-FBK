export type LinePoint = { label: string; value: number; flag?: 'up' | 'down' | 'same' | null };

const fmt = (n: number) => n.toFixed(1).replace('.', ',');

// Grafica de linea (escala 1-10) con triangulos: verde arriba, rojo invertido abajo, gris si esta en la media.
export default function LineChart({ title, points, mean = null }: { title: string; points: LinePoint[]; mean?: number | null }) {
  const W = 400, H = 230, L = 34, R = 16, T = 22, B = 34;
  const x = (i: number) => (points.length === 1 ? (L + W - R) / 2 : L + (i * (W - L - R)) / (points.length - 1));
  const y = (v: number) => T + ((10 - v) * (H - T - B)) / 9;
  const line = points.map((p, i) => `${x(i).toFixed(1)},${y(p.value).toFixed(1)}`).join(' ');
  return (
    <svg viewBox={`0 0 ${W} ${H}`} role="img" aria-label={title} className="linechart">
      {[2, 4, 6, 8, 10].map((g) => (
        <g key={g}>
          <line x1={L} x2={W - R} y1={y(g)} y2={y(g)} className="lc-grid" />
          <text x={L - 6} y={y(g) + 4} textAnchor="end" className="lc-tick">{g}</text>
        </g>
      ))}
      {mean !== null && (
        <g>
          <line x1={L} x2={W - R} y1={y(mean)} y2={y(mean)} className="lc-mean" />
          <text x={W - R} y={y(mean) - 5} textAnchor="end" className="lc-meanlabel">media {fmt(mean)}</text>
        </g>
      )}
      <polyline points={line} className="lc-line" />
      {points.map((p, i) => {
        const cx = x(i), cy = y(p.value);
        const mark =
          p.flag === 'up' ? <polygon points={`${cx},${cy - 9} ${cx - 8},${cy + 5} ${cx + 8},${cy + 5}`} fill="#1e8e3e" /> :
          p.flag === 'down' ? <polygon points={`${cx},${cy + 9} ${cx - 8},${cy - 5} ${cx + 8},${cy - 5}`} fill="#d93025" /> :
          <circle cx={cx} cy={cy} r={5} fill={p.flag === 'same' ? '#868e96' : '#1864ab'} />;
        return (
          <g key={i}>
            {mark}
            <text x={cx} y={cy - 14} textAnchor="middle" className="lc-val">{fmt(p.value)}</text>
            <text x={cx} y={H - 12} textAnchor="middle" className="lc-tick">{p.label}</text>
          </g>
        );
      })}
    </svg>
  );
}
