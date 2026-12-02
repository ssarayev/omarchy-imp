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
  moduleName: "io.github.ssarayev.imp"
  fixedEdge: "end"

  // Must match the service: IMP_CACHE_DIR, else $XDG_CACHE_HOME/omarchy-imp, else ~/.cache/omarchy-imp.
  readonly property string cacheDir: Quickshell.env("IMP_CACHE_DIR")
    || (Quickshell.env("XDG_CACHE_HOME") || Quickshell.env("HOME") + "/.cache") + "/omarchy-imp"
  readonly property int maxLabelWidth: Number(setting("maxWidth", 640))

  // ---------------------------------------------------------------- state
  property string line: ""
  property double at: 0
  property string mode: ""
  property bool muted: false
  property double mutedUntil: 0
  property bool quiet: false
  property bool present: true
  property string status: "ok"
  property string rating: ""
  property var history: []
  property var more: null
  property bool moreAsked: false
  property bool loaded: false
  property bool popupOpen: false
  property bool copied: false
  property double nowMs: Date.now()

  readonly property bool isError: status.indexOf("error") === 0
  readonly property bool thinking: status === "thinking"
  // Visual priority: error > muted/quiet > thinking > away > present.
  readonly property string visualState: isError ? "error"
    : (muted || quiet) ? "muted"
    : thinking ? "thinking"
    : !present ? "away"
    : "present"
  readonly property string shownLine: (muted || quiet) ? "" : line
  readonly property string moreText: (more && line !== "" && more["for"] === line) ? String(more.text || "") : ""

  function close() { popupOpen = false }

  // Widget setting "screen": only show on screens whose name, model or manufacturer
  // contains this text (case-insensitive), e.g. "DP-1" or a monitor model.
  // "" (the default) = every screen. Matching the model survives port changes.
  readonly property string screenMatch: String(setting("screen", ""))
  // QsWindow.window isn't always notified when the widget lands in its bar window,
  // so poll briefly until it resolves (and keep re-checking slowly for moves).
  property var myScreen: null
  function resolveScreen() {
    var w = root.QsWindow.window
    var s = w ? w.screen : null
    if (s !== myScreen) myScreen = s
  }
  Timer {
    interval: root.myScreen ? 5000 : 250
    running: root.screenMatch !== ""
    repeat: true
    triggeredOnStart: true
    onTriggered: root.resolveScreen()
  }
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
  readonly property string fontFamily: root.bar ? root.bar.fontFamily : Style.font.family

  // ---------------------------------------------------------------- icon
  // Widget setting "iconScale": whole pixels per sprite cell, 1 (default) or 2.
  // Capped at the largest whole scale that fits the bar with a little padding,
  // so 2 (42x34) is only used when the bar is tall enough (a 26px bar always gets 1).
  readonly property int iconScaleRequested: Number(setting("iconScale", 1)) >= 2 ? 2 : 1
  readonly property int iconScaleMaxFit: Math.max(1, Math.floor((root.barSize - Style.space(4)) / spriteHeight))
  readonly property int iconScale: Math.min(iconScaleRequested, iconScaleMaxFit)
  readonly property int iconHeight: spriteHeight * iconScale
  // Widget setting "iconColor": "accent" (default) or "foreground" (the header text color).
  readonly property string iconColorMode: String(setting("iconColor", "accent")) === "foreground" ? "foreground" : "accent"

  // Sprites from assets/imp-sprite.json, embedded so the widget has no runtime file
  // dependency (tests/smoke.sh checks both copies stay identical to the JSON).
  // Digits: 0 transparent, 1 shade, 2 dark, 3 base, 4 light, 5 feature.
  // The bar icon embeds the "bar" (21x17) sprite, re-gridded from the source art and
  // drawn at whole pixels (never a fractional scale of the 25x20 logo).
  // sprite:begin
  readonly property var spriteRows: [
    "000022000000000220000",
    "000241000000000142000",
    "000331000000000033000",
    "000341000000000143000",
    "000344213333312433000",
    "000134334444443321000",
    "000012244444444310000",
    "000012334444444310021",
    "122013333444443321321",
    "012323333344433222210",
    "011123252334325131110",
    "001113355134355431100",
    "000113435233313321000",
    "000012332233331320000",
    "000001233111113200000",
    "000000112333332100000",
    "000000001111110000000"
  ]
  // sprite:end
  readonly property int spriteWidth: 21
  readonly property int spriteHeight: 17

  // The 25x20 "large" sprite remains the logo; the click menu shows it at 2x.
  // logo-sprite:begin
  readonly property var logoRows: [
    "0000012000000000002100000",
    "0000142000000000001410000",
    "0001441000000000000341000",
    "0001431000000000001342000",
    "0001442000111110003431000",
    "0001344312444443134331000",
    "0000133324444444423310000",
    "0000123234444444442100000",
    "0000012334444444443100011",
    "1210012333344444433201231",
    "1122113333334444333213210",
    "0112323323333443322321110",
    "0121223251233443152311200",
    "0012123315523441514312100",
    "0001113441533332534311000",
    "0000112333333333323200000",
    "0000011333113332123100000",
    "0000001223325552331000000",
    "0000000011233333210000000",
    "0000000000111110000000000"
  ]
  // logo-sprite:end
  readonly property int logoWidth: 25
  readonly property int logoHeight: 20

  // Each row as horizontal runs of one tone, so the sprite is a few dozen rectangles.
  function spriteRunsFor(rows) {
    var out = []
    for (var y = 0; y < rows.length; y++) {
      var r = rows[y], x = 0
      while (x < r.length) {
        var t = Number(r[x]), w = 1
        while (x + w < r.length && r[x + w] === r[x]) w++
        if (t > 0) out.push({ x: x, y: y, w: w, t: t })
        x += w
      }
    }
    return out
  }
  readonly property var spriteRuns: spriteRunsFor(spriteRows)
  readonly property var logoRuns: spriteRunsFor(logoRows)

  // Theme matching: every tone comes from the same sources the header uses,
  // so a theme swap recolors the imp live.
  function mix(a, b, t) {
    return Qt.rgba(a.r + (b.r - a.r) * t, a.g + (b.g - a.g) * t, a.b + (b.b - a.b) * t, 1)
  }
  function opaque(c) { return Qt.rgba(c.r, c.g, c.b, 1) }

  readonly property color headerText: {
    var c = root.bar ? root.bar.barForeground : Commons.Color.bar.text
    return c.a < 0.05 ? Commons.Color.bar.text : c
  }
  readonly property color headerBackground: {
    var c = root.bar ? root.bar.background : Commons.Color.bar.background
    return c.a < 0.05 ? opaque(Commons.Color.background) : opaque(c)
  }
  readonly property color urgentColor: {
    var c = root.bar ? root.bar.urgent : Commons.Color.bar.active
    return c.a < 0.05 ? Commons.Color.bar.active : c
  }
  readonly property color toneBase: isError ? urgentColor
    : (iconColorMode === "foreground" ? headerText : Commons.Color.accent)
  readonly property color toneLight: mix(toneBase, headerText, 0.40)
  readonly property color toneDark: mix(toneBase, headerBackground, 0.35)
  readonly property color toneShade: mix(toneBase, headerBackground, 0.60)
  readonly property color toneFeature: headerBackground
  // Indexed by sprite digit.
  readonly property var tones: ["transparent", toneShade, toneDark, toneBase, toneLight, toneFeature]

  // Opacity of the icon for the current state; "thinking" pulses.
  property real pulse: 1
  property real glow: 0
  property real labelFade: 1
  readonly property real iconOpacity: visualState === "muted" ? 0.35
    : visualState === "thinking" ? (Style.reduceMotion ? 0.7 : pulse)
    : visualState === "away" ? 0.45
    : 1

  // Pixel-art sprite at whole-pixel cells, drawn as runs of plain rectangles.
  component ImpSprite: Item {
    id: spr
    property int cell: 1
    property var runs: []
    property var tones: []
    property int cols: 25
    property int rowCount: 20
    width: cols * cell
    height: rowCount * cell

    Repeater {
      model: spr.runs
      Rectangle {
        required property var modelData
        x: modelData.x * spr.cell
        y: modelData.y * spr.cell
        width: modelData.w * spr.cell
        height: spr.cell
        color: spr.tones[modelData.t]
        antialiasing: false
      }
    }
  }

  // ---------------------------------------------------------------- data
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
    root.mutedUntil = Number(d.muted_until) || 0
    root.quiet = d.quiet === true
    root.present = d.present !== false
    root.status = clip(d.status, 60) || "ok"
    root.mode = clip(d.mode, 20)
    root.at = Number(d.at) || 0
    var h = Array.isArray(d.history) ? d.history.slice(-12) : []
    root.history = h.map(function(x) { return { line: clip(x && x.line, 120), at: Number(x && x.at) || 0 } })
    var m = d.more
    root.more = (m && typeof m === "object" && typeof m["for"] === "string")
      ? { "for": clip(m["for"], 120), text: clip(m.text, 900), at: Number(m.at) || 0 } : null
    if (newLine !== root.line) {
      fade.restart()
      root.line = newLine
      root.moreAsked = false
    }
    var newRating = d.rating === "like" ? "like" : ""
    if (newRating !== root.rating) root.rating = newRating
    root.loaded = true
  }

  onRatingChanged: if (rating === "like" && loaded && !Style.reduceMotion) likeGlow.restart()
  onPopupOpenChanged: if (popupOpen) { root.nowMs = Date.now(); if (root.bar) root.bar.hideTooltip(root) }

  function ago(sec) {
    if (!sec) return ""
    var m = Math.max(0, Math.round((root.nowMs / 1000 - sec) / 60))
    if (m < 1) return "just now"
    if (m < 60) return m + " min ago"
    return Math.round(m / 60) + " h ago"
  }

  function clock(sec) {
    var d = new Date(sec * 1000)
    return ("0" + d.getHours()).slice(-2) + ":" + ("0" + d.getMinutes()).slice(-2)
  }

  function stateText() {
    if (root.isError) return root.status
    if (root.muted) return root.mutedUntil > 0 ? "muted until " + clock(root.mutedUntil) : "muted"
    if (root.quiet) return "quiet hours"
    if (root.thinking) return "thinking"
    if (!root.present) return "away"
    return ""
  }

  function tooltipText() {
    var out = []
    if (root.muted) out.push(root.mutedUntil > 0 ? "Imp is muted until " + clock(root.mutedUntil) + "." : "Imp is muted.")
    else if (root.quiet) out.push("Quiet hours: the imp is resting.")
    var h = root.history
    for (var i = h.length - 1; i >= 0 && out.length < 4; i--)
      out.push(h[i].line + "  · " + ago(h[i].at))
    if (h.length === 0) out.push("Imp hasn't said anything yet.")
    if (root.status !== "ok") out.push("(" + root.status + ")")
    out.push("Click: menu · Middle-click: like · Shift-click: never again · Right-click: mute / unmute")
    return out.join("\n")
  }

  // ------------------------------------------------------------- actions
  function poke() { Quickshell.execDetached(["touch", root.cacheDir + "/poke"]) }
  function like() {
    Quickshell.execDetached(["touch", root.cacheDir + "/like"])
    root.rating = "like"
  }
  function dislike() {
    Quickshell.execDetached(["touch", root.cacheDir + "/dislike"])
    root.line = ""
  }
  function copyLine() {
    if (root.line === "") return
    Quickshell.execDetached(["wl-copy", "--", root.line])
    root.copied = true
    copiedTimer.restart()
  }
  // The muted file: empty = muted until unmuted; a unix timestamp = muted until then.
  // Values reach sh as positional arguments, never inside the script text.
  function mute(minutes) {
    var path = root.cacheDir + "/muted"
    if (minutes > 0) {
      var until = Math.floor(Date.now() / 1000) + Math.round(minutes * 60)
      Quickshell.execDetached(["sh", "-c", "printf %s \"$1\" > \"$2\"", "sh", String(until), path])
      root.mutedUntil = until
    } else {
      Quickshell.execDetached(["sh", "-c", ": > \"$1\"", "sh", path])
      root.mutedUntil = 0
    }
    root.muted = true
  }
  function unmute() {
    Quickshell.execDetached(["rm", "-f", root.cacheDir + "/muted"])
    root.muted = false
    root.mutedUntil = 0
  }
  function askMore() {
    if (root.line === "") return
    Quickshell.execDetached(["touch", root.cacheDir + "/more"])
    root.moreAsked = true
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

  Timer {
    id: copiedTimer
    interval: 1500
    onTriggered: root.copied = false
  }

  // ---------------------------------------------------------- animations
  // Thinking: a soft opacity pulse, 0.45 <-> 1.0; settles back to 1.0 when done.
  SequentialAnimation {
    id: pulseAnim
    running: root.visualState === "thinking" && root.visible && !Style.reduceMotion
    loops: Animation.Infinite
    NumberAnimation { target: root; property: "pulse"; to: 0.45; duration: Style.duration(1200); easing.type: Easing.InOutSine }
    NumberAnimation { target: root; property: "pulse"; to: 1.0; duration: Style.duration(1200); easing.type: Easing.InOutSine }
    onRunningChanged: {
      if (running) settlePulse.stop()
      else settlePulse.restart()
    }
  }
  NumberAnimation {
    id: settlePulse
    target: root; property: "pulse"; to: 1.0
    duration: Style.duration(250); easing.type: Easing.OutCubic
  }

  // Liked: one brief soft glow, then back to normal.
  SequentialAnimation {
    id: likeGlow
    NumberAnimation { target: root; property: "glow"; from: 0; to: 1; duration: Style.duration(320); easing.type: Easing.OutCubic }
    NumberAnimation { target: root; property: "glow"; to: 0; duration: Style.duration(580); easing.type: Easing.OutCubic }
  }

  NumberAnimation {
    id: fade
    target: root; property: "labelFade"; from: 0; to: 1
    duration: Style.duration(260); easing.type: Easing.OutCubic
  }

  // ---------------------------------------------------------------- view
  Rectangle {
    id: pill
    anchors.right: parent.right
    anchors.rightMargin: Style.spacing.controlPaddingX / 2
    width: row.implicitWidth + Style.space(16)
    // Whole-pixel y so the padding above the horns and below the chin can match.
    y: Math.round((root.height - height) / 2)
    // Tall enough for the icon plus a little padding, never taller than the bar.
    // Same parity as the icon height, so the leftover splits evenly top and bottom.
    readonly property int baseHeight: Math.max(0, Math.min(root.barSize,
                                 Math.max(root.barSize - Style.space(8), root.iconHeight + Style.space(4))))
    height: baseHeight - ((baseHeight - root.iconHeight) % 2 !== 0 && baseHeight > root.iconHeight ? 1 : 0)
    radius: height / 2
    color: root.pillColor
  }

  Row {
    id: row
    // Whole-pixel position keeps the sprite cells crisp.
    x: Math.round(pill.x + Style.space(8))
    // The row spans the pill exactly; the icon centers inside it below.
    y: pill.y
    height: pill.height
    spacing: Style.space(6)
    opacity: root.visualState === "away" ? 0.45 : 1

    Item {
      id: icon
      width: sprite.width
      height: sprite.height
      y: Math.floor((row.height - height) / 2)

      Rectangle {
        anchors.centerIn: parent
        width: parent.width + Style.space(6)
        height: parent.height + Style.space(4)
        radius: height / 2
        color: root.toneLight
        opacity: 0.45 * root.glow
        visible: root.glow > 0
      }

      ImpSprite {
        id: sprite
        cell: root.iconScale
        cols: root.spriteWidth
        rowCount: root.spriteHeight
        runs: root.spriteRuns
        tones: root.tones
        opacity: root.visualState === "away" ? 1 : root.iconOpacity
        scale: 1 + 0.12 * root.glow
      }
    }

    Text {
      id: label
      textFormat: Text.PlainText
      anchors.verticalCenter: parent.verticalCenter
      visible: root.shownLine !== ""
      width: Math.min(root.maxLabelWidth, implicitWidth)
      text: root.shownLine
      color: root.textColor
      font.family: root.fontFamily
      font.pixelSize: Style.font.body
      font.italic: true
      elide: Text.ElideRight
      opacity: root.labelFade
    }
  }

  MouseArea {
    anchors.fill: parent
    hoverEnabled: true
    acceptedButtons: Qt.LeftButton | Qt.MiddleButton | Qt.RightButton
    cursorShape: Qt.PointingHandCursor

    onClicked: function(mouse) {
      if (mouse.button === Qt.RightButton) {
        if (root.muted) root.unmute()
        else root.mute(0)
      } else if (mouse.button === Qt.MiddleButton) {
        root.like()
      } else if (mouse.modifiers & Qt.ShiftModifier) {
        root.dislike()
      } else {
        root.popupOpen = !root.popupOpen
      }
    }
    onEntered: {
      root.nowMs = Date.now()
      if (root.bar && !root.popupOpen) root.bar.showTooltip(root, root.tooltipText())
    }
    onExited: if (root.bar) root.bar.hideTooltip(root)
  }

  // ---------------------------------------------------------------- menu
  PopupCard {
    id: popup
    anchorItem: root
    bar: root.bar
    owner: root
    open: root.popupOpen
    contentWidth: popup.fittedContentWidth(Style.space(360))
    contentHeight: popup.fittedContentHeight(column.implicitHeight)

    Column {
      id: column
      anchors.fill: parent
      spacing: Style.space(10)

      Row {
        width: parent.width
        spacing: Style.space(10)

        ImpSprite {
          id: cardSprite
          cell: 2
          cols: root.logoWidth
          rowCount: root.logoHeight
          runs: root.logoRuns
          tones: root.tones
        }

        Column {
          width: parent.width - cardSprite.width - Style.space(10)
          spacing: Style.space(4)

          Text {
            textFormat: Text.PlainText
            width: parent.width
            text: root.line !== "" ? root.line : "Imp hasn't said anything yet."
            color: Commons.Color.popups.text
            font.family: root.fontFamily
            font.pixelSize: Style.font.body
            wrapMode: Text.Wrap
          }

          Text {
            textFormat: Text.PlainText
            width: parent.width
            text: [root.ago(root.at), root.stateText()].filter(function(s) { return s !== "" }).join("  ·  ")
            visible: text !== ""
            color: root.isError ? root.urgentColor : root.mix(Commons.Color.popups.text, Commons.Color.popups.background, 0.4)
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            wrapMode: Text.Wrap
          }
        }
      }

      Text {
        textFormat: Text.PlainText
        width: parent.width
        visible: text !== ""
        text: root.moreText !== "" ? root.moreText
          : root.thinking ? "Thinking…" : ""
        color: root.mix(Commons.Color.popups.text, Commons.Color.popups.background, 0.15)
        font.family: root.fontFamily
        font.pixelSize: Style.font.bodySmall
        wrapMode: Text.Wrap
      }

      Flow {
        width: parent.width
        spacing: Style.space(4)

        Button {
          text: "New line"
          foreground: Commons.Color.popups.text
          fontSize: Style.font.bodySmall
          onClicked: root.poke()
        }
        Button {
          text: root.copied ? "Copied" : "Copy"
          foreground: Commons.Color.popups.text
          fontSize: Style.font.bodySmall
          enabled: root.line !== ""
          opacity: enabled ? 1 : 0.4
          onClicked: root.copyLine()
        }
        Button {
          text: "Like"
          foreground: Commons.Color.popups.text
          fontSize: Style.font.bodySmall
          selected: root.rating === "like"
          enabled: root.line !== ""
          opacity: enabled ? 1 : 0.4
          onClicked: root.like()
        }
        Button {
          text: "Dislike"
          foreground: Commons.Color.popups.text
          fontSize: Style.font.bodySmall
          enabled: root.line !== ""
          opacity: enabled ? 1 : 0.4
          onClicked: root.dislike()
        }
        Button {
          text: root.muted ? "Unmute" : "Mute 1h"
          foreground: Commons.Color.popups.text
          fontSize: Style.font.bodySmall
          onClicked: root.muted ? root.unmute() : root.mute(60)
        }
        Button {
          text: "Tell me more"
          foreground: Commons.Color.popups.text
          fontSize: Style.font.bodySmall
          enabled: root.line !== "" && root.moreText === "" && !root.thinking
          opacity: enabled ? 1 : 0.4
          onClicked: root.askMore()
        }
      }
    }
  }
}
