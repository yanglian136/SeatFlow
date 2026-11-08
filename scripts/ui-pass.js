// Read-only UI acceptance pass over a deployed stack. Opt-in: no gate runs this.
//
//   node scripts/ui-pass.js                       # against https://127.0.0.1:8081 (container stack)
//   UI_PASS_ORIGIN=http://127.0.0.1:5173 node scripts/ui-pass.js   # against a Vite dev server
//
// Logs in as admin (captcha read from the stack's Redis) and as a demo student, then visits nine
// pages and asserts each landed on its route AND rendered its main content: every page lists
// characteristic content-area selectors (including its explicit empty state) and at least one must
// exist, so "route correct but content blank" fails. Writes nothing: no bookings, no marks-read, no
// config changes. Screenshots go to a temp dir (or UI_PASS_OUT) and the path is printed so a human
// can eyeball them.
//
// Needs: node with global fetch/WebSocket (>=22), a reachable stack, headless Edge (EDGE_PATH), and
// docker CLI for the captcha read. Exits 1 if any page fails, 2 if the environment is unusable.
const fs = require('fs');
const os = require('os');
const path = require('path');
const tls = require('tls');
const { execFileSync, spawn } = require('child_process');

const ROOT = path.resolve(__dirname, '..');
const ORIGIN = (process.env.UI_PASS_ORIGIN || 'https://127.0.0.1:8081').replace(/\/$/, '');
const OUT = process.env.UI_PASS_OUT || fs.mkdtempSync(path.join(os.tmpdir(), 'seatflow-ui-pass-'));
const EDGE = process.env.EDGE_PATH || 'C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe';
const PORT = process.env.UI_PASS_CDP_PORT || '9395';
const STUDENT = process.env.UI_PASS_STUDENT || 'demo0001';
const STUDENT_PW = process.env.UI_PASS_STUDENT_PW || 'Demo@123';
const ADMIN_PW_FILE = process.env.UI_PASS_ADMIN_PW_FILE || path.join(ROOT, 'secrets', 'admin_password.container.txt');
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
// The functional sweep stays tolerant (the browser runs with --ignore-certificate-errors and the
// API calls below use fetch), because a screenshot pass should report a broken page, not a broken
// root store. What it may NOT do is stay silent about trust: verifyTls() below switches verification
// back on and is the reason this script can now fail on the exact certificate that expired
// 2026-11-01 while every UI pass after it still printed "UI PASS".
process.env.NODE_TLS_REJECT_UNAUTHORIZED = '0';

// One handshake with verification turned on: chain to the local CA, name matching, lifetime.
async function verifyTls(origin) {
  const { hostname, port } = new URL(origin);
  const caPath = process.env.UI_PASS_CA || path.join(ROOT, 'secrets', 'tls', 'ca.pem');
  if (!fs.existsSync(caPath)) {
    throw new Error(`no trust anchor at ${caPath}; issue one with: bash scripts/gen-tls.sh`);
  }
  const socket = await new Promise((resolve, reject) => {
    const s = tls.connect({ host: hostname, port: Number(port || 443), ca: fs.readFileSync(caPath),
      rejectUnauthorized: true, timeout: 8000 }, () => resolve(s));
    s.on('error', reject);
    s.on('timeout', () => { s.destroy(); reject(new Error(`TLS handshake with ${hostname}:${port} timed out`)); });
  });
  const cert = socket.getPeerCertificate();
  const days = Math.floor((Date.parse(cert.valid_to) - Date.now()) / 86400000);
  const san = cert.subjectaltname || '';
  socket.end();
  if (!socket.authorized) {
    throw new Error(`the gateway's certificate does not verify against ${caPath}: ${socket.authorizationError}`);
  }
  if (!san.includes('IP Address:127.0.0.1') || !san.includes('DNS:localhost')) {
    throw new Error(`the served certificate has no usable SAN (got "${san}"); browsers ignore CN - reissue with: bash scripts/gen-tls.sh --force`);
  }
  if (days < 14) {
    throw new Error(`the served certificate expires in ${days} day(s); reissue and reload with: bash scripts/gen-tls.sh --force && bash scripts/up-demo.sh`);
  }
  return { days, san };
}

const getJson = (u) => fetch(u).then((r) => r.json());
const connect = (u) => new Promise((res, rej) => { const ws = new WebSocket(u); ws.onopen = () => res(ws); ws.onerror = rej; });
function makeClient(ws) {
  let id = 0; const p = new Map();
  ws.onmessage = (ev) => {
    const m = JSON.parse(typeof ev.data === 'string' ? ev.data : Buffer.from(ev.data).toString());
    if (m.id && p.has(m.id)) { const q = p.get(m.id); p.delete(m.id); m.error ? q.rej(new Error(JSON.stringify(m.error))) : q.res(m.result); }
  };
  return { send(method, params = {}, sessionId) { const mid = ++id; const pl = { id: mid, method, params }; if (sessionId) pl.sessionId = sessionId; ws.send(JSON.stringify(pl)); return new Promise((res, rej) => p.set(mid, { res, rej })); } };
}
function redis(args) {
  return execFileSync('docker', ['exec', '-i', 'seatflow-redis', 'sh', '-c',
    `redis-cli -a "$(cat /run/secrets/redis_password.txt 2>/dev/null || cat /run/secrets/redis_password)" --no-auth-warning ${args}`],
    { encoding: 'utf8' }).replace(/\r/g, '').trim();
}
// Login is limited to 5/minute per IP; a seed or a previous pass can use the bucket up.
async function loginWithRetry(url, body) {
  for (let attempt = 1; attempt <= 4; attempt++) {
    const r = await fetch(url, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body) }).then((x) => x.json());
    if (r.data && r.data.token) return r.data;
    if (r.code === 10005 && attempt < 4) { console.log(`login limited, waiting 20s (attempt ${attempt})`); await sleep(20000); continue; }
    throw new Error(`login failed: ${JSON.stringify(r).slice(0, 160)}`);
  }
  throw new Error('login never succeeded');
}

