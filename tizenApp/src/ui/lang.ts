// Picks the app language once, before any other module runs (main.ts imports this file first, so module-level
// texts are already in the right language): Italian when the TV is set to Italian, English for every other
// language. LG requires English for apps published outside Italy.
// Development: `?lang=en` / `?lang=it` in the address forces a language in a desktop browser.
import { registerEnglish, setLanguage, type Lang } from '../core/util/i18n.ts';
import { ENGLISH_PARTS } from '../i18n/en/index.ts';

/* eslint-disable @typescript-eslint/no-explicit-any */
function tvLocale(): string {
  const w = window as any;
  try {
    const forced = /[?&]lang=(it|en)\b/.exec(location.search);
    if (forced) return forced[1];
  } catch { /* no location */ }
  // webOS: the menu language (PalmSystem / webOSSystem); Tizen and browsers: navigator.language.
  const sys = w.webOSSystem || w.PalmSystem;
  return String((sys && sys.locale) || navigator.language || (navigator as any).userLanguage || 'it');
}

function pick(): Lang {
  return /^it\b/i.test(tvLocale()) ? 'it' : 'en';
}

for (const part of ENGLISH_PARTS) registerEnglish(part);
const chosen = pick();
setLanguage(chosen);
try { document.documentElement.lang = chosen; } catch { /* no document */ }

// webOS tells a running app when the TV menu language changes: start again in the new language (the texts of the
// screens already built would otherwise stay in the old one). Nothing happens while the choice stays the same.
try {
  document.addEventListener('webOSLocaleChange', () => { if (pick() !== chosen) location.reload(); });
} catch { /* no document */ }
