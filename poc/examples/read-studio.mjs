// 单文件固定程序。请求走父进程专用管道，结果只从标准输入返回。
import { createInterface } from 'node:readline';
const replies = createInterface({ input: process.stdin });
process.stdout.write(JSON.stringify({ operation: 'inspect', input: {} }) + '\n');
for await (const line of replies) {
  const result = JSON.parse(line);
  process.exitCode = result.studio === '青禾' ? 0 : 1;
  break;
}
