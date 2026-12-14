import { redirect } from 'next/navigation';

export const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
export const text = (fd: FormData, k: string) => String(fd.get(k) ?? '').trim();

export function initials(name: string) {
  const w = name.trim().split(/\s+/).filter(Boolean);
  return ((w[0]?.[0] ?? '?') + (w.length > 1 ? w[w.length - 1][0] : '')).toUpperCase();
}

export function formatCode(code: string | null | undefined) {
  return code ? `${code.slice(0, 5)}-${code.slice(5)}` : '';
}

export function go(path: string, params: Record<string, string>): never {
  const q = new URLSearchParams(params).toString();
  redirect(q ? `${path}${path.includes('?') ? '&' : '?'}${q}` : path);
}
