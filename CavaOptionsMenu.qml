import QtQuick
import Quickshell
import qs.Commons

// Right-click options menu for bar meter widgets (cava flavor).
// Design language follows the shell's panels: section-header title,
// pill switches on rounded themes, mono typography, Style spacing,
// popups surface colors. Dismissal is focus-free: an option click
// closes after applying; leaving the popup closes it after a short
// delay. (Focus-grab approaches destabilized Hyprland input routing.)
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
    implicitWidth: Style.space(240)
    implicitHeight: menuColumn.implicitHeight + Style.spacing.popupPadding * 2
    color: "transparent"

    property bool pointerEntered: false

    function openMenu() {
        leaveTimer.stop()
        visible = true
    }

    function closeMenu(reason) {
        if (reason) console.log("METERMENU close:", reason)
        visible = false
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

            // Section-header style title (see Ui.PanelSectionHeader)
            Text {
                text: menu.title.toUpperCase()
                color: Qt.darker(Color.popups.text, 1.4)
                font.family: Style.font.family
                font.pixelSize: Style.font.caption
                font.bold: true
                font.letterSpacing: 1.2
                leftPadding: Style.space(8)
                bottomPadding: Style.space(6)
            }

            Repeater {
                model: menu.items

                delegate: Rectangle {
                    width: menuColumn.width
                    height: Style.space(36)
                    radius: Style.cornerRadius
                    color: rowHover.hovered
                        ? Qt.rgba(Color.accent.r, Color.accent.g, Color.accent.b, 0.10)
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
                        font.family: Style.font.family
                        font.pixelSize: Style.font.body
                    }

                    // Pill switch (see Ui.Toggle: pill on round themes)
                    Rectangle {
                        visible: modelData.type === "bool"
                        anchors.right: parent.right
                        anchors.rightMargin: Style.space(12)
                        anchors.verticalCenter: parent.verticalCenter
                        width: Style.space(30)
                        height: Style.space(17)
                        radius: Style.cornerRadius > 0 ? height / 2 : Math.max(2, Style.cornerRadius)
                        color: modelData.get() ? Color.accent : Qt.darker(Color.muted, 1.2)
                        Behavior on color { ColorAnimation { duration: 100 } }

                        Rectangle {
                            id: knob
                            width: parent.height - Style.space(4)
                            height: width
                            radius: parent.radius > 0 ? width / 2 : Math.max(2, Style.cornerRadius / 2)
                            anchors.verticalCenter: parent.verticalCenter
                            x: modelData.get()
                                ? parent.width - width - Style.space(2)
                                : Style.space(2)
                            color: Color.popups.background
                            Behavior on x { NumberAnimation { duration: 100; easing.type: Easing.OutCubic } }
                        }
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
                            font.family: Style.font.family
                            font.pixelSize: Style.font.subtitle
                            font.bold: true
                            topPadding: Style.space(2)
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
                            font.family: Style.font.family
                            font.pixelSize: Style.font.body
                        }
                        Text {
                            text: "+"
                            color: Color.accent
                            font.family: Style.font.family
                            font.pixelSize: Style.font.subtitle
                            font.bold: true
                            topPadding: Style.space(2)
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
                        anchors.rightMargin: Style.space(12)
                        anchors.verticalCenter: parent.verticalCenter
                        text: modelData.get() + "  ▸"
                        color: Color.popups.text
                        font.family: Style.font.family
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
