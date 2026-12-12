import { randomUUID } from 'node:crypto';
import { EventEmitter } from 'node:events';

/**
 * 一个远程环境会话：把 ChromiumDriver 的事件转成 WebSocket 消息，
 * 并把客户端消息翻译成 CDP 操作。
 *
 * 协议（JSON 文本帧）：
 *   server → client
 *     { t:'ready',   session:{id,name,viewport,profile} }
 *     { t:'frame',   data:<base64 jpeg>, width, height, seq }
 *     { t:'url',     url }
 *     { t:'title',   title }
 *     { t:'log',     level, text }
 *     { t:'dialog',  type, message }
 *     { t:'eval',    id, value } | { t:'error', msg, id? }
 *   client → server
 *     { t:'tap',     x, y }                      x/y 归一化 0..1
 *     { t:'mouse',   type:'move'|'down'|'up'|'wheel', x, y, button, deltaX, deltaY }
 *     { t:'key',     type:'down'|'up'|'char', key, code, keyCode, text }
 *     { t:'text',    text }
 *     { t:'navigate', url }
 *     { t:'back' } { t:'forward' } { t:'reload' } { t:'stop' }
 *     { t:'resize',  width, height }
 *     { t:'screencast', enabled, quality, maxWidth }
 *     { t:'eval',    id, expr }
 */
export class Session extends EventEmitter {
  constructor({ id, name, profile, driver, log, idleMs = 180000 }) {
    super();
    this.id = id || randomUUID();
    this.name = name || profile?.name || this.id;
    this.profile = profile || {};
    this.driver = driver;
    this.log = log || (() => {});
    this.createdAt = Date.now();
    this.client = null;
    this.idleMs = idleMs;
    this._idleTimer = null;
    this.stats = { framesSent: 0, framesDropped: 0, inputs: 0, bytes: 0 };
    this._wire();
  }

  _wire() {
    this.driver.on('frame', (frame) => {
      if (!this.client) return;
      // 手机端来不及消费时丢帧，避免内存膨胀
      if (this.client.buffered && this.client.buffered() > 4 * 1024 * 1024) {
        this.stats.framesDropped += 1;
        return;
      }
      this.stats.framesSent += 1;
      this.stats.bytes += frame.data?.length || 0;
      this._send({ t: 'frame', data: frame.data, width: frame.width, height: frame.height, seq: frame.seq });
    });
    this.driver.on('url', (url) => this._send({ t: 'url', url }));
    this.driver.on('title', (title) => this._send({ t: 'title', title }));
    this.driver.on('log', (entry) => this._send({ t: 'log', level: entry.level, text: entry.text }));
    this.driver.on('dialog', (dialog) => this._send({ t: 'dialog', type: dialog.type, message: dialog.message }));
    this.driver.on('download', (item) => this._send({ t: 'download', ...item }));
    this.driver.on('targets', (payload) => this._send({ t: 'targets', ...payload }));
    this.driver.on('target-changed', (payload) => this._send({ t: 'targetChanged', ...payload }));
    this.driver.on('closed', () => this.emit('closed'));
  }

  _send(message) {
    if (!this.client) return;
    try {
      this.client.send(message);
    } catch (err) {
      this.log('send-error', { message: err.message });
    }
  }

  attach(client) {
    if (this.client && this.client !== client) {
      try {
        this.client.close(4000, 'replaced by a newer client');
      } catch {}
    }
    this.client = client;
    this._cancelIdleTimer();
    this._send({
      t: 'ready',
      session: {
        id: this.id,
        name: this.name,
        viewport: this.driver.viewport,
        profile: this.profile,
        createdAt: this.createdAt
      }
    });
    // 连接建立后补发当前标签列表
    try {
      const targets = typeof this.driver.listTargets === 'function' ? this.driver.listTargets() : [];
      if (targets.length > 0) this._send({ t: 'targets', targets });
    } catch {}
  }

  detach(client) {
    if (this.client !== client) return;
    this.client = null;
    this._scheduleIdleClose();
  }

