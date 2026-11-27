import { createInterface } from 'node:readline';
const replies = createInterface({ input: process.stdin });
process.stdout.write(JSON.stringify({ operation: 'getVideo', input: {} }) + '\n');
for await (const line of replies) {
  const task = JSON.parse(line);
  process.exitCode = task.state === 'failed' ? 1 : 0;
  break;
}
