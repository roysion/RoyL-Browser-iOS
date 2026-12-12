import { spawn } from 'node:child_process';
import { EventEmitter } from 'node:events';
import fs from 'node:fs';
import path from 'node:path';
import { CDP } from './cdp.js';
import { findBrowser, profileDataDir } from './paths.js';

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

function readDevToolsPort(userDataDir) {
  const file = path.join(userDataDir, 'DevToolsActivePort');
  try {
    const text = fs.readFileSync(file, 'utf8').trim().split('\n');
    const port = Number.parseInt(text[0], 10);
    const wsPath = (text[1] || '').trim();
    if (!Number.isFinite(port) || port <= 0) return null;
    return { port, wsPath };
  } catch {
    return null;
  }
}

function proxyToServerArg(proxy) {
  if (!proxy || !proxy.host) return null;
  const protocol = String(proxy.protocol || 'HTTP').toUpperCase();
  const scheme = protocol === 'SOCKS5' ? 'socks5' : protocol === 'HTTPS' ? 'https' : 'http';
  return `${scheme}://${proxy.host}:${proxy.port}`;
}

function proxyCredentials(proxy) {
  if (!proxy || !proxy.username) return null;
  return { username: String(proxy.username), password: String(proxy.password || '') };
}

/**
 * 一个 Chromium 实例 = 一个浏览器环境。
 * 指纹由 Chromium 自身决定，这里只负责启动、串流与输入。
 */
export class ChromiumDriver extends EventEmitter {
  constructor({ child, cdp, sessionId, targetId, profile, log }) {
    super();
    this.child = child;
    this.cdp = cdp;
    this.cdpSessionId = sessionId;
    this.targetId = targetId;
    this.profile = profile || {};
    this.log = log || (() => {});
    this.viewport = { width: profile?.width || 1280, height: profile?.height || 800 };
    /** 这个浏览器里的所有页面标签：targetId → { url, title } */
    this.targets = new Map();
    /** 切换过的上一个标签栈，back() 在无历史时回退到这里 */
    this._targetHistory = [];
    /** 正在切换 target，避免事件与主动调用互相打断 */
    this._switching = false;
    this.closed = false;
    this.screencast = { enabled: true, quality: 60, maxWidth: 1280 };
    this._frameSeq = 0;
    this._unsubs = [];
  }

