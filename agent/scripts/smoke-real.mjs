#!/usr/bin/env node
/**
 * 真机/真浏览器联调脚本（在 Windows / macOS / Linux 桌面上跑）：
 *   ROYL_BROWSER="C:\\Program Files\\Google\\Chrome\\Application\\chrome.exe" node scripts/smoke-real.mjs
 *
 * 会启动一个环境、订阅串流、导航到内联页面、读取标题与截图，然后关闭。
 * 输出 PASS / FAIL，用于确认远端控制链路可用。
 */
import { WebSocket } from 'ws';
import { findBrowser } from '../src/paths.js';
import { createAgent } from '../src/server.js';

const token = 'smoke-token';
const browserPath = process.env.ROYL_BROWSER || findBrowser();

if (!browserPath) {
  console.error('未找到 Chromium：请设置 ROYL_BROWSER 指向 chrome.exe / Chromium / VirtualBrowser.exe');
  process.exit(2);
}
console.log('使用浏览器:', browserPath);

const agent = createAgent({ token, dataDir: process.env.ROYL_DATA || './.royl-smoke' });
const address = await agent.listen(0, '127.0.0.1');
const base = `http://127.0.0.1:${address.port}`;
const headers = { authorization: `Bearer ${token}`, 'content-type': 'application/json' };

const fail = async (message) => {
  console.error('FAIL:', message);
  await agent.close();
  process.exit(1);
};

const created = await fetch(`${base}/api/sessions`, {
  method: 'POST',
  headers,
  body: JSON.stringify({
    profile: {
      id: 'smoke',
      name: 'smoke',
      browserPath,
      width: 1024,
      height: 768,
      startUrl: 'about:blank',
      proxy: process.env.ROYL_PROXY
        ? {
            protocol: process.env.ROYL_PROXY_PROTOCOL || 'HTTP',
            host: process.env.ROYL_PROXY.split(':')[0],
            port: Number(process.env.ROYL_PROXY.split(':')[1]),
            username: process.env.ROYL_PROXY_USER,
            password: process.env.ROYL_PROXY_PASS
          }
        : null
    }
  })
});

if (created.status !== 201) {
  await fail(`创建环境失败: HTTP ${created.status} ${await created.text()}`);
}
const createdBody = await created.json();
console.log('环境已创建:', createdBody.session.id, '视口', createdBody.session.viewport);

const ws = new WebSocket(`ws://127.0.0.1:${address.port}${createdBody.wsPath}?token=${token}`);
let frames = 0;
let ready = false;

const timeout = setTimeout(() => {
  fail(`超时：ready=${ready} frames=${frames}`);
}, 40000);

ws.on('message', async (raw) => {
  const message = JSON.parse(raw.toString());
  if (message.t === 'ready') {
    ready = true;
    console.log('WS ready，视口', message.session.viewport);
    ws.send(JSON.stringify({ t: 'navigate', url: 'data:text/html,<title>royl-smoke</title><h1>ok</h1>' }));
    setTimeout(async () => {
      ws.send(JSON.stringify({ t: 'eval', id: 'title', expr: 'document.title' }));
      ws.send(JSON.stringify({ t: 'eval', id: 'ua', expr: 'navigator.userAgent' }));
      ws.send(JSON.stringify({ t: 'screencast', enabled: true, quality: 50, maxWidth: 800 }));
    }, 1200);
  }
  if (message.t === 'frame') {
    frames += 1;
    if (frames === 1) console.log('收到首帧：', message.data.length, 'bytes (base64)');
  }
  if (message.t === 'log') console.log('  页面日志:', message.level, message.text);
  if (message.t === 'eval' && message.id === 'title') {
    console.log('document.title =', JSON.stringify(message.value));
    if (message.value !== 'royl-smoke') return fail(`标题不符：${message.value}`);
    ws.send(JSON.stringify({ t: 'eval', id: 'ua', expr: 'navigator.userAgent' }));
  }
  if (message.t === 'eval' && message.id === 'ua') {
    console.log('navigator.userAgent =', message.value);
    if (!message.value || message.value.trim() === '') return fail('UA 为空');
    setTimeout(async () => {
      clearTimeout(timeout);
      if (frames < 1) return fail('没有收到任何串流帧');
      await fetch(`${base}/api/sessions/smoke`, { method: 'DELETE', headers });
      console.log('');
      console.log(`PASS — 串流帧 ${frames} 帧，导航 / eval / 截图 全部正常`);
      await agent.close();
      process.exit(0);
    }, 800);
  }
  if (message.t === 'error') console.error('agent error:', message.msg);
});

ws.on('error', (err) => fail(`WebSocket 错误: ${err.message}`));
