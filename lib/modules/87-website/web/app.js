/* server-manager website. Shows only; asks with GET, and POST to log in and out.
   Everything that comes from the server is placed with textContent, never as HTML. */
'use strict';

// ---- small helpers -------------------------------------------------------------------------
const SVG = 'http://www.w3.org/2000/svg';
const add = (el, kids) => { for (const k of kids.flat(Infinity)) if (k !== null && k !== undefined && k !== false) el.append(k); return el; };
function h(tag, props, ...kids) {
  const el = document.createElement(tag);
  for (const [k, v] of Object.entries(props || {})) {
    if (v === null || v === undefined || v === false) continue;
    if (k === 'class') el.className = v;
    else if (k.startsWith('on')) el.addEventListener(k.slice(2), v);
    else el.setAttribute(k, v);
  }
  return add(el, kids);
}
function s(tag, props, ...kids) {
  const el = document.createElementNS(SVG, tag);
  for (const [k, v] of Object.entries(props || {})) el.setAttribute(k, v);
  return add(el, kids);
}
const ICONS = {
  home: 'M4 11l8-7 8 7v8a1 1 0 0 1-1 1h-4v-6H9v6H5a1 1 0 0 1-1-1z',
  live: 'M3 12h4l3-8 4 16 3-8h4',
  box: 'M12 3l8 4.5v9L12 21l-8-4.5v-9zM4 7.500l8 4.500 8-4.500M12 12v9',
  lock: 'M12 3l7 3v5c0 5-3 8-7 10-4-2-7-5-7-10V6zM9 12l2 2 4-4',
  more: 'M4 12a1 1 0 1 0 2 0 1 1 0 1 0-2 0M11 12a1 1 0 1 0 2 0 1 1 0 1 0-2 0M18 12a1 1 0 1 0 2 0 1 1 0 1 0-2 0',
  log: 'M5 5h14M5 10h14M5 15h9M5 20h6',
  bell: 'M6 16v-5a6 6 0 0 1 12 0v5l2 2H4zM10 21h4',
  save: 'M4 4h16v5H4zM6 9v11h12V9M10 13h4',
  up: 'M12 20V6M6 11l6-6 6 6',
  set: 'M4 7h9M18 7h2M4 17h2M11 17h9M13.500 7a2 2 0 1 0 4 0 2 2 0 1 0-4 0M6.500 17a2 2 0 1 0 4 0 2 2 0 1 0-4 0',
  db: 'M5 6c0-1.700 3.100-3 7-3s7 1.300 7 3-3.100 3-7 3-7-1.300-7-3v12c0 1.700 3 3 7 3s7-1.300 7-3V6M5 12c0 1.700 3 3 7 3s7-1.300 7-3',
  good: 'M5 13l4.500 4.500L19 7', look: 'M12 5v8M12 18v.010', bad: 'M6 6l12 12M18 6L6 18', mute: 'M6 12h12',
  go: 'M9 5l7 7-7 7', back: 'M15 5l-7 7 7 7', again: 'M20 11a8 8 0 1 0-2.500 6.500M20 5v6h-6',
};
const icon = (n) => s('svg', { class: 'ic', viewBox: '0 0 24 24', 'aria-hidden': 'true' }, s('path', { d: ICONS[n] }));
const pill = (tone, text) => h('span', { class: 'pill ' + tone }, icon(tone), text);
const note = (text) => h('p', { class: 'note' }, text);

const bytes = (n) => {
  if (n === null || n === undefined || isNaN(n)) return '-';
  const u = ['B', 'KB', 'MB', 'GB', 'TB']; let i = 0;
  while (n >= 1024 && i < 4) { n /= 1024; i++; }
  return `${n >= 100 || i < 2 ? Math.round(n) : n.toFixed(1)} ${u[i]}`;
};
const rate = (n) => bytes(n) + '/s';
const pct = (n) => `${Math.round(n)}%`;
const L = 'th-TH-u-ca-gregory';
const clock = (t) => new Date(t * 1000).toLocaleTimeString(L, { hour: '2-digit', minute: '2-digit' });
const day = (t) => new Date(t * 1000).toLocaleDateString(L, { day: 'numeric', month: 'short' });
const when = (t) => `${day(t)} ${clock(t)}`;
// times the server writes as text ("2026-12-29 03:30") stay in the server's own time
const stamp = (x) => { const m = /^(\d{4})-(\d\d)-(\d\d)[ _T](\d\d):?(\d\d)/.exec(x || ''); return m ? `${new Date(+m[1], m[2] - 1, +m[3]).toLocaleDateString(L, { day: 'numeric', month: 'short' })} ${m[4]}:${m[5]}` : x || '-'; };
const span = (sec) => { const d = Math.floor(sec / 86400), o = Math.floor(sec % 86400 / 3600), m = Math.floor(sec % 3600 / 60); return d ? `${d} วัน ${o} ชม.` : o ? `${o} ชม. ${m} นาที` : `${m} นาที`; };

// ---- asking the server ---------------------------------------------------------------------
// how often a topic is asked again while its page is open, seconds
const EVERY = { live: 2, state: 15, procs: 5, services: 10, docker: 10, alerts: 10, apps: 15, databases: 30, ports: 30, security: 300, updates: 300, drive: 600, history: 60 };
const store = {}, due = {}, busy = {};
let page = null, lostAt = 0, okAt = 0, denied = false;
let need = null, era = 0;                    // need: why there is no data (log in), era: one per log in or out

const address = (n) => n === 'live' || n === 'state' ? '/api/' + n
  : n.startsWith('history:') ? '/api/history?range=' + n.slice(8)
  : n.startsWith('log:') ? '/api/log?id=' + encodeURIComponent(n.slice(4))
  : '/api/topic/' + n;

async function ask(name, again) {            // again: the server reads it now instead of using its last answer
  if (busy[name]) return;
  busy[name] = true;
  const mine = era;
  try {
    const stop = new AbortController(), timer = setTimeout(() => stop.abort(), 40000);
    const r = await fetch(address(name) + (again && address(name).startsWith('/api/topic/') ? '?again=1' : ''), { signal: stop.signal, cache: 'no-store' });
    clearTimeout(timer);
    if (r.status === 403) { denied = true; return show(); }
    if (mine !== era) return;                 // asked before logging in or out
    if (r.status === 401) return locked((await r.json()).error);
    if (r.status >= 500) throw new Error('server');
    const a = r.status === 404 ? { ok: false, error: 'unknown' } : await r.json();
    store[name] = 'ok' in a ? a : 'at' in a || 'points' in a ? { ok: true, data: a } : undefined;
    okAt = Date.now(); lostAt = 0;
  } catch (_) {
    lostAt = lostAt || Date.now();
  } finally {
    busy[name] = false;
    const again = name === 'state' && store.state?.data?.pending?.length ? 2 : !store[name] ? 2 : EVERY[name.split(':')[0]] || 60;
    due[name] = name.startsWith('log:') && store[name] ? Infinity : Date.now() + again * 1000;
    connection();
    page?.widgets.forEach((w) => w.topics.includes(name) && w.update());
  }
}

