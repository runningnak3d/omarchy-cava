import QtQuick
import Quickshell
import Quickshell.Hyprland
import qs.Commons

// Right-click options menu for bar meter widgets (cava flavor).
// Visual language follows the shell's Ui.PopupCard / tray popups:
// popups surface colors, Style.cornerRadius, Style typography and spacing.
// Dismissal: focus grab armed after the popup maps (arming immediately
// races surface mapping and blocks input), plus hover-leave fallback.
// Items are data-driven:
//   { label, type: "bool"|"num"|"cycle", get: fn, set: fn(v),
//     min, max, step, values: [..], suffix }
// bool and cycle actions apply live, persist via the widget, and close
// the menu; steppers keep it open for repeated clicks.
PopupWindow {
    id: menu

    property var anchorWidget: null
    property var items: []
    property string title: "Options"

    readonly property var anchorWindow: anchorWidget ? anchorWidget.QsWindow.window : null

    visible: false
    implicitWidth: Style.space(230)
    implicitHeight: menuColumn.implicitHeight + Style.spacing.popupPadding * 2
    color: "transparent"

    function openMenu() {
        leaveTimer.stop()
        visible = true
        armTimer.restart()
    }

    property bool pointerEntered: false

    function closeMenu(reason) {
        if (reason) console.log("METERMENU close:", reason)
        visible = false
        armTimer.stop()
        leaveTimer.stop()
        pointerEntered = false
    }

    // Arm the grab only after the popup surface has mapped; arming in the
    // same frame as visible=true races mapping and the grab ends up routing
    // input away from the popup itself (clicks silently dead).
    Timer {
        id: armTimer
        interval: 120
        repeat: false
        running: false
        triggeredOnStart: false
    }

    HyprlandFocusGrab {
        active: menu.visible && armTimer.triggered
        windows: menu.anchorWindow ? [menu, menu.anchorWindow] : [menu]
        onCleared: menu.closeMenu("grab")
    }

    // Fallback dismissal: only after the pointer has ENTERED the popup and
    // then left. Never fires for a pointer that simply never came in.
    Timer {
        id: leaveTimer
        interval: 700
        repeat: false
        onTriggered: menu.closeMenu("leave")
    }

    anchor {
        item: anchorWidget
        edges: Edges.Top | Edges.Left
        gravity: Edges.Bottom | Edges.Left
    }

    Rectangle {
        anchors.fill: parent
        radius: Style.cornerRadius
        color: Color.popups.background
        border.color: Color.popups.border
        border.width: Math.max(1, Style.space(2))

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
            anchors.margins: Style.spacing.popupPadding
            spacing: 2

            Text {
                text: menu.title
                color: Color.popups.text
                font.pixelSize: Style.font.body
                font.bold: true
                leftPadding: Style.space(8)
                bottomPadding: Style.space(6)
            }

            Repeater {
                model: menu.items

                delegate: Rectangle {
                    width: menuColumn.width
                    height: Style.space(30)
                    radius: Math.max(4, Style.cornerRadius - 3)
                    color: rowHover.hovered
                        ? Qt.rgba(Color.accent.r, Color.accent.g, Color.accent.b, 0.12)
                        : "transparent"

                    HoverHandler {
                        id: rowHover
                        acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
                    }

                    Text {
                        anchors.left: parent.left
                        anchors.leftMargin: Style.space(12)
                        anchors.verticalCenter: parent.verticalCenter
                        text: modelData.label
                        color: Color.popups.text
                        font.pixelSize: Style.font.body
                    }

                    Text {
                        visible: modelData.type === "bool"
                        anchors.right: parent.right
                        anchors.rightMargin: Style.space(14)
                        anchors.verticalCenter: parent.verticalCenter
                        text: modelData.get() ? "✓" : "✗"
                        color: modelData.get() ? Color.accent : Color.muted
                        font.pixelSize: Style.font.subtitle
                        font.bold: true
                    }

                    Row {
                        visible: modelData.type === "num"
                        anchors.right: parent.right
                        anchors.rightMargin: Style.space(10)
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: Style.space(10)

                        Text {
                            text: "−"
                            color: Color.accent
                            font.pixelSize: Style.font.subtitle
                            font.bold: true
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
                            color: Color.popups.text
                            font.pixelSize: Style.font.body
                        }
                        Text {
                            text: "+"
                            color: Color.accent
                            font.pixelSize: Style.font.subtitle
                            font.bold: true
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
                        anchors.rightMargin: Style.space(14)
                        anchors.verticalCenter: parent.verticalCenter
                        text: modelData.get() + "  ▸"
                        color: Color.popups.text
                        font.pixelSize: Style.font.body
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
