const from = (client, entry, field, expected) => ({ client, entry, field, expected });
const anchor = (client, entry) => ({ client, entry });
const pick = (id, label, protocol, options, references) => ({ id, label, protocol, ...options, references });
const read = (name, prefix = '') => ({ kind: 'header', name, prefix });
const bearer = read('Authorization', 'Bearer ');
const docs = {
  openai: 'https://platform.openai.com/docs/api-reference/chat',
  anthropic: 'https://platform.claude.com/docs/en/api/models/list',
  gemini: 'https://ai.google.dev/api/models',
  deepseek: 'https://api-docs.deepseek.com/api/list-models/',
  kimi: 'https://platform.kimi.com/docs/api/chat',
  kimiGlobal: 'https://platform.kimi.ai/docs/api/chat',
  qwen: 'https://help.aliyun.com/en/model-studio/base-url',
  zhipu: 'https://docs.bigmodel.cn/cn/coding-plan/tool/codex',
  zai: 'https://docs.z.ai/devpack/tool/codex',
  minimax: 'https://platform.minimax.cn/docs/api-reference/text-openai',
  minimaxGlobal: 'https://platform.minimax.io/docs/api-reference/text-openai',
};
const chat = (documentation, models = true, extra = {}) => ({ documentation, models, auth: bearer, ...extra });
const vendor = (id, name, endpoints) => ({ id, name, icon: id + '.svg', category: '语言模型', endpoints });
const simple = (id, name, category, baseURL, documentation, protocol, auth, icon, extra = {}) =>
  ({ id, name, icon, category, endpoints: [pick('default', '默认', protocol,
    { baseURL, documentation, auth, ...extra }, [])] });

export const sources = [
  vendor('openai', 'OpenAI', [pick('global', '全球', 'openai-chat', chat(docs.openai, true, { tokenField: 'max_completion_tokens' }), [
    from('codex', 'OpenAI API', 'configArgument', 'https://api.openai.com/v1'),
    from('claudeDesktop', 'OpenAI API', 'baseUrl', 'https://api.openai.com'),
  ])]),
  vendor('anthropic', 'Anthropic', [pick('global', '全球', 'anthropic', {
    baseURL: 'https://api.anthropic.com/v1', documentation: docs.anthropic, models: true,
    auth: read('x-api-key'), headers: { 'anthropic-version': '2023-06-01' },
  }, [anchor('claude', 'Claude Official'), anchor('claudeDesktop', 'Claude Desktop Official')])]),
  vendor('gemini', 'Google Gemini', [pick('global', '全球', 'gemini', {
    append: '/v1beta', documentation: docs.gemini, models: true, auth: read('x-goog-api-key'),
  }, [
    from('claude', 'Gemini Native', 'environmentBaseURL', 'https://generativelanguage.googleapis.com'),
    anchor('gemini', 'Google Official'),
  ])]),
  vendor('deepseek', 'DeepSeek', [pick('global', '默认', 'openai-chat', chat(docs.deepseek), [
    from('codex', 'DeepSeek', 'configArgument', 'https://api.deepseek.com'),
    from('claude', 'DeepSeek', 'modelsUrl', 'https://api.deepseek.com/models'),
  ])]),
  vendor('kimi', 'Kimi', [
    pick('cn', '中国大陆', 'openai-chat', chat(docs.kimi), [
      from('codex', 'Kimi', 'configArgument', 'https://api.moonshot.cn/v1'),
      from('claudeDesktop', 'Kimi', 'baseUrl', 'https://api.moonshot.cn/anthropic'),
    ]),
    pick('global', '国际站', 'openai-chat', chat(docs.kimiGlobal), [
      from('codex', 'Kimi Global', 'configArgument', 'https://api.moonshot.ai/v1'),
    ]),
  ]),
  vendor('qwen', '阿里云百炼', [
    pick('cn', '中国大陆 · 北京', 'openai-chat', chat(docs.qwen, false), [
      from('codex', '千问AI平台', 'endpointCandidates', 'https://dashscope.aliyuncs.com/compatible-mode/v1'),
    ]),
    pick('global', '国际站 · 新加坡', 'openai-chat', chat(docs.qwen, false), [
      from('codex', 'QwenCloud', 'endpointCandidates', 'https://dashscope-intl.aliyuncs.com/compatible-mode/v1'),
    ]),
  ]),
  vendor('zhipu', '智谱 GLM', [
    pick('cn', '中国大陆', 'openai-responses', chat(docs.zhipu, false), [
      from('codex', 'Zhipu GLM', 'configArgument', 'https://open.bigmodel.cn/api/v1'),
    ]),
    pick('global', '国际站 · Z.ai', 'openai-responses', chat(docs.zai, false), [
      from('codex', 'Zhipu GLM en', 'configArgument', 'https://api.z.ai/api/v1'),
    ]),
  ]),
  vendor('minimax', 'MiniMax', [
    pick('cn', '中国大陆', 'openai-chat', chat(docs.minimax, false), [
      from('codex', 'MiniMax', 'configArgument', 'https://api.minimax.cn/v1'),
    ]),
    pick('global', '国际站', 'openai-chat', chat(docs.minimaxGlobal, false), [
      from('codex', 'MiniMax en', 'configArgument', 'https://api.minimax.io/v1'),
    ]),
  ]),
  simple('quickchart', 'QuickChart', '图像', 'https://quickchart.io', 'https://quickchart.io/documentation/qr-codes/',
    'quickchart', { kind: 'none' }, null),
  { id: 'vidu', name: 'Vidu', icon: null, category: '视频', endpoints: [
    pick('global', '国际站', 'vidu', { baseURL: 'https://api.vidu.com', documentation: 'https://platform.vidu.com/docs/text-to-video', auth: read('Authorization', 'Token ') }, []),
    pick('cn', '中国大陆', 'vidu', { baseURL: 'https://api.vidu.cn', documentation: 'https://platform.vidu.cn/docs/api-reference/video-models/vidu-q1/text-to-video', auth: read('Authorization', 'Token ') }, []),
  ] },
  simple('nlr', '替代燃料站数据', '搜索与公开数据', 'https://developer.nlr.gov', 'https://developer.nlr.gov/docs/transportation/alt-fuel-stations-v1/get/',
    'json-read', read('X-Api-Key'), null, { fixedPath: '/api/alt-fuel-stations/v1/17' }),
  simple('github', 'GitHub', 'SaaS', 'https://api.github.com', 'https://docs.github.com/en/rest/users/users#get-the-authenticated-user',
    'json-read', bearer, 'github.svg', { fixedPath: '/user' }),
];
