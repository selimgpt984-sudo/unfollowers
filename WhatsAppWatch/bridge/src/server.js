import http from 'node:http';
import fs from 'node:fs';
import path from 'node:path';
import { timingSafeEqual } from 'node:crypto';
import { fileURLToPath } from 'node:url';
import QRCode from 'qrcode';
import { WebSocketServer } from 'ws';
import { Store } from './store.js';
import { DemoBackend } from './demo.js';
import { LiveBackend } from './live.js';
import { toOpus, durationSeconds } from './voice.js';

const here = path.dirname(fileURLToPath(import.meta.url));
const root = path.join(here, '..');

function loadEnv() {
  const f = path.join(root, '.env');
  if (!fs.existsSync(f)) return;
  for (const line of fs.readFileSync(f, 'utf8').split('\n')) {
    const m = line.match(/^\s*([A-Z_]+)\s*=\s*(.*)\s*$/);
    if (m && !(m[1] in process.env)) process.env[m[1]] = m[2];
  }
}

const JID = /^[\w.\-:]+@(s\.whatsapp\.net|g\.us|lid)$/;

/** null for an address that cannot be parsed, such as "//". */
function parseURL(req) { try { return new URL(req.url, 'http://x'); } catch { return null; } }

class HttpError extends Error { constructor(status, msg) { super(msg); this.status = status; } }

