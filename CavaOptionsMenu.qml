import QtQuick
import Quickshell
import Quickshell.Hyprland
import qs.Commons

// Right-click options menu for bar meter widgets (cava flavor).
// Pattern follows the shell's Ui.PopupCard: focus-grab dismissal across
// popup + anchor windows, popups surface colors from Color.popups.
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
    width: 250
    height: menuColumn.implicitHeight + 20
    color: "transparent"

    function openMenu() {
        if (anchorWidget) {
            const g = anchorWidget.mapToScene(0, 0)
            anchorPoint.rect.x = g.x
            anchorPoint.rect.y = g.y
        }
        visible = true
    }

    function closeMenu() { visible = false }

    HyprlandFocusGrab {
        active: menu.visible
        windows: menu.anchorWindow ? [menu, menu.anchorWindow] : [menu]
        onCleared: menu.closeMenu()
    }

    anchor {
        id: anchorPoint
        window: anchorWidget ? anchorWidget.QsWindow.window : null
        adjustment: PopupAdjustment.Slide
        edges: Edges.Top | Edges.Left
        gravity: Edges.Bottom | Edges.Left
        rect.width: 1
        rect.height: 1
    }

    Rectangle {
        anchors.fill: parent
        radius: 10
        color: Color.popups.background
        border.color: Color.popups.border
        border.width: 1

        Column {
            id: menuColumn
            anchors.fill: parent
            anchors.margins: 10
            spacing: 2

            Text {
                text: menu.title
                color: Color.popups.text
                font.pixelSize: 13
                font.bold: true
                leftPadding: 8
                bottomPadding: 4
            }

            Repeater {
                model: menu.items

                delegate: Rectangle {
                    width: menuColumn.width
                    height: 32
                    radius: 8
                    color: rowHover.hovered
                        ? Qt.rgba(Color.accent.r, Color.accent.g, Color.accent.b, 0.12)
                        : "transparent"

                    HoverHandler { id: rowHover }

                    Text {
                        anchors.left: parent.left
                        anchors.leftMargin: 12
                        anchors.verticalCenter: parent.verticalCenter
                        text: modelData.label
                        color: Color.popups.text
                        font.pixelSize: 13
                    }

                    Text {
                        visible: modelData.type === "bool"
                        anchors.right: parent.right
                        anchors.rightMargin: 14
                        anchors.verticalCenter: parent.verticalCenter
                        text: modelData.get() ? "✓" : "✗"
                        color: modelData.get() ? Color.accent : Color.muted
                        font.pixelSize: 14
                        font.bold: true
                    }

                    Row {
                        visible: modelData.type === "num"
                        anchors.right: parent.right
                        anchors.rightMargin: 10
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: 10

                        Text {
                            text: "−"
                            color: Color.accent
                            font.pixelSize: 16
                            font.bold: true
                            MouseArea {
                                anchors.fill: parent
                                cursorShape: Qt.PointingHandCursor
                                onClicked: {
                                    var v = Math.max(modelData.min, (modelData.get() !== undefined ? modelData.get() : modelData.min) - modelData.step)
                                    modelData.set(v)
                                }
                            }
                        }
                        Text {
                            text: (modelData.get() !== undefined ? modelData.get() : "–") + (modelData.suffix || "")
                            color: Color.popups.text
                            font.pixelSize: 13
                        }
                        Text {
                            text: "+"
                            color: Color.accent
                            font.pixelSize: 16
                            font.bold: true
                            MouseArea {
                                anchors.fill: parent
                                cursorShape: Qt.PointingHandCursor
                                onClicked: {
                                    var v = Math.min(modelData.max, (modelData.get() !== undefined ? modelData.get() : modelData.min) + modelData.step)
                                    modelData.set(v)
                                }
                            }
                        }
                    }

                    Text {
                        visible: modelData.type === "cycle"
                        anchors.right: parent.right
                        anchors.rightMargin: 14
                        anchors.verticalCenter: parent.verticalCenter
                        text: modelData.get() + "  ▸"
                        color: Color.popups.text
                        font.pixelSize: 13
                    }

                    MouseArea {
                        anchors.fill: parent
                        visible: modelData.type === "bool" || modelData.type === "cycle"
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            if (modelData.type === "bool") {
                                modelData.set(!modelData.get())
                            } else {
                                var vals = modelData.values
                                var i = vals.indexOf(modelData.get())
                                modelData.set(vals[(i + 1) % vals.length])
                            }
                            menu.closeMenu()
                        }
                    }
                }
            }
        }
    }
}
