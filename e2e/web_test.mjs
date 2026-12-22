// Drives the built website in a real browser engine: open, stretch, save, and
// compare every pixel in the PDF with the file that was opened.
//
//   flutter build web --release --base-href /Image-Tiles/
//   node e2e/web_test.mjs [chromium|webkit] [screenshot folder]
import { createServer } from 'node:http';
import { mkdir, readFile, writeFile } from 'node:fs/promises';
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
// No test can press buttons in the system's folder window, so Chrome gets a
// private folder through the same interface.
if (engine === 'chromium') {
  await page.addInitScript(() => { window.showDirectoryPicker = () => navigator.storage.getDirectory(); });
}
const problems = [], outside = [];
page.on('pageerror', (e) => problems.push(String(e)));
page.on('console', (m) => m.type() === 'error' && problems.push(m.text()));
page.on('request', (r) => { if (/^https?:/.test(r.url()) && !r.url().startsWith(url)) outside.push(r.url()); });
const shot = (name) => page.screenshot({ path: `${shots}/${engine}-${name}.png` });

const button = (name) => page.getByRole('button', { name, exact: true }).first();

async function openImage(name, buffer) {
  const chooser = page.waitForEvent('filechooser');
  await button('Open an image').click();
  await (await chooser).setFiles({ name, mimeType: 'application/octet-stream', buffer });
  await page.waitForTimeout(3500);
}

