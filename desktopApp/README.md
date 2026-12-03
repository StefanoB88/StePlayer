# StePlayer per Windows

App desktop nativa per Windows 10/11 (x64) in **Kotlin + Compose Multiplatform**, con il modulo `shared` delle app
Android e iOS (stessa logica: server, M3U, EPG, database, ricerca) e le schermate dell'app Android adattate a mouse e
tastiera. Player **libVLC** con decodifica hardware.

## Struttura
| Cartella | Contenuto |
| --- | --- |
| `src/main/kotlin/com/steplayer/desktop/` | `Main.kt` (finestra, zoom, tasto Indietro), `WindowsFullscreen.kt` (schermo intero), `DesktopPlatform.kt` (database, credenziali, rete) |
| `src/main/kotlin/com/steplayer/app/ui/` | Schermate portate da `androidApp` (stessi package): home, live, guida TV, film, serie, ricerca, impostazioni, download |
| `src/main/kotlin/com/steplayer/app/platform/` | Sostituti delle API Android usate dalle schermate (testi, toast, Indietro, dimensioni finestra) |
| `src/main/kotlin/com/steplayer/app/player/` | Player: `PlayerController` (dal controller Android), `PlayerUi`, `VideoSurface`, tasti, volume |
| `src/main/kotlin/com/steplayer/app/player/vlc/` | Collegamento JNA a libVLC 3 scritto qui (nessun wrapper GPL) |
| `src/main/strings-desktop.xml` | Testi diversi da Android (Windows al posto di Android/telecomando) |
| `src/dev/` | Strumenti di sviluppo, fuori dal pacchetto: prova di libVLC, schermate senza finestra, prove dei clic del mouse e dello schermo intero |
| `packaging/` | Manifest e script dell'MSIX per lo Store, download di libVLC |

I testi vengono da `androidApp/src/main/res/values/strings.xml` (task `generateStrings`): una modifica lì vale per
Android e Windows.

## Player
- **libVLC 3** (LGPL 2.1) caricato dinamicamente da `resources/windows-x64/vlc` (scaricato da `packaging/fetch-vlc.ps1`).
  Riproduce HLS, MPEG-TS, MP4, MKV, AVI con audio AC-3/E-AC-3/DTS, sottotitoli e cambio traccia.
- **Hardware**: decodifica sulla GPU con Direct3D 11 (DXVA); il fotogramma viene scritto direttamente nella memoria di
  Skia e disegnato dalla GPU (Direct3D 12) a ogni refresh dello schermo, con filtro bicubico. Impostazioni → Decoder
  → Software per i rari casi di driver problematici.
- **Schermo intero vero** (senza barra del titolo né bordi, sopra la barra delle applicazioni): F11, Alt+Invio, doppio
  clic sul video, tasto F o il pulsante nei controlli. Il player si riapre in schermo intero se l'ultima volta lo era.
  È la finestra stessa, senza cornice, grande come il monitor (`WindowsFullscreen.kt`), non la modalità esclusiva di
  Java: quella lasciava la barra del titolo e riduceva l'app a icona appena si usava un'altra finestra.
