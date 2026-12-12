import QtQuick
import QtQuick.Controls
import Quickshell
import Quickshell.Services.Mpris
import qs.Commons as Commons

// PlayerWindow — the full lyrigen player: search, stations, queue,
// playlists and library over the daemon's player API, with mpv as the
// engine and MPRIS for transport. A FloatingWindow (real keyboard
// focus), opened from the now-playing hover panel.
FloatingWindow {
    id: window

    property int margin: 6
    property string view: "search"
    property string busy: ""

    // live state (poll refresh)
    property var queueTracks: []
    property var queueContext: ({})
    property var currentTrack: null
    property bool playing: false
    property bool videoMode: false
    property real playerVolume: 100
    property int queueCount: 0

    // view state
    property var searchResults: []
    property string searchQuery: ""
    property var stations: []
    property var stationCategories: []
    property string stationFilter: ""
    property var playlists: []
    property int currentPlaylistId: -1
    property var playlistTracks: []
    property var libraryTracks: []
    property string libraryQuery: ""
    property bool libraryFavorites: false
    property var pickerTrack: null   // track pending playlist-add

    readonly property var api: PlayerService {}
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

    visible: false
    implicitWidth: 760
    implicitHeight: 560
    title: "Lyrigen Player"
    color: Commons.Color.popups.background

    function openPanel() {
        visible = true
        refreshPlayer()
        refreshQueue()
        refreshStations()
        refreshPlaylists()
        if (view === "library") refreshLibrary()
        if (currentPlaylistId >= 0) refreshPlaylist()
    }

    function closePanel() { visible = false }

    // ---------------- data refresh ----------------

    function refreshPlayer() {
        api.get("/api/player", function(status, data) {
            if (status !== 200 || !data) return
            currentTrack = data.current
            playing = data.playing
            videoMode = data.video
            playerVolume = (typeof data.volume === "number" && data.volume >= 0)
                ? data.volume : 100
            queueCount = data.queue_count || 0
        })
    }

    function setVolume(level) {
        playerVolume = level
        api.post("/api/volume", {level: Math.round(level)}, function() {})
    }

    function refreshQueue() {
        api.get("/api/queue", function(status, data) {
            if (status !== 200 || !data) return
            queueTracks = data.tracks || []
            queueContext = data.context || {}
            if (data.current) currentTrack = data.current
        })
    }

    function refreshStations() {
        api.get("/api/stations", function(status, data) {
            if (status !== 200 || !data) return
            stationCategories = data.categories || []
            stations = data.stations || []
        })
    }

    function refreshPlaylists(cb) {
        api.get("/api/playlists", function(status, data) {
            if (status !== 200 || !data) return
            playlists = data.playlists || []
            if (cb) cb()
        })
    }

    function refreshPlaylist() {
        if (currentPlaylistId < 0) { playlistTracks = []; return }
        api.get("/api/playlists/" + currentPlaylistId, function(status, data) {
            if (status !== 200 || !data) { playlistTracks = []; return }
            playlistTracks = data.tracks || []
        })
    }

    function refreshLibrary() {
        const q = encodeURIComponent(libraryQuery)
        const fav = libraryFavorites ? "&favorites=1" : ""
        api.get("/api/library?q=" + q + fav, function(status, data) {
            if (status !== 200 || !data) return
            libraryTracks = data.tracks || []
        })
    }

    function runSearch() {
        const q = searchQuery.trim()
        if (q.length === 0) return
        busy = "searching…"
        api.get("/api/search?q=" + encodeURIComponent(q), function(status, data) {
            busy = ""
            if (status !== 200 || !data) { searchResults = []; return }
            searchResults = data.results || []
        })
    }

    function playTrack(track) {
        const t = typeof track === "string" ? {id: track} : track
        busy = "starting…"
        api.post("/api/queue", {track: t, play_now: true}, function(status, data) {
            busy = status === 200 ? "" : "play failed"
            refreshQueue(); refreshPlayer()
        })
    }

    function queueTrack(track) {
        const t = typeof track === "string" ? {id: track} : track
        api.post("/api/queue", {track: t}, function(status) {
            if (status === 200) refreshQueue()
        })
    }

    function playStation(id) {
        busy = "loading station…"
        api.post("/api/stations/play", {id: id}, function(status, data) {
            busy = status === 200 ? "" : "station failed"
            refreshQueue(); refreshPlayer()
        })
    }

    function removeQueue(position) {
        api.patch("/api/queue", {op: "remove", position: position}, function() {
            refreshQueue()
        })
    }

    function moveQueue(position, new_position) {
        api.patch("/api/queue", {op: "move", position: position,
                                 new_position: new_position}, function() {
            refreshQueue()
        })
    }

    function clearQueue() {
        api.del("/api/queue", function() { refreshQueue(); refreshPlayer() })
    }

    function toggleFavorite(track, cb) {
        const value = !track.favorite
        api.post("/api/track/" + track.id + "/favorite", {value: value},
                 function() {
                     track.favorite = value
                     // JS-array models don't notify on item mutation —
                     // rebuild the arrays so the icons actually flip
                     searchResults = searchResults.map(function(t) {
                         return t.id === track.id
                             ? Object.assign({}, t, {favorite: value}) : t
                     })
                     libraryTracks = libraryTracks.map(function(t) {
                         return t.id === track.id
                             ? Object.assign({}, t, {favorite: value}) : t
                     })
                     if (cb) cb()
                 })
    }

    function setVideo(on) {
        api.post("/api/video", {on: on}, function(status, data) {
            if (status === 200 && data) videoMode = data.video
        })
    }

    // ---------------- polling ----------------

    Timer {
        interval: 2000
        running: window.visible
        repeat: true
        onTriggered: {
            window.refreshPlayer()
            window.refreshQueue()
        }
    }

    // ---------------- layout ----------------

    Rectangle {
        id: frame
        anchors.fill: parent
        color: Commons.Color.popups.background
        border.width: 0
        radius: Commons.Style.cornerRadius

        Column {
            anchors.fill: parent
            anchors.margins: Commons.Style.spacing.popupPadding
            spacing: Commons.Style.space(8)

            // ---- header: title + video toggle + close ----
            Row {
                id: headerRow
                width: parent.width
                spacing: Commons.Style.space(8)

                Text {
                    text: "LYRIGEN PLAYER"
                    color: Commons.Color.accent
                    font.family: Commons.Style.font.family
                    font.pixelSize: Commons.Style.font.subtitle
                    font.bold: true
                    anchors.verticalCenter: parent.verticalCenter
                }

                Text {
                    text: window.busy
                    visible: window.busy !== ""
                    color: Qt.darker(Commons.Color.accent, 1.3)
                    font.family: Commons.Style.font.family
                    font.pixelSize: Commons.Style.font.caption
                    font.italic: true
                    anchors.verticalCenter: parent.verticalCenter
                }

                Item { width: parent.width - 320; height: 1 }

                // video toggle
                Rectangle {
                    width: Commons.Style.space(84)
                    height: Commons.Style.space(24)
                    radius: height / 2
                    color: window.videoMode
                        ? Commons.Color.accent
                        : Qt.darker(Commons.Color.muted, 1.2)
                    anchors.verticalCenter: parent.verticalCenter

                    Text {
                        anchors.centerIn: parent
                        text: "󰈙 VIDEO"
                        color: window.videoMode ? "#ffffff"
                            : Qt.darker(Commons.Color.popups.text, 1.5)
                        font.family: Commons.Style.font.family
                        font.pixelSize: Commons.Style.font.caption
                        font.bold: window.videoMode
                    }
                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: window.setVideo(!window.videoMode)
                    }
                }

                Text {
                    text: "×"
                    color: closeHover.containsMouse ? Commons.Color.accent
                        : Qt.darker(Commons.Color.muted, 1.0)
                    font.family: Commons.Style.font.family
                    font.pixelSize: Commons.Style.font.subtitle
                    font.bold: true
                    anchors.verticalCenter: parent.verticalCenter

                    MouseArea {
                        id: closeHover
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: window.closePanel()
                    }
                }
            }

            // ---- body: nav rail + view stack ----
            Item {
                id: bodyArea
                width: parent.width
                height: parent.height - headerRow.height - bottomBar.height
                         - Commons.Style.space(16)

                Row {
                    anchors.fill: parent
                    spacing: Commons.Style.space(8)

                // nav rail
                Column {
                    id: navRail
                    width: Commons.Style.space(120)
                    height: parent.height
                    spacing: Commons.Style.space(4)

                    Repeater {
                        model: [
                            {view: "search", label: "󰍉  Search"},
                            {view: "stations", label: "󰓓  Stations"},
                            {view: "queue", label: "󰎈  Queue"},
                            {view: "playlists", label: "󰋭  Playlists"},
                            {view: "library", label: "󰂗  Library"}
                        ]
                        delegate: Rectangle {
                            width: navRail.width
                            height: Commons.Style.space(30)
                            radius: Commons.Style.cornerRadius > 0 ? Commons.Style.space(4) : 0
                            color: window.view === modelData.view
                                ? Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g,
                                          Commons.Color.accent.b, 0.15)
                                : "transparent"

                            Text {
                                textFormat: Text.PlainText
                                anchors.left: parent.left
                                anchors.leftMargin: Commons.Style.space(8)
                                anchors.verticalCenter: parent.verticalCenter
                                text: modelData.label
                                color: window.view === modelData.view
                                    ? Commons.Color.accent
                                    : Qt.darker(Commons.Color.popups.text, 1.4)
                                font.family: Commons.Style.font.family
                                font.pixelSize: Commons.Style.font.body
                                font.bold: window.view === modelData.view
                            }
                            MouseArea {
                                anchors.fill: parent
                                cursorShape: Qt.PointingHandCursor
                                onClicked: {
                                    window.view = modelData.view
                                    if (modelData.view === "library") window.refreshLibrary()
                                    if (modelData.view === "queue") window.refreshQueue()
                                }
                            }
                        }
                    }

                    // queue count badge
                    Text {
                        visible: window.queueCount > 0
                        text: "󰎈 " + window.queueCount + " queued"
                        color: Qt.darker(Commons.Color.popups.text, 1.6)
                        font.family: Commons.Style.font.family
                        font.pixelSize: Commons.Style.font.caption
                        wrapMode: Text.WordWrap
                        width: navRail.width
                        leftPadding: Commons.Style.space(8)
                    }
                }

                // ---- view stack ----
                Item {
                    width: parent.width - navRail.width - Commons.Style.space(8)
                    height: parent.height
                    clip: true

                    // ===== SEARCH =====
                    Column {
                        visible: window.view === "search"
                        anchors.fill: parent
                        spacing: Commons.Style.space(6)

                        Row {
                            width: parent.width
                            spacing: Commons.Style.space(6)

                            Rectangle {
                                width: parent.width - Commons.Style.space(70)
                                height: Commons.Style.space(30)
                                radius: Commons.Style.cornerRadius > 0 ? Commons.Style.space(4) : 0
                                color: Qt.darker(Commons.Color.muted, 1.15)
                                border.width: searchField.activeFocus ? 1 : 0
                                border.color: Commons.Color.accent

                                TextInput {
                                    id: searchField
                                    anchors.fill: parent
                                    anchors.leftMargin: Commons.Style.space(8)
                                    anchors.rightMargin: Commons.Style.space(8)
                                    color: Commons.Color.popups.text
                                    selectionColor: Commons.Color.accent
                                    selectedTextColor: "#ffffff"
                                    font.family: Commons.Style.font.family
                                    font.pixelSize: Commons.Style.font.body
                                    clip: true
                                    verticalAlignment: TextInput.AlignVCenter
                                    onAccepted: { window.searchQuery = text; window.runSearch() }
                                    Keys.onEscapePressed: focus = false
                                }
                                Text {
                                    anchors.fill: parent
                                    anchors.leftMargin: Commons.Style.space(8)
                                    visible: searchField.text === "" && !searchField.activeFocus
                                    text: "search a song, Enter…"
                                    color: Qt.darker(Commons.Color.popups.text, 1.7)
                                    font.family: Commons.Style.font.family
                                    font.pixelSize: Commons.Style.font.body
                                    verticalAlignment: Text.AlignVCenter
                                }
                            }

                            Rectangle {
                                width: Commons.Style.space(60)
                                height: Commons.Style.space(30)
                                radius: Commons.Style.cornerRadius > 0 ? Commons.Style.space(4) : 0
                                color: Commons.Color.accent
                                Text {
                                    anchors.centerIn: parent
                                    text: "󰍉 find"
                                    color: "#ffffff"
                                    font.family: Commons.Style.font.family
                                    font.pixelSize: Commons.Style.font.caption
                                    font.bold: true
                                }
                                MouseArea {
                                    anchors.fill: parent
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: { window.searchQuery = searchField.text; window.runSearch() }
                                }
                            }
                        }

                        // results
                        ListView {
                            width: parent.width
                            height: parent.height - Commons.Style.space(38)
                            clip: true
                            boundsBehavior: Flickable.StopAtBounds
                            model: window.searchResults
                            delegate: trackRow
                            ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }
                        }
                    }

                    // ===== STATIONS =====
                    Column {
                        visible: window.view === "stations"
                        anchors.fill: parent
                        spacing: Commons.Style.space(6)

                        // category chips + refresh
                        Row {
                            width: parent.width
                            spacing: Commons.Style.space(4)

                            Repeater {
                                model: {
                                    var cats = [{category: "All", count: window.stations.length}]
                                    return cats.concat(window.stationCategories)
                                }
                                delegate: Rectangle {
                                    width: Commons.Style.space(16) + chipText.implicitWidth
                                    height: Commons.Style.space(24)
                                    radius: height / 2
                                    color: (window.stationFilter === "" && modelData.category === "All")
                                        || window.stationFilter === modelData.category
                                        ? Commons.Color.accent
                                        : Qt.darker(Commons.Color.muted, 1.2)
                                    Text {
                                        textFormat: Text.PlainText
                                        id: chipText
                                        anchors.centerIn: parent
                                        text: modelData.category + " " + modelData.count
                                        color: (window.stationFilter === "" && modelData.category === "All")
                                            || window.stationFilter === modelData.category
                                            ? "#ffffff" : Qt.darker(Commons.Color.popups.text, 1.5)
                                        font.family: Commons.Style.font.family
                                        font.pixelSize: Commons.Style.font.caption
                                    }
                                    MouseArea {
                                        anchors.fill: parent
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: {
                                            window.stationFilter = modelData.category === "All"
                                                ? "" : modelData.category
                                        }
                                    }
                                }
                            }

                            Item { width: Math.max(0, parent.width - 360); height: 1 }

                            Text {
                                text: "↻ refresh"
                                color: refreshHover.containsMouse ? Commons.Color.accent
                                    : Qt.darker(Commons.Color.popups.text, 1.5)
                                font.family: Commons.Style.font.family
                                font.pixelSize: Commons.Style.font.caption
                                anchors.verticalCenter: parent.verticalCenter

                                MouseArea {
                                    id: refreshHover
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: {
                                        window.busy = "harvesting…"
                                        window.api.post("/api/stations/refresh", {}, function(status) {
                                            window.busy = ""
                                            window.refreshStations()
                                        })
                                    }
                                }
                            }
                        }

                        // station grid
                        GridView {
                            width: parent.width
                            height: parent.height - Commons.Style.space(32)
                            clip: true
                            cellWidth: Commons.Style.space(128)
                            cellHeight: Commons.Style.space(148)
                            boundsBehavior: Flickable.StopAtBounds
                            model: window.stationFilter === ""
                                ? window.stations
                                : window.stations.filter(function(s) {
                                      return s.category === window.stationFilter })
                            delegate: Rectangle {
                                width: Commons.Style.space(120)
                                height: Commons.Style.space(140)
                                radius: Commons.Style.cornerRadius > 0 ? Commons.Style.space(6) : 0
                                color: stationHover.containsMouse
                                    ? Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g,
                                              Commons.Color.accent.b, 0.10)
                                    : Qt.darker(Commons.Color.muted, 1.1)
                                clip: true

                                Column {
                                    anchors.fill: parent
                                    anchors.margins: Commons.Style.space(4)
                                    spacing: Commons.Style.space(2)

                                    BoundedImage {
                                        width: Commons.Style.space(112)
                                        height: Commons.Style.space(112)
                                                                                source: modelData.thumbnail || ""
                                        fillMode: Image.PreserveAspectCrop
                                        sourceSize.width: 224
                                        sourceSize.height: 224
                                        active: window.visible
                                        }
                                    Text {
                                        textFormat: Text.PlainText
                                        width: parent.width
                                        text: modelData.title
                                        color: Commons.Color.popups.text
                                        font.family: Commons.Style.font.family
                                        font.pixelSize: Commons.Style.font.caption
                                        elide: Text.ElideRight
                                    }
                                    Text {
                                        textFormat: Text.PlainText
                                        width: parent.width
                                        text: (modelData.track_count || "?") + " songs · " + modelData.category
                                        color: Qt.darker(Commons.Color.popups.text, 1.6)
                                        font.family: Commons.Style.font.family
                                        font.pixelSize: Commons.Style.font.caption
                                        elide: Text.ElideRight
                                    }
                                }

                                MouseArea {
                                    id: stationHover
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: window.playStation(modelData.id)
                                }
                            }
                            ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }
                        }
                    }

                    // ===== QUEUE =====
                    Column {
                        visible: window.view === "queue"
                        anchors.fill: parent
                        spacing: Commons.Style.space(6)

                        Row {
                            width: parent.width
                            spacing: Commons.Style.space(8)

                            Text {
                                text: window.queueContext.type === "station"
                                    ? "station: " + (window.queueContext.title || "")
                                    : (window.queueContext.artist || "queue")
                                color: Commons.Color.accent
                                font.family: Commons.Style.font.family
                                font.pixelSize: Commons.Style.font.body
                                elide: Text.ElideRight
                                width: parent.width - Commons.Style.space(70)
                                anchors.verticalCenter: parent.verticalCenter
                            }
                            Text {
                                text: "clear"
                                color: Qt.darker(Commons.Color.muted, 1.2)
                                font.family: Commons.Style.font.family
                                font.pixelSize: Commons.Style.font.caption
                                anchors.verticalCenter: parent.verticalCenter

                                MouseArea {
                                    anchors.fill: parent
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: window.clearQueue()
                                }
                            }
                        }

                        ListView {
                            id: queueList
                            width: parent.width
                            height: parent.height - Commons.Style.space(30)
                            clip: true
                            boundsBehavior: Flickable.StopAtBounds
                            model: window.queueTracks
                            delegate: Rectangle {
                                width: queueList.width
                                height: Commons.Style.space(52)
                                color: "transparent"

                                Row {
                                    anchors.fill: parent
                                    anchors.leftMargin: Commons.Style.space(4)
                                    spacing: Commons.Style.space(8)

                                    BoundedImage {
                                        width: Commons.Style.space(44)
                                        height: Commons.Style.space(44)
                                        anchors.verticalCenter: parent.verticalCenter
                                                                                source: modelData.thumbnail || ""
                                        fillMode: Image.PreserveAspectCrop
                                        sourceSize.width: 88
                                        sourceSize.height: 88
                                        active: window.visible
                                        }
                                    Column {
                                        width: parent.width - Commons.Style.space(230)
                                        anchors.verticalCenter: parent.verticalCenter
                                        Text {
                                            textFormat: Text.PlainText
                                            width: parent.width
                                            text: modelData.title || modelData.id
                                            color: window.currentTrack && modelData.id === window.currentTrack.id
                                                ? Commons.Color.accent : Commons.Color.popups.text
                                            font.family: Commons.Style.font.family
                                            font.pixelSize: Commons.Style.font.body
                                            elide: Text.ElideRight
                                            font.bold: window.currentTrack && modelData.id === window.currentTrack.id
                                        }
                                        Text {
                                            textFormat: Text.PlainText
                                            width: parent.width
                                            text: modelData.artist || ""
                                            color: Qt.darker(Commons.Color.popups.text, 1.5)
                                            font.family: Commons.Style.font.family
                                            font.pixelSize: Commons.Style.font.caption
                                            elide: Text.ElideRight
                                        }
                                    }
                                    Text {
                                        textFormat: Text.PlainText
                                        width: Commons.Style.space(36)
                                        anchors.verticalCenter: parent.verticalCenter
                                        text: Math.floor((modelData.duration_s || 0) / 60) + ":"
                                              + (((modelData.duration_s || 0) % 60) < 10 ? "0" : "")
                                              + Math.floor((modelData.duration_s || 0) % 60)
                                        color: Qt.darker(Commons.Color.popups.text, 1.6)
                                        font.family: Commons.Style.font.family
                                        font.pixelSize: Commons.Style.font.caption
                                    }
                                    // reorder controls
                                    Text {
                                        text: "↑"
                                        color: Commons.Color.popups.text
                                        opacity: 0.7
                                        anchors.verticalCenter: parent.verticalCenter
                                        font.family: Commons.Style.font.family
                                        MouseArea {
                                            anchors.fill: parent
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: window.moveQueue(index, index - 1)
                                        }
                                    }
                                    Text {
                                        text: "↓"
                                        color: Commons.Color.popups.text
                                        opacity: 0.7
                                        anchors.verticalCenter: parent.verticalCenter
                                        font.family: Commons.Style.font.family
                                        MouseArea {
                                            anchors.fill: parent
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: window.moveQueue(index, index + 1)
                                        }
                                    }
                                    Text {
                                        text: "✕"
                                        color: Commons.Color.popups.text
                                        opacity: 0.7
                                        anchors.verticalCenter: parent.verticalCenter
                                        font.family: Commons.Style.font.family
                                        MouseArea {
                                            anchors.fill: parent
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: window.removeQueue(index)
                                        }
                                    }
                                }
                            }
                            ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }
                        }
                    }

                    // ===== PLAYLISTS =====
                    Row {
                        visible: window.view === "playlists"
                        anchors.fill: parent
                        spacing: Commons.Style.space(8)

                        // master list
                        Column {
                            width: Commons.Style.space(200)
                            height: parent.height
                            spacing: Commons.Style.space(4)

                            ListView {
                                id: playlistList
                                width: parent.width
                                height: parent.height - Commons.Style.space(40)
                                clip: true
                                boundsBehavior: Flickable.StopAtBounds
                                model: window.playlists
                                delegate: Rectangle {
                                    width: playlistList.width
                                    height: Commons.Style.space(34)
                                    radius: Commons.Style.cornerRadius > 0 ? Commons.Style.space(4) : 0
                                    color: window.currentPlaylistId === modelData.id
                                        ? Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g,
                                                  Commons.Color.accent.b, 0.15)
                                        : "transparent"

                                    Text {
                                        textFormat: Text.PlainText
                                        anchors.left: parent.left
                                        anchors.leftMargin: Commons.Style.space(8)
                                        anchors.verticalCenter: parent.verticalCenter
                                        width: parent.width - Commons.Style.space(30)
                                        text: modelData.name + " (" + modelData.track_count + ")"
                                        color: window.currentPlaylistId === modelData.id
                                            ? Commons.Color.accent : Commons.Color.popups.text
                                        font.family: Commons.Style.font.family
                                        font.pixelSize: Commons.Style.font.body
                                        elide: Text.ElideRight
                                    }
                                    Text {
                                        anchors.right: parent.right
                                        anchors.rightMargin: Commons.Style.space(6)
                                        anchors.verticalCenter: parent.verticalCenter
                                        text: "✕"
                                        color: Qt.darker(Commons.Color.muted, 1.0)
                                        font.family: Commons.Style.font.family
                                        font.pixelSize: Commons.Style.font.caption
                                        MouseArea {
                                            anchors.fill: parent
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: {
                                                window.api.del("/api/playlists/" + modelData.id, function() {
                                                    if (window.currentPlaylistId === modelData.id) {
                                                        window.currentPlaylistId = -1
                                                        window.playlistTracks = []
                                                    }
                                                    window.refreshPlaylists()
                                                })
                                            }
                                        }
                                    }
                                    MouseArea {
                                        anchors.fill: parent
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: {
                                            window.currentPlaylistId = modelData.id
                                            window.refreshPlaylist()
                                        }
                                    }
                                }
                            }

                            // new playlist
                            Row {
                                width: parent.width
                                spacing: Commons.Style.space(4)
                                Rectangle {
                                    width: parent.width - Commons.Style.space(34)
                                    height: Commons.Style.space(28)
                                    radius: Commons.Style.cornerRadius > 0 ? Commons.Style.space(4) : 0
                                    color: Qt.darker(Commons.Color.muted, 1.15)
                                    border.width: newPlaylistField.activeFocus ? 1 : 0
                                    border.color: Commons.Color.accent
                                    TextInput {
                                        id: newPlaylistField
                                        anchors.fill: parent
                                        anchors.leftMargin: Commons.Style.space(6)
                                        color: Commons.Color.popups.text
                                        selectionColor: Commons.Color.accent
                                        font.family: Commons.Style.font.family
                                        font.pixelSize: Commons.Style.font.caption
                                        clip: true
                                        verticalAlignment: TextInput.AlignVCenter
                                        onAccepted: {
                                            if (text.trim() === "") return
                                            window.api.post("/api/playlists", {name: text.trim()}, function(status) {
                                                newPlaylistField.text = ""
                                                window.refreshPlaylists()
                                            })
                                        }
                                    }
                                }
                                Text {
                                    text: "＋"
                                    color: Commons.Color.accent
                                    font.family: Commons.Style.font.family
                                    font.pixelSize: Commons.Style.font.body
                                    anchors.verticalCenter: parent.verticalCenter
                                    MouseArea {
                                        anchors.fill: parent
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: newPlaylistField.accepted()
                                    }
                                }
                            }
                        }

                        // detail
                        Column {
                            width: parent.width - Commons.Style.space(208)
                            height: parent.height
                            spacing: Commons.Style.space(4)
                            visible: window.currentPlaylistId >= 0

                            Row {
                                width: parent.width
                                Text {
                                    text: "▶ play all"
                                    color: Commons.Color.accent
                                    font.family: Commons.Style.font.family
                                    font.pixelSize: Commons.Style.font.body
                                    font.bold: true

                                    MouseArea {
                                        anchors.fill: parent
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: {
                                            var ids = []
                                            for (var i = 0; i < window.playlistTracks.length; i++)
                                                ids.push(window.playlistTracks[i].id)
                                            if (ids.length === 0) return
                                            window.api.post("/api/queue", {track_ids: ids, play_now: true}, function() {
                                                window.refreshQueue(); window.refreshPlayer()
                                            })
                                        }
                                    }
                                }
                            }

                            ListView {
                                id: playlistDetail
                                width: parent.width
                                height: parent.height - Commons.Style.space(30)
                                clip: true
                                boundsBehavior: Flickable.StopAtBounds
                                model: window.playlistTracks
                                delegate: Rectangle {
                                    width: playlistDetail.width
                                    height: Commons.Style.space(48)
                                    color: "transparent"
                                    Row {
                                        anchors.fill: parent
                                        anchors.leftMargin: Commons.Style.space(4)
                                        spacing: Commons.Style.space(8)
                                        BoundedImage {
                                            width: Commons.Style.space(40)
                                            height: Commons.Style.space(40)
                                            anchors.verticalCenter: parent.verticalCenter
                                                                                        source: modelData.thumbnail || ""
                                            fillMode: Image.PreserveAspectCrop
                                            sourceSize.width: 80
                                            sourceSize.height: 80
                                            active: window.visible
                                            }
                                        Column {
                                            width: parent.width - Commons.Style.space(130)
                                            anchors.verticalCenter: parent.verticalCenter
                                            Text {
                                                textFormat: Text.PlainText
                                                width: parent.width
                                                text: modelData.title || modelData.id
                                                color: Commons.Color.popups.text
                                                font.family: Commons.Style.font.family
                                                font.pixelSize: Commons.Style.font.body
                                                elide: Text.ElideRight
                                            }
                                            Text {
                                                textFormat: Text.PlainText
                                                width: parent.width
                                                text: modelData.artist || ""
                                                color: Qt.darker(Commons.Color.popups.text, 1.5)
                                                font.family: Commons.Style.font.family
                                                font.pixelSize: Commons.Style.font.caption
                                                elide: Text.ElideRight
                                            }
                                        }
                                        Text {
                                            text: "▶"
                                            color: Commons.Color.accent
                                            anchors.verticalCenter: parent.verticalCenter
                                            font.family: Commons.Style.font.family
                                            MouseArea {
                                                anchors.fill: parent
                                                cursorShape: Qt.PointingHandCursor
                                                onClicked: window.playTrack(modelData)
                                            }
                                        }
                                        Text {
                                            text: "✕"
                                            color: Qt.darker(Commons.Color.popups.text, 1.6)
                                            anchors.verticalCenter: parent.verticalCenter
                                            font.family: Commons.Style.font.family
                                            MouseArea {
                                                anchors.fill: parent
                                                cursorShape: Qt.PointingHandCursor
                                                onClicked: {
                                                    window.api.del("/api/playlists/" + window.currentPlaylistId
                                                                   + "/tracks?position=" + index, function() {
                                                        window.refreshPlaylist()
                                                    })
                                                }
                                            }
                                        }
                                    }
                                }
                                ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }
                            }
                        }
                    }

                    // ===== LIBRARY =====
                    Column {
                        visible: window.view === "library"
                        anchors.fill: parent
                        spacing: Commons.Style.space(6)

                        Row {
                            width: parent.width
                            spacing: Commons.Style.space(8)

                            Rectangle {
                                width: parent.width - Commons.Style.space(140)
                                height: Commons.Style.space(28)
                                radius: Commons.Style.cornerRadius > 0 ? Commons.Style.space(4) : 0
                                color: Qt.darker(Commons.Color.muted, 1.15)
                                border.width: libraryField.activeFocus ? 1 : 0
                                border.color: Commons.Color.accent
                                TextInput {
                                    id: libraryField
                                    anchors.fill: parent
                                    anchors.leftMargin: Commons.Style.space(6)
                                    color: Commons.Color.popups.text
                                    selectionColor: Commons.Color.accent
                                    font.family: Commons.Style.font.family
                                    font.pixelSize: Commons.Style.font.caption
                                    clip: true
                                    verticalAlignment: TextInput.AlignVCenter
                                    onTextChanged: {
                                        window.libraryQuery = text
                                        libraryTimer.restart()
                                    }
                                    Timer {
                                        id: libraryTimer
                                        interval: 400
                                        onTriggered: window.refreshLibrary()
                                    }
                                }
                                Text {
                                    anchors.fill: parent
                                    anchors.leftMargin: Commons.Style.space(6)
                                    visible: libraryField.text === ""
                                    text: "filter library…"
                                    color: Qt.darker(Commons.Color.popups.text, 1.7)
                                    font.family: Commons.Style.font.family
                                    font.pixelSize: Commons.Style.font.caption
                                    verticalAlignment: Text.AlignVCenter
                                }
                            }

                            Text {
                                text: window.libraryFavorites ? "♥ favorites" : "♡ favorites"
                                color: window.libraryFavorites ? Commons.Color.accent
                                    : Qt.darker(Commons.Color.popups.text, 1.5)
                                font.family: Commons.Style.font.family
                                font.pixelSize: Commons.Style.font.caption
                                anchors.verticalCenter: parent.verticalCenter

                                MouseArea {
                                    anchors.fill: parent
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: {
                                        window.libraryFavorites = !window.libraryFavorites
                                        window.refreshLibrary()
                                    }
                                }
                            }
                        }

                        ListView {
                            id: libraryList
                            width: parent.width
                            height: parent.height - Commons.Style.space(34)
                            clip: true
                            boundsBehavior: Flickable.StopAtBounds
                            model: window.libraryTracks
                            delegate: Rectangle {
                                width: libraryList.width
                                height: Commons.Style.space(48)
                                color: "transparent"
                                Row {
                                    anchors.fill: parent
                                    anchors.leftMargin: Commons.Style.space(4)
                                    spacing: Commons.Style.space(8)
                                    BoundedImage {
                                        width: Commons.Style.space(40)
                                        height: Commons.Style.space(40)
                                        anchors.verticalCenter: parent.verticalCenter
                                                                                source: modelData.thumbnail || ""
                                        fillMode: Image.PreserveAspectCrop
                                        sourceSize.width: 80
                                        sourceSize.height: 80
                                        active: window.visible
                                        }
                                    Column {
                                        width: parent.width - Commons.Style.space(190)
                                        anchors.verticalCenter: parent.verticalCenter
                                        Text {
                                            textFormat: Text.PlainText
                                            width: parent.width
                                            text: modelData.title || modelData.id
                                            color: Commons.Color.popups.text
                                            font.family: Commons.Style.font.family
                                            font.pixelSize: Commons.Style.font.body
                                            elide: Text.ElideRight
                                        }
                                        Text {
                                            textFormat: Text.PlainText
                                            width: parent.width
                                            text: modelData.artist || ""
                                            color: Qt.darker(Commons.Color.popups.text, 1.5)
                                            font.family: Commons.Style.font.family
                                            font.pixelSize: Commons.Style.font.caption
                                            elide: Text.ElideRight
                                        }
                                    }
                                    Text {
                                        textFormat: Text.PlainText
                                        width: Commons.Style.space(60)
                                        anchors.verticalCenter: parent.verticalCenter
                                        text: "×" + modelData.play_count
                                        color: Qt.darker(Commons.Color.popups.text, 1.6)
                                        font.family: Commons.Style.font.family
                                        font.pixelSize: Commons.Style.font.caption
                                    }
                                    Text {
                                        textFormat: Text.PlainText
                                        text: modelData.favorite ? "♥" : "♡"
                                        color: modelData.favorite ? Commons.Color.accent
                                            : Qt.darker(Commons.Color.popups.text, 1.5)
                                        anchors.verticalCenter: parent.verticalCenter
                                        font.family: Commons.Style.font.family
                                        MouseArea {
                                            anchors.fill: parent
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: window.toggleFavorite(modelData, window.refreshLibrary)
                                        }
                                    }
                                    Text {
                                        text: "▶"
                                        color: Commons.Color.accent
                                        anchors.verticalCenter: parent.verticalCenter
                                        font.family: Commons.Style.font.family
                                        MouseArea {
                                            anchors.fill: parent
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: window.playTrack(modelData)
                                        }
                                    }
                                    Text {
                                        text: "＋"
                                        color: Commons.Color.popups.text
                                        opacity: 0.8
                                        anchors.verticalCenter: parent.verticalCenter
                                        font.family: Commons.Style.font.family
                                        MouseArea {
                                            anchors.fill: parent
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: window.queueTrack(modelData)
                                        }
                                    }
                                    Text {
                                        text: "☰"
                                        color: Commons.Color.popups.text
                                        opacity: 0.8
                                        anchors.verticalCenter: parent.verticalCenter
                                        font.family: Commons.Style.font.family
                                        MouseArea {
                                            anchors.fill: parent
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: window.pickerTrack = modelData
                                        }
                                    }
                                }
                            }
                            ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }
                        }
                    }
                }
                }
            }

            // ---- bottom bar: now playing + transport ----
            Rectangle {
                id: bottomBar
                width: parent.width
                height: Commons.Style.space(56)
                radius: Commons.Style.cornerRadius > 0 ? Commons.Style.space(6) : 0
                color: Qt.darker(Commons.Color.muted, 1.1)

                Row {
                    anchors.fill: parent
                    anchors.leftMargin: Commons.Style.space(8)
                    anchors.rightMargin: Commons.Style.space(8)
                    spacing: Commons.Style.space(10)

                    BoundedImage {
                        width: Commons.Style.space(44)
                        height: Commons.Style.space(44)
                        anchors.verticalCenter: parent.verticalCenter
                        source: window.currentTrack ? (window.currentTrack.thumbnail || "") : ""
                        fillMode: Image.PreserveAspectCrop
                        sourceSize.width: 88
                        sourceSize.height: 88
                        active: window.visible
                    }
                    Column {
                        width: parent.width - Commons.Style.space(200)
                        anchors.verticalCenter: parent.verticalCenter
                        Text {
                            textFormat: Text.PlainText
                            width: parent.width
                            text: window.currentTrack ? (window.currentTrack.title || "") : "nothing playing"
                            color: Commons.Color.popups.text
                            font.family: Commons.Style.font.family
                            font.pixelSize: Commons.Style.font.subtitle
                            font.bold: true
                            elide: Text.ElideRight
                        }
                        Text {
                            textFormat: Text.PlainText
                            width: parent.width
                            text: window.currentTrack ? (window.currentTrack.artist || "") : ""
                            color: Qt.darker(Commons.Color.popups.text, 1.5)
                            font.family: Commons.Style.font.family
                            font.pixelSize: Commons.Style.font.caption
                            elide: Text.ElideRight
                        }
                    }

                    // transport (MPRIS — works for mpv and any player)
                    Text {
                        text: "󰒮"
                        color: window.activePlayer && window.activePlayer.canGoPrevious
                            ? Commons.Color.popups.text : Qt.darker(Commons.Color.muted, 1.3)
                        font.family: Commons.Style.font.family
                        font.pixelSize: Commons.Style.font.title
                        anchors.verticalCenter: parent.verticalCenter
                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: if (window.activePlayer && window.activePlayer.canGoPrevious)
                                           window.activePlayer.previous()
                        }
                    }
                    Text {
                        text: window.activePlayer && window.activePlayer.isPlaying ? "󰏤" : "󰐊"
                        color: Commons.Color.accent
                        font.family: Commons.Style.font.family
                        font.pixelSize: Commons.Style.font.title
                        anchors.verticalCenter: parent.verticalCenter
                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: if (window.activePlayer) window.activePlayer.togglePlaying()
                        }
                    }
                    Text {
                        text: "󰒭"
                        color: window.activePlayer && window.activePlayer.canGoNext
                            ? Commons.Color.popups.text : Qt.darker(Commons.Color.muted, 1.3)
                        font.family: Commons.Style.font.family
                        font.pixelSize: Commons.Style.font.title
                        anchors.verticalCenter: parent.verticalCenter
                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: if (window.activePlayer && window.activePlayer.canGoNext)
                                           window.activePlayer.next()
                        }
                    }

                    // volume — always visible, so a silent player is
                    // never a mystery
                    Slider {
                        width: Commons.Style.space(110)
                        height: Commons.Style.space(24)
                        anchors.verticalCenter: parent.verticalCenter
                        from: 0
                        to: 100
                        value: window.playerVolume
                        onMoved: window.setVolume(value)
                    }
                    Text {
                        width: Commons.Style.space(34)
                        text: Math.round(window.playerVolume) + "%"
                        color: window.playerVolume < 5
                            ? Commons.Color.accent   // loud warning when silent
                            : Qt.darker(Commons.Color.popups.text, 1.6)
                        font.family: Commons.Style.font.family
                        font.pixelSize: Commons.Style.font.caption
                        anchors.verticalCenter: parent.verticalCenter
                    }
                }
            }
        }
    }

    // ---- reusable search-result row ----
    Component {
        id: trackRow
        Rectangle {
            width: parent ? parent.width : 0
            height: Commons.Style.space(52)
            color: "transparent"

            Row {
                anchors.fill: parent
                anchors.leftMargin: Commons.Style.space(4)
                spacing: Commons.Style.space(8)

                BoundedImage {
                    width: Commons.Style.space(44)
                    height: Commons.Style.space(44)
                    anchors.verticalCenter: parent.verticalCenter
                                        source: modelData.thumbnail || ""
                    fillMode: Image.PreserveAspectCrop
                    sourceSize.width: 88
                    sourceSize.height: 88
                    active: window.visible
                    }
                Column {
                    width: parent.width - Commons.Style.space(200)
                    anchors.verticalCenter: parent.verticalCenter
                    Text {
                        textFormat: Text.PlainText
                        width: parent.width
                        text: modelData.title || modelData.id
                        color: Commons.Color.popups.text
                        font.family: Commons.Style.font.family
                        font.pixelSize: Commons.Style.font.body
                        elide: Text.ElideRight
                    }
                    Text {
                        textFormat: Text.PlainText
                        width: parent.width
                        text: modelData.artist || ""
                        color: Qt.darker(Commons.Color.popups.text, 1.5)
                        font.family: Commons.Style.font.family
                        font.pixelSize: Commons.Style.font.caption
                        elide: Text.ElideRight
                    }
                }
                Text {
                    textFormat: Text.PlainText
                    text: modelData.favorite ? "♥" : "♡"
                    color: modelData.favorite ? Commons.Color.accent
                        : Qt.darker(Commons.Color.popups.text, 1.5)
                    anchors.verticalCenter: parent.verticalCenter
                    font.family: Commons.Style.font.family
                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: window.toggleFavorite(modelData, null)
                    }
                }
                Text {
                    text: "▶"
                    color: Commons.Color.accent
                    anchors.verticalCenter: parent.verticalCenter
                    font.family: Commons.Style.font.family
                    font.pixelSize: Commons.Style.font.body
                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: window.playTrack(modelData)
                    }
                }
                Text {
                    text: "+"
                    color: queueHover.containsMouse ? Commons.Color.accent
                        : Commons.Color.popups.text
                    opacity: 0.85
                    anchors.verticalCenter: parent.verticalCenter
                    font.family: Commons.Style.font.family
                    font.pixelSize: Commons.Style.font.title
                    font.bold: true
                    MouseArea {
                        id: queueHover
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: window.queueTrack(modelData)
                    }
                }
                Text {
                    text: "☰"
                    color: pickHover.containsMouse ? Commons.Color.accent
                        : Commons.Color.popups.text
                    opacity: 0.85
                    anchors.verticalCenter: parent.verticalCenter
                    font.family: Commons.Style.font.family
                    font.pixelSize: Commons.Style.font.body
                    MouseArea {
                        id: pickHover
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: window.pickerTrack = modelData
                    }
                }
            }
        }
    }

    // ---- playlist picker overlay ----
    // Dim scrim over everything: click anywhere outside to dismiss.
    Rectangle {
        visible: window.pickerTrack !== null
        anchors.fill: parent
        color: Qt.rgba(0, 0, 0, 0.45)
        z: 190

        MouseArea {
            anchors.fill: parent
            onClicked: window.pickerTrack = null
        }
    }

    Rectangle {
        visible: window.pickerTrack !== null
        anchors.centerIn: parent
        width: Commons.Style.space(300)
        height: pickerCol.implicitHeight + Commons.Style.space(24)
        radius: Commons.Style.cornerRadius
        color: Commons.Color.popups.background
        border.width: 1
        border.color: Commons.Color.muted
        z: 200

        Column {
            id: pickerCol
            anchors.top: parent.top
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.margins: Commons.Style.space(12)
            spacing: Commons.Style.space(8)

            Text {
                text: "add to playlist"
                color: Commons.Color.accent
                font.family: Commons.Style.font.family
                font.pixelSize: Commons.Style.font.body
                font.bold: true
            }
            Text {
                width: parent.width
                text: window.pickerTrack ? (window.pickerTrack.title || window.pickerTrack.id) : ""
                color: Qt.darker(Commons.Color.popups.text, 1.5)
                font.family: Commons.Style.font.family
                font.pixelSize: Commons.Style.font.caption
                elide: Text.ElideRight
            }

            Rectangle {
                width: parent.width
                height: Math.max(Commons.Style.space(96),
                                 Math.min(Commons.Style.space(200),
                                          window.playlists.length * Commons.Style.space(32)))
                radius: Commons.Style.cornerRadius > 0 ? Commons.Style.space(4) : 0
                color: Qt.darker(Commons.Color.muted, 1.1)
                clip: true

                Text {
                    anchors.centerIn: parent
                    visible: window.playlists.length === 0
                    text: "no playlists yet —\ntype a name below to create one"
                    color: Qt.darker(Commons.Color.popups.text, 1.6)
                    font.family: Commons.Style.font.family
                    font.pixelSize: Commons.Style.font.caption
                    horizontalAlignment: Text.AlignHCenter
                }

                ListView {
                    anchors.fill: parent
                    visible: window.playlists.length > 0
                    clip: true
                    model: window.playlists
                    delegate: Rectangle {
                        width: pickerList.width
                        height: Commons.Style.space(32)
                        color: plRowHover.containsMouse
                            ? Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g,
                                      Commons.Color.accent.b, 0.12)
                            : "transparent"

                        Text {
                            textFormat: Text.PlainText
                            id: pickerList
                            anchors.left: parent.left
                            anchors.leftMargin: Commons.Style.space(8)
                            anchors.verticalCenter: parent.verticalCenter
                            width: parent.width - Commons.Style.space(16)
                            text: modelData.name + " (" + modelData.track_count + ")"
                            color: Commons.Color.popups.text
                            font.family: Commons.Style.font.family
                            font.pixelSize: Commons.Style.font.body
                            elide: Text.ElideRight
                        }
                        MouseArea {
                            id: plRowHover
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                if (!window.pickerTrack) return
                                window.api.post("/api/playlists/" + modelData.id + "/tracks",
                                                {track_id: window.pickerTrack.id}, function(status) {
                                    window.refreshPlaylists(window.refreshPlaylist)
                                })
                                window.pickerTrack = null
                            }
                        }
                    }
                }
            }

            // new playlist: type a name, Enter creates it AND adds the track
            Row {
                width: parent.width
                spacing: Commons.Style.space(6)

                Rectangle {
                    width: parent.width - Commons.Style.space(40)
                    height: Commons.Style.space(30)
                    radius: Commons.Style.cornerRadius > 0 ? Commons.Style.space(4) : 0
                    color: Qt.darker(Commons.Color.muted, 1.15)
                    border.width: newPlField.activeFocus ? 1 : 0
                    border.color: Commons.Color.accent

                    TextInput {
                        id: newPlField
                        anchors.fill: parent
                        anchors.leftMargin: Commons.Style.space(8)
                        anchors.rightMargin: Commons.Style.space(8)
                        color: Commons.Color.popups.text
                        selectionColor: Commons.Color.accent
                        selectedTextColor: "#ffffff"
                        font.family: Commons.Style.font.family
                        font.pixelSize: Commons.Style.font.body
                        clip: true
                        verticalAlignment: TextInput.AlignVCenter
                        Keys.onEscapePressed: window.pickerTrack = null
                        onAccepted: {
                            const name = text.trim()
                            if (name === "" || !window.pickerTrack) return
                            window.api.post("/api/playlists", {name: name}, function(status, data) {
                                if (status !== 200 || !data || !data.playlist) {
                                    newPlField.text = ""   // probably exists already
                                    return
                                }
                                const plid = data.playlist.id
                                window.api.post("/api/playlists/" + plid + "/tracks",
                                                {track_id: window.pickerTrack.id}, function() {
                                    window.refreshPlaylists(window.refreshPlaylist)
                                    window.pickerTrack = null
                                })
                            })
                        }
                    }
                    Text {
                        anchors.fill: parent
                        anchors.leftMargin: Commons.Style.space(8)
                        visible: newPlField.text === "" && !newPlField.activeFocus
                        text: "new playlist name…"
                        color: Qt.darker(Commons.Color.popups.text, 1.7)
                        font.family: Commons.Style.font.family
                        font.pixelSize: Commons.Style.font.body
                        verticalAlignment: Text.AlignVCenter
                    }
                }
                Rectangle {
                    width: Commons.Style.space(34)
                    height: Commons.Style.space(30)
                    radius: Commons.Style.cornerRadius > 0 ? Commons.Style.space(4) : 0
                    color: Commons.Color.accent
                    Text {
                        anchors.centerIn: parent
                        text: "＋"
                        color: "#ffffff"
                        font.family: Commons.Style.font.family
                        font.pixelSize: Commons.Style.font.body
                        font.bold: true
                    }
                    MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: newPlField.accepted()
                    }
                }
            }

            Text {
                text: "cancel"
                color: Qt.darker(Commons.Color.muted, 1.0)
                font.family: Commons.Style.font.family
                font.pixelSize: Commons.Style.font.caption
                anchors.horizontalCenter: parent.horizontalCenter

                MouseArea {
                    anchors.fill: parent
                    cursorShape: Qt.PointingHandCursor
                    onClicked: window.pickerTrack = null
                }
            }
        }
    }
}
