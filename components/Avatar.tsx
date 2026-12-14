import { initials } from '../lib/util';

export default function Avatar({ name, position }: { name: string; position?: string | null }) {
  return (
    <span className="avatar" data-pos={position ?? 'none'} aria-hidden="true">
      {initials(name)}
    </span>
  );
}
