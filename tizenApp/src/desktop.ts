// StePlayer for Windows (Electron, see ../windowsApp) — entry point of the desktop bundle (build-desktop/).
// Same app as on the TVs; only the playback differs: desktop Chromium has no native HLS or MPEG-TS, so those go
// through Media Source Extensions with hls.js and mpegts.js. MP4, WebM and most MKV files play in <video> directly.
import './desktopTexts.ts'; // first: device wording before any screen builds its texts
import Hls from 'hls.js';
import mpegts from 'mpegts.js';
import type { PlayableStream } from './core/api.ts';
import { setStreamAttacher } from './ui/player/html5.ts';
import type { EngineFailure } from './ui/player/engine.ts';

function kindOf(stream: PlayableStream): 'hls' | 'ts' | 'native' {
  const c = (stream.container || '').toLowerCase();
  const path = stream.url.split('?')[0].toLowerCase();
  if (c === 'm3u8' || c === 'm3u' || /\.m3u8?$/.test(path) || path.indexOf('/index.m3u8') >= 0) return 'hls';
  if (c === 'ts' || /\.ts$/.test(path) || /\/mpegts$/.test(path)) return 'ts';
  // Live streams without an extension (e.g. M3U lists with /live/user/pass/123) are almost always MPEG-TS.
  if (stream.isLive && !/\.(mp4|m4v|mkv|webm|mov|mp3|aac)$/.test(path)) return 'ts';
  return 'native';
}

setStreamAttacher((video, stream, onFatal) => {
  const kind = kindOf(stream);

  if (kind === 'hls' && Hls.isSupported()) {
    const hls = new Hls({
      lowLatencyMode: false,
      backBufferLength: stream.isLive ? 30 : 90,
      manifestLoadingMaxRetry: 2,
      levelLoadingMaxRetry: 3,
      fragLoadingMaxRetry: 4,
    });
    let recoveredMedia = false;
    hls.on(Hls.Events.ERROR, (_e, data) => {
      if (!data.fatal) return;
      if (data.type === Hls.ErrorTypes.MEDIA_ERROR && !recoveredMedia) { recoveredMedia = true; hls.recoverMediaError(); return; }
      const f: EngineFailure = data.type === Hls.ErrorTypes.NETWORK_ERROR
        ? { message: `HLS: ${data.details}`, network: true, timeout: /timeout/i.test(String(data.details)) }
        : { message: `HLS: ${data.details}`, unsupported: data.type === Hls.ErrorTypes.MEDIA_ERROR };
      onFatal(f);
    });
    hls.loadSource(stream.url);
    hls.attachMedia(video);
    return () => { hls.destroy(); };
  }

  if (kind === 'ts' && mpegts.getFeatureList().mseLivePlayback) {
    const player = mpegts.createPlayer(
      { type: 'mpegts', isLive: stream.isLive, url: stream.url },
      {
        enableWorker: true,
        lazyLoad: !stream.isLive,
        liveBufferLatencyChasing: false,
        autoCleanupSourceBuffer: true,
      },
    );
    player.on(mpegts.Events.ERROR, (type: string, detail: string) => {
      onFatal(type === mpegts.ErrorTypes.NETWORK_ERROR
        ? { message: `MPEG-TS: ${detail}`, network: true }
        : { message: `MPEG-TS: ${detail}`, unsupported: true });
    });
    player.attachMediaElement(video);
    player.load();
    return () => {
      try { player.pause(); player.unload(); player.detachMediaElement(); } finally { player.destroy(); }
    };
  }

  return null; // <video> opens the URL itself
});

import './main.ts';
