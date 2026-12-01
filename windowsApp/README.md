# StePlayer per Windows

App desktop per Windows 10/11 (x64): la stessa app web delle TV Samsung e LG (`../tizenApp`) dentro una finestra
Electron. Si usa con mouse (clic, rotellina) e tastiera (frecce, Invio, Esc/Backspace = Indietro, Spazio =
Play/Pausa, Pag↑/Pag↓ = canale, numeri = numero canale). **F11** o **Alt+Invio**: schermo intero.

## Creare l'installer (anche dal Mac)
```sh
cd ../tizenApp && npm install       # la prima volta (aggiunge hls.js e mpegts.js)
cd ../windowsApp && npm install     # la prima volta (Electron + electron-builder)
npm run dist                        # → dist/StePlayer-Setup-1.0.0.exe
```
`npm run dist` compila prima il bundle desktop (`npm run build:desktop` in `tizenApp`, cartella `build-desktop/`) e
poi crea l'installer NSIS: scelta della cartella, collegamenti su desktop e menu Start, disinstallazione da
Impostazioni → App.

- **.msi**: `npm run dist:msi`. Richiede WiX, quindi va eseguito su Windows.
- **Pacchetto per il Microsoft Store (.appx/MSIX)**: `npm run dist:store`, solo su Windows. Oppure su GitHub (parte da solo a ogni push, o a mano da
  *Actions → Windows → Run workflow*): `.github/workflows/windows.yml` crea `.exe` e `.appx` su un PC Windows di
  GitHub.
- **Provare senza installer**: `npm start` (apre l'app sul computer dove lo lanci).
- **Versione**: campo `version` in `package.json`.

## Microsoft Store
1. Account sviluppatore su [Partner Center](https://partner.microsoft.com/dashboard) → *App e giochi* → *Nuovo
   prodotto* → *App MSIX o PWA* → riserva il nome **StePlayer**.
2. In *Gestione prodotto → Identità del prodotto* copia `Package/Identity/Name`, `Package/Identity/Publisher` e
   `Package/Properties/PublisherDisplayName` in `package.json` → `build.appx` come `identityName`, `publisher`,
   `publisherDisplayName`.
3. Crea il pacchetto (`npm run dist:store` su Windows o il workflow GitHub) e caricalo in *Pacchetti* della
   sottomissione. **Non serve un certificato**: i pacchetti MSIX dello Store li firma Microsoft.
4. Nella sottomissione: privacy policy https://stefanob88.github.io/steplayerwebsite/privacy.html, classificazione
   per età, screenshot (minimo 1366×768) e, in *Note per la certificazione*, le istruzioni con una lista di prova
   (come per Apple/Google, vedi `../store/`).
- Icone delle tile: `resources/appx/` (generate da `resources/icon.png`).

## Firma dell'installer .exe (solo per distribuirlo fuori dallo Store)
Serve un certificato di firma del codice di un'autorità riconosciuta (OV/EV) o Azure Trusted Signing.
Con un file `.pfx`: `WIN_CSC_LINK=/percorso/cert.pfx WIN_CSC_KEY_PASSWORD=… npm run dist` (o i secret con lo stesso
nome nel workflow GitHub). Senza firma Windows SmartScreen chiede conferma al primo avvio.

## Come funziona
- `main.cjs` serve la pagina da `app://steplayer/` (database e preferenze restano nel profilo utente), adatta
  l'interfaccia 1920×1080 alla finestra e invia ai server lo user agent della lista.
- Come sulle TV, la pagina parla direttamente con i server: i controlli cross-origin del browser sono disattivati
  e la navigazione fuori dall'app è bloccata.
- `preload.cjs` espone `window.stePlayerDesktop` (esci, IP locale per "Usa il telefono", schermo intero, user agent),
  usato da `tizenApp/src/ui/platform.ts`.
- Riproduzione: HLS con hls.js, MPEG-TS (live) con mpegts.js, MP4/WebM/MKV con il `<video>` di Chromium
  (`tizenApp/src/desktop.ts`).

## Limiti noti
- Chromium non decodifica audio **AC3/E-AC3/DTS** né video **HEVC** senza supporto hardware: i film con queste tracce
  possono partire senza audio o non partire. Gli stream H.264 + AAC (la maggior parte dei canali live) funzionano.
- I download non sono disponibili (come sulle TV).
- Cambio della traccia audio: Chromium non espone le tracce audio di HLS e MPEG-TS al `<video>`, quindi su Windows
  per ora si sente la traccia predefinita dello stream.