  static async launch(options = {}) {
    const {
      profile = {},
      profileId = profile.id || `profile-${Date.now()}`,
      dataDir = path.join(process.cwd(), '.royl'),
      downloads = null,
      log = () => {}
    } = options;

    const executable = options.browserPath || findBrowser();
    if (!executable) {
      throw new Error('未找到 Chromium。请设置 ROYL_BROWSER 或在请求里传 browserPath');
    }

    const userDataDir = profileDataDir(dataDir, profileId);
    fs.mkdirSync(userDataDir, { recursive: true });
    // 上次异常退出可能残留端口文件
    try {
      fs.rmSync(path.join(userDataDir, 'DevToolsActivePort'), { force: true });
    } catch {}

    const width = profile.width || 1280;
    const height = profile.height || 800;
    const args = [
      `--user-data-dir=${userDataDir}`,
      '--no-first-run',
      '--no-default-browser-check',
      '--remote-debugging-port=0',
      '--remote-allow-origins=*',
      '--disable-background-networking',
      '--disable-features=Translate,MediaRouter,OptimizationHints',
      '--disable-blink-features=AutomationControlled',
      '--exclude-switches=enable-automation',
      `--window-size=${width},${height}`,
      '--window-position=0,0',
      '--force-device-scale-factor=1',
      `--lang=${profile.language || 'en-US'}`
    ];

    const proxyServer = proxyToServerArg(profile.proxy);
    if (proxyServer) args.push(`--proxy-server=${proxyServer}`);
    if (profile.proxy?.bypass) args.push(`--proxy-bypass-list=${profile.proxy.bypass}`);
    if (profile.userAgent) args.push(`--user-agent=${profile.userAgent}`);
    if (profile.timezone) {
      // 通过 CDP 设置更可靠，这里保留标记位
      args.push('--disable-features=CalculateNativeWinOcclusion');
    }
    if (profile.extraArgs && Array.isArray(profile.extraArgs)) {
      args.push(...profile.extraArgs.map(String));
    }
    // 已安装的扩展（由 agent 侧注入，客户端传不了）
    if (Array.isArray(profile.loadExtensions) && profile.loadExtensions.length > 0) {
      const list = profile.loadExtensions.join(',');
      args.push(`--load-extension=${list}`, `--disable-extensions-except=${list}`);
    }
    // 服务器部署（无头 / 容器）通过环境变量追加参数，例如
    // ROYL_EXTRA_ARGS="--headless=new --no-sandbox --disable-dev-shm-usage"
    if (process.env.ROYL_EXTRA_ARGS) {
      args.push(...process.env.ROYL_EXTRA_ARGS.split(/\s+/).filter(Boolean));
    }
    if (process.platform === 'linux' && process.getuid && process.getuid() === 0) {
      args.push('--no-sandbox');
    }
    args.push(profile.startUrl || 'about:blank');

    log('launch', { executable, args });

    const child = spawn(executable, args, {
      stdio: ['ignore', 'pipe', 'pipe'],
      windowsHide: true
    });

    const stderrTail = [];
    child.stderr?.on('data', (chunk) => {
      stderrTail.push(chunk.toString());
      if (stderrTail.length > 50) stderrTail.shift();
    });
    child.on('exit', (code, signal) => {
      log('browser-exit', { code, signal });
    });

    let devtools = null;
    const deadline = Date.now() + 30000;
    while (Date.now() < deadline) {
      if (child.exitCode !== null) {
        throw new Error(`Chromium 启动即退出 (code=${child.exitCode})：${stderrTail.join('').slice(-500)}`);
      }
      devtools = readDevToolsPort(userDataDir);
      if (devtools) break;
      await sleep(120);
    }
    if (!devtools) {
      try {
        child.kill();
      } catch {}
      throw new Error(`等待 DevTools 端口超时：${stderrTail.join('').slice(-500)}`);
    }

    const cdp = await new CDP(`ws://127.0.0.1:${devtools.port}${devtools.wsPath}`).connect();

    // 下载：让 Chromium 用 guid 当文件名落盘，原始文件名记在 DownloadStore 里
    let driverRef = null;
    if (downloads) {
      await cdp
        .send('Browser.setDownloadBehavior', {
          behavior: 'allowAndName',
          downloadPath: downloads.dir,
          eventsEnabled: true
        })
        .catch((err) => log('download-behavior-error', { message: err.message }));

      cdp.on('Browser.downloadWillBegin', (params) => {
        const item = downloads.begin(params.guid, {
          url: params.url,
          filename: params.suggestedFilename,
          sessionId: profileId
        });
        log('download-begin', { guid: params.guid, filename: params.suggestedFilename });
        driverRef?.emit('download', { type: 'begin', ...downloads.toJSON(item) });
      });
      cdp.on('Browser.downloadProgress', (params) => {
        const item = downloads.progress(params.guid, {
          state: params.state,
          receivedBytes: params.receivedBytes,
          totalBytes: params.totalBytes
        });
        if (!item) return;
        if (params.state === 'completed' || params.state === 'canceled') {
          log('download-' + params.state, { guid: params.guid, filename: item.filename });
        }
        driverRef?.emit('download', { type: params.state || 'progress', ...downloads.toJSON(item) });
      });
    }

    // 启动命令里已经带了 startUrl，Chrome 会自己开一个标签；直接复用它，
    // 否则会多出一个重复标签（多一个渲染进程，这台小机器扛不住）。
    let targetId = null;
    const targets = await cdp.send('Target.getTargets').catch(() => null);
    const existing = (targets?.targetInfos || []).find((item) => item.type === 'page');
    if (existing) {
      targetId = existing.targetId;
    } else {
      const created = await cdp.send('Target.createTarget', {
        url: profile.startUrl || 'about:blank'
      });
      targetId = created.targetId;
    }
    const { sessionId } = await cdp.send('Target.attachToTarget', { targetId, flatten: true });

    const driver = new ChromiumDriver({ child, cdp, sessionId, targetId, profile, log });
    driverRef = driver;

    // 页面里的 target=_blank / window.open 会新建标签，不接管的话手机端就是"点了没反应"
    cdp.on('Target.targetCreated', ({ targetInfo }) => driver._onTargetCreated(targetInfo));
    cdp.on('Target.targetInfoChanged', ({ targetInfo }) => driver._onTargetInfoChanged(targetInfo));
    cdp.on('Target.targetDestroyed', ({ targetId }) => driver._onTargetDestroyed(targetId));
    await cdp
      .send('Target.setDiscoverTargets', { discover: true })
      .catch((err) => log('discover-error', { message: err.message }));

    await driver._setup();
    return driver;
  }