// logged out: nothing that was read stays in the page
function locked(why) {
  if (need) return;
  era++; need = why; okAt = lostAt = 0;
  for (const k of Object.keys(store)) delete store[k];
  show();
}
function send(path, body) {
  return fetch(path, { method: 'POST', cache: 'no-store', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body) });
}
async function logOut() {
  try { if ((await send('/api/logout', {})).ok) locked('login'); } catch (_) { lostAt = lostAt || Date.now() - 3001; connection(); }
}
function logIn() {
  if (need === 'no-login-set') return h('section', { class: 'card login' }, h('h1', null, 'ยังไม่ได้ตั้งรหัสผ่าน'), h('p', { class: 'note' }, 'ตั้งบน server ที่เมนู Website > User name and password แล้วเปิดหน้านี้ใหม่'),
    h('button', { class: 'btn', type: 'button', onclick: () => location.reload() }, icon('again'), 'เปิดใหม่'));
  const user = h('input', { id: 'user', name: 'username', autocomplete: 'username', autocapitalize: 'none', autocorrect: 'off', spellcheck: 'false', required: '' });
  const word = h('input', { id: 'word', name: 'password', type: 'password', autocomplete: 'current-password', required: '' });
  const say = h('p', { class: 'say', role: 'alert' }), go = h('button', { class: 'btn go', type: 'submit' }, 'เข้าสู่ระบบ');
  const submit = async (e) => {
    e.preventDefault(); go.disabled = true; say.textContent = '';
    try {
      const r = await send('/api/login', { user: user.value.trim(), password: word.value });
      if (r.ok) { era++; need = null; for (const k of Object.keys(due)) delete due[k]; return show(); }
      if (r.status === 403) { denied = true; return show(); }
      const a = await r.json();
      say.textContent = a.error === 'wait' ? `ใส่ผิดหลายครั้ง ลองใหม่ได้ในอีก ${a.seconds < 60 ? `${a.seconds} วินาที` : `${Math.ceil(a.seconds / 60)} นาที`}` : a.error === 'wrong' ? 'ชื่อผู้ใช้หรือรหัสผ่านไม่ถูกต้อง' : 'เข้าสู่ระบบไม่ได้ เปิดหน้านี้ใหม่แล้วลองอีกครั้ง';
      if (a.error === 'wrong') { word.value = ''; word.focus(); }
    } catch (_) { say.textContent = 'ติดต่อ server ไม่ได้ ตรวจว่า Tailscale เชื่อมต่ออยู่'; }
    go.disabled = false;
  };
  return h('form', { class: 'card login', onsubmit: submit }, h('h1', null, 'เข้าสู่ระบบ'), h('p', { class: 'sub' }, location.hostname.split('.')[0]),
    h('label', { for: 'user' }, 'ชื่อผู้ใช้'), user, h('label', { for: 'word' }, 'รหัสผ่าน'), word, say, go);
}

function tick() {
  if (document.hidden || denied || need || !page) return;
  for (const n of new Set(page.widgets.flatMap((w) => w.topics))) if (Date.now() >= (due[n] || 0)) ask(n);
}
setInterval(tick, 500);
document.addEventListener('visibilitychange', tick);

// ---- pull down to read everything on the page again ------------------------------------------
const wait = (ms) => new Promise((r) => setTimeout(r, ms));
async function readAgain() {
  if (denied || need || !page) return location.reload();
  const now = async (n) => { while (busy[n]) await wait(50); if (!need && !denied) await ask(n, true); };
  const names = new Set(page.widgets.flatMap((w) => w.topics)), mine = era;
  if (!names.size) names.add('state');        // a page of links: still show that the server answers
  const all = (async () => {
    await Promise.all([...names].filter((n) => n !== 'state').map(now));
    if (names.has('state') && mine === era) await now('state');    // after the others: it is made from their answers
  })();
  await Promise.race([Promise.all([all, wait(500)]), wait(12000)]);  // a slow one goes on by itself
  if (lostAt) { lostAt = Math.min(lostAt, Date.now() - 3001); connection(); }
}
function pullToRefresh() {
  const el = document.getElementById('pull'), FAR = 64;
  let from = null, far = 0, on = false, reading = false;
  const place = (px) => { el.style.transform = `translate(-50%,${px}px)`; el.style.opacity = Math.min(1, px / 40); el.firstChild.style.transform = `rotate(${px * 3}deg)`; };
  const away = () => { el.classList.add('ease'); place(0); };
  el.append(h('i', null, icon('again')), h('span', { class: 'hush' }));
  const move = (e) => {
    if (!from) return;
    const dx = e.touches[0].clientX - from.x, dy = e.touches[0].clientY - from.y;
    if (!on) {
      if (Math.abs(dx) < 6 && Math.abs(dy) < 6) return;
      if (e.touches.length > 1 || dy <= Math.abs(dx)) { from = null; return; }     // scrolling, or along a chart
      on = true; el.classList.remove('ease');
    }
    if (e.cancelable) e.preventDefault();      // not the browser's own reload as well
    far = Math.max(0, Math.min(100, dy * 0.5)); place(far); el.classList.toggle('far', far >= FAR);
  };
  const end = async (e) => {
    const go = on && e.type === 'touchend' && far >= FAR, pulled = on;
    from = null; on = false; el.classList.remove('far');
    if (pulled && !go) away();
    if (!go) return;
    reading = true; el.classList.add('ease', 'reading'); place(FAR); el.lastChild.textContent = 'กำลังอ่านใหม่';
    try { await readAgain(); } finally { reading = false; el.classList.remove('reading'); el.lastChild.textContent = ''; away(); }
  };
  addEventListener('touchstart', (e) => {
    if (reading || on || e.touches.length > 1) return;
    const t = e.target, inner = t.closest?.('.scroll');
    if (scrollY > 0 || (visualViewport?.scale || 1) > 1.01 || inner?.scrollTop > 0) return;
    from = { x: e.touches[0].clientX, y: e.touches[0].clientY }; far = 0;
    // on the touched element itself: when a widget is drawn again under the finger, the
    // rest of the touch no longer reaches the page
    const stop = (x) => { t.removeEventListener('touchmove', move); t.removeEventListener('touchend', stop); t.removeEventListener('touchcancel', stop); end(x); };
    t.addEventListener('touchmove', move, { passive: false }); t.addEventListener('touchend', stop); t.addEventListener('touchcancel', stop);
  }, { passive: true });
}

const isLost = () => lostAt > 0 && Date.now() - lostAt > 3000;
function connection() {
  const lost = isLost(), t = document.getElementById('toast');
  if (document.body.classList.toggle('lost', lost) === t.hidden) page?.widgets[0].update();   // the state on top must not stay "fine"
  t.hidden = !lost;
  if (lost) t.textContent = okAt ? `ขาดการเชื่อมต่อ ตัวเลขเมื่อ ${clock(okAt / 1000)}` : 'ติดต่อ server ไม่ได้ กำลังลองใหม่';
}
setInterval(connection, 1000);

