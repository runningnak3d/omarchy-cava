import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import "CavaOutlineBorder.qml" as OB

// Oscilloscope panel — ported from Brian Rook's silly.py TUI scope.
// Python (scope-capture.py) handles DSP: trigger, period lock, alignment,
// resampling. QML Canvas handles rendering: waveform traces, graticule,
// color. Opens on middle-click of the cava meter.
PopupWindow {
    id: panel

    property var anchorWidget: null
    property string barPosition: "bottom"
    property real stackOffset: 0  // set by parent when stacking with other panels
    property int margin: 6

    // Scope state
    property real gain: 1.0
    property bool lockMode: true
    property var waveL: []      // normalized -1.0 to 1.0
    property var waveR: []
    property bool triggered: false
    property real freq: 0
    property int samples: 256

    // Hyprland outline
    property real outlineWidth: 2
    property var outlineColors: ["#ee26a269", "#ee2ec27e"]
    property real outlineAngle: 45

    // Colors (from silly.py peak-based tinting)
    readonly property color traceColor: Color.accent
    readonly property color traceColor2: Qt.darker(Color.accent, 1.4)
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
            " --gain " + panel.gain + (panel.lockMode ? " --lock" : " --no-lock")]
        stdout: SplitParser {
            onRead: function(data) {
                try {
                    const o = JSON.parse(data)
                    if (o.error !== undefined) return
                    panel.waveL = o.l || []
                    panel.waveR = o.r || []
                    panel.triggered = o.trig || false
                    panel.freq = o.freq || 0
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
                restartScope()
            }
        }

        function restartScope() {
            scopeProc.running = false
            scopeRespawn.restart()
        }

        Column {
            anchors.fill: parent
            anchors.margins: Style.spacing.popupPadding + panel.outlineWidth
            spacing: Style.space(8)

            // Header: status + controls
            Row {
                width: parent.width
                spacing: Style.space(8)

                Text {
                    text: panel.triggered ? "TRIG" : "FREE"
                    color: panel.triggered ? Color.accent : Qt.darker(Color.muted, 1.2)
                    font.family: Style.font.family
                    font.pixelSize: Style.font.caption
                    font.bold: true
                }

                Text {
                    text: panel.freq > 0 ? panel.freq.toFixed(0) + " Hz" : "—"
                    color: Qt.darker(Color.popups.text, 1.4)
                    font.family: Style.font.family
                    font.pixelSize: Style.font.caption
                }

                Item { width: parent.width - lockLabel.implicitWidth - gainLabel.implicitWidth - trigLabel.implicitWidth - freqLabel.implicitWidth - scopeClose.implicitWidth - Style.space(28); height: 1 }

                Text {
                    id: gainLabel
                    text: "×" + panel.gain.toFixed(1)
                    color: Color.popups.text
                    font.family: Style.font.family
                    font.pixelSize: Style.font.caption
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
                            parent.parent.parent.parent.restartScope()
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
                        onClicked: {
                            panel.closePanel("close-btn")
                        }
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

                    onPaint: {
                        const ctx = getContext("2d")
                        ctx.reset()
                        ctx.clearRect(0, 0, width, height)

                        const w = width
                        const h = height
                        const mid = h / 2

                        // Graticule (from silly.py: grid + center line)
                        ctx.strokeStyle = Qt.rgba(Color.muted.r, Color.muted.g, Color.muted.b, 0.3)
                        ctx.lineWidth = 1

                        // Center line (0V)
                        ctx.beginPath()
                        ctx.moveTo(0, mid)
                        ctx.lineTo(w, mid)
                        ctx.stroke()

                        // Vertical grid lines (4 divisions)
                        for (let gx = 1; gx < 4; gx++) {
                            const x = (w / 4) * gx
                            ctx.beginPath()
                            ctx.moveTo(x, 0)
                            ctx.lineTo(x, h)
                            ctx.stroke()
                        }

                        // Horizontal grid lines (25%, 75%)
                        ctx.beginPath()
                        ctx.moveTo(0, h * 0.25); ctx.lineTo(w, h * 0.25)
                        ctx.moveTo(0, h * 0.75); ctx.lineTo(w, h * 0.75)
                        ctx.stroke()

                        // Draw channel R (dimmed, behind L)
                        if (panel.waveR.length > 1) {
                            ctx.strokeStyle = Qt.rgba(traceColor2.r, traceColor2.g, traceColor2.b, 0.4)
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

                        // Draw channel L (accent, front)
                        if (panel.waveL.length > 1) {
                            ctx.strokeStyle = traceColor
                            ctx.lineWidth = 2
                            ctx.beginPath()
                            const stepL = w / (panel.waveL.length - 1)
                            for (let i = 0; i < panel.waveL.length; i++) {
                                const y = mid - panel.waveL[i] * (h / 2 - 4)
                                if (i === 0) ctx.moveTo(0, y)
                                else ctx.lineTo(i * stepL, y)
                            }
                            ctx.stroke()
                        }
                    }

                    readonly property color traceColor: panel.traceColor
                    readonly property color traceColor2: panel.traceColor2
                    readonly property color gridColor: panel.gridColor
                }
            }

            // Bottom hint
            Text {
                id: hintLabel
                anchors.horizontalCenter: parent.horizontalCenter
                text: "scroll: gain · click LOCK/ROLL to toggle trigger"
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
