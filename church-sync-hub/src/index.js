// Church sync hub: the always-on middle point for the PC and phone apps.
//
// POST /sync with header X-Church-Sync: <key> and the sender's doc as JSON.
// The hub merges it into the doc it keeps (item by item, newest "t" wins,
// the same rules as ChurchSync._merge in flutter/lib/common/church_sync.dart),
// saves it when it changed, and answers with the merged doc. So a change made
// while the other app is closed (or the PC is off) waits here and lands the
// next time that app syncs.
//
// Storage: one row in D1 (free tier: 100k writes/day; we write only when the
// doc really changed). Key: Worker secret SYNC_KEY (never in the source).

const GROUPS = ['recent', 'fav', 'tabs', 'sort', 'devices', 'info'];

const t = (m) => (m && typeof m === 'object' && Number.isInteger(m.t) ? m.t : 0);

// Newest wins, item by item. On a tie `a` wins. Same as the Dart _merge.
export function merge(a, b) {
  a = a && typeof a === 'object' ? a : {};
  b = b && typeof b === 'object' ? b : {};
  const r = {};
  const peers = { ...(a.peers || {}) };
  for (const [id, v] of Object.entries(b.peers || {})) {
    const o = peers[id];
    if (o == null || t(v) > t(o)) peers[id] = v;
  }
  r.peers = peers;
  for (const g of GROUPS) {
    const ga = a[g], gb = b[g];
    if (ga == null || gb == null) {
      if ((ga ?? gb) != null) r[g] = ga ?? gb;
      continue;
    }
    const ta = t(ga), tb = t(gb);
    const win = tb > ta ? gb : ga;
    const lose = win === ga ? gb : ga;
    if ((g === 'recent' || g === 'fav') && (ta === 0 || tb === 0) &&
        Array.isArray(win.v) && Array.isArray(lose.v)) {
      // A side that never synced adds its cards, it does not drop others.
      const l = win.v.map(String);
      for (const e of lose.v) if (!l.includes(String(e))) l.push(String(e));
      r[g] = { v: l, t: Math.max(ta, tb) };
    } else if (g === 'info' && win.v && typeof win.v === 'object' &&
               lose.v && typeof lose.v === 'object') {
      // Each app knows only the PCs it connected to: keep both, the newer
      // side's value first, field by field.
      const m = {};
      for (const src of [lose.v, win.v]) {
        for (const [id, v] of Object.entries(src)) {
          if (!v || typeof v !== 'object') continue;
          const o = { ...(m[id] || {}) };
          for (const [k, x] of Object.entries(v)) if (String(x) !== '') o[k] = String(x);
          m[id] = o;
        }
      }
      r[g] = { v: m, t: Math.max(ta, tb) };
    } else {
      r[g] = win;
    }
  }
  return r;
}

// Constant-time compare so the key cannot be guessed by timing.
function same(x, y) {
  if (typeof x !== 'string' || typeof y !== 'string' || x.length !== y.length) return false;
  let d = 0;
  for (let i = 0; i < x.length; i++) d |= x.charCodeAt(i) ^ y.charCodeAt(i);
  return d === 0;
}

export default {
  async fetch(req, env) {
    const url = new URL(req.url);
    if (url.pathname !== '/sync') return new Response('not found', { status: 404 });
    const key = req.headers.get('x-church-sync') || '';
    if (req.method !== 'POST' || !env.SYNC_KEY || !same(key, env.SYNC_KEY)) {
      return new Response('forbidden', { status: 403 });
    }
    let incoming;
    try {
      incoming = await req.json();
    } catch {
      return new Response('bad json', { status: 400 });
    }
    const db = env.DB;
    const row = await db.prepare('SELECT body FROM doc WHERE id = 1').first();
    const stored = row ? JSON.parse(row.body) : {};
    // Stored first: on a tie the hub's copy wins, like the PC did before.
    const merged = merge(stored, incoming);
    const body = JSON.stringify(merged);
    if (!row || row.body !== body) {
      await db.prepare('INSERT INTO doc (id, body) VALUES (1, ?1) ON CONFLICT(id) DO UPDATE SET body = ?1')
        .bind(body).run();
    }
    return new Response(body, {
      headers: { 'content-type': 'application/json', 'cache-control': 'no-store' },
    });
  },
};