// ---- widgets -------------------------------------------------------------------------------
// a widget draws itself again only when its data changed, so scrolling and open lists stay put
function widget({ title, icon: ic, topics = [], cls = '', href, tools, draw, quiet }) {
  const body = h('div'), el = h(href ? 'a' : 'section', { class: 'card ' + cls, href });
  if (ic) el.append(icon(ic));
  if (title) el.append(tools ? h('div', { class: 'top' }, h('h2', null, title), tools) : h('h2', null, title));
  el.append(body);
  let key = null;
  const update = () => {
    const a = topics.map((t) => store[t]);
    const next = JSON.stringify(a.map((x) => x && [x.ok, x.stale, x.error, x.data]));
    if (next === key) return;
    key = next;
    const open = new Set([...body.querySelectorAll('details[open]')].map((d) => d.dataset.key));
    let out;
    if (a.some((x) => !x)) out = quiet ? [] : note('กำลังอ่าน…');
    else if (a.some((x) => !x.ok)) out = note('อ่านข้อมูลนี้ไม่ได้ จะลองใหม่เอง');
    else {
      try { out = draw(...a.map((x) => x.data)); } catch (e) { console.error(e); out = note('แสดงข้อมูลนี้ไม่ได้'); }
      const old = a.find((x) => x.stale);
      if (old) out = [out, h('p', { class: 'old' }, `อ่านใหม่ไม่ได้ นี่คือข้อมูลเมื่อ ${when(old.at)}`)];
    }
    body.replaceChildren(); add(body, [out]);
    body.querySelectorAll('details').forEach((d) => { if (open.has(d.dataset.key)) d.open = true; });
    if (quiet) el.hidden = !body.childNodes.length;
  };
  return { el, topics, update };
}

const row = ({ title, sub, end, href }) => h('li', { class: 'row' }, add(h(href ? 'a' : 'div', { href }), [
  h('div', { class: 't' }, h('b', null, title), sub && h('span', null, sub)),
  end !== undefined && end !== '' && h('div', { class: 'e' }, end), href && (() => { const i = icon('go'); i.classList.add('go'); return i; })()]));
const list = (items, empty) => items.length ? h('ul', null, items) : note(empty);
const fold = (key, title, ...kids) => h('details', { 'data-key': key }, h('summary', null, icon('go'), title), kids);
// the first few, the others behind "show all"
const some = (key, items, n, empty) => items.length <= n + 2 ? list(items, empty) : [list(items.slice(0, n)), fold(key, `ดูอีก ${items.length - n} รายการ`, list(items.slice(n)))];
const facts = (pairs) => h('dl', { class: 'kv' }, pairs.filter((p) => p && p[1] !== '' && p[1] !== null && p[1] !== undefined).map(([k, v]) => [h('dt', null, k), h('dd', null, v)]));
const small = (title, ic, href, topics, draw) => widget({ title, icon: ic, href, topics, cls: 's', draw: (...d) => { const [big, sub, tone] = draw(...d); return [h('p', { class: 'big' }, big), h('p', { class: 'sub ' + (tone || '') }, sub)]; } });
const meter = (p, c) => { const i = h('i'); i.style.width = Math.min(100, Math.max(0, p)) + '%'; return h('div', { class: 'meter ' + c }, i); };

function ring(name, c, value, sub) {
  const len = 163.4, v = Math.min(100, Math.max(0, value));
  return h('div', { class: 'ring c-' + c },
    s('svg', { viewBox: '0 0 62 62', role: 'img', 'aria-label': `${name} ${pct(value)}` },
      s('circle', { class: 'bg', cx: 31, cy: 31, r: 26 }),
      v >= 0.5 && s('circle', { class: 'fg', cx: 31, cy: 31, r: 26, 'stroke-dasharray': `${v / 100 * len} 400` }),
      (() => { const t = s('text', { x: 31, y: 36 }); t.textContent = pct(value); return t; })()),
    name, sub && h('span', { class: 'sub' }, sub));
}

// ---- line chart: crosshair with values, arrow keys, and the same numbers as a table ---------
function chart({ key, points, step, series, max, unit, label, long }) {
  const fmt = long ? when : clock;
  if (points.length < 2) return note('กำลังเก็บข้อมูล กราฟจะเริ่มขึ้นในอีกไม่กี่นาที');
  const t0 = points[0][0], t1 = points[points.length - 1][0];
  let top = max;
  if (!top) {
    top = Math.max(1024, ...points.flatMap((p) => series.map((x) => p[x.at])));
    const base = 1024 ** Math.floor(Math.log(top) / Math.log(1024));
    top = [1, 2, 5, 10, 20, 50, 100, 200, 500, 1024].find((n) => n * base >= top) * base;
  }
  const X = (t) => (t - t0) / (t1 - t0) * 600, Y = (v) => 100 - Math.min(v, top) / top * 100;
  const svg = s('svg', { viewBox: '0 0 600 100', preserveAspectRatio: 'none', 'aria-hidden': 'true' },
    [0, 50, 100].map((y) => s('line', { class: 'gr', x1: 0, x2: 600, y1: y, y2: y })));
  for (const x of series) {
    const runs = [[]];                                  // a gap in time is a gap in the line
    points.forEach((p, i) => { if (i && p[0] - points[i - 1][0] > step * 2.5) runs.push([]); runs[runs.length - 1].push([X(p[0]), Y(p[x.at])]); });
    for (const r of runs) {
      const d = 'M' + r.map((a) => a.map((n) => n.toFixed(1)).join(' ')).join('L') + (r.length === 1 ? 'h.1' : '');
      const g = s('g', { class: 'c-' + x.c });
      if (series.length === 1 && r.length > 1) g.append(s('path', { class: 'ar', d: `${d}L${r[r.length - 1][0]} 100L${r[0][0]} 100Z` }));
      g.append(s('path', { class: 'ln', d }));
      svg.append(g);
    }
  }
  const cur = h('div', { class: 'cur', hidden: '' }), tip = h('div', { class: 'tip', hidden: '', role: 'status' });
  const plot = h('div', { class: 'plot', tabindex: '0', role: 'img', 'aria-label': `${label} ตั้งแต่ ${fmt(t0)} ถึง ${fmt(t1)} กดลูกศรซ้ายขวาเพื่อดูค่า` },
    svg, [[0, top], [50, top / 2], [100, 0]].map(([y, v]) => { const e = h('span', { class: 'yl', 'aria-hidden': 'true' }, unit(v).replace('/s', '')); e.style.top = y + '%'; return e; }), cur, tip);
  let at = -1;
  const point = (i) => {
    at = Math.max(0, Math.min(points.length - 1, i));
    const p = points[at], left = X(p[0]) / 6;
    cur.hidden = tip.hidden = false; cur.style.left = left + '%';
    tip.replaceChildren(); add(tip, [h('b', null, fmt(p[0])), series.map((x) => h('div', null, `${x.name} ${unit(p[x.at])}`))]);
    tip.style.left = left > 50 ? 'auto' : `calc(${left}% + 10px)`; tip.style.right = left > 50 ? `calc(${100 - left}% + 10px)` : 'auto';
  };
  const hide = () => { cur.hidden = tip.hidden = true; at = -1; };
  const move = (e) => {
    const b = plot.getBoundingClientRect(), t = t0 + (e.clientX - b.left) / b.width * (t1 - t0);
    point(points.reduce((best, p, i) => Math.abs(p[0] - t) < Math.abs(points[best][0] - t) ? i : best, 0));
  };
  plot.addEventListener('pointermove', move); plot.addEventListener('pointerdown', move);
  plot.addEventListener('pointerleave', hide); plot.addEventListener('blur', hide);
  plot.addEventListener('keydown', (e) => {
    const d = { ArrowLeft: -1, ArrowRight: 1 }[e.key];
    if (d) { e.preventDefault(); point(at < 0 ? points.length - 1 : at + d); }
  });
  const every = Math.max(1, Math.ceil(points.length / 48));
  return h('div', { class: 'chart' },
    series.length > 1 && h('p', null, series.map((x) => h('span', { class: 'key c-' + x.c }, h('i'), x.name))),
    plot, h('div', { class: 'xl', 'aria-hidden': 'true' }, [0, 1 / 3, 2 / 3, 1].map((f) => h('span', null, long ? day(t0 + f * (t1 - t0)) : clock(t0 + f * (t1 - t0))))),
    fold(key, 'ดูเป็นตาราง', h('div', { class: 'scroll' }, h('table', null,
      h('thead', null, h('tr', null, h('th', null, 'เวลา'), series.map((x) => h('th', null, x.name)))),
      h('tbody', null, points.filter((_, i) => i % every === 0).reverse().map((p) => h('tr', null, h('td', null, fmt(p[0])), series.map((x) => h('td', null, unit(p[x.at]))))))))));
}

