// StePlayer for Windows: an Electron window around the same web app as the Samsung and LG TVs
// (../tizenApp, bundle built with `npm run build:desktop` into ../tizenApp/build-desktop, packaged as web/).
//
// - The page is served from app://steplayer/ (a standard, secure scheme): IndexedDB and preferences persist in the
//   user profile like on a TV.
// - Like the TV apps, the page talks to any streaming server directly, so the browser's cross-origin checks are off
//   (webSecurity: false) and navigation away from the app is blocked.
// - The UI is laid out at 1920×1080 and zoomed to fit the window; F11 or Alt+Enter toggles full screen.
const { app, BrowserWindow, Menu, ipcMain, net, protocol, session, shell } = require('electron');
const os = require('node:os');
const path = require('node:path');
const { pathToFileURL } = require('node:url');

const SCHEME = 'app';
const HOST = 'steplayer';
// Packaged: web/ inside app.asar (package.json "files"). `npm start`: straight from the TV app's desktop build.
const WEB_ROOT = app.isPackaged ? path.join(__dirname, 'web') : path.join(__dirname, '..', 'tizenApp', 'build-desktop');
const LAYOUT_W = 1920;
const LAYOUT_H = 1080;

protocol.registerSchemesAsPrivileged([
  { scheme: SCHEME, privileges: { standard: true, secure: true, supportFetchAPI: true, stream: true, corsEnabled: true } },
]);

if (!app.requestSingleInstanceLock()) {
  app.quit();
} else {
  let win = null;
  /** User agent asked by the source for its streams (Advanced → User agent), else null = browser default. */
  let streamUserAgent = null;
  const defaultUserAgent = app.userAgentFallback.replace(/\s(Electron|steplayer-windows|StePlayer)\/\S+/gi, '');
  app.userAgentFallback = defaultUserAgent;

  app.on('second-instance', () => {
    if (!win) return;
    if (win.isMinimized()) win.restore();
    win.focus();
  });

  function localIp() {
    const nets = os.networkInterfaces();
    let fallback = null;
    for (const name of Object.keys(nets)) {
      for (const n of nets[name] || []) {
        if (n.family !== 'IPv4' || n.internal) continue;
        if (/^(192\.168|10\.|172\.(1[6-9]|2\d|3[01]))/.test(n.address)) return n.address;
        fallback = fallback || n.address;
      }
    }
    return fallback;
  }

  function fitZoom() {
    if (!win || win.isDestroyed()) return;
    const [w, h] = win.getContentSize();
    if (w > 0 && h > 0) win.webContents.setZoomFactor(Math.min(w / LAYOUT_W, h / LAYOUT_H));
  }

  function createWindow() {
    win = new BrowserWindow({
      width: 1280,
      height: 720,
      minWidth: 640,
      minHeight: 360,
      useContentSize: true,
      backgroundColor: '#000000',
      title: 'StePlayer',
      icon: path.join(WEB_ROOT, 'icon.png'),
      autoHideMenuBar: true,
      show: false,
      webPreferences: {
        preload: path.join(__dirname, 'preload.cjs'),
        contextIsolation: true,
        sandbox: true,
        nodeIntegration: false,
        webSecurity: false,
        allowRunningInsecureContent: true,
        spellcheck: false,
        backgroundThrottling: false,
      },
    });
    win.setAspectRatio(16 / 9);
    win.removeMenu();

    win.on('resize', fitZoom);
    win.on('enter-full-screen', fitZoom);
    win.on('leave-full-screen', fitZoom);
    win.webContents.on('did-finish-load', fitZoom);
    win.once('ready-to-show', () => { fitZoom(); win.show(); });
    win.on('closed', () => { win = null; });

    // Keyboard zoom (Ctrl +/−/0) would break the fit; F11 and Alt+Enter toggle full screen.
    win.webContents.on('before-input-event', (event, input) => {
      if (input.type !== 'keyDown') return;
      if (input.key === 'F11' || (input.alt && input.key === 'Enter')) {
        win.setFullScreen(!win.isFullScreen());
        event.preventDefault();
      } else if (input.control && ['+', '-', '=', '0'].includes(input.key)) {
        event.preventDefault();
      }
    });
    win.webContents.on('zoom-changed', () => setImmediate(fitZoom));

    // Stay inside the app: external links open in the default browser.
    win.webContents.setWindowOpenHandler(({ url }) => {
      if (/^https?:/i.test(url)) shell.openExternal(url);
      return { action: 'deny' };
    });
    win.webContents.on('will-navigate', (event, url) => {
      if (!url.startsWith(`${SCHEME}://${HOST}/`)) event.preventDefault();
    });

    win.loadURL(`${SCHEME}://${HOST}/index.html`);
  }

  app.whenReady().then(() => {
    Menu.setApplicationMenu(null);

    protocol.handle(SCHEME, (request) => {
      const url = new URL(request.url);
      const rel = decodeURIComponent(url.pathname).replace(/^\/+/, '') || 'index.html';
      const file = path.normalize(path.join(WEB_ROOT, rel));
      if (url.host !== HOST || !file.startsWith(WEB_ROOT + path.sep)) return new Response('Not found', { status: 404 });
      return net.fetch(pathToFileURL(file).toString());
    });

    // Requests to streaming servers: no app:// Origin (some servers refuse unknown origins) and the source's user agent.
    session.defaultSession.webRequest.onBeforeSendHeaders({ urls: ['http://*/*', 'https://*/*'] }, (details, done) => {
      const headers = details.requestHeaders;
      if (headers.Origin && headers.Origin.startsWith(`${SCHEME}:`)) delete headers.Origin;
      if (streamUserAgent) headers['User-Agent'] = streamUserAgent;
      done({ requestHeaders: headers });
    });

    // The app never needs camera, microphone, notifications…
    session.defaultSession.setPermissionRequestHandler((_wc, permission, callback) => callback(permission === 'fullscreen'));

    ipcMain.on('steplayer:quit', () => app.quit());
    ipcMain.on('steplayer:fullscreen', () => { if (win) win.setFullScreen(!win.isFullScreen()); });
    ipcMain.on('steplayer:user-agent', (_e, ua) => { streamUserAgent = typeof ua === 'string' && ua.trim() ? ua.trim() : null; });
    ipcMain.on('steplayer:local-ip', (e) => { e.returnValue = localIp(); });

    createWindow();
  });

  app.on('window-all-closed', () => app.quit());
}
