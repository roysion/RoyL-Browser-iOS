import fs from 'node:fs';
import path from 'node:path';
import zlib from 'node:zlib';
import crypto from 'node:crypto';

const EOCD_SIG = 0x06054b50;
const CENTRAL_SIG = 0x02014b50;
const LOCAL_SIG = 0x04034b50;

function findEOCD(buf) {
  const min = Math.max(0, buf.length - 0x10000 - 22);
  for (let i = buf.length - 22; i >= min; i -= 1) {
    if (buf.readUInt32LE(i) === EOCD_SIG) return i;
  }
  return -1;
}

/** 只解压 zip：CRX 之类的容器请在本地拆成 zip 再传 */
export function unzipBuffer(buf, destDir) {
  const eocd = findEOCD(buf);
  if (eocd < 0) throw new Error('不是有效的 zip 文件');

  const count = buf.readUInt16LE(eocd + 10);
  let offset = buf.readUInt32LE(eocd + 16);
  const files = [];

  for (let i = 0; i < count; i += 1) {
    if (offset + 46 > buf.length || buf.readUInt32LE(offset) !== CENTRAL_SIG) break;
    const method = buf.readUInt16LE(offset + 10);
    const compSize = buf.readUInt32LE(offset + 20);
    const nameLen = buf.readUInt16LE(offset + 28);
    const extraLen = buf.readUInt16LE(offset + 30);
    const commentLen = buf.readUInt16LE(offset + 32);
    const localOffset = buf.readUInt32LE(offset + 42);
    const name = buf.toString('utf8', offset + 46, offset + 46 + nameLen);
    files.push({ name, method, compSize, localOffset });
    offset += 46 + nameLen + extraLen + commentLen;
  }

  if (files.length === 0) throw new Error('zip 里没有文件');

  for (const entry of files) {
    const name = entry.name.replace(/\\/g, '/');
    if (name.includes('..') || name.startsWith('/')) {
      throw new Error(`zip 内含非法路径：${entry.name}`);
    }
    const target = path.join(destDir, name);
    if (name.endsWith('/')) {
      fs.mkdirSync(target, { recursive: true });
      continue;
    }
    if (entry.localOffset + 30 > buf.length || buf.readUInt32LE(entry.localOffset) !== LOCAL_SIG) {
      throw new Error(`zip 条目损坏：${name}`);
    }
    const localNameLen = buf.readUInt16LE(entry.localOffset + 26);
    const localExtraLen = buf.readUInt16LE(entry.localOffset + 28);
    const dataStart = entry.localOffset + 30 + localNameLen + localExtraLen;
    const raw = buf.subarray(dataStart, dataStart + entry.compSize);

    let data;
    if (entry.method === 0) {
      data = raw;
    } else if (entry.method === 8) {
      data = zlib.inflateRawSync(raw);
    } else {
      throw new Error(`不支持的压缩方式 ${entry.method}：${name}`);
    }

    fs.mkdirSync(path.dirname(target), { recursive: true });
    fs.writeFileSync(target, data);
  }
}

function readManifest(dir) {
  const file = path.join(dir, 'manifest.json');
  const raw = fs.readFileSync(file, 'utf8');
  const parsed = JSON.parse(raw);
  return {
    name: String(parsed.name || path.basename(dir)),
    version: String(parsed.version || '0'),
    manifestVersion: Number(parsed.manifest_version || 3)
  };
}

function slug(text) {
  return String(text)
    .replace(/[^a-zA-Z0-9._-]+/g, '-')
    .replace(/^-+|-+$/g, '')
    .slice(0, 40) || 'ext';
}

/**
 * 扩展仓库：每个扩展一个目录，启动 Chromium 时通过 --load-extension 注入。
 *
 * 注意：只有带完整图形栈的 Chromium（--headless=new）才支持扩展；
 * chrome-headless-shell 不支持，会静默忽略。
 */
export class ExtensionStore {
  constructor(dir) {
    this.dir = dir;
    fs.mkdirSync(this.dir, { recursive: true });
  }

  list() {
    const out = [];
    let names = [];
    try {
      names = fs.readdirSync(this.dir);
    } catch {
      return out;
    }
    for (const name of names) {
      const full = path.join(this.dir, name);
      try {
        if (!fs.statSync(full).isDirectory()) continue;
        const manifest = readManifest(full);
        out.push({ id: name, ...manifest, path: full });
      } catch {
        /* 没有 manifest 的目录直接跳过 */
      }
    }
    return out.sort((a, b) => a.name.localeCompare(b.name));
  }

  /** 解压安装，返回新扩展的信息；同 id 会被覆盖 */
  install(buffer) {
    const temp = path.join(this.dir, `.tmp-${Date.now()}`);
    fs.rmSync(temp, { recursive: true, force: true });
    fs.mkdirSync(temp, { recursive: true });
    try {
      unzipBuffer(buffer, temp);
      const manifest = readManifest(temp);
      const hash = crypto.createHash('sha1').update(`${manifest.name}@${manifest.version}`).digest('hex').slice(0, 6);
      const id = `${slug(manifest.name)}-${hash}`;
      const target = path.join(this.dir, id);
      fs.rmSync(target, { recursive: true, force: true });
      fs.renameSync(temp, target);
      return { id, ...manifest, path: target };
    } finally {
      fs.rmSync(temp, { recursive: true, force: true });
    }
  }

  remove(id) {
    const safe = slug(id);
    if (!safe || safe !== id) throw new Error('扩展 id 不合法');
    const target = path.join(this.dir, safe);
    if (!target.startsWith(this.dir)) throw new Error('扩展 id 不合法');
    fs.rmSync(target, { recursive: true, force: true });
  }

  paths() {
    return this.list().map((item) => item.path);
  }
}
