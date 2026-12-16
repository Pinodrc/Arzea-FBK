export type LinePoint = { label: string; value: number; flag?: 'up' | 'down' | 'same' | null; group?: string };

const fmt = (n: number) => n.toFixed(1).replace('.', ',');
const COLORS: Record<string, string> = { ida: '#1864ab', vuelta: '#c98a00', suelta: '#868e96' };
const NAMES: Record<string, string> = { ida: 'ida', vuelta: 'vuelta', suelta: 'suelta' };
export const groupColor = (g?: string) => (g && COLORS[g]) || '#1864ab';

// Grafica de linea (escala 1-10). Cada punto es una jornada; las jornadas se agrupan por vuelta,
// cada grupo con su color y su propia media. Triangulo verde: por encima de la media de su grupo; rojo invertido: por debajo.
export default function LineChart({
  title,
  points,
  mean = null,
  means = [],
}: {
  title: string;
  points: LinePoint[];
  mean?: number | null;
  means?: { group: string; value: number }[];
}) {
  const W = 400, H = 230, L = 34, R = 16, T = 22, B = 34;
  const x = (i: number) => (points.length === 1 ? (L + W - R) / 2 : L + (i * (W - L - R)) / (points.length - 1));
  const y = (v: number) => T + ((10 - v) * (H - T - B)) / 9;
  const groups = Array.from(new Set(points.map((p) => p.group ?? '')));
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
      {means.map((m) => {
        const idx = points.map((p, i) => (p.group === m.group ? i : -1)).filter((i) => i >= 0);
        if (idx.length === 0) return null;
        const x1 = Math.max(L, x(idx[0]) - 10), x2 = Math.min(W - R, x(idx[idx.length - 1]) + 10);
        const c = groupColor(m.group);
        return (
          <g key={m.group}>
            <line x1={x1} x2={x2} y1={y(m.value)} y2={y(m.value)} stroke={c} strokeWidth={1.6} strokeDasharray="5 4" />
            <text x={x2} y={y(m.value) - 5} textAnchor="end" className="lc-meanlabel" fill={c}>media {NAMES[m.group] ?? m.group} {fmt(m.value)}</text>
          </g>
        );
      })}
      {groups.map((g) => {
        const line = points.map((p, i) => ((p.group ?? '') === g ? `${x(i).toFixed(1)},${y(p.value).toFixed(1)}` : null)).filter(Boolean).join(' ');
        return <polyline key={g || 'x'} points={line} className="lc-line" style={{ stroke: groupColor(g || undefined) }} />;
      })}
      {points.map((p, i) => {
        const cx = x(i), cy = y(p.value);
        const mark =
          p.flag === 'up' ? <polygon points={`${cx},${cy - 9} ${cx - 8},${cy + 5} ${cx + 8},${cy + 5}`} fill="#1e8e3e" /> :
          p.flag === 'down' ? <polygon points={`${cx},${cy + 9} ${cx - 8},${cy - 5} ${cx + 8},${cy - 5}`} fill="#d93025" /> :
          <circle cx={cx} cy={cy} r={5} fill={p.flag === 'same' ? '#868e96' : groupColor(p.group)} />;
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
