import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import net from 'node:net';
import { execFileSync } from 'node:child_process';
import { WebSocket } from 'ws';
import { createApp } from '../src/server.js';

const TOKEN = 'test-token-0123456789abcdef';
const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'wab-'));
const app = createApp({ mode: 'demo', token: TOKEN, dataDir: dir });
await new Promise(r => app.server.listen(0, '127.0.0.1', r));
const base = `http://127.0.0.1:${app.server.address().port}`;
const call = (p, o = {}) => fetch(base + p, { ...o, headers: { Authorization: `Bearer ${TOKEN}`, ...(o.headers || {}) } });
const json = async r => ({ status: r.status, body: await r.json() });
const ANNA = encodeURIComponent('79000000001@s.whatsapp.net');

test.after(() => { app.server.close(); app.wss.close(); fs.rmSync(dir, { recursive: true, force: true }); });

test('no token -> 401, wrong token -> 401', async () => {
  assert.equal((await fetch(base + '/api/status')).status, 401);
  assert.equal((await fetch(base + '/api/status', { headers: { Authorization: 'Bearer nope' } })).status, 401);
});

test('chats are closed until connected', async () => {
  const r = await json(await call('/api/chats'));
  assert.equal(r.status, 409);
});

test('login gives QR png, demo scan connects, status updates over websocket', async () => {
  const events = [];
  const ws = new WebSocket(`${base.replace('http', 'ws')}/ws?token=${TOKEN}`);
  ws.on('message', d => events.push(JSON.parse(d)));
  await new Promise(r => ws.on('open', r));

  const login = await json(await call('/api/login', { method: 'POST' }));
  assert.equal(login.body.state, 'qr');
  assert.equal(login.body.hasQr, true);
  const png = Buffer.from(await (await call('/api/qr.png')).arrayBuffer());
  assert.equal(png.subarray(1, 4).toString(), 'PNG');

  await call('/api/demo/confirm', { method: 'POST' });
  await new Promise(r => setTimeout(r, 100));
  assert.equal((await json(await call('/api/status'))).body.state, 'connected');
  assert.deepEqual(events.filter(e => e.type === 'status').map(e => e.state), ['disconnected', 'qr', 'connected']);
  ws.close();
});

test('websocket without token is rejected', async () => {
  const ws = new WebSocket(`${base.replace('http', 'ws')}/ws`);
  await new Promise(r => ws.on('error', r).on('unexpected-response', r));
});

test('chat list, messages, contacts', async () => {
  const chats = (await json(await call('/api/chats'))).body.chats;
  assert.equal(chats.length, 5);
  assert.ok(chats[0].lastTs >= chats[1].lastTs, 'sorted by last activity');
  const msgs = (await json(await call(`/api/chats/${ANNA}/messages`))).body.messages;
  assert.equal(msgs.length, 3);
  const contacts = (await json(await call('/api/contacts'))).body.contacts;
  assert.ok(contacts.length >= 4 && !contacts.some(c => c.id.endsWith('@g.us')));
});

test('send text: appears in chat, gets a reply over websocket', async () => {
  const ws = new WebSocket(`${base.replace('http', 'ws')}/ws?token=${TOKEN}`);
  const got = [];
  ws.on('message', d => got.push(JSON.parse(d)));
  await new Promise(r => ws.on('open', r));
  const r = await json(await call(`/api/chats/${ANNA}/text`, { method: 'POST', body: JSON.stringify({ text: ' Привет, тест ' }) }));
  assert.equal(r.status, 200);
  assert.equal(r.body.message.text, 'Привет, тест');
  await new Promise(r => setTimeout(r, 3000));
  assert.ok(got.some(e => e.type === 'message' && !e.message.fromMe), 'incoming message pushed');
  ws.close();
});

test('bad input is rejected, nothing is stored', async () => {
  const before = (await json(await call(`/api/chats/${ANNA}/messages`))).body.messages.length;
  for (const body of ['{}', '{"text":"   "}', '{"text":5}', 'not json', JSON.stringify({ text: 'x'.repeat(5000) })]) {
    const r = await json(await call(`/api/chats/${ANNA}/text`, { method: 'POST', body }));
    assert.equal(r.status, 400, body.slice(0, 20));
  }
  assert.equal((await json(await call('/api/chats/bad..id/text', { method: 'POST', body: '{"text":"a"}' }))).status, 400);
  const after = (await json(await call(`/api/chats/${ANNA}/messages`))).body.messages.length;
  assert.equal(after, before);
});

test('voice: m4a from the watch is converted and accepted; garbage is rejected', async () => {
  const f = path.join(dir, 'v.m4a');
  execFileSync('ffmpeg', ['-v', 'error', '-f', 'lavfi', '-i', 'sine=frequency=440:duration=2', '-c:a', 'aac', f]);
  const ok = await json(await call(`/api/chats/${ANNA}/voice`, { method: 'POST', body: fs.readFileSync(f) }));
  assert.equal(ok.status, 200);
  assert.equal(ok.body.message.type, 'voice');
  const bad = await json(await call(`/api/chats/${ANNA}/voice`, { method: 'POST', body: Buffer.alloc(5000, 7) }));
  assert.equal(bad.status, 400);
  const empty = await json(await call(`/api/chats/${ANNA}/voice`, { method: 'POST', body: Buffer.alloc(3) }));
  assert.equal(empty.status, 400);
});

const raw = (head, after) => new Promise(r => {
  const s = net.connect(app.server.address().port, '127.0.0.1', () => s.write(head));
  let got = '';
  s.on('data', d => { got += d; if (after) { s.write(after); after = null; } });
  s.on('error', () => {}); s.on('close', () => r(got));
  setTimeout(() => s.destroy(), 500);
});

test('malformed requests do not stop the bridge', async () => {
  const up = 'Connection: Upgrade\r\nUpgrade: websocket\r\n';
  assert.match(await raw('GET // HTTP/1.1\r\nHost: x\r\nConnection: close\r\n\r\n'), /^HTTP\/1.1 400/);
  assert.match(await raw(`GET // HTTP/1.1\r\nHost: x\r\n${up}\r\n`), /^HTTP\/1.1 401/);
  const ws = `GET /ws HTTP/1.1\r\nHost: x\r\nAuthorization: Bearer ${TOKEN}\r\n${up}`
    + 'Sec-WebSocket-Version: 13\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n\r\n';
  assert.match(await raw(ws, Buffer.from([255, 255, 255, 255])), /^HTTP\/1.1 101/);
  assert.equal((await call('/api/chats/%E0%A4%A/messages')).status, 400);
  assert.equal((await call(`/api/chats/${ANNA}/text`, { method: 'POST', body: 'null' })).status, 400);
  assert.equal((await call('/api/status')).status, 200);
});

test('logout disconnects and closes the chats again', async () => {
  await call('/api/logout', { method: 'POST' });
  assert.equal((await json(await call('/api/status'))).body.state, 'disconnected');
  assert.equal((await json(await call('/api/chats'))).status, 409);
});
