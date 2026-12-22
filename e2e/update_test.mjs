// Checks that a browser holding an old copy of the page moves to a new build.
// Usage: node e2e/update_test.mjs [chromium|webkit]. Needs a stamped build/web.
import { createServer } from 'node:http';
import { readFile } from 'node:fs/promises';
import { extname } from 'node:path';
import assert from 'node:assert/strict';
import * as playwright from 'playwright';

const engine = process.argv[2] ?? 'chromium';
const types = { '.html': 'text/html', '.js': 'text/javascript', '.json': 'application/json', '.wasm': 'application/wasm', '.txt': 'text/plain' };
const real = (await readFile('build/web/build.txt', 'utf8')).trim();
let live = real;
const server = createServer(async (request, response) => {
  let path = decodeURIComponent(request.url.split('?')[0]).replace('/Image-Tiles/', '') || 'index.html';
  // The "next" build is the same files under another name. Its predecessor is
  // gone, as it is after a real update.
  if (path.startsWith('build-') && !path.startsWith(`build-${live}/`)) return response.writeHead(404).end();
  path = path.replace(`build-${live}/`, `build-${real}/`);
  try {
    let body = await readFile(`build/web/${path}`);
    if (path === 'index.html' || path === 'build.txt') body = body.toString().replaceAll(real, live);
    // GitHub Pages lets browsers keep everything for ten minutes.
    response.writeHead(200, { 'content-type': types[extname(path)] ?? 'application/octet-stream', 'cache-control': 'max-age=600' }).end(body);
  } catch {
    response.writeHead(404).end();
  }
}).listen(0);
const url = `http://localhost:${server.address().port}/Image-Tiles/`;

const browser = await playwright[engine].launch(engine === 'chromium' ? { channel: process.env.CHANNEL } : {});
const context = await browser.newContext();
async function open() {
  const page = await context.newPage();
  const loaded = [];
  page.on('request', (r) => { const m = r.url().match(/build-(\w+)\/main\.dart\.js/); if (m) loaded.push(m[1]); });
  await page.goto(url);
  await page.waitForFunction(() => !document.getElementById('loading'), null, { timeout: 60000 });
  await page.close();
  return loaded;
}
assert.deepEqual(await open(), [real]);
live = 'next';
assert.deepEqual(await open(), ['next'], 'an old copy did not update itself');
console.log(`${engine}: an old copy updates itself`);
await browser.close();
server.close();
