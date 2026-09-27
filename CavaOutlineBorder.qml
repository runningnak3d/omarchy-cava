import QtQuick

// Hyprland-matching window outline: a gradient ring rendered on Canvas.
// Live values come from hyprctl (general:border_size, col.active_border)
// so the menu outline matches compositor window borders exactly — same
// colors, gradient angle, and thickness.
Item {
    id: root

    property real borderWidth: 2
    property var colors: ["#ee26a269", "#ee2ec27e"]   // #AARRGGBB
    property real gradientAngle: 45                    // degrees, Hyprland convention
    property real radius: 10

    onWidthChanged: canvas.requestPaint()
    onHeightChanged: canvas.requestPaint()
    onBorderWidthChanged: canvas.requestPaint()
    onColorsChanged: canvas.requestPaint()
    onGradientAngleChanged: canvas.requestPaint()
    onRadiusChanged: canvas.requestPaint()
    Component.onCompleted: canvas.requestPaint()

    Canvas {
        id: canvas
        anchors.fill: parent
        antialiasing: true

        onPaint: {
            const ctx = getContext("2d")
            ctx.reset()
            ctx.clearRect(0, 0, width, height)

            const w = root.borderWidth
            if (w <= 0 || width < w * 2 || height < w * 2) return

            // Linear gradient across the rect at Hyprland's angle
            const a = (root.gradientAngle * Math.PI) / 180
            const dx = (Math.cos(a) * width) / 2
            const dy = (Math.sin(a) * height) / 2
            const cx = width / 2, cy = height / 2
            const grad = ctx.createLinearGradient(cx - dx, cy - dy, cx + dx, cy + dy)
            const cols = root.colors.length >= 2 ? root.colors : [root.colors[0] || "#ffffffff", root.colors[0] || "#ffffffff"]
            for (let i = 0; i < cols.length; i++)
                grad.addColorStop(i / (cols.length - 1), cols[i])
            ctx.fillStyle = grad

            const outerR = Math.max(0, root.radius)
            const innerR = Math.max(0, root.radius - w)

            // Outer rounded rect clockwise, inner rounded rect
            // counterclockwise: opposite winding + nonzero fill rule
            // punches the interior (the shell's BorderOverlay technique —
            // QML Canvas evenodd proved unreliable here).
            ctx.beginPath()
            rr(ctx, 0, 0, width, height, outerR, false)
            rr(ctx, w, w, width - 2 * w, height - 2 * w, innerR, true)
            ctx.fill()
        }

        function rr(c, x, y, w, h, r, reverse) {
            r = Math.min(r, w / 2, h / 2)
            if (reverse) {
                // counterclockwise
                c.moveTo(x + r, y)
                c.lineTo(x, y + r)
                c.arcTo(x, y, x + r, y, r)
                c.lineTo(x, y + h - r)
                c.arcTo(x, y + h, x + r, y + h, r)
                c.lineTo(x + w - r, y + h)
                c.arcTo(x + w, y + h, x + w, y + h - r, r)
                c.lineTo(x + w, y + r)
                c.arcTo(x + w, y, x + w - r, y, r)
            } else {
                // clockwise
                c.moveTo(x + r, y)
                c.lineTo(x + w - r, y)
                c.arcTo(x + w, y, x + w, y + r, r)
                c.lineTo(x + w, y + h - r)
                c.arcTo(x + w, y + h, x + w - r, y + h, r)
                c.lineTo(x + r, y + h)
                c.arcTo(x, y + h, x, y + h - r, r)
                c.lineTo(x, y + r)
                c.arcTo(x, y, x + r, y, r)
            }
            c.closePath()
        }
    }
}
