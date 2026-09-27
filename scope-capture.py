#!/usr/bin/env python3
"""scope-capture — oscilloscope data for the QML Canvas renderer.

Lineage: Brian Rook's silly.py (1788-line TUI braille oscilloscope).
This helper extracts the DSP core (capture, trigger, period lock,
alignment, resampling) and sends XY coordinates to QML for rendering.
The QML Canvas draws actual lines — no braille encoding needed.

Sends JSON lines:
  {"l": [y0, y1, ...], "r": [...], "trig": bool, "freq": float, "period": float}
  where y values are normalized -1.0 to 1.0, ready for Canvas.
"""
import argparse
import json
import math
import os
import shutil
import subprocess
import sys
import time

import numpy as np


def default_monitor_target():
    try:
        sink = subprocess.check_output(
            ["pactl", "get-default-sink"], stderr=subprocess.DEVNULL
        ).strip().decode("utf-8")
        if sink and sink != "auto_null":
            return "@DEFAULT_MONITOR@"
    except Exception:
        pass
    return "@DEFAULT_MONITOR@"


def spawn_capture(target, rate):
    if shutil.which("parec"):
        return subprocess.Popen(
            ["parec", "--device=" + target, "--format=s16le",
             "--rate=" + str(rate), "--channels=2",
             "--latency-msec=16"],
            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    return None


def clamp(v, lo, hi):
    return hi if v > hi else lo if v < lo else v


def find_rising_edges_schmitt(ref, level, hyst):
    """Sub-sample interpolated Schmitt trigger (from silly.py, verbatim)."""
    lo = level - abs(hyst)
    hi = level + abs(hyst)
    state = 1 if ref[0] > hi else 0
    edges = []
    for i in range(1, ref.size):
        v0, v1 = ref[i - 1], ref[i]
        if state == 0 and v1 >= hi and v0 < lo:
            delta_v = v1 - v0
            if delta_v > 1e-6:
                t = clamp((level - v0) / delta_v, 0.0, 1.0)
                edges.append((i - 1) + t)
            else:
                edges.append(float(i))
            state = 1
        elif state == 1 and v1 < lo:
            state = 0
    return edges


def estimate_period(edges):
    if len(edges) < 2:
        return None
    diffs = np.diff(edges)
    return float(np.median(diffs))


def ema_smooth(arr, alpha):
    """Render-side smoothing from silly.py series_to_y (stateless per-frame)."""
    a = clamp(alpha, 0.0, 0.99)
    if a <= 0:
        return arr
    out = np.empty_like(arr)
    acc = 0.0
    for i, v in enumerate(arr):
        acc = a * acc + (1.0 - a) * v
        out[i] = acc
    return out


class Scope:
    def __init__(self, args):
        self.rate = args.rate
        self.gain = args.gain
        self.trigger_level = args.trigger_level
        self.trigger_hyst = args.trigger_hyst
        self.trigger_channel = args.trigger_channel  # L, R, M
        self.lock = args.lock
        self.trigger = args.trigger
        self.cycles = args.cycles
        self.pretrig = args.pretrig
        self.running_period = 0.0
        self.invert = args.invert
        self.crosstalk = args.crosstalk
        self.ema = args.ema
        self.display = args.display
        self.strobe_hz = args.strobe_hz
        self.window_sec = clamp(args.window, 0.010, 2.0)

        # AGC (test6.py defaults; actually wired here)
        self.agc = args.agc
        self.agc_target = 0.50
        self.agc_attack = 0.150
        self.agc_release = 0.750
        self.agc_min = 0.25
        self.agc_max = 8.0
        self.agc_gate = 0.02
        self.agc_rms_frames = max(2, int(args.rate * 0.100))
        self.agc_gain = 1.0
        self.rms_hist = np.zeros(self.agc_rms_frames, dtype=np.float32)
        self.rms_idx = 0

        # Ring buffer: enough for window + trigger search headroom
        self.ring_size = max(args.rate // 2, int(self.window_sec * args.rate * 1.5))
        self.ring_l = np.zeros(self.ring_size, dtype=np.float32)
        self.ring_r = np.zeros(self.ring_size, dtype=np.float32)
        self.ring_idx = 0
        self.ring_filled = 0

    def push(self, stereo):
        """Add new audio frames to the ring buffer."""
        left, right = stereo[:, 0], stereo[:, 1]
        # AGC: track RMS of mono mix over ~100ms window
        if self.agc:
            mono = 0.5 * (left + right)
            for v in mono:
                self.rms_hist[self.rms_idx] = v * v
                self.rms_idx = (self.rms_idx + 1) % self.agc_rms_frames
            rms = float(np.sqrt(np.mean(self.rms_hist)))
            if rms > self.agc_gate:
                target = self.agc_target / max(rms, 1e-6)
                target = clamp(target, self.agc_min, self.agc_max)
                alpha = self.agc_attack if target > self.agc_gain else self.agc_release
                self.agc_gain = self.agc_gain + alpha * (target - self.agc_gain)
            # below gate: release toward 1.0 slowly
            else:
                self.agc_gain += self.agc_release * (1.0 - self.agc_gain) * 0.1
        n = len(left)
        for i in range(n):
            self.ring_l[self.ring_idx] = left[i]
            self.ring_r[self.ring_idx] = right[i]
            self.ring_idx = (self.ring_idx + 1) % self.ring_size
            if self.ring_filled < self.ring_size:
                self.ring_filled += 1

    def get_latest(self, n):
        """Get the most recent n samples, unrolled from the ring."""
        if self.ring_filled < n:
            n = self.ring_filled
        if n == 0:
            return np.zeros(1), np.zeros(1)
        idx = self.ring_idx
        if idx >= n:
            return self.ring_l[idx - n:idx].copy(), self.ring_r[idx - n:idx].copy()
        else:
            # Wrap around
            tail = self.ring_size - (n - idx)
            l = np.concatenate([self.ring_l[tail:], self.ring_l[:idx]])
            r = np.concatenate([self.ring_r[tail:], self.ring_r[:idx]])
            return l.copy(), r.copy()

    def process(self, out_width):
        """Trigger, align, and resample to display width. Returns (L, R, info)."""
        # Get enough samples for the window + trigger search
        n_need = min(self.ring_filled, self.ring_size)
        L_all, R_all = self.get_latest(n_need)
        if len(L_all) < 32:
            return None, None, {"trig": False, "freq": 0, "period": 0, "peak": 0, "win_ms": 0}

        # Crosstalk cancellation (from silly.py: R -= L * factor)
        if self.crosstalk != 0.0:
            R_all = R_all - (L_all * self.crosstalk)

        # Apply gain (manual × AGC) and invert
        eff_gain = self.gain * (self.agc_gain if self.agc else 1.0)
        sign = -1.0 if self.invert else 1.0
        L_all = np.clip(L_all * eff_gain * sign, -1, 1)
        R_all = np.clip(R_all * eff_gain * sign, -1, 1)

        # Trigger reference channel
        if self.trigger_channel == "L":
            ref = L_all
        elif self.trigger_channel == "R":
            ref = R_all
        else:
            ref = 0.5 * (L_all + R_all)

        # Free run (test6 'r' off): raw rolling window, no trigger/alignment
        if not self.trigger:
            n_show = min(len(L_all), int(self.window_sec * self.rate))
            if n_show < 2:
                return None, None, {"trig": False, "freq": 0, "period": 0, "peak": 0, "win_ms": 0}
            L_out = L_all[-n_show:]
            R_out = R_all[-n_show:]
            L_disp = self._resample(L_out, out_width)
            R_disp = self._resample(R_out, out_width)
            L_disp = ema_smooth(L_disp, self.ema)
            R_disp = ema_smooth(R_disp, self.ema)
            peak = float(np.max(np.maximum(np.abs(L_disp), np.abs(R_disp)))) if L_disp.size else 0.0
            win_ms = float(n_show) / self.rate * 1000.0
            self.running_period = 0.0
            return L_disp, R_disp, {"trig": False, "freq": 0, "period": 0, "peak": peak, "win_ms": win_ms}

        # Find edges
        edges = find_rising_edges_schmitt(ref, self.trigger_level, self.trigger_hyst)
        if not edges:
            self.running_period = 0.0
            # No trigger: just show latest window (rolling fallback)
            # No trigger: show the rolling window (test6 window_sec)
            n_show = min(len(L_all), int(self.window_sec * self.rate))
            L_out = L_all[-n_show:]
            R_out = R_all[-n_show:]
            L_disp = self._resample(L_out, out_width)
            R_disp = self._resample(R_out, out_width)
            L_disp = ema_smooth(L_disp, self.ema)
            R_disp = ema_smooth(R_disp, self.ema)
            peak = float(np.max(np.maximum(np.abs(L_disp), np.abs(R_disp)))) if L_disp.size else 0.0
            win_ms = n_show / self.rate * 1000.0
            return L_disp, R_disp, {"trig": False, "freq": 0, "period": 0, "peak": peak, "win_ms": win_ms}

        idx = edges[-1]
        period = estimate_period(edges)

        # Super Latch period smoothing
        if period is not None and period > 1:
            if self.running_period == 0.0:
                self.running_period = period
            else:
                self.running_period = 0.99 * self.running_period + 0.01 * period
        else:
            self.running_period = 0.0

        freq = self.rate / self.running_period if self.running_period > 0 else 0

        # Align and crop
        period_to_use = self.running_period if self.running_period > 1 else period

        if self.lock and period_to_use and period_to_use > 1:
            # Period-locked: stable x-axis via interpolation
            pre_f = clamp(self.pretrig, 0.0, 0.9) * period_to_use
            start_f = idx - pre_f
            seg_len = max(0.5, self.cycles) * period_to_use
            end_f = start_f + seg_len

            if start_f < 0:
                if len(edges) >= 2:
                    idx = edges[-2]
                    start_f = idx - pre_f
                start_f = max(0.0, start_f)
            if end_f > len(ref) - 1:
                shift = end_f - (len(ref) - 1)
                start_f = max(0.0, start_f - shift)
                end_f = min(len(ref) - 1, start_f + seg_len)

            if start_f >= end_f:
                return None, None, {"trig": False, "freq": freq, "period": self.running_period, "peak": 0, "win_ms": 0}

            out_len = int(max(1, round(end_f - start_f)))
            x_orig = np.arange(len(ref))
            x_new = np.linspace(start_f, end_f, out_len)
            L_win = np.interp(x_new, x_orig, L_all)
            R_win = np.interp(x_new, x_orig, R_all)
            win_ms = float(end_f - start_f) / self.rate * 1000.0
        else:
            # Rolling with trigger alignment (integer shift)
            pre = clamp(self.pretrig, 0.0, 0.9) * (period_to_use or 0)
            shift = int(round(-(idx - pre)))
            L_win = np.roll(L_all, shift)
            R_win = np.roll(R_all, shift)
            # Rolling with trigger: window spans window_sec, trigger-aligned
            n_show = min(len(L_win), int(self.window_sec * self.rate))
            L_win = L_win[-n_show:]
            R_win = R_win[-n_show:]
            win_ms = float(n_show) / self.rate * 1000.0

        # Resample to display width
        L_disp = self._resample(L_win, out_width)
        R_disp = self._resample(R_win, out_width)
        L_disp = ema_smooth(L_disp, self.ema)
        R_disp = ema_smooth(R_disp, self.ema)

        peak = float(np.max(np.maximum(np.abs(L_disp), np.abs(R_disp)))) if L_disp.size else 0.0
        return L_disp, R_disp, {"trig": True, "freq": float(freq), "period": float(self.running_period), "peak": peak, "win_ms": win_ms}

    def _resample(self, arr, width):
        """Resample to exactly `width` points, with min/max preservation."""
        if len(arr) <= width:
            # Upsample via linear interpolation
            x_old = np.linspace(0, 1, len(arr))
            x_new = np.linspace(0, 1, width)
            return np.interp(x_new, x_old, arr)
        # Downsample: take every nth sample
        indices = np.linspace(0, len(arr) - 1, width, dtype=int)
        return arr[indices]


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--device", default="auto")
    p.add_argument("--rate", type=int, default=48000)
    p.add_argument("--width", type=int, default=256, help="Display width in points")
    p.add_argument("--gain", type=float, default=1.0)
    p.add_argument("--trigger-level", type=float, default=0.0)
    p.add_argument("--trigger-hyst", type=float, default=0.02)
    p.add_argument("--trigger-channel", choices=["L", "R", "M"], default="L")
    p.add_argument("--lock", action="store_true", default=True)
    p.add_argument("--no-lock", dest="lock", action="store_false")
    p.add_argument("--trigger", action="store_true", default=True)
    p.add_argument("--no-trigger", dest="trigger", action="store_false",
                   help="Free run: raw rolling window, no alignment (test6 'r')")
    p.add_argument("--cycles", type=float, default=2.0)
    p.add_argument("--pretrig", type=float, default=0.15)
    p.add_argument("--window", type=float, default=0.12,
                   help="rolling-window seconds across width (test6 auto_window base)")
    p.add_argument("--invert", action="store_true")
    p.add_argument("--crosstalk", type=float, default=0.0, help="R -= L * factor (0.0=off, ~0.05 subtle)")
    p.add_argument("--ema", type=float, default=0.0, help="Trace EMA smoothing 0.0-0.99")
    p.add_argument("--display", choices=["rolling", "strobe", "single"], default="rolling")
    p.add_argument("--strobe-hz", type=float, default=5.0)
    p.add_argument("--agc", action="store_true", help="Auto gain control")
    p.add_argument("--fps", type=float, default=30)
    args = p.parse_args()

    scope = Scope(args)
    target = default_monitor_target() if args.device in ("", "auto") else args.device
    proc = spawn_capture(target, args.rate)
    if proc is None:
        print(json.dumps({"error": "parec not found"}), flush=True)
        return 1

    frame_bytes = 8192
    period = 1.0 / max(1.0, args.fps)
    next_t = time.monotonic()
    min_capture_dt = 1.0 / max(0.2, args.strobe_hz)
    last_capture = 0.0
    single_done = False
    held = None  # (L, R, info) for strobe/single hold

    # Non-blocking drain: consume ALL pending audio each frame.
    # The old single-read-per-iteration consumed 61KB/s of the 192KB/s
    # stream — the pipe backpressured and burst, causing the periodic
    # 0.125-0.5s hangs.
    import fcntl
    import select as _select
    fd = proc.stdout.fileno()
    fl = fcntl.fcntl(fd, fcntl.F_GETFL)
    fcntl.fcntl(fd, fcntl.F_SETFL, fl | os.O_NONBLOCK)
    buf = b""

    def push_bytes(b):
        nonlocal buf
        buf += b
        while len(buf) >= 4:
            frames = len(buf) // 2048  # process in 1024-frame chunks
            if frames == 0:
                break
            take_bytes = frames * 2048
            stereo = np.frombuffer(buf[:take_bytes], dtype=np.int16).astype(np.float32) / 32768.0
            stereo = stereo.reshape(-1, 2)
            scope.push(stereo)
            buf = buf[take_bytes:]

    try:
        while True:
            # Wait for audio (up to 50ms), then drain everything pending
            r, _, _ = _select.select([fd], [], [], 0.05)
            if r:
                while True:
                    try:
                        chunk = os.read(fd, 65536)
                    except BlockingIOError:
                        break
                    if not chunk:
                        break
                    push_bytes(chunk)

            now = time.monotonic()
            if args.display == "rolling":
                take = True
            elif args.display == "strobe":
                take = (now - last_capture) >= min_capture_dt
            else:  # single
                take = not single_done

            if take:
                L, R, info = scope.process(args.width)
                if L is not None:
                    held = (L, R, info)
                    last_capture = now
                    single_done = True

            if held is not None:
                L, R, info = held
                out = {
                    "l": [round(float(v), 4) for v in np.clip(L, -1, 1)],
                    "r": [round(float(v), 4) for v in np.clip(R, -1, 1)],
                    "trig": info["trig"],
                    "freq": round(info["freq"], 1),
                    "peak": round(info.get("peak", 0.0), 3),
                    "win_ms": round(info.get("win_ms", 0.0), 1),
                    "agc": round(scope.agc_gain if args.agc else 1.0, 2),
                }
                print(json.dumps(out), flush=True)

            # Pace output to fps (audio drain is decoupled above)
            next_t += period
            dt = next_t - time.monotonic()
            if dt > 0:
                time.sleep(dt)
            else:
                next_t = time.monotonic()
    except KeyboardInterrupt:
        pass
    finally:
        proc.terminate()
    return 0


if __name__ == "__main__":
    sys.exit(main())
