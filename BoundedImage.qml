import QtQuick
import qs.Commons as Commons

// BoundedImage — artwork with the bounds Qt's Image can't enforce on
// its own. QML's XMLHttpRequest has no binary responses and no
// timeout, so the fetching happens in the lyrigen daemon: an
// allowlisted, size-capped, deadline-bound image proxy on localhost.
// This component validates the destination client-side, routes
// through the proxy, bounds the decoded size, and STOPS the request
// the moment the hosting panel closes (source clears).
//
// file:// artwork (local players) passes through directly — no network.
// Without the daemon running, remote artwork shows nothing (the
// callers' placeholders): bounded beats broken.
Item {
    id: root

    // remote https artwork URL (or a file:// URL)
    property string source: ""
    // bind to the hosting panel's visibility: false stops in-flight
    // requests and prevents new ones
    property bool active: true
    property alias fillMode: img.fillMode
    property alias sourceSize: img.sourceSize

    // mirror of the daemon's allowlist — destinations artwork may come
    // from. https only; anything else (http, unknown hosts, hostile
    // player metadata) is refused before any request is made.
    readonly property var allowedHosts: [
        "ytimg.com", "ggpht.com", "googleusercontent.com", "mozusercontent.com"
    ]

    function hostAllowed(u) {
        if (u.startsWith("file://")) return true
        if (!u.startsWith("https://")) return false
        const host = u.substring(8).split("/")[0].toLowerCase()
        for (let i = 0; i < allowedHosts.length; i++) {
            const h = allowedHosts[i]
            if (host === h || host.endsWith("." + h)) return true
        }
        return false
    }

    // the daemon's art proxy (localhost — the only host we fetch from)
    readonly property string apiBase: "http://127.0.0.1:8741"

    Image {
        id: img
        anchors.fill: parent
        asynchronous: true
        fillMode: Image.PreserveAspectCrop
        // bounds the DECODED image memory regardless of source size
        sourceSize.width: 256
        sourceSize.height: 256
        cache: false
        source: {
            if (!root.active || root.source === "") return ""
            if (root.source.startsWith("file://")) return root.source
            if (!root.hostAllowed(root.source)) return ""
            return root.apiBase + "/api/image?url="
                + encodeURIComponent(root.source)
        }
    }
}
