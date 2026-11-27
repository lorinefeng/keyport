import http from 'node:http';
import { chmodSync } from 'node:fs';
import { createInterface } from 'node:readline';

const control = createInterface({ input: process.stdin });
control.once('line', secret => {
  const server = http.createServer((req, res) => {
    if (req.method !== 'GET' || req.url !== '/studio' || req.headers.authorization !== 'Bearer ' + secret) {
      res.writeHead(403).end();
      return;
    }
    res.setHeader('Content-Type', 'application/json');
    res.end(JSON.stringify({ studio: '青禾', frames: 24, receipt: crypto.randomUUID() }));
  });
  server.listen(process.argv[2], () => chmodSync(process.argv[2], 0o600));
  control.on('close', () => server.close(() => process.exit(0)));
});
