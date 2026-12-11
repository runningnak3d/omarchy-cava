import QtQuick
import QtQuick.Controls
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Services.Mpris
import qs.Commons as Commons

// Lyrics panel — opens from a click on the cover art in NowPlayingPanel.
// Fetches from LRCLIB, displays time-synced lyrics with auto-scroll and
// click-to-seek. Falls back to plain lyrics or "not found".
// Design language follows the shell's popups: Card, Hyprland outline,
// Style typography, popups surface colors.
PopupWindow {
    id: panel

    property var anchorWidget: null
    property string barPosition: "bottom"
    property real stackOffset: 0  // set by parent when stacking with other panels
    property int margin: 6

    // Lyrics service (shared instance from NowPlayingPanel)
    property var lyricsService: null
    property var activePlayer: null

    // Hyprland outline (same as options menu)
    property real outlineWidth: 2
    property var outlineColors: ["#ee26a269", "#ee2ec27e"]
    property real outlineAngle: 45

    visible: false
    implicitWidth: Commons.Style.space(450)
    implicitHeight: Commons.Style.space(480)
    color: "transparent"


    // Interpolated position (shared timer with NowPlayingPanel pattern)
    property real trackedPosition: 0
    property real lastKnownPosition: 0
    property real lastPositionTime: 0

    // Validated track length — see NowPlayingPanel for the full story:
    // Firefox withholds mpris:length while playing and Quickshell reports
    // a position-tracking estimate; true lengths exceed the position.
    property real trackLength: 0

    function updateTrackLength() {
        if (!activePlayer) return
        const raw = activePlayer.length || 0
        if (raw > trackLength) {
            const gap = raw - trackedPosition
            if (gap > 30 || (trackedPosition < 5 && raw >= 15)) {
                trackLength = raw
            }
        }
        if (trackLength <= 0) requestExternalDuration()
    }

    function requestExternalDuration() {
        if (trackLength > 0 || !activePlayer || !lyricsService) return
        const url = lyricsService.trackUrlOf(activePlayer)
        if (!url || url.length === 0) return
        lyricsService.getDuration(url, function(dur) {
            if (dur > 0 && dur > trackLength && activePlayer) {
                if (dur >= trackedPosition - 2 || trackedPosition < 5) {
                    trackLength = dur
                }
            }
        })
    }

    // User-adjustable sync offset (seconds). Positive = highlight earlier,
    // negative = highlight later. Persists per-track in the service's cache.
    property real syncOffset: 0
    onSyncOffsetChanged: {
        if (lyricsService && activePlayer) {
            lyricsService.setSyncOffset(
                lyricsService.trackKey(activePlayer.trackArtist || "", activePlayer.trackTitle || "", activePlayer.trackAlbum || ""),
                syncOffset)
        }
    }

    // Raw line from binary search (no predictive snap)
    readonly property int rawActiveLine: lyricsService
        ? lyricsService.activeLineIndex(lyricsService.currentLines, trackedPosition + syncOffset)
        : -1

    // Intro countdown: seconds until the first lyric (when before it)
    readonly property real introRemaining: {
        if (!lyricsService || !lyricsService.synced) return -1
        if (lyricsService.currentLines.length === 0) return -1
        if (rawActiveLine >= 0) return -1
        const firstTime = lyricsService.currentLines[0].time
        const rem = firstTime - (trackedPosition + syncOffset)
        return rem > 0 ? rem : -1
    }

    // Gap countdown: seconds until the next lyric line (instrumental break)
    readonly property real gapRemaining: {
        if (!lyricsService || !lyricsService.synced) return 0
        const lines = lyricsService.currentLines
        if (lines.length === 0 || rawActiveLine < 0) return 0
        for (let i = rawActiveLine + 1; i < lines.length; i++) {
            if (lines[i].text.trim().length > 0) {
                const rem = lines[i].time - (trackedPosition + syncOffset)
                return rem > 0.1 ? rem : 0
            }
        }
        return 0
    }

    // Next lyric text (for the gap countdown preview)
    readonly property string gapNextText: {
        if (!lyricsService || !lyricsService.synced) return ""
        const lines = lyricsService.currentLines
        if (rawActiveLine < 0) return ""
        for (let i = rawActiveLine + 1; i < lines.length; i++) {
            if (lines[i].text.trim().length > 0) return lines[i].text
        }
        return ""
    }

    // Latched predictive snap: fires once when gapRemaining < 0.3s,
    // holds until raw position catches up. No oscillation.
    property int snappedLine: -1

    readonly property int activeLine: snappedLine >= 0 ? snappedLine : rawActiveLine

    // Word-level sync: estimate word timings for the active line
    readonly property var wordTimings: {
        if (!lyricsService || !lyricsService.synced) return []
        if (activeLine < 0) return []
        const lines = lyricsService.currentLines
        if (activeLine >= lines.length) return []
        // Find the next non-empty line's time for duration calculation
        let nextTime = lines[activeLine].time + 5  // fallback 5s
        for (let i = activeLine + 1; i < lines.length; i++) {
            if (lines[i].text.trim().length > 0) {
                nextTime = lines[i].time
                break
            }
        }
        return lyricsService.wordTimingsForLine(lines[activeLine], nextTime)
    }

    // Active word index within the current line (-1 = before, N = past all)
    readonly property int activeWord: {
        if (!lyricsService || wordTimings.length === 0) return -1
        return lyricsService.activeWordIndex(wordTimings, trackedPosition + syncOffset)
    }

    // Karaoke mode: show only the current/next lyric, not the full list
    property bool karaokeMode: false

    // Beat indicator: which "beat" (0-3) we're on during a gap
    readonly property int beatIndex: {
        if (gapRemaining <= 0) return -1
        return Math.floor((trackedPosition + syncOffset) * 2) % 4  // ~120 BPM
    }

    function openPanel(player, service) {
        activePlayer = player
        lyricsService = service
        visible = true
        trackLength = 0

        if (player && player.positionSupported) {
            lastKnownPosition = player.position || 0
            trackedPosition = lastKnownPosition
            lastPositionTime = Date.now()
        }

        if (service && player) {
            // Force a re-fetch on every open: a background bake may have
            // completed since this track's lyrics were last fetched.
            // (Cheap: in-memory cache hit + one localhost re-check.)
            service.currentKey = ""
            service.fetch(player.trackArtist || "", player.trackTitle || "",
                          player.trackAlbum || "", service.trackUrlOf(player))
            // Restore per-track sync offset
            syncOffset = service.getSyncOffset(
                service.trackKey(player.trackArtist || "", player.trackTitle || "", player.trackAlbum || ""))
        }
    }

    function closePanel(reason) {
        if (reason) console.log("LYRICSPANEL close:", reason)
        visible = false
    }

    // Position tracking
    Connections {
        target: panel.activePlayer
        function onPositionChanged() {
            if (panel.activePlayer && panel.activePlayer.positionSupported) {
                panel.lastKnownPosition = panel.activePlayer.position || 0
                panel.lastPositionTime = Date.now()
            }
        }
        function onTrackTitleChanged() {
            panel.snappedLine = -1
            panel.trackLength = 0   // new track — revalidate its length
            if (panel.lyricsService && panel.activePlayer) {
                const key = panel.lyricsService.trackKey(
                    panel.activePlayer.trackArtist || "",
                    panel.activePlayer.trackTitle || "",
                    panel.activePlayer.trackAlbum || "")
                panel.lyricsService.fetch(
                    panel.activePlayer.trackArtist || "",
                    panel.activePlayer.trackTitle || "",
                    panel.activePlayer.trackAlbum || "",
                    panel.lyricsService.trackUrlOf(panel.activePlayer))
                panel.syncOffset = panel.lyricsService.getSyncOffset(key)
            }
        }
    }

    Timer {
        interval: 200
        running: panel.visible && panel.activePlayer
        repeat: true
        onTriggered: {
            if (panel.activePlayer) {
                const pos = panel.activePlayer.position
                // Only accept reads that differ from the last known value —
                // stale D-Bus reads would reset interpolation and cause jitter.
                // And reject reads the validated length can't contain.
                if (isFinite(pos) && pos >= 0
                        && Math.abs(pos - panel.lastKnownPosition) > 0.05
                        && (panel.trackLength <= 0 || pos <= panel.trackLength + 10)) {
                    panel.lastKnownPosition = pos
                    panel.lastPositionTime = Date.now()
                }
            }
            if (panel.activePlayer && panel.activePlayer.isPlaying) {
                const elapsed = (Date.now() - panel.lastPositionTime) / 1000
                panel.trackedPosition = panel.lastKnownPosition + elapsed
            } else {
                panel.trackedPosition = panel.lastKnownPosition
            }
            panel.updateTrackLength()

            // Latched snap: fire once when countdown approaches zero
            if (panel.snappedLine < 0 && panel.gapRemaining > 0 && panel.gapRemaining < 0.4) {
                const lines = panel.lyricsService ? panel.lyricsService.currentLines : []
                for (let i = panel.rawActiveLine + 1; i < lines.length; i++) {
                    if (lines[i].text.trim().length > 0) {
                        panel.snappedLine = i
                        break
                    }
                }
            }
            // Release snap once raw position catches up (or seeked backwards)
            if (panel.snappedLine >= 0 && panel.rawActiveLine >= panel.snappedLine) {
                panel.snappedLine = -1
            }
        }
    }

    // Word-level upgrade poll: while the panel is open and the current
    // lyrics aren't word-level yet, re-check the daemon — a background
    // bake may have just finished. Swaps in the karaoke LRC live.
    Timer {
        interval: 15000
        running: panel.visible && panel.lyricsService &&
                 (!panel.lyricsService.synced || !panel.lyricsService.wordLevel)
        repeat: true
        onTriggered: {
            if (panel.lyricsService && panel.lyricsService.refreshLocal)
                panel.lyricsService.refreshLocal()
        }
    }

    // Track active line changes -> auto-scroll
    onActiveLineChanged: {
        if (activeLine >= 0 && lyricsService && lyricsService.synced) {
            lyricsView.positionViewAtIndex(activeLine, ListView.Center)
            lyricsView.currentIndex = activeLine
        }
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
            // Lyrics: RIGHT edge at meter center, extends LEFT
            let localX = target.width / 2 - w
            let localY = target.height + panel.margin
            if (panel.barPosition === "bottom") localY = -h - panel.margin
            else if (panel.barPosition === "left") { localX = target.width + panel.margin; localY = target.height / 2 - h / 2 }
            else if (panel.barPosition === "right") { localX = -w - panel.margin; localY = target.height / 2 - h / 2 }
            const point = panel.anchorWindow.contentItem.mapFromItem(target, localX, localY)
            if (panel.barPosition === "top" || panel.barPosition === "bottom")
                point.x = Math.max(panel.margin, Math.min(point.x, panel.anchorWindow.width - w - panel.margin))
            else
                point.y = Math.max(panel.margin, Math.min(point.y, panel.anchorWindow.height - h - panel.margin))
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
                    if (flat) { panel.outlineColors = ["#ff" + flat[1], "#ff" + flat[1]]; panel.outlineAngle = 0 }
                }
            }
        }
    }

    Rectangle {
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

        // Main layout: anchored sections (header top, content middle, controls bottom)
        Item {
            anchors.fill: parent
            anchors.margins: Commons.Style.spacing.popupPadding + panel.outlineWidth

            // Header (pinned to top): title line + status/toggle line
            Column {
                id: headerSection
                anchors.top: parent.top
                anchors.left: parent.left
                anchors.right: parent.right
                spacing: Commons.Style.space(4)
            Item {
                width: parent.width
                height: titleText.implicitHeight
                clip: true

                Text {
                    id: titleText
                    text: panel.activePlayer ? (panel.activePlayer.trackTitle || "Unknown") : "Unknown"
                    color: Commons.Color.popups.text
                    font.family: Commons.Style.font.family
                    font.pixelSize: Commons.Style.font.subtitle
                    font.bold: true
                    elide: Text.ElideRight
                    width: parent.width
                    textFormat: Text.PlainText
                }
            }

            // Header line 2: status + mode toggle
            Row {
                width: parent.width
                spacing: Commons.Style.space(8)

                Text {
                    id: statusText
                    text: panel.lyricsService
                        ? (panel.lyricsService.loading ? "…" :
                           panel.lyricsService.notFound ? "no lyrics" :
                           panel.lyricsService.synced
                               ? (panel.lyricsService.baking ? "synced · baking" : "synced")
                               : (panel.lyricsService.baking ? "baking…" : "plain"))
                        : ""
                    color: Qt.darker(Commons.Color.popups.text, 1.6)
                    font.family: Commons.Style.font.family
                    font.pixelSize: Commons.Style.font.caption
                }

                Item { width: parent.width - statusText.implicitWidth - modeToggle.implicitWidth - closeBtn.implicitWidth - Commons.Style.space(24); height: 1 }

                Text {
                    id: modeToggle
                    text: panel.karaokeMode ? "LYRICS" : "KARAOKE"
                    color: panel.karaokeMode ? Commons.Color.accent : Qt.darker(Commons.Color.muted, 1.0)
                    font.family: Commons.Style.font.family
                    font.pixelSize: Commons.Style.font.caption
                    font.bold: true

                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            panel.karaokeMode = !panel.karaokeMode
                            console.log("KARAOKE mode:", panel.karaokeMode)
                        }
                    }
                }

                // Close button (×) — z above handlers so clicks work
                Text {
                    id: closeBtn
                    text: "×"
                    color: closeHover.containsMouse ? Commons.Color.accent : Qt.darker(Commons.Color.muted, 1.0)
                    font.family: Commons.Style.font.family
                    font.pixelSize: Commons.Style.font.subtitle
                    font.bold: true
                    z: 200

                    MouseArea {
                        id: closeHover
                        anchors.fill: parent
                        hoverEnabled: true
                        z: 200
                        cursorShape: Qt.PointingHandCursor
                        onClicked: panel.closePanel("close-btn")
                    }
                }
            }
            }

            // Content area (fills between header and bottom controls)
            Item {
                id: contentArea
                anchors.top: headerSection.bottom
                anchors.bottom: bottomControls.top
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.topMargin: Commons.Style.space(8)
                clip: true

            // Intro countdown: "First verse in X.Xs" before the first lyric
            Column {
                width: parent.width
                spacing: Commons.Style.space(4)
                visible: panel.karaokeMode && panel.introRemaining > 0

                Text {
                    anchors.horizontalCenter: parent.horizontalCenter
                    text: {
                        const lines = panel.lyricsService ? panel.lyricsService.currentLines : []
                        return lines.length > 0 ? lines[0].text : ""
                    }
                    color: Qt.darker(Commons.Color.accent, 1.3)
                    font.family: Commons.Style.font.family
                    font.pixelSize: Commons.Style.font.body
                    font.italic: true
                    opacity: 0.7
                    elide: Text.ElideRight
                    width: parent.width - Commons.Style.space(24)
                    horizontalAlignment: Text.AlignHCenter
                    textFormat: Text.PlainText
                }

                Text {
                    anchors.horizontalCenter: parent.horizontalCenter
                    text: "♪ " + panel.introRemaining.toFixed(1) + "s"
                    color: Commons.Color.accent
                    font.family: Commons.Style.font.family
                    font.pixelSize: Commons.Style.font.title
                    font.bold: true
                    opacity: 0.8
                }

                Rectangle {
                    anchors.horizontalCenter: parent.horizontalCenter
                    width: Commons.Style.space(40)
                    height: Commons.Style.space(2)
                    radius: height / 2
                    color: Qt.darker(Commons.Color.accent, 1.5)
                    opacity: 0.4
                }
            }

            // Content area: karaoke OR lyrics list, never both
            Item {
                anchors.fill: parent
                clip: true

                // Karaoke mode: single large lyric, centered
                Column {
                    visible: panel.karaokeMode && panel.lyricsService && panel.lyricsService.synced
                    anchors.fill: parent
                    spacing: Commons.Style.space(12)

                    // Vertical centering spacer
                    Item { width: 1; height: Math.max(0, (parent.height - karaokeFlow.implicitHeight - karaokeHint.implicitHeight - Commons.Style.space(24)) / 2) }

                    // Karaoke text: word-by-word highlighting via Flow
                    Flow {
                        id: karaokeFlow
                        anchors.horizontalCenter: parent.horizontalCenter
                        width: parent.width - Commons.Style.space(32)
                        spacing: Commons.Style.space(4)

                        Repeater {
                            model: panel.wordTimings.length

                            delegate: Text {
                                text: panel.wordTimings[index] ? panel.wordTimings[index].word : ""
                                color: index === panel.activeWord
                                    ? Commons.Color.accent
                                    : (index < panel.activeWord
                                        ? Commons.Color.popups.text
                                        : Qt.darker(Commons.Color.popups.text, 1.5))
                                font.family: Commons.Style.font.family
                                font.pixelSize: Math.round(Commons.Style.space(16))
                                font.bold: index === panel.activeWord
                                opacity: index === panel.activeWord ? 1.0 :
                                         (index < panel.activeWord ? 0.8 : 0.5)

                                Behavior on color { ColorAnimation { duration: 100 } }
                                Behavior on opacity { NumberAnimation { duration: 100 } }
                                Behavior on font.bold { NumberAnimation { duration: 100 } }
                                Behavior on font.pixelSize { NumberAnimation { duration: 100 } }
                            }
                        }

                        // Fallback for gap/next-lyric when no words are active
                        Text {
                            visible: panel.wordTimings.length === 0
                            text: {
                                const lines = panel.lyricsService ? panel.lyricsService.currentLines : []
                                if (panel.activeLine >= 0 && panel.activeLine < lines.length) {
                                    const t = lines[panel.activeLine].text
                                    if (t.trim().length > 0) return t
                                }
                                if (panel.gapNextText !== "") return panel.gapNextText
                                return lines.length > 0 ? lines[0].text : ""
                            }
                            color: Commons.Color.accent
                            font.family: Commons.Style.font.family
                            font.pixelSize: Math.round(Commons.Style.space(16))
                            font.bold: true
                            wrapMode: Text.WordWrap
                            width: parent.width
                            horizontalAlignment: Text.AlignHCenter
                            textFormat: Text.PlainText
                        }
                    }

                    Text {
                        id: karaokeHint
                        visible: panel.karaokeMode && panel.gapRemaining > 0
                        text: "in " + panel.gapRemaining.toFixed(1) + "s"
                        color: Qt.darker(Commons.Color.popups.text, 1.5)
                        font.family: Commons.Style.font.family
                        font.pixelSize: Commons.Style.font.caption
                        anchors.horizontalCenter: parent.horizontalCenter
                    }
                }

                // Karaoke mode without synced lyrics yet: dimmed plain text
                // (or a bake-in-progress note) until word-level sync lands
                Text {
                    visible: panel.karaokeMode && panel.lyricsService &&
                             !panel.lyricsService.synced &&
                             panel.lyricsService.plainText.length === 0
                    anchors.centerIn: parent
                    text: panel.lyricsService && panel.lyricsService.baking
                        ? "Baking word-level lyrics…\nusually takes about a minute"
                        : "No synced lyrics yet"
                    color: Qt.darker(Commons.Color.accent, 1.3)
                    font.family: Commons.Style.font.family
                    font.pixelSize: Commons.Style.font.body
                    font.italic: true
                    opacity: 0.7
                    horizontalAlignment: Text.AlignHCenter
                    textFormat: Text.PlainText
                }

                ScrollView {
                    anchors.fill: parent
                    visible: panel.karaokeMode && panel.lyricsService &&
                             !panel.lyricsService.synced &&
                             panel.lyricsService.plainText.length > 0

                    Text {
                        text: panel.lyricsService ? panel.lyricsService.plainText : ""
                        color: Qt.darker(Commons.Color.popups.text, 1.3)
                        font.family: Commons.Style.font.family
                        font.pixelSize: Commons.Style.font.body
                        wrapMode: Text.Wrap
                        width: lyricsView.width
                        opacity: 0.75
                        textFormat: Text.PlainText
                    }
                }

                // Lyrics list mode (inside the shared content area)
                // No separate Item wrapper — ListView fills the shared space

                // Synced lyrics: scrollable list with highlighting
                ListView {
                    id: lyricsView
                    visible: !panel.karaokeMode
                    anchors.fill: parent
                    clip: true
                    boundsBehavior: Flickable.StopAtBounds
                    interactive: true

                    model: panel.lyricsService && panel.lyricsService.synced
                        ? panel.lyricsService.currentLines : 0

                    delegate: Rectangle {
                        width: lyricsView.width
                        height: modelData.text.trim().length === 0 && index === panel.activeLine
                            ? countdownRow.implicitHeight + Commons.Style.space(8)
                            : lyricText.implicitHeight + Commons.Style.space(6)
                        color: mouseArea.containsMouse
                            ? Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.06)
                            : "transparent"
                        radius: Commons.Style.cornerRadius > 0 ? Commons.Style.space(4) : 0

                        // Countdown for instrumental gaps (empty LRC lines)
                        // Shows "♪ [next lyric] — X.Xs" when active
                        Column {
                            id: countdownRow
                            visible: panel.karaokeMode && modelData.text.trim().length === 0 && index === panel.activeLine
                            anchors.centerIn: parent
                            spacing: Commons.Style.space(2)

                            // Next lyric text (dimmed preview)
                            Text {
                                anchors.horizontalCenter: parent.horizontalCenter
                                text: {
                                    const lines = panel.lyricsService ? panel.lyricsService.currentLines : []
                                    for (let i = index + 1; i < lines.length; i++) {
                                        if (lines[i].text.trim().length > 0) return lines[i].text
                                    }
                                    return ""
                                }
                                color: Qt.darker(Commons.Color.accent, 1.3)
                                font.family: Commons.Style.font.family
                                font.pixelSize: Commons.Style.font.body
                                font.italic: true
                                opacity: 0.7
                                elide: Text.ElideRight
                                width: lyricsView.width - Commons.Style.space(24)
                                horizontalAlignment: Text.AlignHCenter
                                textFormat: Text.PlainText
                                visible: text !== ""
                            }

                            // Seconds countdown
                            Text {
                                anchors.horizontalCenter: parent.horizontalCenter
                                text: {
                                    const lines = panel.lyricsService ? panel.lyricsService.currentLines : []
                                    for (let i = index + 1; i < lines.length; i++) {
                                        if (lines[i].text.trim().length > 0) {
                                            const remaining = lines[i].time - (panel.trackedPosition + panel.syncOffset)
                                            if (remaining > 0 && isFinite(remaining)) {
                                                return "♪ " + remaining.toFixed(1) + "s"
                                            }
                                            return "♪"
                                        }
                                    }
                                    return "♪"
                                }
                                color: Commons.Color.accent
                                font.family: Commons.Style.font.family
                                font.pixelSize: Commons.Style.font.subtitle
                                font.bold: true
                                opacity: 0.8
                            }
                        }

                        // Normal lyric line — pure LRC: whole line highlights
                        // at the timestamp. Word-level sync is karaoke-only.
                        Text {
                            id: lyricText
                            visible: modelData.text.trim().length > 0
                            text: modelData.text
                            color: index === panel.activeLine
                                ? Commons.Color.accent
                                : (index < panel.activeLine
                                    ? Qt.darker(Commons.Color.popups.text, 1.8)
                                    : Commons.Color.popups.text)
                            font.family: Commons.Style.font.family
                            font.pixelSize: index === panel.activeLine
                                ? Commons.Style.font.subtitle : Commons.Style.font.body
                            font.bold: index === panel.activeLine
                            opacity: index === panel.activeLine ? 1.0 :
                                     (index < panel.activeLine ? 0.4 : 0.7)
                            wrapMode: Text.WrapAtWordBoundaryOrAnywhere
                            width: parent.width - Commons.Style.space(8)
                            x: Commons.Style.space(4)

                            Behavior on color { ColorAnimation { duration: 200 } }
                            Behavior on opacity { NumberAnimation { duration: 200 } }
                            Behavior on font.pixelSize { NumberAnimation { duration: 150 } }
                            Behavior on font.bold { NumberAnimation { duration: 150 } }
                        }

                        MouseArea {
                            id: mouseArea
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: panel.lyricsService && panel.lyricsService.synced
                                ? Qt.PointingHandCursor : Qt.ArrowCursor
                            onClicked: {
                                if (panel.activePlayer && panel.activePlayer.canSeek &&
                                    panel.lyricsService && panel.lyricsService.synced) {
                                    const target = modelData.time
                                    const current = panel.trackedPosition
                                    const offset = target - current
                                    if (isFinite(offset)) panel.activePlayer.seek(offset)
                                }
                            }
                        }
                    }

                    // Scroll indicator
                    ScrollBar.vertical: ScrollBar {
                        policy: ScrollBar.AsNeeded
                    }
                }

                // Plain lyrics (no timestamps): static text
                ScrollView {
                    anchors.fill: parent
                    visible: !panel.karaokeMode && panel.lyricsService && !panel.lyricsService.synced &&
                             !panel.lyricsService.loading && !panel.lyricsService.notFound &&
                             panel.lyricsService.plainText.length > 0

                    Text {
                        text: panel.lyricsService ? panel.lyricsService.plainText : ""
                        color: Commons.Color.popups.text
                        font.family: Commons.Style.font.family
                        font.pixelSize: Commons.Style.font.body
                        wrapMode: Text.Wrap
                        width: lyricsView.width
                        opacity: 0.8
                        textFormat: Text.PlainText
                    }
                }

                // Loading / not found
                Column {
                    anchors.centerIn: parent
                    spacing: Commons.Style.space(6)
                    visible: !panel.karaokeMode && panel.lyricsService &&
                        (panel.lyricsService.loading || panel.lyricsService.notFound ||
                         (!panel.lyricsService.synced && panel.lyricsService.plainText.length === 0))

                    Text {
                        anchors.horizontalCenter: parent.horizontalCenter
                        text: panel.lyricsService && panel.lyricsService.loading
                            ? "Fetching lyrics…" :
                           panel.lyricsService && panel.lyricsService.notFound
                            ? "No lyrics found" : "No lyrics available"
                        color: Qt.darker(Commons.Color.popups.text, 1.5)
                        font.family: Commons.Style.font.family
                        font.pixelSize: Commons.Style.font.body
                    }

                    Text {
                        anchors.horizontalCenter: parent.horizontalCenter
                        visible: panel.lyricsService && panel.lyricsService.notFound
                        text: "lrclib.net · lyrigen"
                        color: Qt.darker(Commons.Color.muted, 1.2)
                        font.family: Commons.Style.font.family
                        font.pixelSize: Commons.Style.font.caption
                    }
                }
            }

            // Gap countdown: "next verse" indicator during instrumental breaks
            Column {
                width: parent.width
                spacing: Commons.Style.space(4)
                visible: panel.karaokeMode && panel.gapRemaining > 0 && panel.introRemaining <= 0

                // Beat dots: 4 pulsing circles cycling at ~120 BPM
                Row {
                    anchors.horizontalCenter: parent.horizontalCenter
                    spacing: Commons.Style.space(6)

                    Repeater {
                        model: 4
                        delegate: Rectangle {
                            width: Commons.Style.space(6)
                            height: width
                            radius: width / 2
                            color: index === panel.beatIndex
                                ? Commons.Color.accent
                                : Qt.darker(Commons.Color.muted, 1.3)
                            opacity: index === panel.beatIndex ? 1.0 : 0.3

                            Behavior on color { ColorAnimation { duration: 100 } }
                            Behavior on opacity { NumberAnimation { duration: 100 } }
                        }
                    }
                }

                // Next lyric preview (dimmed)
                Text {
                    anchors.horizontalCenter: parent.horizontalCenter
                    text: panel.gapNextText
                    color: Qt.darker(Commons.Color.accent, 1.3)
                    font.family: Commons.Style.font.family
                    font.pixelSize: Commons.Style.font.body
                    font.italic: true
                    opacity: 0.7
                    elide: Text.ElideRight
                    width: parent.width - Commons.Style.space(24)
                    horizontalAlignment: Text.AlignHCenter
                    textFormat: Text.PlainText
                    visible: panel.gapNextText !== ""
                }

                // Seconds countdown
                Text {
                    anchors.horizontalCenter: parent.horizontalCenter
                    text: "♪ " + panel.gapRemaining.toFixed(1) + "s"
                    color: Commons.Color.accent
                    font.family: Commons.Style.font.family
                    font.pixelSize: Commons.Style.font.subtitle
                    font.bold: true
                    opacity: 0.8
                }
            }

            }
            // Bottom controls (pinned to bottom): sync + progress bar
            Column {
                id: bottomControls
                anchors.bottom: parent.bottom
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottomMargin: Commons.Style.space(4)
                spacing: Commons.Style.space(6)

            // Sync offset: nudge lyric timing with +/- (0.5s per click)
            Row {
                id: syncRow
                anchors.horizontalCenter: parent.horizontalCenter
                spacing: Commons.Style.space(6)
                visible: panel.lyricsService && panel.lyricsService.synced

                Text {
                    text: "sync"
                    color: Qt.darker(Commons.Color.popups.text, 1.6)
                    font.family: Commons.Style.font.family
                    font.pixelSize: Commons.Style.font.caption
                    anchors.baseline: syncMinus.baseline
                }

                Text {
                    id: syncMinus
                    text: "−"
                    color: Commons.Color.popups.text
                    font.family: Commons.Style.font.family
                    font.pixelSize: Commons.Style.font.subtitle
                    font.bold: true
                    topPadding: Commons.Style.space(2)

                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: panel.syncOffset -= 0.5
                    }
                }

                Text {
                    text: (panel.syncOffset >= 0 ? "+" : "") + panel.syncOffset.toFixed(1) + "s"
                    color: panel.syncOffset === 0 ? Qt.darker(Commons.Color.popups.text, 1.6) : Commons.Color.popups.text
                    font.family: Commons.Style.font.family
                    font.pixelSize: Commons.Style.font.caption
                    anchors.baseline: syncMinus.baseline
                }

                Text {
                    id: syncPlus
                    text: "+"
                    color: Commons.Color.popups.text
                    font.family: Commons.Style.font.family
                    font.pixelSize: Commons.Style.font.subtitle
                    font.bold: true
                    topPadding: Commons.Style.space(2)

                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: panel.syncOffset += 0.5
                    }
                }
            }

            // Reset on its own line below +/- (no accidental clicks)
            Text {
                anchors.horizontalCenter: parent.horizontalCenter
                text: "reset"
                color: Qt.darker(Commons.Color.muted, 1.2)
                font.family: Commons.Style.font.family
                font.pixelSize: Commons.Style.font.caption
                visible: panel.syncOffset !== 0
                topPadding: Commons.Style.space(2)

                MouseArea {
                    anchors.fill: parent
                    cursorShape: Qt.PointingHandCursor
                    onClicked: panel.syncOffset = 0
                }
            }

            // Progress: elapsed whenever position is known; bar + total
            // gated on a validated length
            Column {
                id: progressCol
                visible: panel.activePlayer &&
                         (panel.activePlayer.positionSupported || panel.trackLength > 0)
                width: parent.width
                spacing: Commons.Style.space(3)

                Rectangle {
                    visible: panel.trackLength > 0
                    width: parent.width
                    height: Commons.Style.space(4)
                    radius: height / 2
                    color: Qt.darker(Commons.Color.muted, 1.3)

                    Rectangle {
                        readonly property real frac: {
                            if (!panel.activePlayer) return 0
                            const total = panel.trackLength
                            if (total <= 0 || !isFinite(panel.trackedPosition)) return 0
                            return Math.max(0, Math.min(1, panel.trackedPosition / total))
                        }
                        width: parent.width * frac
                        height: parent.height
                        radius: parent.radius
                        color: Commons.Color.accent
                    }
                }

                Item {
                    width: parent.width
                    height: elapsedLabel.implicitHeight
                    Text {
                        id: elapsedLabel
                        text: (panel.lyricsService && panel.lyricsService.formatTime) ? panel.lyricsService.formatTime(panel.trackedPosition) : "0:00"
                        color: Qt.darker(Commons.Color.popups.text, 1.5)
                        font.family: Commons.Style.font.family
                        font.pixelSize: Commons.Style.font.caption
                        anchors.left: parent.left
                    }
                    Text {
                        visible: panel.trackLength > 0
                        text: panel.trackLength > 0
                            ? panel.lyricsService.formatTime(panel.trackLength) : "0:00"
                        color: Qt.darker(Commons.Color.popups.text, 1.5)
                        font.family: Commons.Style.font.family
                        font.pixelSize: Commons.Style.font.caption
                        anchors.right: parent.right
                    }
                }
            }
        }

            }
        // Header column reference for height calc
        Column {
            id: headerCol
            visible: false
            Text { font.pixelSize: Commons.Style.font.subtitle; text: "X" }
            Text { font.pixelSize: Commons.Style.font.caption; text: "X" }
        }
    }
}
