// Drives the built website in a real browser engine: open, stretch, save, and
// compare every pixel in the PDF with the file that was opened.
//
//   flutter build web --release --base-href /Image-Tiles/
//   node e2e/web_test.mjs [chromium|webkit] [screenshot folder]
import { createServer } from 'node:http';
import { readFile, mkdir } from 'node:fs/promises';
import { extname, join } from 'node:path';
import { deflateSync, inflateSync, crc32 } from 'node:zlib';
import assert from 'node:assert/strict';
import * as playwright from 'playwright';

const engine = process.argv[2] ?? 'webkit';
const shots = process.argv[3] ?? 'shots';
await mkdir(shots, { recursive: true });

const types = { '.html': 'text/html', '.js': 'text/javascript', '.mjs': 'text/javascript', '.wasm': 'application/wasm', '.json': 'application/json', '.png': 'image/png' };
const server = createServer(async (req, res) => {
  let path = new URL(req.url, 'http://x').pathname.replace('/Image-Tiles/', '/');
  if (path === '/') path = '/index.html';
  try {
    const body = await readFile(join('build/web', path));
    res.writeHead(200, { 'content-type': types[extname(path)] ?? 'application/octet-stream' }).end(body);
  } catch {
    res.writeHead(404).end();
  }
}).listen(0);
const url = `http://localhost:${server.address().port}/Image-Tiles/`;

// A large transparent drawing, with a different filter on every PNG row.
const W = 2480, H = 3508;
function makePng() {
  const stride = W * 4;
  const raw = Buffer.alloc(stride * H);
  for (let y = 0; y < H; y++) {
    for (let x = 0; x < W; x++) {
      const r = Math.hypot((x - W / 2) * 1.35, y - H / 2);
      const line = Math.sin(r / 28 + Math.atan2(y - H / 2, x - W / 2) * 3) > 0.72 && r < 1650;
      const i = y * stride + x * 4;
      raw[i] = 20 + (x >> 6); raw[i + 1] = 20; raw[i + 2] = 30 + (y >> 6);
      raw[i + 3] = line ? 200 + ((x + y) % 56) : 0;
    }
  }
  const out = Buffer.alloc((stride + 1) * H);
  for (let y = 0; y < H; y++) {
    const f = y % 3;
    out[y * (stride + 1)] = f;
    for (let i = 0; i < stride; i++) {
      const at = y * stride + i;
      const before = f === 1 ? (i >= 4 ? raw[at - 4] : 0) : f === 2 ? (y ? raw[at - stride] : 0) : 0;
      out[y * (stride + 1) + 1 + i] = raw[at] - before;
    }
  }
  const chunk = (name, data) => {
    const body = Buffer.concat([Buffer.from(name), data]);
    const head = Buffer.alloc(4), tail = Buffer.alloc(4);
    head.writeUInt32BE(data.length);
    tail.writeUInt32BE(crc32(body));
    return Buffer.concat([head, body, tail]);
  };
  const ihdr = Buffer.alloc(13);
  ihdr.writeUInt32BE(W, 0); ihdr.writeUInt32BE(H, 4); ihdr[8] = 8; ihdr[9] = 6;
  const png = Buffer.concat([Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]), chunk('IHDR', ihdr), chunk('IDAT', deflateSync(out, { level: 1 })), chunk('IEND', Buffer.alloc(0))]);
  return { raw, png };
}

function pdfImages(pdf) {
  const text = pdf.toString('latin1');
  return [...text.matchAll(/<<(\/Type \/XObject \/Subtype \/Image .*?) \/Length (\d+)>>\nstream\n/g)]
    .map((m) => ({ dict: m[1], data: pdf.subarray(m.index + m[0].length, m.index + m[0].length + Number(m[2])) }));
}

function unfilter(data, channels) {
  const stride = W * channels;
  const out = Buffer.alloc(stride * H);
  for (let y = 0; y < H; y++) {
    const f = data[y * (stride + 1)];
    for (let i = 0; i < stride; i++) {
      const at = y * stride + i;
      const before = f === 1 ? (i >= channels ? out[at - channels] : 0) : f === 2 ? (y ? out[at - stride] : 0) : 0;
      out[at] = data[y * (stride + 1) + 1 + i] + before;
    }
  }
  return out;
}

const browser = await playwright[engine].launch(engine === 'chromium' ? { channel: process.env.CHANNEL } : {});
const size = { width: 820, height: 1180 };
const context = await browser.newContext({ viewport: size, deviceScaleFactor: 2, hasTouch: true, acceptDownloads: true });
const page = await context.newPage();
const problems = [], outside = [];
page.on('pageerror', (e) => problems.push(String(e)));
page.on('console', (m) => m.type() === 'error' && problems.push(m.text()));
page.on('request', (r) => { if (/^https?:/.test(r.url()) && !r.url().startsWith(url)) outside.push(r.url()); });
const shot = (name) => page.screenshot({ path: `${shots}/${engine}-${name}.png` });

