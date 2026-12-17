import fs from 'node:fs';

/** In-memory chats/messages/contacts with a small JSON snapshot on disk. */
export class Store {
  constructor(file = null) {
    this.file = file;
    this.chats = new Map();
    this.messages = new Map();
    this.contacts = new Map();
    this._timer = null;
    if (file && fs.existsSync(file)) {
      try {
        const d = JSON.parse(fs.readFileSync(file, 'utf8'));
        this.chats = new Map(d.chats);
        this.messages = new Map(d.messages);
        this.contacts = new Map(d.contacts);
      } catch (e) { console.error('store: cannot read snapshot, starting empty:', e.message); }
    }
  }

  upsertContact(id, name, phone) {
    const old = this.contacts.get(id) || { id };
    this.contacts.set(id, { ...old, ...(name ? { name } : {}), ...(phone ? { phone } : {}) });
    this._save();
  }

  upsertChat(id, patch = {}) {
    const old = this.chats.get(id) || { id, name: null, lastTs: 0, lastText: '', unread: 0 };
    this.chats.set(id, { ...old, ...patch });
    this._save();
  }

  /** Adds a message once (same id is ignored) and keeps the chat summary current. */
  addMessage(chatId, m) {
    const list = this.messages.get(chatId) || [];
    if (list.some(x => x.id === m.id)) return false;
    list.push(m);
    list.sort((a, b) => a.ts - b.ts);
    this.messages.set(chatId, list.slice(-300));
    const chat = this.chats.get(chatId) || { id: chatId, name: null, lastTs: 0, lastText: '', unread: 0 };
    if (m.ts >= chat.lastTs) { chat.lastTs = m.ts; chat.lastText = m.text; }
    if (!m.fromMe && m.fresh) chat.unread = (chat.unread || 0) + 1;
    this.chats.set(chatId, chat);
    this._save();
    return true;
  }

  markRead(chatId) {
    const c = this.chats.get(chatId);
    if (c) { c.unread = 0; this._save(); }
  }

  displayName(id) {
    return this.chats.get(id)?.name || this.contacts.get(id)?.name
      || (id.split('@')[0].replace(/:.*/, '') || id);
  }

  chatList(limit = 50) {
    return [...this.chats.values()].sort((a, b) => b.lastTs - a.lastTs).slice(0, limit)
      .map(c => ({ id: c.id, name: this.displayName(c.id), lastText: c.lastText, lastTs: c.lastTs,
                   unread: c.unread || 0, isGroup: c.id.endsWith('@g.us') }));
  }

  messageList(chatId, limit = 50) {
    return (this.messages.get(chatId) || []).slice(-limit)
      .map(({ fresh, ...m }) => m);
  }

  contactList() {
    return [...this.contacts.values()].filter(c => !c.id.endsWith('@g.us'))
      .map(c => ({ id: c.id, name: this.displayName(c.id), phone: c.phone || null }))
      .sort((a, b) => a.name.localeCompare(b.name));
  }

  clear() {
    this.chats.clear(); this.messages.clear(); this.contacts.clear();
    if (this.file) fs.rmSync(this.file, { force: true });
  }

  _save() {
    if (!this.file || this._timer) return;
    this._timer = setTimeout(() => {
      this._timer = null;
      try {
        const tmp = this.file + '.tmp';
        fs.writeFileSync(tmp, JSON.stringify({
          chats: [...this.chats], messages: [...this.messages], contacts: [...this.contacts] }));
        fs.renameSync(tmp, this.file);
      } catch (e) { console.error('store: snapshot not saved:', e.message); }   // never crash the bridge over a save
    }, 500);
  }
}
