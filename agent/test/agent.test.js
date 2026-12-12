import assert from 'node:assert/strict';
import { EventEmitter } from 'node:events';
import test from 'node:test';
import { WebSocket } from 'ws';
import { createAgent } from '../src/server.js';

const TOKEN = 'test-token';

class FakeDriver extends EventEmitter {
  constructor(profile) {
    super();
    this.profile = profile;
    this.viewport = { width: 1280, height: 800 };
    this.calls = [];
    this.closed = false;
  }

  emitFrame(seq = 1) {
    this.emit('frame', { data: 'ZmFrZQ==', width: this.viewport.width, height: this.viewport.height, seq });
  }

  async navigate(url) {
    this.calls.push(['navigate', url]);
    this.emit('url', url);
  }

  async back() {
    this.calls.push(['back']);
  }

  async forward() {
    this.calls.push(['forward']);
  }

  async reload() {
    this.calls.push(['reload']);
  }

  async stop() {
    this.calls.push(['stop']);
  }

  async tap(x, y) {
    this.calls.push(['tap', x, y]);
  }

  async mouse(event) {
    this.calls.push(['mouse', event]);
  }

  async key(event) {
    this.calls.push(['key', event]);
  }

  async insertText(text) {
    this.calls.push(['text', text]);
  }

  async resize(width, height) {
    this.viewport = { width, height };
    return this.viewport;
  }

  async setScreencast(options) {
    this.calls.push(['screencast', options]);
    return { enabled: options.enabled !== false, quality: 60, maxWidth: 1280 };
  }

  async evaluate(expr) {
    return `eval:${expr}`;
  }

  async close() {
    this.closed = true;
    this.emit('closed');
  }
}

async function startAgent(extra = {}) {
  const drivers = [];
  const agent = createAgent({
    token: TOKEN,
    ...extra,
    createDriver: async (profile) => {
      const driver = new FakeDriver(profile);
      drivers.push(driver);
      return driver;
    }
  });
  const address = await agent.listen(0, '127.0.0.1');
  return { agent, drivers, base: `http://127.0.0.1:${address.port}`, port: address.port };
}

const authHeaders = { authorization: `Bearer ${TOKEN}`, 'content-type': 'application/json' };

function waitForMessage(ws, predicate, timeoutMs = 3000) {
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => reject(new Error('等待消息超时')), timeoutMs);
    const onMessage = (raw) => {
      let message;
      try {
        message = JSON.parse(raw.toString());
      } catch {
        return;
      }
      if (!predicate(message)) return;
      clearTimeout(timer);
      ws.off('message', onMessage);
      resolve(message);
    };
    ws.on('message', onMessage);
  });
}

test('health 不需要令牌，会话接口需要', async (t) => {
  const { agent, base } = await startAgent();
  t.after(() => agent.close());

  const health = await fetch(`${base}/api/health`);
  assert.equal(health.status, 200);
  const healthBody = await health.json();
  assert.equal(healthBody.ok, true);

  const denied = await fetch(`${base}/api/sessions`);
  assert.equal(denied.status, 401);

  const allowed = await fetch(`${base}/api/sessions`, { headers: authHeaders });
  assert.equal(allowed.status, 200);
  assert.deepEqual((await allowed.json()).sessions, []);
});

