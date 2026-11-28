// Third step: makes the evidence folder uploadable to the Seller Lounge (JPG, PNG, PDF, ZIP...; one file, 100 MB):
// every .txt / .json becomes a PDF with the same name, the .ipk packages leave the folder (they go in File Upload),
// then the folder is zipped (no macOS metadata) next to it.
//   node dev/proof/to-upload-formats.mjs <outdir>
import puppeteer from 'puppeteer-core';
import { execFileSync } from 'node:child_process';
import { readdirSync, readFileSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { basename, dirname, extname, join } from 'node:path';

const out = process.argv[2];
const ALLOWED = new Set(['.jpg', '.jpeg', '.png', '.pdf', '.doc', '.ppt', '.xls', '.xlsx', '.zip', '.mp4', '.avi', '.wmv', '.mpeg']);
const walk = (d) => readdirSync(d).flatMap((f) => (statSync(join(d, f)).isDirectory() ? walk(join(d, f)) : [join(d, f)]));
const pdfName = (f) => basename(f).replace(/\.(txt|json)$/, (m) => (m === '.json' ? '-json.pdf' : '.pdf'));
const esc = (t) => t.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');

for (const f of walk(out)) if (f.endsWith('.ipk')) rmSync(f);
for (const d of readdirSync(out)) if (statSync(join(out, d)).isDirectory() && readdirSync(join(out, d)).length === 0) rmSync(join(out, d), { recursive: true });

const browser = await puppeteer.launch({ executablePath: '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome', headless: 'new' });
const page = await browser.newPage();
for (const f of walk(out).filter((x) => /\.(txt|json)$/.test(x))) {
  let text = readFileSync(f, 'utf8');
  // References to the converted files and to the packages, as they are now.
  text = text.replace(/([\w.-]+)\.txt\b/g, '$1.pdf').replace(/splash\.png, appinfo\.json/g, 'splash.png, appinfo-json.pdf');
  if (basename(f) === 'README.txt') {
    text = text.replace(/^05_Packages[^\n]*\n[^\n]*\n/m, '')
      + '\nThe two packages of this submission (UHD 1920x1080 and FHD 1280x720, version 1.0.1) are uploaded in the File Upload section.\n';
  }
  await page.setContent(`<!doctype html><html><head><meta charset="utf-8"><style>@page{size:A4;margin:14mm}
    body{font:10pt -apple-system,Helvetica,sans-serif;color:#15171c} h1{font-size:12pt;margin:0 0 8px}
    pre{white-space:pre-wrap;word-break:break-word;font:9pt Menlo,monospace}</style></head>
    <body><h1>${esc(pdfName(f))}</h1><pre>${esc(text.trim())}</pre></body></html>`, { waitUntil: 'load' });
  await page.pdf({ path: join(dirname(f), pdfName(f)), format: 'A4' });
  rmSync(f);
}
await browser.close();

const bad = walk(out).filter((f) => !ALLOWED.has(extname(f).toLowerCase()));
if (bad.length) throw new Error('not allowed: ' + bad.join(', '));
const zip = join(dirname(out), basename(out) + '-1.0.1.zip');
rmSync(zip, { force: true });
execFileSync('zip', ['-r', '-X', '-q', zip, basename(out), '-x', '*.DS_Store'], { cwd: dirname(out) });
console.log(zip, Math.round(statSync(zip).size / 1024), 'KB');
