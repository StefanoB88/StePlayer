// Picks the app language once, before any other module runs (main.ts imports this file first, so module-level
// texts are already in the right language): the language chosen in Settings > Language when there is one, otherwise
// Italian when the TV is set to Italian and English for every other language. LG requires English for apps published
// outside Italy.
// Development: `?lang=en` / `?lang=it` in the address forces a language in a desktop browser.
import { registerEnglish, setLanguage, type Lang } from '../core/util/i18n.ts';
import { ENGLISH_PARTS } from '../i18n/en/index.ts';

/* eslint-disable @typescript-eslint/no-explicit-any */
const CHOICE_KEY = 'steplayer.lang';

/** Development only: `?lang=en` / `?lang=it` in the address. */
function forced(): Lang | null {
  try {
    const m = /[?&]lang=(it|en)\b/.exec(location.search);
    return m ? (m[1] as Lang) : null;
  } catch { return null; }
}

/** The language picked in Settings > Language, or null while the app follows the TV. */
export function languageChoice(): Lang | null {
  try {
    const v = window.localStorage.getItem(CHOICE_KEY);
    return v === 'it' || v === 'en' ? v : null;
  } catch { return null; }
}

/** Settings > Language: a fixed language, or null to follow the TV again. The app starts again in that language. */
export function setLanguageChoice(v: Lang | null): void {
  try {
    if (v) window.localStorage.setItem(CHOICE_KEY, v); else window.localStorage.removeItem(CHOICE_KEY);
  } catch { /* storage disabled: the app keeps following the TV */ }
  if (pick() !== chosen) location.reload();
}

function tvLocale(): string {
  const w = window as any;
  // webOS: the menu language (PalmSystem / webOSSystem); Tizen and browsers: navigator.language.
  // Unknown language: English, the language every store expects from an app published in more than one country.
  const sys = w.webOSSystem || w.PalmSystem;
  return String((sys && sys.locale) || navigator.language || (navigator as any).userLanguage || 'en');
}

function pick(): Lang {
  return forced() || languageChoice() || (/^it\b/i.test(tvLocale()) ? 'it' : 'en');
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
