// Microsoft Store (Partner Center) images into ../store/microsoft/, from the brand (scripts/brand/brand.mjs) and the
// Windows app's screenshots (made first with: ./gradlew :desktopApp:uiShots -Pstore=1 -Pout=$PWD/store/microsoft/screenshots,
// fictional dev catalogue only). Headless Chrome via tizenApp's puppeteer-core.
//   node desktopApp/scripts/store-images.mjs
//
//   poster-art-720x1080.png, poster-art-1440x2160.png     9:16 Poster art
//   box-art-1080x1080.png, box-art-2160x2160.png          1:1 Box art
//   app-tile-icon-300x300.png, tile-150x150.png, tile-71x71.png
//   super-hero-art-1920x1080.png, super-hero-art-3840x2160.png    16:9, no product title
//   xbox-branded-key-art-584x800.png, xbox-titled-hero-art-1920x1080.png, xbox-featured-promo-square-1080x1080.png
import { createRequire } from 'node:module';
import { mkdirSync, readFileSync, readdirSync, statSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { COLORS, FONT, NAVY_BG, iconSvg } from '../../scripts/brand/brand.mjs';

const root = join(dirname(fileURLToPath(import.meta.url)), '../..');
const puppeteer = createRequire(join(root, 'tizenApp/package.json'))('puppeteer-core');
const out = join(root, 'store/microsoft');
const shots = join(out, 'screenshots');
mkdirSync(out, { recursive: true });

const browser = await puppeteer.launch({ executablePath: '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome', headless: 'new' });
const BASE_CSS = `*{margin:0;padding:0;box-sizing:border-box} body{font-family:${FONT};-webkit-font-smoothing:antialiased}`;
const GLOW_BG = NAVY_BG.replace(/;background-image:/, ';background-image:radial-gradient(60% 55% at 78% 88%, rgba(255,162,31,.20), transparent 70%),');

async function render(file, w, h, html, { scale = 1, transparent = false } = {}) {
  const p = await browser.newPage();
  await p.setViewport({ width: w, height: h, deviceScaleFactor: scale });
  await p.setContent(`<!doctype html><html><head><style>${BASE_CSS}</style></head><body style="width:${w}px;height:${h}px;overflow:hidden">${html}</body></html>`, { waitUntil: 'load' });
  await p.screenshot({ path: join(out, file), omitBackground: transparent, clip: { x: 0, y: 0, width: w, height: h } });
  await p.close();
}

const wordmark = (px) => `<div style="font:800 ${px}px/1 ${FONT};letter-spacing:-0.02em;color:${COLORS.text}">StePlayer</div>`;
const shot = (n) => readFileSync(join(shots, `screenshot-${n}-3840x2160.png`)).toString('base64');
const HOME = shot(1);
// Images that must not show the product title use the Movies screen (the Home bar shows "StePlayer").
const MOVIES = shot(3);
const MOVIE = shot(4);
const appWindow = (data, style) => `<div style="position:absolute;border-radius:2.2%/3.9%;overflow:hidden;box-shadow:0 40px 120px rgba(0,0,0,.6),0 0 0 2px rgba(255,255,255,.08);${style}">
  <img src="data:image/png;base64,${data}" style="width:100%;height:100%;display:block"></div>`;

const poster = `<div style="width:720px;height:1080px;${GLOW_BG};display:flex;flex-direction:column;align-items:center;justify-content:center;gap:56px">
  ${iconSvg(300, { rounded: true })}${wordmark(104)}</div>`;
await render('poster-art-720x1080.png', 720, 1080, poster);
await render('poster-art-1440x2160.png', 720, 1080, poster, { scale: 2 });

const box = `<div style="width:1080px;height:1080px;${GLOW_BG};display:flex;flex-direction:column;align-items:center;justify-content:center;gap:60px">
  ${iconSvg(440, { rounded: true })}${wordmark(130)}</div>`;
await render('box-art-1080x1080.png', 1080, 1080, box);
await render('box-art-2160x2160.png', 1080, 1080, box, { scale: 2 });

for (const s of [300, 150, 71]) {
  await render(s === 300 ? 'app-tile-icon-300x300.png' : `tile-${s}x${s}.png`, s, s, iconSvg(s, { rounded: true }), { transparent: true });
}

// No product title: the app on a tilted window; the left side stays calm for the Store's own title.
const hero = `<div style="width:1920px;height:1080px;position:relative;overflow:hidden;${GLOW_BG}">
  ${appWindow(MOVIES, 'left:760px;top:170px;width:1400px;height:788px;transform:perspective(2400px) rotateY(-14deg);transform-origin:left center')}
  <div style="position:absolute;inset:0;background:linear-gradient(90deg,${COLORS.navy} 0%,rgba(10,15,38,.80) 34%,rgba(10,15,38,0) 60%)"></div>
  <div style="position:absolute;left:240px;top:390px;opacity:.9">${iconSvg(300, { background: false })}</div>
</div>`;
await render('super-hero-art-1920x1080.png', 1920, 1080, hero);
await render('super-hero-art-3840x2160.png', 1920, 1080, hero, { scale: 2 });

await render('xbox-branded-key-art-584x800.png', 584, 800, `<div style="width:584px;height:800px;position:relative;overflow:hidden;${GLOW_BG}">
  <div style="position:absolute;left:0;right:0;top:150px;display:flex;flex-direction:column;align-items:center;gap:36px">
    ${iconSvg(220, { rounded: true })}${wordmark(84)}</div>
  ${appWindow(MOVIE, 'left:60px;top:560px;width:464px;height:261px')}
</div>`);

await render('xbox-titled-hero-art-1920x1080.png', 1920, 1080, `<div style="width:1920px;height:1080px;position:relative;overflow:hidden;${GLOW_BG}">
  ${appWindow(HOME, 'left:1080px;top:250px;width:1100px;height:619px;transform:perspective(2400px) rotateY(-14deg);transform-origin:left center')}
  <div style="position:absolute;inset:0;background:linear-gradient(90deg,${COLORS.navy} 0%,rgba(10,15,38,.80) 45%,rgba(10,15,38,0) 68%)"></div>
  <div style="position:absolute;left:120px;top:330px;display:flex;align-items:center;gap:44px">${iconSvg(200, { rounded: true })}${wordmark(136)}</div>
</div>`);

await render('xbox-featured-promo-square-1080x1080.png', 1080, 1080, `<div style="width:1080px;height:1080px;position:relative;overflow:hidden;${GLOW_BG}">
  ${appWindow(MOVIES, 'left:180px;top:500px;width:1100px;height:619px;transform:perspective(2400px) rotateY(-12deg);transform-origin:left center')}
  <div style="position:absolute;left:0;right:0;top:120px;display:flex;justify-content:center">${iconSvg(300, { background: false })}</div>
</div>`);

await browser.close();
for (const f of readdirSync(out).filter((f) => f.endsWith('.png')).sort()) {
  console.log(`${f.padEnd(44)} ${(statSync(join(out, f)).size / 1024).toFixed(0)} KB`);
}
