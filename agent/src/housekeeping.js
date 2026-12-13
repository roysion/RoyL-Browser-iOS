import fs from 'node:fs';
import path from 'node:path';

/** 递归统计目录大小（profile 目录里全是小文件，stat 次数可控） */
export function dirSize(dir) {
  let total = 0;
  let entries = [];
  try {
    entries = fs.readdirSync(dir, { withFileTypes: true });
  } catch {
    return 0;
  }
  for (const entry of entries) {
    const full = path.join(dir, entry.name);
    try {
      if (entry.isDirectory()) {
        total += dirSize(full);
      } else if (entry.isSymbolicLink()) {
        continue;
      } else {
        total += fs.statSync(full).size;
      }
    } catch {
      /* 读不到就跳过 */
    }
  }
  return total;
}

/**
 * 回收没人用的环境目录。
 *
 * 规则（先按时间，再按总容量）：
 *   1. 超过 maxAgeDays 天没改动过的目录直接删
 *   2. 如果剩余总量仍超过 maxMB，从最久没用的开始删，直到压到上限以内
 *
 * 正在运行的会话对应目录永远不删。
 */
export function sweepProfiles({
  dataDir,
  activeIds = [],
  maxAgeDays = 14,
  maxMB = 600,
  now = Date.now(),
  log = () => {}
}) {
  const root = path.join(dataDir, 'profiles');
  const active = new Set(activeIds);

  let entries = [];
  try {
    entries = fs.readdirSync(root, { withFileTypes: true });
  } catch {
    return { removed: [], freedBytes: 0, keptBytes: 0 };
  }

  const profiles = [];
  for (const entry of entries) {
    if (!entry.isDirectory()) continue;
    const full = path.join(root, entry.name);
    let stat;
    try {
      stat = fs.statSync(full);
    } catch {
      continue;
    }
    profiles.push({
      id: entry.name,
      dir: full,
      mtime: stat.mtimeMs,
      bytes: dirSize(full)
    });
  }

  // 最久没用的排前面
  profiles.sort((a, b) => a.mtime - b.mtime);

  const removed = [];
  let freedBytes = 0;
  const maxAgeMs = maxAgeDays > 0 ? maxAgeDays * 24 * 60 * 60 * 1000 : 0;
  const survivors = [];

  for (const profile of profiles) {
    if (active.has(profile.id)) {
      survivors.push(profile);
      continue;
    }
    if (maxAgeMs > 0 && now - profile.mtime > maxAgeMs) {
      try {
        fs.rmSync(profile.dir, { recursive: true, force: true });
        removed.push({ id: profile.id, bytes: profile.bytes, reason: 'expired' });
        freedBytes += profile.bytes;
        continue;
      } catch (err) {
        log('profile-sweep-error', { id: profile.id, message: err.message });
      }
    }
    survivors.push(profile);
  }

  // 还超就继续按最久未用删
  const capBytes = maxMB > 0 ? maxMB * 1024 * 1024 : 0;
  if (capBytes > 0) {
    let total = survivors.reduce((sum, item) => sum + item.bytes, 0);
    for (const profile of survivors) {
      if (total <= capBytes) break;
      if (active.has(profile.id)) continue;
      try {
        fs.rmSync(profile.dir, { recursive: true, force: true });
        removed.push({ id: profile.id, bytes: profile.bytes, reason: 'over-cap' });
        freedBytes += profile.bytes;
        total -= profile.bytes;
      } catch (err) {
        log('profile-sweep-error', { id: profile.id, message: err.message });
      }
    }
  }

  const keptBytes = survivors
    .filter((item) => !removed.some((r) => r.id === item.id))
    .reduce((sum, item) => sum + item.bytes, 0);

  if (removed.length > 0) {
    log('profile-swept', {
      removed: removed.map((item) => `${item.id}(${Math.round(item.bytes / 1048576)}MB/${item.reason})`),
      freedMB: Math.round(freedBytes / 1048576),
      keptMB: Math.round(keptBytes / 1048576),
      activeKept: [...active]
    });
  }

  return { removed, freedBytes, keptBytes };
}
