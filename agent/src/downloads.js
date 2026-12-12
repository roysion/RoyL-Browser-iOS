import fs from 'node:fs';
import path from 'node:path';

/**
 * 远端浏览器的下载记录。
 *
 * Chromium 用 `allowAndName` 落盘：文件名就是 guid，避免同名冲突；
 * 原始文件名保存在记录里，下载时通过 Content-Disposition 还原。
 */
export class DownloadStore {
  constructor(dir) {
    this.dir = dir;
    this.items = new Map();
    fs.mkdirSync(this.dir, { recursive: true });
  }

  begin(guid, { url = '', filename = '', sessionId = '' } = {}) {
    const item = {
      guid,
      url,
      filename: filename || `${guid}.bin`,
      sessionId,
      state: 'inProgress',
      receivedBytes: 0,
      totalBytes: 0,
      createdAt: Date.now()
    };
    this.items.set(guid, item);
    return item;
  }

  progress(guid, { state, receivedBytes, totalBytes } = {}) {
    const item = this.items.get(guid);
    if (!item) return null;
    if (state) item.state = state;
    if (Number.isFinite(receivedBytes)) item.receivedBytes = receivedBytes;
    if (Number.isFinite(totalBytes)) item.totalBytes = totalBytes;
    return item;
  }

  list(sessionId) {
    const all = [...this.items.values()]
      .filter((item) => !sessionId || item.sessionId === sessionId)
      // 文件被清理掉的记录不再展示（下载中的除外）
      .filter((item) => item.state === 'inProgress' || this.pathFor(item.guid))
      .sort((a, b) => b.createdAt - a.createdAt);
    return all.map((item) => this.toJSON(item));
  }

  toJSON(item) {
    const file = this.pathFor(item.guid);
    return {
      guid: item.guid,
      url: item.url,
      filename: item.filename,
      sessionId: item.sessionId,
      state: item.state,
      receivedBytes: item.receivedBytes,
      totalBytes: item.totalBytes,
      createdAt: item.createdAt,
      exists: Boolean(file)
    };
  }

  meta(guid) {
    return this.items.get(String(guid)) || null;
  }

  pathFor(guid) {
    const file = path.join(this.dir, String(guid));
    try {
      const stat = fs.statSync(file);
      return stat.isFile() ? file : null;
    } catch {
      return null;
    }
  }

  remove(guid) {
    this.items.delete(guid);
    try {
      fs.rmSync(path.join(this.dir, String(guid)), { force: true });
    } catch {}
  }

  /** 清掉过旧的记录与文件，避免把服务器磁盘吃满 */
  sweep(maxAgeMs = 7 * 24 * 60 * 60 * 1000) {
    const cutoff = Date.now() - maxAgeMs;
    for (const [guid, item] of this.items) {
      if (item.createdAt < cutoff) this.remove(guid);
    }
  }
}
