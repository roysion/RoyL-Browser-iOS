import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import test from 'node:test';
import { sweepProfiles, dirSize } from '../src/housekeeping.js';

function makeProfile(root, id, { ageDays = 0, sizeKB = 4 } = {}) {
  const dir = path.join(root, 'profiles', id);
  fs.mkdirSync(dir, { recursive: true });
  const blob = Buffer.alloc(sizeKB * 1024, 1);
  fs.writeFileSync(path.join(dir, 'data.bin'), blob);
  if (ageDays > 0) {
    const stamp = new Date(Date.now() - ageDays * 24 * 60 * 60 * 1000);
    fs.utimesSync(dir, stamp, stamp);
  }
  return dir;
}

test('超过保留天数的环境目录会被清掉，正在运行的保留', () => {
  const dataDir = fs.mkdtempSync(path.join(os.tmpdir(), 'royl-house-'));
  const oldDir = makeProfile(dataDir, 'old-env', { ageDays: 30 });
  const nowDir = makeProfile(dataDir, 'new-env', { ageDays: 0 });
  const activeOldDir = makeProfile(dataDir, 'active-env', { ageDays: 60 });

  const result = sweepProfiles({
    dataDir,
    activeIds: ['active-env'],
    maxAgeDays: 14,
    maxMB: 0
  });

  assert.equal(fs.existsSync(oldDir), false);
  assert.equal(fs.existsSync(nowDir), true);
  assert.equal(fs.existsSync(activeOldDir), true, '正在运行的环境即使过期也不能删');
  assert.deepEqual(result.removed.map((item) => item.id), ['old-env']);
  assert.equal(result.removed[0].reason, 'expired');
  fs.rmSync(dataDir, { recursive: true, force: true });
});

test('总量超过上限时按最久未用回收，且不碰运行中的环境', () => {
  const dataDir = fs.mkdtempSync(path.join(os.tmpdir(), 'royl-house-'));
  const a = makeProfile(dataDir, 'a', { ageDays: 10 });
  const b = makeProfile(dataDir, 'b', { ageDays: 5 });
  const c = makeProfile(dataDir, 'c', { ageDays: 0 });
  const active = makeProfile(dataDir, 'active', { ageDays: 20 });

  const before = dirSize(path.join(dataDir, 'profiles'));
  const result = sweepProfiles({
    dataDir,
    activeIds: ['active'],
    maxAgeDays: 0, // 只按容量回收
    maxMB: 0.008 // 约 8KB，逼它必须删
  });

  assert.ok(result.freedBytes > 0, '应该释放了空间');
  assert.equal(fs.existsSync(active), true, '运行中的环境必须保留');
  assert.ok(
    [a, b, c].some((dir) => fs.existsSync(dir) === false),
    '至少删掉一个最久未用的'
  );
  assert.ok(dirSize(path.join(dataDir, 'profiles')) < before);
  fs.rmSync(dataDir, { recursive: true, force: true });
});

test('什么都没超时不删任何东西', () => {
  const dataDir = fs.mkdtempSync(path.join(os.tmpdir(), 'royl-house-'));
  const dir = makeProfile(dataDir, 'keep-me', { ageDays: 1 });
  const result = sweepProfiles({ dataDir, maxAgeDays: 14, maxMB: 600 });
  assert.equal(result.removed.length, 0);
  assert.equal(fs.existsSync(dir), true);
  fs.rmSync(dataDir, { recursive: true, force: true });
});
