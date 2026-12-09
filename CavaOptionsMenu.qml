import QtQuick
import Quickshell
import Quickshell.Wayland
import Quickshell.Io
import qs.Commons as Commons

// Right-click options menu for bar meter widgets (cava flavor).
// Design language follows the shell's panels: section-header title,
// pill switches, mono typography, Style spacing, popups surface colors,
// and a Hyprland-matching gradient outline (live hyprctl values).
// Anchoring mirrors Ui.PopupCard: window-relative rect computed in
// onAnchoring so the menu floats one gap above a bottom bar (or below
// a top bar), clamped to screen.
// Dismissal: option click closes after applying; clicking anywhere off
// the menu closes it via a transparent full-screen click-catcher layer
// (focus-free by doctrine — HyprlandFocusGrab destabilized input);
// pointer-leave is a fallback.
// Items are data-driven:
//   { label, type: "bool"|"num"|"cycle", get: fn, set: fn(v),
//     min, max, step, values: [..], suffix }
PopupWindow {
    id: menu

    property var anchorWidget: null
    property var items: []
    property string title: "Options"
    property string barPosition: "bottom"   // hosting bar's position
    property int margin: 6                 // float gap between bar and menu

    // Hyprland outline (live)
    property real outlineWidth: 2
    property var outlineColors: ["#ee26a269", "#ee2ec27e"]
    property real outlineAngle: 45

    visible: false
    implicitWidth: Commons.Style.space(240)
    implicitHeight: menuColumn.implicitHeight + Commons.Style.spacing.popupPadding * 2
    color: "transparent"

    // ---- click-off dismissal: transparent full-screen catcher ----
    PanelWindow {
        id: clickCatcher
        visible: false
        anchors { top: true; bottom: true; left: true; right: true }
        color: "transparent"
        exclusionMode: ExclusionMode.Ignore
        WlrLayershell.namespace: "swango-meter-menu-catcher"
        WlrLayershell.layer: WlrLayer.Top
        WlrLayershell.keyboardFocus: WlrKeyboardFocus.None

        MouseArea {
            anchors.fill: parent
            onClicked: menu.closeMenu("catcher")
        }
    }

    property bool pointerEntered: false

    function openMenu() {
        leaveTimer.stop()
        clickCatcher.visible = true
        visible = true
    }

    function closeMenu(reason) {
        if (reason) console.log("METERMENU close:", reason)
        visible = false
        clickCatcher.visible = false
        leaveTimer.stop()
        pointerEntered = false
    }

    // Fallback dismissal: only after the pointer has ENTERED the popup and
    // then left. Never fires for a pointer that simply never came in.
    Timer {
        id: leaveTimer
        interval: 700
        repeat: false
        onTriggered: menu.closeMenu("leave")
    }

    // ---- anchoring (Ui.PopupCard pattern) ----
    readonly property var anchorWindow: anchorWidget ? anchorWidget.QsWindow.window : null

    anchor {
        id: popupAnchor
        window: menu.anchorWindow
        adjustment: PopupAdjustment.Slide
        edges: Edges.Top | Edges.Left
        gravity: Edges.Bottom | Edges.Right
        rect.width: 1
        rect.height: 1

        onAnchoring: {
            if (!menu.anchorWidget || !menu.anchorWindow) return

            const target = menu.anchorWidget
            const popupWidth = menu.implicitWidth
            const popupHeight = menu.implicitHeight
            let localX = target.width / 2 - popupWidth / 2
            let localY = target.height + menu.margin

            if (menu.barPosition === "bottom") {
                localY = -popupHeight - menu.margin
            } else if (menu.barPosition === "left") {
                localX = target.width + menu.margin
                localY = target.height / 2 - popupHeight / 2
            } else if (menu.barPosition === "right") {
                localX = -popupWidth - menu.margin
                localY = target.height / 2 - popupHeight / 2
            }

            const point = menu.anchorWindow.contentItem.mapFromItem(target, localX, localY)

            if (menu.barPosition === "top" || menu.barPosition === "bottom") {
                point.x = Math.max(menu.margin, Math.min(point.x, menu.anchorWindow.width - popupWidth - menu.margin))
            } else {
                point.y = Math.max(menu.margin, Math.min(point.y, menu.anchorWindow.height - popupHeight - menu.margin))
            }

            popupAnchor.rect.x = Math.round(point.x)
            popupAnchor.rect.y = Math.round(point.y)
        }
    }

    // ---- Hyprland outline values (live) ----
    property var outlineQuery: Process {
        command: ["bash", "-c",
            "echo BS $(hyprctl getoption general:border_size 2>/dev/null | head -1); " +
            "echo AB $(hyprctl getoption general:col.active_border 2>/dev/null | head -1)"]
        running: true
        stdout: SplitParser {
            onRead: function(data) {
                const line = String(data)
                const bs = line.match(/^BS int:\s*(\d+)/)
                if (bs) menu.outlineWidth = parseInt(bs[1], 10)
                const grad = line.match(/^AB gradient data:\s*([0-9a-fA-F]{8}(?:\s+[0-9a-fA-F]{8})*)\s+(\d+)deg/)
                if (grad) {
                    menu.outlineColors = grad[1].trim().split(/\s+/).map(c => "#" + c)
                    menu.outlineAngle = parseInt(grad[2], 10)
                } else {
                    const flat = line.match(/^AB rgb\(([0-9a-fA-F]{6})\)/)
                    if (flat) {
                        menu.outlineColors = ["#ff" + flat[1], "#ff" + flat[1]]
                        menu.outlineAngle = 0
                    }
                }
            }
        }
    }

    // ---- card ----
    Rectangle {
        anchors.fill: parent
        radius: Commons.Style.cornerRadius
        color: Commons.Color.popups.background
        border.width: 0

        CavaOutlineBorder {
            anchors.fill: parent
            z: 100
            borderWidth: menu.outlineWidth
            colors: menu.outlineColors
            gradientAngle: menu.outlineAngle
            radius: Commons.Style.cornerRadius
        }

        HoverHandler {
            id: menuHover
            acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
            onHoveredChanged: {
                if (hovered) {
                    menu.pointerEntered = true
                    leaveTimer.stop()
                } else if (menu.pointerEntered && menu.visible) {
                    leaveTimer.restart()
                }
            }
        }

        Column {
            id: menuColumn
            anchors.fill: parent
            anchors.margins: Commons.Style.spacing.popupPadding + menu.outlineWidth
            spacing: 2

            // Section-header style title (see Ui.PanelSectionHeader)
            Text {
                text: menu.title.toUpperCase()
                color: Qt.darker(Commons.Color.popups.text, 1.4)
                font.family: Commons.Style.font.family
                font.pixelSize: Commons.Style.font.caption
                font.bold: true
                font.letterSpacing: 1.2
                leftPadding: Commons.Style.space(8)
                bottomPadding: Commons.Style.space(6)
            }

            Repeater {
                model: menu.items

                delegate: Rectangle {
                    width: menuColumn.width
                    height: Commons.Style.space(36)
                    radius: Commons.Style.cornerRadius
                    color: rowHover.hovered
                        ? Qt.rgba(Commons.Color.popups.text.r, Commons.Color.popups.text.g, Commons.Color.popups.text.b, 0.08)
                        : "transparent"

                    HoverHandler {
                        id: rowHover
                        acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
                    }

                    Text {
                        anchors.left: parent.left
                        anchors.leftMargin: Commons.Style.space(12)
                        anchors.verticalCenter: parent.verticalCenter
                        text: modelData.label
                        color: Commons.Color.popups.text
                        font.family: Commons.Style.font.family
                        font.pixelSize: Commons.Style.font.body
                    }

                    // Pill switch (see Ui.Toggle: pill on round themes)
                    Rectangle {
                        visible: modelData.type === "bool"
                        anchors.right: parent.right
                        anchors.rightMargin: Commons.Style.space(12)
                        anchors.verticalCenter: parent.verticalCenter
                        width: Commons.Style.space(30)
                        height: Commons.Style.space(17)
                        radius: Commons.Style.cornerRadius > 0 ? height / 2 : Math.max(2, Commons.Style.cornerRadius)
                        color: modelData.get() ? Commons.Color.popups.text : Qt.darker(Commons.Color.muted, 1.2)
                        Behavior on color { ColorAnimation { duration: 100 } }

                        Rectangle {
                            width: parent.height - Commons.Style.space(4)
                            height: width
                            radius: parent.radius > 0 ? width / 2 : Math.max(2, Commons.Style.cornerRadius / 2)
                            anchors.verticalCenter: parent.verticalCenter
                            x: modelData.get()
                                ? parent.width - width - Commons.Style.space(2)
                                : Commons.Style.space(2)
                            color: Commons.Color.popups.background
                            Behavior on x { NumberAnimation { duration: 100; easing.type: Easing.OutCubic } }
                        }
                    }

                    Row {
                        visible: modelData.type === "num"
                        anchors.right: parent.right
                        anchors.rightMargin: Commons.Style.space(10)
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: Commons.Style.space(10)

                        Text {
                            text: "−"
                            color: Commons.Color.popups.text
                            font.family: Commons.Style.font.family
                            font.pixelSize: Commons.Style.font.subtitle
                            font.bold: true
                            topPadding: Commons.Style.space(2)
                            MouseArea {
                                anchors.fill: parent
                                cursorShape: Qt.PointingHandCursor
                                onClicked: {
                                    const cur = modelData.get() !== undefined ? modelData.get() : modelData.min
                                    modelData.set(Math.max(modelData.min, cur - modelData.step))
                                }
                            }
                        }
                        Text {
                            text: (modelData.get() !== undefined ? modelData.get() : "–") + (modelData.suffix || "")
                            color: Commons.Color.popups.text
                            font.family: Commons.Style.font.family
                            font.pixelSize: Commons.Style.font.body
                        }
                        Text {
                            text: "+"
                            color: Commons.Color.popups.text
                            font.family: Commons.Style.font.family
                            font.pixelSize: Commons.Style.font.subtitle
                            font.bold: true
                            topPadding: Commons.Style.space(2)
                            MouseArea {
                                anchors.fill: parent
                                cursorShape: Qt.PointingHandCursor
                                onClicked: {
                                    const cur = modelData.get() !== undefined ? modelData.get() : modelData.min
                                    modelData.set(Math.min(modelData.max, cur + modelData.step))
                                }
                            }
                        }
                    }

                    Text {
                        visible: modelData.type === "cycle"
                        anchors.right: parent.right
                        anchors.rightMargin: Commons.Style.space(12)
                        anchors.verticalCenter: parent.verticalCenter
                        text: modelData.get() + "  ▸"
                        color: Commons.Color.popups.text
                        font.family: Commons.Style.font.family
                        font.pixelSize: Commons.Style.font.body
                    }

                    MouseArea {
                        anchors.fill: parent
                        visible: modelData.type === "bool" || modelData.type === "cycle"
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            if (modelData.type === "bool") {
                                modelData.set(!modelData.get())
                            } else {
                                const vals = modelData.values
                                const i = vals.indexOf(modelData.get())
                                modelData.set(vals[(i + 1) % vals.length])
                            }
                            menu.closeMenu("action")
                        }
                    }
                }
            }
        }
    }
}
