import { createHash, randomUUID } from 'node:crypto';
import { spawn, spawnSync } from 'node:child_process';
import { constants } from 'node:fs';
import {
  access, lstat, mkdir, mkdtemp, readFile, readdir, realpath, rename, rm, writeFile,
} from 'node:fs/promises';
import { homedir, tmpdir } from 'node:os';
import { delimiter, dirname, isAbsolute, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { applyEdits, findNodeAtLocation, getNodeValue, modify, parseTree } from 'jsonc-parser';
import { detectAgents, getSupportedAgents, installSkills, listSkills, removeSkills, version } from 'skills';

const resources = dirname(dirname(fileURLToPath(import.meta.url)));
const cli = resolve(resources, '..', 'MacOS', 'keyport-cli');
const configAdapter = join(dirname(cli), 'keyport-config');
const marker = '.keyport-owned';
const clients = {
  codex: { sdk: 'codex', command: 'codex', mcp: true },
  claude: { sdk: 'claude-code', command: 'claude', mcp: true },
  opencode: { sdk: 'opencode', command: 'opencode', bundle: 'OpenCode.app', mcp: true },
  deepseek: { command: 'dsh', bundle: 'DeepSeek Harness.app', project: '.dsh/skills', home: () => process.env.DSH_HOME || join(homedir(), '.dsh') },
  workbuddy: { bundle: 'WorkBuddy.app', project: '.workbuddy/skills', home: () => join(homedir(), '.workbuddy'), mcp: true },
};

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

async function detectClient(client, cwd) {
  if (client.bundle) {
    for (const folder of ['/Applications', join(homedir(), 'Applications')]) {
      if (await stat(join(folder, client.bundle, 'Contents', 'Info.plist'))) return true;
    }
  }
  if (client.command) {
    const paths = ['/opt/homebrew/bin', '/usr/local/bin', join(homedir(), '.local/bin'),
      ...(process.env.PATH ?? '').split(delimiter).filter(isAbsolute)];
    for (const path of paths) {
      const file = join(path, client.command);
      try {
        await access(file, constants.X_OK);
        if ((await stat(await realpath(file)))?.isFile()) return true;
      } catch { /* 继续检查其他安装路径。 */ }
    }
  }
  if (!client.sdk) return false;
  const result = await detectAgents({ cwd, config: { agents: { include: [client.sdk] }, telemetry: false } });
  return result.agents.includes(client.sdk);
}

function clientConfigs(name) {
  switch (name) {
    case 'codex': return [resolve(process.env.CODEX_HOME || join(homedir(), '.codex'), 'config.toml')];
    case 'claude': return [resolve(process.env.CLAUDE_CONFIG_DIR || homedir(), '.claude.json')];
    case 'workbuddy': return [resolve(clients.workbuddy.home(), 'mcp.json')];
    case 'opencode': {
      const folder = resolve(process.env.XDG_CONFIG_HOME || join(homedir(), '.config'), 'opencode');
      return ['config.json', 'opencode.json', 'opencode.jsonc'].map((file) => join(folder, file));
    }
    default: return [];
  }
}

async function readConfig(path) {
  const metadata = await stat(path);
  if (metadata && (!metadata.isFile() || metadata.size > 8 * 1024 * 1024)) {
    fail('客户端配置不是可安全写入的文件');
  }
  return { path, metadata, content: metadata ? await readFile(path, 'utf8') : '' };
}

function jsonMCPPlan(name, action, files) {
  const openCode = name === 'opencode';
  const fallback = openCode ? files[1] : files[0];
  const configs = files.map((file) => {
    const errors = [];
    const root = parseTree(file.content.trim() ? file.content : '{}', errors,
      { allowTrailingComma: openCode, disallowComments: !openCode });
    if (errors.length || root?.type !== 'object') fail('客户端 MCP 配置格式无法读取');
    return { file, root };
  });
  const v2 = openCode && configs.some(({ root }) => findNodeAtLocation(root, ['mcp', 'servers'])?.type === 'object'
    && !findNodeAtLocation(root, ['mcp', 'servers', 'type']));
  const section = openCode ? (v2 ? ['mcp', 'servers'] : ['mcp']) : ['mcpServers'];
  const entryPath = [...section, 'keyport'];
  for (const { root } of configs) {
    let parent = root;
    for (const key of entryPath) {
      if (!parent) break;
      if (parent.type !== 'object') fail('客户端 MCP 配置层级无法编辑');
      const properties = parent.children.filter((node) => node.children?.[0]?.value === key);
      if (properties.length > 1) fail('客户端 MCP 配置包含重复条目');
      parent = properties[0]?.children?.[1];
    }
  }
  const matches = configs.filter(({ root }) => findNodeAtLocation(root, entryPath));
  const file = matches[0]?.file ?? configs.findLast(({ file }) => file.metadata)?.file ?? fallback;
  const expected = openCode
    ? { type: 'local', command: [cli, 'mcp'], ...(v2 ? { codemode: false } : {}) }
    : { command: cli, args: ['mcp'] };
  let before = 'missing';
  if (matches.length) {
    const entry = getNodeValue(findNodeAtLocation(matches[0].root, entryPath));
    const allowed = new Set([...Object.keys(expected), 'type', 'enabled', 'disabled']);
    const owned = matches.length === 1 && entry && Object.keys(entry).every((key) => allowed.has(key))
      && (openCode || entry.type === undefined || entry.type === 'stdio')
      && Object.entries(expected).every(([key, value]) => JSON.stringify(entry[key]) === JSON.stringify(value));
    before = !owned ? 'conflict' : entry.enabled === false || entry.disabled === true ? 'disabled' : 'owned';
  }
  if (before === 'conflict' && action === 'install') fail('客户端已有同名 MCP，保留用户版本');
  const install = action === 'install' && before === 'missing';
  const remove = action === 'remove' && ['owned', 'disabled'].includes(before);
  if (!install && !remove) return { ...file, edit: { before } };
  const source = file.content.trim() ? file.content : '{}\n';
  const edits = modify(source, entryPath, install ? expected : undefined,
    { formattingOptions: { insertSpaces: true, tabSize: 2 } });
  return { ...file, edit: { before, replacement: applyEdits(source, edits) } };
}

async function readMCPPlan(name, action) {
  const files = await Promise.all(clientConfigs(name).map(readConfig));
  if (name === 'opencode' || name === 'workbuddy') return jsonMCPPlan(name, action, files);
  const { path, metadata, content } = files[0];
  const local = spawnSync(configAdapter, [], {
    input: JSON.stringify({ client: name, action, executable: cli, content }),
    encoding: 'utf8', timeout: 5000, maxBuffer: 16 * 1024 * 1024,
  });
  if (local.error || local.status !== 0) fail(local.stderr?.trim() || '无法验证现有 MCP 配置');
  return { path, metadata, content, edit: JSON.parse(local.stdout) };
}

async function mcpInfo(name) {
  if (!clients[name].mcp) return { mcp: 'manual' };
  try {
    const { path, edit } = await readMCPPlan(name, 'inspect');
    return { configPath: path, mcp: edit.before === 'owned' ? 'configured' : edit.before };
  } catch {
    return { configPath: clientConfigs(name).at(-1), mcp: 'unavailable' };
  }
}

async function mcpPlan(name, action, cwd) {
  const { path, metadata, content, edit } = await readMCPPlan(name, action);
  const scopedWrite = edit.replacement === undefined ? null : { file: path, before: content, metadata, after: edit.replacement };
  // Claude 的查询命令也会写配置；有文件时直接走局部编辑和只读核验。
  if (!['codex','claude'].includes(name) || metadata || !scopedWrite) return scopedWrite;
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
  if (!config.id) {
    const staged = join(scratch, 'keyport');
    await mkdir(staged);
    await writeFile(join(staged, 'SKILL.md'), bytes);
    await writeFile(join(staged, marker), hash(bytes) + '\n', { mode: 0o600, flag: 'wx' });
    return staged;
  }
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

async function changeSkill(config, parent, name, action, cwd, withMCP, managedOnly = false) {
  const target = join(parent, 'keyport');
  const lock = join(parent, '.keyport-syncing');
  await recoverSync(lock, target, name, cwd);
  let previous;
  try {
    previous = await ownedSkill(target);
  } catch (error) {
    if (managedOnly && error instanceof SyncError) return;
    throw error;
  }
  // 探索构建或另一份应用正在运行时，不接管原安装路径同步的 Skill。
  if (managedOnly && !previous?.includes(Buffer.from('"' + cli + '"'))) return;
  const mcp = withMCP ? await mcpPlan(name, action, cwd) : null;
  const template = action === 'install' ? await expectedSkill() : previous;
  if (managedOnly && previous.equals(template)) return;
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
    return { agent: name, action, installed: action === 'install', target, sdk: version, ...await mcpInfo(name) };
  } catch (error) {
    if (await stat(journal)) await recoverSync(lock, target, name, cwd);
    throw error;
  } finally {
    await rm(preparation, { recursive: true, force: true });
  }
}

async function integrationStatus(client, name, cwd, target) {
  let skill = 'missing';
  try {
    const current = await ownedSkill(target);
    if (current) skill = current.equals(await expectedSkill()) ? 'synced' : 'outdated';
  } catch {
    skill = 'conflict';
  }
  return { agent: name, detected: await detectClient(client, cwd), installed: skill === 'synced' || skill === 'outdated',
    skill, target, sdk: version, ...await mcpInfo(name) };
}

async function sync(action, name, project, withMCP) {
  const client = clients[name];
  const config = client.sdk ? getSupportedAgents().find((agent) => agent.id === client.sdk)
    : { projectSkillsDir: client.project, globalSkillsDir: join(client.home(), 'skills') };
  if (!config) fail('不支持此 Agent');
  withMCP = Boolean(withMCP && client.mcp);
  const cwd = project ?? homedir();
  const base = project ? join(project, config.projectSkillsDir) : config.globalSkillsDir;
  if (!base || !isAbsolute(base)) fail('无法解析 Agent 的 Skill 目录');
  if (action === 'detect' || action === 'refresh') {
    if (action === 'refresh' && (await stat(base))) {
      const parent = await realpath(base);
      // 保持用户对 MCP 的选择。已有托管配置从同一个路径启动新版 CLI，
      // 所以原位升级只需要验证入口，避免中断 Agent 或重写客户端配置。
      await withSyncLock(parent, () => changeSkill(config, parent, name, 'install', cwd, false, true));
    }
    return integrationStatus(client, name, cwd, join(base, 'keyport'));
  }
  if (action === 'install' && !project && !await detectClient(client, cwd)) fail('尚未检测到此 Agent');
  if (action === 'install') await mkdir(base, { recursive: true, mode: 0o700 });
  if (!(await stat(base))) {
    if (withMCP) await applyMCP(name, action, cwd, await mcpPlan(name, action, cwd));
    return { agent: name, action, sdk: version, installed: false, ...await mcpInfo(name) };
  }
  const parent = await realpath(base);
  return withSyncLock(parent, () => changeSkill(config, parent, name, action, cwd, withMCP));
}

try {
  const [, , action, agent, ...args] = process.argv;
  const withMCP = args.includes('--mcp');
  const options = args.filter((arg) => arg !== '--mcp');
  if (!['detect','refresh','install','remove'].includes(action)
    || !Object.hasOwn(clients, agent) || (options.length && (options.length !== 2 || options[0] !== '--project'))) {
    fail('用法：sync.mjs detect|refresh|install|remove codex|claude|opencode|deepseek|workbuddy [--mcp] [--project 目录]');
  }
  const project = options.length ? resolve(options[1]) : null;
  const result = await sync(action, agent, project, withMCP);
  console.log(JSON.stringify(result));
} catch (error) {
  console.error(error instanceof SyncError ? error.message : '同步失败，请检查目录权限和 KeyPort 托管状态');
  process.exitCode = 1;
}
