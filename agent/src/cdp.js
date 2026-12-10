import { WebSocket } from 'ws';

/**
 * 极简 Chrome DevTools Protocol 客户端。
 * 用 flatten 模式（sessionId 挂在消息上）操作页面级命令。
 */
export class CDP {
  constructor(wsUrl) {
    this.wsUrl = wsUrl;
    this.ws = null;
    this.closed = false;
    this._id = 0;
    this._pending = new Map();
    this._handlers = new Map();
  }

  async connect(timeoutMs = 15000) {
    const ws = new WebSocket(this.wsUrl, { perMessageDeflate: false, maxPayload: 64 * 1024 * 1024 });
    this.ws = ws;

    await new Promise((resolve, reject) => {
      const timer = setTimeout(() => reject(new Error('CDP 连接超时')), timeoutMs);
      ws.once('open', () => {
        clearTimeout(timer);
        resolve();
      });
      ws.once('error', (err) => {
        clearTimeout(timer);
        reject(err);
      });
    });

    ws.on('message', (raw) => this._onMessage(raw));
    ws.on('close', () => {
      this.closed = true;
      for (const [, pending] of this._pending) {
        pending.reject(new Error('CDP 已关闭'));
      }
      this._pending.clear();
    });
    ws.on('error', () => {});
    return this;
  }

  _onMessage(raw) {
    let message;
    try {
      message = JSON.parse(raw.toString());
    } catch {
      return;
    }

    if (message.id !== undefined) {
      const pending = this._pending.get(message.id);
      if (!pending) return;
      this._pending.delete(message.id);
      if (message.error) {
        pending.reject(new Error(`${message.error.message} [${pending.method}]`));
      } else {
        pending.resolve(message.result);
      }
      return;
    }

    const handlers = this._handlers.get(message.method);
    if (handlers) {
      for (const handler of handlers) {
        try {
          handler(message.params || {}, message.sessionId);
        } catch {
          /* 单个订阅者异常不影响其它订阅 */
        }
      }
    }
  }

  send(method, params = {}, sessionId) {
    if (this.closed) return Promise.reject(new Error('CDP 已关闭'));
    const id = ++this._id;
    const payload = { id, method, params };
    if (sessionId) payload.sessionId = sessionId;

    return new Promise((resolve, reject) => {
      this._pending.set(id, { resolve, reject, method });
      try {
        this.ws.send(JSON.stringify(payload));
      } catch (err) {
        this._pending.delete(id);
        reject(err);
      }
    });
  }

  on(method, handler) {
    if (!this._handlers.has(method)) this._handlers.set(method, new Set());
    this._handlers.get(method).add(handler);
    return () => this._handlers.get(method)?.delete(handler);
  }

  close() {
    this.closed = true;
    try {
      this.ws?.close();
    } catch {
      /* ignore */
    }
  }
}