// ---- words ---------------------------------------------------------------------------------
const TOPIC = { services: 'Services', disks: 'Disk', alerts: 'Alerts', docker: 'Docker', apps: 'Apps', databases: 'Database', security: 'Security', updates: 'Updates', backups: 'Backup' };
const KIND = { db: 'Database', server: 'Server' };
const LEVEL = { problem: ['bad', 'มีปัญหา'], look: ['look', 'ควรดู'], unknown: ['mute', 'ไม่แน่ใจ'], checking: ['mute', 'กำลังตรวจ'], lost: ['mute', 'ขาดการเชื่อมต่อ'], fine: ['good', 'ปกติ'] };
const REASON = {
  service_failed: (a) => [`${a.name} หยุดทำงานเพราะผิดพลาด`, 'ดู log ของ service นี้', '#/logs/svc:' + a.name],
  disk_full: (a) => [`Disk ${a.mount} ใช้ไป ${a.pct}%`, 'เกินเกณฑ์ที่ตั้งไว้ใน Alerts', '#/live'],
  disk_forecast: (a) => [`Disk ${a.mount} จะเต็มในราว ${a.days} วัน`, 'ประเมินจาก 14 วันล่าสุด', '#/live'],
  ram_full: (a) => [`RAM ใช้ไป ${a.pct}%`, 'เกินเกณฑ์ที่ตั้งไว้ใน Alerts', '#/live'],
  docker_stopped: () => ['Docker ไม่ทำงาน', 'แอปและฐานข้อมูลหยุดไปด้วย', '#/apps'],
  app_down: (a) => [`${a.name} ${a.state === 'unhealthy' ? 'ทำงานผิดปกติ' : 'ล่ม'}`, 'ดูที่ Apps', '#/apps'],
  container_down: (a) => [`container ${a.name} ล่ม`, 'ดู log ของ container นี้', '#/logs/ct:' + a.name],
  container_unhealthy: (a) => [`container ${a.name} ทำงานผิดปกติ`, 'healthcheck ไม่ผ่าน', '#/logs/ct:' + a.name],
  database_down: () => ['PostgreSQL ไม่ทำงาน', 'แอปที่ใช้ฐานข้อมูลจะทำงานไม่ได้', '#/apps'],
  security: (a) => [a.title, 'ดูที่ Security', '#/security'],
  security_updates: (a) => [`มีอัปเดตความปลอดภัย ${a.count} รายการ`, 'ติดตั้งจากเมนู Updates', '#/updates'],
  reboot: () => ['ต้อง reboot เพื่ออัปเดตให้เสร็จ', 'ทำได้จากเมนู Server Settings > Power', '#/updates'],
  backup_failed: (a) => [`${KIND[a.kind]} backup ไม่สำเร็จ`, `${stamp(a.at)} ${a.text}`, '#/backups'],
  backup_late: (a) => [`${KIND[a.kind]} backup ขาดไป`, `ครั้งล่าสุด ${stamp(a.at)}`, '#/backups'],
  unreadable: (a) => [`อ่าน ${TOPIC[a.topic] || a.topic} ไม่ได้`, 'จะลองใหม่เอง', ''],
};
const TONE = { problem: 'bad', look: 'look', unknown: 'mute' };
const APP = { up: ['good', 'ออนไลน์'], starting: ['mute', 'กำลังเริ่ม'], unhealthy: ['bad', 'ผิดปกติ'], down: ['bad', 'ล่ม'], stopped: ['mute', 'หยุดไว้'], new: ['mute', 'ยังไม่ deploy'], unknown: ['mute', 'ไม่ทราบ'] };
const DOCKER = { none: 'ยังไม่ได้ติดตั้ง Docker', stopped: 'Docker ไม่ทำงาน เปิดได้จากเมนู Docker > Start Docker' };
const RESULT = { OK: ['good', 'สำเร็จ'], ROLLBACK: ['look', 'ย้อนเวอร์ชัน'], 'ROLLED-BACK': ['look', 'ย้อนกลับแล้ว'], PARTIAL: ['look', 'สำเร็จบางส่วน'], FAILED: ['bad', 'ไม่สำเร็จ'], 'BUILD-FAILED': ['bad', 'build ไม่ผ่าน'], SKIPPED: ['mute', 'ข้าม'] };
const result = (r) => { const [tone, text] = RESULT[r] || ['mute', r || 'ไม่ทราบ']; return pill(tone, text); };
const up = (d) => d.state === 'ready' || d.state === 'nocompose';
const container = (c) => c.down ? pill('bad', 'ล่ม') : c.health === 'unhealthy' ? pill('bad', 'ผิดปกติ') : c.state === 'running' ? pill('good', 'ทำงาน') : pill('mute', 'หยุด');
const SCHEDULE = (x) => x === 'off' ? 'ปิด' : `ทุกวัน ${x}`;

// ---- widgets used on more than one page ----------------------------------------------------
const stateHead = () => widget({ topics: ['state'], cls: 'w4', quiet: true, draw: (d) => d.reasons.length ? list(d.reasons.map((r) => {
  const [title, sub, href] = (REASON[r.code] || (() => [r.code, '', '']))(r.args);
  return row({ title, sub, href: href || undefined, end: pill(TONE[r.level], LEVEL[r.level][1]) });
})) : [] });
const rootDisk = (d) => d.items.find((i) => i.mount === '/') || d.items[0];
const rings = (cls) => widget({ topics: ['live', 'disks'], cls, draw: (v, d) => {
  const r = rootDisk(d);
  return h('div', { class: 'rings' }, ring('CPU', 'cpu', v.cpu, `${v.cores} core`), ring('RAM', 'ram', v.ram_pct, bytes(v.ram_total)),
    r && ring('Disk', 'disk', 100 * r.used / r.size, `เหลือ ${bytes(r.size - r.used)}`), ring('Swap', 'swap', v.swap_pct, v.swap_total ? bytes(v.swap_total) : 'ไม่มี'));
} });
const appRow = (a) => { const [tone, text] = APP[a.state] || APP.unknown; return row({ title: a.name, sub: a.last_at ? `deploy ล่าสุด ${stamp(a.last_at)}` : 'ยังไม่เคย deploy', end: pill(tone, text) }); };
// one app: is it up, open it, how the last deploy went; the rest is behind "details"
const WHO = { public: 'ทุกคนเปิดได้', private: 'เฉพาะใน Tailscale' };
function appCard(a, history) {
  const [tone, text] = APP[a.state] || APP.unknown, web = (url) => /^https:\/\/[A-Za-z0-9.:-]+$/.test(url), who = (m) => WHO[m] || 'เฉพาะบน server';
  const sites = a.sites || [{ url: a.url, mode: a.mode }];       // sites = an app with several frontends
  const [rtone, rtext] = RESULT[a.last_result] || ['mute', a.last_result], last = history.find((x) => x.app === a.name);
  return h('section', { class: 'app' },
    h('div', { class: 'top' }, h('h3', null, a.name), pill(tone, text)),
    sites.map((s) => h('p', { class: 'sub' }, s.service && h('b', null, s.service + ' '), web(s.url) ? s.url.slice(8) : s.url)),
    h('p', { class: 'dep' }, a.last_at ? ['deploy ล่าสุด ', stamp(a.last_at), ' ', h('b', { class: rtone }, rtext)] : 'ยังไม่เคย deploy'),
    last && last.result !== 'OK' && last.result !== 'ROLLBACK' && last.text && h('p', { class: 'why ' + rtone }, last.text),
    h('div', { class: 'acts' }, sites.map((s) => web(s.url) && h('a', { class: 'btn go', href: s.url, target: '_blank', rel: 'noopener noreferrer' }, s.service ? 'เปิด ' + s.service : 'เปิดเว็บ')),
      a.last_at && h('a', { class: 'btn', href: '#/logs/app:' + a.name }, 'ดู log deploy')),
    fold('app:' + a.name, 'รายละเอียด', facts([...sites.map((s) => [s.service ? s.service + ' เปิดได้โดย' : 'ใครเปิดได้', who(s.mode)]), ['Repo', a.repo], ['Branch', a.branch], ['เวอร์ชัน', a.sha]])));
}

