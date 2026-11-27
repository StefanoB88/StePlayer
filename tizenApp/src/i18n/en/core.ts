// English texts (core). Key = the Italian text passed to t() in the code, value = English. See src/core/util/i18n.ts.
export const EN_CORE: { [italian: string]: string } = {
  // ---- playback errors (core/playback/playbackErrors.ts)
  'Accesso negato': 'Access denied',
  'Il server non accetta più le credenziali. Controlla username e password nelle impostazioni.':
    'The server no longer accepts these credentials. Check the username and password in Settings.',
  'Contenuto non disponibile': 'Content unavailable',
  'Il provider non trova questo contenuto. Prova ad aggiornare la lista.':
    "The provider can't find this content. Try refreshing the playlist.",
  'Problema del provider': 'Provider problem',
  'Il server del provider non risponde correttamente ({code}).': "The provider's server is not responding correctly ({code}).",
  'Troppe connessioni': 'Too many connections',
  'Il provider ha rifiutato la connessione: hai raggiunto il limite di connessioni e risulta già in uso (su questo o un altro dispositivo). Il server può impiegare qualche secondo a liberarla: riprovo automaticamente.':
    'The provider refused the connection: you have reached your connection limit and every connection is in use (on this or another device). The server may take a few seconds to free one: retrying automatically.',
  'Il provider ha rifiutato la connessione: il tuo abbonamento consente {n} connessione e risulta già in uso (su questo o un altro dispositivo). Il server può impiegare qualche secondo a liberarla: riprovo automaticamente.':
    'The provider refused the connection: your subscription allows {n} connection and it is already in use (on this or another device). The server may take a few seconds to free it: retrying automatically.',
  'Il provider ha rifiutato la connessione: il tuo abbonamento consente {n} connessioni e risulta già in uso (su questo o un altro dispositivo). Il server può impiegare qualche secondo a liberarla: riprovo automaticamente.':
    'The provider refused the connection: your subscription allows {n} connections and they are all in use (on this or another device). The server may take a few seconds to free one: retrying automatically.',
  'Connessione assente': 'No connection',
  'Controlla la connessione a Internet. Riprovo appena torna disponibile.':
    'Check your Internet connection. Playback will retry as soon as it is back.',
  'Il server non risponde': 'The server is not responding',
  'Il provider è lento a rispondere. Riprovo automaticamente.': 'The provider is slow to respond. Retrying automatically.',
  'Riproduzione bloccata': 'Playback stalled',
  'Lo stream si è fermato. Riconnessione in corso…': 'The stream stopped. Reconnecting…',
  'Formato non supportato': 'Unsupported format',
  'Questo dispositivo non riesce a riprodurre il formato .{ext}.': "This device can't play the .{ext} format.",
  'Questo dispositivo non riesce a riprodurre il formato.': "This device can't play this format.",
  'Abbonamento scaduto': 'Subscription expired',
  'Il tuo abbonamento risulta scaduto o disattivato dal provider.': 'Your subscription has expired or was disabled by the provider.',
  'Impossibile riprodurre': 'Playback failed',
  'Si è verificato un errore ({detail}). Riprova tra poco.': 'An error occurred ({detail}). Try again shortly.',
  'Si è verificato un errore. Riprova tra poco.': 'An error occurred. Try again shortly.',
  // Buffer profile shown in the player's statistics
  'Normale': 'Normal',
  'Grande': 'Large',

  // ---- provider, playlist and TV guide requests (core/net/networkErrors.ts, core/xtream/client.ts)
  // The three subjects start a sentence ("{server} is not responding") or, with a lower-case initial, sit inside one.
  'Il server del provider': "The provider's server",
  'Il server della lista': 'The playlist server',
  'Il server della guida TV': 'The TV guide server',
  'Il dispositivo non è connesso a Internet. Controlla il Wi-Fi o la rete dati e riprova.':
    'This device is not connected to the Internet. Check your Wi-Fi or network connection and try again.',
  '{server} non risponde (tempo scaduto): potrebbe essere sovraccarico o offline. Riprova tra qualche minuto.':
    '{server} is not responding (timed out): it may be overloaded or offline. Try again in a few minutes.',
  'La connessione con {server} si è interrotta. Riprova.': 'The connection to {server} was interrupted. Try again.',
  "Impossibile contattare {server} («{host}»): l'indirizzo potrebbe essere sbagliato, il server spento o la connessione assente.":
    'Could not reach {server} (“{host}”): the address may be wrong, the server may be down, or there may be no connection.',
  'Username o password non validi.': 'Invalid username or password.',
  "Accesso negato (errore {code}): il link della lista non è più valido o l'abbonamento è scaduto.":
    'Access denied (error {code}): the playlist link is no longer valid or the subscription has expired.',
  "Accesso negato (errore {code}): il link della guida TV non è più valido o l'abbonamento è scaduto.":
    'Access denied (error {code}): the TV guide link is no longer valid or the subscription has expired.',
  "Il server risponde, ma l'indirizzo non è quello giusto (errore {code}). Controlla indirizzo e porta.":
    'The server responds, but this is not the right address (error {code}). Check the address and port.',
  'La lista non si trova più a questo indirizzo (errore {code}): il link è sbagliato o scaduto.':
    'The playlist is no longer at this address (error {code}): the link is wrong or has expired.',
  'La guida TV non si trova più a questo indirizzo (errore {code}).': 'The TV guide is no longer at this address (error {code}).',
  '{server} rifiuta le richieste perché sono troppe (errore 429). Aspetta qualche minuto e riprova.':
    '{server} is rejecting requests because there are too many (error 429). Wait a few minutes and try again.',
  "{server} è temporaneamente fuori servizio (errore {code}). Non dipende dall'app né dalla tua rete: riprova più tardi.":
    '{server} is temporarily out of service (error {code}). This is not caused by the app or your network: try again later.',
  "{server} ha un problema interno (errore {code}). Non dipende dall'app né dalla tua rete: riprova più tardi.":
    '{server} has an internal problem (error {code}). This is not caused by the app or your network: try again later.',
  '{server} ha risposto con un errore inatteso (codice {code}). Riprova più tardi.':
    '{server} responded with an unexpected error (code {code}). Try again later.',
  'Il server ha inviato dati non validi ({action}). Riprova più tardi; se succede sempre, contatta il provider.':
    'The server sent invalid data ({action}). Try again later; if it keeps happening, contact your provider.',
  'Il server ha risposto, ma non come un server compatibile (API Xtream). Controlla indirizzo e porta.':
    'The server responded, but not like a compatible server. Check the address and port.',
  "L'abbonamento risulta scaduto. Rinnovalo presso il provider.": 'The subscription has expired. Renew it with your provider.',
  'Il server non risponde (tempo scaduto)': 'The server is not responding (timed out)',
  'Connessione al server non riuscita': 'Could not connect to the server',
  'Connessione interrotta durante il download': 'Connection interrupted during the download',

  // ---- playlists and sync (core/data)
  'Sincronizzazione non riuscita': 'Sync failed',
  'Username e password mancanti: modifica la lista e inseriscili.': 'Username and password are missing: edit the playlist and enter them.',
  'URL della lista mancante': 'The playlist URL is missing',
  'URL della lista non valido': 'Invalid playlist URL',
  'Senza categoria': 'Uncategorized',
  'Episodio': 'Episode',
  'Lista non trovata': 'Playlist not found',
  'Credenziali mancanti': 'Missing credentials',
  'Canale non trovato': 'Channel not found',
  'Film non trovato': 'Movie not found',
  'Episodio non trovato': 'Episode not found',
  'Questo canale non supporta il replay': 'This channel does not support replay',
  'Replay non disponibile per questo canale': 'Replay is not available for this channel',
  'Guida compressa non valida ({detail})': 'Invalid compressed TV guide ({detail})',
  'errore {code}': 'error {code}',

  // ---- local database (core/index.ts, core/data/db.ts)
  'Archivio locale non disponibile su questo dispositivo': 'Local storage is not available on this device',
  'Impossibile aprire il database': 'Could not open the database',
  "Database bloccato da un'altra scheda": 'Database blocked by another tab',
  'Errore del database': 'Database error',
  'Operazione sul database annullata': 'Database operation canceled',

  // ---- subscription expiry banner (core/reminders/expiryReminders.ts)
  "L'abbonamento «{name}» è scaduto.": 'The subscription “{name}” has expired.',
  "L'abbonamento «{name}» scade entro 24 ore.": 'The subscription “{name}” expires within 24 hours.',
  "L'abbonamento «{name}» scade tra {days} giorni.": 'The subscription “{name}” expires in {days} days.',

  // ---- pairing with the phone (core/pairing/phoneLink.ts)
  'Telefono': 'Phone',

  // ---- audio and subtitle tracks (core/playback/tracks.ts)
  'Traccia {n}': 'Track {n}',
  'non udenti': 'SDH',
  'commento': 'commentary',
  'audiodescrizione': 'audio description',
  'forzati': 'forced',
  // Language names
  'Italiano': 'Italian',
  'Inglese': 'English',
  'Spagnolo': 'Spanish',
  'Francese': 'French',
  'Tedesco': 'German',
  'Portoghese': 'Portuguese',
  'Russo': 'Russian',
  'Arabo': 'Arabic',
  'Turco': 'Turkish',
  'Polacco': 'Polish',
  'Rumeno': 'Romanian',
  'Albanese': 'Albanian',
  'Olandese': 'Dutch',
  'Greco': 'Greek',
  'Cinese': 'Chinese',
  'Giapponese': 'Japanese',
  'Coreano': 'Korean',
  'Hindi': 'Hindi',
  'Ucraino': 'Ukrainian',
  'Svedese': 'Swedish',
  'Norvegese': 'Norwegian',
  'Danese': 'Danish',
  'Finlandese': 'Finnish',
  'Ceco': 'Czech',
  'Slovacco': 'Slovak',
  'Sloveno': 'Slovenian',
  'Croato': 'Croatian',
  'Serbo': 'Serbian',
  'Bosniaco': 'Bosnian',
  'Macedone': 'Macedonian',
  'Bulgaro': 'Bulgarian',
  'Ungherese': 'Hungarian',
  'Ebraico': 'Hebrew',
  'Persiano': 'Persian',
  'Urdu': 'Urdu',
  'Bengalese': 'Bengali',
  'Tamil': 'Tamil',
  'Telugu': 'Telugu',
  'Punjabi': 'Punjabi',
  'Thailandese': 'Thai',
  'Vietnamita': 'Vietnamese',
  'Indonesiano': 'Indonesian',
  'Malese': 'Malay',
  'Filippino': 'Filipino',
  'Catalano': 'Catalan',
  'Basco': 'Basque',
  'Galiziano': 'Galician',
  'Estone': 'Estonian',
  'Lettone': 'Latvian',
  'Lituano': 'Lithuanian',
  'Islandese': 'Icelandic',
  'Irlandese': 'Irish',
  'Gallese': 'Welsh',
  'Armeno': 'Armenian',
  'Georgiano': 'Georgian',
  'Azero': 'Azerbaijani',
  'Kazako': 'Kazakh',
  'Curdo': 'Kurdish',
  'Somalo': 'Somali',
  'Swahili': 'Swahili',
  'Amarico': 'Amharic',
  'Latino': 'Latin',
  'Lista': 'Playlist',
};
