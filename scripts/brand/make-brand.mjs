// Renders every StePlayer icon and brand image from scripts/brand/brand.mjs with headless Chrome:
//   node scripts/brand/make-brand.mjs [ios] [android] [tizen] [webos] [web] [play] [appstore] [amazon]     (no argument = all)
// Outputs:
//   ios      iosApp/Resources/iOS AppIcon 1024, tvOS App Icon layers (400×240 @1x/@2x, 1280×768) and Top Shelf images
//   android  androidApp/src/main/res/drawable-xhdpi/tv_banner.png (Android TV banner, 320×180 dp)
//   tizen    tizenApp/static/icon.png (512×512)
//   webos    tizenApp/webos: LG launcher icons icon.png (80×80) and largeIcon.png (130×130), splash.png (1920×1080),
//            and store/lg/images/icon-400x400.png — all on the solid tile colour (no gradient), as LG requires
//   web      ~/steplayerwebsite/assets/icon.png (192) and favicon.png (64) — override with WEBSITE_DIR
//   play     store/google-play/icon-512.png, feature-graphic-1024x500.png and tv-banner-1280x720.png
//   amazon   store/amazon: icons 114×114 and 512×512, Fire TV app icon 1280×720, Fire TV background 1920×1080, promo image 1024×500
//   appstore store/app-store/artwork: product page header (5244×2950, 3840×1646) and search results image (3840×2560)
// The Android launcher icon is vector (res/drawable/ic_launcher_*.xml) and is not rendered here.
import { createRequire } from 'node:module';
import { mkdirSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { homedir } from 'node:os';
import { fileURLToPath } from 'node:url';
import { COLORS, FONT, NAVY_BG, iconSvg, lockup } from './brand.mjs';

const root = join(dirname(fileURLToPath(import.meta.url)), '../..');
const puppeteer = createRequire(join(root, 'tizenApp/package.json'))('puppeteer-core');
const want = new Set(process.argv.slice(2));
const all = want.size === 0;

const browser = await puppeteer.launch({ executablePath: '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome', headless: 'new' });

async function png(file, w, h, body, transparent = false) {
  mkdirSync(dirname(file), { recursive: true });
  const p = await browser.newPage();
  await p.setViewport({ width: w, height: h, deviceScaleFactor: 1 });
  await p.setContent(`<!doctype html><html><head><style>*{margin:0;padding:0}html,body{width:${w}px;height:${h}px;overflow:hidden}
    svg{display:block}</style></head><body>${body}</body></html>`, { waitUntil: 'load' });
  await p.screenshot({ path: file, omitBackground: transparent, clip: { x: 0, y: 0, width: w, height: h } });
  await p.close();
  console.log(`${w}×${h}  ${file.replace(root + '/', '')}`);
}
const full = (w, h, inner = '') => `<div style="width:${w}px;height:${h}px;${NAVY_BG}">${inner}</div>`;
/** Mark only, centred, on the navy background, scaled by the image height. */
const markOn = (w, h, scale) => full(w, h, `<div style="display:flex;align-items:center;justify-content:center;width:100%;height:100%">${iconSvg(Math.round(h * scale), { background: false })}</div>`);

if (all || want.has('ios')) {
  const A = join(root, 'iosApp/Resources/iOS/Assets.xcassets/AppIcon.appiconset');
  await png(join(A, 'icon-1024.png'), 1024, 1024, iconSvg(1024));
  const B = join(root, 'iosApp/Resources/tvOS/Assets.xcassets/App Icon & Top Shelf Image.brandassets');
  for (const [stack, sizes] of [['App Icon', [[400, 240, ''], [800, 480, '@2x']]], ['App Icon - App Store', [[1280, 768, '']]]]) {
    for (const [w, h, sfx] of sizes) {
      // Parallax: navy background layer, facets on a transparent front layer (kept inside the safe area).
      await png(join(B, `${stack}.imagestack/Back.imagestacklayer/Content.imageset/back${sfx}.png`), w, h, full(w, h));
      await png(join(B, `${stack}.imagestack/Front.imagestacklayer/Content.imageset/front${sfx}.png`), w, h,
        `<div style="display:flex;align-items:center;justify-content:center;width:${w}px;height:${h}px">${iconSvg(Math.round(h * 0.62), { background: false })}</div>`, true);
    }
  }
  for (const [name, w, h] of [['Top Shelf Image', 1920, 720], ['Top Shelf Image Wide', 2320, 720]]) {
    await png(join(B, `${name}.imageset/shelf.png`), w, h, full(w, h, lockup(h, { markScale: 0.34, textScale: 0.16 })));
    await png(join(B, `${name}.imageset/shelf@2x.png`), w * 2, h * 2, full(w * 2, h * 2, lockup(h * 2, { markScale: 0.34, textScale: 0.16 })));
  }
}

if (all || want.has('android')) {
  await png(join(root, 'androidApp/src/main/res/drawable-xhdpi/tv_banner.png'), 640, 360, full(640, 360, lockup(360, { markScale: 0.4, textScale: 0.19 })));
}

if (all || want.has('tizen')) {
  await png(join(root, 'tizenApp/static/icon.png'), 512, 512, iconSvg(512, { rounded: true }), true);
}

if (all || want.has('webos')) {
  const L = join(root, 'tizenApp/webos');
  // LG Content Store QA: icon background = one solid colour, the same as `iconColor` / `bgColor` in appinfo.json
  // (#0A0F26), no gradient, no transparent rounded corners. The splash is the same flat colour, so launcher tile,
  // icon and splash are one surface.
  await png(join(L, 'icon.png'), 80, 80, iconSvg(80, { solid: true }));
  await png(join(L, 'largeIcon.png'), 130, 130, iconSvg(130, { solid: true }));
  const flat = `<div style="width:1920px;height:1080px;background:${COLORS.navy}">${lockup(1080, { markScale: 0.22, textScale: 0.1, bareMark: true })}</div>`;
  await png(join(L, 'splash.png'), 1920, 1080, flat);
  await png(join(root, 'store/lg/images/icon-400x400.png'), 400, 400, iconSvg(400, { solid: true }));
}

if (all || want.has('web')) {
  const W = process.env.WEBSITE_DIR || join(homedir(), 'steplayerwebsite');
  await png(join(W, 'assets/icon.png'), 192, 192, iconSvg(192, { rounded: true }), true);
  await png(join(W, 'assets/favicon.png'), 64, 64, iconSvg(64, { rounded: true }), true);
}

if (all || want.has('play')) {
  const P = join(root, 'store/google-play');
  await png(join(P, 'icon-512.png'), 512, 512, iconSvg(512));
  // Android TV banner for the Play listing (the in-app banner is res/drawable-xhdpi/tv_banner.png).
  await png(join(P, 'tv-banner-1280x720.png'), 1280, 720, full(1280, 720, lockup(720, { markScale: 0.4, textScale: 0.19 })));
  await png(join(P, 'feature-graphic-1024x500.png'), 1024, 500, full(1024, 500, `
    <div style="display:flex;flex-direction:column;align-items:center;justify-content:center;height:100%;gap:22px">
      ${lockup(170, { markScale: 0.9, textScale: 0.5, gap: 0.14 }).replace('width:100%;height:100%', 'height:170px')}
      <div style="font:500 30px/1.2 ${FONT};color:${COLORS.gold};letter-spacing:.01em">Il lettore per le tue liste M3U</div>
    </div>`));
}

if (all || want.has('amazon')) {
  const Z = join(root, 'store/amazon');
  await png(join(Z, 'icon-114x114.png'), 114, 114, iconSvg(114, { rounded: true }), true);
  await png(join(Z, 'icon-512x512.png'), 512, 512, iconSvg(512, { rounded: true }), true);
  // Fire TV app icon (launcher tile): 1280×720, no transparency, logo and name centred.
  await png(join(Z, 'firetv-icon-1280x720.png'), 1280, 720, full(1280, 720, lockup(720, { markScale: 0.4, textScale: 0.19 })));
  // Fire TV background: shown behind the app details; the left part is covered by Amazon's text.
  await png(join(Z, 'firetv-background-1920x1080.png'), 1920, 1080, full(1920, 1080, `
    <div style="display:flex;justify-content:flex-end;align-items:center;height:100%;padding-right:160px">
      ${lockup(420, { markScale: 0.9, textScale: 0.42, gap: 0.12 }).replace('width:100%;height:100%', 'height:420px')}
    </div>`));
  await png(join(Z, 'promo-1024x500.png'), 1024, 500, full(1024, 500, `
    <div style="display:flex;flex-direction:column;align-items:center;justify-content:center;height:100%;gap:22px">
      ${lockup(170, { markScale: 0.9, textScale: 0.5, gap: 0.14 }).replace('width:100%;height:100%', 'height:170px')}
      <div style="font:500 30px/1.2 ${FONT};color:${COLORS.gold};letter-spacing:.01em">Il lettore per le tue liste M3U</div>
    </div>`));
}

if (all || want.has('appstore')) {
  // Optional App Store artwork (version page): product page header and search results image. Everything that
  // matters stays in the centre, because the App Store crops these to different shapes on each device.
  const S = join(root, 'store/app-store/artwork');
  const art = (w, h, tagline = true) => {
    // Logo height: the lockup (about 3.6 × its height wide) never takes more than ~55 % of the width or 30 % of the height.
    const lh = Math.round(Math.min(w * 0.15, h * 0.3));
    const deco = Math.round(h * 1.5); // large faded mark in the background, bleeding off the right edge
    return full(w, h, `
      <div style="position:relative;width:${w}px;height:${h}px;overflow:hidden">
        <div style="position:absolute;right:${-Math.round(deco * 0.32)}px;top:${Math.round((h - deco) / 2)}px;opacity:.05">${iconSvg(deco, { background: false })}</div>
        <div style="position:absolute;left:${-Math.round(deco * 0.42)}px;top:${Math.round((h - deco) / 2)}px;opacity:.03;transform:scaleX(-1)">${iconSvg(deco, { background: false })}</div>
        <div style="position:relative;display:flex;flex-direction:column;align-items:center;justify-content:center;height:100%;gap:${Math.round(lh * 0.16)}px">
          ${lockup(lh, { markScale: 0.9, textScale: 0.5, gap: 0.14 }).replace('width:100%;height:100%', `height:${lh}px`)}
          ${tagline ? `<div style="font:500 ${Math.round(lh * 0.17)}px/1.2 ${FONT};color:${COLORS.gold};letter-spacing:.01em">Il lettore per le tue liste M3U</div>` : ''}
        </div>
      </div>`);
  };
  await png(join(S, 'header-5244x2950.png'), 5244, 2950, art(5244, 2950));
  await png(join(S, 'header-3840x1646.png'), 3840, 1646, art(3840, 1646));
  await png(join(S, 'search-3840x2560.png'), 3840, 2560, art(3840, 2560));
}

await browser.close();