- **Uscire dallo schermo intero** non deve mai essere un problema: Esc (da qualunque schermata; se c'è un menu, un
  pannello o l'elenco canali aperto, il primo Esc chiude quello), F11 e Alt+Invio (sempre, subito), doppio clic, tasto
  F, il pulsante nei controlli del player, il tasto laterale del mouse, oppure il pulsante «Esci da schermo intero» che
  compare in alto al centro muovendo il mouse; entrando viene mostrato per qualche secondo «Premi Esc o F11 per uscire».
  All'uscita la finestra torna esattamente dov'era (ingrandita se lo era).
- **Tasti nel player**: Spazio/K play-pausa · ←/→ ∓10 s (Maiusc ∓60 s) · ↑/↓ volume · M muto · F schermo intero ·
  PagSu/PagGiù o +/− canale · numeri: numero del canale · Backspace ultimo canale · C elenco canali · A audio ·
  S sottotitoli · I info · Ctrl+I statistiche · Esc esce dallo schermo intero, poi dal player.
- **Mouse**: clic mostra/nasconde i controlli, rotellina = volume, il puntatore sparisce con i controlli.
- Ovunque: **Ctrl +/− /0** zoom dell'interfaccia (per guardare da lontano), Esc o il tasto laterale del mouse = Indietro.

## Dati
- Database, cache delle immagini e credenziali in `%LOCALAPPDATA%\StePlayer`; download in `Video\StePlayer`.
- Password e URL con token cifrati con **DPAPI** (legati all'utente di Windows), mai nel database.

## Build
Requisiti: JDK 21 (va bene la JBR di Android Studio).
```sh
./gradlew :desktopApp:run                       # avvia l'app (serve libVLC: VLC installato o STEPLAYER_VLC=<cartella con libvlc>)
./gradlew :desktopApp:createReleaseDistributable # app pronta (su Windows: StePlayer.exe + runtime)
./gradlew :desktopApp:packageReleaseMsi          # installer MSI (solo su Windows)
pwsh desktopApp/packaging/fetch-vlc.ps1 -From <dir>  # libVLC LGPL (dal job libvlc) nel pacchetto (solo su Windows)
```
Il workflow GitHub `.github/workflows/windows.yml` fa tutto su un PC Windows: scarica libVLC, compila, **prova l'app**
(libVLC riproduce un video, l'interfaccia viene disegnata con il server di prova e usata con il mouse, anche sulla
finestra vera con mouse e tastiera di Windows, dove si prova anche ogni modo di entrare e uscire dallo schermo intero)
e crea MSI e MSIX. Se un clic non funziona o dallo schermo intero non si esce, il pacchetto non viene creato.

### Prove senza finestra (sviluppo)
```sh
(cd tizenApp && NO_EXPIRY=1 node dev/server.mjs 8080)           # server di prova con catalogo inventato
./gradlew :desktopApp:vlcSmoke -Purl=<stream> -Pout=frame.png  # libVLC: eventi, tracce, statistiche, un fotogramma
./gradlew :desktopApp:uiShots -Pout=shots                      # schermate principali e player in PNG
./gradlew :desktopApp:uiClicks -Pout=clicks                    # usa l'app solo con il mouse (fuori schermo): fallisce se un clic non risponde
./gradlew :desktopApp:windowClicks -Pout=clicks                # lo stesso sulla finestra vera (su Windows: mouse e tastiera del sistema)
./gradlew :desktopApp:fullscreenExit -Pout=clicks              # finestra vera: ogni modo di entrare e uscire dallo schermo intero, da ogni schermata e dal player
./gradlew :desktopApp:uiShots -Pstore=1 -Pout=$PWD/store/microsoft/screenshots   # schermate 4K per lo Store
node desktopApp/scripts/store-images.mjs                      # poster, box art, hero art dello Store
```

`Main.kt` espone `AppRoot`, il contenuto della finestra: gli strumenti qui sopra compongono quello, non una copia, così
provano anche ciò che sta sopra le schermate (avviso e pulsante dello schermo intero, messaggi). Regola: un elemento
che copre tutta la finestra non deve ascoltare il mouse (`pointerInput`, `onPointerEvent`, `clickable`), altrimenti
nessun clic arriva alle schermate sotto; il mouse si osserva dal contenitore (`AppRoot`).

`fullscreenExit` legge pulsanti e scritte dalla finestra vera (il suo albero di accessibilità) e dopo ogni passaggio
misura la finestra: a schermo intero copre tutto il monitor senza barra del titolo e senza niente davanti; fuori è
esattamente dov'era prima. Chi cambia lo schermo intero, il tasto Esc o i pannelli del player la fa girare.

## Microsoft Store
Il pacchetto MSIX (`packaging/AppxManifest.xml`, identità `SteDev88.StePlayer`) non va firmato: lo firma Microsoft.
Versione in `build.gradle.kts` (`appVersion`); deve crescere a ogni invio (1.1.0 ha sostituito l'1.0.0 Electron; 1.1.1 corregge i clic del mouse; 1.1.2 schermo intero senza barra del titolo).
Immagini e testi in `../store/microsoft/`.

## Licenze
Il pacchetto usa una **libVLC 3 compilata da sorgente senza codice GPL** (`packaging/build-libvlc-lgpl.sh`, job
`libvlc` del workflow): librerie esterne (FFmpeg, GnuTLS, libass…) configurate con `--disable-gpl --disable-gnuv3 --enable-ad-clauses`
(FreeType con la sua licenza invece della GPL; la citazione richiesta è in Impostazioni → Licenze),
solo libVLC senza interfacce, nell'immagine Docker con cui VideoLAN compila VLC 3.0 per Windows. Licenza GNU LGPL
2.1: librerie dinamiche non modificate, sostituibili; versione, opzioni di compilazione e sorgente in
Impostazioni → Licenze (`BUILD-INFO.txt`). La prima compilazione per versione richiede alcune ore, poi resta in
cache. `fetch-vlc.ps1` senza `-From` scarica invece la build ufficiale di VideoLAN, che contiene codice GPL: solo
per sviluppo, mai per lo Store.