let range = '24h';
const RANGE = { '1h': '1 ชม.', '24h': '24 ชม.', '30d': '30 วัน' };
const picker = () => h('div', { class: 'seg', role: 'group', 'aria-label': 'ช่วงเวลา' }, Object.entries(RANGE).map(([k, t]) =>
  h('button', { type: 'button', 'aria-pressed': String(k === range), onclick: () => { range = k; show(false); } }, t)));
const graph = (title, r, series, more, cls = '') => widget({ title, topics: ['history:' + r], cls, draw: (d) => {
  const peak = series.length === 1 && d.points.length ? Math.max(...d.points.map((p) => p[series[0].at])) : null;
  return [peak !== null && h('p', { class: 'sub' }, `สูงสุด ${more.unit(peak)}`), chart({ key: title, points: d.points, step: d.step, series, label: title, long: r === '30d', ...more })];
} });
const S = { cpu: { name: 'CPU', at: 1, c: 'cpu' }, ram: { name: 'RAM', at: 2, c: 'ram' }, swap: { name: 'Swap', at: 3, c: 'swap' }, rx: { name: 'รับ', at: 4, c: 'cpu' }, tx: { name: 'ส่ง', at: 5, c: 'ram' } };

// ---- pages ---------------------------------------------------------------------------------
const PAGES = {
  '': { tab: 'Dashboard', icon: 'home', title: () => { const o = new Date().getHours(); return o < 5 || o >= 18 ? 'สวัสดีตอนค่ำ' : o < 12 ? 'สวัสดีตอนเช้า' : 'สวัสดีตอนบ่าย'; }, sub: (d) => d.live && `server ทำงานมา ${span(d.live.uptime)}`, build: () => [
    stateHead(), rings('rg'),
    graph('CPU 24 ชั่วโมง', '24h', [S.cpu], { max: 100, unit: pct }),
    small('Docker', 'box', '#/apps', ['docker'], (d) => {
      if (!up(d)) return ['-', d.state === 'none' ? 'ยังไม่ได้ติดตั้ง' : 'ไม่ทำงาน', d.state === 'none' ? '' : 'bad'];
      const run = d.containers.filter((c) => c.state === 'running').length, bad = d.containers.filter((c) => c.down || c.health === 'unhealthy').length;
      return [run, bad ? `มีปัญหา ${bad} ตัว` : run === d.containers.length ? 'กำลังรันทั้งหมด' : `กำลังรัน จาก ${d.containers.length}`, bad ? 'bad' : ''];
    }),
    small('Alerts', 'bell', '#/alerts', ['alerts'], (d) => d.enabled ? [d.active.length, d.active.length ? 'เรื่องที่ค้างอยู่' : 'ไม่มีเรื่องค้าง', d.active.length ? 'bad' : ''] : ['ปิด', 'ยังไม่ได้เปิดการตรวจ server', 'look']),
    small('Database', 'db', '#/apps', ['databases'], (d) => d.state === 'none' ? ['-', 'ยังไม่ได้ติดตั้ง'] : d.state !== 'healthy' ? ['-', 'ไม่ทำงาน', 'look'] : [bytes(d.items.reduce((a, i) => a + i.bytes, 0)), `${d.items.length} ฐานข้อมูล`]),
    small('Backup', 'save', '#/backups', ['backups'], (d) => {
      const b = [d.db, d.server].filter((x) => x.last_at).sort((x, y) => x.last_at < y.last_at ? 1 : -1)[0];
      return b ? [b.last_at.slice(11), `${stamp(b.last_at).replace(/ \d\d:\d\d$/, '')} ${(RESULT[b.last_result] || ['', 'ไม่ทราบ'])[1]}`, (RESULT[b.last_result] || [''])[0]] : ['-', 'ยังไม่เคย backup', 'look'];
    }),
    widget({ title: 'Apps', href: '#/apps', topics: ['apps'], draw: (d) => list(d.apps.map(appRow), 'ยังไม่มีแอป สร้างได้จากเมนู Deploy > Apps > Create app') }),
    small('Updates', 'up', '#/updates', ['updates'], (d) => [d.pending, d.security ? `เป็นความปลอดภัย ${d.security}` : 'ที่รออยู่', d.security ? 'look' : '']),
    small('Security', 'lock', '#/security', ['security'], (d) => { const n = d.items.filter((i) => i.level === 'CRIT' || i.level === 'WARN').length; return [n, n ? 'เรื่องที่ควรดู' : 'ผ่านทุกข้อ', n ? 'look' : 'good']; }),
  ] },

  live: { tab: 'Live Status', icon: 'live', title: 'Live Status', sub: () => 'ตัวเลขสดทุก 2 วินาที', tools: picker, build: () => [
    rings('rg'),
    widget({ title: 'ตอนนี้', topics: ['live'], draw: (v) => facts([['Load 1 / 5 / 15 นาที', v.load.map((x) => x.toFixed(2)).join(' / ')], ['RAM ที่ใช้', `${bytes(v.ram_used)} จาก ${bytes(v.ram_total)}`], ['Swap ที่ใช้', v.swap_total ? `${bytes(v.swap_used)} จาก ${bytes(v.swap_total)}` : 'ไม่มี'], ['Network รับ', rate(v.rx)], ['Network ส่ง', rate(v.tx)], ['เปิดมาแล้ว', span(v.uptime)]]) }),
    graph('CPU', range, [S.cpu], { max: 100, unit: pct }), graph('RAM', range, [S.ram], { max: 100, unit: pct }),
    graph('Network', range, [S.rx, S.tx], { unit: rate }), graph('Swap', range, [S.swap], { max: 100, unit: pct }),
    widget({ title: 'Disk', topics: ['disks'], draw: (d) => list(d.items.map((i) => h('li', { class: 'row' }, h('div', null, h('div', { class: 't' },
      h('b', null, i.mount), meter(100 * i.used / i.size, 'c-disk'),
      h('span', null, i.forecast === 'grow' ? `จะเต็มในราว ${i.days} วัน` : i.forecast === 'flat' ? 'ขนาดไม่เพิ่ม' : 'ต้องมีข้อมูล 3 วันจึงประเมินวันเต็มได้')),
      h('div', { class: 'e' }, pct(100 * i.used / i.size), h('div', { class: 'sub' }, `เหลือ ${bytes(i.size - i.used)}`))))), 'ไม่พบ disk') }),
    widget({ title: 'โปรแกรมที่ใช้มากที่สุด', topics: ['procs'], draw: (d) => {
      const f = (p, main) => row({ title: p.name, sub: `${p.user}, PID ${p.pid}`, end: main });
      return [h('p', { class: 'sub' }, 'ตาม CPU (100% = 1 core)'), list(d.cpu.slice(0, 5).map((p) => f(p, `${p.cpu}%`)), '-'), h('p', { class: 'sub' }, 'ตาม RAM'), list(d.ram.slice(0, 5).map((p) => f(p, bytes(p.rss_kb * 1024))), '-')];
    } }),
    widget({ title: 'Services', topics: ['services'], draw: (d) => !d.systemd ? note('server นี้ไม่ใช้ systemd') : [
      d.failed.length ? list(d.failed.map((n) => row({ title: n, href: '#/logs/svc:' + n, end: pill('bad', 'ผิดพลาด') }))) : h('p', null, pill('good', 'ไม่มีตัวที่ผิดพลาด')),
      fold('running', `กำลังทำงาน ${d.running.length} ตัว`, list(d.running.map((x) => row({ title: x.name, sub: x.desc, href: '#/logs/svc:' + x.name }))))] }),
    widget({ title: 'Port ที่เปิด', topics: ['ports'], draw: (d) => {
      const f = (p) => row({ title: `${p.port} ${p.proto}`, sub: [p.program, p.name].filter((x) => x && x !== '-').join(', ') || 'ไม่ทราบโปรแกรม', end: p.scope !== 'public' ? 'เฉพาะเครื่องนี้' : p.rule === 'allowed' ? pill('look', 'เปิดให้ภายนอก') : p.rule.startsWith('BLOCKED') ? pill('good', 'firewall กั้น') : pill('look', 'ไม่มี firewall') });
      const pub = d.items.filter((p) => p.scope === 'public'), loc = d.items.filter((p) => p.scope !== 'public');
      return [some('pub', pub.map(f), 8, 'ไม่มี port ที่เครื่องอื่นเข้าถึงได้'), loc.length > 0 && fold('loc', `เฉพาะเครื่องนี้ ${loc.length} port`, list(loc.map(f)))];
    } }),
    widget({ title: 'คนที่ login อยู่', topics: ['procs'], draw: (d) => list(d.sessions.map((x) => row({ title: x.user, sub: `จาก ${x.from}`, end: x.since })), 'ไม่มีใคร login อยู่') }),
  ] },

  apps: { tab: 'Apps', icon: 'box', title: 'Apps', sub: () => 'แอป Docker และฐานข้อมูล', build: () => [
    widget({ title: 'แอป', topics: ['apps'], cls: 'w4', draw: (d) => d.apps.length ? h('div', { class: 'apps' }, d.apps.map((a) => appCard(a, d.history))) : note('ยังไม่มีแอป สร้างได้จากเมนู Deploy > Apps > Create app') }),
    widget({ title: 'ประวัติ deploy', topics: ['apps'], draw: (d) => some('hist', d.history.map((x) => row({ title: `${x.app} ${x.sha}`, sub: `${stamp(x.at)}${x.result === 'OK' ? '' : ', ' + x.text}`, end: result(x.result) })), 6, 'ยังไม่เคย deploy') }),
    widget({ title: 'Containers', topics: ['docker'], draw: (d) => !up(d) ? note(DOCKER[d.state]) : some('ct', d.containers.map((c) => row({ title: c.name, sub: [c.owner, c.cpu && `CPU ${c.cpu}`, c.mem && `RAM ${c.mem}`, c.ports !== '-' && `port ${c.ports}`].filter(Boolean).join(', '), href: '#/logs/ct:' + c.name, end: container(c) })), 8, 'ยังไม่มี container') }),
    widget({ title: 'ฐานข้อมูล', topics: ['databases'], draw: (d) => d.state === 'none' ? note('ยังไม่ได้ติดตั้ง PostgreSQL ติดตั้งได้จากเมนู Database') : [
      d.state === 'healthy' ? list(d.items.map((i) => row({ title: i.name, sub: `เชื่อมต่ออยู่ ${i.conns}`, end: bytes(i.bytes) })), 'ยังไม่มีฐานข้อมูล') : note(d.state === 'starting' ? 'PostgreSQL กำลังเริ่ม' : 'PostgreSQL ไม่ทำงาน'),
      facts([['รุ่น', d.image], ['ที่อยู่บน server', d.address]])] }),
    widget({ title: 'พื้นที่ที่ Docker ใช้', topics: ['dockerdisk'], draw: (d) => !up(d) ? note(DOCKER[d.state]) : [list(d.items.map((i) => row({ title: i.type, sub: `${i.count} รายการ ใช้อยู่ ${i.active}`, end: [bytes(i.bytes), h('div', { class: 'sub' }, `ลบได้ ${bytes(i.free)}`)] })), 'ไม่มีข้อมูล'),
      d.logs.length > 0 && fold('logs', 'ขนาด log ของแต่ละ container', list(d.logs.map((l) => row({ title: l.name, end: bytes(l.bytes) }))))] }),
    widget({ title: 'Port ของ Docker ที่เครื่องอื่นเข้าถึงได้', topics: ['docker'], draw: (d) => !up(d) ? note(DOCKER[d.state]) : d.open_ports.length ? [h('p', { class: 'sub' }, 'Docker เปิดเอง firewall (ufw) กั้นไม่ได้'), list(d.open_ports.map((p) => row({ title: p.container, end: p.port })))] : h('p', null, pill('good', 'ไม่มี')) }),
  ] },

  security: { tab: 'Security', icon: 'lock', title: 'Security', sub: () => 'ตรวจใหม่ทุก 10 นาที', build: () => [
    widget({ title: 'ผลตรวจ', topics: ['security'], draw: (d) => {
      const T = { CRIT: ['bad', 'ต้องแก้'], WARN: ['look', 'ควรดู'], INFO: ['mute', 'ข้อมูล'], OK: ['good', 'ผ่าน'] };
      const f = (i) => row({ title: i.title, end: pill(...T[i.level]) }), bad = ['CRIT', 'WARN', 'INFO'].flatMap((l) => d.items.filter((i) => i.level === l)), ok = d.items.filter((i) => i.level === 'OK');
      return [list(bad.map(f), 'ผ่านทุกข้อ'), fold('ok', `ผ่านแล้ว ${ok.length} ข้อ`, list(ok.map(f)))];
    } }),
    widget({ title: 'SSH', topics: ['security'], draw: (d) => [facts([['Login ด้วยรหัสผ่าน', { yes: pill('look', 'ได้'), no: pill('good', 'ไม่ได้') }[d.ssh.passwords] || '-'], ['Root login', { no: pill('good', 'ไม่ได้'), yes: pill('bad', 'ได้'), 'prohibit-password': pill('look', 'ด้วย key') }[d.ssh.root] || d.ssh.root], ['Login ผิดใน 24 ชม.', `${d.ssh.failed} ครั้ง จาก ${d.ssh.failed_ips} IP`]]),
      h('ul', null, row({ title: 'ใคร login บ้าง', sub: 'สำเร็จและไม่สำเร็จ 7 วันล่าสุด', href: '#/logs/logins' }))] }),
    widget({ title: 'fail2ban', topics: ['security'], draw: ({ fail2ban: f }) => !f.installed ? note('ยังไม่ได้ติดตั้ง ติดตั้งได้จากเมนู Security > fail2ban') : !f.running ? h('p', null, pill('bad', 'ไม่ทำงาน')) : [h('p', null, pill('good', 'ทำงาน')), list(f.jails.map((j) => h('li', { class: 'row' }, h('div', null, h('div', { class: 't' }, h('b', null, j.name), h('span', null, j.banned.join(', ') || 'ไม่มี IP ที่ถูกแบน')), h('div', { class: 'e' }, `แบน ${j.banned.length}`)))), 'ไม่มี jail')] }),
    widget({ title: 'Firewall', topics: ['security'], draw: ({ firewall: f }) => !f.installed ? note('ยังไม่ได้ติดตั้ง ufw ติดตั้งได้จากเมนู Security > Firewall') : [h('p', null, f.active ? pill('good', 'เปิดอยู่') : pill('look', 'ปิดอยู่')), fold('rules', 'กฎทั้งหมด', h('pre', null, f.rules)), h('ul', null, row({ title: 'การเชื่อมต่อที่ถูกกั้น', sub: '7 วันล่าสุด', href: '#/logs/firewall' }))] }),
  ] },

  more: { tab: 'เพิ่มเติม', icon: 'more', title: 'เพิ่มเติม', hub: true, build: () => [
    { el: h('section', { class: 'card' }, h('ul', null, ['logs', 'alerts', 'backups', 'updates', 'system'].map((k) => row({ title: PAGES[k].tab, sub: PAGES[k].about, href: '#/' + k })))), topics: [], update() {} },
    { el: h('section', { class: 'card' }, h('button', { class: 'btn out', type: 'button', onclick: logOut }, 'ออกจากระบบ')), topics: [], update() {} }] },

  logs: { tab: 'Logs', icon: 'log', title: 'Logs', parent: 'more', about: 'ทุก log ของ server แอป และ container', build: () => {
    const G = [['main', 'Server'], ['app', 'Deploy ล่าสุดของแอป'], ['container', 'Containers'], ['web', 'Web server'], ['service', 'Services']];
    return G.map(([g, title]) => widget({ title, topics: ['logs'], quiet: g !== 'main', draw: (d) => { const x = d.filter((l) => l.group === g); return x.length ? some(g, x.map((l) => row({ title: l.title, href: '#/logs/' + l.id })), g === 'service' ? 6 : 12) : []; } }));
  } },

  alerts: { tab: 'Alerts', icon: 'bell', title: 'Alerts', parent: 'more', about: 'เรื่องที่ค้างอยู่ และเกณฑ์ที่ตั้งไว้', build: () => [
    widget({ title: 'เรื่องที่ค้างอยู่', topics: ['alerts'], draw: (d) => d.enabled ? list(d.active.map((a) => row({ title: a.text, sub: `ตั้งแต่ ${when(a.since)}` })), 'ไม่มีเรื่องค้าง') : note(`การตรวจ server อัตโนมัติปิดอยู่ จึงไม่มีการเตือนเรื่อง Disk, RAM หรือ service ล่ม${d.telegram ? ' ส่วนข้อความเรื่อง deploy และ backup ยังส่งเข้า Telegram ตามปกติ' : ''} เปิดได้จากเมนู Alerts ข้อ Turn alerts ON`) }),
    widget({ title: 'การทำงาน', topics: ['alerts'], draw: (d) => facts([['ตรวจ server อัตโนมัติ', d.enabled ? pill('good', 'เปิดอยู่') : pill('look', 'ปิดอยู่')], ['Telegram', d.telegram ? 'ตั้งค่าแล้ว' : 'ยังไม่ได้ตั้งค่า'], ['ตรวจล่าสุด', d.last_run ? when(d.last_run) : 'ยังไม่เคย'], ['รายงานประจำวัน', d.daily_report || 'ปิด'], ['เตือนซ้ำทุก', `${d.repeat_hours} ชม.`], ['ทดสอบกู้คืน backup', d.restore_test === 'off' ? 'ปิด' : d.restore_test], ['ผลทดสอบล่าสุด', d.restore_last || 'ยังไม่เคย']]) }),
    widget({ title: 'เตือนเรื่องอะไรบ้าง', topics: ['alerts'], draw: (d) => {
      const T = { DISK: ['Disk', `ใช้ถึง ${d.disk_pct}%`], RAM: ['RAM', `ว่างต่ำกว่า ${d.ram_free_pct}%`], CPU: ['CPU', `load เกิน ${d.load_per_core} ต่อ core`], SWAP: ['Swap', `ใช้ถึง ${d.swap_pct}%`], SERVICE: ['Service ผิดพลาด'], SSHLOGIN: ['มีคน login ผ่าน SSH'], SSHFAIL: ['Login SSH ผิดหลายครั้ง', `ตั้งแต่ ${d.sshfail_count} ครั้ง`], REBOOT: ['Server เปิดใหม่'], OOM: ['RAM ไม่พอจนโปรแกรมถูกปิด'], UPDATES: ['อัปเดตความปลอดภัยและ reboot'], URLS: ['เว็บที่เฝ้าดูล่ม'], DOCKER: ['Container ล่ม'], FORECAST: ['Disk ใกล้เต็ม', `ภายใน ${d.forecast_days} วัน`] };
      return list(d.rules.map((r) => row({ title: (T[r.key] || [r.key])[0], sub: (T[r.key] || [])[1], end: r.on ? pill('good', 'เปิด') : pill('mute', 'ปิด') })));
    } }),
  ] },

  backups: { tab: 'Backups', icon: 'save', title: 'Backups', parent: 'more', about: 'ประวัติ backup บน server และ Google Drive', build: () => {
    const T = { db: 'ฐานข้อมูล', server: 'การตั้งค่า server' };
    const files = (k, x) => some(k, x.map((f) => { const m = /(\d{4}-\d\d-\d\d_\d{4})/.exec(f.name); return row({ title: m ? stamp(m[1]) : f.name, sub: f.name, end: bytes(f.bytes) }); }), 5, 'ยังไม่มีไฟล์');
    return [...['db', 'server'].map((k) => widget({ title: T[k], topics: ['backups'], draw: (d) => {
      const b = d[k];
      return [facts([['ครั้งล่าสุด', b.last_at ? stamp(b.last_at) : 'ยังไม่เคย'], ['ผล', b.last_at && result(b.last_result)], ['รายละเอียด', b.last_text], ['ตั้งเวลา', SCHEDULE(b.schedule)], ['เก็บไว้', `บน server ${b.keep_local} ชุด, Google Drive ${b.keep_drive} ชุด`]]), h('p', { class: 'sub' }, 'ไฟล์บน server'), files(k, b.files)];
    } })), ...['db', 'server'].map((k) => widget({ title: `${T[k]} บน Google Drive`, topics: ['drive'], draw: (d) => !d.connected ? note('ยังไม่ได้เชื่อม Google Drive เชื่อมได้จากเมนู Database > Backup') : !d.reachable ? note('ติดต่อ Google Drive ไม่ได้') : files('g' + k, d[k]) }))];
  } },

  updates: { tab: 'Updates', icon: 'up', title: 'Updates', parent: 'more', about: 'อัปเดตที่รออยู่ และรุ่นของ server-manager', build: () => [
    widget({ title: 'สถานะ', topics: ['updates'], draw: (d) => facts([['Reboot', d.reboot ? pill('look', 'ต้อง reboot') : pill('good', 'ไม่ต้อง')], ['อัปเดตความปลอดภัยเอง', d.auto ? pill('good', 'เปิดอยู่') : pill('look', 'ปิดอยู่')], ['server-manager', `v${d.version}`], ['รุ่นใหม่สุด', d.latest ? (d.latest === d.version ? 'ใช้รุ่นใหม่สุดแล้ว' : `v${d.latest}`) : 'ตรวจไม่ได้']]) }),
    widget({ title: 'ที่รออยู่', topics: ['updates'], draw: (d) => some('pkg', d.items.map((i) => row({ title: i.name, sub: `${i.current} เป็น ${i.new}`, end: i.security && pill('look', 'ความปลอดภัย') })), 12, 'ไม่มี ทุกอย่างเป็นรุ่นล่าสุด') }),
    { el: h('section', { class: 'card' }, h('ul', null, row({ title: 'ประวัติการติดตั้ง', href: '#/logs/updates' }))), topics: [], update() {} },
  ] },

  system: { tab: 'Server Settings', icon: 'set', title: 'Server Settings', parent: 'more', about: 'ชื่อ ระบบ เวลา network และงานที่ตั้งเวลาไว้', build: () => [
    widget({ title: 'เครื่องนี้', topics: ['system'], draw: (d) => facts([['ชื่อ', d.hostname], ['ระบบ', d.os], ['Kernel', d.kernel], ['ชนิดเครื่อง', d.machine], ['CPU', `${d.cores} core`], ['เปิดมาแล้ว', span(d.uptime)], ['เขตเวลา', d.timezone], ['เวลาตรงกับอินเทอร์เน็ต', d.synced ? pill('good', 'ตรง') : pill('look', 'ยังไม่ตรง')]]) }),
    widget({ title: 'Network', topics: ['system'], draw: (d) => facts([['IP สาธารณะ', d.public_ip || 'ไม่ทราบ'], ['Gateway', d.gateway], ['DNS', d.dns], ...d.ifaces.map((i) => [i.name, i.addr || i.state])]) }),
    widget({ title: 'คนที่มีสิทธิ์ admin (sudo)', topics: ['system'], draw: (d) => list(d.admins.map((a) => row({ title: a })), 'มีแค่ root') }),
    widget({ title: 'งานที่ตั้งเวลาไว้', topics: ['system'], draw: (d) => h('pre', null, d.tasks) }),
  ] },
};

