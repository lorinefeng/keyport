import { createHash, randomUUID } from 'node:crypto';
import { spawn, spawnSync } from 'node:child_process';
import {
  lstat, mkdir, mkdtemp, readFile, readdir, realpath, rename, rm, writeFile,
} from 'node:fs/promises';
import { homedir, tmpdir } from 'node:os';
import { dirname, isAbsolute, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { detectAgents, getSupportedAgents, installSkills, listSkills, removeSkills, version } from 'skills';

const resources = dirname(dirname(fileURLToPath(import.meta.url)));
const cli = resolve(resources, '..', 'MacOS', 'keyport-cli');
const configAdapter = join(dirname(cli), 'keyport-config');
const marker = '.keyport-owned';
const clients = { codex: 'codex', claude: 'claude-code' };

class SyncError extends Error {}
const hash = (bytes) => createHash('sha256').update(bytes).digest('hex');
const fail = (message) => { throw new SyncError(message); };

async function stat(path) {
  try {
    return await lstat(path);
  } catch (error) {
    if (error.code === 'ENOENT') return null;
    throw error;
  }
}

async function ownedSkill(path) {
  const directory = await stat(path);
  if (!directory) return null;
  if (!directory.isDirectory()) fail('现有 KeyPort Skill 路径由用户管理');
  const names = (await readdir(path)).sort().join(',');
  if (names !== [marker, 'SKILL.md'].sort().join(',')) fail('已有 Skill 目录包含非 KeyPort 托管文件');
  const doc = join(path, 'SKILL.md');
  const ownership = join(path, marker);
  for (const file of [doc, ownership]) {
    if (!(await stat(file))?.isFile()) fail('已有 Skill 目录包含非托管链接');
  }
  const bytes = await readFile(doc);
  const declared = (await readFile(ownership, 'utf8')).trim();
  if (declared !== hash(bytes)) fail('已有 Skill 已经手动修改，保留用户版本');
  return bytes;
}

async function withSyncLock(parent, work) {
  const lockDir = join(tmpdir(), 'keyport-agent-locks', hash(parent));
  await mkdir(lockDir, { recursive: true, mode: 0o700 });
  const guard = spawn(configAdapter, ['--hold-lock', join(lockDir, '.keyport-agent.lock')], {
    stdio: ['pipe', 'pipe', 'ignore'],
  });
  guard.stdin.on('error', () => {});
  const closed = new Promise((done) => guard.once('close', done));
  try {
    const ready = await Promise.race([
      new Promise((done) => guard.stdout.once('data', (data) => done(data.toString() === 'ready\n'))),
      new Promise((done) => guard.once('error', () => done(false))),
      closed.then(() => false),
    ]);
    if (!ready) fail('无法取得 KeyPort 同步锁。请检查权限或等待正在运行的同步');
    return await work();
  } finally {
    guard.stdin.end();
    await closed;
  }
}

async function discardTransaction(lock) {
  const discarded = lock + '.finished-' + randomUUID();
  await rename(lock, discarded);
  await rm(discarded, { recursive: true });
}

function runClient(name, args, cwd) {
  const env = { ...process.env, PATH: [
    '/opt/homebrew/bin', '/usr/local/bin', join(homedir(), '.local/bin'),
    process.env.PATH ?? '/usr/bin:/bin',
  ].join(':') };
  const result = spawnSync(name, args, { cwd, env, encoding: 'utf8', timeout: 30000, maxBuffer: 1024 * 1024 });
  if (result.error && result.error.code !== 'ENOENT') fail('无法运行客户端的 MCP 配置命令');
  return result;
}

function clientConfig(name) {
  if (name === 'codex') return resolve(process.env.CODEX_HOME || join(homedir(), '.codex'), 'config.toml');
  return resolve(process.env.CLAUDE_CONFIG_DIR || homedir(), '.claude.json');
}

async function readMCPPlan(name, action) {
  const path = clientConfig(name);
  const metadata = await stat(path);
  if (metadata && (!metadata.isFile() || metadata.size > 8 * 1024 * 1024)) {
    fail('客户端配置不是可安全写入的文件');
  }
  const content = metadata ? await readFile(path, 'utf8') : '';
  const local = spawnSync(configAdapter, [], {
    input: JSON.stringify({ client: name, action, executable: cli, content }),
    encoding: 'utf8', timeout: 5000, maxBuffer: 16 * 1024 * 1024,
  });
  if (local.error || local.status !== 0) fail(local.stderr?.trim() || '无法验证现有 MCP 配置');
  return { path, metadata, content, edit: JSON.parse(local.stdout) };
}

async function mcpStatus(name) {
  try {
    const { edit } = await readMCPPlan(name, 'inspect');
    return edit.before === 'owned' ? 'configured' : edit.before;
  } catch {
    return 'unavailable';
  }
}

async function mcpPlan(name, action, cwd) {
  const { path, metadata, content, edit } = await readMCPPlan(name, action);
  const scopedWrite = edit.replacement === undefined ? null : { file: path, before: content, metadata, after: edit.replacement };
  // Claude 的查询命令也会写配置；有文件时直接走局部编辑和只读核验。
  if (metadata || !scopedWrite) return scopedWrite;
  const result = runClient(name, ['--version'], cwd);
  if (result.status !== 0) return scopedWrite;
  return { argv: ['mcp', 'add', ...(name === 'claude' ? ['--scope', 'user'] : []), 'keyport', '--', cli, 'mcp'] };
}

async function applyMCP(name, action, cwd, change) {
  if (change?.argv && runClient(name, change.argv, cwd).status !== 0) fail('客户端未完成 MCP 更新');
  if (change?.file) {
    const relative = dirname(change.file);
    await mkdir(relative, { recursive: true, mode: 0o700 });
    const staging = await mkdtemp(join(relative, '.keyport-mcp-'));
    try {
      const next = join(staging, 'config');
      await writeFile(next, change.after, { mode: change.metadata ? change.metadata.mode & 0o777 : 0o600, flag: 'wx' });
      const observed = await stat(change.file);
      if (observed && !observed.isFile()) fail('MCP 配置路径在同步期间发生变化');
      const current = observed ? await readFile(change.file, 'utf8') : '';
      if (current !== change.before || Boolean(observed) !== Boolean(change.metadata)) fail('MCP 配置内容在同步期间发生变化');
      await rename(next, change.file);
    } finally {
      await rm(staging, { recursive: true, force: true });
    }
  }
  if (await mcpPlan(name, action, cwd)) fail('客户端 MCP 配置读回失败');
}

async function stageSkill(scratch, config, action, bytes) {
  const project = join(scratch, 'project');
  await mkdir(project);
  const source = join(scratch, 'keyport');
  await mkdir(source);
  await writeFile(join(source, 'SKILL.md'), bytes);
  const options = {
    cwd: project, scope: 'project', agents: [config.id], mode: 'copy',
    lockfile: false, telemetry: false, duplicates: 'error', symlinks: 'reject',
  };
  const installed = await installSkills(source, options);
  const expected = join(project, config.projectSkillsDir, 'keyport');
  if (installed.failed.length || !installed.installed.length
    || !(await readFile(join(expected, 'SKILL.md'))).equals(bytes)) {
    fail('Vercel Skills 未生成可验证的安装文件');
  }
  const listing = await listSkills(options);
  if (!listing.skills.some((item) => item.name === 'keyport')) fail('安装结果未被 Vercel Skills 识别');
  if (action === 'remove') {
    const removal = await removeSkills(['keyport'], options);
    if (removal.failed.length || !removal.removed.includes('keyport')) fail('Vercel Skills 无法完成卸载演练');
    // 部分共享副本会被 SDK 保留。实际目录由下方的所有权事务移除。
  }
  if (action === 'install') {
    await writeFile(join(expected, marker), hash(bytes) + '\n', { mode: 0o600, flag: 'wx' });
  }
  return expected;
}

async function expectedSkill() {
  const template = await readFile(join(resources, 'SKILL.md'), 'utf8');
  return Buffer.from(template.replaceAll('__KEYPORT_CLI__', cli));
}

async function recoverSync(lock, target, name, cwd) {
  if (!(await stat(lock))) return;
  const journal = join(lock, 'transaction.json');
  if (!(await stat(lock))?.isDirectory() || !(await stat(journal))?.isFile()) {
    fail('发现旧版或无法确认归属的同步目录，保留现有文件');
  }
  const { previous, next, action, mcp } = JSON.parse(await readFile(journal, 'utf8'));
  const validDigest = (value) => value === null || (typeof value === 'string' && /^[a-f0-9]{64}$/.test(value));
  if (!validDigest(previous) || !validDigest(next) || !['install', 'remove'].includes(action) || typeof mcp !== 'boolean') {
    fail('同步恢复记录无效，保留现有文件');
  }
  if (await stat(join(lock, 'committed'))) {
    await discardTransaction(lock);
    return;
  }
  const backup = join(lock, 'backup');
  const original = await ownedSkill(backup);
  const live = await ownedSkill(target);
  const liveHash = live === null ? null : hash(live);
  if ((original && hash(original) !== previous) || (!original && liveHash !== previous && previous !== null)
      || (liveHash !== null && liveHash !== previous && liveHash !== next)) {
    fail('中断之后的 Skill 已发生修改，保留当前文件与备份');
  }
  if (live && liveHash !== previous) {
    const retired = await mkdtemp(join(lock, 'retired.'));
    await rename(target, join(retired, 'keyport'));
  }
  if (original && liveHash !== previous) await rename(backup, target);
  if (mcp) {
    const reverse = action === 'install' ? 'remove' : 'install';
    await applyMCP(name, reverse, cwd, await mcpPlan(name, reverse, cwd));
  }
  await discardTransaction(lock);
}

async function changeSkill(config, parent, name, action, cwd, withMCP) {
  const target = join(parent, 'keyport');
  const lock = join(parent, '.keyport-syncing');
  await recoverSync(lock, target, name, cwd);
  const previous = await ownedSkill(target);
  const mcp = withMCP ? await mcpPlan(name, action, cwd) : null;
  const template = action === 'install' ? await expectedSkill() : previous;
  const preparation = await mkdtemp(join(parent, '.keyport-preparing.'));
  const journal = join(lock, 'transaction.json');
  try {
    await writeFile(join(preparation, 'transaction.json'), JSON.stringify({ previous: previous && hash(previous),
      next: action === 'install' ? hash(template) : null, action, mcp: Boolean(mcp) }),
    { mode: 0o600, flag: 'wx', flush: true });
    await rename(preparation, lock);
    let replacement;
    if (template) {
      const scratch = await mkdtemp(join(lock, 'stage.'));
      const staged = await stageSkill(scratch, config, action, template);
      if (action === 'install') {
        replacement = join(lock, 'replacement');
        await rename(staged, replacement);
      }
    }
    const current = await ownedSkill(target);
    if ((previous === null && current !== null) || (previous && !previous.equals(current ?? Buffer.alloc(0)))) {
      fail('Skill 在同步过程中发生了变更');
    }
    if (current) await rename(target, join(lock, 'backup'));
    if (replacement) await rename(replacement, target);
    const readback = await ownedSkill(target);
    if (action === 'install' ? !readback?.equals(template) : readback !== null) fail('Skill 写入后核验失败');
    if (withMCP) await applyMCP(name, action, cwd, mcp);
    await writeFile(join(lock, 'committed'), '', { mode: 0o600, flag: 'wx', flush: true });
    await discardTransaction(lock);
    return { agent: name, action, installed: action === 'install', target, sdk: version, mcp: await mcpStatus(name) };
  } catch (error) {
    if (await stat(journal)) await recoverSync(lock, target, name, cwd);
    throw error;
  } finally {
    await rm(preparation, { recursive: true, force: true });
  }
}

async function sync(action, name, project, withMCP) {
  const id = clients[name];
  const config = getSupportedAgents().find((agent) => agent.id === id);
  if (!config) fail('不支持此 Agent');
  const cwd = project ?? homedir();
  const detection = await detectAgents({ cwd, config: { agents: { include: [id] }, telemetry: false } });
  const binary = spawnSync(name, ['--version'], {
    cwd, env: { ...process.env, PATH: ['/opt/homebrew/bin','/usr/local/bin',join(homedir(),'.local/bin'),
                                      process.env.PATH ?? ''].join(':') }, timeout: 3000, stdio: 'ignore',
  });
  const detected = detection.agents.includes(id) || binary.status === 0;
  const base = project ? join(project, config.projectSkillsDir) : config.globalSkillsDir;
  if (!base || !isAbsolute(base)) fail('无法解析 Agent 的 Skill 目录');
  if (action === 'detect') {
    const target = join(base, 'keyport');
    let skill = 'missing';
    try {
      const current = await ownedSkill(target);
      if (current) skill = current.equals(await expectedSkill()) ? 'synced' : 'outdated';
    } catch {
      skill = 'conflict';
    }
    return { agent: name, detected, installed: skill === 'synced' || skill === 'outdated',
      skill, mcp: await mcpStatus(name), target, sdk: version };
  }
  if (action === 'install' && !project && !detected) fail('尚未检测到此 Agent');
  if (action === 'install') await mkdir(base, { recursive: true, mode: 0o700 });
  if (!(await stat(base))) {
    if (withMCP) await applyMCP(name, action, cwd, await mcpPlan(name, action, cwd));
    return { agent: name, action, sdk: version, installed: false, mcp: await mcpStatus(name) };
  }
  const parent = await realpath(base);
  return withSyncLock(parent, () => changeSkill(config, parent, name, action, cwd, withMCP));
}

try {
  const [, , action, agent, ...args] = process.argv;
  const withMCP = args.includes('--mcp');
  const options = args.filter((arg) => arg !== '--mcp');
  if (!['detect','install','remove'].includes(action)
    || !Object.hasOwn(clients, agent) || (options.length && (options.length !== 2 || options[0] !== '--project'))) {
    fail('用法：sync.mjs detect|install|remove codex|claude [--mcp] [--project 目录]');
  }
  const project = options.length ? resolve(options[1]) : null;
  const result = await sync(action, agent, project, withMCP);
  console.log(JSON.stringify(result));
} catch (error) {
  console.error(error instanceof SyncError ? error.message : '同步失败，请检查目录权限和 KeyPort 托管状态');
  process.exitCode = 1;
}
