import http from 'node:http';
import fs from 'node:fs';
import path from 'node:path';
import { WebSocketServer } from 'ws';
import { ChromiumDriver } from './driver.js';
import { Session } from './session.js';
import { DownloadStore } from './downloads.js';
import { ExtensionStore } from './extensions.js';
import { sweepProfiles } from './housekeeping.js';

const JSON_LIMIT = 2 * 1024 * 1024;

function readBody(req, limit = JSON_LIMIT) {
  return new Promise((resolve, reject) => {
    let size = 0;
    const chunks = [];
    req.on('data', (chunk) => {
      size += chunk.length;
      if (size > limit) {
        reject(new Error('请求体过大'));
        req.destroy();
        return;
      }
      chunks.push(chunk);
    });
    req.on('end', () => {
      if (chunks.length === 0) return resolve({});
      try {
        resolve(JSON.parse(Buffer.concat(chunks).toString('utf8')));
      } catch (err) {
        reject(new Error(`JSON 解析失败：${err.message}`));
      }
    });
    req.on('error', reject);
  });
}

function sendJSON(res, status, body) {
  const payload = JSON.stringify(body);
  res.writeHead(status, {
    'content-type': 'application/json; charset=utf-8',
    'content-length': Buffer.byteLength(payload),
    'cache-control': 'no-store'
  });
  res.end(payload);
}

/**
 * 创建 agent 服务。createDriver 可注入，便于测试。
 */
