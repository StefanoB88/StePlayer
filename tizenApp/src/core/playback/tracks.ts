// Port of playback/Tracks.kt.
import type { PlayerSettings, TrackInfo } from '../api.ts';
import { t } from '../util/i18n.ts';

export type TrackRole = 'MAIN' | 'SDH' | 'COMMENTARY' | 'DESCRIPTION';

/**
 * A language name, written `(t) => t('Italiano')`: called with the translation function it gives the name to show
 * (Italian or English), called with `italian` it gives the Italian name itself, which is also an alias to recognise
 * in the streams whatever the app language.
 */
type Name = (t: (italianName: string) => string) => string;
const italian = (italianName: string): string => italianName;

/** ISO 639-1 code → name; every alias (ISO 639-2/B/T, English, Italian, native) → code. */
const NAMES = new Map<string, Name>();
const ALIASES = new Map<string, string>();
function add(code: string, name: Name, ...aliases: string[]): void {
  NAMES.set(code, name);
  ALIASES.set(code, code);
  ALIASES.set(name(italian).toLowerCase(), code);
  for (const a of aliases) ALIASES.set(a, code);
}
add('it', (t) => t('Italiano'), 'ita', 'italian');
add('en', (t) => t('Inglese'), 'eng', 'english');
add('es', (t) => t('Spagnolo'), 'spa', 'spanish', 'espanol', 'español', 'castellano', 'castilian');
add('fr', (t) => t('Francese'), 'fra', 'fre', 'french', 'francais', 'français');
add('de', (t) => t('Tedesco'), 'deu', 'ger', 'german', 'deutsch');
add('pt', (t) => t('Portoghese'), 'por', 'portuguese', 'portugues', 'português');
add('ru', (t) => t('Russo'), 'rus', 'russian', 'русский');
add('ar', (t) => t('Arabo'), 'ara', 'arabic', 'العربية');
add('tr', (t) => t('Turco'), 'tur', 'turkish', 'türkçe', 'turkce');
add('pl', (t) => t('Polacco'), 'pol', 'polish', 'polski');
add('ro', (t) => t('Rumeno'), 'ron', 'rum', 'romanian', 'română', 'romana');
add('sq', (t) => t('Albanese'), 'sqi', 'alb', 'albanian', 'shqip');
add('nl', (t) => t('Olandese'), 'nld', 'dut', 'dutch', 'nederlands', 'flemish');
add('el', (t) => t('Greco'), 'ell', 'gre', 'greek', 'ελληνικά');
add('zh', (t) => t('Cinese'), 'zho', 'chi', 'chinese', 'mandarin', 'cantonese', '中文');
add('ja', (t) => t('Giapponese'), 'jpn', 'japanese', '日本語');
add('ko', (t) => t('Coreano'), 'kor', 'korean', '한국어');
add('hi', (t) => t('Hindi'), 'hin');
add('uk', (t) => t('Ucraino'), 'ukr', 'ukrainian', 'українська');
add('sv', (t) => t('Svedese'), 'swe', 'swedish', 'svenska');
add('no', (t) => t('Norvegese'), 'nor', 'nob', 'nno', 'nb', 'nn', 'norwegian', 'norsk');
add('da', (t) => t('Danese'), 'dan', 'danish', 'dansk');
add('fi', (t) => t('Finlandese'), 'fin', 'finnish', 'suomi');
add('cs', (t) => t('Ceco'), 'ces', 'cze', 'czech', 'čeština', 'cestina');
add('sk', (t) => t('Slovacco'), 'slk', 'slo', 'slovak', 'slovenčina');
add('sl', (t) => t('Sloveno'), 'slv', 'slovenian', 'slovene', 'slovenščina');
add('hr', (t) => t('Croato'), 'hrv', 'croatian', 'hrvatski');
add('sr', (t) => t('Serbo'), 'srp', 'serbian', 'srpski', 'српски');
add('bs', (t) => t('Bosniaco'), 'bos', 'bosnian', 'bosanski');
add('mk', (t) => t('Macedone'), 'mkd', 'mac', 'macedonian');
add('bg', (t) => t('Bulgaro'), 'bul', 'bulgarian', 'български');
add('hu', (t) => t('Ungherese'), 'hun', 'hungarian', 'magyar');
add('he', (t) => t('Ebraico'), 'heb', 'hebrew', 'iw', 'עברית');
add('fa', (t) => t('Persiano'), 'fas', 'per', 'persian', 'farsi');
add('ur', (t) => t('Urdu'), 'urd');
add('bn', (t) => t('Bengalese'), 'ben', 'bengali', 'bangla');
add('ta', (t) => t('Tamil'), 'tam');
add('te', (t) => t('Telugu'), 'tel');
add('pa', (t) => t('Punjabi'), 'pan');
add('th', (t) => t('Thailandese'), 'tha', 'thai');
add('vi', (t) => t('Vietnamita'), 'vie', 'vietnamese');
add('id', (t) => t('Indonesiano'), 'ind', 'indonesian', 'bahasa');
add('ms', (t) => t('Malese'), 'msa', 'may', 'malay');
add('tl', (t) => t('Filippino'), 'tgl', 'fil', 'filipino', 'tagalog');
add('ca', (t) => t('Catalano'), 'cat', 'catalan', 'català');
add('eu', (t) => t('Basco'), 'eus', 'baq', 'basque', 'euskara');
add('gl', (t) => t('Galiziano'), 'glg', 'galician');
add('et', (t) => t('Estone'), 'est', 'estonian');
add('lv', (t) => t('Lettone'), 'lav', 'latvian');
add('lt', (t) => t('Lituano'), 'lit', 'lithuanian');
add('is', (t) => t('Islandese'), 'isl', 'ice', 'icelandic');
add('ga', (t) => t('Irlandese'), 'gle', 'irish');
add('cy', (t) => t('Gallese'), 'cym', 'wel', 'welsh');
add('hy', (t) => t('Armeno'), 'hye', 'arm', 'armenian');
add('ka', (t) => t('Georgiano'), 'kat', 'geo', 'georgian');
add('az', (t) => t('Azero'), 'aze', 'azerbaijani');
add('kk', (t) => t('Kazako'), 'kaz', 'kazakh');
add('ku', (t) => t('Curdo'), 'kur', 'kurdish');
add('so', (t) => t('Somalo'), 'som', 'somali');
add('sw', (t) => t('Swahili'), 'swa', 'swahili');
add('am', (t) => t('Amarico'), 'amh', 'amharic');
add('la', (t) => t('Latino'), 'lat', 'latin');

