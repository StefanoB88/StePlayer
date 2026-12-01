// Bridge between the web app and Windows (window.stePlayerDesktop, see ../tizenApp/src/ui/platform.ts).
const { contextBridge, ipcRenderer } = require('electron');

contextBridge.exposeInMainWorld('stePlayerDesktop', {
  quit: () => ipcRenderer.send('steplayer:quit'),
  localIp: () => ipcRenderer.sendSync('steplayer:local-ip'),
  toggleFullScreen: () => ipcRenderer.send('steplayer:fullscreen'),
  setStreamUserAgent: (ua) => ipcRenderer.send('steplayer:user-agent', ua == null ? null : String(ua)),
});
