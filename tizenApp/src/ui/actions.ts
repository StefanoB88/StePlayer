// Navigation actions shared by every screen (Android ui/nav/AppActions + PlayerLauncher).
import type { Channel, EpgProgram, Episode, Movie, Series, WatchProgress } from '../core/api.ts';
import { ALL_CATEGORY } from '../core/api.ts';
import { t } from '../core/util/i18n.ts';
import { app, type Screen } from './app.ts';
import { movieScreen } from './screens/movie.ts';
import { seriesScreen } from './screens/series.ts';
import { guideScreen } from './screens/guide.ts';
import { searchScreen } from './screens/search.ts';
import { settingsScreen } from './screens/settings.ts';
import { playerScreen, type PlayRequest } from './player/playerScreen.ts';

// The last player opened. A new one never goes over it: each would keep its own stream (two <video> on LG, two
// engines fighting over the one AVPlay on Samsung). Removing it tears it down; a player already closed is not on
// the stack any more, and nothing happens.
let player: Screen | null = null;

function play(req: PlayRequest): void {
  if (player) app().remove(player);
  player = playerScreen(req);
  app().push(player);
}

// One launch at a time. Some launchers read the list (or ask the server for the series) before the player opens:
// a second OK during that wait would open the content twice.
let launching = false;
async function once(run: () => Promise<void>): Promise<void> {
  if (launching) return;
  launching = true;
  try { await run(); } finally { launching = false; }
}

async function openChannel(channel: Channel, categoryId: string | null): Promise<void> {
  let list: Channel[] = [];
  try { list = await app().core.catalog.channels(channel.sourceId, categoryId || channel.categoryId || ALL_CATEGORY); } catch { /* single channel */ }
  if (!list.some((c) => c.id === channel.id)) list = [channel];
  play({ kind: 'live', channel, list });
}

export const actions = {
  openMovie(sourceId: number, id: string): void { app().push(movieScreen(sourceId, id)); },
  openSeries(sourceId: number, id: string): void { app().push(seriesScreen(sourceId, id)); },
  openGuide(sourceId: number, categoryId: string): void { app().push(guideScreen(sourceId, categoryId)); },
  openSearch(): void { app().push(searchScreen()); },
  openSettings(): void { app().push(settingsScreen()); },

  /** For a screen that reads something before it plays: guarded like the launchers here. */
  launch(run: () => Promise<void>): Promise<void> { return once(run); },

  playChannel(channel: Channel, categoryId: string | null): Promise<void> { return once(() => openChannel(channel, categoryId)); },
  playCatchup(channel: Channel, program: EpgProgram): void { play({ kind: 'catchup', channel, program }); },
  playMovie(movie: Movie, startMs = 0): void { play({ kind: 'movie', movie, startMs }); },
  playEpisode(series: Series, episode: Episode, episodes: Episode[], startMs = 0): void {
    play({ kind: 'episode', series, episode, episodes, startMs });
  },

  /** "Continua a guardare" / "Canali recenti". */
  playProgress(p: WatchProgress): Promise<void> {
    return once(async () => {
      const core = app().core;
      try {
        if (p.type === 'LIVE') {
          const ch = await core.catalog.channel(p.sourceId, p.itemId);
          if (ch) await openChannel(ch, ch.categoryId);
          else app().toast(t('Canale non trovato'));
        } else if (p.type === 'MOVIE') {
          const m = await core.catalog.movie(p.sourceId, p.itemId);
          if (m) actions.playMovie(m, p.durationMs > 0 && p.positionMs / p.durationMs < 0.95 ? p.positionMs : 0);
          else app().toast(t('Film non trovato'));
        } else if (p.type === 'EPISODE' && p.parentId) {
          const s = await core.catalog.seriesById(p.sourceId, p.parentId);
          if (!s) { app().toast(t('Serie non trovata')); return; }
          const d = await core.catalog.seriesDetail(s);
          const ep = d.episodes.find((e) => e.id === p.itemId);
          if (ep) actions.playEpisode(d.series, ep, d.episodes, p.durationMs > 0 && p.positionMs / p.durationMs < 0.95 ? p.positionMs : 0);
          else app().toast(t('Episodio non trovato'));
        }
      } catch {
        app().toast(t('Impossibile aprire il contenuto'));
      }
    });
  },
};
