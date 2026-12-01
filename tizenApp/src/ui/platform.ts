// Which device the app runs on. One code base for Samsung (Tizen), LG (webOS) and the Windows app (Electron,
// windowsApp/); a desktop browser is used for development.
// Everything platform-specific (keys, exit, local IP, player engine) asks here.

export type Platform = 'tizen' | 'webos' | 'desktop' | 'browser';

/* eslint-disable @typescript-eslint/no-explicit-any */
const w = window as any;

/** Bridge exposed by the Windows app's preload script (windowsApp/preload.cjs). */
export interface DesktopBridge {
  quit(): void;
  localIp(): string | null;
  toggleFullScreen(): void;
  setStreamUserAgent(ua: string | null): void;
}

export const desktop: DesktopBridge | null = w.stePlayerDesktop || null;

export const platform: Platform = w.tizen ? 'tizen'
  : (w.PalmSystem || w.PalmServiceBridge || /Web0S|webOS/i.test(navigator.userAgent)) ? 'webos'
  : desktop ? 'desktop'
  : 'browser';

export const isWebOS = platform === 'webos';
export const isDesktop = platform === 'desktop';

let localIp: string | null = null;
/** Bridges kept alive until their answer arrives (a bridge is garbage-collected otherwise). */
const pendingBridges: unknown[] = [];

/** webOS: asks the connection manager (public Luna service, ACG "network.query" in appinfo.json) for the TV's address, for the phone link. */
function requestWebOSIp(): void {
  const Bridge = w.PalmServiceBridge;
  if (!Bridge) return;
  try {
    const bridge = new Bridge();
    pendingBridges.push(bridge);
    bridge.onservicecallback = (msg: string) => {
      pendingBridges.splice(pendingBridges.indexOf(bridge), 1);
      try {
        const r = JSON.parse(msg);
        const pick = (n: any) => (n && n.state === 'connected' && n.ipAddress) || null;
        localIp = pick(r.wired) || pick(r.wifi) || localIp;
      } catch { /* malformed answer */ }
    };
    bridge.call('luna://com.palm.connectionmanager/getStatus', '{}');
  } catch { /* no Luna access */ }
}

/**
 * Screen pixels per layout pixel. The UI is laid out at 1920×1080; the LG package for Full HD TVs (graphics plane
 * 1280×720, `<html class="r720">`) shows it scaled to 2/3. Layout code works in layout pixels: screen rects
 * (getBoundingClientRect) are divided by this when mixed with offsets and sizes.
 */
export function uiScale(): number {
  return document.documentElement.classList.contains('r720') ? 1280 / 1920 : 1;
}

/** Called once at start-up. */
export function initPlatform(): void {
  if (isDesktop) { document.documentElement.classList.add('desktop'); return; } // visible mouse pointer
  if (!isWebOS) return;
  document.documentElement.classList.add('webos'); // visible Magic Remote pointer (styles.css)
  requestWebOSIp();
}

/** The TV's LAN address, or null when unknown. */
export function platformLocalIp(): string | null {
  if (platform === 'tizen') {
    try {
      const ip = w.webapis && w.webapis.network ? w.webapis.network.getIp() : null;
      if (ip) return ip;
    } catch { /* no permission */ }
    return null;
  }
  if (desktop) { try { return desktop.localIp(); } catch { return null; } }
  if (isWebOS && !localIp) requestWebOSIp(); // e.g. the network came up after the start
  return localIp;
}

/** Leaves the app the way each device expects: Samsung and Windows close it, LG goes back to the launcher (Recent list). */
export function exitApp(): void {
  if (desktop) { desktop.quit(); return; }
  if (platform === 'tizen') {
    try { w.tizen.application.getCurrentApplication().exit(); } catch { /* old firmware */ }
    return;
  }
  if (isWebOS) {
    try {
      if (w.PalmSystem && typeof w.PalmSystem.platformBack === 'function') { w.PalmSystem.platformBack(); return; }
    } catch { /* fall back to closing */ }
    try { window.close(); } catch { /* ignore */ }
  }
}
