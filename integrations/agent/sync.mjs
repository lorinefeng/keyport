import { createHash } from 'node:crypto';
import { spawnSync } from 'node:child_process';
import {
  lstat, mkdir, mkdtemp, readFile, readdir, realpath, rename, rm, rmdir, writeFile,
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

async function mcpPlan(name, action, cwd) {
  const claude = name === 'claude';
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
  const edit = JSON.parse(local.stdout);
  const result = runClient(name, ['mcp', 'get', 'keyport', ...(claude ? [] : ['--json'])], cwd);
  if (result.error?.code === 'ENOENT') {
    return edit.replacement === undefined ? null : { file: path, before: content, metadata, after: edit.replacement };
  }
  if (result.status === 0) {
    const owned = claude
      ? (() => {
          const lines = result.stdout.split('\n').map((line) => line.trim());
          return lines.some((line) => line.includes('User config'))
            && lines.includes('Command: ' + cli) && lines.includes('Args: mcp');
        })()
      : (() => {
          try {
            const { transport } = JSON.parse(result.stdout);
            return transport?.type === 'stdio' && transport.command === cli
              && JSON.stringify(transport.args) === '["mcp"]'
              && Object.keys(transport.env ?? {}).length === 0;
          } catch { return false; }
        })();
    if (!owned) fail('客户端已有同名 MCP 配置，保留用户版本');
    return action === 'remove' ? { argv: ['mcp', 'remove', 'keyport', ...(claude ? ['--scope', 'user'] : [])] } : null;
  }
  const message = (result.stdout + result.stderr).toLowerCase();
  if (!message.includes('keyport') || !/no mcp server|not found/.test(message)) {
    fail('无法核对客户端的 MCP 配置');
  }
  if (edit.before === 'owned') fail('客户端与本地配置的 MCP 状态不一致');
  if (action === 'remove') return null;
  return { argv: ['mcp', 'add', ...(claude ? ['--scope', 'user'] : []), 'keyport', '--', cli, 'mcp'] };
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
    let installed = false;
    try { installed = (await ownedSkill(target)) !== null; } catch { /* 非本应用托管 */ }
    return { agent: name, detected, installed, target, sdk: version };
  }
  if (action === 'install' && !project && !detected) fail('尚未检测到此 Agent');
  if (action === 'install') await mkdir(base, { recursive: true, mode: 0o700 });
  if (!(await stat(base))) {
    if (withMCP) await applyMCP(name, action, cwd, await mcpPlan(name, action, cwd));
    return { agent: name, action, sdk: version };
  }
  const parent = await realpath(base);
  const target = join(parent, 'keyport');
  const lock = join(parent, '.keyport-syncing');
  try {
    await mkdir(lock, { mode: 0o700 });
  } catch (error) {
    if (error.code === 'EEXIST') fail('此目录有未结束的 KeyPort 同步');
    throw error;
  }
  let scratch;
  let backup;
  let replacement;
  let installed = false;
  try {
    const previous = await ownedSkill(target);
    const mcp = withMCP ? await mcpPlan(name, action, cwd) : null;
    if (action === 'install' || previous) {
      scratch = await mkdtemp(join(tmpdir(), 'keyport-skill-stage-'));
      const template = action === 'install'
        ? Buffer.from((await readFile(join(resources, 'SKILL.md'), 'utf8')).replaceAll('__KEYPORT_CLI__', cli))
        : previous;
      const staged = await stageSkill(scratch, config, action, template);
      if (action === 'install') {
        replacement = join(lock, 'replacement');
        await mkdir(replacement);
        for (const file of [marker, 'SKILL.md']) {
          await writeFile(join(replacement, file), await readFile(join(staged, file)), { mode: 0o600, flag: 'wx' });
        }
      }
      const current = await ownedSkill(target);
      if ((previous === null && current !== null) || (previous && !previous.equals(current ?? Buffer.alloc(0)))) {
        fail('Skill 在同步过程中发生了变更');
      }
      if (current) {
        backup = join(lock, 'backup');
        await rename(target, backup);
      }
      if (replacement) {
        await rename(replacement, target);
        installed = true;
        if (!(await ownedSkill(target))?.equals(template)) fail('写入后的 Skill 与安装产物不同');
      }
      if (action === 'remove' && await stat(target)) fail('卸载后仍存在受管 Skill');
    }
    if (withMCP) await applyMCP(name, action, cwd, mcp);
    if (backup) {
      await rm(backup, { recursive: true });
      backup = undefined;
    }
    return { agent: name, action, installed, target, sdk: version };
  } catch (error) {
    if (installed && await ownedSkill(target)) await rename(target, replacement);
    if (backup) {
      await rename(backup, target);
      backup = undefined;
    }
    throw error;
  } finally {
    // 回滚失败时保留备份，下一次同步会报告冲突。
    if (scratch) await rm(scratch, { recursive: true, force: true });
    if (!backup) {
      if (replacement) await rm(replacement, { recursive: true, force: true });
      await rmdir(lock);
    }
  }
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
