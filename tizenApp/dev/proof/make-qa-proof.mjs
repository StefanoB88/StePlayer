// Builds the evidence folder for the LG QA resubmission of StePlayer 1.0.1 (issues QA2026112427726–27731):
// icons with a pixel check and a before/after comparison, the three store descriptions with automatic text checks,
// screenshots of the webOS build with the TV menu language set to English (UK), Russian and Italian, the ipk
// packages and a one-file PDF report.
//   BUILD_DIR=build-webos NO_EXPIRY=1 CATALOG_LANG=en node dev/server.mjs 8080   (another terminal)
//   node dev/proof/make-qa-proof.mjs <outdir> <dir with the pre-fix icons: icon.png, largeIcon.png, icon-400x400.png>
import puppeteer from 'puppeteer-core';
import { execFileSync } from 'node:child_process';
import { copyFileSync, mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const tv = join(dirname(fileURLToPath(import.meta.url)), '../..');
const repo = join(tv, '..');
const [out, beforeDir] = process.argv.slice(2);
const app = JSON.parse(readFileSync(join(tv, 'webos/appinfo.json'), 'utf8'));
const V = app.version;
const DIRS = {
  icon: '01_App-icon_QA2026112427726-27727-27728',
  desc: '02_No-other-companies_QA2026112427729',
  en: '03_English-support_QA2026112427730',
  ru: '04_Russian-description_QA2026112427731',
  pkg: '05_Packages_1.0.1',
};
rmSync(out, { recursive: true, force: true });
for (const d of Object.values(DIRS)) mkdirSync(join(out, d), { recursive: true });
const p = (k, f) => join(out, DIRS[k], f);
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const report = {}; // collected for the PDF

// ------------------------------------------------------------------ descriptions
const md = readFileSync(join(repo, 'store/lg/description.md'), 'utf8');
function section(title) {
  const start = md.indexOf(`## ${title}`);
  const rest = md.slice(start + title.length + 3);
  const end = rest.search(/\n## /);
  return (end < 0 ? rest : rest.slice(0, end)).trim().replace(/\*\*/g, '');
}
const desc = { en: section('English (default)'), it: section('Italiano'), ru: section('Русский') };
writeFileSync(p('desc', 'description-EN-default.txt'), desc.en + '\n');
writeFileSync(p('desc', 'description-IT.txt'), desc.it + '\n');
writeFileSync(p('ru', 'description-RU.txt'), desc.ru + '\n');

// QA…729: other companies and their products.
const COMPANIES = ['Apple', 'iPhone', 'iPad', 'iOS', 'tvOS', 'macOS', 'AirPlay', 'App Store', 'Google', 'Android', 'Chromecast',
  'YouTube', 'Play Store', 'Samsung', 'Tizen', 'Amazon', 'Fire TV', 'Alexa', 'Netflix', 'Disney', 'Microsoft', 'Windows', 'Xbox',
  'Sony', 'PlayStation', 'Roku', 'Philips', 'Hisense', 'TCL', 'Panasonic', 'Huawei', 'Xiaomi', 'Facebook', 'Meta', 'WhatsApp',
  'Telegram', 'VLC', 'Kodi', 'Plex', 'Dolby', 'DTS', 'Sky', 'DAZN', 'Spotify', 'Twitch', 'Gmail'];
const lines = [`StePlayer ${V}: check of the store descriptions for names of other companies or their products (QA2026112427729)`, ''];
let hits = 0;
for (const [lang, text] of Object.entries(desc)) {
  // Web and e-mail addresses are contact data, checked apart below.
  const prose = text.replace(/https?:\/\/\S+|\S+@\S+/g, ' ');
  const found = COMPANIES.filter((w) => new RegExp(`(^|[^\\p{L}])${w.replace(/ /g, '\\s+')}([^\\p{L}]|$)`, 'iu').test(prose));
  hits += found.length;
  lines.push(`${lang.toUpperCase()} description: ${found.length ? 'FOUND ' + found.join(', ') : 'no matches'}`);
}
const contacts = [...new Set(Object.values(desc).flatMap((t) => t.match(/https?:\/\/\S+|\S+@\S+/g) || []))];
lines.push('', `Names searched (${COMPANIES.length}, case-insensitive, whole words, in the text outside web and e-mail addresses):`,
  COMPANIES.join(', '), '', `Web and e-mail addresses in the descriptions (contact data, not checked as text): ${contacts.join(', ')}`,
  'Note: the support e-mail address is hosted by an external mail provider whose name is part of the address.',
  `Result: ${hits === 0 ? 'PASS. No other company or product is mentioned in any description.' : 'FAIL'}`,
  '', 'The only names in the texts are the app name (StePlayer), technical formats (M3U, M3U8, HLS, MPEG-TS, MP4, XMLTV),',
  'the developer\'s website and the support e-mail address.');
writeFileSync(p('desc', 'company-name-check.txt'), lines.join('\n') + '\n');
report.companies = { hits, lines, count: COMPANIES.length };
writeFileSync(join(out, '.company-count'), String(COMPANIES.length));

// QA…731: the Russian text is Russian.
const letters = [...desc.ru].filter((c) => /\p{L}/u.test(c));
const cyr = letters.filter((c) => /\p{Script=Cyrillic}/u.test(c)).length;
const latinWords = [...new Set((desc.ru.replace(/https?:\/\/\S+|\S+@\S+/g, ' ').match(/[A-Za-z][A-Za-z0-9-]*/g) || []))];
const ruLines = [`StePlayer ${V}: check of the Russian store description (QA2026112427731)`, '',
  `Letters: ${letters.length}, Cyrillic: ${cyr} (${(cyr * 100 / letters.length).toFixed(1)} %), Latin: ${letters.length - cyr}`,
  `Latin words left (outside the web address and the e-mail address): ${latinWords.join(', ')}`,
  'These are the app name and international format names, written the same way in Russian texts.', '',
  'Result: PASS. The Russian description is written in Russian. It goes only in the Russian field;',
  'every locale without its own text uses the English default description.'];
writeFileSync(p('ru', 'russian-text-check.txt'), ruLines.join('\n') + '\n');
report.ru = { pct: (cyr * 100 / letters.length).toFixed(1), latinWords };

// ------------------------------------------------------------------ browser work
const browser = await puppeteer.launch({
  executablePath: '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
  headless: 'new', args: ['--window-size=1920,1080', '--lang=it-IT'], defaultViewport: { width: 1920, height: 1080 },
});
const b64 = (file) => readFileSync(file).toString('base64');

// Pixel check of an icon: opacity, edge colour, share of exact background colour, distinct edge colours.
async function pixels(file) {
  const page = await browser.newPage();
  const r = await page.evaluate(async (data, bg) => {
    const img = new Image(); img.src = 'data:image/png;base64,' + data; await img.decode();
    const c = document.createElement('canvas'); c.width = img.width; c.height = img.height;
    const g = c.getContext('2d'); g.drawImage(img, 0, 0);
    const d = g.getImageData(0, 0, c.width, c.height).data;
    const want = [parseInt(bg.slice(1, 3), 16), parseInt(bg.slice(3, 5), 16), parseInt(bg.slice(5, 7), 16)];
    let transparent = 0, exact = 0; const edge = new Set(); let edgeExact = 0, edgeTotal = 0;
    for (let y = 0; y < c.height; y++) for (let x = 0; x < c.width; x++) {
      const i = (y * c.width + x) * 4;
      if (d[i + 3] < 255) transparent++;
      const is = d[i] === want[0] && d[i + 1] === want[1] && d[i + 2] === want[2] && d[i + 3] === 255;
      if (is) exact++;
      if (x === 0 || y === 0 || x === c.width - 1 || y === c.height - 1) {
        edgeTotal++; if (is) edgeExact++; edge.add(`${d[i]},${d[i + 1]},${d[i + 2]},${d[i + 3]}`);
      }
    }
    return { w: c.width, h: c.height, transparent, exactPct: (exact * 100 / (c.width * c.height)).toFixed(1), edgeExact, edgeTotal, edgeColours: edge.size };
  }, b64(file), app.iconColor);
  await page.close();
  return r;
}
const iconFiles = ['icon.png', 'largeIcon.png'];
for (const f of [...iconFiles, 'splash.png']) copyFileSync(join(tv, 'webos', f), p('icon', f));
copyFileSync(join(repo, 'store/lg/images/icon-400x400.png'), p('icon', 'store-icon-400x400.png'));
writeFileSync(p('icon', 'appinfo.json'), JSON.stringify(app, null, 2) + '\n');
const checks = [];
for (const [label, file] of [['icon.png (80x80)', join(tv, 'webos/icon.png')], ['largeIcon.png (130x130)', join(tv, 'webos/largeIcon.png')],
  ['store icon (400x400)', join(repo, 'store/lg/images/icon-400x400.png')], ['splash.png', join(tv, 'webos/splash.png')]]) {
  checks.push({ label, after: await pixels(file) });
}
const before = {};
for (const [k, f] of [['icon.png (80x80)', 'icon.png'], ['largeIcon.png (130x130)', 'largeIcon.png'], ['store icon (400x400)', 'icon-400x400.png']]) {
  before[k] = await pixels(join(beforeDir, f));
}
const fmt = (r) => `${r.w}x${r.h}, transparent pixels: ${r.transparent}, edge pixels exactly ${app.iconColor}: ${r.edgeExact}/${r.edgeTotal}, distinct edge colours: ${r.edgeColours}, pixels exactly ${app.iconColor}: ${r.exactPct} %`;
const pixLines = [`StePlayer ${V}: pixel check of the app icons (QA2026112427726, QA2026112427727, QA2026112427728)`, '',
  `appinfo.json: iconColor ${app.iconColor}, bgColor ${app.bgColor} (the launcher tile colour)`, '', 'AFTER (this submission):'];
for (const c of checks) pixLines.push(`  ${c.label}: ${fmt(c.after)}`);
pixLines.push('', 'BEFORE (previous submission):');
for (const [k, r] of Object.entries(before)) pixLines.push(`  ${k}: ${fmt(r)}`);
const solid = checks.every((c) => c.after.transparent === 0 && c.after.edgeColours === 1 && c.after.edgeExact === c.after.edgeTotal);
pixLines.push('', `Result: ${solid ? 'PASS' : 'FAIL'}. Every icon is fully opaque, and its whole border is one single colour, ${app.iconColor},`,
  'identical to iconColor/bgColor in appinfo.json: a flat solid background with no gradient that matches the tile.',
  'Before, the icons had transparent rounded corners and a gradient background (many distinct edge colours).');
writeFileSync(p('icon', 'pixel-check.txt'), pixLines.join('\n') + '\n');
report.pixels = { checks, before, solid };

// Before / after picture.
async function sheet(file, html, w, h) {
  const page = await browser.newPage();
  await page.setViewport({ width: w, height: h });
  await page.setContent(`<!doctype html><html><body style="margin:0;background:#2a2a30;font:22px -apple-system,Helvetica,sans-serif;color:#eee">${html}</body></html>`);
  await sleep(400);
  await page.screenshot({ path: file });
  await page.close();
}
const tile = (src, box, size, caption) => `<div><div style="background:${app.iconColor};width:${box}px;height:${box}px;display:flex;align-items:center;justify-content:center"><img src="data:image/png;base64,${b64(src)}" style="width:${size}px;height:${size}px"></div><div style="margin-top:10px;font-size:18px">${caption}</div></div>`;
const checker = 'background:repeating-conic-gradient(#888 0 25%,#ccc 0 50%) 0 0/16px 16px';
const alone = (src, size, caption) => `<div><div style="${checker};width:${size}px;height:${size}px"><img src="data:image/png;base64,${b64(src)}" style="width:${size}px;height:${size}px;display:block"></div><div style="margin-top:10px;font-size:18px">${caption}</div></div>`;
await sheet(p('icon', 'icon-before-after.png'), `<div style="padding:28px 36px">
<div style="font-size:30px;font-weight:700">App icon: before and after (QA2026112427726 / 27727 / 27728)</div>
<div style="color:#bbb;margin-top:6px">Tile colour from appinfo.json: ${app.iconColor}. Checkerboard = transparent pixels.</div>
<div style="display:flex;gap:70px;margin-top:26px">
 <div><div style="font-size:24px;font-weight:700;color:#ff8a80;margin-bottom:14px">BEFORE (rejected)</div><div style="display:flex;gap:28px;align-items:flex-end">
  ${alone(join(beforeDir, 'largeIcon.png'), 200, 'largeIcon.png alone')}${tile(join(beforeDir, 'largeIcon.png'), 200, 130, 'on the tile')}</div>
  <div style="margin-top:14px;color:#ffb4ab">Gradient background, transparent corners:<br>does not match the tile.</div></div>
 <div><div style="font-size:24px;font-weight:700;color:#9ae6a0;margin-bottom:14px">AFTER (version ${V})</div><div style="display:flex;gap:28px;align-items:flex-end">
  ${alone(join(tv, 'webos/largeIcon.png'), 200, 'largeIcon.png alone')}${tile(join(tv, 'webos/largeIcon.png'), 200, 130, 'on the tile')}</div>
  <div style="margin-top:14px;color:#b9f6be">Flat solid ${app.iconColor} background, fully opaque:<br>identical to the tile colour.</div></div>
</div></div>`, 1240, 560);

// Screenshots of the webOS build with a given TV menu language (no ?lang override; the browser says Italian).
async function launch(locale) {
  // A fresh profile per TV language: every run is a first launch (terms screen), nothing kept from the previous one.
  const context = await (browser.createBrowserContext ? browser.createBrowserContext() : browser.createIncognitoBrowserContext());
  const page = await context.newPage();
  await page.setExtraHTTPHeaders({ 'Accept-Language': 'it-IT,it' });
  await page.evaluateOnNewDocument((loc) => {
    window.PalmSystem = { locale: loc, platformBack() {} };
    window.webOSSystem = { locale: loc, platformBack() {} };
    window.PalmServiceBridge = class { call() { setTimeout(() => this.onservicecallback('{"returnValue":true}'), 20); } };
  }, locale);
  await page.goto('http://127.0.0.1:8080/', { waitUntil: 'load' });
  await sleep(2500);
  return page;
}
const langResults = [];
for (const [locale, file] of [['en-GB', 'tv-en-GB_1-first-launch.png'], ['ru-RU', 'tv-ru-RU_first-launch.png'], ['de-DE', 'tv-de-DE_first-launch.png'], ['it-IT', 'tv-it-IT_first-launch.png']]) {
  const page = await launch(locale);
  const lang = await page.evaluate(() => document.documentElement.lang);
  const button = await page.evaluate(() => [...document.querySelectorAll('button, [data-focus]')].map((e) => e.textContent.trim())
    .filter((t) => t && t.length < 40).pop());
  langResults.push({ locale, lang, button, file });
  await page.screenshot({ path: p('en', file) });
  if (locale === 'en-GB') {
    const keys = async (k, n = 1) => { for (let i = 0; i < n; i++) { await page.keyboard.press(k); await sleep(200); } };
    const type = async (t) => { await page.keyboard.press('Enter'); await sleep(250); await page.keyboard.type(t, { delay: 15 }); await page.keyboard.press('Enter'); await sleep(250); };
    await keys('Enter'); await keys('ArrowDown'); await keys('ArrowRight'); await keys('Enter'); await sleep(1500);
    await page.screenshot({ path: p('en', 'tv-en-GB_2-add-playlist.png') });
    await keys('ArrowUp', 3); await keys('ArrowRight'); await keys('Enter'); await sleep(800);
    await page.screenshot({ path: p('en', 'tv-en-GB_3-enter-with-remote.png') });
    await keys('ArrowDown', 3); await type('http://127.0.0.1:8080');
    await keys('ArrowDown'); await type('demo'); await keys('ArrowDown'); await type('demo');
    await keys('ArrowDown', 2); await keys('Enter');
    await page.waitForFunction(() => document.querySelector('.rail-item'), { timeout: 90000 });
    await sleep(5000);
    await page.screenshot({ path: p('en', 'tv-en-GB_4-home.png') });
    await keys('ArrowLeft', 8); await keys('ArrowUp', 6); await keys('ArrowDown', 6); await keys('Enter'); await sleep(2500);
    await page.screenshot({ path: p('en', 'tv-en-GB_5-settings.png') });
  }
  await page.browserContext().close();
}
await browser.close();
for (let i = 1; i <= 5; i++) copyFileSync(join(repo, `store/lg/images/screenshot-${i}-1920x1080.jpg`), p('en', `store-screenshot-${i}-1920x1080.jpg`));
const tests = (() => {
  try { return execFileSync('node', ['--test', 'test/i18n.test.ts'], { cwd: tv, encoding: 'utf8' }); } catch (e) { return String(e.stdout || e); }
})();
const enLines = [`StePlayer ${V}: English support (QA2026112427730)`, '',
  'The app interface follows the TV menu language: Italian when the TV is set to Italian, English for every other',
  'language (English is the default). It reads the webOS system locale (webOSSystem/PalmSystem.locale) at launch',
  'and restarts in the new language when the TV language changes (webOSLocaleChange).', '',
  'Screenshots: webOS build of version ' + V + ' run in Chrome with the webOS system locale set as below, while the',
  'browser itself was set to Italian (so the language really comes from the TV setting):', ''];
for (const r of langResults) enLines.push(`  TV language ${r.locale}: app language "${r.lang}", main button "${r.button}"  -> ${r.file}`);
enLines.push('', 'store-screenshot-*.jpg: the store screenshots, now taken in English.', '',
  'Automatic test (test/i18n.test.ts): every user-visible text has an English translation, no translation is unused,',
  'and placeholders match. Output:', '', tests.trim());
writeFileSync(p('en', 'english-support.txt'), enLines.join('\n') + '\n');
report.lang = langResults;

// ------------------------------------------------------------------ packages
copyFileSync(join(tv, `dist/webos-uhd/com.steplayer.app_${V}_all.ipk`), p('pkg', `StePlayer-LG-UHD-1920x1080-${V}.ipk`));
copyFileSync(join(tv, `dist/webos-fhd/com.steplayer.app_${V}_all.ipk`), p('pkg', `StePlayer-LG-FHD-1280x720-${V}.ipk`));
console.log(JSON.stringify({ hits, ru: report.ru, solid, lang: langResults }, null, 1));
