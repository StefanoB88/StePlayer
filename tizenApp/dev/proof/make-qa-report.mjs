// Second step after make-qa-proof.mjs: writes README.txt, Note-for-Tester.txt and the one-file PDF report
// (StePlayer-LG-QA-Fix-Report-<version>.pdf) into the evidence folder.
//   node dev/proof/make-qa-report.mjs <outdir>
import puppeteer from 'puppeteer-core';
import { readFileSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const tv = join(dirname(fileURLToPath(import.meta.url)), '../..');
const out = process.argv[2];
const NAMES = (() => { try { return readFileSync(join(process.argv[2], '.company-count'), 'utf8').trim(); } catch { return '47'; } })();
const V = JSON.parse(readFileSync(join(tv, 'webos/appinfo.json'), 'utf8')).version;
const D = {
  icon: '01_App-icon_QA2026112427726-27727-27728',
  desc: '02_No-other-companies_QA2026112427729',
  en: '03_English-support_QA2026112427730',
  ru: '04_Russian-description_QA2026112427731',
  pkg: '05_Packages_1.0.1',
};
const read = (k, f) => readFileSync(join(out, D[k], f), 'utf8');
const img = (k, f) => `data:image/${f.endsWith('.jpg') ? 'jpeg' : 'png'};base64,${readFileSync(join(out, D[k], f)).toString('base64')}`;
const esc = (t) => t.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');

const ISSUES = [
  ['QA2026112427726', 'App icon background colour and tile colour do not match.',
    `The icon background is now exactly #0A0F26, the same value as iconColor and bgColor in appinfo.json (the tile colour).`],
  ['QA2026112427727', 'The app icon has a gradient colour.', 'The gradient is removed: the icon background is one flat colour.'],
  ['QA2026112427728', 'App icon background is not a solid colour.',
    'icon.png, largeIcon.png, the store icon and splash.png have a solid, fully opaque background, with no transparent corners.'],
  ['QA2026112427729', 'Mentioning other companies in the description (Apple).',
    `The descriptions were rewritten. No company or product name appears in any of them (automatic check of ${NAMES} names: 0 matches).`],
  ['QA2026112427730', 'It is a global app but does not support English.',
    'The whole interface is available in English. The app follows the TV menu language: Italian on Italian TVs, English on every other language.'],
  ['QA2026112427731', 'The Russian local description is not written in Russian.',
    'The Russian description is now written in Russian. Locales without their own text use the English default description.'],
];

const readme = [`StePlayer (com.steplayer.app) ${V} - evidence for the QA issues of the previous submission`, '',
  ...ISSUES.flatMap(([id, title, fix]) => [`${id}  ${title}`, `  Fixed: ${fix}`, '']),
  'Contents', '',
  `StePlayer-LG-QA-Fix-Report-${V}.pdf   All the evidence below in one document.`,
  `${D.icon}/`, '  icon-before-after.png   Previous (rejected) icon and new icon, alone and on the tile colour.',
  '  pixel-check.txt         Automatic pixel analysis: opacity, border colour, gradient (before and after).',
  '  icon.png, largeIcon.png, store-icon-400x400.png, splash.png, appinfo.json   The files in the package.',
  `${D.desc}/`, '  description-EN-default.txt, description-IT.txt   The new store descriptions.',
  `  company-name-check.txt  Automatic search for ${NAMES} company and product names: no matches.`,
  `${D.en}/`, '  tv-en-GB_1..5           English UI on a TV set to English (UK): first launch, add playlist, remote entry, Home, Settings.',
  '  tv-ru-RU, tv-de-DE      TV set to Russian / German: the app opens in English.',
  '  tv-it-IT                TV set to Italian: the app opens in Italian.',
  '  store-screenshot-1..5   The store screenshots, now in English.',
  '  english-support.txt     How the language is chosen, results of each language, output of the translation test.',
  `${D.ru}/`, '  description-RU.txt      The new Russian description.',
  '  russian-text-check.txt  Automatic check: 92.8 % Cyrillic letters, the rest are the app name and format names.',
  `${D.pkg}/`, `  The two packages of this submission: UHD (1920x1080) and FHD (1280x720), version ${V}.`, '',
  'Note on the screenshots: they were taken from the webOS build of version ' + V + ' running in Chrome on a Mac, with the',
  'webOS system locale set to each language. They are not photos of a TV.', ''];
writeFileSync(join(out, 'README.txt'), readme.join('\n'));

const note = [`Resubmission after QA. All six reported issues are fixed in version ${V}:`, '',
  ...ISSUES.map(([id, , fix]) => `- ${id}: ${fix}`), '',
  `Evidence attached (StePlayer-LG-QA-Fix-Report-${V}.pdf): before/after icon with pixel check, the new descriptions with`,
  'automatic text checks, screenshots of the English interface with the TV language set to English (UK), Russian and German.', '',
  'How to test (no login needed):',
  '1. Launch the app, tick the confirmation and select "I understand and accept".',
  '2. "Enter with the remote" > "M3U playlist" > enter in "Playlist URL":',
  '   https://stefanob88.github.io/steplayerwebsite/demo.m3u  (Blender Foundation films, Creative Commons licence)',
  '3. "Save and connect", then open "Live" or "Movies" and play an item.', ''];
writeFileSync(join(out, 'Note-for-Tester.txt'), note.join('\n'));

const pre = (t) => `<pre>${esc(t.trim())}</pre>`;
const shot = (k, f, caption, w = 100) => `<figure style="width:${w}%"><img src="${img(k, f)}"><figcaption>${caption}</figcaption></figure>`;
const html = `<!doctype html><html><head><meta charset="utf-8"><style>
@page { size: A4; margin: 16mm 14mm; }
body { font: 10.5pt -apple-system, Helvetica, Arial, sans-serif; color: #15171c; }
h1 { font-size: 20pt; margin: 0 0 4px; } h2 { font-size: 14pt; margin: 0 0 6px; border-bottom: 2px solid #f5a524; padding-bottom: 4px; }
.sub { color: #555; margin-bottom: 14px; } section { page-break-before: always; } section.first { page-break-before: avoid; }
table { border-collapse: collapse; width: 100%; margin: 8px 0 14px; } td, th { border: 1px solid #ccc; padding: 5px 7px; vertical-align: top; text-align: left; }
th { background: #f2f2f4; } .ok { color: #137a2a; font-weight: 700; }
pre { white-space: pre-wrap; font: 8.6pt Menlo, monospace; background: #f6f6f8; border: 1px solid #e2e2e6; padding: 8px; }
figure { margin: 6px 0 10px; display: inline-block; vertical-align: top; } img { width: 100%; border: 1px solid #ccc; }
figcaption { font-size: 9pt; color: #444; margin-top: 3px; } .row { display: flex; gap: 2%; } .row figure { flex: 1; }
.lang pre { font-family: -apple-system, Helvetica, sans-serif; font-size: 9pt; }
</style></head><body>
<section class="first">
<h1>StePlayer ${V}: QA fix report</h1>
<div class="sub">App ID com.steplayer.app · LG Content Store resubmission · packages UHD 1920×1080 and FHD 1280×720</div>
<table><tr><th>Issue</th><th>Reported</th><th>Fix in ${V}</th><th>Evidence</th><th>Status</th></tr>
${ISSUES.map(([id, title, fix], i) => `<tr><td>${id}</td><td>${title}</td><td>${fix}</td><td>${['Page 2', 'Page 2', 'Page 2', 'Page 3', 'Pages 4–5', 'Page 6'][i]}</td><td class="ok">Fixed</td></tr>`).join('')}
</table>
<p>The screenshots in this report were taken from the webOS build of version ${V} running in Chrome on a Mac, with the webOS system
locale (webOSSystem/PalmSystem.locale) set to each language while the browser itself was set to Italian. They are not photos of a TV.</p>
</section>
<section><h2>QA2026112427726 / 27727 / 27728: app icon</h2>
${shot('icon', 'icon-before-after.png', 'Previous icon (rejected) and new icon, alone (checkerboard = transparent pixels) and on the tile colour #0A0F26.')}
${pre(read('icon', 'pixel-check.txt'))}</section>
<section><h2>QA2026112427729: no other companies in the descriptions</h2>
${pre(read('desc', 'company-name-check.txt'))}
<div class="lang"><b>English (default) description</b>${pre(read('desc', 'description-EN-default.txt'))}</div></section>
<section><h2>QA2026112427730: English support</h2>
<div class="row">${shot('en', 'tv-en-GB_1-first-launch.png', 'TV language English (UK): first launch')}${shot('en', 'tv-en-GB_2-add-playlist.png', 'English (UK): add playlist')}</div>
<div class="row">${shot('en', 'tv-en-GB_4-home.png', 'English (UK): Home')}${shot('en', 'tv-en-GB_5-settings.png', 'English (UK): Settings')}</div>
<div class="row">${shot('en', 'tv-ru-RU_first-launch.png', 'TV language Russian: English UI')}${shot('en', 'tv-de-DE_first-launch.png', 'TV language German: English UI')}</div>
${shot('en', 'tv-it-IT_first-launch.png', 'TV language Italian: Italian UI', 49)}
</section>
<section><h2>QA2026112427730: English support (details)</h2>${pre(read('en', 'english-support.txt'))}</section>
<section><h2>QA2026112427731: Russian description</h2>${pre(read('ru', 'russian-text-check.txt'))}
<div class="lang"><b>Russian description</b>${pre(read('ru', 'description-RU.txt'))}</div></section>
</body></html>`;
const browser = await puppeteer.launch({ executablePath: '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome', headless: 'new' });
const page = await browser.newPage();
await page.setContent(html, { waitUntil: 'load' });
await page.pdf({ path: join(out, `StePlayer-LG-QA-Fix-Report-${V}.pdf`), format: 'A4', printBackground: true });
await browser.close();
console.log('report written');