/** Saves for a client and reads the result back from where the page put it. */
async function save(client, format = 'One PDF') {
  await button('Export').click();
  await button('Save export').waitFor({ timeout: 60000 });
  await page.waitForTimeout(500);
  await page.locator('flt-semantics', { hasText: new RegExp(`^${format}$`) }).or(page.locator(`[aria-label="${format}"]`)).last().click();
  await button('Save export').waitFor({ timeout: 60000 });
  await page.getByRole('textbox', { name: 'Client name' }).click();
  await page.waitForTimeout(600); // The field needs a moment to take the keyboard.
  await page.keyboard.type(client);
  await page.waitForTimeout(300);
  await shot(`export-${client}`);
  await button('Save export').click();
  await page.getByText(`Saved in the folder ${client}`).or(page.locator(`[aria-label*="Saved in the folder ${client}"]`)).first().waitFor({ state: 'attached', timeout: 60000 });
  await page.waitForTimeout(1500);
  const saved = await page.evaluate(async (client) => {
    const text = (bytes) => { let s = ''; for (let i = 0; i < bytes.length; i += 32768) s += String.fromCharCode(...bytes.subarray(i, i + 32768)); return btoa(s); };
    const found = [];
    if (window.showDirectoryPicker) {
      const root = await navigator.storage.getDirectory();
      for await (const folder of root.values()) {
        if (folder.kind !== 'directory' || !folder.name.startsWith(client)) continue;
        for await (const file of folder.values()) found.push({ folder: folder.name, file: file.name, pdf: text(new Uint8Array(await (await file.getFile()).arrayBuffer())) });
      }
      return found;
    }
    const ask = (r) => new Promise((ok, no) => { r.onsuccess = () => ok(r.result); r.onerror = () => no(r.error); });
    const db = await ask(indexedDB.open('image-tiles'));
    for (const row of await ask(db.transaction('index').objectStore('index').getAll())) {
      if (row.folder.startsWith(client)) found.push({ folder: row.folder, file: row.file, pdf: text(await ask(db.transaction('files').objectStore('files').get(row.key))) });
    }
    return found;
  }, client);
  return saved.map((s) => ({ ...s, pdf: Buffer.from(s.pdf, 'base64') }));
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
  // Gives every control a name the test can find, as a screen reader would.
  await page.locator('flt-semantics-placeholder').dispatchEvent('click');
  await page.waitForTimeout(1000);
  await shot('0-empty');

  const { raw, png } = makePng();
  await openImage('back piece.png', png);
  await shot('1-tutorial');
  await button('Got it').click();
  await page.waitForTimeout(800);
  await shot('2-one-sheet');
  await pinch(50, 140);
  await page.waitForTimeout(1500);
  await shot('3-stretched');

  const [first] = await save('Anna');
  const now = new Date();
  const day = [now.getFullYear(), now.getMonth() + 1, now.getDate()].map((n) => String(n).padStart(2, '0')).join('-');
  assert.equal(first.folder, `Anna - ${day}`);
  assert.match(first.file, /^back piece - \d+x\d+ A4\.pdf$/);
  const pages = first.pdf.toString('latin1').split('/Type /Page ').length - 1;
  assert.ok(pages >= 4, `expected at least 4 sheets, got ${pages}`);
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

  assert.equal((await save('Anna')).length, 2, 'a second export gets its own folder');

  const sheets = await save('Dana', 'PNG images');
  assert.equal(sheets.length, pages, 'one PNG per sheet');
  assert.ok(sheets.some((s) => /^back piece - \d+x\d+ A4 - A1\.png$/.test(s.file)), sheets[0].file);
  await writeFile(`${shots}/original.png`, png);
  for (const s of sheets) {
    await writeFile(`${shots}/${engine} ${s.file}`, s.pdf);
    // The browser refuses to decode a file with any damage in it.
    const width = await page.evaluate(async (b) => (await createImageBitmap(await (await fetch(b)).blob())).width, `data:image/png;base64,${s.pdf.toString('base64')}`).catch(() => 0);
    assert.equal(width, s.pdf.readUInt32BE(16), `${s.file} does not open`);
  }
  console.log(`PNG sheets: ${sheets.length} files saved together`);

  const strength = await page.locator('[aria-label*="Sharpen"], input[aria-label*="Sharpen"]').first().boundingBox();
  const y = strength.y + strength.height / 2;
  await page.mouse.move(strength.x + strength.width * 0.1, y);
  await page.mouse.down();
  await page.mouse.move(strength.x + strength.width * 0.4, y, { steps: 5 });
  await page.mouse.move(strength.x + strength.width * 0.5, y, { steps: 5 });
  await page.waitForTimeout(1200);
  await shot('4-close-up');
  await page.mouse.up();
  const began = Date.now();
  const [sharp] = await save('Cara');
  assert.match(sharp.file, / sharpened\.pdf$/);
  const [redrawn] = pdfImages(sharp.pdf);
  const [, sharpW, sharpH] = redrawn.dict.match(/\/Width (\d+) \/Height (\d+)/).map(Number);
  assert.ok(sharpW > W * 1.5, `sharpened to only ${sharpW} pixels wide`);
  const channels = redrawn.dict.includes('/DeviceGray') ? 1 : 3;
  assert.equal(inflateSync(redrawn.data).length, (sharpW * channels + 1) * sharpH);
  console.log(`Sharpened: ${W}x${H} redrawn as ${sharpW}x${sharpH}, saved in ${Math.round((Date.now() - began) / 1000)} s, ${(sharp.pdf.length / 1e6).toFixed(1)} MB`);
  await page.mouse.click(strength.x + 2, y);
  await page.waitForTimeout(4000);

  await button('Exports').click();
  await page.waitForTimeout(1500);
  await shot('4-exports');
  await page.getByRole('button', { name: /Dana - [^]*PNG images/ }).first().waitFor({ timeout: 5000 });
  const list = await page.getByRole('button', { name: /Anna - .*back piece/ }).count();
  assert.equal(list, 2, `expected 2 exports in the list, got ${list}`);
  const tab = context.waitForEvent('page');
  await page.getByRole('button', { name: /Anna - .*back piece/ }).first().click({ position: { x: 100, y: 20 } });
  await tab;
  console.log('Folders: two exports, listed and opened');
  await page.bringToFront();
  await page.keyboard.press('Escape');
  await page.waitForTimeout(800);

  const jpeg = await readFile('test/fixtures/sideways.jpg');
  await openImage('photo.jpg', jpeg);
  await page.mouse.move(size.width / 2, 520);
  for (let i = 0; i < 6; i++) {
    await page.mouse.wheel(0, -100);
    await page.waitForTimeout(80);
  }
  await page.waitForTimeout(1500);
  await shot('5-scrolled');
  await page.mouse.down();
  await page.mouse.move(size.width / 2 + 60, 580, { steps: 6 });
  await page.mouse.move(size.width / 2 + 6, 527, { steps: 6 });
  await page.waitForTimeout(700);
  await shot('6-centred');
  await page.mouse.up();
  const [second] = await save('Bo');
  assert.ok(second.pdf.toString('latin1').split('/Type /Page ').length > 3, 'scrolling did not add sheets');
  assert.ok(pdfImages(second.pdf)[0].data.equals(jpeg), 'JPEG bytes changed');
  console.log('JPEG: bytes identical after scrolling to more sheets');
  const stencil = page.getByRole('button', { name: 'Stencil' }).first();
  // Nothing can be pressed while the stencil is being made.
  const ready = async () => { await page.waitForTimeout(500); await button('Export').click({ trial: true, timeout: 60000 }); };
  await stencil.click();
  await ready();
  await page.waitForTimeout(800);
  await shot('7-stencil');
  const [third] = await save('Eva');
  assert.match(third.file, / stencil\.pdf$/);
  assert.match(pdfImages(third.pdf)[0].dict, /DeviceGray/);
  await page.getByText('Lines', { exact: true }).or(page.getByRole('button', { name: 'Lines' })).last().click();
  await ready();
  await page.waitForTimeout(800);
  await shot('8-lines');
  const [drawn] = await save('Gus');
  assert.ok(Number(/\/Width (\d+)/.exec(pdfImages(drawn.pdf)[0].dict)[1]) > Number(/\/Width (\d+)/.exec(pdfImages(third.pdf)[0].dict)[1]), 'lines were not drawn');
  await stencil.click();
  await page.waitForTimeout(1500);
  const [fourth] = await save('Finn');
  assert.ok(pdfImages(fourth.pdf)[0].data.equals(jpeg), 'the original did not come back');
  console.log('Stencil: exported, and the original came back untouched');

  const marks = page.getByRole('button', { name: 'Matching marks' }).first();
  await marks.click();
  await page.waitForTimeout(1000);
  await shot('9-marks');
  const [joined] = await save('Hana');
  assert.match(joined.pdf.toString('latin1'), /\n(0\.[16]|1\.0|1) G [\d.]+ w 1 J\n/, 'no marks in the PDF');
  assert.ok(pdfImages(joined.pdf)[0].data.equals(jpeg), 'marks changed the art');
  console.log('Matching marks: printed, art untouched');
  await marks.click();

  // A ball in front of leaves.
  const photo = await page.evaluate(() => {
    const canvas = document.createElement('canvas');
    canvas.width = 1000;
    canvas.height = 800;
    const c = canvas.getContext('2d');
    let seed = 7;
    const random = () => (seed = (seed * 16807) % 2147483647) / 2147483647;
    c.fillStyle = '#7c8a72';
    c.fillRect(0, 0, 1000, 800);
    for (let i = 0; i < 900; i++) {
      c.fillStyle = `hsl(${90 + random() * 40}, 20%, ${35 + random() * 25}%)`;
      c.fillRect(random() * 1000 - 15, random() * 800 - 15, 30, 30);
    }
    const ball = c.createRadialGradient(440, 330, 20, 500, 400, 240);
    ball.addColorStop(0, '#ffd9b0');
    ball.addColorStop(1, '#b3261a');
    c.fillStyle = ball;
    c.beginPath();
    c.arc(500, 400, 230, 0, 7);
    c.fill();
    return canvas.toDataURL('image/png').split(',')[1];
  });
  await openImage('ball.png', Buffer.from(photo, 'base64'));
  const removing = Date.now();
  await page.getByRole('button', { name: 'Remove background' }).first().click();
  await page.waitForTimeout(500);
  await button('Export').click({ trial: true, timeout: 300000 });
  console.log(`Background: removed in ${Math.round((Date.now() - removing) / 1000)} s`);
  await page.waitForTimeout(800);
  await shot('10-cutout');
  const [cut] = await save('Ines');
  assert.match(cut.file, / cutout\.pdf$/);
  const [subject] = pdfImages(cut.pdf);
  assert.match(subject.dict, /\/Width 1000 \/Height 800/);
  const rows = inflateSync(subject.data);
  // Every row is stored as steps from the pixel before.
  const colour = (x, y) => {
    const sum = [0, 0, 0];
    for (let i = 0; i <= x; i++) for (let n = 0; n < 3; n++) sum[n] = (sum[n] + rows[y * 3001 + 1 + i * 3 + n]) & 255;
    return sum;
  };
  assert.deepEqual(colour(60, 60), [255, 255, 255], 'the background is still there');
  assert.ok(colour(500, 400)[2] < 200, 'the subject is gone');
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
