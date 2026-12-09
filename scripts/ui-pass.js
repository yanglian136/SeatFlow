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

  // Opt-in write pass (UI_PASS_WRITE=1): the read-only sweep above proves pages render; this proves
  // the desktop student shell actually WIRES the write buttons. It creates two throwaway rooms
  // (UI-WRITE-*), exercises book->cancel, waitlist join->promote->confirm and unread->read through
  // real clicks + ElMessageBox confirms, then cancels/disables everything it created.
  if (process.env.UI_PASS_WRITE === '1') {
    const api = (p, token, method = 'GET', body) => fetch(`${ORIGIN}${p}`, {
      method,
      headers: { ...(token ? { Authorization: `Bearer ${token}` } : {}), ...(body ? { 'Content-Type': 'application/json' } : {}) },
      body: body ? JSON.stringify(body) : undefined
    }).then((r) => r.json());
    // Admin writes are limited to 30/min/user and the smoke that runs earlier in the gate eats part
    // of that bucket, so a room/slot create can come back 10005. Retry like the logins do; and never
    // let a failure masquerade as "no FULL slot exists" - that turned a rate-limit hit into three
    // confusing FAILs on 2026-12-09.
    const apiWrite = async (p, token, method, body) => {
      for (let attempt = 1; attempt <= 4; attempt++) {
        const r = await api(p, token, method, body);
        if (r && r.code === 10005 && attempt < 4) {
          console.log(`     (rate limited on ${p}, waiting 20s, attempt ${attempt})`);
          await sleep(20000);
          continue;
        }
        if (!r || r.code !== 0) throw new Error(`${method || 'GET'} ${p} failed: ${JSON.stringify(r).slice(0, 200)}`);
        return r;
      }
      throw new Error(`${method || 'GET'} ${p} kept returning 10005`);
    };
    const open = async (sess, route) => {
      const { targetId } = await c.send('Target.createTarget', { url: 'about:blank' });
      const { sessionId: sid } = await c.send('Target.attachToTarget', { targetId, flatten: true });
      await c.send('Page.enable', {}, sid);
      await c.send('Emulation.setDeviceMetricsOverride', { width: 1280, height: 900, deviceScaleFactor: 1, mobile: false }, sid);
      await c.send('Page.navigate', { url: `${ORIGIN}/login` }, sid);
      await sleep(2000);
      await ev(sid, `sessionStorage.setItem('${sess.key}', ${JSON.stringify(sess.token)}); sessionStorage.setItem('${sess.userKey}', ${JSON.stringify(JSON.stringify(sess.user))}); 'ok'`);
      await c.send('Page.navigate', { url: `${ORIGIN}${route}` }, sid);
      await sleep(3000);
      return { sid, close: () => c.send('Target.closeTarget', { targetId }) };
    };
    const clickText = (sid, sel, re) => ev(sid, `(() => { const el = [...document.querySelectorAll(${JSON.stringify(sel)})].find((e) => ${re}.test(e.textContent)); if (!el) return false; el.click(); return true; })()`);
    const waitMsg = async (sid, re) => {
      for (let i = 0; i < 24; i++) {
        const t = await ev(sid, `(() => { const m = document.querySelector('.el-message'); return m ? m.textContent : ''; })()`);
        if (re.test(t || '')) return true;
        await sleep(250);
      }
      return false;
    };
    const confirmBox = (sid, text) => clickText(sid, '.el-message-box__btns button', new RegExp(text));
    const shot = async (sid, name) => {
      const s = await c.send('Page.captureScreenshot', { format: 'png' }, sid);
      fs.writeFileSync(path.join(OUT, `${name}.png`), Buffer.from(s.data, 'base64'));
    };
    const report = (ok, name, detail) => { console.log(`${ok ? 'ok  ' : 'FAIL'} write-${name} ${detail || ''}`); if (!ok) bad++; };
    const tomorrow = new Date(Date.now() + 86400000).toISOString().slice(0, 10);
    const createdRooms = [];
    const mkRoom = async (cap) => {
      const r = await apiWrite('/api/admin/rooms', admin.token, 'POST', { name: `UI-WRITE-${Date.now()}-${cap}`, location: 'UI 写巡检', openTime: '00:00', closeTime: '23:59' });
      const id = r.data.id;
      createdRooms.push(id);
      await apiWrite('/api/admin/slots/batch', admin.token, 'POST', { roomId: id, startDate: tomorrow, endDate: tomorrow, weekdays: [new Date(`${tomorrow}T00:00:00+08:00`).getDay() || 7], startTime: '10:00', endTime: '11:00', durationMinutes: 60, capacity: cap });
      const s = await api(`/api/rooms/${id}/slots?date=${tomorrow}`, wA.token);
      const slotId = s.data && s.data.slots && s.data.slots[0] && s.data.slots[0].slotId;
      if (!slotId) throw new Error(`room ${id} has no slot on ${tomorrow}: ${JSON.stringify(s).slice(0, 200)}`);
      return { id, slotId };
    };
    // Throwaway students, cached across runs. The daily quota counts every booking attempt for a
    // date INCLUDING cancelled ones (countDailyBySlotDate has no status filter, and cancel only
    // releases `pending`), so reusing demo0001/demo0002 made a second run fail with 30006; and
    // registering fresh accounts is capped at 3/hour/IP, which the smoke that runs earlier in the
    // gate already consumes. Cached accounts + a fixture reset at the start solve both.
    const ACCOUNTS_FILE = path.join(ROOT, 'secrets', '.ui-write-accounts.txt');
    const loadAccounts = () => { try { return JSON.parse(fs.readFileSync(ACCOUNTS_FILE, 'utf8')); } catch { return {}; } };
    const saveAccounts = (a) => { try { fs.writeFileSync(ACCOUNTS_FILE, JSON.stringify(a, null, 2)); } catch { } };
    const loginAs = async (studentNo) => {
      const t = await loginWithRetry(`${ORIGIN}/api/auth/login`, { studentNo, password: STUDENT_PW });
      return { no: studentNo, token: t.token, user: t.user, sess: { key: 'seatflow_student_token', userKey: 'seatflow_student_user', token: t.token, user: t.user } };
    };
    const mkStudent = async (tag) => {
      const cache = loadAccounts();
      if (cache[tag]) {
        try { return await loginAs(cache[tag]); } catch { /* gone or password changed: re-register below */ }
      }
      const studentNo = `UIW${tag}${Date.now().toString().slice(-7)}`;
      await apiWrite('/api/auth/register', null, 'POST', { studentNo, password: STUDENT_PW, nickname: `写巡检${tag}` });
      const s = await loginAs(studentNo);
      cache[tag] = studentNo;
      saveAccounts(cache);
      return s;
    };
    // Fixture reset / cleanup, same shape as the smoke's: delete everything the write pass ever
    // created, in FK order, then drop the Redis counters so the quota starts from zero. There is no
    // admin API that deletes reservations (room DELETE only disables), so this needs the container's
    // mysql; if the stack ever runs outside containers this has to move behind an API.
    const resetWriteFixtures = (accounts, strict) => {
      const ids = accounts.map((a) => a.user.id).join(',');
      const sql = [
        `DELETE FROM notification WHERE user_id IN (${ids})`,
        "DELETE w FROM waitlist w JOIN time_slot t ON w.slot_id = t.id JOIN room rm ON rm.id = t.room_id WHERE rm.name LIKE 'UI-WRITE-%'",
        "DELETE c FROM check_in c JOIN reservation r ON c.reservation_id = r.id JOIN time_slot t ON t.id = r.slot_id JOIN room rm ON rm.id = t.room_id WHERE rm.name LIKE 'UI-WRITE-%'",
        "DELETE v FROM violation v JOIN reservation r ON v.reservation_id = r.id JOIN time_slot t ON t.id = r.slot_id JOIN room rm ON rm.id = t.room_id WHERE rm.name LIKE 'UI-WRITE-%'",
        "DELETE r FROM reservation r JOIN time_slot t ON t.id = r.slot_id JOIN room rm ON rm.id = t.room_id WHERE rm.name LIKE 'UI-WRITE-%'",
        "DELETE s FROM time_slot s JOIN room rm ON rm.id = s.room_id WHERE rm.name LIKE 'UI-WRITE-%'",
        "DELETE FROM room WHERE name LIKE 'UI-WRITE-%'"
      ].join('; ');
      try {
        execFileSync('docker', ['exec', '-i', 'seatflow-mysql', 'sh', '-c',
          `mysql -uroot -p"$(cat /run/secrets/mysql_root_password)" seatflow -e "${sql}"`], { stdio: 'pipe' });
      } catch (e) {
        const first = String(e.message).split('\n')[0];
        // Before the scenarios a failed reset means the quota may still be spent, which would show up
        // later as a confusing 30006 - fail here, where the cause is visible.
        if (strict) throw new Error(`fixture reset failed before the write scenarios: ${first}`);
        console.log(`     (fixture SQL cleanup failed at the end: ${first})`);
      }
      for (const a of accounts) {
        for (const k of [`seatflow:user:daily:${a.user.id}:${tomorrow}`, `seatflow:user:pending:${a.user.id}`]) {
          try { redis(`del "${k}"`); } catch { }
        }
      }
    };
    const wA = await mkStudent('A');
    const wB = await mkStudent('B');
    resetWriteFixtures([wA, wB], true);

    try {
    // W1: book through the slot card, then cancel through 我的预约 (both with confirm dialogs).
    const r1 = await mkRoom(2);
    let p = await open(wA.sess, `/m/rooms/${r1.id}?date=${tomorrow}`);
    let clicked = await clickText(p.sid, '.m-slot button', /预约/);
    let msg = clicked && await waitMsg(p.sid, /已预约/);
    await shot(p.sid, 'write-book');
    let mine = await api('/api/reservations/my?page=1&size=20', wA.token);
    const booked = (mine.data.records || []).some((x) => x.roomName && x.roomName.startsWith('UI-WRITE-') && x.status === 0);
    report(clicked && msg && booked, 'book', `clicked=${clicked} msg=${msg} inList=${booked}`);
    await p.close();
    p = await open(wA.sess, '/m/reservations');
    clicked = await clickText(p.sid, '.m-acts button', /^取消$/);
    const confirmed = clicked && await confirmBox(p.sid, '确认取消');
    msg = confirmed && await waitMsg(p.sid, /已取消/);
    await shot(p.sid, 'write-cancel');
    mine = await api('/api/reservations/my?page=1&size=20', wA.token);
    const gone = !(mine.data.records || []).some((x) => x.roomName && x.roomName.startsWith('UI-WRITE-') && x.status === 0);
    report(clicked && confirmed && msg && gone, 'cancel', `clicked=${clicked} confirm=${confirmed} msg=${msg} gone=${gone}`);
    await p.close();
    await apiWrite(`/api/admin/rooms/${r1.id}`, admin.token, 'DELETE');

    // W3: A holds the only seat, B joins the waitlist from the FULL card, A releases, B confirms.
    const r2 = await mkRoom(1);
    await apiWrite('/api/reservations', wA.token, 'POST', { slotId: r2.slotId });
    p = await open(wB.sess, `/m/rooms/${r2.id}?date=${tomorrow}`);
    clicked = await clickText(p.sid, '.m-slot button', /候补/);
    const joined = clicked && await confirmBox(p.sid, '加入候补') && await waitMsg(p.sid, /已进入候补队列/);
    await shot(p.sid, 'write-waitlist-join');
    report(clicked && joined, 'waitlist-join', `clicked=${clicked} joined=${joined}`);
    await p.close();
    const aMine = await api('/api/reservations/my?page=1&size=20', wA.token);
    const aRes = (aMine.data.records || []).find((x) => x.roomName && x.roomName.startsWith('UI-WRITE-') && x.status === 0);
    if (aRes) await apiWrite(`/api/reservations/${aRes.reservationId}/cancel`, wA.token, 'POST');
    await sleep(1500);
    p = await open(wB.sess, '/m/waitlist');
    clicked = await clickText(p.sid, '.m-acts button', /确认转正/);
    msg = clicked && await waitMsg(p.sid, /已转正/);
    await shot(p.sid, 'write-waitlist-confirm');
    const bMine = await api('/api/reservations/my?page=1&size=20', wB.token);
    const promoted = (bMine.data.records || []).some((x) => x.roomName && x.roomName.startsWith('UI-WRITE-') && x.status === 0);
    report(clicked && msg && promoted, 'waitlist-confirm', `clicked=${clicked} msg=${msg} promoted=${promoted}`);
    await p.close();

    // W2: the promotion left B an unread note; clicking it must decrement the unread count.
    const before = (await api('/api/notifications/unread-count', wB.token)).data;
    p = await open(wB.sess, '/m/notifications');
    clicked = await clickText(p.sid, '.m-note-item.is-unread', /./);
    await sleep(1200);
    const after = (await api('/api/notifications/unread-count', wB.token)).data;
    await shot(p.sid, 'write-mark-read');
    report(before > 0 && clicked && after === before - 1, 'mark-read', `before=${before} clicked=${clicked} after=${after}`);
    await p.close();
    const bRes = (bMine.data.records || []).find((x) => x.roomName && x.roomName.startsWith('UI-WRITE-') && x.status === 0);
    if (bRes) await apiWrite(`/api/reservations/${bRes.reservationId}/cancel`, wB.token, 'POST');
    await apiWrite(`/api/admin/rooms/${r2.id}`, admin.token, 'DELETE');
    } finally {
      // Whatever went wrong, leave nothing behind: no enabled UI-WRITE-* room (a rate-limited or
      // throwing step used to abort before cleanup, which is how leftover verification rooms
      // polluted the public board in earlier rounds) and no quota spent by this run.
      for (const id of createdRooms) {
        try { await api(`/api/admin/rooms/${id}`, admin.token, 'DELETE'); } catch { }
      }
      resetWriteFixtures([wA, wB], false);
    }
  }

  ws.close();
  console.log(`screenshots: ${OUT}`);
  console.log(bad === 0 ? `UI PASS: ${pages.length}/${pages.length} pages` : `UI FAIL: ${bad}/${pages.length} page(s)`);
  process.exit(bad === 0 ? 0 : 1);
})().catch((e) => { console.error('FAILED', e.stack || e); process.exit(1); });
