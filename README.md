# Cava Meter for Omarchy

A braille-grid audio spectrum analyzer for the Omarchy bar — which grew a
music stack. Two mini-bars per braille cell with independent peak dots,
attack/hold/fall ballistics, overlay hysteresis, silence gating, and
level-based coloring, driven by
[cava](https://github.com/karlstav/cava) in raw ASCII mode.

Hover the meter and it keeps going: cover art, transport, lyrics with
karaoke word-sync, and a full player window with search, stations, queue
and playlists.

![meter](preview.png)
![now playing](preview_hover.png)
![lyrics](preview_lyrics.png)
![scope](preview_scope.png)

## What's in the box

**The meter** — the original braille spectrum analyzer. Native QML port of
a Waybar custom module (`cava_waybar30.py`) tuned by ear across a dozen
generations of iterations. Attack/hold/fall envelopes, peak latch
hysteresis, silence gate, per-level coloring, and theme-matching accent
gradients.

**Now-playing panel** — hover the meter: cover art, scrolling title,
progress with a validated track length (browsers lie about it less than
you'd think), transport, and a search box that plays a typed song without
leaving the bar. Any MPRIS player works — browsers, mpv, whatever's
playing.

**Lyrics & karaoke** — click the cover art: LRCLIB-sourced lyrics with
line-level sync, auto-scroll, click-to-seek, and a karaoke mode that
lights up word-by-word — syllable-by-syllable when timing data exists.
Instrumental gaps get a beat-pulsed countdown to the next line. Everything
runs through a bounded, deadline-enforced fetch chain.

**Oscilloscope** — middle-click the meter: a triggered, dual-channel
oscilloscope with Lissajous XY mode, spectrum tint, and AGC.

**The player window** — the 󰂗 button in the hover panel: search,
curated stations, a live queue with reorder, playlists, and your library
— driven by the optional companion daemon below.

## The companion daemon (optional)

Word-level karaoke timing, the search box, and the player window are
powered by **lyrigen**, a local daemon that transcribes and aligns lyrics
(faster-whisper + wav2vec2), queues background bakes, harvests YouTube
Music's curated station catalog, and runs an mpv-based player — all
account-free, all on localhost. It is: [omacom/../runningnak3d/omarchy-lyrigen](https://github.com/runningnak3d/omarchy-lyrigen).
collaboration; public release pending.

Without it, the plugin degrades gracefully: the meter, now-playing
panel, and line-level LRCLIB lyrics all work standalone.

## Install

```
omarchy plugin add https://github.com/runningnak3d/omarchy-cava.git --enable
```

Requires: `cava` (and a PulseAudio/PipeWire server, i.e. any Omarchy
system). Optional: `playerctl` for MPRIS control, the lyrigen daemon for
the full stack.

## Remove

```
omarchy plugin remove swango.cava
```

## Options

Right-click the meter: **Match theme** (accent gradient), **Cells** (8–48),
**Size**, and **Color mode** (bar/peak/max). Changes apply live — including
respawning cava with the new bar count — and persist per-instance in
`~/.config/swango-meters/cava.json`.

| Option | Default | Meaning |
|---|---|---|
| `cells` | 20 | Visible braille cells (each holds 2 mini-bars) |
| `framerate` | 90 | cava + render pacing (fps) |
| `attackMs` | 25 | Bar rise smoothing |
| `holdMs` | 120 | Hold before fall begins |
| `fallMs` | 350 | Bar fall time |
| `silenceThreshold` / `silenceFrames` | 2 / 12 | Fast-stop gate |
| `peakHoldMs` / `peakFallMs` | 0 / 420 | Peak dot physics |
| `overlayGap` / `overlayHysteresis` / `overlayDwellMs` | 7 / 4 / 30 | When a peak dot appears |
| `colorMode` | bar | `bar` / `peak` / `max` level selects the cell color |
| `fixedColor` | — | Override gradient with one color |

## History & Credits

The DSP and visual tuning — attack/hold/fall envelopes, peak latch
hysteresis, braille cell encoding, and the silence gate — were developed
for Waybar by **Brian Rook** over many months of listening.

This QML port was pair-programmed with **Rook** (AI collaborator, GLM via
opencode), with the ballistics translated line-for-line from the Python
original so the feel carries over unchanged. The lyrics, karaoke, and
player stack grew out of the same collaboration — including a
transcription pipeline that survived being taught, twice, that checking a
size limit isn't the same as enforcing it.

License: MIT (see LICENSE).

## Theming (v0.2.0)

The widget consumes the shell's theme via `qs.Commons` — no configuration
needed when hosted in the Omarchy bar. Chrome-free by design (only the
cells render), and the new `themeMode` option derives the level gradient
from the theme accent instead of the classic green→red.

Outside the shell (standalone quickshell configs), provide a compatible
`qs.Commons` Color singleton that reads the Omarchy theme state.

## Right-click options (v0.3.0)

Right-click the meter: **Match theme** (accent gradient), **Cells** (8–48),
**Size**, and **Color mode** (bar/peak/max). Changes apply live — including
respawning cava with the new bar count — and persist per-instance in
`~/.config/swango-meters/cava.json`. Dismissal follows the shell's popup
pattern (focus grab across popup + anchor windows); theming uses the
popups surface colors.
