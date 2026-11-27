// English texts (shell). Key = the Italian text passed to t() in the code, value = English. See src/core/util/i18n.ts.
export const EN_SHELL: { [italian: string]: string } = {
  // Navigation rail (shell.ts)
  'Cerca': 'Search',
  'Home': 'Home',
  'Live': 'Live',
  'Film': 'Movies',
  'Serie': 'Series',
  'Impostazioni': 'Settings',

  // Dialogs (components.ts); "Annulla" and "Chiudi" are also used by the player
  'Annulla': 'Cancel',
  'Chiudi': 'Close',
  'Azzera': 'Reset',

  // Opening an item from "Continue watching" / "Recent channels" (actions.ts)
  'Canale non trovato': 'Channel not found',
  'Film non trovato': 'Movie not found',
  'Serie non trovata': 'Series not found',
  'Episodio non trovato': 'Episode not found',
  'Impossibile aprire il contenuto': 'Unable to open this content',

  // Offline banner (tvsystem.ts) and start-up failure (main.ts)
  'Connessione assente: controlla la rete del televisore. StePlayer riprende da solo quando torna.':
    'No connection: check the TV\'s network. StePlayer will resume on its own when it\'s back.',
  'Impossibile avviare StePlayer': 'Unable to start StePlayer',
};
