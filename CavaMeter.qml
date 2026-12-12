import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Services.Mpris
import qs.Commons as Commons

// Cava Braille Meter — native QML port of Brian Rook's waybar cava_waybar30.py
// (braille-grid renderer: 2 mini-bars per cell, peak dots, attack/hold/fall
// ballistics, overlay hysteresis, silence gating, level coloring).
// Ballistics formulas are ported verbatim; constants ship as his tuned defaults.
Item {
    id: root

    // ---- options ----
    property int cells: 20
    property int framerate: 90
    property int attackMs: 25
    property int holdMs: 120
    property int fallMs: 350
    property int silenceThreshold: 2
    property int silenceFrames: 12
    property int peakHoldMs: 0
    property int peakFallMs: 420
    property real overlayGap: 7.0
    property real overlayHysteresis: 4.0
    property int overlayDwellMs: 30
    property string colorMode: "bar"   // "bar" | "peak" | "max"
    property real gainDb: 0.0          // display gain: scales levels before ballistics
    property string fixedColor: ""
    property bool themeMode: false     // accent-derived gradient instead of classic
    property int pixelSize: 16
    property string fontFamily: "monospace"

    readonly property int bars: cells * 2
    property bool booted: false

    onBarsChanged: {
        levels = zeros(bars); peaksEnv = zeros(bars); holdT = zeros(bars);
        pkLevels = zeros(bars); pkHold = zeros(bars);
        latchState = new Array(bars).fill(false);
        latchLast = zeros(bars);
        rawFrame = zeros(bars);
        // cava was configured with the old bar count — respawn with the new one
        if (booted) {
            cavaProc.running = false
            respawn.stop()
            respawn.start()
        }
    }

    // ---- persisted options (right-click menu; ~/.config/swango-meters/) ----
    property string instanceId: "default"
    readonly property string settingsPath: Quickshell.env("HOME") + "/.config/swango-meters/cava.json"

    // The host bar tucks below the edge when idle; an open panel or menu
    // holds it out so the popup never slides away mid-use.
    readonly property bool menuOpen: nowPlaying.visible || lyricsPanel.visible
        || scopePanel.visible || optionsMenu.visible

    function loadSettings(text) {
        try {
            const o = JSON.parse(text);
            if (o[instanceId] === undefined) return;
            const s = o[instanceId];
            if (s.themeMode !== undefined) themeMode = s.themeMode;
            if (s.cells !== undefined) cells = s.cells;
            if (s.colorMode !== undefined) colorMode = s.colorMode;
            if (s.gainDb !== undefined) gainDb = s.gainDb;
            if (s.pixelSize !== undefined) pixelSize = s.pixelSize;
        } catch (e) {}
    }

    // Settings writer: structured argv, no shell. JSON-in-a-shell-string
    // cannot quote safely for arbitrary values, so the updater script
    // runs as `python3 -c <script> <path> <instance> <key> <json>` —
    // each argument passed verbatim by exec, never parsed by a shell.
    readonly property string settingsScript:
        "import json, sys, os\n" +
        "path, iid, key, raw = sys.argv[1:5]\n" +
        "try: db = json.load(open(path))\n" +
        "except Exception: db = {}\n" +
        "db.setdefault(iid, {})[key] = json.loads(raw)\n" +
        "os.makedirs(os.path.dirname(path), exist_ok=True)\n" +
        "json.dump(db, open(path, 'w'))\n"

    function saveSetting(key, value) {
        settingsWriter.command = ["python3", "-c", settingsScript,
                                  settingsPath, instanceId, key,
                                  JSON.stringify(value)]
        settingsWriter.running = true
    }

    // ---- gradient (8 steps: green -> yellow -> orange -> red; themeMode: accent) ----
    readonly property var gradStops: [[0,255,0],[255,255,0],[255,165,0],[255,0,0]]
    readonly property var grad: themeMode ? buildThemeGrad(8) : buildGrad(8)

    // ---- state ----
    property var levels: []      // envelope bar levels (float 0..7)
    property var peaksEnv: []    // envelope internal peaks
    property var holdT: []       // envelope hold timers (ms)
    property var pkLevels: []    // peak tracker levels
    property var pkHold: []      // peak tracker hold timers (ms)
    property var latchState: []  // overlay latch booleans
    property var latchLast: []   // overlay latch last-switch times (s)
    property var rawFrame: []    // latest cava frame (ints 0..7)
    property int silenceCount: 0
    property bool audioPlaying: true
    property var cellChars: []
    property var cellColors: []
    property var envPrev: 0      // timestamps (s)
    property var pkPrev: 0

    function zeros(n) { const a = new Array(n); a.fill(0); return a; }

    function buildGrad(n) {
        const segs = gradStops.length - 1;
        const per = Math.max(1, Math.floor(n / segs));
        const out = [];
        for (let i = 0; i < segs; i++) {
            const s = gradStops[i], e = gradStops[i+1];
            for (let k = 0; k < per; k++) {
                const t = k / per;
                out.push(Qt.rgba(
                    (s[0] + (e[0]-s[0])*t) / 255,
                    (s[1] + (e[1]-s[1])*t) / 255,
                    (s[2] + (e[2]-s[2])*t) / 255, 1));
            }
        }
        while (out.length < n) out.push(out[out.length-1] || Qt.rgba(0,1,0,1));
        return out.slice(0, n);
    }

    function buildThemeGrad(n) {
        const a = Commons.Color.accent;
        const base = Commons.Color.background;
        const out = [];
        for (let i = 0; i < n; i++) {
            const t = i / (n - 1);
            out.push(Qt.rgba(
                base.r + (a.r - base.r) * Math.pow(t, 0.7),
                base.g + (a.g - base.g) * Math.pow(t, 0.7),
                base.b + (a.b - base.b) * Math.pow(t, 0.7), 1));
        }
        return out;
    }

    function nowSec() { return Date.now() / 1000; }

    Component.onCompleted: {
        levels = zeros(bars); peaksEnv = zeros(bars); holdT = zeros(bars);
        pkLevels = zeros(bars); pkHold = zeros(bars);
        latchState = new Array(bars).fill(false);
        latchLast = zeros(bars);
        rawFrame = zeros(bars);
        envPrev = nowSec(); pkPrev = nowSec();
        checkPlaying();
        settingsLoader.reload();
        booted = true;
    }

    function checkPlaying() { checkProc.running = true; }

    property var settingsLoader: FileView {
        path: root.settingsPath
        watchChanges: false
        onLoaded: root.loadSettings(text())
        onLoadFailed: {}
    }

    property var settingsWriter: Process {
        command: ["true"]
        running: false
    }

    // ---- BarEnvelope.update (verbatim port) ----
    function envelopeUpdate(raw) {
        const t = nowSec();
        let dt = Math.min(100, Math.max(0, (t - envPrev) * 1000));
        envPrev = t;
        const atk = Math.min(1.0, dt / Math.max(1, attackMs));
        const fall = Math.min(1.0, dt / Math.max(1, fallMs));
        const out = [];
        for (let i = 0; i < bars; i++) {
            const target = raw[i];
            let cur = levels[i], peak = peaksEnv[i], hold = holdT[i];
            if (target > cur) {
                cur += (target - cur) * atk;
                peak = Math.max(peak, cur, target);
                hold = holdMs;
            } else {
                if (hold > 0.0) {
                    hold = Math.max(0, hold - dt);
                    const creep = Math.max(target, peak - (peak - target) * 0.1);
                    cur += (creep - cur) * atk;
                } else {
                    cur -= (cur - target) * fall;
                    if (cur < target) cur = target;
                    peak = Math.max(target, cur);
                }
            }
            cur = Math.max(0, Math.min(7, cur));
            peak = Math.max(0, Math.min(7, peak));
            levels[i] = cur; peaksEnv[i] = peak; holdT[i] = hold;
            out.push(cur);
        }
        return out;
    }

    // ---- PeakTracker.update (verbatim port) ----
    function peakTrackerUpdate(barsLvls) {
        const t = nowSec();
        const dt = Math.min(100, Math.max(0, (t - pkPrev) * 1000));
        pkPrev = t;
        const drop = 7.0 / Math.max(1, peakFallMs);
        for (let i = 0; i < bars; i++) {
            let cur = pkLevels[i];
            const bl = barsLvls[i];
            if (bl > cur) { cur = bl; pkHold[i] = peakHoldMs; }
            else {
                if (pkHold[i] > 0) pkHold[i] = Math.max(0, pkHold[i] - dt);
                else cur = Math.max(bl, cur - drop * dt);
            }
            pkLevels[i] = Math.max(0, Math.min(7, cur));
        }
        return pkLevels;
    }

    // ---- Latch.decide (verbatim port) ----
    function latchDecide(barsLvls, peakLvls, gapOn) {
        const t = nowSec();
        const dwell = Math.max(0, overlayDwellMs) / 1000.0;
        const out = [];
        for (let i = 0; i < bars; i++) {
            const b = Math.max(0, Math.min(7, barsLvls[i]));
            const p = Math.max(0, Math.min(7, peakLvls[i]));
            const wantPeak = (p - b) >= gapOn;
            const cur = latchState[i];
            let nxt = cur;
            if (cur) {
                if ((p - b) < (gapOn - overlayHysteresis) && (t - latchLast[i] >= dwell)) {
                    nxt = false; latchLast[i] = t;
                }
            } else {
                if (wantPeak && (t - latchLast[i] >= dwell)) {
                    nxt = true; latchLast[i] = t;
                }
            }
            latchState[i] = nxt;
            out.push(nxt);
        }
        return out;
    }

    // ---- braille encoding (verbatim port) ----
    readonly property var dotBits: [0,1,2,4,8,16,32,64,128]
    function brailleFromDots(dots) {
        let code = 0;
        for (let k = 0; k < dots.length; k++) {
            const d = dots[k];
            if (d >= 1 && d <= 8) code |= dotBits[d];
        }
        return String.fromCharCode(0x2800 + code);
    }
    function rowsFromLevel(level) {
        const x = Math.max(0, Math.min(8, level));
        if (x < 1.0) return 1;
        else if (x < 3.0) return 2;
        else if (x < 5.0) return 3;
        else return 4;
    }
    function cellFromTwoMinibars(lLvl, rLvl, lPeak, rPeak) {
        const dots = [];
        const rL = rowsFromLevel(lLvl);
        if (rL >= 1) dots.push(7);
        if (rL >= 2) dots.push(3);
        if (rL >= 3) dots.push(2);
        if (rL >= 4) dots.push(1);
        const rR = rowsFromLevel(rLvl);
        if (rR >= 1) dots.push(8);
        if (rR >= 2) dots.push(6);
        if (rR >= 3) dots.push(5);
        if (rR >= 4) dots.push(4);
        if (lPeak) dots.push(1);
        if (rPeak) dots.push(4);
        return brailleFromDots(dots);
    }

    // ---- coloring (verbatim port) ----
    function chooseColor(lLvl, rLvl, lPeak, rPeak) {
        if (fixedColor && fixedColor.length > 0) return fixedColor;
        let lv, rv;
        if (colorMode === "bar") {
            lv = Math.max(Math.round(lLvl), 0); rv = Math.max(Math.round(rLvl), 0);
        } else if (colorMode === "peak") {
            lv = Math.max(Math.round(lPeak), 0); rv = Math.max(Math.round(rPeak), 0);
        } else {
            lv = Math.max(Math.round(Math.max(lLvl, lPeak)), 0);
            rv = Math.max(Math.round(Math.max(rLvl, rPeak)), 0);
        }
        let v = Math.max(Math.min(lv, 7), 0);
        v = Math.max(v, Math.min(rv, 7));
        return grad[v];
    }

    // ---- frame pipeline (mirrors main loop) ----
    function parseFrame(line) {
        const parts = line.trim().split(";");
        const g = Math.pow(10, gainDb / 20);
        const raw = [];
        for (let i = 0; i < bars; i++) {
            const tok = (i < parts.length) ? parts[i].trim() : "";
            const v = /^\d+$/.test(tok) ? parseInt(tok, 10) : 0;
            raw.push(Math.min(7, v * g));
        }
        rawFrame = raw;
    }

    function tick() {
        // silence gate
        let mx = 0;
        for (let i = 0; i < bars; i++) if (rawFrame[i] > mx) mx = rawFrame[i];
        if (mx <= silenceThreshold) silenceCount++;
        else silenceCount = 0;
        const active = audioPlaying && (silenceCount < silenceFrames);

        const input = active ? rawFrame : zeros(bars);
        const barsLvls = envelopeUpdate(input);
        const peakLvls = peakTrackerUpdate(barsLvls);
        const latchStates = latchDecide(barsLvls, peakLvls, overlayGap);

        // render cells
        const chars = [], colors = [];
        for (let i = 0; i < cells; i++) {
            const L = 2 * i, R = L + 1;
            const showL = latchStates[L], showR = latchStates[R];
            chars.push(cellFromTwoMinibars(barsLvls[L], barsLvls[R], showL, showR));
            colors.push(chooseColor(barsLvls[L], barsLvls[R],
                                    showL ? peakLvls[L] : 0,
                                    showR ? peakLvls[R] : 0));
        }
        cellChars = chars;
        cellColors = colors;
    }

    // ---- cava process (raw ascii frames on stdout) ----
    Process {
        id: cavaProc
        function buildCmd() {
            const cfg = [
                "[general]", "mode = normal",
                "framerate = " + root.framerate,
                "bars = " + root.bars,
                "[input]", "method = pulse", "source = auto", "channels = 2",
                "[output]", "method = raw", "raw_target = /dev/stdout",
                "data_format = ascii", "ascii_max_range = 7",
                "[smoothing]", "integral = 0", "monstercat = 0", "waves = 0",
                "gravity = 8.0", "noise_reduction = 0.0"
            ].join("\n") + "\n";
            const script = "cfg=$(mktemp /tmp/cava-qml.XXXXXX)\n" +
                "cat > \"$cfg\" <<'EOF'\n" + cfg + "EOF\n" +
                "exec cava -p \"$cfg\"";
            return ["bash", "-c", script];
        }
        command: buildCmd()
        stdout: SplitParser {
            onRead: function(data) { root.parseFrame(data); }
        }
        running: true
        onExited: function(status, code) { respawn.start(); }
    }

    Timer {
        id: respawn
        interval: 200
        onTriggered: { cavaProc.command = cavaProc.buildCmd(); cavaProc.running = true; }
    }

    // ---- pactl subscribe: re-check playing state on audio topology events ----
    Process {
        id: subProc
        command: ["bash", "-c", "exec pactl subscribe"]
        stdout: SplitParser {
            onRead: function(data) {
                if (data.indexOf("sink-input") >= 0 || data.indexOf("server") >= 0 || data.indexOf("sink ") >= 0)
                    root.checkPlaying();
            }
        }
        running: true
    }


    Process {
        id: checkProc
        command: ["bash", "-c", "exec pactl -f json list sink-inputs"]
        property string buf: ""
        running: false
        stdout: SplitParser {
            onRead: function(data) { checkProc.buf += data; }
        }
        onExited: function(status, code) {
            try {
                const arr = JSON.parse(checkProc.buf);
                let playing = false;
                for (let i = 0; i < arr.length; i++) {
                    const si = arr[i];
                    if (!si.mute && !si.corked) { playing = true; break; }
                }
                root.audioPlaying = playing;
            } catch (e) { /* keep previous state */ }
            checkProc.buf = "";
        }
    }

    Timer {
        interval: Math.max(11, Math.floor(1000 / root.framerate))
        running: true
        repeat: true
        onTriggered: root.tick()
    }

    // ---- visuals ----
    implicitHeight: cellRow.implicitHeight
    implicitWidth: cellRow.implicitWidth

    MouseArea {
        anchors.fill: parent
        acceptedButtons: Qt.RightButton | Qt.MiddleButton
        cursorShape: Qt.ArrowCursor
        onClicked: function(mouse) {
            if (mouse.button === Qt.RightButton) {
                optionsMenu.anchorWidget = root
                optionsMenu.openMenu()
            } else if (mouse.button === Qt.MiddleButton) {
                scopePanel.anchorWidget = root
                scopePanel.openPanel()
            }
        }
    }

    // Hover the meter -> now-playing panel (cover art, metadata, transport)
    HoverHandler {
        id: meterHover
        acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
        onHoveredChanged: {
            if (hovered && !optionsMenu.visible) {
                nowPlaying.anchorWidget = root
                nowPlaying.openPanel()
            } else if (!hovered && nowPlaying.visible && !nowPlaying.pointerEntered) {
                // pointer left the meter and never entered the panel — let
                // the panel's own leave timer handle it if entered, or close
                // after a short delay
                panelFallback.restart()
            }
        }
    }

    Timer {
        id: panelFallback
        interval: 400
        onTriggered: {
            if (nowPlaying.visible && !nowPlaying.pointerEntered && !meterHover.hovered)
                nowPlaying.closePanel("meter-leave")
        }
    }

    NowPlayingPanel {
        id: nowPlaying
        barPosition: "bottom"
        onCoverArtClicked: {
            if (!lyricsPanel.visible) {
                lyricsPanel.openPanel(nowPlaying.activePlayer, nowPlaying.lyricsService)
            }
        }
        onPlayerWindowRequested: {
            if (!playerWindow.visible) playerWindow.openPanel()
        }
    }

    PlayerWindow {
        id: playerWindow
    }

    LyricsPanel {
        id: lyricsPanel
        barPosition: "bottom"
        anchorWidget: root
    }

    ScopePanel {
        id: scopePanel
        barPosition: "bottom"
        anchorWidget: root
    }

    CavaOptionsMenu {
        id: optionsMenu
        title: "Cava Meter"
        items: [
            { label: "Match theme", type: "bool",
              get: () => root.themeMode,
              set: v => { root.themeMode = v; root.saveSetting("themeMode", v) } },
            { label: "Cells", type: "num", min: 8, max: 48, step: 2, suffix: "",
              get: () => root.cells,
              set: v => { root.cells = v; root.saveSetting("cells", v) } },
            { label: "Size", type: "num", min: 10, max: 24, step: 1, suffix: "px",
              get: () => root.pixelSize,
              set: v => { root.pixelSize = v; root.saveSetting("pixelSize", v) } },
            { label: "Gain", type: "num", min: -12, max: 12, step: 1, suffix: " dB",
              get: () => root.gainDb,
              set: v => { root.gainDb = v; root.saveSetting("gainDb", v) } },
            { label: "Color mode", type: "cycle", values: ["bar", "peak", "max"],
              get: () => root.colorMode,
              set: v => { root.colorMode = v; root.saveSetting("colorMode", v) } }
        ]
    }

    Row {
        id: cellRow
        anchors.centerIn: parent
        spacing: 1
        Repeater {
            model: root.cells
            Text {
                font.family: root.fontFamily
                font.pixelSize: root.pixelSize
                font.kerning: false
                text: root.cellChars[index] || ""
                color: root.cellColors[index] || "transparent"
            }
        }
    }
}
