import { randomUUID } from 'node:crypto';
import { existsSync, readFileSync, renameSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';

const directory = process.env.KEYPORT_TRIAL_BRIDGE;
const id = randomUUID();
const stem = join(directory, id);
writeFileSync(stem + '.pending', JSON.stringify(process.argv.slice(2)), { flag: 'wx', mode: 0o600 });
renameSync(stem + '.pending', stem + '.request');
const wait = new Int32Array(new SharedArrayBuffer(4));
for (let attempt = 0; attempt < 1000; attempt++) {
  if (existsSync(stem + '.response')) {
    const result = JSON.parse(readFileSync(stem + '.response', 'utf8'));
    process.stdout.write(result.stdout);
    process.stderr.write(result.stderr);
    process.exitCode = result.code;
    break;
  }
  if (attempt === 999) throw new Error('隔离网关未返回结果');
  Atomics.wait(wait, 0, 0, 10);
}
