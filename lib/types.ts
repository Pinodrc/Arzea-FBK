export type Position = { key: string; label: string; plural: string; sort: number; axis_template: string };
export type Axis = { template_key: string; sort: number; key: string; label: string; low: string; high: string };
export type Member = {
  user_id: string;
  role: 'coach' | 'player';
  status: 'pending' | 'active' | 'rejected';
  position: string | null;
  is_owner?: boolean;
  profiles: { display_name: string; is_ghost?: boolean; photo_url?: string | null } | null;
};
export type Result = { ok: boolean; error?: string; [k: string]: unknown } | null;
export type FormState = { ok: boolean; message: string } | null;
export type Round = { id: string; number: number; name: string; status: 'open' | 'closed'; kind: 'peer' | 'self'; phase: 'ida' | 'vuelta' | 'suelta'; stage: string | null; matchday: number | null };
export type RoundResult = {
  user_id: string;
  name: string;
  position: string | null;
  template: string;
  n: number;
  scores: Record<string, number> | null;
};