  async _setup() {
    const s = this.cdpSessionId;
    const cdp = this.cdp;

    // 切过 target 的话，旧会话上的监听全部作废
    for (const unsubscribe of this._unsubs) {
      try {
        unsubscribe();
      } catch {}
    }
    this._unsubs = [];

    await cdp.send('Page.enable', {}, s);
    await cdp.send('Runtime.enable', {}, s);
    await cdp.send('Log.enable', {}, s).catch(() => {});

    // --user-agent 只改 UA 字符串，navigator.platform 仍暴露真实平台。
    // 「Windows UA + Linux x86_64」是风控最爱查的矛盾组合，这里一并覆盖。
    if (this.profile.userAgent) {
      const ua = String(this.profile.userAgent);
      const platform = /Windows/i.test(ua)
        ? 'Win32'
        : /Macintosh|Mac OS X/i.test(ua)
          ? 'MacIntel'
          : /Android/i.test(ua)
            ? 'Linux armv8l'
            : /iPhone|iPad|iPod/i.test(ua)
              ? 'iPhone'
              : 'Linux x86_64';
      const acceptLanguage = this.profile.locale || this.profile.language || 'en-US';
      await cdp
        .send('Emulation.setUserAgentOverride', { userAgent: ua, platform, acceptLanguage }, s)
        .catch((err) => this.log('user-agent-error', { message: err.message }));
    }

    // 固定视口，坐标换算才稳定
    await cdp.send(
      'Emulation.setDeviceMetricsOverride',
      {
        width: this.viewport.width,
        height: this.viewport.height,
        deviceScaleFactor: 1,
        mobile: false
      },
      s
    ).catch((err) => this.log('viewport-error', { message: err.message }));

    if (this.profile.timezone) {
      await cdp
        .send('Emulation.setTimezoneOverride', { timezoneId: this.profile.timezone }, s)
        .catch((err) => this.log('timezone-error', { message: err.message }));
    }
    if (this.profile.locale) {
      await cdp
        .send('Emulation.setLocaleOverride', { locale: this.profile.locale }, s)
        .catch(() => {});
    }

    const credentials = proxyCredentials(this.profile.proxy);
    if (credentials) {
      // 代理账号密码只能通过 Fetch 的 authRequired 事件注入
      await cdp
        .send('Fetch.enable', { handleAuthRequests: true, patterns: [{ urlPattern: '*' }] }, s)
        .catch((err) => this.log('fetch-enable-error', { message: err.message }));

      this._unsubs.push(
        cdp.on('Fetch.authRequired', async (params, session) => {
          if (session !== s) return;
          try {
            await cdp.send(
              'Fetch.continueWithAuth',
              {
                requestId: params.requestId,
                authChallengeResponse: {
                  response: 'ProvideCredentials',
                  username: credentials.username,
                  password: credentials.password
                }
              },
              s
            );
          } catch (err) {
            this.log('auth-error', { message: err.message });
          }
        })
      );

      this._unsubs.push(
        cdp.on('Fetch.requestPaused', async (params, session) => {
          if (session !== s || params.responseStatusCode) return;
          if (params.responseErrorReason) return;
          try {
            await cdp.send('Fetch.continueRequest', { requestId: params.requestId }, s);
          } catch (err) {
            this.log('continue-error', { message: err.message });
          }
        })
      );
    }

    this._unsubs.push(
      cdp.on('Page.screencastFrame', (params, session) => {
        if (session !== s) return;
        cdp
          .send('Page.screencastFrameAck', { sessionId: params.sessionId }, s)
          .catch(() => {});
        this._frameSeq += 1;
        this.emit('frame', {
          data: params.data,
          width: this.viewport.width,
          height: this.viewport.height,
          seq: this._frameSeq
        });
      })
    );

    this._unsubs.push(
      cdp.on('Page.frameNavigated', (params, session) => {
        if (session !== s) return;
        if (params.frame && params.frame.parentId === undefined) {
          this.emit('url', params.frame.url);
        }
      })
    );

    this._unsubs.push(
      cdp.on('Page.navigatedWithinDocument', (params, session) => {
        if (session !== s) return;
        this.emit('url', params.url);
      })
    );

    this._unsubs.push(
      cdp.on('Runtime.consoleAPICalled', (params, session) => {
        if (session !== s) return;
        const text = (params.args || [])
          .map((arg) => (arg.value !== undefined ? String(arg.value) : arg.description || ''))
          .join(' ');
        this.emit('log', { level: params.type, text, source: 'console' });
      })
    );

    this._unsubs.push(
      cdp.on('Log.entryAdded', (params, session) => {
        if (session !== s || !params.entry) return;
        this.emit('log', {
          level: params.entry.level,
          text: params.entry.text,
          source: 'log'
        });
      })
    );

    this._unsubs.push(
      cdp.on('Page.javascriptDialogOpening', async (params, session) => {
        if (session !== s) return;
        this.emit('dialog', { type: params.type, message: params.message });
        try {
          await cdp.send(
            'Page.handleJavaScriptDialog',
            { accept: params.type !== 'beforeunload' },
            s
          );
        } catch {}
      })
    );

    if (this.screencast.enabled) {
      await this.setScreencast(this.screencast).catch(() => {});
    }
  }

