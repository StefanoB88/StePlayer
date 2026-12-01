// Windows app: the TV texts that name the device or the remote, worded for a computer. Imported first by
// src/desktop.ts, before any screen module builds its texts.
import { overrideTexts } from './core/util/i18n.ts';

overrideTexts({
  'Inserisci con il telecomando': { it: 'Inserisci con la tastiera', en: 'Enter with the keyboard' },
  'Tutti i dati restano su questo televisore. Nessun account, nessun tracciamento.': {
    it: 'Tutti i dati restano su questo computer. Nessun account, nessun tracciamento.',
    en: 'All data stays on this computer. No account, no tracking.',
  },
  'StePlayer non raccoglie alcun dato. Liste, preferiti e cronologia restano solo su questo televisore.': {
    it: 'StePlayer non raccoglie alcun dato. Liste, preferiti e cronologia restano solo su questo computer.',
    en: 'StePlayer collects no data. Playlists, favorites and history stay only on this computer.',
  },
  'Connessione assente: controlla la rete del televisore. StePlayer riprende da solo quando torna.': {
    it: 'Connessione assente: controlla la rete del computer. StePlayer riprende da solo quando torna.',
    en: "No connection: check the computer's network. StePlayer will resume on its own when it's back.",
  },
  '2. Tieni telefono e televisore sulla stessa rete Wi-Fi': {
    it: '2. Tieni telefono e computer sulla stessa rete',
    en: '2. Keep your phone and computer on the same network',
  },
});