test('创建环境 → WebSocket 串流与输入 → 删除', async (t) => {
  const { agent, drivers, base, port } = await startAgent();
  t.after(() => agent.close());

  const created = await fetch(`${base}/api/sessions`, {
    method: 'POST',
    headers: authHeaders,
    body: JSON.stringify({ profile: { id: 'env-1', name: '环境 1', proxy: { protocol: 'SOCKS5', host: '1.1.1.1', port: 1080, username: 'u' } } })
  });
  assert.equal(created.status, 201);
  const createdBody = await created.json();
  assert.equal(createdBody.session.id, 'env-1');
  assert.equal(createdBody.wsPath, '/ws/env-1');

  // 同一个 id、还没有客户端时，应当回收旧环境并重开，而不是 409
  const duplicate = await fetch(`${base}/api/sessions`, {
    method: 'POST',
    headers: authHeaders,
    body: JSON.stringify({ profile: { id: 'env-1' } })
  });
  assert.equal(duplicate.status, 201);
  assert.equal(drivers.length, 2);
  assert.equal(drivers[0].closed, true);

  const driver = drivers[1];
  const ws = new WebSocket(`ws://127.0.0.1:${port}/ws/env-1?token=${TOKEN}`);
  await waitForMessage(ws, (m) => m.t === 'ready');
  assert.equal(driver.profile.id, 'env-1');

  const busy = await fetch(`${base}/api/sessions`, {
    method: 'POST',
    headers: authHeaders,
    body: JSON.stringify({ profile: { id: 'env-1' } })
  });
  assert.equal(busy.status, 409);

  driver.emitFrame(7);
  const frame = await waitForMessage(ws, (m) => m.t === 'frame');
  assert.equal(frame.data, 'ZmFrZQ==');
  assert.equal(frame.seq, 7);

  ws.send(JSON.stringify({ t: 'navigate', url: 'https://example.com' }));
  const urlMessage = await waitForMessage(ws, (m) => m.t === 'url');
  assert.equal(urlMessage.url, 'https://example.com');
  assert.deepEqual(driver.calls.at(-1), ['navigate', 'https://example.com']);

  ws.send(JSON.stringify({ t: 'tap', x: 0.5, y: 0.25 }));
  ws.send(JSON.stringify({ t: 'text', text: '你好' }));
  ws.send(JSON.stringify({ t: 'resize', width: 390, height: 844 }));
  const viewport = await waitForMessage(ws, (m) => m.t === 'viewport');
  assert.deepEqual(viewport.viewport, { width: 390, height: 844 });
  assert.deepEqual(driver.calls.find((c) => c[0] === 'tap'), ['tap', 0.5, 0.25]);
  assert.deepEqual(driver.calls.find((c) => c[0] === 'text'), ['text', '你好']);

  ws.send(JSON.stringify({ t: 'eval', id: 'x1', expr: '1+1' }));
  const evalMessage = await waitForMessage(ws, (m) => m.t === 'eval');
  assert.equal(evalMessage.value, 'eval:1+1');

  const deleted = await fetch(`${base}/api/sessions/env-1`, { method: 'DELETE', headers: authHeaders });
  assert.equal(deleted.status, 200);
  assert.equal(driver.closed, true);
  assert.equal(agent.sessions.size, 0);
  ws.close();
});

test('客户端异常断开后空闲超时会自动回收环境', async (t) => {
  const { agent, drivers, base, port } = await startAgent({ idleMs: 80 });
  t.after(() => agent.close());

  await fetch(`${base}/api/sessions`, {
    method: 'POST',
    headers: authHeaders,
    body: JSON.stringify({ profile: { id: 'env-idle' } })
  });

  const ws = new WebSocket(`ws://127.0.0.1:${port}/ws/env-idle?token=${TOKEN}`);
  await waitForMessage(ws, (m) => m.t === 'ready');
  assert.equal(agent.sessions.size, 1);

  // 模拟 App 被杀：直接用 1006 断开，不发 DELETE
  ws.terminate();
  await new Promise((resolve) => setTimeout(resolve, 400));

  assert.equal(agent.sessions.size, 0);
  assert.equal(drivers[0].closed, true);
});

test('WebSocket 令牌错误 / 会话不存在会被拒绝', async (t) => {
  const { agent, base, port } = await startAgent();
  t.after(() => agent.close());

  await fetch(`${base}/api/sessions`, {
    method: 'POST',
    headers: authHeaders,
    body: JSON.stringify({ profile: { id: 'env-2' } })
  });

  const badToken = new WebSocket(`ws://127.0.0.1:${port}/ws/env-2?token=nope`);
  const badTokenError = await new Promise((resolve) => badToken.on('error', resolve));
  assert.ok(badTokenError);

  const missing = new WebSocket(`ws://127.0.0.1:${port}/ws/not-exist?token=${TOKEN}`);
  const missingError = await new Promise((resolve) => missing.on('error', resolve));
  assert.ok(missingError);
});

test('未知消息返回 error 而不是断开', async (t) => {
  const { agent, base, port } = await startAgent();
  t.after(() => agent.close());

  await fetch(`${base}/api/sessions`, {
    method: 'POST',
    headers: authHeaders,
    body: JSON.stringify({ profile: { id: 'env-3' } })
  });

  const ws = new WebSocket(`ws://127.0.0.1:${port}/ws/env-3?token=${TOKEN}`);
  await waitForMessage(ws, (m) => m.t === 'ready');
  ws.send(JSON.stringify({ t: 'nonsense', id: 'n1' }));
  const error = await waitForMessage(ws, (m) => m.t === 'error');
  assert.match(error.msg, /未知消息类型/);
  assert.equal(ws.readyState, WebSocket.OPEN);
  ws.close();
});
