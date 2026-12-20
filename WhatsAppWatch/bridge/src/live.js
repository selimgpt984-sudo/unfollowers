import { EventEmitter } from 'node:events';
import fs from 'node:fs';
import pino from 'pino';
import makeWASocket, {
  useMultiFileAuthState, DisconnectReason, fetchLatestBaileysVersion, Browsers,
} from '@whiskeysockets/baileys';

const logger = pino({ level: process.env.WA_LOG || 'warn' });

function textOf(msg) {
  const m = msg.message;
  if (!m) return null;
  if (m.conversation) return { text: m.conversation, type: 'text' };
  if (m.extendedTextMessage?.text) return { text: m.extendedTextMessage.text, type: 'text' };
  if (m.audioMessage) return { text: '🎤 Голосовое сообщение', type: 'voice' };
  if (m.imageMessage) return { text: '🖼 Фото' + (m.imageMessage.caption ? ': ' + m.imageMessage.caption : ''), type: 'media' };
  if (m.videoMessage) return { text: '🎬 Видео', type: 'media' };
  if (m.documentMessage) return { text: '📎 Файл', type: 'media' };
  if (m.stickerMessage) return { text: 'Стикер', type: 'media' };
  return null;   // reactions, protocol messages and so on are not shown
}

/** Live backend: a real WhatsApp account linked through the QR code (WhatsApp "linked devices"). */
export class LiveBackend extends EventEmitter {
  constructor(store, authDir) {
    super();
    this.store = store;
    this.authDir = authDir;
    this.mode = 'live';
    this.state = 'disconnected';
    this.qr = null;
    this.me = null;
    this.sock = null;
    this._stopping = false;
  }

  snapshot() { return { mode: this.mode, state: this.state, qr: this.qr, me: this.me }; }
  _set(patch) { Object.assign(this, patch); this.emit('status', this.snapshot()); }

  /** Starts silently if a saved login exists; otherwise waits for requestLogin(). */
  async start() {
    if (fs.existsSync(this.authDir) && fs.readdirSync(this.authDir).length) await this._connect();
  }

  async requestLogin() {
    if (!this.sock) await this._connect();
    return this.snapshot();
  }

  async _connect() {
    this._stopping = false;
    const { state, saveCreds } = await useMultiFileAuthState(this.authDir);
    const { version } = await fetchLatestBaileysVersion();
    const sock = makeWASocket({ version, auth: state, logger, browser: Browsers.macOS('Desktop'),
      syncFullHistory: false, markOnlineOnConnect: false });
    this.sock = sock;
    this._set({ state: 'connecting' });

    sock.ev.on('creds.update', saveCreds);

    sock.ev.on('connection.update', ({ connection, lastDisconnect, qr }) => {
      if (this.sock !== sock) return;
      if (qr) this._set({ state: 'qr', qr });
      if (connection === 'open') {
        this._set({ state: 'connected', qr: null,
          me: { id: sock.user?.id || null, name: sock.user?.name || null } });
      }
      if (connection === 'close') {
        const code = lastDisconnect?.error?.output?.statusCode;
        this.sock = null;
        if (code === DisconnectReason.loggedOut) {
          fs.rmSync(this.authDir, { recursive: true, force: true });
          this.store.clear();
          this._set({ state: 'disconnected', qr: null, me: null });
        } else if (!this._stopping) {
          // Network drop, server restart request (515) and so on: reconnect, status shows it.
          this._set({ state: 'connecting', qr: null });
          setTimeout(() => !this._stopping && !this.sock && this._connect().catch(e => this._fail(e)), 2000);
        }
      }
    });

    sock.ev.on('messaging-history.set', ({ chats, contacts, messages }) => {
      for (const c of chats || []) this.store.upsertChat(c.id, { name: c.name || undefined });
      for (const c of contacts || []) this.store.upsertContact(c.id, c.name || c.notify, null);
      for (const m of messages || []) this._ingest(m, false);
    });
    sock.ev.on('chats.upsert', cs => cs.forEach(c => this.store.upsertChat(c.id, { name: c.name || undefined })));
    sock.ev.on('contacts.upsert', cs => cs.forEach(c => this.store.upsertContact(c.id, c.name || c.notify, null)));
    sock.ev.on('contacts.update', cs => cs.forEach(c => c.notify && this.store.upsertContact(c.id, c.notify, null)));
    sock.ev.on('messages.upsert', ({ messages, type }) => {
      for (const m of messages) this._ingest(m, type === 'notify');
    });
  }

  _fail(e) {
    console.error('live: reconnect failed:', e.message);
    this._set({ state: 'disconnected' });
  }

  _ingest(msg, fresh) {
    const jid = msg.key?.remoteJid;
    if (!jid || jid === 'status@broadcast' || jid.endsWith('@newsletter')) return;
    const t = textOf(msg);
    if (!t) return;
    if (!msg.key.fromMe && msg.pushName && !jid.endsWith('@g.us')) this.store.upsertContact(jid, msg.pushName, null);
    const m = { id: msg.key.id, fromMe: !!msg.key.fromMe, text: t.text, type: t.type,
      ts: Number(msg.messageTimestamp?.low ?? msg.messageTimestamp) || Math.floor(Date.now() / 1000), fresh };
    if (this.store.addMessage(jid, m)) this.emit('message', { chatId: jid, message: m });
  }

  _need() {
    if (this.state !== 'connected' || !this.sock) throw new Error('not connected');
  }

  async sendText(chatId, text) {
    this._need();
    const sent = await this.sock.sendMessage(chatId, { text });
    const m = { id: sent.key.id, fromMe: true, text, type: 'text', ts: Math.floor(Date.now() / 1000) };
    if (this.store.addMessage(chatId, m)) this.emit('message', { chatId, message: m });
    return m;
  }

  async sendVoice(chatId, ogg, seconds) {
    this._need();
    const sent = await this.sock.sendMessage(chatId, { audio: ogg, mimetype: 'audio/ogg; codecs=opus', ptt: true, seconds });
    const m = { id: sent.key.id, fromMe: true, text: '🎤 Голосовое сообщение', type: 'voice', ts: Math.floor(Date.now() / 1000) };
    if (this.store.addMessage(chatId, m)) this.emit('message', { chatId, message: m });
    return m;
  }

  async logout() {
    this._stopping = true;
    try { await this.sock?.logout(); } catch { /* already gone */ }
    fs.rmSync(this.authDir, { recursive: true, force: true });
    this.sock = null;
    this.store.clear();
    this._set({ state: 'disconnected', qr: null, me: null });
  }
}