  // ---------- 导航 ----------

  // MARK: - 标签（target）管理

  _recordTarget(targetInfo) {
    if (!targetInfo || targetInfo.type !== 'page') return null;
    const existing = this.targets.get(targetInfo.targetId) || {};
    const next = {
      targetId: targetInfo.targetId,
      url: targetInfo.url || existing.url || '',
      title: targetInfo.title || existing.title || '',
      openerId: targetInfo.openerId || existing.openerId || '',
      visited: existing.visited === true
    };
    this.targets.set(targetInfo.targetId, next);
    return next;
  }

  listTargets() {
    return [...this.targets.values()]
      // 浏览器启动自带的空白标签：没访问过、也没被切过去过，就不显示
      .filter((item) => {
        if (item.targetId === this.targetId) return true;
        if (item.visited) return true;
        return Boolean(item.url) && item.url !== 'about:blank';
      })
      .map((item) => ({
        targetId: item.targetId,
        url: item.url,
        title: item.title,
        active: item.targetId === this.targetId
      }));
  }

  _emitTargets() {
    this.emit('targets', { targets: this.listTargets() });
  }

  async _onTargetCreated(targetInfo) {
    if (!targetInfo || targetInfo.type !== 'page') return;
    this._recordTarget(targetInfo);
    if (targetInfo.targetId === this.targetId) {
      this._emitTargets();
      return;
    }
    this.log('target-created', {
      targetId: targetInfo.targetId,
      url: targetInfo.url,
      opener: targetInfo.openerId || ''
    });
    this._emitTargets();

    // 一个浏览器实例只服务一个会话，运行期新冒出来的页面标签一定是当前页面打开的
    // （target=_blank / window.open）。不接管的话手机端点了链接就是"没反应"。
    // Chrome 这个版本不返回 openerId，所以不能依赖它判断。
    if (this._switching) return;
    await this.switchTarget(targetInfo.targetId);
  }

  _onTargetInfoChanged(targetInfo) {
    if (!targetInfo || targetInfo.type !== 'page') return;
    this._recordTarget(targetInfo);
    this._emitTargets();
  }

  _onTargetDestroyed(targetId) {
    if (!this.targets.has(targetId)) return;
    this.targets.delete(targetId);
    this.log('target-destroyed', { targetId });
    if (targetId === this.targetId) {
      const fallback = [...this.targets.keys()][0];
      if (fallback) {
        this.switchTarget(fallback, { pushHistory: false }).catch(() => {});
      } else {
        this.emit('closed');
      }
      return;
    }
    this._emitTargets();
  }