  get online() {
    return Boolean(this.client);
  }

  /// 没有客户端后开始倒计时，超时就回收 Chromium，避免异常断开把环境和内存一直占着
  _scheduleIdleClose() {
    this._cancelIdleTimer();
    if (!this.idleMs || this.idleMs <= 0) return;
    this._idleTimer = setTimeout(() => {
      this._idleTimer = null;
      if (this.client) return;
      this.log('session-idle-close', { id: this.id, idleMs: this.idleMs });
      this.emit('idle-close');
    }, this.idleMs);
    if (typeof this._idleTimer.unref === 'function') this._idleTimer.unref();
  }

  _cancelIdleTimer() {
    if (this._idleTimer) {
      clearTimeout(this._idleTimer);
      this._idleTimer = null;
    }
  }

  async handle(message) {
    if (!message || typeof message !== 'object') return;
    const driver = this.driver;
    const type = String(message.t || '');

    try {
      switch (type) {
        case 'tap':
          this.stats.inputs += 1;
          await driver.tap(message.x, message.y);
          return;
        case 'mouse':
          this.stats.inputs += 1;
          await driver.mouse(message);
          return;
        case 'key':
          this.stats.inputs += 1;
          await driver.key(message);
          return;
        case 'text':
          this.stats.inputs += 1;
          await driver.insertText(message.text);
          return;
        case 'selectTarget':
          if (typeof driver.switchTarget === 'function') {
            await driver.switchTarget(String(message.targetId || ''));
          }
          return;
        case 'newTarget':
          if (typeof driver.newTarget === 'function') {
            await driver.newTarget(message.url ? String(message.url) : 'about:blank');
          }
          return;
        case 'closeTarget':
          if (typeof driver.closeTarget === 'function') {
            await driver.closeTarget(String(message.targetId || ''));
          }
          return;
        case 'navigate':
          this.log('navigate', { id: this.id, url: String(message.url || '').slice(0, 200) });
          try {
            await driver.navigate(message.url);
          } catch (err) {
            this.log('navigate-error', { id: this.id, url: String(message.url || '').slice(0, 200), message: err.message });
            this._send({ t: 'error', msg: `跳转失败：${err.message}` });
          }
          return;
        case 'back':
          await driver.back();
          return;
        case 'forward':
          await driver.forward();
          return;
        case 'reload':
          await driver.reload();
          return;
        case 'stop':
          await driver.stop();
          return;
        case 'resize': {
          const viewport = await driver.resize(message.width, message.height);
          this._send({ t: 'viewport', viewport });
          return;
        }
        case 'screencast': {
          const config = await driver.setScreencast(message);
          this._send({ t: 'screencast', config });
          return;
        }
        case 'eval': {
          const value = await driver.evaluate(message.expr);
          this._send({ t: 'eval', id: message.id, value });
          return;
        }
        case 'ping':
          this._send({ t: 'pong', ts: message.ts });
          return;
        default:
          this._send({ t: 'error', msg: `未知消息类型：${type}`, id: message.id });
      }
    } catch (err) {
      this.log('handle-error', { type, message: err.message });
      this._send({ t: 'error', msg: err.message, id: message.id });
    }
  }

  async close() {
    this._cancelIdleTimer();
    try {
      await this.driver.close();
    } catch {}
    this.client = null;
  }

  toJSON() {
    return {
      id: this.id,
      name: this.name,
      createdAt: this.createdAt,
      viewport: this.driver.viewport,
      online: Boolean(this.client),
      stats: this.stats,
      profile: {
        id: this.profile.id,
        name: this.profile.name,
        browserPath: this.profile.browserPath,
        proxy: this.profile.proxy
          ? {
              protocol: this.profile.proxy.protocol,
              host: this.profile.proxy.host,
              port: this.profile.proxy.port,
              hasAuth: Boolean(this.profile.proxy.username)
            }
          : null
      }
    };
  }
}
