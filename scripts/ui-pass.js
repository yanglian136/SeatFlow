// Read-only UI acceptance pass over a deployed stack. Opt-in: no gate runs this.
//
//   node scripts/ui-pass.js                       # against https://127.0.0.1:8081 (container stack)
//   UI_PASS_ORIGIN=http://127.0.0.1:5173 node scripts/ui-pass.js   # against a Vite dev server
//
// Logs in as admin (captcha read from the stack's Redis) and as a demo student, then visits nine
// pages and asserts each landed on its route and renders its keyword. Writes nothing: no bookings,
// no marks-read, no config changes. Screenshots go to a temp dir (or UI_PASS_OUT) and the path is
// printed so a human can eyeball them.
//
// Needs: node with global fetch/WebSocket (>=22), a reachable stack, headless Edge (EDGE_PATH), and
// docker CLI for the captcha read. Exits 1 if any page fails, 2 if the environment is unusable.
const fs = require('fs');
const os = require('os');
const path = require('path');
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
process.env.NODE_TLS_REJECT_UNAUTHORIZED = '0';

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

  const edge = spawn(EDGE, ['--headless=new', `--remote-debugging-port=${PORT}`, `--user-data-dir=${path.join(OUT, 'profile')}`,
    '--no-first-run', '--disable-gpu', '--ignore-certificate-errors', '--hide-scrollbars', '--window-size=1440,900', 'about:blank'], { stdio: 'ignore' });
  process.on('exit', () => { try { edge.kill('SIGTERM'); } catch { } });
  let v = null;
  for (let i = 0; i < 40 && !v; i++) { await sleep(500); try { v = await getJson(`http://127.0.0.1:${PORT}/json/version`); } catch { v = null; } }
  if (!v) { console.error('headless Edge never answered'); process.exit(2); }
  const ws = await connect(v.webSocketDebuggerUrl);
  const c = makeClient(ws);
  const ev = async (sid, e) => { const r = await c.send('Runtime.evaluate', { expression: e, returnByValue: true }, sid); if (r.exceptionDetails) throw new Error(JSON.stringify(r.exceptionDetails).slice(0, 200)); return r.result.value; };

  const visit = async (sess, route, name, keyword, w, h) => {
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
    const probe = JSON.parse(await ev(sid, `JSON.stringify({url: location.pathname, text: document.body.innerText.replace(/\\s+/g, ' ').slice(0, 140)})`));
    const shot = await c.send('Page.captureScreenshot', { format: 'png' }, sid);
    fs.writeFileSync(path.join(OUT, `${name}.png`), Buffer.from(shot.data, 'base64'));
    const ok = probe.url.startsWith(route.split('?')[0]) && probe.text.includes(keyword);
    console.log(`${ok ? 'ok  ' : 'FAIL'} ${name} url=${probe.url} keyword="${keyword}"`);
    await c.send('Target.closeTarget', { targetId });
    return ok;
  };

  const A = { key: 'seatflow_admin_token', userKey: 'seatflow_admin_user', token: admin.token, user: admin.user };
  const S = { key: 'seatflow_student_token', userKey: 'seatflow_student_user', token: student.token, user: student.user };
  const pages = [
    [A, '/dashboard', 'admin-dashboard', '预约', 1440, 900],
    [A, '/rooms', 'admin-rooms', '自习室', 1440, 900],
    [A, '/slots', 'admin-slots', '时段', 1440, 900],
    [A, '/reservations', 'admin-reservations', '预约', 1440, 900],
    [S, '/m', 'student-home', '余量', 1280, 900],
    [S, '/m', 'student-rooms-list', '自习室', 1280, 900],
    [S, '/m/reservations', 'student-reservations', '预约', 1280, 900],
    [S, '/m/notifications', 'student-notifications', '通知', 1280, 900]
  ];
  if (roomId) pages.splice(6, 0, [S, `/m/rooms/${roomId}`, 'student-slots', '余', 1280, 900]);
  else console.log('note: no room on the board, skipping the slots-detail page');

  let bad = 0;
  for (const [sess, route, name, kw, w, h] of pages) if (!await visit(sess, route, name, kw, w, h)) bad++;
  ws.close();
  console.log(`screenshots: ${OUT}`);
  console.log(bad === 0 ? `UI PASS: ${pages.length}/${pages.length} pages` : `UI FAIL: ${bad}/${pages.length} page(s)`);
  process.exit(bad === 0 ? 0 : 1);
})().catch((e) => { console.error('FAILED', e.stack || e); process.exit(1); });
