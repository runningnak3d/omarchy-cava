# Cava Braille Meter for Omarchy

A braille-grid audio spectrum analyzer for the Omarchy bar. Two mini-bars per
braille cell with independent peak dots, attack/hold/fall ballistics, overlay
hysteresis, silence gating, and level-based coloring — driven by
[cava](https://github.com/karlstav/cava) in raw ASCII mode.

Native QML port of a Waybar custom module (`cava_waybar30.py`) that was tuned
by ear across a dozen generations of iterations.

## Install

```
omarchy plugin add https://github.com/runningnak3d/omarchy-cava.git --enable
```

Requires: `cava` (and a PulseAudio/PipeWire server, i.e. any Omarchy system).

## Remove

```
omarchy plugin remove swango.cava
```

## Options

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

The DSP and visual tuning — attack/hold/fall envelopes, peak latch hysteresis,
braille cell encoding, and the silence gate — were developed for Waybar by
**Brian Rook** over many months of listening.

This QML port was pair-programmed with **Rook** (AI collaborator, GLM via
opencode), with the ballistics translated line-for-line from the Python
original so the feel carries over unchanged.

License: MIT (see LICENSE).

## Theming (v0.2.0)

The widget consumes the shell's theme via `qs.Commons` — no configuration
needed when hosted in the Omarchy bar. Chrome-free by design (only the cells
render), and the new `themeMode` option derives the level gradient from the
theme accent instead of the classic green→red.

Outside the shell (standalone quickshell configs), provide a compatible
`qs.Commons` Color singleton that reads the Omarchy theme state.

## Right-click options (v0.3.0)

Right-click the meter: **Match theme** (accent gradient), **Cells** (8–48),
**Size**, and **Color mode** (bar/peak/max). Changes apply live — including
respawning cava with the new bar count — and persist per-instance in
`~/.config/swango-meters/cava.json`. Dismissal follows the shell's popup
pattern (focus grab across popup + anchor windows); theming uses the
popups surface colors.
