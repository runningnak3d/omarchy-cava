import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons as Commons

// Oscilloscope panel — ported from Brian Rook's silly.py "Lab Bench" edition
// (test6.py canonical). Dual stacked stereo traces by default (L top, R bottom,
// like the TUI), XY Lissajous mode, truth min/max rendering, peak tint,
// phosphor persistence, peak-hold envelope, strobe/single capture, AGC.
// Opens on middle-click of the cava meter.
PopupWindow {
    id: panel

    property var anchorWidget: null
    property string barPosition: "bottom"
    property int margin: 6

    // Scope state (all test6.py options)
    property real gain: 1.0
    property bool trigEnabled: true          // trigger on/off (test6 'r')
    property bool lockMode: true
    property string trigChan: "L"            // L / R / M
    property real trigLevel: 0.0
    property real trigHyst: 0.02
    property real cycles: 2.0
    property bool invert: false
    property bool tintEnabled: true          // peak tint (green→yellow→red)
    property bool phosEnabled: false         // phosphor persistence
    property bool holdEnabled: false         // peak-hold envelope
    property bool xyMode: false              // XY Lissajous display
    property bool truthMode: false           // min/max truth rendering
    property string displayMode: "rolling"   // rolling / strobe / single
    property bool agcEnabled: false          // auto gain control
    property bool xtalkEnabled: false        // crosstalk cancel
    property bool smoothEnabled: false       // EMA trace smoothing
    property real windowSec: 0.12            // rolling audio window (test6 base)
    property var waveL: []                   // normalized -1.0 to 1.0
    property var waveR: []
    property bool triggered: false
    property real freq: 0
    property real peak: 0
    property real winMs: 0
    property real agcGain: 1.0
    readonly property int samples: (truthMode || windowSec >= 0.25) ? 512 : 256

    // Peak tint color state (smoothed like silly.py: 25% old + 75% new)
    property real tintR: 60
    property real tintG: 255
    property real tintB: 0

    // Hyprland outline
    property real outlineWidth: 2
    property var outlineColors: ["#ee26a269", "#ee2ec27e"]
    property real outlineAngle: 45

    visible: false
    implicitWidth: Commons.Style.space(520)
    implicitHeight: Commons.Style.space(480)
    color: "transparent"

    function openPanel() {
        visible = true
        scopeProc.running = true
    }

    function closePanel(reason) {
        if (reason) console.log("SCOPE close:", reason)
        visible = false
        scopeProc.running = false
        scopeRespawn.stop()   // no restart after the panel is gone
    }

    function restartScope() {
        scopeProc.running = false
        scopeRespawn.restart()
    }

    function resetView() {
        gain = 1.0
        trigEnabled = true
        trigLevel = 0.0
        trigHyst = 0.02
        cycles = 2.0
        windowSec = 0.12
        invert = false
        tintEnabled = true
        phosEnabled = false
        holdEnabled = false
        xyMode = false
        truthMode = false
        displayMode = "rolling"
        agcEnabled = false
        xtalkEnabled = false
        smoothEnabled = false
        tintR = 60; tintG = 255; tintB = 0
        canvasL.phosReset = true
        canvasR.phosReset = true
        canvasXY.phosReset = true
        canvasL.peakHoldY = []
        canvasR.peakHoldY = []
        restartScope()
    }

    // silly.py rgb_from_peak_t — green→yellow→red by signal peak
    function updateTint(peakVal) {
        const t = Math.pow(Math.max(0, Math.min(1, peakVal)), 1.4)
        const a = 0.18, b = 0.42
        let r, g
        if (t <= a) {
            const u = a === 0 ? 0 : t / a
            r = 60 + 60 * u; g = 255
        } else if (t <= b) {
            const u = (t - a) / Math.max(1e-6, b - a)
            r = 60 + (255 - 60) * u; g = 255
        } else {
            const u = (t - b) / Math.max(1e-6, 1.0 - b)
            r = 255; g = 255 * (1.0 - u)
        }
        panel.tintR = 0.25 * panel.tintR + 0.75 * r
        panel.tintG = 0.25 * panel.tintG + 0.75 * g
        panel.tintB = 0.25 * panel.tintB + 0.75 * 0
    }

    readonly property color traceColor: tintEnabled
        ? Qt.rgba(panel.tintR / 255, panel.tintG / 255, panel.tintB / 255, 1.0)
        : Commons.Color.accent

    readonly property var anchorWindow: anchorWidget ? anchorWidget.QsWindow.window : null

    anchor {
        id: panelAnchor
        window: panel.anchorWindow
        adjustment: PopupAdjustment.Slide
        edges: Edges.Top | Edges.Left
        gravity: Edges.Bottom | Edges.Right
        rect.width: 1
        rect.height: 1

        onAnchoring: {
            if (!panel.anchorWidget || !panel.anchorWindow) return
            const target = panel.anchorWidget
            const w = panel.implicitWidth
            const h = panel.implicitHeight
            // Scope: LEFT edge at meter center, extends RIGHT
            let localX = target.width / 2
            let localY = target.height + panel.margin
            if (panel.barPosition === "bottom") localY = -h - panel.margin
            const point = panel.anchorWindow.contentItem.mapFromItem(target, localX, localY)
            point.x = Math.max(panel.margin, Math.min(point.x, panel.anchorWindow.width - w - panel.margin))
            panelAnchor.rect.x = Math.round(point.x)
            panelAnchor.rect.y = Math.round(point.y)
        }
    }

    // Hyprland outline
    property var outlineQuery: Process {
        command: ["bash", "-c",
            "echo BS $(hyprctl getoption general:border_size 2>/dev/null | head -1); " +
            "echo AB $(hyprctl getoption general:col.active_border 2>/dev/null | head -1)"]
        running: true
        stdout: SplitParser {
            onRead: function(data) {
                const line = String(data)
                const bs = line.match(/^BS int:\s*(\d+)/)
                if (bs) panel.outlineWidth = parseInt(bs[1], 10)
                const grad = line.match(/^AB gradient data:\s*([0-9a-fA-F]{8}(?:\s+[0-9a-fA-F]{8})*)\s+(\d+)deg/)
                if (grad) {
                    panel.outlineColors = grad[1].trim().split(/\s+/).map(c => "#" + c)
                    panel.outlineAngle = parseInt(grad[2], 10)
                }
            }
        }
    }

    // Scope data process — structured argv (no shell string), so the
    // resolved helper path and every parameter reach exec verbatim.
    function scopeArgs() {
        const args = ["python3", scopeHelperPath(),
                      "--width", String(panel.samples),
                      "--gain", String(panel.gain),
                      "--trigger-channel", String(panel.trigChan)]
        args.push(panel.trigEnabled ? "--trigger" : "--no-trigger")
        args.push("--trigger-level", panel.trigLevel.toFixed(3))
        args.push("--trigger-hyst", panel.trigHyst.toFixed(3))
        args.push("--cycles", String(panel.cycles))
        args.push("--window", String(panel.windowSec))
        args.push(panel.lockMode ? "--lock" : "--no-lock")
        if (panel.invert) args.push("--invert")
        args.push("--display", panel.displayMode)
        if (panel.xtalkEnabled) args.push("--crosstalk", "0.06")
        if (panel.smoothEnabled) args.push("--ema", "0.35")
        if (panel.agcEnabled) args.push("--agc")
        args.push("--fps", "60")
        return args
    }
    Process {
        id: scopeProc
        running: false
        command: scopeArgs()
        stdout: SplitParser {
            onRead: function(data) {
                try {
                    const o = JSON.parse(data)
                    if (o.error !== undefined) return
                    panel.waveL = o.l || []
                    panel.waveR = o.r || []
                    panel.triggered = o.trig || false
                    panel.freq = o.freq || 0
                    panel.peak = o.peak || 0
                    panel.winMs = o.win_ms || 0
                    panel.agcGain = o.agc || 1.0
                    if (panel.tintEnabled) panel.updateTint(panel.peak)
                    if (panel.xyMode) {
                        canvasXY.requestPaint()
                    } else {
                        canvasL.requestPaint()
                        canvasR.requestPaint()
                    }
                } catch (e) {}
            }
        }
        onExited: function(status, code) {
            if (panel.visible) scopeRespawn.start()
        }
    }

    Timer {
        id: scopeRespawn
        interval: 500
        onTriggered: { scopeProc.running = true }
    }

    function scopeHelperPath() {
        return Qt.resolvedUrl("./scope-capture.py").toString().replace(/^file:\/\//, "")
    }

    Rectangle {
        id: card
        anchors.fill: parent
        radius: Commons.Style.cornerRadius
        color: Commons.Color.popups.background
        border.width: 0

        CavaOutlineBorder {
            anchors.fill: parent
            z: 100
            borderWidth: panel.outlineWidth
            colors: panel.outlineColors
            gradientAngle: panel.outlineAngle
            radius: Commons.Style.cornerRadius
        }

        // Close button (×) — absolutely anchored to the card corner.
        // Never participates in Row layout math (that's how it vanished
        // twice: the header row overflowed and pushed it past the edge).
        Item {
            id: scopeClose
            anchors.top: parent.top
            anchors.right: parent.right
            width: Commons.Style.space(26)
            height: Commons.Style.space(26)
            z: 300

            Text {
                anchors.centerIn: parent
                text: "×"
                color: scopeCloseHover.containsMouse ? Commons.Color.accent : Qt.darker(Commons.Color.muted, 1.0)
                font.family: Commons.Style.font.family
                font.pixelSize: Commons.Style.font.subtitle
                font.bold: true
            }

            MouseArea {
                id: scopeCloseHover
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: panel.closePanel("close-btn")
            }
        }

        // Scroll: gain | Ctrl: trig level | Shift: hysteresis | Alt: cycles
        WheelHandler {
            onWheel: function(wheel) {
                const up = wheel.angleDelta.y > 0
                if (wheel.modifiers & Qt.ControlModifier) {
                    panel.trigLevel = Math.max(-1.0, Math.min(1.0, panel.trigLevel + (up ? 0.01 : -0.01)))
                } else if (wheel.modifiers & Qt.ShiftModifier) {
                    panel.trigHyst = Math.max(0.001, Math.min(0.2, panel.trigHyst + (up ? 0.005 : -0.005)))
                } else if (wheel.modifiers & Qt.AltModifier) {
                    const opts = [0.5, 1, 2, 4, 8]
                    let i = opts.indexOf(panel.cycles)
                    i = up ? Math.min(opts.length - 1, i + 1) : Math.max(0, i - 1)
                    panel.cycles = opts[i]
                } else {
                    panel.gain = up ? Math.min(8.0, panel.gain * 1.2) : Math.max(0.1, panel.gain / 1.2)
                }
                panel.restartScope()
            }
        }

        Column {
            anchors.fill: parent
            anchors.margins: Commons.Style.spacing.popupPadding + panel.outlineWidth
            spacing: Commons.Style.space(6)

            // Row 1: status + close (close ALWAYS visible)
            Row {
                width: parent.width
                spacing: Commons.Style.space(10)

                Text {
                    id: trigLabel
                    text: panel.triggered ? "TRIG" : "FREE"
                    color: panel.triggered ? Commons.Color.accent : Qt.darker(Commons.Color.muted, 1.2)
                    font.family: Commons.Style.font.family
                    font.pixelSize: Commons.Style.font.caption
                    font.bold: true
                }

                Text {
                    id: freqLabel
                    text: panel.freq > 0 ? panel.freq.toFixed(0) + " Hz" : "—"
                    color: Qt.darker(Commons.Color.popups.text, 1.4)
                    font.family: Commons.Style.font.family
                    font.pixelSize: Commons.Style.font.caption
                }

                Text {
                    id: lvlLabel
                    text: "T" + panel.trigLevel.toFixed(2) + " H" + panel.trigHyst.toFixed(3)
                    color: Qt.darker(Commons.Color.muted, 1.4)
                    font.family: Commons.Style.font.family
                    font.pixelSize: Commons.Style.font.caption
                }

                Item { width: Math.max(4, parent.width - trigLabel.implicitWidth - freqLabel.implicitWidth - lvlLabel.implicitWidth - gainLabel.implicitWidth - agcLabel.implicitWidth - Commons.Style.space(30)); height: 1 }

                Text {
                    id: agcLabel
                    text: panel.agcEnabled ? "AGC ×" + panel.agcGain.toFixed(1) : ""
                    color: Commons.Color.accent
                    font.family: Commons.Style.font.family
                    font.pixelSize: Commons.Style.font.caption
                }

                Text {
                    id: gainLabel
                    text: "×" + panel.gain.toFixed(1)
                    color: Commons.Color.popups.text
                    font.family: Commons.Style.font.family
                    font.pixelSize: Commons.Style.font.caption
                }
            }

            // Row 2: option toggles (test6.py keybind equivalents)
            Row {
                width: parent.width
                spacing: Commons.Style.space(7)

                ToggleText {
                    label: "CH:" + panel.trigChan
                    active: true
                    accentWhenActive: panel.trigChan !== "L"
                    onClicked: {
                        const order = ["L", "R", "M"]
                        panel.trigChan = order[(order.indexOf(panel.trigChan) + 1) % 3]
                        panel.restartScope()
                    }
                }

                ToggleText {
                    label: panel.trigEnabled ? "TRIG" : "FRUN"
                    active: panel.trigEnabled
                    onClicked: { panel.trigEnabled = !panel.trigEnabled; panel.restartScope() }
                }

                ToggleText {
                    label: panel.lockMode ? "LOCK" : "ROLL"
                    active: panel.lockMode && panel.trigEnabled
                    onClicked: { panel.lockMode = !panel.lockMode; panel.restartScope() }
                }

                ToggleText {
                    label: panel.displayMode === "rolling" ? "ROLL" : (panel.displayMode === "strobe" ? "STROBE" : "SINGLE")
                    active: panel.displayMode !== "rolling"
                    onClicked: {
                        const order = ["rolling", "strobe", "single"]
                        panel.displayMode = order[(order.indexOf(panel.displayMode) + 1) % 3]
                        panel.restartScope()
                    }
                }

                ToggleText {
                    label: "CYC:" + panel.cycles
                    active: panel.cycles !== 2.0
                    onClicked: {
                        const opts = [0.5, 1, 2, 4, 8]
                        panel.cycles = opts[(opts.indexOf(panel.cycles) + 1) % opts.length]
                        panel.restartScope()
                    }
                }

                ToggleText {
                    label: "WIN:" + (panel.windowSec < 1 ? (panel.windowSec * 1000).toFixed(0) + "m" : panel.windowSec.toFixed(1) + "s")
                    active: panel.windowSec !== 0.12
                    onClicked: {
                        const opts = [0.04, 0.12, 0.25, 0.5, 1.0, 2.0]
                        panel.windowSec = opts[(opts.indexOf(panel.windowSec) + 1) % opts.length]
                        panel.restartScope()
                    }
                }

                ToggleText {
                    label: "TINT"
                    active: panel.tintEnabled
                    tinted: true
                    onClicked: {
                        panel.tintEnabled = !panel.tintEnabled
                        if (!panel.tintEnabled) { panel.tintR = 60; panel.tintG = 255; panel.tintB = 0 }
                        canvasL.requestPaint(); canvasR.requestPaint(); canvasXY.requestPaint()
                    }
                }

                ToggleText {
                    label: "PHOS"
                    active: panel.phosEnabled
                    onClicked: {
                        panel.phosEnabled = !panel.phosEnabled
                        canvasL.phosReset = canvasR.phosReset = canvasXY.phosReset = true
                        canvasL.requestPaint(); canvasR.requestPaint(); canvasXY.requestPaint()
                    }
                }

                ToggleText {
                    label: "HOLD"
                    active: panel.holdEnabled
                    onClicked: {
                        panel.holdEnabled = !panel.holdEnabled
                        if (!panel.holdEnabled) { canvasL.peakHoldY = []; canvasR.peakHoldY = [] }
                        canvasL.requestPaint(); canvasR.requestPaint()
                    }
                }

                ToggleText {
                    label: "XY"
                    active: panel.xyMode
                    onClicked: {
                        panel.xyMode = !panel.xyMode
                        canvasXY.phosReset = true
                    }
                }

                ToggleText {
                    label: "TRUTH"
                    active: panel.truthMode
                    onClicked: { panel.truthMode = !panel.truthMode; panel.restartScope() }
                }

                ToggleText {
                    label: "INV"
                    active: panel.invert
                    onClicked: { panel.invert = !panel.invert; panel.restartScope() }
                }

                ToggleText {
                    label: "AGC"
                    active: panel.agcEnabled
                    onClicked: { panel.agcEnabled = !panel.agcEnabled; panel.restartScope() }
                }

                ToggleText {
                    label: "SM"
                    active: panel.smoothEnabled
                    onClicked: { panel.smoothEnabled = !panel.smoothEnabled; panel.restartScope() }
                }

                ToggleText {
                    label: "XT"
                    active: panel.xtalkEnabled
                    onClicked: { panel.xtalkEnabled = !panel.xtalkEnabled; panel.restartScope() }
                }
            }

            // Display area: dual stacked (L top / R bottom) or XY
            Item {
                id: scopeArea
                width: parent.width
                height: parent.height - statusCol.implicitHeight - hintLabel.implicitHeight - Commons.Style.space(18)
                clip: true

                // Dual stacked: L top, R bottom (test6.py default layout)
                Column {
                    anchors.fill: parent
                    visible: !panel.xyMode
                    spacing: 1

                    ScopeCanvas {
                        id: canvasL
                        width: parent.width
                        height: (parent.height - 1) / 2
                        wave: panel.waveL
                        chanLabel: "L"
                    }

                    Rectangle { width: parent.width; height: 1; color: Qt.rgba(Commons.Color.muted.r, Commons.Color.muted.g, Commons.Color.muted.b, 0.25) }

                    ScopeCanvas {
                        id: canvasR
                        width: parent.width
                        height: (parent.height - 1) / 2
                        wave: panel.waveR
                        chanLabel: "R"
                        showLabels: true
                    }
                }

                // XY Lissajous: L→x, R→y
                Canvas {
                    id: canvasXY
                    anchors.fill: parent
                    visible: panel.xyMode
                    antialiasing: true

                    property bool phosReset: true
                    property real lastPaintMs: 0

                    onPaint: {
                        const ctx = getContext("2d")
                        const w = width, h = height
                        const nowMs = Date.now()
                        const dt = canvasXY.lastPaintMs > 0 ? (nowMs - canvasXY.lastPaintMs) / 1000.0 : 0.033
                        canvasXY.lastPaintMs = nowMs

                        if (panel.phosEnabled && !canvasXY.phosReset) {
                            ctx.reset()
                            ctx.fillStyle = Qt.rgba(Commons.Color.popups.background.r, Commons.Color.popups.background.g, Commons.Color.popups.background.b, 0.35)
                            ctx.fillRect(0, 0, w, h)
                        } else {
                            ctx.reset()
                            ctx.clearRect(0, 0, w, h)
                            canvasXY.phosReset = false
                        }

                        // Graticule
                        ctx.strokeStyle = Qt.rgba(Commons.Color.muted.r, Commons.Color.muted.g, Commons.Color.muted.b, 0.22)
                        ctx.lineWidth = 1
                        for (let gx = 1; gx < 10; gx++) {
                            const x = Math.round((w / 10) * gx) + 0.5
                            ctx.beginPath(); ctx.moveTo(x, 0); ctx.lineTo(x, h); ctx.stroke()
                        }
                        for (let gy = 1; gy < 10; gy++) {
                            const y = Math.round((h / 10) * gy) + 0.5
                            ctx.beginPath(); ctx.moveTo(0, y); ctx.lineTo(w, y); ctx.stroke()
                        }
                        // Crosshair axes
                        ctx.strokeStyle = Qt.rgba(Commons.Color.muted.r, Commons.Color.muted.g, Commons.Color.muted.b, 0.4)
                        ctx.beginPath()
                        ctx.moveTo(Math.round(w/2)+0.5, 0); ctx.lineTo(Math.round(w/2)+0.5, h)
                        ctx.moveTo(0, Math.round(h/2)+0.5); ctx.lineTo(w, Math.round(h/2)+0.5)
                        ctx.stroke()

                        // Lissajous: L drives x, R drives y
                        const nL = panel.waveL.length
                        const nR = panel.waveR.length
                        const n = Math.min(nL, nR)
                        if (n > 1) {
                            const ax = (w - 8) / 2, ay = (h - 8) / 2
                            ctx.strokeStyle = panel.traceColor
                            ctx.lineWidth = 1.4
                            ctx.beginPath()
                            for (let i = 0; i < n; i++) {
                                const px = w / 2 + panel.waveL[i] * ax
                                const py = h / 2 - panel.waveR[i] * ay
                                if (i === 0) ctx.moveTo(px, py)
                                else ctx.lineTo(px, py)
                            }
                            ctx.stroke()
                        }

                        ctx.fillStyle = Qt.rgba(Commons.Color.muted.r, Commons.Color.muted.g, Commons.Color.muted.b, 0.9)
                        ctx.font = Commons.Style.font.caption + "px " + Commons.Style.font.family
                        ctx.textAlign = "left"
                        ctx.fillText("XY · L→x R→y", 4, h - 4)
                    }
                }

                // Double-click: reset view (test6 'R')
                MouseArea {
                    anchors.fill: parent
                    onDoubleClicked: panel.resetView()
                }
            }

            // Bottom hint
            Text {
                id: hintLabel
                anchors.horizontalCenter: parent.horizontalCenter
                text: "scroll: gain · ctrl: level · shift: hyst · alt: cycles · WIN: window · dbl-click: reset"
                color: Qt.darker(Commons.Color.muted, 1.3)
                font.family: Commons.Style.font.family
                font.pixelSize: Commons.Style.font.caption
            }
        }

        Column {
            id: statusCol
            visible: false
            Text { font.pixelSize: Commons.Style.font.caption; text: "X" }
        }
    }

    // Reusable trace canvas: graticule + tint + truth band + hold + phosphor
    component ScopeCanvas: Canvas {
        id: scopeCanvasComp

        property var wave: []
        property string chanLabel: ""
        property bool showLabels: false
        property bool phosReset: true
        property var peakHoldY: []
        property real lastPaintMs: 0

        antialiasing: true

        onPaint: {
            const ctx = getContext("2d")
            const w = width, h = height
            const mid = h / 2
            const nowMs = Date.now()
            const dt = scopeCanvasComp.lastPaintMs > 0 ? (nowMs - scopeCanvasComp.lastPaintMs) / 1000.0 : 0.033
            scopeCanvasComp.lastPaintMs = nowMs

            if (panel.phosEnabled && !scopeCanvasComp.phosReset) {
                ctx.reset()
                ctx.fillStyle = Qt.rgba(Commons.Color.popups.background.r, Commons.Color.popups.background.g, Commons.Color.popups.background.b, 0.35)
                ctx.fillRect(0, 0, w, h)
            } else {
                ctx.reset()
                ctx.clearRect(0, 0, w, h)
                scopeCanvasComp.phosReset = false
            }

            // Graticule: 10 cols × 2 rows per half-display
            ctx.strokeStyle = Qt.rgba(Commons.Color.muted.r, Commons.Color.muted.g, Commons.Color.muted.b, 0.22)
            ctx.lineWidth = 1
            for (let gx = 1; gx < 10; gx++) {
                const x = Math.round((w / 10) * gx) + 0.5
                ctx.beginPath(); ctx.moveTo(x, 0); ctx.lineTo(x, h); ctx.stroke()
            }
            // Center line (0V) — brighter
            ctx.strokeStyle = Qt.rgba(Commons.Color.muted.r, Commons.Color.muted.g, Commons.Color.muted.b, 0.4)
            ctx.beginPath()
            ctx.moveTo(0, Math.round(mid) + 0.5)
            ctx.lineTo(w, Math.round(mid) + 0.5)
            ctx.stroke()

            const n = wave.length
            if (n > 1) {
                const amp = h / 2 - 3
                const step = w / (n - 1)
                const col = panel.traceColor

                // Peak-hold envelope (silly.py PeakHold)
                if (panel.holdEnabled) {
                    if (scopeCanvasComp.peakHoldY.length !== n)
                        scopeCanvasComp.peakHoldY = new Array(n).fill(mid)
                    const fall = 30 * dt
                    ctx.fillStyle = Qt.rgba(col.r, col.g, col.b, 0.4)
                    for (let i = 0; i < n; i++) {
                        const y = mid - wave[i] * amp
                        const prev = scopeCanvasComp.peakHoldY[i]
                        let held = Math.abs(mid - prev) > Math.abs(mid - y) ? prev : y
                        const dev = mid - held
                        const decayed = Math.abs(dev) > 0.01 ? dev - Math.sign(dev) * Math.min(Math.abs(dev), fall) : 0
                        held = mid - decayed
                        scopeCanvasComp.peakHoldY[i] = held
                        if (i % 2 === 0) ctx.fillRect(i * step - 0.5, held - 0.5, 1.5, 1.5)
                    }
                }

                if (panel.truthMode) {
                    // Truth: per-pixel min/max band (silly.py downsample_minmax)
                    ctx.strokeStyle = col
                    ctx.lineWidth = 1
                    ctx.beginPath()
                    const pxPer = Math.max(1, Math.round(w / n))
                    for (let x = 0; x < w; x += 1) {
                        const i0 = Math.floor((x / w) * n)
                        const i1 = Math.max(i0 + 1, Math.floor(((x + 1) / w) * n))
                        let lo = 1, hi = -1
                        for (let i = i0; i < i1 && i < n; i++) {
                            const v = wave[i]
                            if (v < lo) lo = v
                            if (v > hi) hi = v
                        }
                        if (hi < lo) continue
                        const ylo = mid - hi * amp
                        const yhi = mid - lo * amp
                        ctx.moveTo(x + 0.5, ylo)
                        ctx.lineTo(x + 0.5, yhi)
                    }
                    ctx.stroke()
                } else {
                    // Line trace
                    ctx.strokeStyle = col
                    ctx.lineWidth = 2
                    ctx.beginPath()
                    for (let i = 0; i < n; i++) {
                        const y = mid - wave[i] * amp
                        if (i === 0) ctx.moveTo(0, y)
                        else ctx.lineTo(i * step, y)
                    }
                    ctx.stroke()
                }

                // Channel tag
                ctx.fillStyle = Qt.rgba(col.r, col.g, col.b, 0.8)
                ctx.font = "bold " + Commons.Style.font.caption + "px " + Commons.Style.font.family
                ctx.textAlign = "left"
                ctx.fillText(chanLabel, 4, 12)
            }

            // Graticule labels on bottom canvas only
            if (showLabels) {
                ctx.fillStyle = Qt.rgba(Commons.Color.muted.r, Commons.Color.muted.g, Commons.Color.muted.b, 0.9)
                ctx.font = Commons.Style.font.caption + "px " + Commons.Style.font.family
                const msDiv = panel.winMs > 0 ? (panel.winMs / 10) : 0
                ctx.textAlign = "left"
                ctx.fillText(msDiv > 0 ? (msDiv >= 1 ? msDiv.toFixed(1) + " ms/div" : (msDiv * 1000).toFixed(0) + " µs/div") : "—", 4, h - 4)
                ctx.textAlign = "right"
                const vDiv = (panel.gain * (panel.agcEnabled ? panel.agcGain : 1.0)) > 0 ? 0.5 / (panel.gain * (panel.agcEnabled ? panel.agcGain : 1.0)) : 0.5
                ctx.fillText("0.5V×" + vDiv.toFixed(1) + " " + chanLabel, w - 4, h - 4)
            }
        }
    }

    // Header toggle: neutral chrome, accent only when active (data-viz)
    component ToggleText: Text {
        property string label: ""
        property bool active: false
        property bool accentWhenActive: true
        property bool tinted: false

        text: label
        color: !active ? Qt.darker(Commons.Color.muted, 1.0)
             : tinted ? panel.traceColor
             : accentWhenActive ? Commons.Color.accent
             : Commons.Color.popups.text
        font.family: Commons.Style.font.family
        font.pixelSize: Commons.Style.font.caption
        font.bold: active

        signal clicked()

        MouseArea {
            anchors.fill: parent
            cursorShape: Qt.PointingHandCursor
            onClicked: parent.clicked()
        }
    }
}
