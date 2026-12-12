import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Services.Mpris
import qs.Commons as Commons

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

    // Validated track length. Firefox only updates MPRIS on events: while
    // PLAYING it withholds mpris:length (Quickshell then reports an
    // estimate that tracks the current position — accepting that pinned
    // the bar at ~100% with "total == elapsed"). True lengths meaningfully
    // exceed the position; estimates hug it. Never shrink within a track.
    property real trackLength: 0

    // Firefox media search: daemon resolves the query (yt-dlp ytsearch),
    // xdg-open drops the video into the running browser as a new tab —
    // no browser automation needed. The RD<id> list param starts a radio
    // mix from the song, matching how the queue normally rolls.
    property string searchUrl: ""
    property string searchStatus: ""

    property var searchOpener: Process {
        id: searchOpener
        command: ["xdg-open", panel.searchUrl || "about:blank"]
    }

    function runSearch() {
        const q = searchInput.text.trim()
        if (q.length === 0 || !lyricsService) return
        searchStatus = "searching…"
        lyricsService.searchYouTube(q, function(results) {
            if (!results || results.length === 0) {
                panel.searchStatus = "no results"
                return
            }
            const r = results[0]
            panel.searchStatus = "→ " + r.title
            panel.searchUrl = "https://www.youtube.com/watch?v=" + r.id + "&list=RD" + r.id
            // artist/title seed the radio continuation
            let artist = ""
            let title = r.title
            if (r.title.indexOf(" - ") > 0) {
                artist = r.title.substring(0, r.title.indexOf(" - "))
                title = r.title.substring(r.title.indexOf(" - ") + 3)
            }
            panel.lyricsService.playUrl(panel.searchUrl, title, artist, function(method) {
                if (method === "new-tab") {
                    searchOpener.running = false
                    searchOpener.running = true
                    panel.searchStatus = "→ " + r.title + " (new tab)"
                }
                // "player": music in the built-in mpv player
                // "tab": the music keeps playing right where it was
            })
        })
    }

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

    // Firefox gives no length while playing — ask the lyrigen daemon for
    // the media's real duration (yt-dlp metadata, one lookup per URL).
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

    onActivePlayerChanged: {
        trackLength = 0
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
        // Prefetch: the moment a track changes — LOCAL-ONLY (remote=false):
        // no artist/title/album leaves the machine while every panel is
        // closed. The localhost daemon serves a baked word-level LRC if
        // one exists and queues a pure-STT bake if not; the full remote
        // chain (LRCLIB) runs only when a panel is open.
        function onTrackTitleChanged() {
            panel.trackLength = 0   // new track — revalidate its length
            if (panel.lyricsService && panel.activePlayer) {
                panel.lyricsService.fetch(
                    panel.activePlayer.trackArtist || "",
                    panel.activePlayer.trackTitle || "",
                    panel.activePlayer.trackAlbum || "",
                    panel.lyricsService.trackUrlOf(panel.activePlayer),
                    false)
            }
        }
    }

    Timer {
        interval: 250
        running: panel.visible && panel.activePlayer
        repeat: true
        onTriggered: {
            // Try direct read every tick — more robust than signal-only.
            // Reject reads the validated length can't contain (garbage
            // position reports from some browsers while paused).
            if (panel.activePlayer) {
                const pos = panel.activePlayer.position
                if (isFinite(pos) && pos >= 0
                        && (panel.trackLength <= 0 || pos <= panel.trackLength + 10)) {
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
            panel.updateTrackLength()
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
    implicitWidth: Commons.Style.space(320)
    implicitHeight: contentCol.implicitHeight + Commons.Style.spacing.popupPadding * 2 + outlineWidth * 2
    color: "transparent"

    property bool pointerEntered: false

    // Shared lyrics service
    property var lyricsService: LyricsService {}

    // Emitted when cover art is clicked — CavaMeter opens LyricsPanel
    signal coverArtClicked()
    // Emitted when the player button is clicked — CavaMeter opens PlayerWindow
    signal playerWindowRequested()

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
        if (searchInput) searchInput.focus = false   // releases the keyboard grab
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

        // Keyboard for the search box: Hyprland routes keystrokes only to
        // focused windows, and a hovered popup has none — the caret would
        // show while typing lands elsewhere. While the search input holds
        // focus, grab keyboard for the panel (the shell's PopupCard
        // pattern); clicking anywhere off the panel clears the grab and
        // blurs the input.
        HyprlandFocusGrab {
            active: searchInput.activeFocus
            windows: panel.anchorWindow ? [panel, panel.anchorWindow] : [panel]
            onCleared: searchInput.focus = false
        }

        Column {
            id: contentCol
            anchors.fill: parent
            anchors.margins: Commons.Style.spacing.popupPadding + panel.outlineWidth
            spacing: Commons.Style.space(10)

            // Cover art + metadata side by side
            Row {
                width: parent.width
                spacing: Commons.Style.space(12)

                // Cover art (see Ui media bar-widget: BorderSurface + Image)
                Rectangle {
                    id: artFrame
                    width: Commons.Style.space(64)
                    height: Commons.Style.space(64)
                    radius: Commons.Style.cornerRadius > 0 ? Commons.Style.space(4) : 0
                    color: Commons.Color.muted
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

                    BoundedImage {
                        anchors.fill: parent
                        anchors.margins: Commons.Style.space(2)
                        fillMode: Image.PreserveAspectCrop
                        sourceSize.width: 128
                        sourceSize.height: 128
                        source: panel.artUrl
                        active: panel.visible
                    }

                    // Music note placeholder (matching the shell's 󰝚)
                    Text {
                        anchors.centerIn: parent
                        visible: panel.artUrl === ""
                        text: "󰝚"
                        color: Commons.Color.popups.text
                        font.family: Commons.Style.font.family
                        font.pixelSize: Commons.Style.font.title
                        opacity: 0.5
                    }
                }

                Column {
                    width: parent.width - artFrame.width - Commons.Style.space(12)
                    spacing: Commons.Style.space(2)
                    anchors.verticalCenter: parent.verticalCenter

                    // Title: scrolls horizontally when it overflows
                    Item {
                        width: parent.width
                        height: titleText.implicitHeight
                        clip: true

                        // Measure the unpadded title offline: `text` appends
                        // scroll padding, so deriving needsScroll from the
                        // Text's own implicitWidth would loop.
                        TextMetrics {
                            id: titleMetrics
                            font.family: Commons.Style.font.family
                            font.pixelSize: Commons.Style.font.subtitle
                            font.bold: true
                            text: panel.title || "Nothing playing"
                        }

                        Text {
                            id: titleText
                            textFormat: Text.PlainText
                            text: titleMetrics.text + (needsScroll ? "    " : "")
                            color: Commons.Color.popups.text
                            font.family: Commons.Style.font.family
                            font.pixelSize: Commons.Style.font.subtitle
                            font.bold: true
                            x: 0

                            readonly property bool needsScroll: titleMetrics.width > parent.width
                            readonly property real scrollRange: needsScroll ? titleMetrics.width - parent.width : 0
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
                                to: -(titleText.scrollRange + Commons.Style.space(12))
                                duration: titleText.scrollDuration
                                easing.type: Easing.Linear
                            }
                        }
                    }

                    Text {
                        textFormat: Text.PlainText
                        text: panel.artist
                        color: Qt.darker(Commons.Color.popups.text, 1.4)
                        font.family: Commons.Style.font.family
                        font.pixelSize: Commons.Style.font.body
                        elide: Text.ElideRight
                        width: parent.width
                        visible: panel.artist !== ""
                    }

                    Text {
                        textFormat: Text.PlainText
                        text: panel.album
                        color: Qt.darker(Commons.Color.popups.text, 1.6)
                        font.family: Commons.Style.font.family
                        font.pixelSize: Commons.Style.font.caption
                        elide: Text.ElideRight
                        width: parent.width
                        visible: panel.album !== ""
                    }
                }
            }

            // Progress: elapsed shows whenever position is known; the bar
            // and total wait for a validated length (Firefox hides length
            // while playing until the daemon supplies the real one)
            Column {
                visible: panel.activePlayer &&
                         (panel.activePlayer.positionSupported || panel.trackLength > 0)
                width: parent.width
                spacing: Commons.Style.space(3)

                Rectangle {
                    id: progressTrack
                    visible: panel.trackLength > 0
                    width: parent.width
                    height: Commons.Style.space(4)
                    radius: height / 2
                    color: Qt.darker(Commons.Color.muted, 1.3)
                    clip: true

                    Rectangle {
                        id: progressFill
                        // Direct binding — no intermediate property
                        readonly property real frac: {
                            const total = panel.trackLength
                            if (total <= 0 || !isFinite(panel.trackedPosition)) return 0
                            return Math.max(0, Math.min(1, panel.trackedPosition / total))
                        }
                        width: progressTrack.width * frac
                        height: progressTrack.height
                        radius: progressTrack.radius
                        color: Commons.Color.accent
                        Behavior on width { NumberAnimation { duration: 200; easing.type: Easing.Linear } }
                    }
                }

                // Elapsed left, total right. A plain Item rather than a Row:
                // Row is a positioner and forbids horizontal anchors on its
                // children, so the old right-anchor on the total never held.
                Item {
                    width: parent.width
                    height: timeElapsed.implicitHeight

                    Text {
                        id: timeElapsed
                        text: panel.activePlayer && panel.activePlayer.positionSupported
                            ? formatTime(panel.trackedPosition) : "—:—"
                        color: Qt.darker(Commons.Color.popups.text, 1.5)
                        font.family: Commons.Style.font.family
                        font.pixelSize: Commons.Style.font.caption
                        anchors.left: parent.left
                    }

                    Text {
                        id: timeTotal
                        visible: panel.trackLength > 0
                        text: panel.trackLength > 0 ? formatTime(panel.trackLength) : "0:00"
                        color: Qt.darker(Commons.Color.popups.text, 1.5)
                        font.family: Commons.Style.font.family
                        font.pixelSize: Commons.Style.font.caption
                        anchors.right: parent.right
                    }
                }
            }

            // Search: type a song, Enter plays it in the player; the
            // 󰂗 button opens the full PlayerWindow (browse, queue,
            // playlists, library)
            Column {
                width: parent.width
                spacing: Commons.Style.space(4)

                Row {
                    width: parent.width
                    spacing: Commons.Style.space(6)

                    Rectangle {
                        width: parent.width - Commons.Style.space(44)
                        height: Commons.Style.space(30)
                        radius: Commons.Style.cornerRadius > 0 ? Commons.Style.space(4) : 0
                        color: Qt.darker(Commons.Color.muted, 1.15)
                        border.width: searchInput.activeFocus ? 1 : 0
                        border.color: Commons.Color.accent

                    Row {
                        anchors.fill: parent
                        anchors.leftMargin: Commons.Style.space(8)
                        anchors.rightMargin: Commons.Style.space(8)
                        spacing: Commons.Style.space(6)

                        Text {
                            text: "󰍉"
                            color: Qt.darker(Commons.Color.popups.text, 1.4)
                            font.family: Commons.Style.font.family
                            font.pixelSize: Commons.Style.font.body
                            anchors.verticalCenter: parent.verticalCenter
                        }

                        Item {
                            width: parent.width - Commons.Style.space(28)
                            height: parent.height

                            TextInput {
                                id: searchInput
                                anchors.fill: parent
                                color: Commons.Color.popups.text
                                selectionColor: Commons.Color.accent
                                selectedTextColor: "#ffffff"
                                font.family: Commons.Style.font.family
                                font.pixelSize: Commons.Style.font.body
                                clip: true
                                verticalAlignment: TextInput.AlignVCenter
                                cursorVisible: activeFocus
                                onActiveFocusChanged: {
                                    // a fresh focus selects all for quick retyping
                                    if (activeFocus) selectAll()
                                    else deselect()
                                }
                                onAccepted: panel.runSearch()
                                Keys.onEscapePressed: focus = false
                            }

                            // Placeholder overlay — plain TextInput has no
                            // placeholderTextColor, and pulling in Qt
                            // Quick Controls just for one field fights the
                            // plugin's manual styling.
                            Text {
                                anchors.fill: parent
                                visible: searchInput.text === ""
                                text: "search a song, press Enter…"
                                color: Qt.darker(Commons.Color.popups.text, 1.7)
                                font.family: Commons.Style.font.family
                                font.pixelSize: Commons.Style.font.body
                                verticalAlignment: Text.AlignVCenter
                                elide: Text.ElideRight
                                textFormat: Text.PlainText

                                MouseArea {
                                    anchors.fill: parent
                                    cursorShape: Qt.IBeamCursor
                                    onClicked: searchInput.forceActiveFocus()
                                }
                            }
                        }
                    }
                    }   // search field Rectangle

                    // full player window button
                    Rectangle {
                        width: Commons.Style.space(36)
                        height: Commons.Style.space(30)
                        radius: Commons.Style.cornerRadius > 0 ? Commons.Style.space(4) : 0
                        color: playerBtnHover.containsMouse
                            ? Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g,
                                      Commons.Color.accent.b, 0.15)
                            : Qt.darker(Commons.Color.muted, 1.15)

                        Text {
                            anchors.centerIn: parent
                            text: "󰂗"
                            color: Commons.Color.popups.text
                            font.family: Commons.Style.font.family
                            font.pixelSize: Commons.Style.font.body
                        }
                        MouseArea {
                            id: playerBtnHover
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: panel.playerWindowRequested()
                        }
                    }
                }

                Text {
                    visible: panel.searchStatus !== ""
                    text: panel.searchStatus
                    color: panel.searchStatus.indexOf("no results") >= 0
                        ? Qt.darker(Commons.Color.popups.text, 1.5)
                        : Commons.Color.accent
                    font.family: Commons.Style.font.family
                    font.pixelSize: Commons.Style.font.caption
                    elide: Text.ElideRight
                    width: parent.width
                }
            }

            // Transport controls (matching the shell's media bar-widget)
            Row {
                anchors.horizontalCenter: parent.horizontalCenter
                spacing: Commons.Style.space(16)

                // Previous (󰒮)
                Text {
                    text: "󰒮"
                    color: panel.activePlayer && panel.activePlayer.canGoPrevious ? Commons.Color.popups.text : Qt.darker(Commons.Color.muted, 1.5)
                    font.family: Commons.Style.font.family
                    font.pixelSize: Commons.Style.font.title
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
                    color: Commons.Color.popups.text
                    font.family: Commons.Style.font.family
                    font.pixelSize: Commons.Style.font.title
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
                    color: panel.activePlayer && panel.activePlayer.canGoNext ? Commons.Color.popups.text : Qt.darker(Commons.Color.muted, 1.5)
                    font.family: Commons.Style.font.family
                    font.pixelSize: Commons.Style.font.title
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
