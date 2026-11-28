import { createHash } from 'node:crypto';
import { existsSync, readFileSync, readdirSync, writeFileSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import ts from 'typescript';
import { sources } from './sources.mjs';

const here = dirname(fileURLToPath(import.meta.url));
const project = resolve(here, '../..');
const vendor = join(here, 'cc-switch');
const lock = JSON.parse(readFileSync(join(project, 'upstreams.lock.json'), 'utf8')).sources['cc-switch'];
const check = process.argv.includes('--check');
const pinned = {
  claude: ['claudeProviderPresets.ts', 'providerPresets'],
  codex: ['codexProviderPresets.ts', 'codexProviderPresets'],
  gemini: ['geminiProviderPresets.ts', 'geminiProviderPresets'],
  claudeDesktop: ['claudeDesktopProviderPresets.ts', 'claudeDesktopProviderPresets'],
};

function lockedFile(remote, local) {
  const content = readFileSync(join(vendor, local));
  const digest = createHash('sha256').update(content).digest('hex');
  if (lock.files[remote] !== digest) throw new Error('上游来源锁不匹配 ' + remote);
  return content;
}

function property(node, name) {
  if (!node || !ts.isObjectLiteralExpression(node)) return undefined;
  const entry = node.properties.find((p) => ts.isPropertyAssignment(p)
    && (ts.isIdentifier(p.name) || ts.isStringLiteral(p.name)) && p.name.text === name);
  return entry?.initializer;
}

function literal(node) {
  return node && (ts.isStringLiteral(node) || ts.isNoSubstitutionTemplateLiteral(node)) ? node.text : undefined;
}

const catalogs = Object.fromEntries(Object.entries(pinned).map(([client, [filename, symbol]]) => {
  const tree = ts.createSourceFile(filename, lockedFile('src/config/' + filename, filename).toString(),
    ts.ScriptTarget.Latest, true, ts.ScriptKind.TS);
  const matching = tree.statements.filter(ts.isVariableStatement)
    .flatMap((n) => n.declarationList.declarations)
    .find((n) => ts.isIdentifier(n.name) && n.name.text === symbol);
  if (!matching?.initializer || !ts.isArrayLiteralExpression(matching.initializer)) throw new Error('预设导出结构变化 ' + filename);
  return [client, { tree, filename, entries: matching.initializer.elements }];
}));

function valueOf(node, field) {
  if (field === 'environmentBaseURL') {
    return literal(property(property(property(node, 'settingsConfig'), 'env'), 'ANTHROPIC_BASE_URL'));
  }
  if (field === 'configArgument') {
    const value = property(node, 'config');
    return value && ts.isCallExpression(value) && ts.isIdentifier(value.expression)
      && value.expression.text === 'generateThirdPartyConfig' ? literal(value.arguments[1]) : undefined;
  }
  const value = property(node, field);
  if (field === 'endpointCandidates') {
    return value && ts.isArrayLiteralExpression(value) ? value.elements.map(literal).filter(Boolean) : [];
  }
  return literal(value);
}

function evidence(reference) {
  const source = catalogs[reference.client];
  const nodes = source.entries.filter((node) => literal(property(node, 'name')) === reference.entry);
  if (nodes.length !== 1) throw new Error('预设条目需人工确认 ' + reference.client + '/' + reference.entry);
  const node = nodes[0];
  let selected;
  if (reference.field) {
    const found = valueOf(node, reference.field);
    selected = Array.isArray(found) ? found.find((value) => value === reference.expected) : found;
    if (reference.expected !== selected) throw new Error('上游字段变化 ' + reference.entry + '/' + reference.field);
  }
  return {
    commit: lock.commit, file: 'src/config/' + source.filename,
    line: source.tree.getLineAndCharacterOfPosition(node.getStart()).line + 1, entry: reference.entry,
    ...(selected ? { field: reference.field, value: selected } : {}),
  };
}

function endpointURL(text) {
  const url = new URL(text);
  if (url.protocol !== 'https:' || url.username || url.password || url.search || url.hash) {
    throw new Error('内置端点须是无参数的 HTTPS 地址');
  }
  return url.origin + url.pathname.replace(/\/$/, '');
}

function endpoint(spec) {
  const { references, append, ...fields } = spec;
  const provenance = references.map(evidence);
  const primary = fields.baseURL ?? provenance.find((r) => r.value)?.value;
  if (!primary) throw new Error('端点缺少来源 ' + fields.id);
  return {
    ...fields,
    baseURL: endpointURL(primary + (append ?? '')),
    originKind: fields.baseURL ? 'official-documentation' : append ? 'cc-switch-with-version' : 'cc-switch',
    provenance,
  };
}

const templateFolder = join(here, 'templates');
const templates = readdirSync(templateFolder).filter((name) => name.endsWith('.json')).sort().map((file) => {
  const template = JSON.parse(readFileSync(join(templateFolder, file), 'utf8'));
  const { version, id, name, category, baseURL, documentation, path, auth, icon = null } = template;
  const only = (obj, fields) => Object.keys(obj).every((key) => fields.includes(key));
  if (version !== 1 || file !== id + '.json' || !/^[a-z][a-z0-9-]{0,47}$/.test(id)
    || typeof name !== 'string' || !name || typeof category !== 'string' || !category
    || !only(template, ['$schema','version','id','name','category','baseURL','documentation','path','auth','icon'])
    || typeof path !== 'string' || !/^\/[A-Za-z0-9._~:/-]*$/.test(path) || path.includes('//') || path.split('/').some((p) => p === '.' || p === '..')
    || !auth || !['header','query'].includes(auth.kind) || !/^[A-Za-z][A-Za-z0-9_-]{0,63}$/.test(auth.name)
    || !only(auth,['kind','name','prefix']) || !['', 'Bearer ', 'Token '].includes(auth.prefix ?? '')
    || (auth.kind === 'header' && !/^(authorization|x-[a-z0-9-]*(key|token))$/i.test(auth.name))
    || (auth.kind === 'query' && auth.prefix) || (icon !== null && !/^[a-z][a-z0-9-]*\.svg$/.test(icon))) {
    throw new Error('声明式模板不符合目录规则 ' + file);
  }
  const docs = new URL(documentation);
  if (docs.protocol !== 'https:' || docs.username || docs.password || docs.search) throw new Error('文档 URL 无效 ' + file);
  if (new URL(baseURL).port) throw new Error('声明式模板只支持默认 HTTPS 端口 ' + file);
  return { id, name, icon, category, endpoints: [{ id: 'default', label: '默认', protocol: 'json-read',
    baseURL, documentation, auth, fixedPath: path, references: [] }] };
});

const providers = [...sources, ...templates].map(({ endpoints, icon, ...provider }) => {
  if (icon) {
    const svg = lockedFile('src/icons/extracted/' + icon, 'icons/' + icon).toString();
    if (!svg.startsWith('<svg') || /<!|<script|<foreignObject|\son[a-z]+\s*=|\b(?:href|xlink:href)\s*=|url\((?!#)/i.test(svg)) {
      throw new Error('图标不符合内置 SVG 约定 ' + icon);
    }
  }
  return { ...provider, icon, endpoints: endpoints.map(endpoint) };
});

if (new Set(providers.map((provider) => provider.id)).size !== providers.length) throw new Error('厂商标识重复');
const output = join(here, 'catalog.generated.json');
const content = JSON.stringify({ version: 2, providers }, null, 2) + '\n';
if (check) {
  if (!existsSync(output) || readFileSync(output, 'utf8') !== content) throw new Error('应用目录与来源不一致，请重新生成');
} else {
  writeFileSync(output, content);
}
console.log('Provider Registry 已核验，' + providers.length + ' 家服务，' + providers.flatMap((p) => p.endpoints).length + ' 个端点');