const ROLE_WORDS: [TrackRole, string[]][] = [
  ['SDH', ['sdh', 'cc', 'non udenti', 'hearing', 'hoh', 'audiolesi']],
  ['COMMENTARY', ['commento', 'commentary', 'director', 'regista']],
  ['DESCRIPTION', ['audiodescrizione', 'audio description', 'descriptive', 'descrizione', 'ad']],
];
// Letters, Unicode-aware without the `u` flag's \p{L} (Chromium 56 lacks property escapes).
const LETTERS = /[A-Za-zÀ-ɏͰ-ϿЀ-ӿ֐-ۿ぀-ヿ一-鿿가-힯]+/g;
const NOT_LETTER = '[^A-Za-z\\u00C0-\\u024F\\u0370-\\u03FF\\u0400-\\u04FF]';

function escapeRe(s: string): string { return s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&'); }

export const Tracks = {
  /** Normalises "ITA", "it-IT", "Italian" → "it"; unknown 3-letter codes stay ("tgk"). Null for unknown/undetermined. */
  normalize(tag: string | null | undefined): string | null {
    if (tag == null) return null;
    const t = tag.trim().toLowerCase();
    if (t === '' || t === 'und' || t === 'unknown' || t === 'mul' || t === 'zxx') return null;
    const base = t.split('-')[0].split('_')[0];
    return ALIASES.get(t) ?? ALIASES.get(base) ?? ((base.length === 2 || base.length === 3) && /^[a-z]+$/.test(base) ? base : null);
  },

  /** The track's language: its tag, or — when the stream has none — read from its name ("Track 1 - [Italian]", "ITA AC3"). */
  languageOf(track: TrackInfo): string | null {
    const fromTag = Tracks.normalize(track.language);
    if (fromTag != null) return fromTag;
    const label = track.label != null ? track.label.trim() : '';
    if (label === '') return null;
    const whole = ALIASES.get(label.toLowerCase());
    if (whole != null) return whole;
    // Inside a longer name only full language names or codes in capitals count ("per", "cat" are ordinary words).
    const words = label.match(LETTERS) || [];
    for (const w of words) {
      const code = ALIASES.get(w.toLowerCase());
      if (code != null && (w.length >= 4 || (w.length >= 2 && w.length <= 3 && w === w.toUpperCase()))) return code;
    }
    return null;
  },

  roleOf(track: TrackInfo): TrackRole {
    const label = ` ${(track.label || '').toLowerCase()} `;
    for (const [role, words] of ROLE_WORDS) {
      if (words.some((w) => new RegExp(NOT_LETTER + escapeRe(w) + NOT_LETTER).test(label))) return role;
    }
    return 'MAIN';
  },

  /** "Italiano · 5.1", "Inglese · non udenti", "Inglese · forzati", "Traccia 2" (in English: "Italian · 5.1", "English · SDH"…). */
  displayName(track: TrackInfo, index: number): string {
    const code = Tracks.languageOf(track);
    const name = code != null ? NAMES.get(code) : undefined;
    const lang = code != null ? (name ? name(t) : code.toUpperCase()) : null;
    const base = lang ?? (track.label != null && track.label.trim() !== '' ? track.label.trim() : t('Traccia {n}', { n: index + 1 }));
    const extra: string[] = [];
    if (track.channelCount === 6) extra.push('5.1');
    else if (track.channelCount === 8) extra.push('7.1');
    else if (track.channelCount === 2) extra.push('Stereo');
    else if (track.channelCount === 1) extra.push('Mono');
    const role = Tracks.roleOf(track);
    if (role === 'SDH') extra.push(t('non udenti'));
    else if (role === 'COMMENTARY') extra.push(t('commento'));
    else if (role === 'DESCRIPTION') extra.push(t('audiodescrizione'));
    if (track.isForced) extra.push(t('forzati'));
    return extra.length === 0 ? base : `${base} · ${extra.join(' · ')}`;
  },

  /**
   * One entry per language (and per forced / non udenti / commento variant), keeping every language. Among duplicates
   * the track in use wins, then the default, then more channels. Unknown-language tracks all stay (except identical names).
   */
  distinct(tracks: TrackInfo[], selectedId: string | null = null): TrackInfo[] {
    const order: string[] = [];
    const groups = new Map<string, TrackInfo[]>();
    tracks.forEach((t, i) => {
      const lang = Tracks.languageOf(t);
      const key = lang != null ? `lang:${lang}:${t.isForced}:${Tracks.roleOf(t)}`
        : t.label != null && t.label.trim() !== '' ? `label:${t.label.trim().toLowerCase()}:${t.isForced}` : `index:${i}`;
      if (!groups.has(key)) { groups.set(key, []); order.push(key); }
      groups.get(key)!.push(t);
    });
    return order.map((key) => {
      const g = groups.get(key)!;
      const sel = g.filter((t) => t.id === selectedId)[0];
      if (sel) return sel;
      let best = g[0];
      for (const t of g) {
        if (Number(t.isDefault) > Number(best.isDefault) || (t.isDefault === best.isDefault && t.channelCount > best.channelCount)) best = t;
      }
      return best;
    });
  },

  audioPriority(settings: PlayerSettings, deviceLanguages: string[]): string[] {
    const src = settings.preferredAudioLanguages.length > 0 ? settings.preferredAudioLanguages : deviceLanguages;
    const out: string[] = [];
    for (const l of src) {
      const n = Tracks.normalize(l);
      if (n != null && out.indexOf(n) < 0) out.push(n);
    }
    return out;
  },

  pickAudio(tracks: TrackInfo[], settings: PlayerSettings, deviceLanguages: string[]): TrackInfo | null {
    if (tracks.length === 0) return null;
    const mainOnly = tracks.filter((t) => Tracks.roleOf(t) === 'MAIN');
    const main = mainOnly.length > 0 ? mainOnly : tracks;
    for (const lang of Tracks.audioPriority(settings, deviceLanguages)) {
      const matches = main.filter((t) => Tracks.languageOf(t) === lang);
      if (matches.length > 0) return matches.filter((t) => t.isDefault)[0] ?? matches[0];
    }
    return main.filter((t) => t.isDefault)[0] ?? main[0];
  },

  /**
   * OFF → none. ALWAYS → subtitles in the user's language; otherwise the stream's default, then the first full ones.
   * AUTO → user's language only when the audio is in another language; forced subtitles always when present.
   */
  pickSubtitle(tracks: TrackInfo[], settings: PlayerSettings, deviceLanguages: string[], audioLanguage: string | null): TrackInfo | null {
    if (settings.subtitleMode === 'OFF' || tracks.length === 0) return null;
    let userLang = Tracks.normalize(settings.preferredSubtitleLanguage);
    if (userLang == null) {
      for (const l of deviceLanguages) {
        const n = Tracks.normalize(l);
        if (n != null) { userLang = n; break; }
      }
    }
    const audioLang = Tracks.normalize(audioLanguage);
    const fullTracks = tracks.filter((t) => !t.isForced);
    const full = fullTracks.filter((t) => Tracks.languageOf(t) === userLang)
      .sort((a, b) => (Tracks.roleOf(a) === 'MAIN' ? 0 : 1) - (Tracks.roleOf(b) === 'MAIN' ? 0 : 1));
    const forced = tracks.filter((t) => t.isForced && (Tracks.languageOf(t) === audioLang || Tracks.languageOf(t) === userLang))[0] ?? null;
    if (settings.subtitleMode === 'ALWAYS') return full[0] ?? forced ?? fullTracks.filter((t) => t.isDefault)[0] ?? fullTracks[0] ?? null;
    // AUTO
    return audioLang != null && userLang != null && audioLang !== userLang ? (full[0] ?? forced) : forced;
  },
};
