import QtQuick

// LyricsService — fetches and parses lyrics from LRCLIB (free, keyless).
// Provides synced (timestamped) and plain lyrics with per-track caching.
// Used by LyricsPanel; lives in the cava plugin repo (self-contained).
QtObject {
    id: root

    // Cache: key "artist|title|album" -> parsed result
    property var cache: ({})
    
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

    signal lyricsReady()
    signal fetchFailed(string reason)

    function trackKey(artist, title, album) {
        return (artist || "") + "|" + (title || "") + "|" + (album || "")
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

    function fetch(artist, title, album) {
        const key = trackKey(artist, title, album)
        if (key === currentKey) return

        // Cache hit?
        if (cache[key] !== undefined) {
            applyResult(cache[key])
            currentKey = key
            lyricsReady()
            return
        }

        currentKey = key
        loading = true
        notFound = false
        errorMessage = ""
        currentLines = []
        plainText = ""
        synced = false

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
                fetchFailed("Not found")
            }
        }
    }

    function fetchFromLrclib(artist, title, album, cacheKey, onFailure) {
        const url = "https://lrclib.net/api/get" +
            "?artist_name=" + encodeURIComponent(artist || "") +
            "&track_name=" + encodeURIComponent(title || "") +
            "&album_name=" + encodeURIComponent(album || "")

        const xhr = new XMLHttpRequest()
        xhr.open("GET", url)
        xhr.onreadystatechange = function() {
            if (xhr.readyState !== XMLHttpRequest.DONE) return
            loading = false

            if (xhr.status === 200) {
                try {
                    const data = JSON.parse(xhr.responseText)
                    const result = {
                        lines: parseLrc(data.syncedLyrics || ""),
                        plain: data.plainLyrics || "",
                        synced: !!(data.syncedLyrics && data.syncedLyrics.length > 0),
                        instrumental: !!data.instrumental
                    }
                    cache[cacheKey] = result
                    applyResult(result)
                    lyricsReady()
                } catch (e) {
                    errorMessage = "Parse error: " + e
                    fetchFailed(errorMessage)
                }
            } else if (onFailure) {
                onFailure(false)
            } else {
                notFound = true
                errorMessage = "HTTP " + xhr.status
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
    }

    // Parse LRC format: [mm:ss.xx] text lines
    function parseLrc(lrcText) {
        if (!lrcText || lrcText.length === 0) return []
        const lines = []
        const raw = lrcText.split("\n")
        for (let i = 0; i < raw.length; i++) {
            const m = raw[i].match(/^\[(\d{1,2}):(\d{2})(?:\.(\d{1,3}))?\]\s?(.*)$/)
            if (!m) continue
            const min = parseInt(m[1], 10)
            const sec = parseInt(m[2], 10)
            const frac = m[3] ? parseFloat("0." + m[3]) : 0
            const time = min * 60 + sec + frac
            const text = m[4] || ""
            if (text.trim().length > 0) {
                lines.push({ time: time, text: text })
            }
        }
        return lines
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