export function createApp({ mode, token, dataDir }) {
  fs.mkdirSync(dataDir, { recursive: true });
  const store = new Store(path.join(dataDir, mode === 'demo' ? 'store-demo.json' : 'store.json'));
  const backend = mode === 'demo' ? new DemoBackend(store) : new LiveBackend(store, path.join(dataDir, 'auth'));
  const page = fs.readFileSync(path.join(here, 'page.html'), 'utf8');

  const readBody = (req, limit) => new Promise((resolve, reject) => {
    const chunks = []; let size = 0;
    req.on('data', c => {
      size += c.length;
      if (size > limit) { reject(new HttpError(413, 'body too large')); req.destroy(); return; }
      chunks.push(c);
    });
    req.on('end', () => resolve(Buffer.concat(chunks)));
    req.on('error', reject);
  });

  const same = s => {
    const a = Buffer.from(s || ''), b = Buffer.from(token);
    return a.length === b.length && timingSafeEqual(a, b);
  };
  // The query token is only for the browser page, which cannot set headers on <img> and WebSocket.
  const authed = (req, url) =>
    same((req.headers.authorization || '').replace(/^Bearer /, '')) || same(url.searchParams.get('token'));

  async function route(req, res, url) {
    const send = (code, obj) => {
      res.writeHead(code, { 'content-type': 'application/json; charset=utf-8' });
      res.end(JSON.stringify(obj));
    };
    const p = url.pathname;
    if (req.method === 'GET' && p === '/') {
      res.writeHead(200, { 'content-type': 'text/html; charset=utf-8' });
      return res.end(page);
    }
    if (req.method === 'GET' && p === '/health') return send(200, { ok: true, mode });
    if (!p.startsWith('/api/')) throw new HttpError(404, 'not found');
    if (!authed(req, url)) throw new HttpError(401, 'bad or missing token');

    if (req.method === 'GET' && p === '/api/status') {
      const { qr, ...s } = backend.snapshot();
      return send(200, { ...s, hasQr: !!qr });
    }
    if (req.method === 'POST' && p === '/api/login') {
      const { qr, ...s } = await backend.requestLogin();
      return send(200, { ...s, hasQr: !!qr });
    }
    if (req.method === 'GET' && p === '/api/qr.png') {
      const { qr } = backend.snapshot();
      if (!qr) throw new HttpError(404, 'no QR right now');
      const png = await QRCode.toBuffer(qr, { width: 360, margin: 2 });
      res.writeHead(200, { 'content-type': 'image/png', 'cache-control': 'no-store' });
      return res.end(png);
    }
    if (req.method === 'POST' && p === '/api/demo/confirm') {
      if (mode !== 'demo') throw new HttpError(404, 'only in demo mode');
      return send(200, { ok: backend.confirmDemoScan() });
    }
    if (req.method === 'POST' && p === '/api/logout') { await backend.logout(); return send(200, { ok: true }); }

    const needConnected = () => { if (backend.snapshot().state !== 'connected') throw new HttpError(409, 'WhatsApp is not connected'); };
    if (req.method === 'GET' && p === '/api/chats') { needConnected(); return send(200, { chats: store.chatList() }); }
    if (req.method === 'GET' && p === '/api/contacts') { needConnected(); return send(200, { contacts: store.contactList() }); }

    const m = p.match(/^\/api\/chats\/([^/]+)\/(messages|read|text|voice)$/);
    if (m) {
      needConnected();
      let chatId;
      try { chatId = decodeURIComponent(m[1]); } catch { throw new HttpError(400, 'bad chat id'); }
      if (!JID.test(chatId)) throw new HttpError(400, 'bad chat id');
      const kind = m[2];
      if (kind === 'messages' && req.method === 'GET') {
        const limit = Math.min(200, Math.max(1, parseInt(url.searchParams.get('limit') || '50', 10) || 50));
        return send(200, { messages: store.messageList(chatId, limit) });
      }
      if (kind === 'read' && req.method === 'POST') { store.markRead(chatId); return send(200, { ok: true }); }
      if (kind === 'text' && req.method === 'POST') {
        let body;
        try { body = JSON.parse((await readBody(req, 20_000)).toString() || '{}'); } catch { throw new HttpError(400, 'bad JSON'); }
        const text = typeof body?.text === 'string' ? body.text.trim() : '';
        if (!text) throw new HttpError(400, 'empty text');
        if (text.length > 4096) throw new HttpError(400, 'text too long');
        return send(200, { message: await backend.sendText(chatId, text) });
      }
      if (kind === 'voice' && req.method === 'POST') {
        const raw = await readBody(req, 8_000_000);
        if (raw.length < 200) throw new HttpError(400, 'empty or too short audio');
        let ogg, secs;
        try { [ogg, secs] = [await toOpus(raw), await durationSeconds(raw)]; }
        catch (e) { throw new HttpError(400, 'cannot read audio: ' + e.message); }
        if (secs > 300) throw new HttpError(400, 'voice message longer than 5 minutes');
        return send(200, { message: await backend.sendVoice(chatId, ogg, secs) });
      }
    }
    throw new HttpError(404, 'not found');
  }

  const server = http.createServer(async (req, res) => {
    try {
      const url = parseURL(req);
      if (!url) throw new HttpError(400, 'bad address');
      await route(req, res, url);
    }
    catch (e) {
      const status = e instanceof HttpError ? e.status : (e.message === 'not connected' ? 409 : 500);
      if (status === 500) console.error('error:', e);
      if (!res.headersSent) res.writeHead(status, { 'content-type': 'application/json; charset=utf-8' });
      res.end(JSON.stringify({ error: status === 500 ? 'internal error' : e.message }));
    }
  });

  const wss = new WebSocketServer({ noServer: true, maxPayload: 64 * 1024 });
  server.on('upgrade', (req, socket, head) => {
    socket.on('error', () => socket.destroy());
    const url = parseURL(req);
    if (!url || url.pathname !== '/ws' || !authed(req, url)) { socket.write('HTTP/1.1 401 Unauthorized\r\n\r\n'); return socket.destroy(); }
    wss.handleUpgrade(req, socket, head, ws => wss.emit('connection', ws));
  });
  const broadcast = obj => { const s = JSON.stringify(obj); for (const c of wss.clients) if (c.readyState === 1) c.send(s); };
  wss.on('connection', ws => {
    ws.on('error', () => ws.terminate());   // a malformed frame must not stop the whole bridge
    const { qr, ...s } = backend.snapshot();
    ws.send(JSON.stringify({ type: 'status', ...s, hasQr: !!qr }));
    ws.isAlive = true; ws.on('pong', () => (ws.isAlive = true));
  });
  backend.on('status', ({ qr, ...s }) => broadcast({ type: 'status', ...s, hasQr: !!qr }));
  backend.on('message', e => broadcast({ type: 'message', ...e }));
  // Heartbeat: drop dead sockets so the status shown on the phone is trustworthy.
  const beat = setInterval(() => {
    for (const ws of wss.clients) { if (!ws.isAlive) { ws.terminate(); continue; } ws.isAlive = false; ws.ping(); }
  }, 15000);
  server.on('close', () => clearInterval(beat));

  return { server, backend, store, wss };
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  loadEnv();
  const mode = process.env.MODE === 'live' ? 'live' : 'demo';
  const token = process.env.BRIDGE_TOKEN;
  if (!token || token.length < 16) { console.error('BRIDGE_TOKEN (16+ chars) is required in .env'); process.exit(1); }
  const { server, backend } = createApp({ mode, token, dataDir: path.join(root, 'data') });
  await backend.start();
  const port = parseInt(process.env.PORT || '8787', 10);
  server.listen(port, '127.0.0.1', () => console.log(`wa-bridge ${mode} on 127.0.0.1:${port}`));
}
