// Proof images for the LG QA resubmission (StePlayer 1.0.1): the webOS build in Chrome, with the TV menu
// language set to English (United Kingdom) through the webOS system object and NO ?lang override, while the
// browser itself says Italian: the language comes from the TV setting. Plus the icons on the launcher tile colour.
//   BUILD_DIR=build-webos NO_EXPIRY=1 CATALOG_LANG=en node dev/server.mjs 8080   (another terminal)
//   node dev/proof/lg-proof.mjs <outdir>
import puppeteer from 'puppeteer-core';
import { readFileSync, mkdirSync } from 'node:fs';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = join(dirname(fileURLToPath(import.meta.url)), '../..');
const out = process.argv[2];
mkdirSync(out, { recursive: true });
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const browser = await puppeteer.launch({
  executablePath: '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
  headless: 'new', args: ['--window-size=1920,1080', '--lang=it-IT'], defaultViewport: { width: 1920, height: 1080 },
});
const page = await browser.newPage();
await page.setExtraHTTPHeaders({ 'Accept-Language': 'it-IT,it' });
await page.evaluateOnNewDocument(() => {
  window.PalmSystem = { locale: 'en-GB', platformBack() {} };
  window.webOSSystem = { locale: 'en-GB', platformBack() {} };
  window.PalmServiceBridge = class { call() { setTimeout(() => this.onservicecallback('{"returnValue":true}'), 20); } };
});
await page.goto('http://127.0.0.1:8080/', { waitUntil: 'load' });
await sleep(2500);
const info = await page.evaluate(() => ({ nav: navigator.language, html: document.documentElement.lang }));
console.log('navigator.language', info.nav, '| app language', info.html);
await page.screenshot({ path: join(out, 'proof-1-first-launch-english.png') });
async function keys(name, n = 1, gap = 200) { for (let i = 0; i < n; i++) { await page.keyboard.press(name); await sleep(gap); } }
async function type(text) { await page.keyboard.press('Enter'); await sleep(250); await page.keyboard.type(text, { delay: 15 }); await page.keyboard.press('Enter'); await sleep(250); }
await keys('Enter'); await keys('ArrowDown'); await keys('ArrowRight'); await keys('Enter'); await sleep(1500);
await page.screenshot({ path: join(out, 'proof-2-setup-english.png') });
await keys('ArrowUp', 3); await keys('ArrowRight'); await keys('Enter'); await sleep(800);
await keys('ArrowDown', 3);
await type('http://127.0.0.1:8080');
await keys('ArrowDown'); await type('demo');
await keys('ArrowDown'); await type('demo');
await keys('ArrowDown', 2); await keys('Enter');
await page.waitForFunction(() => document.querySelector('.rail-item'), { timeout: 90000 });
await sleep(5000);
await page.screenshot({ path: join(out, 'proof-3-home-english.png') });

// Icons on the tile colour declared in appinfo.json.
const app = JSON.parse(readFileSync(join(root, 'webos/appinfo.json'), 'utf8'));
const b64 = (f) => readFileSync(join(root, 'webos', f)).toString('base64');
const sheet = await browser.newPage();
await sheet.setViewport({ width: 1200, height: 560 });
await sheet.setContent(`<!doctype html><html><body style="margin:0;background:#1b1b1f;font:24px -apple-system,Helvetica,sans-serif;color:#eee">
<div style="padding:32px 40px"><div style="font-size:30px;font-weight:700">StePlayer ${app.version} — launcher icon on its tile colour</div>
<div style="margin-top:8px;color:#aaa">appinfo.json: iconColor ${app.iconColor} · bgColor ${app.bgColor}. Icons: flat, solid, opaque ${app.iconColor} background, no gradient.</div></div>
<div style="display:flex;gap:56px;padding:10px 40px;align-items:flex-end">
 <div><div style="background:${app.iconColor};width:300px;height:300px;display:flex;align-items:center;justify-content:center"><img src="data:image/png;base64,${b64('largeIcon.png')}" style="width:130px;height:130px"></div><div style="margin-top:12px">largeIcon.png 130×130 on tile</div></div>
 <div><div style="background:${app.iconColor};width:220px;height:220px;display:flex;align-items:center;justify-content:center"><img src="data:image/png;base64,${b64('icon.png')}" style="width:80px;height:80px"></div><div style="margin-top:12px">icon.png 80×80 on tile</div></div>
 <div><img src="data:image/png;base64,${b64('largeIcon.png')}" style="width:260px;height:260px;image-rendering:pixelated;display:block"><div style="margin-top:12px">largeIcon.png alone (enlarged)</div></div>
</div></body></html>`);
await sleep(500);
await sheet.screenshot({ path: join(out, 'proof-4-icon-on-tile.png') });
await browser.close();
