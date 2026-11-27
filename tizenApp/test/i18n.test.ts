// Every text passed to t() must have an English entry, and no English entry may be left over.
import assert from 'node:assert/strict';
import { readdirSync, readFileSync, statSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { describe, test } from 'node:test';
import { registerEnglish, setLanguage, t } from '../src/core/util/i18n.ts';
import { ENGLISH_PARTS } from '../src/i18n/en/index.ts';

const src = join(dirname(fileURLToPath(import.meta.url)), '../src');

function files(dir: string): string[] {
  return readdirSync(dir).flatMap((name) => {
    const p = join(dir, name);
    if (statSync(p).isDirectory()) return name === 'i18n' ? [] : files(p);
    return p.endsWith('.ts') && !p.endsWith('util/i18n.ts') ? [p] : []; // i18n.ts only has examples in its comments
  });
}

/** First argument of every t(…) call: [key, file]. A key must be a plain literal (no `${…}`, no concatenation). */
function keys(): { key: string; file: string; dynamic: boolean }[] {
  const out: { key: string; file: string; dynamic: boolean }[] = [];
  const call = /(?<![\w.$])t\(\s*(?:'((?:\\.|[^'\\])*)'|"((?:\\.|[^"\\])*)"|`((?:\\.|[^`\\])*)`)\s*([,)+?:]?)/g;
  for (const file of files(src)) {
    const text = readFileSync(file, 'utf8');
    let m: RegExpExecArray | null;
    while ((m = call.exec(text))) {
      const raw = m[1] ?? m[2] ?? m[3] ?? '';
      const key = raw.replace(/\\(['"`\\n])/g, (_, c: string) => (c === 'n' ? '\n' : c));
      out.push({ key, file: file.slice(src.length + 1), dynamic: (m[3] !== undefined && /\$\{/.test(raw)) || m[4] === '+' });
    }
  }
  return out;
}

describe('i18n', () => {
  const english: { [k: string]: string } = Object.assign({}, ...ENGLISH_PARTS);
  const used = keys();

  test('keys are plain literals', () => {
    const bad = used.filter((k) => k.dynamic).map((k) => `${k.file}: ${k.key}`);
    assert.deepEqual(bad, [], 'use placeholders: t("{n} canali", { n })');
  });

  test('every text has an English entry', () => {
    const missing = [...new Set(used.filter((k) => !(k.key in english)).map((k) => `${k.file}: ${JSON.stringify(k.key)}`))];
    assert.deepEqual(missing, []);
  });

  test('no unused English entries', () => {
    const all = new Set(used.map((k) => k.key));
    assert.deepEqual(Object.keys(english).filter((k) => !all.has(k)), []);
  });

  test('placeholders match', () => {
    const names = (s: string) => (s.match(/\{\w+\}/g) || []).sort().join(',');
    const bad = Object.keys(english).filter((k) => names(k) !== names(english[k]));
    assert.deepEqual(bad, []);
  });

  test('t() translates and fills placeholders', () => {
    registerEnglish({ '{n} canali di prova': '{n} test channels' });
    assert.equal(t('{n} canali di prova', { n: 3 }), '3 canali di prova');
    setLanguage('en');
    assert.equal(t('{n} canali di prova', { n: 3 }), '3 test channels');
    assert.equal(t('testo senza traduzione'), 'testo senza traduzione');
    setLanguage('it');
  });
});
