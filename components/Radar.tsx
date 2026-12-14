export type RadarSeries = { name: string; values: (number | null)[]; color: string; dashed?: boolean };

// Grafico de radar generico: n ejes, varias series, escala 0-max.
export default function Radar({
  labels,
  series,
  max = 10,
  title,
}: {
  labels: string[];
  series: RadarSeries[];
  max?: number;
  title: string;
}) {
  const W = 400;
  const H = 340;
  const cx = W / 2;
  const cy = H / 2 + 4;
  const R = 108;
  const n = labels.length;
  const ang = (i: number) => ((-90 + (i * 360) / n) * Math.PI) / 180;
  const pt = (i: number, r: number): [number, number] => [cx + r * Math.cos(ang(i)), cy + r * Math.sin(ang(i))];
  const poly = (vals: (number | null)[]) =>
    vals.map((v, i) => pt(i, (R * (v ?? 0)) / max).map((x) => x.toFixed(1)).join(',')).join(' ');
  const ring = (k: number) => labels.map((_, i) => pt(i, R * k).map((x) => x.toFixed(1)).join(',')).join(' ');

  return (
    <svg viewBox={`0 0 ${W} ${H}`} role="img" aria-label={title} className="radar">
      {[0.25, 0.5, 0.75, 1].map((k) => (
        <polygon key={k} points={ring(k)} className="radar-ring" />
      ))}
      {labels.map((_, i) => {
        const [x, y] = pt(i, R);
        return <line key={i} x1={cx} y1={cy} x2={x} y2={y} className="radar-axis" />;
      })}
      {series.map((s) => (
        <polygon
          key={s.name}
          points={poly(s.values)}
          style={{ fill: s.color, stroke: s.color, strokeDasharray: s.dashed ? '6 5' : undefined }}
          className="radar-shape"
        />
      ))}
      {labels.map((l, i) => {
        const [x, y] = pt(i, R + 16);
        const c = Math.cos(ang(i));
        return (
          <text key={l} x={x} y={y + 4} textAnchor={Math.abs(c) < 0.2 ? 'middle' : c > 0 ? 'start' : 'end'} className="radar-label">
            {l}
          </text>
        );
      })}
    </svg>
  );
}
