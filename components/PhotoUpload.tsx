'use client';

import { useState } from 'react';
import { uploadPhoto } from '../app/equipos/[id]/photo';

// Recorta la foto a un cuadrado de 256 px y la convierte a JPG ligero antes de subirla.
async function toSquareJpeg(file: File): Promise<Blob> {
  const bmp = await createImageBitmap(file);
  const size = 256;
  const canvas = document.createElement('canvas');
  canvas.width = size;
  canvas.height = size;
  const ctx = canvas.getContext('2d');
  if (!ctx) throw new Error('canvas');
  const s = Math.min(bmp.width, bmp.height);
  ctx.drawImage(bmp, (bmp.width - s) / 2, (bmp.height - s) / 2, s, s, 0, 0, size, size);
  return new Promise((resolve, reject) => canvas.toBlob((b) => (b ? resolve(b) : reject(new Error('blob'))), 'image/jpeg', 0.85));
}

export default function PhotoUpload({ team, user }: { team: string; user: string }) {
  const [busy, setBusy] = useState(false);
  const [msg, setMsg] = useState<{ ok: boolean; text: string } | null>(null);

  async function onPick(e: React.ChangeEvent<HTMLInputElement>) {
    const input = e.target;
    const f = input.files?.[0];
    if (!f) return;
    setBusy(true);
    setMsg(null);
    try {
      const blob = await toSquareJpeg(f);
      const fd = new FormData();
      fd.set('team', team);
      fd.set('user', user);
      fd.set('file', new File([blob], 'foto.jpg', { type: 'image/jpeg' }));
      const r = await uploadPhoto(fd);
      setMsg({ ok: r.ok, text: r.message });
    } catch {
      setMsg({ ok: false, text: 'No se ha podido procesar esa imagen.' });
    }
    setBusy(false);
    input.value = '';
  }

  return (
    <div>
      <input type="file" accept="image/*" onChange={onPick} disabled={busy} aria-label="Elegir foto" />
      {busy && <p className="muted small" style={{ margin: '4px 0 0' }}>Subiendo…</p>}
      {msg && <p className={`form-msg ${msg.ok ? 'ok' : 'err'}`} role={msg.ok ? 'status' : 'alert'}>{msg.text}</p>}
    </div>
  );
}
