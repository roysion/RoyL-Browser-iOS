import assert from 'node:assert/strict';
import { EventEmitter } from 'node:events';
import test from 'node:test';
import { ChromiumDriver } from '../src/driver.js';

class FakeCDP {
  constructor() {
    this.commands = [];
    this.handlers = new Map();
    this.closed = false;
  }

  on(method, handler) {
    if (!this.handlers.has(method)) this.handlers.set(method, new Set());
    this.handlers.get(method).add(handler);
    return () => this.handlers.get(method)?.delete(handler);
  }

  async send(method, params = {}, sessionId) {
    this.commands.push({ method, params, sessionId });
    if (method === 'Runtime.evaluate') return { result: { value: `ok:${params.expression}` } };
    if (method === 'Target.createTarget') return { targetId: 'T1' };
    if (method === 'Target.attachToTarget') return { sessionId: 'S1' };
    return {};
  }

  emit(method, params, sessionId = 'S1') {
    for (const handler of this.handlers.get(method) || []) handler(params, sessionId);
  }

  find(method) {
    return this.commands.filter((c) => c.method === method);
  }

  close() {
    this.closed = true;
  }
}

function makeDriver(profile = {}) {
  const cdp = new FakeCDP();
  const child = { kill() {}, exitCode: null };
  const driver = new ChromiumDriver({
    child,
    cdp,
    sessionId: 'S1',
    targetId: 'T1',
    profile: { id: 'env-test', width: 1280, height: 800, ...profile },
    log: () => {}
  });
  return { driver, cdp, child };
}

test('_setup 固定视口并按 profile 设置时区', async () => {
  const { driver, cdp } = makeDriver({ timezone: 'America/New_York', locale: 'en-US' });
  await driver._setup();

  assert.equal(cdp.find('Page.enable')[0].sessionId, 'S1');
  const metrics = cdp.find('Emulation.setDeviceMetricsOverride')[0];
  assert.equal(metrics.params.width, 1280);
  assert.equal(metrics.params.height, 800);
  assert.equal(metrics.params.mobile, false);

  assert.equal(cdp.find('Emulation.setTimezoneOverride')[0].params.timezoneId, 'America/New_York');
  assert.equal(cdp.find('Emulation.setLocaleOverride')[0].params.locale, 'en-US');
  assert.equal(cdp.find('Page.startScreencast')[0].params.format, 'jpeg');
  assert.equal(cdp.find('Fetch.enable').length, 0, '没有代理账号时不应启用 Fetch');
});

test('鼠标/触摸坐标按视口归一化换算', async () => {
  const { driver, cdp } = makeDriver();
  await driver._setup();
  cdp.commands.length = 0;

  await driver.mouse({ type: 'down', x: 0.5, y: 0.25 });
  let call = cdp.find('Input.dispatchMouseEvent').at(-1);
  assert.equal(call.params.type, 'mousePressed');
  assert.equal(call.params.x, 640);
  assert.equal(call.params.y, 200);
  assert.equal(call.params.button, 'left');
  assert.equal(call.params.buttons, 1);

  await driver.mouse({ type: 'up', x: 0.5, y: 0.25 });
  call = cdp.find('Input.dispatchMouseEvent').at(-1);
  assert.equal(call.params.type, 'mouseReleased');
  assert.equal(call.params.buttons, 0);

  // 越界会被裁剪到 0..1
  await driver.tap(-3, 9);
  const pressed = cdp.find('Input.dispatchMouseEvent').at(-2);
  assert.equal(pressed.params.x, 0);
  assert.equal(pressed.params.y, 800);

  await driver.mouse({ type: 'wheel', x: 0.5, y: 0.5, deltaY: 300 });
  const wheel = cdp.find('Input.dispatchMouseEvent').at(-1);
  assert.equal(wheel.params.type, 'mouseWheel');
  assert.equal(wheel.params.deltaY, 300);
});

