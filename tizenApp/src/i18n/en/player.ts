// English texts (player). Key = the Italian text passed to t() in the code, value = English. See src/core/util/i18n.ts.
// "Annulla" and "Chiudi" are in shell.ts (shared with the dialogs).
export const EN_PLAYER: { [italian: string]: string } = {
  // Controls (button tooltips, the row of named actions, programme line)
  'Indietro': 'Back',
  'Ultimo canale': 'Last channel',
  'Canali': 'Channels',
  'Velocità ({v})': 'Speed ({v})',
  'Episodi': 'Episodes',
  'Audio e sottotitoli': 'Audio & subtitles',
  'Altro': 'More',
  'Prossimo episodio': 'Next episode',
  'Audio': 'Audio',
  'Sottotitoli': 'Subtitles',
  'Formato': 'Aspect ratio',
  'Indietro 10 secondi': 'Back 10 seconds',
  'Avanti 10 secondi': 'Forward 10 seconds',
  'Nessuna informazione sul programma': 'No program information',
  'Dopo: {time}  {title}': 'Next: {time}  {title}',
  'Canale {n} non trovato': 'Channel {n} not found',

  // Aspect ratio
  'Adatta': 'Fit',
  'Riempi': 'Fill',
  'Zoom': 'Zoom',

  // Speed
  'Velocità': 'Speed',
  'Normale': 'Normal',
  'Questo televisore non può riprodurre a questa velocità': "This TV can't play at this speed",

  // Audio & subtitles menu
  'Audio: {name}': 'Audio: {name}',
  'Lingua sottotitoli: {name}': 'Subtitle language: {name}',
  'Disattivati': 'Off',
  'Nessun sottotitolo in questo contenuto': 'No subtitles for this content',
  'Dimensione: {value}': 'Size: {value}',
  'Dimensione': 'Size',
  'Colore: {value}': 'Color: {value}',
  'Colore': 'Color',
  'Bianco': 'White',
  'Giallo': 'Yellow',
  'Sfondo del testo: {value}': 'Text background: {value}',
  'Sfondo del testo': 'Text background',
  'Nessuno': 'None',
  'Semitrasparente': 'Semi-transparent',
  'Pieno': 'Solid',

  // "More" menu
  'Timer di spegnimento': 'Sleep timer',
  'Spegnimento alle {time}': 'Turns off at {time}',
  'Disattivato': 'Off',
  'Fine programma': 'End of program',
  'Statistiche: ON': 'Stats: ON',
  'Statistiche: OFF': 'Stats: OFF',
  'Perché si blocca?': 'Why does it freeze?',
  'I blocchi dipendono quasi sempre dalla rete o dal server del provider. Prova il buffer Grande nelle impostazioni, il cavo di rete al posto del Wi-Fi o un altro orario. Se succede con tutti i canali, il problema è del provider.':
    'Freezing is almost always caused by the network or the provider\'s server. Try the Large buffer in Settings, a network cable instead of Wi-Fi, or a different time of day. If it happens on every channel, the problem is on the provider\'s side.',

  // Errors and retry
  'Impossibile riprodurre il contenuto': 'Unable to play this content',
  'Riprova tra qualche istante.': 'Try again in a moment.',
  'Riprovo tra {s} s…': 'Retrying in {s} s…',
  'Riprova': 'Retry',
  'Buffer aumentato per ridurre i blocchi': 'Buffer increased to reduce freezing',

  // Next episode
  'Riproduci ora': 'Play now',
  'Prossimo episodio tra {s} s': 'Next episode in {s} s',

  // Still watching? / sleep timer
  'Stai ancora guardando?': 'Are you still watching?',
  'Continua a guardare': 'Continue watching',
  'Esci': 'Exit',
  'La riproduzione si fermerà tra {s} s per non tenere occupata la connessione.': 'Playback will stop in {s} s to free up the connection.',
  'Riproduzione interrotta per inattività': 'Playback stopped due to inactivity',
  'Spegnimento tra {s} s': 'Turning off in {s} s',
  'Timer di spegnimento terminato': 'Sleep timer ended',

  // Stats overlay
  'Motore': 'Engine',
  'webOS (lettore di sistema)': 'webOS (system player)',
  'HTML5 (sviluppo)': 'HTML5 (development)',
  'Risoluzione': 'Resolution',
  'Video': 'Video',
  'Stato': 'State',
  'Buffer': 'Buffer',
  'Fotogrammi': 'Frames',
  '{dropped} persi su {total}': '{dropped} dropped of {total}',
};
