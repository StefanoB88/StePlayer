// Check of Settings > Language on the webOS build (LG QA: "global app must support English"):
// a TV set to Italian shows Italian, the choice "English" in Settings restarts the app in English and survives a
// relaunch, "Automatic" follows the TV again; a TV set to any other language starts in English.
//   BUILD_DIR=build-webos NO_EXPIRY=1 CATALOG_LANG=en node dev/server.mjs 8091   (another terminal)
//   node dev/proof/lg-language.mjs <outdir> [port, default 8091]
import puppeteer from 'puppeteer-core';
import { mkdirSync } from 'node:fs';
import { join } from 'node:path';

const out = process.argv[2];
const port = process.argv[3] || '8091';
mkdirSync(out, { recursive: true });
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const browser = await puppeteer.launch({
  executablePath: '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
  headless: 'new', args: ['--window-size=1920,1080', '--lang=it-IT'], defaultViewport: { width: 1920, height: 1080 },
});
let failed = 0;
const check = (name, ok, detail = '') => { console.log(`${ok ? 'OK' : 'ERRORE'}  ${name}${detail ? `  (${detail})` : ''}`); if (!ok) failed++; };

async function tv(locale) {
  const ctx = await browser.createBrowserContext();
  const page = await ctx.newPage();
  await page.evaluateOnNewDocument((loc) => {
    window.PalmSystem = { locale: loc, platformBack() {} };
    window.webOSSystem = { locale: loc, platformBack() {} };
    window.PalmServiceBridge = class { call() { setTimeout(() => this.onservicecallback('{"returnValue":true}'), 20); } };
  }, locale);
  await page.goto(`http://127.0.0.1:${port}/`, { waitUntil: 'load' });
  await sleep(2000);
  return page;
}
const lang = (page) => page.evaluate(() => document.documentElement.lang);
const has = (page, text) => page.evaluate((x) => document.body.innerText.includes(x), text);
// A chip of the "App language" row (the audio-language row below has chips with the same names).
const langChip = (page, label, act) => page.evaluate((x, a) => {
  const row = [...document.querySelectorAll('.t-body-l')].find((e) => /^(Lingua dell'app|App language)$/.test(e.textContent.trim()));
  const chip = row && [...row.parentElement.querySelectorAll('.chip')].find((c) => c.textContent.trim() === x);
  if (!chip) return false;
  if (a === 'show') chip.scrollIntoView({ block: 'center' }); else chip.click();
  return true;
}, label, act);
async function keys(page, name, n = 1, gap = 200) { for (let i = 0; i < n; i++) { await page.keyboard.press(name); await sleep(gap); } }
async function type(page, text) { await page.keyboard.press('Enter'); await sleep(250); await page.keyboard.type(text, { delay: 15 }); await page.keyboard.press('Enter'); await sleep(250); }

// 1. TV in Italian: Italian interface; list added with the remote, then Settings > Lingua > English.
const it = await tv('it-IT');
check('TV in italiano: interfaccia in italiano', (await lang(it)) === 'it' && await has(it, 'Ho capito e accetto'));
await keys(it, 'Enter'); await keys(it, 'ArrowDown'); await keys(it, 'ArrowRight'); await keys(it, 'Enter'); await sleep(1500);
await keys(it, 'ArrowUp', 3); await keys(it, 'ArrowRight'); await keys(it, 'Enter'); await sleep(800);
await keys(it, 'ArrowDown', 3);
await type(it, `http://127.0.0.1:${port}`);
await keys(it, 'ArrowDown'); await type(it, 'demo');
await keys(it, 'ArrowDown'); await type(it, 'demo');
await keys(it, 'ArrowDown', 2); await keys(it, 'Enter');
await it.waitForFunction(() => document.querySelector('.rail-item'), { timeout: 90000 });
await sleep(4000);
check('Home in italiano', await has(it, 'Impostazioni') || await has(it, 'Film'));
const opened = await it.evaluate(() => {
  const item = [...document.querySelectorAll('.rail-item,[data-focus]')].find((e) => /Impostazioni/.test(e.textContent) || /settings/.test(e.innerHTML.slice(0, 400)) && e.classList.contains('rail-item'));
  if (!item) return false; item.click(); return true;
});
await sleep(1500);
check('Impostazioni aperte', opened && await has(it, "Lingua dell'app"), 'riga "Lingua dell\'app" presente');
await langChip(it, 'English', 'show');
await sleep(300);
await it.screenshot({ path: join(out, 'language-1-settings-italian-tv.png') });
await Promise.all([it.waitForNavigation({ waitUntil: 'load', timeout: 15000 }), langChip(it, 'English', 'click')]);
await sleep(3000);
check('Scelta "English": l\'app riparte in inglese', (await lang(it)) === 'en' && !(await has(it, 'Impostazioni')), `html lang=${await lang(it)}`);
await it.screenshot({ path: join(out, 'language-2-english-after-choice.png') });
await it.reload({ waitUntil: 'load' }); await sleep(2500);
check('La scelta resta al riavvio (TV ancora in italiano)', (await lang(it)) === 'en');
// Back to Settings in English, then "Automatic": the TV is Italian, so Italian again.
const openedEn = await it.evaluate(() => {
  const item = [...document.querySelectorAll('.rail-item')].find((e) => /Settings/.test(e.textContent) || /settings/.test(e.innerHTML));
  if (!item) return false; item.click(); return true;
});
await sleep(1500);
check('Settings in inglese con "App language"', openedEn && await has(it, 'App language') && await has(it, 'Automatic (TV language)'));
await langChip(it, 'English', 'show');
await sleep(300);
await it.screenshot({ path: join(out, 'language-3-settings-english.png') });
await Promise.all([it.waitForNavigation({ waitUntil: 'load', timeout: 15000 }), langChip(it, 'Automatic (TV language)', 'click')]);
await sleep(2500);
check('"Automatic": di nuovo la lingua della TV (italiano)', (await lang(it)) === 'it');

// 2. TVs in other languages start in English with no choice made.
for (const loc of ['en-GB', 'en-US', 'ru-RU', 'de-DE', 'ko-KR', 'es-ES', 'fr-FR', 'pt-BR']) {
  const p = await tv(loc);
  check(`TV ${loc}: inglese al primo avvio`, (await lang(p)) === 'en' && await has(p, 'I understand and accept'));
  if (loc === 'en-GB') await p.screenshot({ path: join(out, 'language-4-first-launch-english-tv.png') });
  await p.close();
}
// 3. A TV that reports no language at all: English.
{
  const ctx = await browser.createBrowserContext();
  const p = await ctx.newPage();
  await p.evaluateOnNewDocument(() => {
    window.PalmSystem = { platformBack() {} };
    Object.defineProperty(navigator, 'language', { get: () => '' });
    Object.defineProperty(navigator, 'languages', { get: () => [] });
  });
  await p.goto(`http://127.0.0.1:${port}/`, { waitUntil: 'load' }); await sleep(2000);
  check('TV senza lingua dichiarata: inglese', (await lang(p)) === 'en');
}
await browser.close();
console.log(failed ? `LINGUA: ${failed} prove fallite` : 'LINGUA: tutte le prove superate');
process.exit(failed ? 1 : 0);
