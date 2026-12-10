#!/usr/bin/env node
import { randomBytes } from 'node:crypto';
import os from 'node:os';
import path from 'node:path';
import { createAgent } from './server.js';
import { findBrowser } from './paths.js';

function arg(name, fallback) {
  const index = process.argv.indexOf(`--${name}`);
  if (index >= 0 && process.argv[index + 1]) return process.argv[index + 1];
  return fallback;
}

function lanAddresses() {
  const out = [];
  const interfaces = os.networkInterfaces();
  for (const name of Object.keys(interfaces)) {
    for (const info of interfaces[name] || []) {
      if (info.family === 'IPv4' && !info.internal) out.push(info.address);
    }
  }
  return out;
}

const port = Number(arg('port', process.env.ROYL_PORT || 8765));
const token = arg('token', process.env.ROYL_TOKEN || '') || randomBytes(8).toString('hex');
const dataDir = arg('data-dir', process.env.ROYL_DATA || path.join(process.cwd(), '.royl'));
const browserPath = arg('browser', process.env.ROYL_BROWSER || '') || undefined;

const log = (event, detail) => {
  const stamp = new Date().toISOString().slice(11, 19);
  const extra = detail ? ` ${JSON.stringify(detail)}` : '';
  console.log(`[${stamp}] ${event}${extra}`);
};

const agent = createAgent({ token, dataDir, log, createDriver: (profile) =>
  // 延迟 import，保证 --help 之类不触发浏览器探测
  import('./driver.js').then(({ ChromiumDriver }) =>
    ChromiumDriver.launch({
      profile: browserPath ? { ...profile, browserPath } : profile,
      dataDir,
      log
    })
  )
});

const detected = browserPath || findBrowser();

const address = await agent.listen(port, '0.0.0.0');

console.log('');
console.log('  RoyL 远端 Chromium agent 已启动');
console.log('  ─────────────────────────────────────────────');
console.log(`  监听     : http://${address.address}:${address.port}`);
for (const ip of lanAddresses()) {
  console.log(`  局域网   : http://${ip}:${address.port}`);
}
console.log(`  令牌     : ${token}`);
console.log(`  浏览器   : ${detected || '未找到（启动环境时会报错，可用 --browser 指定）'}`);
console.log(`  数据目录 : ${dataDir}`);
console.log('');
console.log('  手机端连接地址 = 局域网地址，令牌填上面的令牌。');
console.log('  如使用上游 VirtualBrowser 引擎，profile.workerId 会转成 --worker-id 参数。');
console.log('');

const shutdown = async () => {
  console.log('\n正在关闭…');
  await agent.close();
  process.exit(0);
};

process.on('SIGINT', shutdown);
process.on('SIGTERM', shutdown);
