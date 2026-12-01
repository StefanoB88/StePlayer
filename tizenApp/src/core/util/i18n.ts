// User-visible text in two languages. The Italian text is the key (gettext style): `t('Impostazioni')` returns it
// unchanged in Italian and its entry from the English dictionary in English. Placeholders: `t('{n} canali', { n })`.
// Plurals: one call per form, `n === 1 ? t('{n} canale', { n }) : t('{n} canali', { n })` (the key must be the
// literal first argument: test/i18n.test.ts does not see keys chosen inside the call).
//
// The language is Italian until `setLanguage` is called. The TV app calls it first thing (src/ui/lang.ts: Italian
// when the TV is set to Italian, English otherwise); the Fire TV app (vegaApp) and the tests never do, so the core
// keeps answering in Italian there. test/i18n.test.ts checks that every `t('…')` key has an English entry.

export type Lang = 'it' | 'en';

let lang: Lang = 'it';
const EN: { [italian: string]: string } = Object.create(null);
/** Device-specific wording (Windows app: "computer" instead of "televisore"), in both languages. */
const OVERRIDES: { [italian: string]: { it: string; en: string } } = Object.create(null);

export function setLanguage(l: Lang): void { lang = l; }
export function language(): Lang { return lang; }

/** Adds entries to the English dictionary (Italian text → English text). */
export function registerEnglish(entries: { [italian: string]: string }): void {
  for (const key of Object.keys(entries)) EN[key] = entries[key];
}

/** Replaces the text shown for some keys on this device (the keys stay the same, so the tests still see them). */
export function overrideTexts(entries: { [italian: string]: { it: string; en: string } }): void {
  for (const key of Object.keys(entries)) OVERRIDES[key] = entries[key];
}

export function t(text: string, params?: { [name: string]: string | number }): string {
  let s = text;
  const o = OVERRIDES[text];
  if (o !== undefined) s = o[lang];
  else if (lang === 'en') {
    const en = EN[text];
    if (en !== undefined) s = en;
  }
  if (!params) return s;
  return s.replace(/\{(\w+)\}/g, (whole, name: string) => (name in params ? String(params[name]) : whole));
}
