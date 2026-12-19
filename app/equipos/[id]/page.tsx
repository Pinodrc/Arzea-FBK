import Link from 'next/link';
import { notFound, redirect } from 'next/navigation';
import ActionForm from '../../../components/ActionForm';
import CancelButton from '../../../components/CancelButton';
import Avatar from '../../../components/Avatar';
import PhotoUpload from '../../../components/PhotoUpload';
import Notices from '../../../components/Notices';
import LineChart, { groupColor } from '../../../components/LineChart';
import Radar from '../../../components/Radar';
import ScoreSlider from '../../../components/ScoreSlider';
import { currentUser } from '../../../lib/auth';
import { createClient } from '../../../lib/supabase/server';
import { UUID } from '../../../lib/util';
import type { Axis, Member, Position, Round, RoundResult } from '../../../lib/types';
import { addPlayer, changePosition, classifyRound, closeRound, createNotice, deleteNotice, openRound, renameRound, saveVote, setAttendance, setCoach, setCompare, setPhases, unlinkMember } from './actions';

type SP = Record<string, string | undefined>;

export default async function Equipo({ params, searchParams }: { params: Promise<{ id: string }>; searchParams: Promise<SP> }) {
  const { id } = await params;
  const sp = await searchParams;
  if (!UUID.test(id)) notFound();

  const supabase = await createClient();
  const user = await currentUser(supabase);
  if (!user) redirect(`/entrar?next=/equipos/${id}`);
  const auth = { user };

  const [{ data: team }, { data: m }, { data: p }] = await Promise.all([
    supabase.from('teams').select('id,name,created_by').eq('id', id).maybeSingle(),
    supabase.from('memberships').select('user_id,role,status,position,is_owner,profiles(display_name,is_ghost,photo_url)').eq('team_id', id),
    supabase.from('positions').select('key,label,plural,sort,axis_template').order('sort'),
  ]);
  if (!team) notFound();
  const members = (m ?? []) as unknown as Member[];
  const positions = (p ?? []) as Position[];
  const me = members.find((x) => x.user_id === auth.user!.id);

  if (!me || me.status !== 'active') {
    return (
      <div className="wrap" style={{ paddingTop: 28 }}>
        <h1 style={{ fontSize: '2rem' }}>{team.name}</h1>
        <p className="notice notice-ok">
          {me?.status === 'rejected' ? 'El entrenador ha rechazado tu solicitud.' : 'Tu solicitud está pendiente: el entrenador tiene que aprobarla.'}
        </p>
        <Link href="/equipos">Volver a mis equipos</Link>
      </div>
    );
  }

  const myId = auth.user.id;
  const isOwner = !!me.is_owner;
  const isCoach = me.role === 'coach';
  const isAdmin = isCoach || isOwner;
  const isPlayer = me.role === 'player';
  const posRank = (k: string | null) => { const i = positions.findIndex((x) => x.key === k); return i === -1 ? 99 : i; };
  const byPos = (a: Member, b: Member) => posRank(a.position) - posRank(b.position) || (a.profiles?.display_name ?? '').localeCompare(b.profiles?.display_name ?? '', 'es');
  const active = members.filter((x) => x.status === 'active').sort(byPos);
  const photoOf = (uid: string) => members.find((x) => x.user_id === uid)?.profiles?.photo_url ?? null;
  const pending = members.filter((x) => x.status === 'pending');
  const { data: rd } = await supabase.from('rounds').select('id,number,name,status,kind,phase,stage,matchday').eq('team_id', id).order('number', { ascending: false });
  const rounds = (rd ?? []) as Round[];
  const openPeer = rounds.find((r) => r.status === 'open' && r.kind === 'peer') ?? null;
  const openSelf = rounds.find((r) => r.status === 'open' && r.kind === 'self') ?? null;
  const closedRounds = rounds.filter((r) => r.status === 'closed');
  const openIds = rounds.filter((r) => r.status === 'open').map((r) => r.id);
  const none = Promise.resolve({ data: [] as unknown[] });
  const [{ data: pd }, { data: mv }, { data: mpd }, { data: vpd }, { data: nd }, { data: ad }] = await Promise.all([
    openIds.length ? supabase.from('round_participants').select('round_id,user_id').in('round_id', openIds) : none,
    openIds.length ? supabase.from('round_votes').select('round_id,target_id,scores').in('round_id', openIds) : none,
    supabase.from('round_participants').select('round_id').eq('user_id', myId).limit(1),
    supabase.from('teams').select('visible_phases,allow_compare').eq('id', id).maybeSingle(),
    supabase.from('match_notices').select('id,matchday,rival,starts_at,place,place_url,notes').eq('team_id', id).order('starts_at', { ascending: false }).limit(30),
    supabase.from('match_attendance').select('notice_id,user_id,status'),
  ]);
  const visiblePhases: string[] = (vpd as { visible_phases?: string[] } | null)?.visible_phases ?? ['ida', 'vuelta', 'suelta'];
  const allowCompare: boolean = (vpd as { allow_compare?: boolean } | null)?.allow_compare ?? true;
  type Notice = { id: string; matchday: number | null; rival: string; starts_at: string; place: string; place_url: string; notes: string };
  const notices = (nd ?? []) as Notice[];
  const attendance = (ad ?? []) as { notice_id: string; user_id: string; status: 'yes' | 'no' }[];
  const nowMs = new Date().getTime();
  const isPast = (n: Notice) => new Date(n.starts_at).getTime() < nowMs - 12 * 3600 * 1000;
  const currentNotice = notices.filter((n) => !isPast(n)).sort((x, y) => x.starts_at.localeCompare(y.starts_at))[0] ?? null;
  const myAtt = currentNotice ? (attendance.find((x) => x.notice_id === currentNotice.id && x.user_id === myId)?.status ?? null) : null;
  let noticeCounts: { yes: number; no: number; total: number } | null = null;
  if (currentNotice) {
    const { data: nc } = await supabase.rpc('notice_counts', { p_notice: currentNotice.id });
    const c = nc as { ok: boolean; yes?: number; no?: number; total?: number } | null;
    if (c?.ok) noticeCounts = { yes: c.yes ?? 0, no: c.no ?? 0, total: c.total ?? 0 };
  }
  const fmtDate = (iso: string) => new Intl.DateTimeFormat('es-ES', { timeZone: 'Europe/Madrid', weekday: 'long', day: 'numeric', month: 'long', hour: '2-digit', minute: '2-digit' }).format(new Date(iso));
  const fmtShort = (iso: string) => new Intl.DateTimeFormat('es-ES', { timeZone: 'Europe/Madrid', weekday: 'short', day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit' }).format(new Date(iso));
  const safeUrl = (u: string) => (/^https?:\/\/\S+$/i.test(u) ? u : null);
  const noticeTitle = (n: Notice) => `${n.matchday ? `Jornada ${n.matchday}` : 'Aviso'}${n.rival ? ` · vs ${n.rival}` : ''}`;
  const partsOf: Record<string, string[]> = {};
  for (const x of (pd ?? []) as { round_id: string; user_id: string }[]) {
    if (!partsOf[x.round_id]) partsOf[x.round_id] = [];
    partsOf[x.round_id].push(x.user_id);
  }
  const votesOf: Record<string, Record<string, Record<string, number | null>>> = {};
  for (const v of (mv ?? []) as { round_id: string; target_id: string; scores: Record<string, number | null> }[]) {
    if (!votesOf[v.round_id]) votesOf[v.round_id] = {};
    votesOf[v.round_id][v.target_id] = v.scores;
  }
  const legacyIds = active.filter((x) => x.role === 'player').map((x) => x.user_id);
  const peerParts = openPeer ? (partsOf[openPeer.id]?.length ? partsOf[openPeer.id] : legacyIds) : [];
  const selfParts = openSelf ? (partsOf[openSelf.id] ?? []) : [];
  const inPeer = peerParts.includes(myId);
  const inSelf = selfParts.includes(myId);
  const targets = active.filter((x) => peerParts.includes(x.user_id) && x.user_id !== myId);
  const hasSelfHistory = (mpd ?? []).length > 0;
  const peerDone = !!openPeer && inPeer && targets.every((t) => !!votesOf[openPeer.id]?.[t.user_id]);
  const selfDone = !!openSelf && inSelf && !!votesOf[openSelf.id]?.[myId];
  const kindName = (k: string) => (k === 'self' ? 'Autoevaluación' : 'General');
  const phaseTag = (r: Round) => (r.kind === 'self' && r.phase !== 'suelta' ? ` (${r.phase})` : '');
  const STAGE_NAMES: Record<string, string> = { ida_inicio: '1.ª vuelta, principio', ida_medio: '1.ª vuelta, mitad', ida_final: '1.ª vuelta, final', vuelta_inicio: '2.ª vuelta, principio', vuelta_medio: '2.ª vuelta, mitad', vuelta_final: '2.ª vuelta, final', suelta: 'suelta' };
  const stageTag = (r: Round) => (r.kind === 'peer' && r.stage ? ` (${STAGE_NAMES[r.stage] ?? r.stage})` : '');
  const mdTag = (r: Round) => (r.kind === 'self' && r.matchday ? ` · J${r.matchday}` : '');
  const roundLabel = (r: Round) => `${kindName(r.kind)} ${r.number}${phaseTag(r)}${stageTag(r)}${mdTag(r)}${r.name ? ` · ${r.name}` : ''}`;
  const resLabel = (r: Round) => (r.status === 'open' ? `${roundLabel(r)} (provisional)` : roundLabel(r));
  type Prog = { ok: boolean; done?: number; total?: number } | null;
  const fmt = (n: number) => n.toFixed(1).replace('.', ',');
  const canVote = isPlayer || inPeer || inSelf;
  const canMedias = isPlayer || hasSelfHistory;
  const allowed = ['plantilla', 'ejes', 'club'].concat(canVote ? ['votar'] : [], canMedias ? ['medias'] : [], isAdmin ? ['gestion', 'jugador', 'avisos'] : []);
  const pendingCount = (openPeer && inPeer && !peerDone ? 1 : 0) + (openSelf && inSelf && !selfDone ? 1 : 0);
  const pending_vote = (!!openPeer && inPeer && !peerDone) || (!!openSelf && inSelf && !selfDone);
  const view = sp.v && allowed.includes(sp.v) ? sp.v : pending_vote ? 'votar' : 'plantilla';
  const nameOf = (x: Member) => x.profiles?.display_name || 'Sin nombre';
  const tab = (v: string, label: string, badge = 0) => (
    <Link href={`/equipos/${id}?v=${v}`} aria-current={view === v ? 'page' : undefined}>
      {badge > 0 && <span className={`dot${badge > 1 ? ' num' : ''}`} title={`${badge} pendiente${badge > 1 ? 's' : ''}`}>{badge > 1 ? badge : ''}</span>}
      {label}
    </Link>
  );
  const posSelect = (name: string, value: string | null, empty: string) => (
    <select name={name} defaultValue={value ?? ''} aria-label="Posición">
      <option value="">{empty}</option>
      {positions.map((x) => (<option key={x.key} value={x.key}>{x.label}</option>))}
    </select>
  );

  let body: React.ReactNode;

  if (view === 'plantilla') {
    const groups = [...positions.map((x) => ({ key: x.key, title: x.plural })), { key: 'none', title: 'Sin posición asignada' }];
    body = (
      <>
        {groups.map((g) => {
          const list = active.filter((x) => (g.key === 'none' ? !x.position : x.position === g.key));
          if (!list.length) return null;
          return (
            <section key={g.key} className="group" data-pos={g.key}>
              <h3>{g.title} · {list.length}</h3>
              <div className="card" style={{ padding: '4px 16px' }}>
                {list.map((x) => (
                  <div className="row" key={x.user_id}>
                    <Avatar name={nameOf(x)} position={x.position} photo={x.profiles?.photo_url} />
                    <span className="grow"><b>{nameOf(x)}</b>{x.user_id === auth.user!.id ? ' (tú)' : ''}</span>
                    {x.is_owner ? <span className="chip chip-plain">Creador</span> : x.role === 'coach' ? <span className="chip chip-plain">Entrenador</span> : null}
                    {x.profiles?.is_ghost && <span className="chip chip-plain">Aún no ha entrado</span>}
                    {isAdmin && (
                      <Link className="btn btn-ghost btn-sm" href={`/equipos/${id}?v=jugador&u=${x.user_id}`}>Ver medias</Link>
                    )}
                  </div>
                ))}
              </div>
            </section>
          );
        })}
        <p className="muted small">{active.length} {active.length === 1 ? 'persona' : 'personas'} en la plantilla.</p>
      </>
    );
  } else if (view === 'ejes') {
    const [{ data: ax }, { data: tp }] = await Promise.all([
      supabase.from('axes').select('template_key,sort,key,label,low,high').order('sort'),
      supabase.from('axis_templates').select('key,name'),
    ]);
    const axes = (ax ?? []) as Axis[];
    const templates = (tp ?? []) as { key: string; name: string }[];
    body = (
      <div className="grid grid-2">
        {templates.sort((a, b) => a.key.localeCompare(b.key)).map((t) => {
          const list = axes.filter((a) => a.template_key === t.key);
          const used = positions.filter((x) => x.axis_template === t.key).map((x) => x.plural).join(', ');
          return (
            <section key={t.key} className="card">
              <h2 style={{ fontSize: '1.3rem' }}>{t.name}</h2>
              <p className="muted small">Para: {used}</p>
              <Radar title={`Habilidades de ${t.name}`} labels={list.map((a) => a.label)} series={[]} />
              <ul className="axis-list">
                {list.map((a) => (
                  <li key={a.key}>
                    <details className="axis-detail">
                      <summary>{a.label}</summary>
                      <span className="lo">1 · {a.low}</span>
                      <span className="hi">10 · {a.high}</span>
                    </details>
                  </li>
                ))}
              </ul>
            </section>
          );
        })}
      </div>
    );
  } else if (view === 'votar') {
    const { data: ax } = await supabase.from('axes').select('template_key,sort,key,label,low,high').order('sort');
    const axes = (ax ?? []) as Axis[];
    const k = sp.k === 'self' ? 'self' : sp.k === 'general' ? 'general' : null;
    const back = <p style={{ margin: '0 0 14px' }}><Link className="btn btn-ghost btn-sm" href={`/equipos/${id}?v=votar`}>← Ver todas las encuestas</Link></p>;
    const sliders = (tpl: string, saved?: Record<string, number | null>) =>
      axes.filter((a) => a.template_key === tpl).map((a) => (
        <ScoreSlider key={a.key} id={a.key} label={a.label} low={a.low} high={a.high} initial={saved ? (saved[a.key] ?? null) : undefined} />
      ));
    const axisKeys = (tpl: string) => axes.filter((a) => a.template_key === tpl).map((a) => a.key).join(',');
    if (k === null) {
      body = (
        <>
          <p className="muted">Elige qué encuesta quieres hacer.</p>
          <div className="option-grid">
            <section className="card option-card">
              <h2>General</h2>
              <p className="muted">Todos votan a sus compañeros: puntúas a cada uno del 1 al 10. Los votos son secretos y solo se ven las medias.</p>
              {openPeer && !inPeer ? (
                <p className="muted small" style={{ margin: 0 }}>Esta vez no estás en la lista: tu entrenador no te marcó.</p>
              ) : openPeer ? (
                <>
                  <p className="small"><b>{peerDone ? '✓ Ya has votado a todos' : 'Abierta: te falta votar'}</b></p>
                  <Link className="btn btn-sm" href={`/equipos/${id}?v=votar&k=general`}>{peerDone ? 'Revisar mis votos' : 'Votar ahora'}</Link>{' '}
                  {peerDone && <Link className="btn btn-ghost btn-sm" href={`/equipos/${id}?v=club`}>Ver resultados provisionales</Link>}
                </>
              ) : (<p className="muted small" style={{ margin: 0 }}>Ahora mismo no hay ninguna abierta.</p>)}
            </section>
            <section className="card option-card">
              <h2>Autoevaluación</h2>
              <p className="muted">Te valoras a ti mismo con las mismas barras, tras un partido que hayas jugado. <span className="lock">🔒 Solo tú y tu entrenador</span></p>
              {openSelf && inSelf ? (
                <>
                  <p className="small"><b>{selfDone ? '✓ Ya te has valorado' : 'Abierta: te falta valorarte'}</b></p>
                  <Link className="btn btn-sm" href={`/equipos/${id}?v=votar&k=self`}>{selfDone ? 'Revisar mi autoevaluación' : 'Valorarme ahora'}</Link>
                </>
              ) : openSelf ? (
                <p className="muted small" style={{ margin: 0 }}>Esta vez no te toca: el entrenador no te marcó entre quienes jugaron el partido.</p>
              ) : (<p className="muted small" style={{ margin: 0 }}>Ahora mismo no hay ninguna abierta.</p>)}
            </section>
          </div>
        </>
      );
    } else if (k === 'general') {
      if (!openPeer) {
        body = (<>{back}<div className="card"><p className="muted" style={{ margin: 0 }}>No hay ninguna encuesta general abierta ahora mismo.</p></div></>);
      } else if (!inPeer) {
        body = (<>{back}<div className="card"><p className="muted" style={{ margin: 0 }}>Esta encuesta es solo para las personas que marcó tu entrenador, y tú no estás en la lista.</p></div></>);
      } else {
        const { data: prog } = await supabase.rpc('round_progress', { p_round: openPeer.id });
        const pr = prog as { ok: boolean; total?: number; done?: number } | null;
        const doneCount = targets.filter((t) => !!votesOf[openPeer.id]?.[t.user_id]).length;
        body = (
          <>
            {back}
            <section className="card" style={{ marginBottom: 16 }}>
              <h2 style={{ fontSize: '1.3rem' }}>{roundLabel(openPeer)}</h2>
              <p className="muted">Puntúa a cada compañero del 1 al 10 con las barras. El voto es secreto: nadie ve lo que pones, ni siquiera el entrenador. Puedes cambiarlo hasta que se cierre la encuesta.</p>
              <p style={{ margin: 0 }}><b>Has votado a {doneCount} de {targets.length} compañeros.</b>{pr?.ok ? ` Han terminado ${pr.done} de ${pr.total} jugadores.` : ''}</p>
              {peerDone && (<p style={{ margin: '12px 0 0' }}><Link className="btn btn-sm" href={`/equipos/${id}?v=club`}>Ver resultados provisionales</Link></p>)}
            </section>
            {targets.length === 0 && <p className="muted">Todavía no hay compañeros a los que votar.</p>}
            {targets.map((t) => {
              const tpl = positions.find((x) => x.key === t.position)?.axis_template ?? 'campo';
              const saved = votesOf[openPeer.id]?.[t.user_id];
              return (
                <details key={t.user_id} className="card vote-card axis-detail" open={!saved}>
                  <summary>
                    <span className="vc-sum">
                      <Avatar name={nameOf(t)} position={t.position} photo={t.profiles?.photo_url} />
                      <b>{nameOf(t)}</b>
                      {saved ? <span className="vote-done">✓ Votado</span> : <span className="muted small">Pendiente</span>}
                    </span>
                  </summary>
                  <ActionForm action={saveVote}>
                    <input type="hidden" name="team" value={id} />
                    <input type="hidden" name="round" value={openPeer.id} />
                    <input type="hidden" name="target" value={t.user_id} />
                    <input type="hidden" name="axes" value={axisKeys(tpl)} />
                    {sliders(tpl, saved)}
                    <button className="btn btn-sm" type="submit" style={{ marginTop: 8 }}>{saved ? 'Actualizar voto' : 'Guardar voto'}</button>
                  </ActionForm>
                </details>
              );
            })}
          </>
        );
      }
    } else {
      if (!openSelf) {
        body = (<>{back}<div className="card"><p className="muted" style={{ margin: 0 }}>No hay ninguna autoevaluación abierta ahora mismo.</p></div></>);
      } else if (!inSelf) {
        body = (<>{back}<div className="card"><p className="muted" style={{ margin: 0 }}>Esta autoevaluación es solo para quienes jugaron el partido, y tu entrenador no te marcó.</p></div></>);
      } else {
        const tpl = positions.find((x) => x.key === me.position)?.axis_template ?? 'campo';
        const saved = votesOf[openSelf.id]?.[auth.user!.id];
        body = (
          <>
            {back}
            <section className="card">
              <h2 style={{ fontSize: '1.3rem' }}>{roundLabel(openSelf)}</h2>
              <p className="muted">Valórate del 1 al 10 en cada habilidad, con sinceridad. <span className="lock">🔒 Solo lo verán tu entrenador y tú</span> Puedes cambiarlo hasta que se cierre.</p>
              {saved && <p className="vote-done">✓ Ya te has valorado</p>}
              <ActionForm action={saveVote}>
                <input type="hidden" name="team" value={id} />
                <input type="hidden" name="round" value={openSelf.id} />
                <input type="hidden" name="target" value={auth.user!.id} />
                <input type="hidden" name="axes" value={axisKeys(tpl)} />
                {sliders(tpl, saved)}
                <button className="btn btn-sm" type="submit" style={{ marginTop: 8 }}>{saved ? 'Actualizar mi autoevaluación' : 'Guardar mi autoevaluación'}</button>
              </ActionForm>
            </section>
          </>
        );
      }
    }
  } else if (view === 'medias' || view === 'jugador') {
    const { data: ax } = await supabase.from('axes').select('template_key,sort,key,label,low,high').order('sort');
    const axes = (ax ?? []) as Axis[];
    const axesOf = (tpl: string) => axes.filter((a) => a.template_key === tpl);
    const subjId = view === 'jugador' && isAdmin && sp.u && active.some((x) => x.user_id === sp.u) ? sp.u : myId;
    const subj = active.find((x) => x.user_id === subjId);
    const who = subjId === myId;
    const subjName = subj?.profiles?.display_name || 'este jugador';
    const lockSelf = who ? '🔒 Solo tú y tu entrenador' : '🔒 Solo la ves tú, como entrenador, y el propio jugador';
    const myTpl = positions.find((x) => x.key === subj?.position)?.axis_template ?? 'campo';
    const myAxes = axesOf(myTpl);
    const hSel = myAxes.find((a) => a.key === sp.h) ?? null;
    const closedPeer = rounds.filter((r) => r.kind === 'peer');
    const closedSelf = rounds.filter((r) => r.kind === 'self');
    type Res = { ok: boolean; error?: string; results?: RoundResult[] } | null;
    const fetchRes = async (rid: string) => ((await supabase.rpc('round_results', { p_round: rid })).data as Res);
    const [peerAsc, selfAsc] = await Promise.all([
      Promise.all([...closedPeer].reverse().map(async (r) => ({ r, res: await fetchRes(r.id) }))),
      Promise.all([...closedSelf].reverse().map(async (r) => ({ r, res: await fetchRes(r.id) }))),
    ]);
    const scoresOf = (res: Res, uid: string): Record<string, number> | null =>
      res?.ok ? ((res.results ?? []).find((u) => u.user_id === uid)?.scores ?? null) : null;
    const val = (sc: Record<string, number> | null): number | null => {
      if (!sc) return null;
      if (hSel) return sc[hSel.key] ?? null;
      const v = myAxes.map((a) => sc[a.key]).filter((n): n is number => typeof n === 'number');
      return v.length ? v.reduce((p, c) => p + c, 0) / v.length : null;
    };
    const flagVs = (v: number, ref: number | null): 'up' | 'down' | 'same' | null => (ref === null ? null : v >= ref + 0.5 ? 'up' : v <= ref - 0.5 ? 'down' : 'same');
    const sel = closedPeer.find((r) => r.id === sp.r) ?? closedPeer[0];
    const href = (r?: string, h?: string) => `/equipos/${id}?v=${view}${view === 'jugador' ? `&u=${subjId}` : ''}${r ? `&r=${r}` : ''}${h ? `&h=${h}` : ''}`;

    // Media de todo lo votado: todas las encuestas generales cerradas
    const allScores = peerAsc.map((x) => scoresOf(x.res, subjId)).filter((x): x is Record<string, number> => x !== null);
    const avgAll: Record<string, number> = {};
    for (const a of myAxes) {
      const v = allScores.map((sc) => sc[a.key]).filter((n): n is number => typeof n === 'number');
      if (v.length) avgAll[a.key] = v.reduce((p, c) => p + c, 0) / v.length;
    }
    // Evolucion de mis autoevaluaciones: desde la tercera, con linea de mi media
    const selfVals: { label: string; value: number; group: string }[] = [];
    for (const x of selfAsc) {
      const v = val(scoresOf(x.res, subjId));
      if (v !== null) selfVals.push({ label: String(x.r.matchday ?? x.r.number), value: v, group: x.r.phase });
    }
    // cada vuelta tiene su propia media (a partir de 3 jornadas) y no se mezcla con la otra
    const selfMeans: { group: string; value: number }[] = [];
    for (const g of ['ida', 'vuelta', 'suelta']) {
      const pts = selfVals.filter((q) => q.group === g);
      if (pts.length >= 3) selfMeans.push({ group: g, value: pts.reduce((p2, c2) => p2 + c2.value, 0) / pts.length });
    }
    const selfPts = selfVals.map((p) => ({ ...p, flag: flagVs(p.value, selfMeans.find((q) => q.group === p.group)?.value ?? null) }));

    const selfScoresAll = selfAsc.map((x) => scoresOf(x.res, subjId)).filter((x): x is Record<string, number> => x !== null);
    const avgSelf: Record<string, number> = {};
    for (const a of myAxes) {
      const v = selfScoresAll.map((sc) => sc[a.key]).filter((n): n is number => typeof n === 'number');
      if (v.length) avgSelf[a.key] = v.reduce((p, c) => p + c, 0) / v.length;
    }
    const hPicker = (
      <nav className="round-pick" aria-label="Habilidad">
        <Link href={href(sel?.id)} aria-current={hSel ? undefined : 'true'}>Todas</Link>
        {myAxes.map((a) => (<Link key={a.key} href={href(sel?.id, a.key)} aria-current={hSel?.key === a.key ? 'true' : undefined}>{a.label}</Link>))}
      </nav>
    );

    let octagon: React.ReactNode;
    if (!sel) {
      octagon = <section className="card" style={{ marginBottom: 20 }}><p className="muted" style={{ margin: 0 }}>Todavía no hay encuestas generales. En cuanto haya votos suficientes (de al menos 3 personas), tu radar aparecerá aquí.</p></section>;
    } else {
      const curX = peerAsc.find((x) => x.r.id === sel.id)!;
      const pg = sel.status === 'open' ? ((await supabase.rpc('round_progress', { p_round: sel.id })).data as Prog) : null;
      const provBanner = pg?.ok ? <p className="notice notice-ok">Resultados provisionales: han votado {pg.done}/{pg.total} personas. Se actualizan con cada voto y la encuesta sigue abierta.</p> : null;
      const prevX = [...peerAsc].reverse().find((x) => x.r.number < sel.number);
      const selfX = [...selfAsc].sort((a, b) => Math.abs(a.r.number - sel.number) - Math.abs(b.r.number - sel.number))[0];
      const picker = (
        <nav className="round-pick" aria-label="Encuestas generales">
          {closedPeer.map((r) => (<Link key={r.id} href={href(r.id, hSel?.key)} aria-current={r.id === sel.id ? 'true' : undefined}>{resLabel(r)}</Link>))}
        </nav>
      );
      const mine = curX.res?.ok ? (curX.res.results ?? []).find((x) => x.user_id === subjId) : undefined;
      const prevMine = prevX?.res?.ok ? (prevX.res.results ?? []).find((x) => x.user_id === subjId) : undefined;
      const mySelf = scoresOf(selfX?.res ?? null, subjId);
      const vals = (tpl: string, sc: Record<string, number> | null | undefined) => axesOf(tpl).map((a) => sc?.[a.key] ?? null);
      octagon = (
        <>
          {picker}
          {provBanner}
          <section className="card" style={{ marginBottom: 20 }}>
            <h2 style={{ fontSize: '1.3rem' }}>{who ? 'Mis medias' : `Medias de ${subjName}`} · {resLabel(sel)}</h2>
            {!curX.res?.ok && <p className="notice notice-error">{curX.res?.error ?? 'No se han podido cargar los resultados.'}</p>}
            {curX.res?.ok && !mine && <p className="muted" style={{ margin: 0 }}>{who ? 'En esta encuesta todavía nadie te ha votado.' : 'En esta encuesta todavía nadie ha votado a esta persona.'}</p>}
            {mine && !mine.scores && <p className="muted" style={{ margin: 0 }}>{who ? 'Aún hay pocos votos para mostrar tus medias' : 'Aún hay pocos votos para mostrar sus medias'} (hacen falta votos de al menos 3 personas).</p>}
            {mine?.scores && (
              <>
                <Radar
                  title={`Mis medias en ${resLabel(sel)}`}
                  labels={axesOf(mine.template).map((a) => a.label)}
                  series={[
                    { name: 'Equipo', values: vals(mine.template, mine.scores), color: '#1864ab' },
                    ...(mySelf ? [{ name: 'Autoevaluación', values: vals(mine.template, mySelf), color: '#e64980', dashed: true }] : []),
                    ...(prevX && prevMine?.scores ? [{ name: 'Anterior', values: vals(mine.template, prevMine.scores), color: '#868e96', dashed: true }] : []),
                  ]}
                />
                <div className="legend">
                  <span><i style={{ borderColor: '#1864ab' }} />Equipo</span>
                  {mySelf && <span><i style={{ borderColor: '#e64980', borderTopStyle: 'dashed' }} />Autoevaluación</span>}
                  {prevX && prevMine?.scores && <span><i style={{ borderColor: '#868e96', borderTopStyle: 'dashed' }} />{resLabel(prevX.r)}</span>}
                </div>
                {mySelf && <p style={{ margin: '8px 0 0' }}><span className="lock">{lockSelf}</span></p>}
                <ul className="axis-list" style={{ marginTop: 12 }}>
                  {axesOf(mine.template).map((a) => {
                    const v = mine.scores![a.key];
                    const sv = mySelf?.[a.key];
                    const pv = prevMine?.scores?.[a.key];
                    const d = v != null && pv != null ? Math.round((v - pv) * 10) / 10 : null;
                    return (
                      <li key={a.key}>
                        <b>{a.label}: <span className={d !== null && d > 0 ? 'up-val' : undefined}>{v != null ? fmt(v) : '—'}</span></b>
                        {sv != null && <span className="muted small"> · {who ? 'tu autoevaluación' : 'su autoevaluación'}: {fmt(sv)}</span>}
                        {d !== null && d > 0 && <span className="delta up">▲ +{fmt(d)} respecto a la anterior</span>}
                      </li>
                    );
                  })}
                </ul>
              </>
            )}
          </section>
        </>
      );
    }

    body = (
      <>
        {view === 'jugador' && (<p style={{ margin: '0 0 14px' }}><Link className="btn btn-ghost btn-sm" href={`/equipos/${id}`}>← Volver a la plantilla</Link></p>)}
        {octagon}
        <section className="card" style={{ marginBottom: 20 }}>
          <h2 style={{ fontSize: '1.3rem' }}>{who ? 'Mi evolución' : `Evolución de ${subjName}`}</h2>
          <h3 style={{ margin: '8px 0 4px' }}>{who ? 'Según mi equipo' : 'Según el equipo'}</h3>
          {allScores.length > 0 ? (
            <>
              <Radar title="Media de todo lo votado" labels={myAxes.map((a) => a.label)} series={[{ name: 'Media de todo lo votado', values: myAxes.map((a) => avgAll[a.key] ?? null), color: '#1864ab' }]} />
              <p className="muted small" style={{ margin: 0 }}>Es la media de lo que {who ? 'te' : 'le'} han votado en {allScores.length} {allScores.length === 1 ? 'encuesta general' : 'encuestas generales'}.</p>
            </>
          ) : (<p className="muted small">En cuanto haya votos suficientes (de al menos 3 personas) {who ? 'verás aquí tu octógono.' : 'saldrá aquí su octógono.'}</p>)}
          <h3 style={{ margin: '20px 0 4px' }}>{who ? 'Mis autoevaluaciones' : 'Sus autoevaluaciones'} <span className="lock">{lockSelf}</span></h3>
          {selfScoresAll.length > 0 ? (
            <>
              <Radar title="Media de las autoevaluaciones" labels={myAxes.map((a) => a.label)} series={[{ name: 'Autoevaluación (media)', values: myAxes.map((a) => avgSelf[a.key] ?? null), color: '#e64980', dashed: true }]} />
              <p className="muted small" style={{ margin: 0 }}>Media de {selfScoresAll.length} {selfScoresAll.length === 1 ? 'autoevaluación' : 'autoevaluaciones'}.</p>
              {selfPts.length >= 3 ? (
                <>
                  <p className="muted small" style={{ marginTop: 16 }}>Elige qué quieres ver: todas las habilidades juntas o una sola.</p>
                  {hPicker}
                  <LineChart title="Evolución de las autoevaluaciones" points={selfPts} means={selfMeans} />
                  <div className="legend">
                    {(['ida', 'vuelta', 'suelta'] as const).filter((g) => selfPts.some((q) => q.group === g)).map((g) => (
                      <span key={g}><i style={{ borderColor: groupColor(g) }} />{g === 'ida' ? 'Ida (1.ª vuelta)' : g === 'vuelta' ? 'Vuelta (2.ª vuelta)' : 'Sueltas'}</span>
                    ))}
                  </div>
                  <p className="muted small" style={{ margin: 0 }}>Cada punto es una jornada. La línea discontinua es la media de su vuelta (con 3 jornadas o más). ▲ verde: por encima de la media de su vuelta. ▼ rojo: por debajo.</p>
                </>
              ) : (<p className="muted small" style={{ marginTop: 12 }}>La gráfica de evolución saldrá cuando haya 3 autoevaluaciones. De momento hay {selfScoresAll.length}.</p>)}
            </>
          ) : (<p className="muted small">Todavía no hay autoevaluaciones.</p>)}
        </section>
      </>
    );
  } else if (view === 'avisos') {
    body = (
      <>
        <section className="card" style={{ marginBottom: 20 }}>
          <h2 style={{ fontSize: '1.3rem' }}>Nuevo aviso de jornada</h2>
          <p className="muted small">Saldrá arriba de las pestañas para todo el equipo, con los botones Voy y No voy. La hora es la de España peninsular.</p>
          <ActionForm action={createNotice}>
            <input type="hidden" name="team" value={id} />
            <label className="field">Jornada
              <input type="number" name="jornada" min={1} max={99} placeholder="12" />
            </label>
            <label className="field">Rival
              <input type="text" name="rival" maxLength={80} placeholder="Por ejemplo: Neo Osuna" />
            </label>
            <label className="field">Fecha y hora
              <input type="datetime-local" name="fecha" required />
            </label>
            <label className="field">Lugar
              <input type="text" name="lugar" maxLength={120} placeholder="Pabellón y dirección" />
            </label>
            <label className="field">Enlace del sitio (opcional)
              <input type="url" name="url" maxLength={500} placeholder="https://maps.app.goo.gl/..." />
              <span className="hint">Los jugadores verán un botón &quot;Ir al sitio&quot; que abre este enlace.</span>
            </label>
            <label className="field">Nota (opcional)
              <input type="text" name="notas" maxLength={300} placeholder="Por ejemplo: quedamos 45 minutos antes" />
            </label>
            <button className="btn" type="submit">Publicar aviso</button>
          </ActionForm>
        </section>
        {notices.length === 0 && <p className="muted">Todavía no has publicado ningún aviso.</p>}
        {notices.map((n) => {
          const rows = attendance.filter((x) => x.notice_id === n.id);
          const yes = active.filter((mb) => rows.some((x) => x.user_id === mb.user_id && x.status === 'yes'));
          const no = active.filter((mb) => rows.some((x) => x.user_id === mb.user_id && x.status === 'no'));
          const none = active.filter((mb) => !rows.some((x) => x.user_id === mb.user_id));
          const names = (list: Member[]) => (list.length ? list.map((x) => nameOf(x)).join(', ') : '—');
          return (
            <section key={n.id} className="card" style={{ marginBottom: 12 }}>
              <h3 style={{ margin: 0 }}>{noticeTitle(n)} {isPast(n) && <span className="chip chip-plain">Pasado</span>}</h3>
              <p className="muted small" style={{ margin: '2px 0 10px' }}>{fmtDate(n.starts_at)}{n.place ? ` · ${n.place}` : ''}{safeUrl(n.place_url) ? <> · <a href={safeUrl(n.place_url) as string} target="_blank" rel="noopener noreferrer">Ir al sitio</a></> : null}</p>
              <p style={{ margin: '0 0 6px' }}><b>Van ({yes.length} de {active.length}):</b> {names(yes)}</p>
              <p style={{ margin: '0 0 6px' }}><b>No van ({no.length}):</b> {names(no)}</p>
              <p style={{ margin: '0 0 10px' }}><b>Sin responder ({none.length}):</b> {names(none)}</p>
              <details className="photo-box">
                <summary>Borrar aviso</summary>
                <ActionForm action={deleteNotice}>
                  <input type="hidden" name="team" value={id} />
                  <input type="hidden" name="notice" value={n.id} />
                  <button className="btn btn-danger btn-sm" type="submit">Confirmar: borrar aviso</button>
                </ActionForm>
              </details>
            </section>
          );
        })}
      </>
    );
  } else if (view === 'club') {
    const { data: ax } = await supabase.from('axes').select('template_key,sort,key,label,low,high').order('sort');
    const axes = (ax ?? []) as Axis[];
    const axesOf = (tpl: string) => axes.filter((a) => a.template_key === tpl);
    const closedPeer = rounds.filter((r) => r.kind === 'peer');
    const closedSelf = rounds.filter((r) => r.kind === 'self');
    const tab2 = sp.t === 'auto' ? 'auto' : 'general';
    const toggle = (
      <nav className="round-pick" aria-label="Tipo de estadísticas">
        <Link href={`/equipos/${id}?v=club`} aria-current={tab2 === 'general' ? 'true' : undefined}>General</Link>
        <Link href={`/equipos/${id}?v=club&t=auto`} aria-current={tab2 === 'auto' ? 'true' : undefined}>Autoevaluaciones 🔒</Link>
      </nav>
    );
    const STAGE_OPTS: [string, string][] = [['', 'Sin clasificar'], ['ida_inicio', '1.ª vuelta · principio'], ['ida_medio', '1.ª vuelta · mitad'], ['ida_final', '1.ª vuelta · final'], ['vuelta_inicio', '2.ª vuelta · principio'], ['vuelta_medio', '2.ª vuelta · mitad'], ['vuelta_final', '2.ª vuelta · final'], ['suelta', 'Suelta']];
    const classifyCard = (
      <section className="card" style={{ marginBottom: 16 }}>
        <details className="photo-box">
          <summary>Todas las encuestas · clasificar (entrenador)</summary>
          <p className="muted small">Marca a qué parte de la temporada pertenece cada encuesta. En las autoevaluaciones, además, el número de jornada (por ejemplo, la 1 de la 2.ª vuelta).</p>
          {rounds.length === 0 && <p className="muted small">Todavía no hay encuestas.</p>}
          {rounds.map((r) => (
            <div key={r.id} className="survey-box">
              <p style={{ margin: '0 0 6px' }}><b>{roundLabel(r)}</b> <span className="muted small">{r.status === 'open' ? 'abierta' : 'cerrada'}</span></p>
              <div className="row">
                <ActionForm action={classifyRound}>
                  <input type="hidden" name="team" value={id} />
                  <input type="hidden" name="round" value={r.id} />
                  {r.kind === 'peer' ? (
                    <select name="stage" defaultValue={r.stage ?? ''} aria-label="Etapa de la temporada">
                      {STAGE_OPTS.map(([v, l]) => (<option key={v} value={v}>{l}</option>))}
                    </select>
                  ) : (
                    <>
                      <select name="phase" defaultValue={r.phase} aria-label="Vuelta">
                        <option value="ida">1.ª vuelta (ida)</option>
                        <option value="vuelta">2.ª vuelta (vuelta)</option>
                        <option value="suelta">Suelta</option>
                      </select>
                      <input type="number" name="matchday" min={1} max={99} defaultValue={r.matchday ?? ''} placeholder="Jornada nº" aria-label="Número de jornada" style={{ width: 130, margin: 0 }} />
                    </>
                  )}
                  <button className="btn btn-ghost btn-sm" type="submit">Guardar</button>
                </ActionForm>
              </div>
            </div>
          ))}
        </details>
      </section>
    );
    if (tab2 === 'auto') {
      const selS = closedSelf.find((r) => r.id === sp.s) ?? closedSelf[0];
      const lockText = isAdmin ? '🔒 Solo tú, como entrenador, ves las de todos; cada jugador ve únicamente la suya' : '🔒 Solo tú y tu entrenador';
      if (!selS) {
        body = <div className="card"><p className="muted" style={{ margin: 0 }}>Todavía no hay autoevaluaciones. Aparecerán en cuanto alguien responda. <span className="lock">{lockText}</span></p></div>;
      } else {
        const rs = (await supabase.rpc('round_results', { p_round: selS.id })).data as { ok: boolean; error?: string; results?: RoundResult[] } | null;
        const pickerS = (
          <nav className="round-pick" aria-label="Autoevaluaciones">
            {closedSelf.map((r) => (<Link key={r.id} href={`/equipos/${id}?v=club&t=auto&s=${r.id}`} aria-current={r.id === selS.id ? 'true' : undefined}>{resLabel(r)}</Link>))}
          </nav>
        );
        if (!rs?.ok) {
          body = (<>{pickerS}<p className="notice notice-error">{rs?.error ?? 'No se han podido cargar los resultados.'}</p></>);
        } else {
          const list = rs.results ?? [];
          const PL: Record<string, string> = { polivalente: 'Polivalentes', colocador: 'Colocadores', receptor: 'Receptores', opuesto: 'Opuestos', central: 'Centrales', libero: 'Líberos' };
          const grp = [...positions.map((x) => x.key), '']
            .map((k) => ({ k, rows: list.filter((x) => (x.position ?? '') === k) }))
            .filter((g) => g.rows.length > 0);
          body = (
            <>
              {pickerS}
              <p><span className="lock">{lockText}</span></p>
              {grp.length === 0 && <p className="muted">Nadie ha respondido esta autoevaluación.</p>}
              {grp.map((g) => (
                <div key={g.k || 'none'}>
                  <h2 style={{ fontSize: '1.3rem' }}>{g.k ? (PL[g.k] ?? g.k) : 'Sin posición'}</h2>
                  <div className="club-grid">
                    {g.rows.map((o) => {
                      const v = axesOf(o.template).map((a) => o.scores?.[a.key] ?? null);
                      const nums = v.filter((x): x is number => x !== null);
                      const mean = nums.length ? nums.reduce((p2, c2) => p2 + c2, 0) / nums.length : null;
                      return (
                        <section key={o.user_id} className="card">
                          <div className="vc-sum">
                            <Avatar name={o.name || 'Sin nombre'} position={o.position} photo={photoOf(o.user_id)} />
                            <b>{o.name || 'Sin nombre'}</b>
                            {mean !== null && <span className="muted small">Media {fmt(mean)}</span>}
                          </div>
                          <Radar title={`Autoevaluación de ${o.name}`} labels={axesOf(o.template).map((a) => a.label)} series={[{ name: 'Autoevaluación', values: v, color: '#e64980', dashed: true }]} />
                        </section>
                      );
                    })}
                  </div>
                </div>
              ))}
            </>
          );
        }
      }
    } else {
    const sel = closedPeer.find((r) => r.id === sp.r) ?? closedPeer[0];
    if (!sel) {
      body = <div className="card"><p className="muted" style={{ margin: 0 }}>Todavía no hay estadísticas. Las medias de cada jugador salen en cuanto le han votado al menos 3 personas, aunque la encuesta siga abierta.</p></div>;
    } else {
      type Res = { ok: boolean; error?: string; results?: RoundResult[] } | null;
      const fetchRes = async (rid: string) => ((await supabase.rpc('round_results', { p_round: rid })).data as Res);
      const cur = await fetchRes(sel.id);
      const pg = sel.status === 'open' ? ((await supabase.rpc('round_progress', { p_round: sel.id })).data as Prog) : null;
      const provBanner = pg?.ok ? <p className="notice notice-ok">Resultados provisionales: han votado {pg.done}/{pg.total} personas. Se actualizan con cada voto y la encuesta sigue abierta.</p> : null;
      const selfRound = [...closedSelf].sort((a, b) => Math.abs(a.number - sel.number) - Math.abs(b.number - sel.number))[0];
      const selfRes = selfRound ? await fetchRes(selfRound.id) : null;
      const selfOf = (uid: string): Record<string, number> | null =>
        selfRes?.ok ? ((selfRes.results ?? []).find((x) => x.user_id === uid)?.scores ?? null) : null;
      const picker = (
        <nav className="round-pick" aria-label="Encuestas generales">
          {closedPeer.map((r) => (<Link key={r.id} href={`/equipos/${id}?v=club&r=${r.id}`} aria-current={r.id === sel.id ? 'true' : undefined}>{resLabel(r)}</Link>))}
        </nav>
      );
      if (!cur?.ok) {
        body = (<>{picker}<p className="notice notice-error">{cur?.error ?? 'No se han podido cargar los resultados.'}</p></>);
      } else {
        const res = cur.results ?? [];
        const vals = (tpl: string, sc: Record<string, number> | null | undefined) => axesOf(tpl).map((a) => sc?.[a.key] ?? null);
        const avg = (tpl: string, sc: Record<string, number> | null) => {
          const v = vals(tpl, sc).filter((x): x is number => x !== null);
          return v.length ? v.reduce((p, c) => p + c, 0) / v.length : null;
        };
        const teamAvg = (tpl: string): (number | null)[] | null => {
          const rows = res.filter((x) => x.template === tpl && x.scores);
          if (rows.length === 0) return null;
          return axesOf(tpl).map((a) => {
            const v = rows.map((x) => x.scores![a.key]).filter((n): n is number => typeof n === 'number');
            return v.length ? v.reduce((p, c) => p + c, 0) / v.length : null;
          });
        };
        const avgCampo = teamAvg('campo');
        const avgLibero = teamAvg('libero');
        const PLURAL: Record<string, string> = { polivalente: 'Polivalentes', colocador: 'Colocadores', receptor: 'Receptores', opuesto: 'Opuestos', central: 'Centrales', libero: 'Líberos' };
        const groups = [...positions.map((x) => x.key), '']
          .map((k) => ({ k, list: res.filter((x) => (x.position ?? '') === k) }))
          .filter((g) => g.list.length > 0);
        const cmpEligible = res.filter((x) => x.scores);
        const posLabel = (k: string | null) => positions.find((x) => x.key === k)?.label ?? '';
        const canCompare = allowCompare || isAdmin;
        const compareCard = canCompare ? (
          <section className="card compare-card">
            <div>
              <b>Comparar jugadores</b>
              <p className="muted small" style={{ margin: '2px 0 0' }}>
                {isAdmin ? (allowCompare ? 'Los jugadores también pueden comparar estadísticas.' : 'Las comparaciones están desactivadas para los jugadores.') : 'Elige 2 o 3 jugadores y compara sus estadísticas.'}
              </p>
            </div>
            <div className="btn-row">
              {cmpEligible.length >= 2 && (<Link className="btn btn-sm" href={`/equipos/${id}?v=club&r=${sel.id}&c=pick`}>Comparar jugadores</Link>)}
              {isAdmin && (
                <ActionForm action={setCompare}>
                  <input type="hidden" name="team" value={id} />
                  <button className="btn btn-ghost btn-sm" name="allow" value={allowCompare ? '0' : '1'} type="submit">{allowCompare ? 'Desactivar comparaciones' : 'Activar comparaciones'}</button>
                </ActionForm>
              )}
            </div>
          </section>
        ) : null;
        let cmpBody: React.ReactNode = null;
        if ((sp.c === 'pick' || sp.c === 'view') && canCompare) {
          const COLORS = ['#1864ab', '#e8590c', '#2b8a3e'];
          const uniq = Array.from(new Set([sp.a, sp.b, sp.d].filter((v): v is string => !!v && UUID.test(v))));
          const chosen = uniq.map((u) => cmpEligible.find((x) => x.user_id === u)).filter((x): x is RoundResult => !!x);
          const sameTpl = chosen.length > 0 && chosen.every((x) => x.template === chosen[0].template);
          const back = `/equipos/${id}?v=club&r=${sel.id}`;
          if (sp.c === 'view' && chosen.length >= 2 && chosen.length <= 3 && sameTpl) {
            const mode = sp.m === 'junt' ? 'junt' : 'sep';
            const tplC = chosen[0].template;
            const axs = axesOf(tplC);
            const base = `${back}&c=view&a=${uniq[0]}&b=${uniq[1]}${uniq[2] ? `&d=${uniq[2]}` : ''}`;
            const rows = axs.map((a) => {
              const vs = chosen.map((c) => ({ c, v: c.scores![a.key] ?? null })).filter((q): q is { c: RoundResult; v: number } => q.v !== null).sort((p1, p2) => p2.v - p1.v);
              const lead = vs[0];
              const diff = vs.length > 1 ? lead.v - vs[1].v : 0;
              return { a, lead, diff };
            });
            cmpBody = (
              <>
                <p style={{ margin: '0 0 14px' }}>
                  <Link className="btn btn-ghost btn-sm" href={back}>← Volver a estadísticas</Link>{' '}
                  <Link className="btn btn-ghost btn-sm" href={`${back}&c=pick&a=${uniq[0]}&b=${uniq[1]}${uniq[2] ? `&d=${uniq[2]}` : ''}&m=${mode}`}>Cambiar jugadores</Link>
                </p>
                {provBanner}
                <nav className="round-pick" aria-label="Cómo verlos">
                  <Link href={`${base}&m=sep`} aria-current={mode === 'sep' ? 'true' : undefined}>Por separado</Link>
                  <Link href={`${base}&m=junt`} aria-current={mode === 'junt' ? 'true' : undefined}>Juntos</Link>
                </nav>
                {mode === 'sep' ? (
                  <div className="club-grid">
                    {chosen.map((c, i) => {
                      const total = avg(tplC, c.scores);
                      return (
                        <section key={c.user_id} className="card">
                          <div className="vc-sum">
                            <Avatar name={c.name || 'Sin nombre'} position={c.position} photo={photoOf(c.user_id)} />
                            <b>{c.name || 'Sin nombre'}</b>
                            {total !== null && <span className="muted small">Media {fmt(total)}</span>}
                          </div>
                          <Radar title={`Habilidades de ${c.name}`} labels={axs.map((a) => a.label)} series={[{ name: c.name, values: vals(tplC, c.scores), color: COLORS[i] }]} />
                          <ul className="axis-list">
                            {axs.map((a) => (<li key={a.key}><b>{a.label}: {c.scores![a.key] != null ? fmt(c.scores![a.key]) : '—'}</b></li>))}
                          </ul>
                        </section>
                      );
                    })}
                  </div>
                ) : (
                  <section className="card">
                    <Radar title="Comparación de jugadores" labels={axs.map((a) => a.label)} series={chosen.map((c, i) => ({ name: c.name, values: vals(tplC, c.scores), color: COLORS[i] }))} />
                    <div className="legend">
                      {chosen.map((c, i) => (<span key={c.user_id}><i style={{ borderColor: COLORS[i] }} />{c.name}</span>))}
                    </div>
                    <div style={{ overflowX: 'auto', marginTop: 12 }}>
                      <table className="cmp-table">
                        <thead>
                          <tr><th></th>{chosen.map((c, i) => (<th key={c.user_id} style={{ color: COLORS[i] }}>{c.name}</th>))}</tr>
                        </thead>
                        <tbody>
                          {rows.map(({ a, lead, diff }) => (
                            <tr key={a.key}>
                              <td>{a.label}</td>
                              {chosen.map((c) => {
                                const v = c.scores![a.key];
                                return (<td key={c.user_id} className={lead && diff >= 0.1 && lead.c.user_id === c.user_id ? 'best' : undefined}>{v != null ? fmt(v) : '—'}</td>);
                              })}
                            </tr>
                          ))}
                        </tbody>
                      </table>
                    </div>
                    <div style={{ textAlign: 'center', margin: '18px 0 6px' }}>
                      {sp.x === '1'
                        ? <Link className="btn btn-ghost" href={`${base}&m=junt`}>Ocultar comparación</Link>
                        : <Link className="btn" href={`${base}&m=junt&x=1`}>Comparar</Link>}
                    </div>
                    {sp.x === '1' && (
                      <ul className="axis-list">
                        {rows.map(({ a, lead, diff }) => (
                          <li key={a.key}>
                            <b>{a.label}:</b>{' '}
                            {lead && diff >= 0.1 ? <span><b>{lead.c.name}</b> destaca (+{fmt(diff)} sobre el siguiente)</span> : <span className="muted">empate</span>}
                          </li>
                        ))}
                        <li><b>Media general:</b> {chosen.map((c) => `${c.name} ${fmt(avg(tplC, c.scores) ?? 0)}`).join(' · ')}</li>
                      </ul>
                    )}
                  </section>
                )}
              </>
            );
          } else {
            const problem = sp.c === 'view'
              ? (chosen.length < 2 ? 'Elige al menos 2 jugadores distintos.' : !sameTpl ? 'El líbero solo se puede comparar con otros líberos. Elige jugadores del mismo tipo.' : null)
              : null;
            cmpBody = (
              <>
                <p style={{ margin: '0 0 14px' }}><Link className="btn btn-ghost btn-sm" href={back}>← Volver a estadísticas</Link></p>
                {problem && <p className="notice notice-error">{problem}</p>}
                <form method="get" action={`/equipos/${id}`} className="card">
                  <input type="hidden" name="v" value="club" />
                  <input type="hidden" name="r" value={sel.id} />
                  <input type="hidden" name="c" value="view" />
                  <h2 style={{ fontSize: '1.3rem' }}>Comparar jugadores</h2>
                  <p className="muted small">Elige 2 o 3 jugadores. El líbero solo se puede comparar con otros líberos.</p>
                  {[0, 1, 2].map((i) => (
                    <label className="field" key={i}>{i === 2 ? 'Jugador 3 (opcional)' : `Jugador ${i + 1}`}
                      <select name={['a', 'b', 'd'][i]} defaultValue={uniq[i] ?? ''} required={i < 2}>
                        <option value="">{i === 2 ? '— ninguno —' : 'Elige…'}</option>
                        {cmpEligible.map((x) => (<option key={x.user_id} value={x.user_id}>{x.name || 'Sin nombre'} · {posLabel(x.position) || 'sin posición'}</option>))}
                      </select>
                    </label>
                  ))}
                  <fieldset className="checks">
                    <legend>¿Cómo quieres verlos?</legend>
                    <label className="chk"><input type="radio" name="m" value="sep" defaultChecked={sp.m !== 'junt'} /> Por separado (un octógono por jugador)</label>
                    <label className="chk"><input type="radio" name="m" value="junt" defaultChecked={sp.m === 'junt'} /> Juntos (todos en el mismo octógono)</label>
                  </fieldset>
                  <div className="btn-row">
                    <button className="btn" type="submit">Comparar</button>
                    <Link className="btn btn-ghost" href={back}>Cancelar</Link>
                  </div>
                </form>
              </>
            );
          }
        }
        body = cmpBody ?? (
          <>
            {picker}
            {provBanner}
            {compareCard}
            <div className="club-grid">
              {avgCampo && (
                <section className="card">
                  <h3 style={{ margin: 0 }}>Media del equipo (resto de posiciones)</h3>
                  <Radar title="Media del equipo, resto de posiciones" labels={axesOf('campo').map((a) => a.label)} series={[{ name: 'Equipo', values: avgCampo, color: '#1864ab' }]} />
                </section>
              )}
              {avgLibero && (
                <section className="card">
                  <h3 style={{ margin: 0 }}>Media de líberos</h3>
                  <Radar title="Media de líberos" labels={axesOf('libero').map((a) => a.label)} series={[{ name: 'Equipo', values: avgLibero, color: '#1864ab' }]} />
                </section>
              )}
            </div>
            {isAdmin && selfRound && <p><span className="lock">🔒 La línea rosa (autoevaluación) solo la ves tú y cada jugador la suya</span></p>}
            {groups.length === 0 && <p className="muted">Todavía nadie tiene votos en esta encuesta.</p>}
            {groups.map((g) => (
              <div key={g.k || 'none'}>
                <h2 style={{ fontSize: '1.3rem' }}>{g.k ? (PLURAL[g.k] ?? g.k) : 'Sin posición'}</h2>
                <div className="club-grid">
                  {g.list.map((o) => {
                    const sv = selfOf(o.user_id);
                    const total = o.scores ? avg(o.template, o.scores) : null;
                    return (
                      <section key={o.user_id} className="card">
                        <div className="vc-sum">
                          <Avatar name={o.name || 'Sin nombre'} position={o.position} photo={photoOf(o.user_id)} />
                          <b>{o.name || 'Sin nombre'}</b>
                          <span className="muted small">{total !== null ? `Media ${fmt(total)}` : ''}</span>
                        </div>
                        {o.scores ? (
                          <Radar
                            title={`Habilidades de ${o.name}`}
                            labels={axesOf(o.template).map((a) => a.label)}
                            series={[
                              { name: 'Equipo', values: vals(o.template, o.scores), color: '#1864ab' },
                              ...(sv ? [{ name: 'Autoevaluación', values: vals(o.template, sv), color: '#e64980', dashed: true }] : []),
                            ]}
                          />
                        ) : (<p className="muted small" style={{ margin: '8px 0 0' }}>Pocos votos: hacen falta votos de al menos 3 personas para mostrar las medias.</p>)}
                      </section>
                    );
                  })}
                </div>
              </div>
            ))}
          </>
        );
      }
    }
    }
    body = (<>{toggle}{isAdmin && classifyCard}{body}</>);
  } else {
    type Prog = { ok: boolean; total?: number; done?: number; voters?: { user_id: string; name: string; done: boolean }[] | null } | null;
    const progs: Record<string, Prog> = {};
    for (const r of rounds.filter((x) => x.status === 'open')) {
      const { data: pd } = await supabase.rpc('round_progress', { p_round: r.id });
      progs[r.id] = pd as Prog;
    }
    body = (
      <>
        <section className="card" style={{ marginBottom: 20 }}>
          <h2 style={{ fontSize: '1.3rem' }}>Encuestas</h2>
          <p className="muted">Hay dos tipos. Puedes tener abierta una de cada a la vez. Tus jugadores las verán al entrar en el equipo.</p>
          {([
            { kind: 'peer', title: 'General', desc: 'Todos votan a sus compañeros. Los votos son secretos y solo se ven las medias.', btn: 'Abrir encuesta general' },
            { kind: 'self', title: 'Autoevaluación', desc: 'Cada jugador se valora a sí mismo tras un partido. Solo tú y el propio jugador veis su resultado.', btn: 'Abrir autoevaluación' },
          ] as const).map((kd) => {
            const open = rounds.find((r) => r.status === 'open' && r.kind === kd.kind);
            const pg = open ? progs[open.id] : null;
            return (
              <div key={kd.kind} className="survey-box">
                <h3>{kd.title}</h3>
                <p className="muted small">{kd.desc}</p>
                {!open ? (
                  <details className="open-box">
                    <summary className="btn btn-sm">{kd.btn}</summary>
                    <ActionForm action={openRound}>
                      <input type="hidden" name="team" value={id} />
                      <input type="hidden" name="kind" value={kd.kind} />
                      <fieldset className="checks">
                        <legend>{kd.kind === 'self' ? '¿Quién jugó el partido? Solo ellos recibirán la autoevaluación. Solo salen quienes tienen posición.' : '¿Quién participa? Todos los marcados votan y son votados. Desmarca al entrenador si no quiere salir. Solo salen quienes tienen posición.'}</legend>
                        {active.filter((x) => !!x.position).map((x) => (
                          <label key={x.user_id} className="chk">
                            <input type="checkbox" name="players" value={x.user_id} defaultChecked /> {nameOf(x)}{x.is_owner ? ' · creador' : x.role === 'coach' ? ' · entrenador' : ''}
                          </label>
                        ))}
                      </fieldset>
                      {kd.kind === 'self' && (
                        <fieldset className="checks">
                          <legend>¿De qué vuelta es esta jornada? Sirve para juntar las jornadas de cada vuelta en la gráfica.</legend>
                          <label className="chk"><input type="radio" name="phase" value="ida" /> Ida (1.ª vuelta)</label>
                          <label className="chk"><input type="radio" name="phase" value="vuelta" /> Vuelta (2.ª vuelta)</label>
                          <label className="chk"><input type="radio" name="phase" value="suelta" defaultChecked /> Suelta (no cuenta para ninguna vuelta)</label>
                        </fieldset>
                      )}
                      <label className="field">Nombre (opcional)
                        <input type="text" name="nombre" maxLength={60} placeholder={kd.kind === 'self' ? 'Por ejemplo: Jornada 3' : 'Por ejemplo: Inicio de temporada'} />
                      </label>
                      <div className="btn-row">
                        <button className="btn btn-sm" type="submit">Abrir ahora</button>
                        <CancelButton />
                      </div>
                    </ActionForm>
                  </details>
                ) : (
                  <>
                    <p><b>{roundLabel(open)}</b> está abierta.{pg?.ok ? ` Han terminado ${pg.done} de ${pg.total} jugadores.` : ''}</p>
                    <div className="row" style={{ marginBottom: 10 }}>
                      <ActionForm action={renameRound}>
                        <input type="hidden" name="team" value={id} />
                        <input type="hidden" name="round" value={open.id} />
                        <input type="text" name="nombre" defaultValue={open.name} maxLength={60} placeholder="Nombre de la encuesta" aria-label="Nombre de la encuesta" style={{ margin: 0, flex: '1 1 200px' }} />
                        <button className="btn btn-ghost btn-sm" type="submit">Cambiar nombre</button>
                      </ActionForm>
                    </div>
                    {pg?.voters && pg.voters.length > 0 && (
                      <ul className="axis-list" style={{ marginBottom: 14 }}>
                        {pg.voters.map((v) => (<li key={v.user_id}><b>{v.name || 'Sin nombre'}</b> <span className={v.done ? 'vote-done' : 'muted small'}>{v.done ? '✓ Ha terminado' : 'Falta'}</span></li>))}
                      </ul>
                    )}
                    <details>
                      <summary>Cerrar esta encuesta</summary>
                      <ActionForm action={closeRound}>
                        <input type="hidden" name="team" value={id} />
                        <input type="hidden" name="round" value={open.id} />
                        <p className="muted small">Al cerrarla ya nadie puede cambiar sus respuestas y se calculan los resultados. No se puede reabrir.</p>
                        <button className="btn btn-danger btn-sm" type="submit">Sí, cerrar la encuesta</button>
                      </ActionForm>
                    </details>
                  </>
                )}
              </div>
            );
          })}
          <div className="survey-box">
            <h3>Qué vueltas ven los jugadores</h3>
            <p className="muted small">Marca qué autoevaluaciones pueden ver los jugadores en su gráfica. Tú las ves todas siempre.</p>
            <ActionForm action={setPhases}>
              <input type="hidden" name="team" value={id} />
              <label className="chk"><input type="checkbox" name="phases" value="ida" defaultChecked={visiblePhases.includes('ida')} /> Ida (1.ª vuelta)</label>
              <label className="chk"><input type="checkbox" name="phases" value="vuelta" defaultChecked={visiblePhases.includes('vuelta')} /> Vuelta (2.ª vuelta)</label>
              <label className="chk"><input type="checkbox" name="phases" value="suelta" defaultChecked={visiblePhases.includes('suelta')} /> Sueltas</label>
              <button className="btn btn-sm" type="submit" style={{ marginTop: 6 }}>Guardar</button>
            </ActionForm>
          </div>
          {closedRounds.length > 0 && <p className="muted small" style={{ marginTop: 14, marginBottom: 0 }}>Encuestas cerradas: {closedRounds.map(roundLabel).join(' · ')}. Los resultados están en la pestaña Club.</p>}
        </section>

        <section className="card">
          <h2 style={{ fontSize: '1.3rem' }}>Plantilla y posiciones</h2>
          <p className="muted small">Aquí cambias la posición de cada jugador. {isOwner ? 'Como creador, tú decides quién más es entrenador (puede hacer encuestas y ver las autoevaluaciones). ' : ''}Si alguien eligió un nombre que no era el suyo, pulsa Desvincular para liberarlo.</p>
          <div className="row" style={{ alignItems: 'flex-start' }}>
            <b style={{ marginTop: 8 }}>Añadir jugador</b>
            <ActionForm action={addPlayer}>
              <input type="hidden" name="team" value={id} />
              <input type="text" name="nombre" maxLength={40} placeholder="Nombre" required aria-label="Nombre del jugador nuevo" style={{ margin: 0 }} />
              {posSelect('posicion', null, 'Sin posición')}
              <button className="btn btn-sm" type="submit">Añadir</button>
            </ActionForm>
          </div>
          {active.map((x) => (
            <div className="row" key={x.user_id}>
              <Avatar name={nameOf(x)} position={x.position} photo={x.profiles?.photo_url} />
              <span className="grow"><b>{nameOf(x)}</b>{x.user_id === auth.user!.id ? ' (tú)' : ''}</span>
              <details className="photo-box">
                <summary>Foto</summary>
                <PhotoUpload team={id} user={x.user_id} />
              </details>
              <ActionForm action={changePosition}>
                <input type="hidden" name="team" value={id} />
                <input type="hidden" name="user" value={x.user_id} />
                {posSelect('posicion', x.position, 'Sin posición')}
                <button className="btn btn-ghost btn-sm" type="submit">Guardar</button>
              </ActionForm>
              {isOwner && !x.is_owner && (
                <ActionForm action={setCoach}>
                  <input type="hidden" name="team" value={id} />
                  <input type="hidden" name="user" value={x.user_id} />
                  <button className="btn btn-ghost btn-sm" name="coach" value={x.role === 'coach' ? '0' : '1'} type="submit">
                    {x.role === 'coach' ? 'Quitar de entrenador' : 'Hacer entrenador'}
                  </button>
                </ActionForm>
              )}
              {x.user_id !== myId && !x.is_owner && !x.profiles?.is_ghost && (
                <details>
                  <summary>Desvincular</summary>
                  <ActionForm action={unlinkMember}>
                    <input type="hidden" name="team" value={id} />
                    <input type="hidden" name="user" value={x.user_id} />
                    <p className="muted small">La persona sale del equipo y su nombre vuelve a la lista. Sus votos se borran.</p>
                    <button className="btn btn-danger btn-sm" type="submit">Confirmar: desvincular</button>
                  </ActionForm>
                </details>
              )}
            </div>
          ))}
        </section>

      </>
    );
  }

  return (
    <div className="wrap" style={{ paddingTop: 28 }}>
      <h1 style={{ fontSize: '2rem', marginTop: 0 }}>{team.name}</h1>
      <span className="chip chip-plain">{isOwner ? 'Creador' : isCoach ? 'Entrenador' : 'Jugador'}</span>
      {currentNotice && (
        <section className="notice-card" aria-label="Aviso de jornada">
          <p className="notice-title"><b>{noticeTitle(currentNotice)}</b> <span className="muted small">· {fmtShort(currentNotice.starts_at)}</span></p>
          <div className="notice-row">
            <ActionForm action={setAttendance}>
              <input type="hidden" name="team" value={id} />
              <input type="hidden" name="notice" value={currentNotice.id} />
              <div className="btn-row" style={{ marginTop: 0 }}>
                <button className={myAtt === 'yes' ? 'btn btn-sm' : 'btn btn-ghost btn-sm'} name="status" value="yes" type="submit">✓ Voy</button>
                <button className={myAtt === 'no' ? 'btn btn-sm btn-danger' : 'btn btn-ghost btn-sm'} name="status" value="no" type="submit">✗ No voy</button>
              </div>
            </ActionForm>
            {noticeCounts && <span className="muted small">Van {noticeCounts.yes} de {noticeCounts.total}</span>}
          </div>
          <details className="notice-details">
            <summary>Más información</summary>
            <div className="notice-body">
              <p style={{ margin: 0 }}>{fmtDate(currentNotice.starts_at)}</p>
              {currentNotice.place && <p style={{ margin: '4px 0 0' }}>{currentNotice.place}</p>}
              {currentNotice.notes && <p className="small" style={{ margin: '4px 0 0' }}>{currentNotice.notes}</p>}
              {safeUrl(currentNotice.place_url) && (
                <p style={{ margin: '10px 0 0' }}>
                  <a className="btn btn-sm" href={safeUrl(currentNotice.place_url) as string} target="_blank" rel="noopener noreferrer">Ir al sitio</a>
                </p>
              )}
              {isAdmin && <p className="small" style={{ margin: '10px 0 0' }}><Link href={`/equipos/${id}?v=avisos`}>Ver quién va</Link></p>}
            </div>
          </details>
        </section>
      )}
      <nav className="tabs" aria-label="Secciones del equipo">
        {tab('plantilla', 'Plantilla')}
        {tab('ejes', 'Habilidades')}
        {canVote && tab('votar', 'Encuesta', pendingCount)}
        {canMedias && tab('medias', 'Mis medias')}
        {tab('club', 'Club')}
        {isAdmin && tab('avisos', 'Avisos')}
        {isAdmin && tab('gestion', 'Gestión')}
      </nav>
      {pending_vote && view !== 'votar' && (
        <p className="notice notice-ok">Hay una encuesta abierta y te falta responder. <Link href={`/equipos/${id}?v=votar`}><b>Votar ahora</b></Link></p>
      )}
      <Notices error={sp.error} aviso={sp.aviso} />
      {body}
    </div>
  );
}
