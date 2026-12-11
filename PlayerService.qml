import QtQuick

// PlayerService — minimal HTTP client for the lyrigen daemon's player
// API. Generic request() + verb helpers; callbacks get (status, data).
// Kept dumb: views own their state and call these directly.
QtObject {
    id: root

    property string apiBase: "http://127.0.0.1:8741"

    function request(method, path, body, callback) {
        const xhr = new XMLHttpRequest()
        xhr.open(method, apiBase + path)
        if (body !== undefined && body !== null)
            xhr.setRequestHeader("Content-Type", "application/json")
        xhr.onreadystatechange = function() {
            if (xhr.readyState !== XMLHttpRequest.DONE) return
            let data = null
            try {
                if (xhr.responseText && xhr.responseText.length > 0)
                    data = JSON.parse(xhr.responseText)
            } catch (e) { /* non-JSON */ }
            if (callback) callback(xhr.status, data)
        }
        xhr.send(body !== undefined && body !== null
                 ? JSON.stringify(body) : undefined)
    }

    function get(path, cb) { request("GET", path, null, cb) }
    function post(path, body, cb) { request("POST", path, body, cb) }
    function patch(path, body, cb) { request("PATCH", path, body, cb) }
    function del(path, cb) { request("DELETE", path, null, cb) }
}
