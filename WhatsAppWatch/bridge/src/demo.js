import { EventEmitter } from 'node:events';

/**
 * Demo backend: same interface as the live one, fake people and messages.
 * Lets anyone check the apps without a WhatsApp account. Everything it shows is labelled demo.
 */
export class DemoBackend extends EventEmitter {
  constructor(store) {
    super();
    this.store = store;
    this.mode = 'demo';
    this.state = 'disconnected';   // disconnected | qr | connected
    this.qr = null;
    this.me = null;
    this._seed();
  }

  _seed() {
    const now = Math.floor(Date.now() / 1000);
    const people = [
      ['79000000001@s.whatsapp.net', 'Анна (демо)', ['Привет! Ты завтра будешь?', 'Да, к 10 буду', 'Отлично, жду']],
      ['79000000002@s.whatsapp.net', 'Максим (демо)', ['Скинь файл, пожалуйста', 'Отправил на почту']],
      ['79000000003@s.whatsapp.net', 'Мама (демо)', ['Не забудь купить хлеб', 'Хорошо']],
      ['79000000004@s.whatsapp.net', 'Сергей (демо)', ['Созвонимся вечером?']],
      ['120363000000000001@g.us', 'Команда проекта (демо)', ['Ребята, созвон в 15:00', 'Буду', 'Я чуть опоздаю']],
    ];
    people.forEach(([id, name, texts], i) => {
      this.store.upsertContact(id, name, id.endsWith('@g.us') ? null : '+' + id.split('@')[0]);
      this.store.upsertChat(id, { name });
      texts.forEach((t, j) => this.store.addMessage(id, {
        id: `demo-${i}-${j}`, fromMe: j % 2 === 1, text: t, type: 'text',
        ts: now - (people.length - i) * 3600 + j * 60 }));
    });
  }

  async start() {}

  /** Demo "scan": the QR is a placeholder, connecting happens when confirmDemoScan() is called. */
  async requestLogin() {
    this.state = 'qr';
    this.qr = 'DEMO-QR-' + Math.random().toString(36).slice(2, 10);
    this.emit('status', this.snapshot());
    return this.snapshot();
  }

  confirmDemoScan() {
    if (this.state !== 'qr') return false;
    this.state = 'connected';
    this.qr = null;
    this.me = { id: '79000000000@s.whatsapp.net', name: 'Демо-аккаунт' };
    this.emit('status', this.snapshot());
    return true;
  }

  snapshot() { return { mode: this.mode, state: this.state, qr: this.qr, me: this.me }; }

  _need() { if (this.state !== 'connected') throw new Error('not connected'); }

  async sendText(chatId, text) {
    this._need();
    return this._add(chatId, text, 'text');
  }

  async sendVoice(chatId, _ogg, seconds) {
    this._need();
    return this._add(chatId, `🎤 Голосовое сообщение, ${seconds} с`, 'voice');
  }

  _add(chatId, text, type) {
    const m = { id: 'demo-out-' + Date.now() + Math.random().toString(36).slice(2, 6),
      fromMe: true, text, type, ts: Math.floor(Date.now() / 1000) };
    this.store.upsertChat(chatId, {});
    this.store.addMessage(chatId, m);
    this.emit('message', { chatId, message: m });
    // A scripted reply so real-time delivery is visible in the demo.
    setTimeout(() => {
      const r = { id: 'demo-in-' + Date.now(), fromMe: false, text: 'Получил, спасибо! (автоответ демо)',
        type: 'text', ts: Math.floor(Date.now() / 1000), fresh: true };
      this.store.addMessage(chatId, r);
      this.emit('message', { chatId, message: r });
    }, 2500);
    return m;
  }

  async logout() {
    this.state = 'disconnected'; this.qr = null; this.me = null;
    this.emit('status', this.snapshot());
  }
}