test('键盘与文本输入', async () => {
  const { driver, cdp } = makeDriver();
  await driver._setup();
  cdp.commands.length = 0;

  await driver.key({ type: 'down', key: 'Enter', code: 'Enter', keyCode: 13, text: '\r' });
  const keyDown = cdp.find('Input.dispatchKeyEvent').at(-1);
  assert.equal(keyDown.params.type, 'keyDown');
  assert.equal(keyDown.params.key, 'Enter');
  assert.equal(keyDown.params.windowsVirtualKeyCode, 13);

  await driver.key({ type: 'up', key: 'Enter', code: 'Enter', keyCode: 13 });
  assert.equal(cdp.find('Input.dispatchKeyEvent').at(-1).params.type, 'keyUp');

  await driver.insertText('你好');
  assert.equal(cdp.find('Input.insertText').at(-1).params.text, '你好');
});

test('串流：帧回执 + frame 事件 + 只转发主框架 URL', async () => {
  const { driver, cdp } = makeDriver();
  await driver._setup();

  const frames = [];
  const urls = [];
  driver.on('frame', (f) => frames.push(f));
  driver.on('url', (u) => urls.push(u));

  cdp.emit('Page.screencastFrame', { data: 'QUJD', sessionId: 42, metadata: {} });
  assert.equal(frames.length, 1);
  assert.equal(frames[0].data, 'QUJD');
  assert.equal(frames[0].width, 1280);
  assert.equal(cdp.find('Page.screencastFrameAck').at(-1).params.sessionId, 42);

  cdp.emit('Page.frameNavigated', { frame: { url: 'https://a.test/', id: 'F1' } });
  cdp.emit('Page.frameNavigated', { frame: { url: 'https://iframe.test/', id: 'F2', parentId: 'F1' } });
  assert.deepEqual(urls, ['https://a.test/']);
});

test('resize 更新视口并重设串流尺寸', async () => {
  const { driver, cdp } = makeDriver();
  await driver._setup();
  cdp.commands.length = 0;

  const viewport = await driver.resize(390, 844);
  assert.deepEqual(viewport, { width: 390, height: 844 });

  const metrics = cdp.find('Emulation.setDeviceMetricsOverride').at(-1);
  assert.equal(metrics.params.width, 390);
  assert.equal(metrics.params.height, 844);

  await driver.mouse({ type: 'down', x: 1, y: 1 });
  const call = cdp.find('Input.dispatchMouseEvent').at(-1);
  assert.equal(call.params.x, 390);
  assert.equal(call.params.y, 844);
});

test('有代理账号时启用 Fetch 并注入认证', async () => {
  const { driver, cdp } = makeDriver({
    proxy: { protocol: 'HTTP', host: '10.0.0.1', port: 8080, username: 'user', password: 'pass' }
  });
  await driver._setup();

  const fetchEnable = cdp.find('Fetch.enable')[0];
  assert.equal(fetchEnable.params.handleAuthRequests, true);

  cdp.commands.length = 0;
  cdp.emit('Fetch.authRequired', { requestId: 'R1' });
  await new Promise((resolve) => setImmediate(resolve));

  const cont = cdp.find('Fetch.continueWithAuth').at(-1);
  assert.equal(cont.params.requestId, 'R1');
  assert.equal(cont.params.authChallengeResponse.response, 'ProvideCredentials');
  assert.equal(cont.params.authChallengeResponse.username, 'user');
  assert.equal(cont.params.authChallengeResponse.password, 'pass');
});

test('evaluate 透传返回值，close 清理订阅', async () => {
  const { driver, cdp } = makeDriver();
  await driver._setup();

  assert.equal(await driver.evaluate('1+1'), 'ok:1+1');

  const frames = [];
  driver.on('frame', (f) => frames.push(f));
  await driver.close();
  assert.equal(driver.closed, true);
  cdp.emit('Page.screencastFrame', { data: 'X', sessionId: 1, metadata: {} });
  assert.equal(frames.length, 0, '关闭后不应再转发帧');
});