  async switchTarget(targetId, { pushHistory = true } = {}) {
    if (!targetId || targetId === this.targetId) return false;
    const previous = { targetId: this.targetId };
    this._switching = true;
    try {
      const { sessionId } = await this.cdp.send('Target.attachToTarget', { targetId, flatten: true });
      await this.cdp.send('Page.stopScreencast', {}, this.cdpSessionId).catch(() => {});
      if (pushHistory) this._targetHistory.push(previous);
      const record = this.targets.get(targetId);
      if (record) record.visited = true;
      this.targetId = targetId;
      this.cdpSessionId = sessionId;
      await this._setup();
      await this.setScreencast({
        enabled: this.screencast.enabled,
        quality: this.screencast.quality,
        maxWidth: this.screencast.maxWidth
      });
      this._emitTargets();
      this.emit('target-changed', { targetId, url: this.targets.get(targetId)?.url || '' });
      this.log('target-switch', { targetId });
      return true;
    } catch (err) {
      this.log('target-switch-error', { targetId, message: err.message });
      return false;
    } finally {
      this._switching = false;
    }
  }

  async newTarget(url = 'about:blank') {
    try {
      const { targetId } = await this.cdp.send('Target.createTarget', { url });
      await this.switchTarget(targetId);
      return targetId;
    } catch (err) {
      this.log('new-target-error', { message: err.message });
      return null;
    }
  }

  async closeTarget(targetId) {
    if (!targetId || targetId === this.targetId) return false;
    try {
      await this.cdp.send('Target.closeTarget', { targetId });
      return true;
    } catch (err) {
      this.log('close-target-error', { targetId, message: err.message });
      return false;
    }
  }

  async navigate(url) {
    await this.cdp.send('Page.navigate', { url: String(url) }, this.cdpSessionId);
  }

  async back() {
    const history = await this.cdp
      .send('Page.getNavigationHistory', {}, this.cdpSessionId)
      .catch(() => null);
    if (history && history.currentIndex <= 0 && this._targetHistory.length > 0) {
      // 当前标签没有可回退的历史：多半是从别的标签点链接过来的，退回原标签
      const previous = this._targetHistory.pop();
      if (previous && this.targets.has(previous.targetId)) {
        await this.switchTarget(previous.targetId, { pushHistory: false });
        return;
      }
    }
    await this.cdp.send('Runtime.evaluate', { expression: 'history.back()' }, this.cdpSessionId).catch(() => {});
  }

  async forward() {
    await this.cdp.send('Runtime.evaluate', { expression: 'history.forward()' }, this.cdpSessionId).catch(() => {});
  }

  async reload() {
    await this.cdp.send('Page.reload', { ignoreCache: false }, this.cdpSessionId).catch(() => {});
  }

  async stop() {
    await this.cdp.send('Page.stopLoading', {}, this.cdpSessionId).catch(() => {});
  }

  // ---------- 输入 ----------

  _toPixels(x, y) {
    const nx = Number.isFinite(x) ? Math.min(1, Math.max(0, x)) : 0;
    const ny = Number.isFinite(y) ? Math.min(1, Math.max(0, y)) : 0;
    return {
      x: Math.round(nx * this.viewport.width),
      y: Math.round(ny * this.viewport.height)
    };
  }

  async mouse(event = {}) {
    const s = this.cdpSessionId;
    const button = event.button === 'right' ? 'right' : event.button === 'middle' ? 'middle' : 'left';
    const buttonsMask = button === 'right' ? 2 : button === 'middle' ? 4 : 1;
    const point = this._toPixels(event.x, event.y);

    if (event.type === 'wheel') {
      await this.cdp
        .send(
          'Input.dispatchMouseEvent',
          {
            type: 'mouseWheel',
            x: point.x,
            y: point.y,
            deltaX: Number(event.deltaX || 0),
            deltaY: Number(event.deltaY || 0),
            pointerType: 'mouse'
          },
          s
        )
        .catch(() => {});
      return;
    }

    const typeMap = { move: 'mouseMoved', down: 'mousePressed', up: 'mouseReleased' };
    const type = typeMap[event.type];
    if (!type) return;

    await this.cdp
      .send(
        'Input.dispatchMouseEvent',
        {
          type,
          x: point.x,
          y: point.y,
          button,
          buttons: type === 'mouseReleased' ? 0 : buttonsMask,
          clickCount: event.clickCount || 1,
          pointerType: 'mouse'
        },
        s
      )
      .catch(() => {});
  }

