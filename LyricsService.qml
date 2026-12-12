import QtQuick

// LyricsService — lyrics fetch chain for the lyrics panel.
// Hop 0: local lyrigen daemon (127.0.0.1:8741) — word-level LRCs baked on
//   this machine; also queues background bakes for tracks it doesn't know.
// Hop 1+: LRCLIB (free, keyless) with title-cleaning fallback passes.
// Provides synced (line- and word-level) and plain lyrics with per-track
// caching. Used by LyricsPanel; lives in the cava plugin repo (self-contained).
QtObject {
    id: root

    // Cache: key "artist|title|album" -> parsed result. Bounded: long
    // listening sessions churn tracks, an unbounded map grows forever.
    property var cache: ({})
    readonly property int cacheLimit: 40

    // Insert with FIFO eviction (JS objects keep insertion order).
    function cacheEvictInsert(key, result) {
        cache[key] = result
        const keys = Object.keys(cache)
        if (keys.length > cacheLimit)
            delete cache[keys[0]]
    }
    
    // Per-track sync offsets (seconds), keyed the same as the lyrics cache
    property var offsetCache: ({})

    // Current fetch state
    property string currentKey: ""
    property var currentLines: []       // [{time: seconds, text: string}] (empty if plain)
    property string plainText: ""       // for unsynced lyrics
    property bool synced: false
    property bool loading: false
    property bool notFound: false
    property string errorMessage: ""

    // Local lyrigen daemon (word-level LRCs baked on this machine).
    // Hop 0 of the fetch chain; queue jobs for tracks it doesn't know.
    property string localApiBase: "http://127.0.0.1:8741"
    property string currentTrackUrl: ""   // MPRIS xesam:url of the playing track
    property string currentArtist: ""     // RAW MPRIS metadata of the current
    property string currentTitle: ""      // fetch — queue keys MUST match
    property string currentAlbum: ""      // lookup keys exactly
    property var queuedKeys: ({})         // tracks we already queued this session
    property bool baking: false           // a word-level LRC is being generated
    property bool wordLevel: false        // current lyrics have real word timings

    // Daemon version handshake: the background-bake opt-in only works
    // against daemons that understand the `background` field — an older
    // daemon would ignore it and fetch remote media anyway. Unknown
    // version = incompatible (fail closed).
    property string daemonVersion: ""
    property bool daemonVersionChecked: false

    function checkDaemonVersion() {
        if (daemonVersionChecked) return
        const xhr = new XMLHttpRequest()
        xhr.open("GET", localApiBase + "/api/health")
        deadline(xhr, 3000)
        xhr.onreadystatechange = function() {
            if (xhr.readyState !== XMLHttpRequest.DONE) return
            try {
                if (xhr.status === 200) {
                    const data = JSON.parse(xhr.responseText)
                    daemonVersion = data.version || ""
                }
            } catch (e) { /* daemon down or pre-version health */ }
            daemonVersionChecked = true
        }
        xhr.send()
    }

    function versionAtLeast(v) {
        if (!daemonVersion) return false
        const a = daemonVersion.split("."), b = v.split(".")
        for (let i = 0; i < Math.max(a.length, b.length); i++) {
            const x = parseInt(a[i] || "0", 10)
            const y = parseInt(b[i] || "0", 10)
            if (x !== y) return x > y
        }
        return true
    }

    signal lyricsReady()
    signal fetchFailed(string reason)

    function trackKey(artist, title, album) {
        return (artist || "") + "|" + (title || "") + "|" + (album || "")
    }

    // REAL deadline: QML's XMLHttpRequest does not implement the
    // timeout property, so a Timer-driven abort is the only effective
    // deadline (a stalled request previously left the panel "loading"
    // forever while LOOKING covered). The timer destroys itself when it
    // fires and is a no-op if the request already completed.
    function deadline(xhr, ms, onAbort) {
        const t = Qt.createQmlObject(
            "import QtQuick; Timer { interval: " + ms + " }", this)
        t.triggered.connect(function() {
            if (xhr.readyState !== 0 && xhr.readyState !== 4) {
                try { xhr.abort() } catch (e) {}
                if (onAbort) onAbort()
            }
            t.destroy()
        })
        t.start()
    }

    function getSyncOffset(key) {
        return offsetCache[key] !== undefined ? offsetCache[key] : 0
    }

    function setSyncOffset(key, value) {
        if (isFinite(value)) {
            offsetCache[key] = value
        }
    }

    // Clean Firefox/Chrome-style titles: "Artist - Track" -> "Track"
    function cleanTitle(artist, title) {
        let t = (title || "").trim()
        if (artist && t.toLowerCase().startsWith(artist.toLowerCase() + " - ")) {
            t = t.substring(artist.length + 3).trim()
        }
        return t
    }

    // Extract artist from a title like "Miley Cyrus - Edge of Midnight"
    // when the MPRIS artist is a YouTube channel name
    function extractArtistFromTitle(title) {
        const m = (title || "").match(/^(.+?)\s+-\s+(.+)$/)
        return m ? m[1].trim() : ""
    }

    // Strip "feat. ..." suffix for better LRCLIB matching
    function stripFeat(title) {
        return (title || "").replace(/\s*feat\.?\s+.*$/i, "").trim()
    }

    // Strip YouTube suffixes: "(Official Video)", "[HD]", "(Lyrics)", etc.
    function stripYouTubeSuffixes(title) {
        let t = (title || "").trim()
        let changed = true
        while (changed) {
            changed = false
            const m = t.match(/[\s]*[\(\[][^)\]]*(?:video|lyric|audio|official|HD|4K|MV|remaster|visualizer|live|remix|edit|acoustic|version|anniversary|remastered|expanded|deluxe|special|collector|edition)[^)\]]*[\)\]]\s*$/i)
            if (m) {
                t = t.substring(0, m.index).trim()
                changed = true
            }
        }
        return t
    }

    // Nuclear option: strip ALL trailing bracketed/parenthetical groups.
    // YouTube annotations are almost never part of the actual song title.
    function stripAllTrailingBrackets(title) {
        let t = (title || "").trim()
        let changed = true
        while (changed) {
            changed = false
            const m = t.match(/[\s]*[\(\[][^)\]]*[\)\]]\s*$/)
            if (m && m.index > 0) {
                t = t.substring(0, m.index).trim()
                changed = true
            }
        }
        return t
    }

    // remote=false is LOCAL-ONLY mode (the closed-panel prefetch):
    // nothing leaves the machine — no LRCLIB lookup, only the localhost
    // daemon check and a background bake queue. The full remote chain
    // runs when a panel is open and someone is looking.
    function fetch(artist, title, album, trackUrl, remote) {
        const key = trackKey(artist, title, album)
        if (key === currentKey) return

        currentTrackUrl = trackUrl || ""
        currentArtist = artist || ""
        currentTitle = title || ""
        currentAlbum = album || ""
        checkDaemonVersion()   // warm the version handshake early

        // Cache hit?
        if (cache[key] !== undefined) {
            applyResult(cache[key])
            currentKey = key
            lyricsReady()
            // Line-level cached result: a background bake may have
            // completed since it was cached — one cheap daemon re-check;
            // a ready word-level LRC replaces the view (and re-renders).
            if (!cache[key].local) {
                refreshLocal()
            }
            return
        }
        currentKey = key
        loading = true
        notFound = false
        errorMessage = ""
        currentLines = []
        plainText = ""
        synced = false
        baking = false

        // Hop 0: local lyrigen daemon — word-level LRC baked on this machine
        fetchFromLocal(key, artist, title, album, function() {
            if (remote === false) {
                // closed-panel prefetch: stop here — queue a bake
                // (localhost) marked background so the daemon applies
                // its remote-acquisition opt-in; no track metadata goes
                // to any remote host
                loading = false
                queueLocalBake(key, "", true)
                return
            }
            // Local miss/pending: the LRCLIB chain as before
            const cleanT = cleanTitle(artist, title)
            const pass1Title = stripYouTubeSuffixes(stripFeat(cleanT))
            console.log("LYRICS pass 1: artist=" + JSON.stringify(artist) + " title=" + JSON.stringify(pass1Title))

            fetchFromLrclib(artist, pass1Title, album, key, function() {
                // Pass 2: extract real artist from title (YouTube channel-name issue)
                const embeddedArtist = extractArtistFromTitle(title)
                if (embeddedArtist && embeddedArtist.toLowerCase() !== (artist || "").toLowerCase()) {
                    const cleanT2 = cleanTitle(embeddedArtist, title)
                    const pass2Title = stripYouTubeSuffixes(stripFeat(cleanT2))
                    console.log("LYRICS pass 2: artist=" + JSON.stringify(embeddedArtist) + " title=" + JSON.stringify(pass2Title))
                    fetchFromLrclib(embeddedArtist, pass2Title, album, key, function() {
                        tryNuclear()
                    })
                } else {
                    tryNuclear()
                }
            })

            function tryNuclear() {
                // Pass 3: strip ALL trailing brackets (catches [45th Anniversary] etc.)
                const nuclearTitle = stripAllTrailingBrackets(stripFeat(cleanT))
                if (nuclearTitle !== pass1Title && nuclearTitle.length > 0) {
                    console.log("LYRICS pass 3 (nuclear): artist=" + JSON.stringify(artist) + " title=" + JSON.stringify(nuclearTitle))
                    fetchFromLrclib(artist, nuclearTitle, album, key, null)
                } else {
                    notFound = true
                    loading = false
                    // Nothing anywhere — queue a pure-STT bake so next play
                    // has word-level lyrics even without known text.
                    queueLocalBake(key, "")
                    fetchFailed("Not found")
                }
            }
        })
    }

    // Hop 0: ask the local lyrigen daemon for a baked word-level LRC.
    //   ready   -> apply and stop the chain
    //   pending -> mark baking, fall through to LRCLIB for now
    //   unknown / daemon down -> LRCLIB chain as before
    function fetchFromLocal(key, artist, title, album, onMiss) {
        const url = localApiBase + "/api/lyrics" +
            "?artist=" + encodeURIComponent(artist || "") +
            "&title=" + encodeURIComponent(title || "") +
            "&album=" + encodeURIComponent(album || "")

        const xhr = new XMLHttpRequest()
        xhr.open("GET", url)
        deadline(xhr, 5000, onMiss)   // a hung daemon must not stall the chain
        xhr.onreadystatechange = function() {
            if (xhr.readyState !== XMLHttpRequest.DONE) return
            if (xhr.status === 200) {
                try {
                    const data = JSON.parse(xhr.responseText)
                    if (data.status === "ready" && data.lrc && data.lrc.length > 0) {
                        const result = {
                            lines: parseLrc(data.lrc),
                            plain: "",
                            synced: true,
                            instrumental: false,
                            local: true
                        }
                        cacheEvictInsert(key, result)
                        applyResult(result)
                        loading = false
                        baking = false
                        currentKey = key
                        lyricsReady()
                        console.log("LYRICS local: word-level LRC ready for " + key)
                        return
                    }
                    if (data.status === "pending") {
                        baking = true
                        console.log("LYRICS local: bake in progress for " + key)
                    }
                } catch (e) {
                    console.log("LYRICS local parse error: " + e)
                }
            }
            // unknown, pending, or daemon not running
            onMiss()
        }
        xhr.send()
    }

    // Fire-and-forget: ask the daemon to bake a word-level LRC in the
    // background so it exists next time this track plays. Keyed by the
    // RAW current metadata — the same key the daemon is looked up with,
    // NOT the cleaned LRCLIB-pass values (they'd orphan the bake).
    // background=true marks a CLOSED-PANEL queue (the prefetch); the
    // daemon refuses those for remote media unless opted in.
    function queueLocalBake(key, text, background) {
        if (!currentTrackUrl || currentTrackUrl.length === 0) return   // no audio source
        if (queuedKeys[key]) return
        // Background + remote media: the opt-in only holds if the daemon
        // understands the `background` field. An older daemon ignores it
        // and would fetch anyway — fail closed instead.
        if (background === true && currentTrackUrl.indexOf("file://") !== 0) {
            checkDaemonVersion()
            if (!versionAtLeast("0.2.0")) {
                console.log("LYRICS local: daemon pre-0.2.0 (or unknown) — " +
                            "skipping background bake for remote media")
                queuedKeys[key] = true   // don't retry every track change
                return
            }
        }
        queuedKeys[key] = true

        const body = JSON.stringify({
            artist: currentArtist,
            title: currentTitle,
            album: currentAlbum,
            fileUrl: currentTrackUrl,
            transcriptText: text || "",
            background: background === true
        })
        const xhr = new XMLHttpRequest()
        xhr.open("POST", localApiBase + "/api/queue-lyrics")
        xhr.setRequestHeader("Content-Type", "application/json")
        deadline(xhr, 5000)   // fire-and-forget, never hang forever
        xhr.onreadystatechange = function() {
            if (xhr.readyState !== XMLHttpRequest.DONE) return
            try {
                const data = JSON.parse(xhr.responseText)
                if (data.status === "queued" || data.status === "pending") {
                    // Daemon accepted (or is already running) the job —
                    // surface it in the status line.
                    baking = true
                    console.log("LYRICS local: bake " + data.status + " for " + key)
                }
            } catch (e) { /* non-JSON response — daemon down */ }
        }
        xhr.send(body)
    }

    // Periodic re-check while a panel is open: swap in the word-level LRC
    // as soon as its bake completes. Called by the panel's poll timer.
    function refreshLocal() {
        if (!currentKey) return
        if (cache[currentKey] && cache[currentKey].local) return   // already word-level
        fetchFromLocal(currentKey, currentArtist, currentTitle, currentAlbum, function() {})
    }

    // YouTube search via the daemon (yt-dlp ytsearch). Callback receives
    // [{id, title, duration}] or null on failure.
    function searchYouTube(query, callback) {
        const xhr = new XMLHttpRequest()
        xhr.open("GET", localApiBase + "/api/search?q=" + encodeURIComponent(query))
        deadline(xhr, 8000, function() { callback(null) })
        xhr.onreadystatechange = function() {
            if (xhr.readyState !== XMLHttpRequest.DONE) return
            let results = null
            try {
                if (xhr.status === 200) {
                    const data = JSON.parse(xhr.responseText)
                    results = data.results || []
                }
            } catch (e) { /* daemon down or bad payload */ }
            callback(results)
        }
        xhr.send()
    }

    // Load a URL in the player: the daemon routes to the built-in mpv
    // player ("player") by default, the EXISTING YouTube tab when
    // Firefox runs with --marionette ("tab"), or reports "new-tab" and
    // the caller falls back to xdg-open. Callback gets the method.
    function playUrl(url, title, artist, callback) {
        const xhr = new XMLHttpRequest()
        xhr.open("POST", localApiBase + "/api/play")
        xhr.setRequestHeader("Content-Type", "application/json")
        deadline(xhr, 8000, function() { if (callback) callback("new-tab") })
        xhr.onreadystatechange = function() {
            if (xhr.readyState !== XMLHttpRequest.DONE) return
            let method = "new-tab"
            try {
                if (xhr.status === 200) {
                    const data = JSON.parse(xhr.responseText)
                    if (data.method) method = data.method
                }
            } catch (e) { /* daemon down */ }
            if (callback) callback(method)
        }
        xhr.send(JSON.stringify({url: url, title: title || "", artist: artist || ""}))
    }

    // Media duration lookup via the daemon (yt-dlp metadata). Firefox
    // withholds mpris:length while playing, so the panels can't always
    // get a true length from MPRIS — one lookup per URL, callbacks
    // coalesced while in flight.
    // Completed duration results, bounded (FIFO eviction of completed
    // entries only).
    property var knownDurations: ({})   // url -> seconds (0 = failed)
    // In-flight request coalescing, tracked SEPARATELY so eviction can
    // never drop a pending marker; entries are deleted on completion.
    property var durationPending: ({})  // url -> [callbacks]
    readonly property int durationCacheLimit: 128

    function getDuration(url, callback) {
        if (!url || url.length === 0) { callback(0); return }
        if (knownDurations[url] !== undefined) {
            callback(knownDurations[url])
            return
        }
        const pending = durationPending[url]
        if (pending !== undefined) {
            pending.push(callback)   // coalesce with the in-flight request
            return
        }
        durationPending[url] = [callback]

        const xhr = new XMLHttpRequest()
        xhr.open("GET", localApiBase + "/api/duration?url=" + encodeURIComponent(url))
        // Deadline (Timer-driven): a stalled request must not leave
        // callbacks pending.
        deadline(xhr, 5000, function() { resolveDuration(url, 0) })
        xhr.onreadystatechange = function() {
            if (xhr.readyState !== XMLHttpRequest.DONE) return
            let dur = 0
            try {
                if (xhr.status === 200) {
                    const data = JSON.parse(xhr.responseText)
                    dur = data.duration || 0
                }
            } catch (e) { /* daemon down or bad payload */ }
            resolveDuration(url, dur)
        }
        xhr.send()
    }

    // Complete a lookup: remove the pending entry entirely (no
    // empty-callback residue), resolve its callbacks, cache the
    // result, and evict only as many COMPLETED entries as needed to
    // return to the limit. Idempotent — a late duplicate resolve finds
    // no pending entry and exits without touching anything.
    function resolveDuration(url, dur) {
        const cbs = durationPending[url]
        if (cbs === undefined) return
        delete durationPending[url]
        knownDurations[url] = dur
        const keys = Object.keys(knownDurations)
        let excess = keys.length - durationCacheLimit
        for (let i = 0; excess > 0 && i < keys.length; i++) {
            if (keys[i] !== url) {
                delete knownDurations[keys[i]]
                excess--
            }
        }
        for (let i = 0; i < cbs.length; i++) cbs[i](dur)
    }

    // Extract the media URL (xesam:url) from a Quickshell MPRIS player's
    // raw metadata map — the YouTube page URL from browsers, file:// for
    // local players. "" when the player doesn't expose one.
    function trackUrlOf(player) {
        try {
            if (player && player.metadata) {
                const url = player.metadata["xesam:url"]
                return url !== undefined && url !== null ? String(url) : ""
            }
        } catch (e) { /* players without metadata */ }
        return ""
    }

    function fetchFromLrclib(artist, title, album, cacheKey, onFailure) {
        const url = "https://lrclib.net/api/get" +
            "?artist_name=" + encodeURIComponent(artist || "") +
            "&track_name=" + encodeURIComponent(title || "") +
            "&album_name=" + encodeURIComponent(album || "")

        const xhr = new XMLHttpRequest()
        xhr.open("GET", url)
        // Deadline (real, Timer-driven — QML XHR has no timeout support)
        // + response cap: a stalled request must not leave the panel in
        // "loading" forever, and a huge reply is not lyrics.
        deadline(xhr, 15000, function() {
            loading = false
            notFound = true
            errorMessage = "LRCLIB timeout"
            fetchFailed(errorMessage)
        })
        xhr.onreadystatechange = function() {
            // Enforce the response cap WHILE reading, not after: abort
            // as soon as headers declare the size or partial body data
            // exceeds it, so XMLHttpRequest never buffers an unbounded
            // reply in the first place.
            if (xhr.readyState === 2) {
                const declared = parseInt(xhr.getResponseHeader("Content-Length") || "0", 10)
                if (declared > 262144) {
                    xhr.abort()
                    loading = false
                    notFound = true
                    errorMessage = "oversized response"
                    fetchFailed(errorMessage)
                    return
                }
            } else if (xhr.readyState === 3) {
                if (xhr.responseText && xhr.responseText.length > 262144) {
                    xhr.abort()
                    loading = false
                    notFound = true
                    errorMessage = "oversized response"
                    fetchFailed(errorMessage)
                    return
                }
            }
            if (xhr.readyState !== XMLHttpRequest.DONE) return
            loading = false
            if (xhr.responseText && xhr.responseText.length > 262144) {
                notFound = true
                errorMessage = "oversized response"
                fetchFailed(errorMessage)
                return
            }

            if (xhr.status === 200) {
                try {
                    const data = JSON.parse(xhr.responseText)
                    const result = {
                        lines: parseLrc(data.syncedLyrics || ""),
                        plain: data.plainLyrics || "",
                        synced: !!(data.syncedLyrics && data.syncedLyrics.length > 0),
                        instrumental: !!data.instrumental
                    }
                    cacheEvictInsert(cacheKey, result)
                    applyResult(result)
                    lyricsReady()
                    // Queue a background word-level bake so next play is karaoke.
                    // Known text (synced stripped of tags, or plain) aligns
                    // better than pure STT.
                    if (!result.instrumental) {
                        const officialText = result.synced
                            ? result.lines.map(function(l) { return l.text })
                                  .filter(function(t) { return t.trim().length > 0 })
                                  .join("\n")
                            : result.plain
                        queueLocalBake(cacheKey, officialText)
                    }
                } catch (e) {
                    errorMessage = "Parse error: " + e
                    fetchFailed(errorMessage)
                }
            } else if (onFailure) {
                onFailure(false)
            } else {
                // Last pass (nuclear) failed — nothing on LRCLIB. Queue a
                // pure-STT bake so next play still gets word-level lyrics.
                notFound = true
                errorMessage = "HTTP " + xhr.status
                queueLocalBake(cacheKey, "")
                fetchFailed(errorMessage)
            }
        }
        xhr.send()
    }

    function applyResult(result) {
        currentLines = result.lines
        plainText = result.plain
        synced = result.synced
        notFound = result.instrumental
        wordLevel = !!result.local
    }

    // Parse LRC format: [mm:ss.xx] text lines. Enhanced LRC (from lyrigen)
    // carries per-word <mm:ss.xx> inline tags — parsed into line.words as
    // [{word, time, end}] for real karaoke timing. Empty lines (timestamp
    // only) are instrumental-gap markers kept for the panel's countdown.
    function parseLrc(lrcText) {
        if (!lrcText || lrcText.length === 0) return []
        const lines = []
        const raw = lrcText.split("\n")
        for (let i = 0; i < raw.length; i++) {
            const m = raw[i].match(/^\[(\d{1,2}):(\d{2})(?:\.(\d{1,3}))?\]\s?(.*)$/)
            if (!m) continue
            const time = lrcSeconds(m[1], m[2], m[3])
            const rest = m[4] || ""

            const words = []
            let plain = ""
            if (rest.indexOf("<") >= 0) {
                // Enhanced: [mm:ss.xx]<mm:ss.xx>word <mm:ss.xx>word ...
                // A tag precedes ITS word: words between tags i and i+1
                // start at tag i's time and end at tag i+1's time.
                const tokenRe = /<(\d{1,2}):(\d{2})(?:\.(\d{1,3}))?>/g
                let prevTagTime = time
                let lastIndex = 0
                let wMatch
                while ((wMatch = tokenRe.exec(rest)) !== null) {
                    const between = rest.substring(lastIndex, wMatch.index)
                        .replace(/<[^>]*>/g, "").trim()
                    lastIndex = tokenRe.lastIndex
                    const tagTime = lrcSeconds(wMatch[1], wMatch[2], wMatch[3])
                    if (between.length > 0)
                        addWords(words, between, prevTagTime, tagTime)
                    prevTagTime = tagTime
                }
                const tail = rest.substring(lastIndex).replace(/<[^>]*>/g, "").trim()
                if (tail.length > 0)
                    addWords(words, tail, prevTagTime, prevTagTime + 0.2)
                plain = words.map(function(w) { return w.word }).join(" ")
            } else {
                plain = rest.trim()
            }
            lines.push({ time: time, text: plain, words: words })
        }
        return lines
    }

    function lrcSeconds(minStr, secStr, fracStr) {
        const min = parseInt(minStr, 10)
        const sec = parseInt(secStr, 10)
        const frac = fracStr ? parseFloat("0." + fracStr) : 0
        return min * 60 + sec + frac
    }

    // Split a word-tag gap into timed words; single word is the norm.
    function addWords(words, text, start, end) {
        const pieces = text.split(/\s+/)
        const span = Math.max(0.05, end - start)
        const chars = text.replace(/\s+/g, "").length || 1
        let cursor = start
        for (let i = 0; i < pieces.length; i++) {
            const dur = span * (pieces[i].length / chars)
            words.push({ word: pieces[i], time: cursor, end: cursor + dur })
            cursor += dur
        }
    }

    // Word timings for karaoke: real ones from enhanced LRC when the line
    // has them, else the proportional estimator.
    function wordTimingsForLine(line, nextLineTime) {
        if (line && line.words && line.words.length > 0) return line.words
        return estimateWordTimings(line, nextLineTime)
    }

    // Binary search: find the index of the line active at the given time
    // Estimate word-level timestamps within a line, proportional to word length.
    // Returns [{word: string, time: seconds, end: seconds}] for the line.
    function estimateWordTimings(line, nextLineTime) {
        if (!line || !line.text || line.text.trim().length === 0) return []
        const words = line.text.trim().split(/\s+/)
        if (words.length === 0) return []

        const duration = Math.max(0.5, nextLineTime - line.time)
        const totalChars = words.reduce((sum, w) => sum + w.length, 0)
        if (totalChars === 0) return []

        const result = []
        let cursor = line.time
        for (let i = 0; i < words.length; i++) {
            const wordDur = (words[i].length / totalChars) * duration
            result.push({
                word: words[i],
                time: cursor,
                end: cursor + wordDur
            })
            cursor += wordDur
        }
        return result
    }

    // Find the active word index within a line, given the current time.
    // Returns -1 if before the line, or words.length if past the last word.
    function activeWordIndex(wordTimings, seconds) {
        if (!wordTimings || wordTimings.length === 0) return -1
        if (seconds < wordTimings[0].time) return -1
        for (let i = 0; i < wordTimings.length; i++) {
            if (seconds >= wordTimings[i].time && seconds < wordTimings[i].end) return i
        }
        return wordTimings.length  // past all words
    }

    function activeLineIndex(lines, seconds) {
        if (!lines || lines.length === 0) return -1
        let lo = 0, hi = lines.length - 1
        while (lo <= hi) {
            const mid = (lo + hi) >> 1
            if (lines[mid].time <= seconds) {
                if (mid + 1 >= lines.length || lines[mid + 1].time > seconds)
                    return mid
                lo = mid + 1
            } else {
                hi = mid - 1
            }
        }
        return -1
    }

    // Format seconds as m:ss
    function formatTime(seconds) {
        if (!isFinite(seconds) || seconds < 0) return "0:00"
        const m = Math.floor(seconds / 60)
        const s = Math.floor(seconds % 60)
        return m + ":" + (s < 10 ? "0" : "") + s
    }
}
