# StePlayer — UX Scenario (LG webOS TV)

StePlayer is a neutral media player for the user's own M3U/M3U8 lists and personal media server. It ships with no
channels or content. UI language: English, or Italian when the TV menu language is Italian (labels below: English). Resolution: 1920×1080. Supported remotes: Magic Remote (pointer, wheel,
OK, keys) and the general remote.

## 1. Screen flow

```
Launch ─► Splash ─► [first launch] Terms ──"I do not accept"──► leaves the app (launcher)
                               │
                               └─"I understand and accept"─► Add list ─► Sync dialog ─► Home
[later launches] ───────────────────────────────────────────────────────────────► Home

Home (side rail: Search · Home · Live · Movies · Series · Settings)
 ├─ Live ─► channel list + programme guide ─► Player (live)
 ├─ Movies ─► poster grid ─► Movie page ─► Player (movie)
 ├─ Series ─► poster grid ─► Series page (seasons, episodes) ─► Player (episode)
 ├─ Search ─► results (channels, films, series)
 └─ Settings ─► lists, playback, subtitles, legal notes
```

## 2. Screens

| Screen | Content | Main actions |
| --- | --- | --- |
| Terms | The three legal points, privacy note, confirmation tick | Tick → "I understand and accept" (continue); "I do not accept" (leave the app) |
| Add list | "Use your phone" (code from the StePlayer phone app, same Wi-Fi) or "Enter with the remote": "M3U playlist" (name, playlist URL, optional guide URL) or "Server login" | Text fields open the LG virtual keyboard; "Save and connect" |
| Sync dialog | Progress of the list download | Waits; on error shows the cause, with "Retry" and "Close" |
| Home | Featured item, rows of recent films, series, favourite channels | OK opens; "Refresh" refreshes the list |
| Live | Categories, channel list with current programme, guide | OK plays; red key or long OK = favourite |
| Movies / Series | Category chips and poster grid | OK opens the page |
| Movie / Series page | Plot (full text in a scrollable dialog), "Watch now" / "Resume from …", favourite, episodes | OK plays |
| Player | Video full screen; controls appear on any key or pointer movement and hide after 4 s | See section 3 |
| Search | On-screen keyboard field, results by type | OK opens a result |
| Settings | Lists (add, edit, delete), playback buffer, subtitle style, legal notes | — |

## 3. Player controls

| Control | UI button | Remote key |
| --- | --- | --- |
| Play / pause | Centre button | OK (controls shown), ▶ / ❚❚ |
| Back 10 s / forward 10 s (film) | ↺10 / ↻10 | ◀ / ▶ (controls hidden) |
| Back 30 s / forward 30 s (film) | — | ◀◀ / ▶▶ |
| Seek (film) | Seek bar: arrows move the preview, OK commits; pointer click jumps | — |
| Next / previous channel (live) | "Channels" (channel list), "Last channel" | CH+ / CH−, ▲ / ▼, wheel, number keys |
| Playback speed (film, episode) | "Speed (1x)" | — |
| Episode list, next episode (series) | "Episodes", "Next episode" | — |
| Audio track, subtitles and their style | "Audio & subtitles" | — |
| Aspect ratio, sleep timer, statistics, help | "More" | — |
| Close the player | ← (top left) | BACK, ■ |

Layout: ← and the title at the top left; back 10 s, play / pause and forward 10 s in the centre; at the bottom the seek
bar (film, episode) or the current programme (live) and, under it, one row of labelled buttons (the quoted names
above): ◀ / ▶ move along the row, ▲ goes back to the seek bar, OK opens.

## 4. Remote control keys

| Key | Behaviour |
| --- | --- |
| Arrows / OK | Move the focus, activate |
| BACK | One level back; on Home it returns to the launcher |
| HOME / EXIT / LIVE | System behaviour (launcher, Live TV) |
| CH+ / CH−, 0–9 | Change channel in the live player |
| Red | Add or remove a favourite channel |
| ▶ ❚❚ ■ ◀◀ ▶▶ | Player controls |
| Magic Remote pointer | Highlights the item under it; OK activates it; the wheel scrolls lists one item per notch |

## 5. Other

- **Sound:** no background music or sound effects.
- **Adult content:** none; the app provides no content.
- **Payments:** none.
- **DRM:** none.
- **Accounts:** none.
- **Network loss:** a banner on screen; playback retries by itself when the connection returns.
- **Data:** lists, favourites and history stay on the TV. There is no developer server and no tracking.