  async tap(x, y) {
    const point = this._toPixels(x, y);
    const s = this.cdpSessionId;
    const base = { x: point.x, y: point.y, button: 'left', clickCount: 1, pointerType: 'mouse' };
    await this.cdp.send('Input.dispatchMouseEvent', { ...base, type: 'mousePressed', buttons: 1 }, s).catch(() => {});
    await this.cdp.send('Input.dispatchMouseEvent', { ...base, type: 'mouseReleased', buttons: 0 }, s).catch(() => {});
  }

  async key(event = {}) {
    const s = this.cdpSessionId;
    const type = event.type === 'up' ? 'keyUp' : event.type === 'char' ? 'char' : 'keyDown';
    const params = {
      type,
      key: event.key || '',
      code: event.code || '',
      windowsVirtualKeyCode: Number(event.keyCode || 0),
      nativeVirtualKeyCode: Number(event.keyCode || 0),
      text: event.text,
      unmodifiedText: event.text
    };
    if (type === 'char' && !params.text) return;
    await this.cdp.send('Input.dispatchKeyEvent', params, s).catch(() => {});
  }

  async insertText(text) {
    const value = String(text || '');
    if (!value) return;
    await this.cdp
      .send('Input.insertText', { text: value }, this.cdpSessionId)
      .catch(async () => {
        for (const ch of value) {
          await this.key({ type: 'char', key: ch, text: ch, keyCode: 0 }).catch(() => {});
        }
      });
  }

  async wheel(deltaY, deltaX = 0, x = 0.5, y = 0.5) {
    await this.mouse({ type: 'wheel', x, y, deltaY, deltaX });
  }

  // ---------- 视口 / 串流 ----------

  async resize(width, height) {
    const w = Math.max(320, Math.min(2560, Number(width) || this.viewport.width));
    const h = Math.max(240, Math.min(1600, Number(height) || this.viewport.height));
    this.viewport = { width: w, height: h };
    await this.cdp
      .send(
        'Emulation.setDeviceMetricsOverride',
        { width: w, height: h, deviceScaleFactor: 1, mobile: false },
        this.cdpSessionId
      )
      .catch(() => {});
    if (this.screencast.enabled) await this.setScreencast(this.screencast).catch(() => {});
    return this.viewport;
  }

  async setScreencast(options = {}) {
    const next = {
      enabled: options.enabled !== undefined ? Boolean(options.enabled) : this.screencast.enabled,
      quality: Math.max(20, Math.min(90, Number(options.quality) || this.screencast.quality)),
      maxWidth: Math.max(320, Math.min(2560, Number(options.maxWidth) || this.screencast.maxWidth))
    };
    this.screencast = next;

    if (!next.enabled) {
      await this.cdp.send('Page.stopScreencast', {}, this.cdpSessionId).catch(() => {});
      return this.screencast;
    }

    await this.cdp.send('Page.stopScreencast', {}, this.cdpSessionId).catch(() => {});
    await this.cdp
      .send(
        'Page.startScreencast',
        {
          format: 'jpeg',
          quality: next.quality,
          maxWidth: next.maxWidth,
          maxHeight: Math.round(next.maxWidth * 0.75),
          everyNthFrame: 1
        },
        this.cdpSessionId
      )
      .catch((err) => this.log('screencast-error', { message: err.message }));
    return this.screencast;
  }

  async evaluate(expression) {
    const result = await this.cdp.send(
      'Runtime.evaluate',
      { expression: String(expression), returnByValue: true, awaitPromise: true },
      this.cdpSessionId
    );
    if (result.exceptionDetails) {
      throw new Error(result.exceptionDetails.text || 'evaluate 失败');
    }
    return result.result?.value;
  }

  async close() {
    if (this.closed) return;
    this.closed = true;
    for (const unsub of this._unsubs) {
      try {
        unsub();
      } catch {}
    }
    this._unsubs = [];
    try {
      await this.cdp.send('Browser.close').catch(() => {});
    } catch {}
    this.cdp.close();
    try {
      this.child.kill();
    } catch {}
    this.emit('closed');
  }
}
