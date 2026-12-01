# Microsoft Store (Partner Center): immagini

Screenshot dell'app Windows (`desktopApp`) con il solo catalogo di prova (nomi inventati, copertine astratte generate):
`(cd tizenApp && NO_EXPIRY=1 node dev/server.mjs 8080)`, poi
`./gradlew :desktopApp:uiShots -Pstore=1 -Pout=$PWD/store/microsoft/screenshots`.
Le altre immagini: `node desktopApp/scripts/store-images.mjs` (brand + screenshot).

| File | Campo in Partner Center |
| --- | --- |
| `screenshots/screenshot-1..7-3840x2160.png` | Screenshot: Home, Live con guida, Film, scheda film, scheda serie, ricerca, player (l'app è in italiano) |
| `poster-art-720x1080.png`, `poster-art-1440x2160.png` | Store logos → 9:16 Poster art |
| `box-art-1080x1080.png`, `box-art-2160x2160.png` | Store logos → 1:1 Box art |
| `app-tile-icon-300x300.png` | Store display images → 1:1 App tile icon 300×300 |
| `tile-150x150.png`, `tile-71x71.png` | Store display images → 1:1 150×150 e 71×71 |
| `super-hero-art-1920x1080.png`, `super-hero-art-3840x2160.png` | 16:9 Super hero art (senza titolo, come richiesto) |
| `xbox-branded-key-art-584x800.png` | Xbox → Branded key art (titolo nei 3/4 superiori) |
| `xbox-titled-hero-art-1920x1080.png` | Xbox → Titled hero art (titolo nei 3/4 superiori) |
| `xbox-featured-promo-square-1080x1080.png` | Xbox → Featured promotional square art (senza titolo) |

Le immagini Xbox servono solo se l'app viene offerta anche su Xbox: il pacchetto è per PC Windows (x64).
Le immagini senza titolo usano la schermata Film (la barra della Home mostra «StePlayer»).
