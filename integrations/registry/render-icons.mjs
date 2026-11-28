import { readFileSync, readdirSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { Resvg } from '@resvg/resvg-js';

const sources = fileURLToPath(new URL('./cc-switch/icons/', import.meta.url));
const output = process.argv[2];
for (const file of readdirSync(sources).filter((name) => /\.svg$/.test(name))) {
  const source = readFileSync(join(sources, file), 'utf8')
    .replace(/\b(width|height)="1em"/g, '$1="24"')
    .replace(/ style="[^"]+"/, '');
  const icon = new Resvg(source, { fitTo: { mode: 'width', value: 96 }, font: { loadSystemFonts: false } }).render();
  writeFileSync(join(output, file.replace(/\.svg$/, '.png')), icon.asPng());
}