(async () => {
  if (!fs.existsSync(EDGE)) { console.error(`headless Edge not found at ${EDGE}; set EDGE_PATH`); process.exit(2); }
  if (!fs.existsSync(ADMIN_PW_FILE)) { console.error(`admin password file missing: ${ADMIN_PW_FILE}`); process.exit(2); }
  const adminPw = fs.readFileSync(ADMIN_PW_FILE, 'utf8').replace(/\r?\n/g, '');
  fs.mkdirSync(OUT, { recursive: true });

  if (ORIGIN.startsWith('https://')) {
    const t = await verifyTls(ORIGIN);
    console.log(`tls: verified against the local CA, ${t.days} day(s) left, SAN covers 127.0.0.1 + localhost`);
  } else {
    console.log(`note: ${ORIGIN} is plaintext, skipping the TLS preflight`);
  }

  const cap = await getJson(`${ORIGIN}/api/auth/captcha`);
  await sleep(800);
  const keys = redis('keys "seatflow:captcha:*"').split('\n').filter(Boolean);
  let best = null, ttl = -1;
  for (const k of keys) { const t = parseInt(redis(`ttl "${k}"`).replace(/\D/g, ''), 10) || 0; if (t > ttl) { ttl = t; best = k; } }
  if (!best) { console.error('no captcha key in the stack Redis; is the stack up?'); process.exit(2); }
  const code = redis(`get "${best}"`).replace(/"/g, '');
  const admin = await loginWithRetry(`${ORIGIN}/api/auth/admin/login`, { studentNo: 'admin', password: adminPw, captchaId: cap.data.captchaId, captchaCode: code });
  const student = await loginWithRetry(`${ORIGIN}/api/auth/login`, { studentNo: STUDENT, password: STUDENT_PW });
  const board = await getJson(`${ORIGIN}/api/public/overview`);
  const roomId = board.data && board.data.rooms && board.data.rooms[0] && board.data.rooms[0].roomId;
  // Whether the reservations table SHOULD have rows: the view defaults its date filter to today, so
  // with only future bookings it renders the empty state and the row branch never gets exercised.
  const resAll = await fetch(`${ORIGIN}/api/admin/reservations?page=1&size=1`, { headers: { Authorization: `Bearer ${admin.token}` } }).then((r) => r.json());
  const resTotal = (resAll.data && resAll.data.total) || 0;

  const edge = spawn(EDGE, ['--headless=new', `--remote-debugging-port=${PORT}`, `--user-data-dir=${path.join(OUT, 'profile')}`,
    '--no-first-run', '--disable-gpu', '--ignore-certificate-errors', '--hide-scrollbars', '--window-size=1440,900', 'about:blank'], { stdio: 'ignore' });
  process.on('exit', () => { try { edge.kill('SIGTERM'); } catch { } });
  let v = null;
  for (let i = 0; i < 40 && !v; i++) { await sleep(500); try { v = await getJson(`http://127.0.0.1:${PORT}/json/version`); } catch { v = null; } }
  if (!v) { console.error('headless Edge never answered'); process.exit(2); }
  const ws = await connect(v.webSocketDebuggerUrl);
  const c = makeClient(ws);
  const ev = async (sid, e) => { const r = await c.send('Runtime.evaluate', { expression: e, returnByValue: true }, sid); if (r.exceptionDetails) throw new Error(JSON.stringify(r.exceptionDetails).slice(0, 200)); return r.result.value; };

  // The admin reservations view defaults its date filter to today and only reloads on 查询, so with
  // only future bookings it would always show the empty state. Clear the date (read-only filter
  // change) and press 查询 so the row branch is exercised whenever any reservation exists.
  const clearDateAndSearch = async (sid) => {
    await ev(sid, `(() => { const ed = document.querySelector('.filter-bar .el-date-editor'); if (ed) ed.dispatchEvent(new MouseEvent('mouseenter', { bubbles: true })); return !!ed; })()`);
    await sleep(500);
    const cleared = await ev(sid, `(() => {
      const icon = document.querySelector('.filter-bar .el-date-editor .el-input__clear')
        || document.querySelector('.filter-bar .el-date-editor .el-input__suffix .el-icon');
      if (!icon) return 'no-clear-icon';
      icon.dispatchEvent(new MouseEvent('click', { bubbles: true }));
      return 'cleared';
    })()`);
    await sleep(400);
    await ev(sid, `(() => { const b = [...document.querySelectorAll('.filter-bar button')].find((x) => /查询/.test(x.textContent)); if (b) b.click(); return !!b; })()`);
    await sleep(1500);
    console.log(`     (reservations filter: ${cleared}, ${resTotal} reservation(s) in the stack)`);
  };

  const visit = async (sess, route, name, selectors, w, h, interact) => {
    const { targetId } = await c.send('Target.createTarget', { url: 'about:blank' });
    const { sessionId: sid } = await c.send('Target.attachToTarget', { targetId, flatten: true });
    await c.send('Page.enable', {}, sid);
    await c.send('Emulation.setDeviceMetricsOverride', { width: w, height: h, deviceScaleFactor: 1, mobile: false }, sid);
    await c.send('Page.navigate', { url: `${ORIGIN}/login` }, sid);
    await sleep(2500);
    // Double stringify: setItem coerces its argument, so an object literal would store "[object Object]".
    await ev(sid, `sessionStorage.setItem('${sess.key}', ${JSON.stringify(sess.token)}); sessionStorage.setItem('${sess.userKey}', ${JSON.stringify(JSON.stringify(sess.user))}); 'ok'`);
    await c.send('Page.navigate', { url: `${ORIGIN}${route}` }, sid);
    await sleep(4000);
    if (interact) await interact(sid);
    // Assert the page's MAIN CONTENT rendered, not just that some sidebar text happens to contain a
    // keyword: each entry lists characteristic elements of the content area, including its explicit
    // empty state, and at least one must exist. A route that landed but rendered nothing fails here.
    const probe = JSON.parse(await ev(sid, `JSON.stringify({url: location.pathname, hit: ${JSON.stringify(selectors)}.filter((s) => document.querySelector(s))})`));
    const shot = await c.send('Page.captureScreenshot', { format: 'png' }, sid);
    fs.writeFileSync(path.join(OUT, `${name}.png`), Buffer.from(shot.data, 'base64'));
    const ok = probe.url.startsWith(route.split('?')[0]) && probe.hit.length > 0;
    console.log(`${ok ? 'ok  ' : 'FAIL'} ${name} url=${probe.url} content=${probe.hit.join(',') || 'NONE'}`);
    await c.send('Target.closeTarget', { targetId });
    return ok;
  };

  const A = { key: 'seatflow_admin_token', userKey: 'seatflow_admin_user', token: admin.token, user: admin.user };
  const S = { key: 'seatflow_student_token', userKey: 'seatflow_student_user', token: student.token, user: student.user };
  const table = ['.el-table__row', '.el-table__empty-text'];
  const pages = [
    [A, '/dashboard', 'admin-dashboard', ['.stat-cell'], 1440, 900],
    [A, '/rooms', 'admin-rooms', table, 1440, 900],
    [A, '/slots', 'admin-slots', ['.capacity-cell', '.el-table__empty-text'], 1440, 900],
    [A, '/reservations', 'admin-reservations', resTotal > 0 ? ['.el-table__row'] : ['.el-table__empty-text'], 1440, 900, clearDateAndSearch],
    [S, '/m', 'student-home', ['.m-room', '.m-empty'], 1280, 900],
    [S, '/m', 'student-rooms-list', ['.m-room', '.m-empty'], 1280, 900],
    [S, '/m/reservations', 'student-reservations', ['.m-card', '.m-table tbody tr', '.m-empty'], 1280, 900],
    [S, '/m/notifications', 'student-notifications', ['.m-note-item', '.m-empty'], 1280, 900]
  ];
  if (roomId) pages.splice(6, 0, [S, `/m/rooms/${roomId}`, 'student-slots', ['.m-slot', '.m-empty'], 1280, 900]);
  else console.log('note: no room on the board, skipping the slots-detail page');
  // The student shell has two layouts (phone <=999px, desktop >=1000px) with different markup, so a
  // desktop-width pass alone would never exercise the card branch. Sweep the phone width too.
  const phoneRoutes = [['/m', 'student-home'], ['/m/reservations', 'student-reservations'], ['/m/notifications', 'student-notifications']];
  if (roomId) phoneRoutes.splice(1, 0, [`/m/rooms/${roomId}`, 'student-slots']);
  for (const [route, name] of phoneRoutes) {
    const src = pages.find((p) => p[1] === route && p[0] === S);
    pages.push([S, route, `${name}-phone`, src[3], 430, 900]);
  }

  let bad = 0;
  for (const [sess, route, name, sels, w, h, interact] of pages) if (!await visit(sess, route, name, sels, w, h, interact)) bad++;
  ws.close();
  console.log(`screenshots: ${OUT}`);
  console.log(bad === 0 ? `UI PASS: ${pages.length}/${pages.length} pages` : `UI FAIL: ${bad}/${pages.length} page(s)`);
  process.exit(bad === 0 ? 0 : 1);
})().catch((e) => { console.error('FAILED', e.stack || e); process.exit(1); });
