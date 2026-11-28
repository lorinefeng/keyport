import { execFile } from 'node:child_process';
import { homedir } from 'node:os';
import { join } from 'node:path';
import { promisify } from 'node:util';

const [uri, model, prompt] = process.argv.slice(2);
if (!uri || !model || !prompt) {
  console.error('用法：node query-model.mjs <资源 URI> <模型 ID> <消息>');
  process.exit(2);
}

const cli = process.env.KEYPORT_CLI ?? join(homedir(), 'Applications/KeyPort.app/Contents/MacOS/keyport-cli');
const keyport = promisify(execFile);
try {
  const description = await keyport(cli, ['describe', uri]);
  const resource = JSON.parse(description.stdout);
  if (!resource.operations.some((operation) => operation.name === 'chat')) {
    throw new Error('所选资源没有 chat 操作');
  }
  const result = await keyport(cli, ['invoke', uri, 'chat', JSON.stringify({ model, prompt })]);
  const reply = JSON.parse(result.stdout);
  if (reply.state === 'awaiting_approval') {
    console.log(JSON.stringify({ state: reply.state, ticket: reply.ticket }));
    process.exitCode = 3;
  } else {
    console.log(JSON.stringify({ text: reply.text }));
  }
} catch (error) {
  console.error(error.stderr?.trim() || error.message);
  process.exitCode = 1;
}