async function openImage(name, buffer) {
  const chooser = page.waitForEvent('filechooser');
  // The open image button, at the bottom right of the controls.
  await page.mouse.click(size.width / 2 + 310 - 44, size.height - 72);
  await (await chooser).setFiles({ name, mimeType: 'application/octet-stream', buffer });
  await page.waitForTimeout(3500);
}

async function save() {
  await page.mouse.click(size.width - 50, 34);
  await page.waitForTimeout(6000);
  await shot('4-export');
  const download = page.waitForEvent('download');
  await page.mouse.click(size.width / 2 - 100, size.height - 45);
  const file = await download;
  return { name: file.suggestedFilename(), pdf: await readFile(await file.path()) };
}

/** Two synthetic fingers, because no browser driver offers a pinch for Safari. */
const pinch = (from, to) => page.evaluate(async ({ from, to, cx, cy }) => {
  const at = (x, y) => {
    let el = document.elementFromPoint(x, y);
    while (el?.shadowRoot?.elementFromPoint(x, y) && el.shadowRoot.elementFromPoint(x, y) !== el) el = el.shadowRoot.elementFromPoint(x, y);
    return el;
  };
  const target = at(cx, cy);
  const send = (type, id, s, r) => target.dispatchEvent(new PointerEvent(type, {
    pointerId: id, pointerType: 'touch', isPrimary: id === 11, bubbles: true, composed: true, cancelable: true,
    clientX: cx + s * r, clientY: cy - s * r, button: type === 'pointermove' ? -1 : 0, buttons: type === 'pointerup' ? 0 : 1,
  }));
  const frame = () => new Promise(requestAnimationFrame);
  send('pointerdown', 11, 1, from); send('pointerdown', 12, -1, from);
  for (let i = 1; i <= 30; i++) {
    const r = from + (to - from) * i / 30;
    send('pointermove', 11, 1, r); send('pointermove', 12, -1, r);
    await frame();
  }
  send('pointerup', 11, 1, to); send('pointerup', 12, -1, to);
}, { from, to, cx: size.width / 2, cy: 520 });

try {
  await page.goto(url);
  await page.waitForFunction(() => !document.getElementById('loading'), null, { timeout: 60000 });
  await page.waitForTimeout(1000);
  await shot('0-empty');

  const { raw, png } = makePng();
  await openImage('back piece.png', png);
  await shot('1-tutorial');
  // "Got it" sits at the bottom of the centred tutorial.
  await page.mouse.click(size.width / 2, size.height / 2 + 360 - 24 - 25);
  await page.waitForTimeout(800);
  await shot('2-one-sheet');
  await pinch(50, 140);
  await page.waitForTimeout(1500);
  await shot('3-stretched');

  const first = await save();
  const pages = first.pdf.toString('latin1').split('/Type /Page ').length - 1;
  assert.ok(pages >= 4, `expected at least 4 sheets, got ${pages}`);
  assert.match(first.name, /^back piece - \d+x\d+ A4\.pdf$/);
  const [alphaImage, colorImage] = pdfImages(first.pdf);
  assert.match(colorImage.dict, /\/SMask/);
  const alpha = unfilter(inflateSync(alphaImage.data), 1);
  const color = unfilter(inflateSync(colorImage.data), 3);
  let wrong = 0;
  for (let i = 0; i < W * H; i++) {
    if (raw[i * 4] !== color[i * 3] || raw[i * 4 + 1] !== color[i * 3 + 1] || raw[i * 4 + 2] !== color[i * 3 + 2] || raw[i * 4 + 3] !== alpha[i]) wrong++;
  }
  assert.equal(wrong, 0, `${wrong} pixels changed`);
  console.log(`PNG: ${pages} sheets, all ${W * H} pixels identical`);

  await page.waitForTimeout(6000); // The "Saved" message covers the button.
  const jpeg = await readFile('test/fixtures/sideways.jpg');
  await openImage('photo.jpg', jpeg);
  await shot('5-second-image');
  const second = await save();
  assert.ok(pdfImages(second.pdf)[0].data.equals(jpeg), 'JPEG bytes changed');
  console.log('JPEG: bytes identical');
  assert.deepEqual(problems, []);
  assert.deepEqual(outside, [], 'the page must not contact other sites');
  console.log(`${engine}: passed`);
} catch (e) {
  await shot('failed');
  console.log({ problems, outside });
  throw e;
} finally {
  await browser.close();
  server.close();
}
