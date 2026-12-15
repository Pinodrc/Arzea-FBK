import { initials } from '../lib/util';

export default function Avatar({ name, position, photo }: { name: string; position?: string | null; photo?: string | null }) {
  return (
    <span className="avatar" data-pos={position ?? 'none'} aria-hidden="true">
      {photo ? (
        // eslint-disable-next-line @next/next/no-img-element
        <img src={photo} alt="" />
      ) : (
        initials(name)
      )}
    </span>
  );
}
