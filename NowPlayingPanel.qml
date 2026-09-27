import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Services.Mpris
import qs.Commons

// Now-Playing panel — hover the cava meter to reveal cover art, metadata,
// and transport controls. Follows the shell's media bar-widget design:
// BorderSurface card, Mpris players, Style typography.
// Dismissal mirrors the options menu: hover-leave with entry requirement.
PopupWindow {
    id: panel

    property var anchorWidget: null
    property string barPosition: "bottom"
    property int margin: 6

    readonly property var players: Mpris.players ? Mpris.players.values : []
    readonly property var activePlayer: {
        var best = null
        for (var i = 0; i < players.length; i++) {
            var p = players[i]
            if (p && (p.trackTitle || p.trackArtist)) {
                if (!best || (p.isPlaying && !best.isPlaying)) best = p
                else if (!best) best = p
            }
        }
        return best
    }
    readonly property string title: activePlayer ? (activePlayer.trackTitle || "") : ""
    readonly property string artist: activePlayer ? (activePlayer.trackArtist || "") : ""
    readonly property string album: activePlayer && activePlayer.trackAlbum ? activePlayer.trackAlbum : ""
    readonly property string artUrl: activePlayer && activePlayer.trackArtUrl ? activePlayer.trackArtUrl : ""
    readonly property bool isPlaying: activePlayer ? activePlayer.isPlaying : false

    // Interpolated playback position (µs) — Mpris updates ~1s via signal,
    // we smooth it for the progress bar
    property real trackedPosition: 0
    property real lastKnownPosition: 0
    property real lastPositionTime: 0

    onActivePlayerChanged: {
        if (activePlayer && activePlayer.positionSupported) {
            lastKnownPosition = activePlayer.position || 0
            trackedPosition = lastKnownPosition
            lastPositionTime = Date.now()
        }
    }

    Connections {
        target: panel.activePlayer
        function onPositionChanged() {
            if (panel.activePlayer && panel.activePlayer.positionSupported) {
                panel.lastKnownPosition = panel.activePlayer.position || 0
                panel.lastPositionTime = Date.now()
            }
        }
    }

    Timer {
        interval: 250
        running: panel.visible && panel.activePlayer
        repeat: true
        onTriggered: {
            // Try direct read every tick — more robust than signal-only
            if (panel.activePlayer) {
                const pos = panel.activePlayer.position
                if (isFinite(pos) && pos >= 0) {
                    panel.lastKnownPosition = pos
                    panel.lastPositionTime = Date.now()
                }
            }
            if (panel.isPlaying) {
                const elapsed = (Date.now() - panel.lastPositionTime) / 1000
                panel.trackedPosition = panel.lastKnownPosition + elapsed
            } else {
                panel.trackedPosition = panel.lastKnownPosition
            }
        }
    }

    function formatTime(sec) {
        const s = Math.floor(sec)
        const m = Math.floor(s / 60)
        return m + ":" + (s % 60 < 10 ? "0" : "") + (s % 60)
    }

    // Hyprland outline (same as options menu)
    property real outlineWidth: 2
    property var outlineColors: ["#ee26a269", "#ee2ec27e"]
    property real outlineAngle: 45

    visible: false
    implicitWidth: Style.space(320)
    implicitHeight: contentCol.implicitHeight + Style.spacing.popupPadding * 2 + outlineWidth * 2
    color: "transparent"

    property bool pointerEntered: false

    // Shared lyrics service
    property var lyricsService: LyricsService {}

    // Emitted when cover art is clicked — CavaMeter opens LyricsPanel
    signal coverArtClicked()

    function openPanel() {
        leaveTimer.stop()
        visible = true
        // Initialize position immediately — don't wait for the first Timer tick
        if (activePlayer) {
            const pos = activePlayer.position
            if (isFinite(pos) && pos >= 0) {
                lastKnownPosition = pos
                trackedPosition = pos
                lastPositionTime = Date.now()
            }
        }
    }

    function closePanel(reason) {
        if (reason) console.log("CAVAPANEL close:", reason)
        visible = false
        leaveTimer.stop()
        pointerEntered = false
    }

    // Dismissal: pointer must have entered, then left
    Timer {
        id: leaveTimer
        interval: 500
        repeat: false
        onTriggered: panel.closePanel("leave")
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
            let localX = target.width / 2 - w / 2
            let localY = target.height + panel.margin

            if (panel.barPosition === "bottom") {
                localY = -h - panel.margin
            } else if (panel.barPosition === "left") {
                localX = target.width + panel.margin
                localY = target.height / 2 - h / 2
            } else if (panel.barPosition === "right") {
                localX = -w - panel.margin
                localY = target.height / 2 - h / 2
            }

            const point = panel.anchorWindow.contentItem.mapFromItem(target, localX, localY)

            if (panel.barPosition === "top" || panel.barPosition === "bottom") {
                point.x = Math.max(panel.margin, Math.min(point.x, panel.anchorWindow.width - w - panel.margin))
            } else {
                point.y = Math.max(panel.margin, Math.min(point.y, panel.anchorWindow.height - h - panel.margin))
            }

            panelAnchor.rect.x = Math.round(point.x)
            panelAnchor.rect.y = Math.round(point.y)
        }
    }

    // Hyprland outline values (live)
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
                } else {
                    const flat = line.match(/^AB rgb\(([0-9a-fA-F]{6})\)/)
                    if (flat) {
                        panel.outlineColors = ["#ff" + flat[1], "#ff" + flat[1]]
                        panel.outlineAngle = 0
                    }
                }
            }
        }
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

        HoverHandler {
            id: panelHover
            acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
            onHoveredChanged: {
                if (hovered) {
                    panel.pointerEntered = true
                    leaveTimer.stop()
                } else if (panel.pointerEntered && panel.visible) {
                    leaveTimer.restart()
                }
            }
        }

        Column {
            id: contentCol
            anchors.fill: parent
            anchors.margins: Style.spacing.popupPadding + panel.outlineWidth
            spacing: Style.space(10)

            // Cover art + metadata side by side
            Row {
                width: parent.width
                spacing: Style.space(12)

                // Cover art (see Ui media bar-widget: BorderSurface + Image)
                Rectangle {
                    id: artFrame
                    width: Style.space(64)
                    height: Style.space(64)
                    radius: Style.cornerRadius > 0 ? Style.space(4) : 0
                    color: Color.muted
                    clip: true

                    // Click cover art -> lyrics panel
                    signal clicked()
                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            // Emit signal — CavaMeter opens the sibling LyricsPanel
                            panel.coverArtClicked()
                        }
                    }

                    Image {
                        anchors.fill: parent
                        anchors.margins: Style.space(2)
                        fillMode: Image.PreserveAspectCrop
                        asynchronous: true
                        source: panel.artUrl
                        visible: panel.artUrl !== ""
                    }

                    // Music note placeholder (matching the shell's 󰝚)
                    Text {
                        anchors.centerIn: parent
                        visible: panel.artUrl === ""
                        text: "󰝚"
                        color: Color.popups.text
                        font.family: Style.font.family
                        font.pixelSize: Style.font.title
                        opacity: 0.5
                    }
                }

                Column {
                    width: parent.width - artFrame.width - Style.space(12)
                    spacing: Style.space(2)
                    anchors.verticalCenter: parent.verticalCenter

                    // Title: scrolls horizontally when it overflows
                    Item {
                        width: parent.width
                        height: titleText.implicitHeight
                        clip: true

                        Text {
                            id: titleText
                            text: (panel.title || "Nothing playing") + (needsScroll ? "    " : "")
                            color: Color.popups.text
                            font.family: Style.font.family
                            font.pixelSize: Style.font.subtitle
                            font.bold: true
                            textFormat: Text.PlainText
                            x: 0

                            readonly property bool needsScroll: implicitWidth > parent.width
                            readonly property real scrollRange: needsScroll ? implicitWidth - parent.width : 0
                            readonly property int scrollDuration: Math.max(4000, scrollRange * 45)

                            onTextChanged: {
                                titleScroll.stop()
                                titleScroll.restart()
                            }
                        }

                        SequentialAnimation {
                            id: titleScroll
                            running: titleText.needsScroll
                            loops: Animation.Infinite

                            // Snap back to the start position first, THEN
                            // pause while the title is visible at x=0
                            PropertyAction {
                                target: titleText
                                property: "x"
                                value: 0
                            }
                            PauseAnimation { duration: 2325 }
                            NumberAnimation {
                                target: titleText
                                property: "x"
                                to: -(titleText.scrollRange + Style.space(12))
                                duration: titleText.scrollDuration
                                easing.type: Easing.Linear
                            }
                        }
                    }

                    Text {
                        text: panel.artist
                        color: Qt.darker(Color.popups.text, 1.4)
                        font.family: Style.font.family
                        font.pixelSize: Style.font.body
                        elide: Text.ElideRight
                        width: parent.width
                        textFormat: Text.PlainText
                        visible: panel.artist !== ""
                    }

                    Text {
                        text: panel.album
                        color: Qt.darker(Color.popups.text, 1.6)
                        font.family: Style.font.family
                        font.pixelSize: Style.font.caption
                        elide: Text.ElideRight
                        width: parent.width
                        textFormat: Text.PlainText
                        visible: panel.album !== ""
                    }
                }
            }

            // Progress bar (elapsed / total) — hidden when player
            // doesn't report length (e.g., Firefox Mpris)
            Column {
                visible: panel.activePlayer && (panel.activePlayer.length || 0) > 0
                width: parent.width
                spacing: Style.space(3)

                Rectangle {
                    id: progressTrack
                    width: parent.width
                    height: Style.space(4)
                    radius: height / 2
                    color: Qt.darker(Color.muted, 1.3)
                    clip: true

                    Rectangle {
                        id: progressFill
                        // Direct binding — no intermediate property
                        readonly property real frac: {
                            if (!panel.activePlayer) return 0
                            const total = panel.activePlayer.length || 0
                            if (total <= 0 || !isFinite(panel.trackedPosition)) return 0
                            return Math.max(0, Math.min(1, panel.trackedPosition / total))
                        }
                        width: progressTrack.width * frac
                        height: progressTrack.height
                        radius: progressTrack.radius
                        color: Color.accent
                        Behavior on width { NumberAnimation { duration: 200; easing.type: Easing.Linear } }
                    }
                }

                Row {
                    width: parent.width

                    Text {
                        text: panel.activePlayer && panel.activePlayer.positionSupported
                            && (panel.activePlayer.length || 0) > 0
                            ? formatTime(panel.trackedPosition) : "—:—"
                        color: Qt.darker(Color.popups.text, 1.5)
                        font.family: Style.font.family
                        font.pixelSize: Style.font.caption
                    }
                    Item { width: parent.width - timeElapsed.implicitWidth - timeTotal.implicitWidth; height: 1 }
                    Text {
                        id: timeTotal
                        text: panel.activePlayer && panel.activePlayer.lengthSupported
                            ? formatTime(panel.activePlayer.length || 0) : "0:00"
                        color: Qt.darker(Color.popups.text, 1.5)
                        font.family: Style.font.family
                        font.pixelSize: Style.font.caption
                        anchors.right: parent.right
                    }
                }
            }

            // Transport controls (matching the shell's media bar-widget)
            Row {
                anchors.horizontalCenter: parent.horizontalCenter
                spacing: Style.space(16)

                // Previous (󰒮)
                Text {
                    text: "󰒮"
                    color: panel.activePlayer && panel.activePlayer.canGoPrevious ? Color.popups.text : Qt.darker(Color.muted, 1.5)
                    font.family: Style.font.family
                    font.pixelSize: Style.font.title
                    opacity: panel.activePlayer && panel.activePlayer.canGoPrevious ? 1.0 : 0.4

                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: if (panel.activePlayer && panel.activePlayer.canGoPrevious) panel.activePlayer.previous()
                    }
                }

                // Play/Pause (󰏤 / 󰐊)
                Text {
                    text: panel.isPlaying ? "󰏤" : "󰐊"
                    color: Color.popups.text
                    font.family: Style.font.family
                    font.pixelSize: Style.font.title
                    opacity: panel.activePlayer && (panel.activePlayer.canTogglePlaying || panel.activePlayer.canPlay || panel.activePlayer.canPause) ? 1.0 : 0.4

                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: if (panel.activePlayer) panel.activePlayer.togglePlaying()
                    }
                }

                // Next (󰒭)
                Text {
                    text: "󰒭"
                    color: panel.activePlayer && panel.activePlayer.canGoNext ? Color.popups.text : Qt.darker(Color.muted, 1.5)
                    font.family: Style.font.family
                    font.pixelSize: Style.font.title
                    opacity: panel.activePlayer && panel.activePlayer.canGoNext ? 1.0 : 0.4

                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: if (panel.activePlayer && panel.activePlayer.canGoNext) panel.activePlayer.next()
                    }
                }
            }
        }
    }

    // LyricsPanel moved to CavaMeter as a sibling for stacking support
}