function logPage(id) {
  const name = 'log:' + id, input = h('input', { type: 'search', placeholder: 'หาใน log นี้', 'aria-label': 'หาใน log นี้', autocomplete: 'off', oninput: () => { w.word = input.value.toLowerCase(); w.redraw(); } });
  const holder = h('div'), el = h('section', { class: 'card paper w4' }, holder);
  const w = { el, topics: [name], word: '', update() { this.redraw(); }, redraw() {
    const a = store[name]; holder.replaceChildren();
    if (!a) return holder.append(note('กำลังอ่าน…'));
    if (!a.ok) return holder.append(note(a.error === 'unknown' ? 'ไม่มี log นี้แล้ว' : 'อ่าน log นี้ไม่ได้ ลองกดอ่านใหม่'));
    const all = a.data.lines, hit = this.word ? all.filter((l) => l.toLowerCase().includes(this.word)) : all;
    holder.append(h('p', { class: 'sub' }, `${this.word ? `พบ ${hit.length} จาก ` : ''}${all.length} บรรทัด${a.data.newest_first ? ' ใหม่สุดอยู่บน' : ''} อ่านเมื่อ ${clock(a.at)}`),
      hit.length ? h('ol', { class: 'log' + (a.data.newest_first ? ' lines' : '') }, hit.map((l) => h('li', null, l || '\u00a0'))) : note(this.word ? 'ไม่พบคำนี้' : 'log ว่าง'));
  } };
  const again = h('button', { class: 'btn', type: 'button', onclick: () => { due[name] = 0; tick(); } }, icon('again'), 'อ่านใหม่');
  return { title: id.replace(/^(svc|ct|app|web):/, ''), sub: () => ({ svc: 'Log ของ service', ct: 'Log ของ container', app: 'Deploy ล่าสุด', web: 'Log ของ web server' }[id.split(':')[0]] || 'Log'), parent: 'logs', build: () => { delete store[name]; due[name] = 0; return [w]; }, bar: h('div', { class: 'tools' }, input, again) };
}