export function createAgent(options = {}) {
  const {
    token = null,
    dataDir = path.join(process.cwd(), '.royl'),
    createDriver = null,
    browserPath = '',
    log = () => {},
    name = 'royl-agent',
    idleMs = Number(process.env.ROYL_IDLE_MS || 180000),
    profileMaxAgeDays = Number(process.env.ROYL_PROFILE_MAX_AGE_DAYS || 14),
    profilesMaxMB = Number(process.env.ROYL_PROFILES_MAX_MB || 600),
    housekeepingMs = Number(process.env.ROYL_HOUSEKEEPING_MS || 6 * 60 * 60 * 1000)
  } = options;

  const sessions = new Map();
  const startedAt = Date.now();
  const downloads = new DownloadStore(path.join(dataDir, 'downloads'));
  const extensions = new ExtensionStore(path.join(dataDir, 'extensions'));
  downloads.sweep();

  // 统一在这里启动浏览器：扩展、下载、浏览器路径都从 agent 侧注入，
  // 避免调用方自己传 createDriver 时漏掉这些能力。
  const runHousekeeping = () => {
    try {
      sweepProfiles({
        dataDir,
        activeIds: [...sessions.keys()],
        maxAgeDays: profileMaxAgeDays,
        maxMB: profilesMaxMB,
        log
      });
      downloads.sweep();
    } catch (err) {
      log('housekeeping-error', { message: err.message });
    }
  };

  // 启动 90 秒后跑一次，之后定期跑（unref 不影响进程退出）
  const bootTimer = setTimeout(runHousekeeping, 90 * 1000);
  if (typeof bootTimer.unref === 'function') bootTimer.unref();
  const housekeepingTimer = setInterval(runHousekeeping, housekeepingMs);
  if (typeof housekeepingTimer.unref === 'function') housekeepingTimer.unref();

  const launchDriver = createDriver || ((profile) =>
    ChromiumDriver.launch({
      profile: { ...profile, loadExtensions: extensions.paths() },
      dataDir,
      downloads,
      browserPath,
      log
    }));

  const authorized = (req, url) => {
    if (!token) return true;
    const header = req.headers['authorization'] || '';
    if (header.startsWith('Bearer ') && header.slice(7) === token) return true;
    if (url && url.searchParams.get('token') === token) return true;
    return false;
  };

  const server = http.createServer(async (req, res) => {
    const url = new URL(req.url || '/', `http://${req.headers.host || 'localhost'}`);

    if (req.method === 'OPTIONS') {
      res.writeHead(204, {
        'access-control-allow-origin': '*',
        'access-control-allow-headers': 'authorization,content-type',
        'access-control-allow-methods': 'GET,POST,DELETE,OPTIONS'
      });
      res.end();
      return;
    }

    res.setHeader('access-control-allow-origin', '*');

    if (url.pathname === '/api/health') {
      sendJSON(res, 200, {
        ok: true,
        name,
        version: '0.1.0',
        uptime: Math.round((Date.now() - startedAt) / 1000),
        sessions: sessions.size,
        platform: process.platform
      });
      return;
    }

    if (!authorized(req, url)) {
      sendJSON(res, 401, { error: 'unauthorized' });
      return;
    }

    try {

      if (url.pathname === '/api/downloads' && req.method === 'GET') {
        sendJSON(res, 200, { downloads: downloads.list(url.searchParams.get('sessionId') || undefined) });
        return;
      }

      const downloadFile = url.pathname.match(/^\/api\/downloads\/([^/]+)\/file$/);
      if (downloadFile && req.method === 'GET') {
        const guid = decodeURIComponent(downloadFile[1]);
        const file = downloads.pathFor(guid);
        if (!file) {
          sendJSON(res, 404, { error: '文件不存在或已被清理' });
          return;
        }
        const stat = fs.statSync(file);
        const meta = downloads.meta(guid);
        const filename = meta?.filename || `${guid}.bin`;
        res.writeHead(200, {
          'content-type': 'application/octet-stream',
          'content-length': stat.size,
          'content-disposition': `attachment; filename*=UTF-8''${encodeURIComponent(filename)}`
        });
        fs.createReadStream(file).pipe(res);
        return;
      }

      if (url.pathname === '/api/extensions' && req.method === 'GET') {
        sendJSON(res, 200, {
          extensions: extensions.list().map(({ path: _ignored, ...rest }) => rest)
        });
        return;
      }

      if (url.pathname === '/api/extensions' && req.method === 'POST') {
        const body = await readBody(req, 32 * 1024 * 1024);
        const encoded = String(body.zipBase64 || '');
        if (!encoded) throw new Error('缺少 zipBase64');
        const installed = extensions.install(Buffer.from(encoded, 'base64'));
        const { path: _ignored, ...rest } = installed;
        log('extension-install', { id: rest.id, name: rest.name });
        sendJSON(res, 201, {
          extension: rest,
          note: '已安装。扩展在下次创建远端环境时生效，请先断开再重新连接。'
        });
        return;
      }

      const extensionMatch = url.pathname.match(/^\/api\/extensions\/([^/]+)$/);
      if (extensionMatch && req.method === 'DELETE') {
        extensions.remove(decodeURIComponent(extensionMatch[1]));
        sendJSON(res, 200, { ok: true });
        return;
      }

      if (url.pathname === '/api/sessions' && req.method === 'GET') {
        sendJSON(res, 200, {
          sessions: [...sessions.values()].map((session) => session.toJSON())
        });
        return;
      }

      if (url.pathname === '/api/sessions' && req.method === 'POST') {
        const body = await readBody(req);
        const profile = body.profile || {};
        if (!profile.id) profile.id = `env-${Date.now()}`;
        const existing = sessions.get(profile.id);
        if (existing) {
          if (existing.online) {
            sendJSON(res, 409, { error: `环境 ${profile.id} 正在被另一个客户端使用` });
            return;
          }
          // 上一次异常断开（App 被杀 / 断网）留下的空壳，直接回收重开
          log('session-replace', { id: profile.id });
          try {
            await existing.close();
          } catch {}
          sessions.delete(profile.id);
        }
        log('create-session', { id: profile.id });
        const driver = await launchDriver(profile);
        const session = new Session({ id: profile.id, name: profile.name, profile, driver, log, idleMs });
        sessions.set(session.id, session);
        session.on('closed', () => sessions.delete(session.id));
        session.on('idle-close', async () => {
          sessions.delete(session.id);
          try {
            await session.close();
          } catch {}
        });
        sendJSON(res, 201, { session: session.toJSON(), wsPath: `/ws/${session.id}` });
        return;
      }

      const match = url.pathname.match(/^\/api\/sessions\/([^/]+)(\/navigate)?$/);
      if (match) {
        const id = decodeURIComponent(match[1]);
        const session = sessions.get(id);
        if (!session) {
          sendJSON(res, 404, { error: '会话不存在' });
          return;
        }
        if (match[2] === '/navigate' && req.method === 'POST') {
          const body = await readBody(req);
          await session.driver.navigate(body.url);
          sendJSON(res, 200, { ok: true });
          return;
        }
        if (req.method === 'DELETE' && !match[2]) {
          await session.close();
          sessions.delete(id);
          sendJSON(res, 200, { ok: true });
          return;
        }
        if (req.method === 'GET' && !match[2]) {
          sendJSON(res, 200, { session: session.toJSON() });
          return;
        }
      }

      sendJSON(res, 404, { error: '未找到路由' });
    } catch (err) {
      log('request-error', { message: err.message });
      sendJSON(res, 500, { error: err.message });
    }
  });

  const wss = new WebSocketServer({ noServer: true, maxPayload: 8 * 1024 * 1024 });

  server.on('upgrade', (req, socket, head) => {
    const url = new URL(req.url || '/', `http://${req.headers.host || 'localhost'}`);
    const match = url.pathname.match(/^\/ws\/([^/]+)$/);
    if (!match || !authorized(req, url)) {
      socket.write('HTTP/1.1 401 Unauthorized\r\n\r\n');
      socket.destroy();
      return;
    }
    const id = decodeURIComponent(match[1]);
    const session = sessions.get(id);
    if (!session) {
      socket.write('HTTP/1.1 404 Not Found\r\n\r\n');
      socket.destroy();
      return;
    }

    wss.handleUpgrade(req, socket, head, (ws) => {
      const client = {
        send: (message) => {
          if (ws.readyState === ws.OPEN) ws.send(JSON.stringify(message));
        },
        buffered: () => ws.bufferedAmount,
        close: (code, reason) => ws.close(code, reason)
      };

      session.attach(client);
      log('ws-open', { id: session.id, clientIp: req.socket.remoteAddress });

      ws.on('message', (raw) => {
        let message;
        try {
          message = JSON.parse(raw.toString());
        } catch {
          client.send({ t: 'error', msg: '消息必须是 JSON' });
          return;
        }
        session.handle(message);
      });

      ws.on('close', (code, reason) => {
        log('ws-close', { id: session.id, code, reason: reason?.toString() || '' });
        session.detach(client);
      });
      ws.on('error', (err) => {
        log('ws-error', { id: session.id, message: err.message });
        session.detach(client);
      });
    });
  });

  return {
    server,
    sessions,
    listen(port = 8765, host = '0.0.0.0') {
      return new Promise((resolve, reject) => {
        server.once('error', reject);
        server.listen(port, host, () => {
          server.removeListener('error', reject);
          resolve(server.address());
        });
      });
    },
    async close() {
      clearInterval(housekeepingTimer);
      clearTimeout(bootTimer);
      for (const session of sessions.values()) {
        await session.close();
      }
      sessions.clear();
      await new Promise((resolve) => server.close(resolve));
      wss.close();
    }
  };
}
