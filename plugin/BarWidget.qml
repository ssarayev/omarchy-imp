import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// Imp: shows the latest line the imp service wrote to
// ~/.cache/omarchy-imp/state.json (or $IMP_CACHE_DIR/state.json). The model
// runs in a separate systemd user service (imp.service), never inside the shell.
BarWidget {
  id: root
  moduleName: "imp"
  fixedEdge: "end"

  // Must match the service: IMP_CACHE_DIR, else $XDG_CACHE_HOME/omarchy-imp, else ~/.cache/omarchy-imp.
  readonly property string cacheDir: Quickshell.env("IMP_CACHE_DIR")
    || (Quickshell.env("XDG_CACHE_HOME") || Quickshell.env("HOME") + "/.cache") + "/omarchy-imp"
  readonly property int maxLabelWidth: Number(setting("maxWidth", 640))
  readonly property color fg: bar ? bar.barForeground : Commons.Color.foreground

  property string line: ""
  property double at: 0
  property bool muted: false
  property string status: "ok"
  property string rating: ""
  property var history: []
  property double nowMs: Date.now()

  readonly property string shownLine: muted ? "" : line
  readonly property string glyph: rating === "like" ? "♥" : "◆"

  // Widget setting "screen": only show on screens whose name, model or manufacturer
  // contains this text (case-insensitive), e.g. "DP-1" or a monitor model.
  // "" (the default) = every screen. Matching the model survives port changes.
  readonly property string screenMatch: String(setting("screen", ""))
  readonly property var myScreen: root.QsWindow.window ? root.QsWindow.window.screen : null
  readonly property bool onWantedScreen: {
    if (screenMatch === "") return true
    if (!myScreen) return false
    var hay = (String(myScreen.name || "") + " " + String(myScreen.model || "") + " " + String(myScreen.manufacturer || "")).toLowerCase()
    return hay.indexOf(screenMatch.toLowerCase()) >= 0
  }

  // Readable over any wallpaper: text sits on a translucent theme-colored pill.
  readonly property color pillColor: Qt.rgba(Commons.Color.popups.background.r, Commons.Color.popups.background.g,
                                             Commons.Color.popups.background.b, Number(setting("pillOpacity", 0.78)))
  readonly property color textColor: Commons.Color.popups.text

  visible: !vertical && onWantedScreen
  implicitWidth: visible ? row.implicitWidth + Style.spacing.controlPaddingX * 2 + Style.space(8) : 0
  implicitHeight: barSize

  Behavior on implicitWidth {
    NumberAnimation { duration: Style.duration(180); easing.type: Easing.OutCubic }
  }

  function clip(s, n) {
    s = String(s || "")
    return s.length > n ? s.slice(0, n) : s
  }

  function parse(raw) {
    var d
    try { d = JSON.parse(raw) } catch (e) { return }
    if (!d || typeof d !== "object") return
    var newLine = clip(d.line, 120)
    root.muted = d.muted === true
    root.status = clip(d.status, 60)
    root.rating = d.rating === "like" ? "like" : ""
    root.at = Number(d.at) || 0
    var h = Array.isArray(d.history) ? d.history.slice(-12) : []
    root.history = h.map(function(x) { return { line: clip(x && x.line, 120), at: Number(x && x.at) || 0 } })
    if (newLine !== root.line) {
      fade.restart()
      root.line = newLine
    }
  }

  function ago(sec) {
    if (!sec) return ""
    var m = Math.max(0, Math.round((root.nowMs / 1000 - sec) / 60))
    if (m < 1) return "just now"
    if (m < 60) return m + " min ago"
    return Math.round(m / 60) + " h ago"
  }

  function tooltipText() {
    if (root.muted) return "Imp is muted. Right-click to unmute."
    var out = []
    var h = root.history
    for (var i = h.length - 1; i >= 0 && out.length < 4; i--)
      out.push(h[i].line + "  · " + ago(h[i].at))
    if (out.length === 0) out.push("Imp hasn't said anything yet.")
    if (root.status !== "ok") out.push("(" + root.status + ")")
    out.push("Click: new line · Middle-click: like · Shift-click: never again · Right-click: mute")
    return out.join("\n")
  }

  // Tells the imp service when you've stepped away (no input for idleSeconds,
  // default 5 min), so it can stay quiet, keep the day log honest, and greet
  // you back. Only instances on a wanted screen report.
  IdleMonitor {
    enabled: root.onWantedScreen
    timeout: Number(root.setting("idleSeconds", 300))
    respectInhibitors: true
    onIsIdleChanged: {
      if (isIdle) Quickshell.execDetached(["touch", root.cacheDir + "/idle"])
      else Quickshell.execDetached(["rm", "-f", root.cacheDir + "/idle"])
    }
  }

  FileView {
    id: stateFile
    path: root.cacheDir + "/state.json"
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: root.parse(text())
  }

  Timer {
    interval: 60000
    running: true
    repeat: true
    onTriggered: root.nowMs = Date.now()
  }

  Rectangle {
    id: pill
    anchors.verticalCenter: parent.verticalCenter
    anchors.right: parent.right
    anchors.rightMargin: Style.spacing.controlPaddingX / 2
    width: row.implicitWidth + Style.space(16)
    height: Math.max(0, root.barSize - Style.space(8))
    radius: height / 2
    color: root.pillColor
  }

  Row {
    id: row
    anchors.verticalCenter: parent.verticalCenter
    anchors.left: pill.left
    anchors.leftMargin: Style.space(8)
    spacing: Style.space(6)

    Text {
      textFormat: Text.PlainText
      anchors.verticalCenter: parent.verticalCenter
      text: root.glyph
      color: root.status === "ok" ? Commons.Color.accent : (root.bar ? root.bar.urgent : Commons.Color.urgent)
      font.family: root.bar ? root.bar.fontFamily : Style.font.family
      font.pixelSize: Style.font.body
      opacity: root.muted ? 0.4 : 1
    }

    Text {
      id: label
      textFormat: Text.PlainText
      anchors.verticalCenter: parent.verticalCenter
      visible: root.shownLine !== ""
      width: Math.min(root.maxLabelWidth, implicitWidth)
      text: root.shownLine
      color: root.textColor
      font.family: root.bar ? root.bar.fontFamily : Style.font.family
      font.pixelSize: Style.font.body
      font.italic: true
      elide: Text.ElideRight
      opacity: 1

      NumberAnimation on opacity {
        id: fade
        running: false
        from: 0
        to: 1
        duration: Style.duration(260)
        easing.type: Easing.OutCubic
      }
    }
  }

  MouseArea {
    anchors.fill: parent
    hoverEnabled: true
    acceptedButtons: Qt.LeftButton | Qt.MiddleButton | Qt.RightButton
    cursorShape: Qt.PointingHandCursor

    onClicked: function(mouse) {
      if (mouse.button === Qt.RightButton) {
        if (root.muted) Quickshell.execDetached(["rm", "-f", root.cacheDir + "/muted"])
        else Quickshell.execDetached(["touch", root.cacheDir + "/muted"])
        root.muted = !root.muted
      } else if (mouse.button === Qt.MiddleButton) {
        Quickshell.execDetached(["touch", root.cacheDir + "/like"])
        root.rating = "like"
      } else if (mouse.modifiers & Qt.ShiftModifier) {
        Quickshell.execDetached(["touch", root.cacheDir + "/dislike"])
        root.line = ""
      } else {
        Quickshell.execDetached(["touch", root.cacheDir + "/poke"])
      }
    }
    onEntered: {
      root.nowMs = Date.now()
      if (root.bar) root.bar.showTooltip(root, root.tooltipText())
    }
    onExited: if (root.bar) root.bar.hideTooltip(root)
  }
}
