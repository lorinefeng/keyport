import { installSkills, removeSkills } from '../../.build/skills-ref/node_modules/skills/dist/index.mjs';
import { mkdtemp, readFile, rm, mkdir, writeFile, access } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import assert from 'node:assert/strict';

const root = await mkdtemp(join(tmpdir(), 'keyport-skills-api-'));
try {
  const cwd = join(root, 'project');
  const source = join(root, 'source', 'keyport');
  await mkdir(cwd);
  await mkdir(source, { recursive: true });
  // 显式选中两个本地客户端，禁止遥测；来源为本地目录。
  const options = { cwd, agents: ['codex', 'claude-code'], telemetry: false, lockfile: true, mode: process.argv[2] || 'symlink' };
  const base = '---\nname: keyport\ndescription: KeyPort 兼容性验证\n---\n';
  for (const content of ['第一版','第二版']) {
    await writeFile(join(source,'SKILL.md'),base + content);
    const result = await installSkills(source,options);
    assert.equal(result.failed.length,0);
    for (const path of ['.agents/skills/keyport/SKILL.md','.claude/skills/keyport/SKILL.md']) {
      assert.equal(await readFile(join(cwd,path),'utf8'),base + content);
    }
  }
  const removed = await removeSkills(['keyport'], options);
  assert.equal(removed.failed.length,0);
  const retained = [];
  for (const path of ['.agents/skills/keyport/SKILL.md','.claude/skills/keyport/SKILL.md']) {
    if (await access(join(cwd,path)).then(()=>true,()=>false)) retained.push(path);
  }
  console.log(JSON.stringify({ mode: options.mode, installedAndUpdated: true, removeAPI: removed, retained },null,2));
} finally {
  await rm(root,{recursive:true,force:true});
}
