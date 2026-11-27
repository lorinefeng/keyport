import { createInterface } from 'node:readline';

// 工作程序仅描述业务操作。模型、区域和费用约束由本机网关固定。
const input = { prompt: '清晨，一只白色纸船缓慢漂过平静的水面，固定镜头。' };
const replies = createInterface({ input: process.stdin });
process.stdout.write(JSON.stringify({ operation: 'createVideo', input }) + '\n');
for await (const line of replies) {
  const receipt = JSON.parse(line);
  process.exitCode = receipt.state === 'submitted' && receipt.task ? 0 : 1;
  break;
}
