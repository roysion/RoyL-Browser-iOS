import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';

const isWindows = process.platform === 'win32';
const isMac = process.platform === 'darwin';

function exists(file) {
  try {
    return fs.existsSync(file);
  } catch {
    return false;
  }
}

function env(name) {
  return process.env[name] && process.env[name].length > 0 ? process.env[name] : null;
}

/**
 * 找一个可用的 Chromium 内核：
 *   1. ROYL_BROWSER 环境变量
 *   2. 系统 Chrome / Chromium / Edge
 */
export function findBrowser() {
  const candidates = [];
  const push = (...paths) => {
    for (const p of paths) if (p) candidates.push(p);
  };

  push(env('ROYL_BROWSER'));

  if (isWindows) {
    const local = env('LOCALAPPDATA');
    const programFiles = env('ProgramFiles') || 'C:\\Program Files';
    const programFilesX86 = env('ProgramFiles(x86)') || 'C:\\Program Files (x86)';
    push(
      `${programFiles}\\Google\\Chrome\\Application\\chrome.exe`,
      `${programFilesX86}\\Google\\Chrome\\Application\\chrome.exe`,
      local ? `${local}\\Google\\Chrome\\Application\\chrome.exe` : null,
      `${programFiles}\\Microsoft\\Edge\\Application\\msedge.exe`,
      `${programFilesX86}\\Microsoft\\Edge\\Application\\msedge.exe`
    );
  } else if (isMac) {
    push(
      '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
      '/Applications/Chromium.app/Contents/MacOS/Chromium',
      '/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge',
      path.join(os.homedir(), 'Applications/Google Chrome.app/Contents/MacOS/Google Chrome')
    );
  } else {
    push(
      '/usr/bin/google-chrome',
      '/usr/bin/google-chrome-stable',
      '/usr/bin/chromium',
      '/usr/bin/chromium-browser',
      '/snap/bin/chromium',
      '/usr/bin/microsoft-edge'
    );
  }

  for (const candidate of candidates) {
    if (candidate && exists(candidate)) return candidate;
  }

  // 最后尝试 PATH 里的命令
  for (const name of ['google-chrome', 'chromium', 'chromium-browser', 'chrome', 'msedge']) {
    for (const dir of (process.env.PATH || '').split(path.delimiter)) {
      const full = path.join(dir, isWindows ? `${name}.exe` : name);
      if (exists(full)) return full;
    }
  }
  return null;
}

/** 每个环境一个独立的 user-data-dir */
export function profileDataDir(dataDir, profileId) {
  const safe = String(profileId || 'default').replace(/[^a-zA-Z0-9._-]/g, '_');
  return path.join(dataDir, 'profiles', safe);
}
