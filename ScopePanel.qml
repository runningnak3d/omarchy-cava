import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import "CavaOutlineBorder.qml" as OB

// Oscilloscope panel — ported from Brian Rook's silly.py "Lab Bench" edition.
// Python (scope-capture.py) handles DSP: sub-sample Schmitt trigger, Super
// Latch period lock, crosstalk cancel, EMA. QML Canvas handles rendering:
// peak-tinted traces, phosphor persistence, peak-hold envelope, graticule.
// Opens on middle-click of the cava meter.
PopupWindow {
    id: panel

    property var anchorWidget: null
    property string barPosition: "bottom"
    property int margin: 6

    // Scope state
    property real gain: 1.0
    property bool lockMode: true
    property string trigChan: "L"          // L / R / M
    property bool tintEnabled: true        // peak tint (green→yellow→red)
    property bool phosEnabled: false       // phosphor persistence
    property bool holdEnabled: false       // peak-hold envelope
    property bool xtalkEnabled: false      // crosstalk cancel
    property bool smoothEnabled: false     // EMA trace smoothing
    property var waveL: []                 // normalized -1.0 to 1.0
    property var waveR: []
    property bool triggered: false
    property real freq: 0
    property real peak: 0
    property real winMs: 0
    property int samples: 256

    // Peak tint color state (smoothed like silly.py: 25% old + 75% new)
    property real tintR: 60
    property real tintG: 255
    property real tintB: 0

    // Hyprland outline
    property real outlineWidth: 2
    property var outlineColors: ["#ee26a269", "#ee2ec27e"]
    property real outlineAngle: 45

    readonly property color gridColor: Qt.rgba(Color.muted.r, Color.muted.g, Color.muted.b, 0.3)

    visible: false
    implicitWidth: Style.space(500)
    implicitHeight: Style.space(480)
    color: "transparent"

    function openPanel() {
        visible = true
        scopeProc.running = true
    }

    function closePanel(reason) {
        if (reason) console.log("SCOPE close:", reason)
        visible = false
        scopeProc.running = false
    }

    function restartScope() {
        scopeProc.running = false
        scopeRespawn.restart()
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
        // Smooth toward new color: 25% old, 75% new (from silly.py main loop)
        panel.tintR = 0.25 * panel.tintR + 0.75 * r
        panel.tintG = 0.25 * panel.tintG + 0.75 * g
        panel.tintB = 0.25 * panel.tintB + 0.75 * 0
    }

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

    // Scope data process
    Process {
        id: scopeProc
        running: false
        command: ["bash", "-c",
            "exec python3 '" + scopeHelperPath() + "' --width " + panel.samples +
            " --gain " + panel.gain + " --trigger-channel " + panel.trigChan +
            (panel.lockMode ? " --lock" : " --no-lock") +
            (panel.xtalkEnabled ? " --crosstalk 0.06" : "") +
            (panel.smoothEnabled ? " --ema 0.35" : "")]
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
                    if (panel.tintEnabled) panel.updateTint(panel.peak)
                    scopeCanvas.requestPaint()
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
        radius: Style.cornerRadius
        color: Color.popups.background
        border.width: 0

        CavaOutlineBorder {
            anchors.fill: parent
            z: 100
            borderWidth: panel.outlineWidth
            colors: panel.outlineColors
            gradientAngle: panel.outlineAngle
            radius: Style.cornerRadius
        }

        // Scroll wheel: gain
        WheelHandler {
            onWheel: function(wheel) {
                if (wheel.angleDelta.y > 0)
                    panel.gain = Math.min(8.0, panel.gain * 1.2)
                else
                    panel.gain = Math.max(0.1, panel.gain / 1.2)
                panel.restartScope()
            }
        }

        Column {
            anchors.fill: parent
            anchors.margins: Style.spacing.popupPadding + panel.outlineWidth
            spacing: Style.space(8)

            // Header: status + controls
            Row {
                width: parent.width
                spacing: Style.space(10)

                Text {
                    id: trigLabel
                    text: panel.triggered ? "TRIG" : "FREE"
                    color: panel.triggered ? Color.accent : Qt.darker(Color.muted, 1.2)
                    font.family: Style.font.family
                    font.pixelSize: Style.font.caption
                    font.bold: true
                }

                Text {
                    id: freqLabel
                    text: panel.freq > 0 ? panel.freq.toFixed(0) + " Hz" : "—"
                    color: Qt.darker(Color.popups.text, 1.4)
                    font.family: Style.font.family
                    font.pixelSize: Style.font.caption
                }

                Item { width: parent.width - trigLabel.implicitWidth - freqLabel.implicitWidth - gainLabel.implicitWidth - chanLabel.implicitWidth - tintLabel.implicitWidth - phosLabel.implicitWidth - holdLabel.implicitWidth - lockLabel.implicitWidth - scopeClose.implicitWidth - Style.space(70); height: 1 }

                Text {
                    id: gainLabel
                    text: "×" + panel.gain.toFixed(1)
                    color: Color.popups.text
                    font.family: Style.font.family
                    font.pixelSize: Style.font.caption
                }

                Text {
                    id: chanLabel
                    text: "CH:" + panel.trigChan
                    color: panel.trigChan === "L" ? Color.accent : Color.popups.text
                    font.family: Style.font.family
                    font.pixelSize: Style.font.caption

                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            const order = ["L", "R", "M"]
                            panel.trigChan = order[(order.indexOf(panel.trigChan) + 1) % 3]
                            panel.restartScope()
                        }
                    }
                }

                Text {
                    id: tintLabel
                    text: "TINT"
                    color: panel.tintEnabled ? Qt.rgba(panel.tintR / 255, panel.tintG / 255, panel.tintB / 255, 1.0) : Qt.darker(Color.muted, 1.0)
                    font.family: Style.font.family
                    font.pixelSize: Style.font.caption
                    font.bold: panel.tintEnabled

                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            panel.tintEnabled = !panel.tintEnabled
                            if (!panel.tintEnabled) { panel.tintR = 60; panel.tintG = 255; panel.tintB = 0 }
                        }
                    }
                }

                Text {
                    id: phosLabel
                    text: "PHOS"
                    color: panel.phosEnabled ? Color.accent : Qt.darker(Color.muted, 1.0)
                    font.family: Style.font.family
                    font.pixelSize: Style.font.caption
                    font.bold: panel.phosEnabled

                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            panel.phosEnabled = !panel.phosEnabled
                            scopeCanvas.phosReset = true
                            scopeCanvas.requestPaint()
                        }
                    }
                }

                Text {
                    id: holdLabel
                    text: "HOLD"
                    color: panel.holdEnabled ? Color.accent : Qt.darker(Color.muted, 1.0)
                    font.family: Style.font.family
                    font.pixelSize: Style.font.caption
                    font.bold: panel.holdEnabled

                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            panel.holdEnabled = !panel.holdEnabled
                            if (!panel.holdEnabled) scopeCanvas.peakHoldY = []
                        }
                    }
                }

                Text {
                    id: lockLabel
                    text: panel.lockMode ? "LOCK" : "ROLL"
                    color: panel.lockMode ? Color.accent : Qt.darker(Color.muted, 1.0)
                    font.family: Style.font.family
                    font.pixelSize: Style.font.caption
                    font.bold: true

                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            panel.lockMode = !panel.lockMode
                            panel.restartScope()
                        }
                    }
                }

                // Close button (×) — z above WheelHandler so clicks work
                Text {
                    id: scopeClose
                    text: "×"
                    color: scopeCloseHover.containsMouse ? Color.accent : Qt.darker(Color.muted, 1.0)
                    font.family: Style.font.family
                    font.pixelSize: Style.font.subtitle
                    font.bold: true
                    z: 200

                    MouseArea {
                        id: scopeCloseHover
                        anchors.fill: parent
                        hoverEnabled: true
                        z: 200
                        cursorShape: Qt.PointingHandCursor
                        onClicked: panel.closePanel("close-btn")
                    }
                }
            }

            // Canvas: waveform display
            Item {
                id: scopeArea
                width: parent.width
                height: parent.height - headerRow.implicitHeight - hintLabel.implicitHeight - Style.space(16)
                clip: true

                Canvas {
                    id: scopeCanvas
                    anchors.fill: parent
                    antialiasing: true

                    // Phosphor persistence state
                    property bool phosReset: true
                    // Peak-hold envelope state (y px per x column)
                    property var peakHoldY: []
                    property real lastPaintMs: 0

                    onPaint: {
                        const ctx = getContext("2d")
                        const w = width
                        const h = height
                        const mid = h / 2
                        const nowMs = Date.now()
                        const dt = scopeCanvas.lastPaintMs > 0 ? (nowMs - scopeCanvas.lastPaintMs) / 1000.0 : 0.033
                        scopeCanvas.lastPaintMs = nowMs

                        // Phosphor: fade toward bg instead of hard clear
                        if (panel.phosEnabled && !scopeCanvas.phosReset) {
                            ctx.reset()
                            ctx.fillStyle = Qt.rgba(Color.popups.background.r, Color.popups.background.g, Color.popups.background.b, 0.35)
                            ctx.fillRect(0, 0, w, h)
                        } else {
                            ctx.reset()
                            ctx.clearRect(0, 0, w, h)
                            scopeCanvas.phosReset = false
                        }

                        // Graticule: 10 cols × 4 rows (real scope layout)
                        ctx.strokeStyle = Qt.rgba(Color.muted.r, Color.muted.g, Color.muted.b, 0.22)
                        ctx.lineWidth = 1
                        for (let gx = 1; gx < 10; gx++) {
                            const x = Math.round((w / 10) * gx) + 0.5
                            ctx.beginPath()
                            ctx.moveTo(x, 0)
                            ctx.lineTo(x, h)
                            ctx.stroke()
                        }
                        for (let gy = 1; gy < 4; gy++) {
                            const y = Math.round((h / 4) * gy) + 0.5
                            ctx.beginPath()
                            ctx.moveTo(0, y)
                            ctx.lineTo(w, y)
                            ctx.stroke()
                        }
                        // Center line (0V) — brighter
                        ctx.strokeStyle = Qt.rgba(Color.muted.r, Color.muted.g, Color.muted.b, 0.4)
                        ctx.beginPath()
                        ctx.moveTo(0, Math.round(mid) + 0.5)
                        ctx.lineTo(w, Math.round(mid) + 0.5)
                        ctx.stroke()

                        // Trace colors: peak tint or neutral accent
                        const colL = panel.tintEnabled
                            ? Qt.rgba(panel.tintR / 255, panel.tintG / 255, panel.tintB / 255, 1.0)
                            : Color.accent
                        const colR = Qt.rgba(colL.r, colL.g, colL.b, 0.35)

                        // Compute L trace y values
                        const nL = panel.waveL.length
                        const yL = []
                        if (nL > 1) {
                            const amp = h / 2 - 4
                            const step = w / (nL - 1)
                            for (let i = 0; i < nL; i++)
                                yL.push(mid - panel.waveL[i] * amp)
                        }

                        // Peak-hold envelope (from silly.py PeakHold: hold + fall)
                        if (panel.holdEnabled && yL.length > 0) {
                            if (scopeCanvas.peakHoldY.length !== yL.length) {
                                scopeCanvas.peakHoldY = new Array(yL.length).fill(mid)
                            }
                            const fall = 30 * dt  // px/s fall rate
                            ctx.fillStyle = Qt.rgba(colL.r, colL.g, colL.b, 0.45)
                            for (let i = 0; i < yL.length; i++) {
                                // Track the extreme (furthest from mid)
                                const prev = scopeCanvas.peakHoldY[i]
                                const prevDev = mid - prev, curDev = mid - yL[i]
                                let held = Math.abs(prevDev) > Math.abs(curDev) ? prev : yL[i]
                                // Decay toward mid
                                const dev = mid - held
                                const decayed = Math.abs(dev) > 0.01 ? dev - Math.sign(dev) * Math.min(Math.abs(dev), fall) : 0
                                held = mid - decayed
                                scopeCanvas.peakHoldY[i] = held
                                if (i % 2 === 0) ctx.fillRect(i * (w / (yL.length - 1)) - 0.5, held - 0.5, 1.5, 1.5)
                            }
                        }

                        // Draw channel R (dimmed, behind L)
                        if (panel.waveR.length > 1) {
                            ctx.strokeStyle = colR
                            ctx.lineWidth = 1
                            ctx.beginPath()
                            const stepR = w / (panel.waveR.length - 1)
                            for (let i = 0; i < panel.waveR.length; i++) {
                                const y = mid - panel.waveR[i] * (h / 2 - 4)
                                if (i === 0) ctx.moveTo(0, y)
                                else ctx.lineTo(i * stepR, y)
                            }
                            ctx.stroke()
                        }

                        // Draw channel L (front, tinted)
                        if (yL.length > 1) {
                            ctx.strokeStyle = colL
                            ctx.lineWidth = 2
                            ctx.beginPath()
                            const stepL = w / (yL.length - 1)
                            for (let i = 0; i < yL.length; i++) {
                                if (i === 0) ctx.moveTo(0, yL[i])
                                else ctx.lineTo(i * stepL, yL[i])
                            }
                            ctx.stroke()
                        }

                        // Graticule labels: timebase + voltage
                        ctx.fillStyle = Qt.rgba(Color.muted.r, Color.muted.g, Color.muted.b, 0.9)
                        ctx.font = Style.font.caption + "px " + Style.font.family
                        ctx.textAlign = "left"
                        const msDiv = panel.winMs > 0 ? (panel.winMs / 10) : 0
                        ctx.fillText(msDiv > 0 ? (msDiv >= 1 ? msDiv.toFixed(1) + " ms/div" : (msDiv * 1000).toFixed(0) + " µs/div") : "—", 4, h - 4)
                        ctx.textAlign = "right"
                        ctx.fillText("0.5 V/div ×" + panel.gain.toFixed(1), w - 4, h - 4)
                    }
                }
            }

            // Bottom hint
            Text {
                id: hintLabel
                anchors.horizontalCenter: parent.horizontalCenter
                text: "scroll: gain · CH: trigger source · TINT/PHOS/HOLD: display · LOCK/ROLL: trigger"
                color: Qt.darker(Color.muted, 1.3)
                font.family: Style.font.family
                font.pixelSize: Style.font.caption
            }
        }

        Row {
            id: headerRow
            visible: false
            Text { font.pixelSize: Style.font.caption; text: "X" }
            Text { font.pixelSize: Style.font.caption; text: "X" }
        }
    }
}