// ---- frame ---------------------------------------------------------------------------------
function show(top = true) {
  const main = document.getElementById('main');
  let raw = ''; try { raw = decodeURIComponent(location.hash.replace(/^#\/?/, '')); } catch (_) { /* a broken address opens the Dashboard */ }
  if (denied) { main.replaceChildren(h('div', { class: 'head' }, h('div', null, h('h1', null, 'บัญชีนี้ดูไม่ได้'), h('p', null, 'เปิดด้วยบัญชี Tailscale ที่ตั้งไว้ในเมนู Website > Allowed account')))); page = null; document.getElementById('tabs').hidden = true; return; }
  document.getElementById('tabs').hidden = Boolean(need);
  if (need) { page = null; document.title = 'server-manager'; main.replaceChildren(logIn()); return; }
  const key = raw.startsWith('logs/') ? 'logs' : PAGES[raw] ? raw : '', p = raw.startsWith('logs/') ? logPage(raw.slice(5)) : PAGES[key];
  const parent = p.parent, title = typeof p.title === 'function' ? p.title() : p.title;
  document.title = key === '' ? 'server-manager' : `${title} - server-manager`;
  const sub = h('p'), badge = h('span');
  const head = { el: h('header', { class: 'head' }, h('div', null, parent && h('a', { class: 'back', href: '#/' + parent }, icon('back'), PAGES[parent].tab), h('h1', null, title), sub), p.tools ? p.tools() : badge), topics: key === '' ? ['live', 'state'] : [], update() {
    sub.textContent = (p.sub && p.sub({ live: store.live?.data })) || '';
    if (key === '') { const st = store.state?.data, [tone, text] = LEVEL[isLost() ? 'lost' : st ? st.level : 'checking']; badge.replaceChildren(pill(tone, text)); }
  } };
  if (p.tools) head.el.style.flexWrap = 'wrap';
  const widgets = p.build();
  page = { widgets: [head, ...widgets] };
  main.replaceChildren(); add(main, [head.el, p.bar, h('div', { class: 'grid' }, widgets.map((w) => w.el))]);
  page.widgets.forEach((w) => w.update());
  const on = parent || key;
  const tabs = document.getElementById('tabs');
  tabs.replaceChildren(h('div', { class: 'brand' }, location.hostname.split('.')[0]));
  for (const [k, x] of Object.entries(PAGES)) tabs.append(h('a', { href: '#/' + k, class: x.hub ? 'hub' : x.parent ? 'more' : '', 'aria-current': k === key || (x.hub && on === 'more') || (x.hub && on === 'logs') ? 'page' : null }, icon(x.icon), x.tab));
  if (top) { scrollTo(0, 0); main.focus({ preventScroll: true }); }
  tick();
}
addEventListener('hashchange', () => show());
pullToRefresh();
show();
