import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// Download sorter: watches the downloads folder with inotifywait and, after a
// short quiet period, runs sort.sh to move finished files into category
// folders. When it is off, no watcher runs and nothing is touched.
//
// Left click opens the settings panel, right click turns sorting on or off.
// Three failed runs in a row, or a watcher that dies, turn it off by itself.
//
// Besides the four built-in categories the user can add their own (a name,
// extensions and a folder). Custom categories are checked first, so "Books:
// epub, fb2" takes those files away from the built-in Documents.
BarWidget {
  id: root
  moduleName: "sus.downsort"
  // One icon slot. On a vertical bar (left/right edge, Omarchy 4.5+) the
  // widget spans the bar's width and takes an icon's height; on a horizontal
  // bar it is the other way round. A fixed-size icon never grows, so
  // root.fixedEdge needs no handling.
  implicitWidth: root.vertical ? root.barSize : button.implicitWidth
  implicitHeight: root.vertical ? button.implicitHeight : root.barSize

  readonly property string home: Quickshell.env("HOME") || ""
  readonly property string stateDir: (Quickshell.env("XDG_STATE_HOME") || home + "/.local/state") + "/sus.downsort"
  readonly property string logPath: stateDir + "/moves.log"
  readonly property string scriptPath: decodeURIComponent(String(Qt.resolvedUrl("sort.sh")).replace(/^file:\/\//, ""))

  // ---- Settings (shell.json)
  property bool enabled_: setting("enabled", false) === true
  readonly property string sourceDir: setting("watchDir", "~/Downloads")
  readonly property var categories: [
    { key: "videos", label: "category.videos", fallback: "~/Videos",
      exts: ["mp4", "mkv", "webm", "avi", "mov", "m4v", "wmv", "flv", "ts", "mpg", "mpeg", "3gp", "ogv"] },
    { key: "photos", label: "category.photos", fallback: "~/Pictures",
      exts: ["jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "bmp", "tif", "tiff", "svg", "avif", "raw", "cr2", "cr3", "nef", "arw", "dng", "jxl"] },
    { key: "documents", label: "category.documents", fallback: "~/Documents",
      exts: ["pdf", "doc", "docx", "odt", "rtf", "txt", "md", "xls", "xlsx", "ods", "csv", "ppt", "pptx", "odp", "epub", "djvu", "fb2", "mobi"] },
    { key: "archives", label: "category.archives", fallback: "~/Archives",
      exts: ["zip", "rar", "7z", "tar", "gz", "tgz", "bz2", "tbz2", "xz", "txz", "zst", "lz", "lzma", "cab"] }
  ]

  // Custom categories, as stored: [{ name, exts: [...], path, on }]. Read
  // through sanitizeCustom, since shell.json is hand-editable.
  readonly property int maxCustom: 20
  readonly property var customCategories: sanitizeCustom(setting("custom", []))

  // ---- Runtime state
  property bool popupOpen: false
  // Kept in shell.json so it survives a shell restart; turning sorting back
  // on, from anywhere, clears it.
  property bool errorState: setting("lastError", false) === true && !enabled_
  property int sessionMoved: 0
  property int failStreak: 0
  property bool rerunWanted: false
  property string addMessage: ""
  property bool addMessageIsError: false
  property int confirmRemoveIndex: -1

  // open/close/opened let `omarchy-shell shell summon sus.downsort` (and a
  // keybinding built on it) open the panel.
  readonly property bool opened: popupOpen
  function open() { popupOpen = true }
  function close() { popupOpen = false; confirmRemoveIndex = -1 }

  function expand(path) {
    var p = String(path || "").trim()
    if (p === "~") return home
    if (p.indexOf("~/") === 0) return home + p.slice(1)
    return p
  }

  function categoryPath(key, fallback) { return setting(key, fallback) }
  function categoryOn(key) { return setting(key + "On", true) === true }

  function saveSettings(changes) {
    var entry = { id: root.moduleName }
    for (var k in root.settings) if (k !== "id") entry[k] = root.settings[k]
    for (var c in changes) entry[c] = changes[c]
    root.settings = entry
    if (root.bar && root.bar.shell && typeof root.bar.shell.updateEntryInline === "function")
      root.bar.shell.updateEntryInline(root.moduleName, entry)
  }

  function setEnabled(on) {
    if (on) failStreak = 0
    saveSettings(on ? { enabled: true, lastError: false } : { enabled: false })
  }

  // ---- Custom categories

  // No control characters, trimmed, at most 40 characters.
  function cleanName(text) {
    return String(text || "").replace(/[\u0000-\u001f\u007f]/g, "").trim().slice(0, 40)
  }

  // "*.EPUB, .fb2; mobi" -> ["epub", "fb2", "mobi"]. Letters, digits and
  // . _ + - only, at most 16 characters each and 40 in all.
  function parseExts(text) {
    var parts = String(text || "").toLowerCase().split(/[\s,;]+/)
    var out = []
    for (var i = 0; i < parts.length && out.length < 40; i++) {
      var e = parts[i].replace(/^\*?\.+/, "")
      if (!/^[a-z0-9][a-z0-9._+-]{0,15}$/.test(e) || /\.$/.test(e)) continue
      if (out.indexOf(e) === -1) out.push(e)
    }
    return out
  }

  function defaultPathFor(name) {
    var safe = String(name || "").replace(/[\/\\]/g, "-").replace(/^\.+/, "").trim()
    return "~/" + (safe || "Sorted")
  }

  function sanitizeCustom(raw) {
    if (!Array.isArray(raw)) return []
    var out = []
    var seen = {}
    for (var i = 0; i < raw.length && out.length < maxCustom; i++) {
      var c = raw[i]
      if (!c || typeof c !== "object") continue
      var name = cleanName(c.name)
      var exts = parseExts(Array.isArray(c.exts) ? c.exts.join(",") : c.exts)
      if (name === "" || exts.length === 0 || seen[name.toLowerCase()]) continue
      seen[name.toLowerCase()] = true
      var path = typeof c.path === "string" && c.path.trim() !== "" ? c.path.trim().slice(0, 512) : defaultPathFor(name)
      out.push({ name: name, exts: exts, path: path, on: c.on !== false })
    }
    return out
  }

  function customCopy() {
    return customCategories.map(function(c) {
      return { name: c.name, exts: c.exts.slice(), path: c.path, on: c.on }
    })
  }

  // Returns "" on success, or an error message for the form.
  function addCustom(nameText, extsText, pathText) {
    var name = cleanName(nameText)
    if (name === "") return strings.t("error.name")
    var exts = parseExts(extsText)
    if (exts.length === 0) return strings.t("error.exts")
    if (customCategories.length >= maxCustom) return strings.t("error.limit").arg(Commons.I18n.formatNumber(maxCustom))
    for (var i = 0; i < customCategories.length; i++)
      if (customCategories[i].name.toLowerCase() === name.toLowerCase()) return strings.t("error.duplicate")
    var path = String(pathText || "").trim().slice(0, 512)
    var list = customCopy()
    list.push({ name: name, exts: exts, path: path !== "" ? path : defaultPathFor(name), on: true })
    saveSettings({ custom: list })
    return ""
  }

  function updateCustom(index, changes) {
    var list = customCopy()
    if (index < 0 || index >= list.length) return
    if (changes.on !== undefined) list[index].on = changes.on === true
    if (changes.exts !== undefined) {
      var exts = parseExts(changes.exts)
      if (exts.length === 0) return
      list[index].exts = exts
    }
    if (changes.path !== undefined) {
      var path = String(changes.path).trim().slice(0, 512)
      if (path === "") return
      list[index].path = path
    }
    saveSettings({ custom: list })
  }

  function removeCustom(index) {
    var list = customCopy()
    if (index < 0 || index >= list.length) return
    list.splice(index, 1)
    confirmRemoveIndex = -1
    saveSettings({ custom: list })
  }

  // ---- Sorting

  function runSort() {
    if (!enabled_ && !manualRun) return
    if (sorter.running) { rerunWanted = true; return }
    var archives = categories[3]
    var dirTarget = categoryOn(archives.key) ? expand(categoryPath(archives.key, archives.fallback)) : ""
    var args = ["bash", scriptPath, expand(sourceDir), logPath, dirTarget]
    // Custom categories first: the script uses the first match.
    for (var i = 0; i < customCategories.length; i++) {
      var cc = customCategories[i]
      if (cc.on) args.push(cc.exts.join(","), expand(cc.path))
    }
    for (var j = 0; j < categories.length; j++) {
      var c = categories[j]
      if (categoryOn(c.key)) args.push(c.exts.join(","), expand(categoryPath(c.key, c.fallback)))
    }
    sorter.moved = 0
    sorter.pending = 0
    sorter.command = args
    sorter.running = true
  }

  property bool manualRun: false
  function sortNow() { manualRun = true; runSort() }

  function fail(body) {
    saveSettings({ enabled: false, lastError: true })
    // Every monitor's bar has its own copy of this widget and they fail
    // together; a lock folder, stale after a minute, lets only one of them notify.
    notifier.command = ["sh", "-c",
      'find "$1" -maxdepth 0 -mmin +1 -exec rmdir {} \\; 2>/dev/null; mkdir "$1" 2>/dev/null || exit 0; exec omarchy-notification-send -u normal -g "$2" "$3" "$4"',
      "sh", stateDir + ".notify.lock", "\u{F0DCC}", strings.t("notify.error.title"), body]
    notifier.running = true
  }

  Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  // ---- Watcher: runs only while sorting is on.
  //
  // Started by hand rather than bound to `enabled_`: the bar hands settings
  // over in steps, and a bound `running` could start inotifywait before
  // `command` had the configured folder. syncWatcher runs once the settings
  // have been still for a moment, and always reads both together.
  property string watchingDir: ""
  property bool expectedExit: false

  onEnabled_Changed: settle.restart()
  onSourceDirChanged: settle.restart()
  Component.onCompleted: settle.restart()

  Timer {
    id: settle
    interval: 400
    repeat: false
    onTriggered: root.syncWatcher()
  }

  function syncWatcher() {
    var want = enabled_ ? expand(sourceDir) : ""
    if (want === watchingDir && (want === "" || watcher.running)) return
    watchingDir = want
    if (watcher.running) {
      // The new folder, if any, starts from onExited.
      expectedExit = true
      watcher.running = false
      return
    }
    startWatcher()
  }

  function startWatcher() {
    if (watchingDir === "") return
    watcher.command = ["inotifywait", "-m", "-q", "-e", "close_write,moved_to,create", "--format", "%f", watchingDir]
    watcher.running = true
    // Sort what is already there (the folder may have filled while off).
    runSort()
  }

  Process {
    id: watcher
    running: false
    stdout: SplitParser { onRead: function(line) { debounce.restart() } }
    onExited: function(exitCode) {
      if (root.expectedExit) {
        root.expectedExit = false
        root.startWatcher()
        return
      }
      // Turned off: the normal way out.
      if (!root.enabled_) return
      root.watchingDir = ""
      root.fail(strings.t("notify.watch.body"))
    }
  }

  Timer {
    id: debounce
    interval: 3000
    repeat: false
    onTriggered: root.runSort()
  }

  // Files that finished a moment ago are left for a quiet period; come back.
  Timer {
    id: retry
    interval: 6000
    repeat: false
    onTriggered: root.runSort()
  }

  // A remove button asks twice; the second press has to come soon.
  Timer {
    id: confirmTimeout
    interval: 3000
    repeat: false
    onTriggered: root.confirmRemoveIndex = -1
  }

  Process {
    id: sorter
    running: false
    property int moved: 0
    property int pending: 0
    stdout: SplitParser {
      onRead: function(line) {
        var parts = String(line).trim().split(" ")
        if (parts.length !== 2) return
        var n = parseInt(parts[1], 10)
        if (isNaN(n) || n < 0) return
        if (parts[0] === "moved") sorter.moved = n
        else if (parts[0] === "pending") sorter.pending = n
      }
    }
    onExited: function(exitCode) {
      root.manualRun = false
      root.sessionMoved += sorter.moved
      if (exitCode === 0) {
        root.failStreak = 0
      } else {
        root.failStreak++
        if (root.failStreak >= 3 && root.enabled_) {
          root.fail(strings.t("notify.error.body"))
          return
        }
      }
      if (!root.enabled_) return
      if (root.rerunWanted) { root.rerunWanted = false; Qt.callLater(root.runSort) }
      else if (sorter.pending > 0) retry.restart()
    }
  }

  Process { id: notifier; running: false }
  Process { id: opener; running: false }

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: root.errorState ? "\u{F0DCC}" : (root.enabled_ ? "\u{F024D}" : "\u{F10E9}")
    active: root.errorState
    dimmed: !root.enabled_ && !root.errorState
    tooltipText: root.errorState ? strings.t("tooltip.error")
                 : root.enabled_ ? strings.t("tooltip.on") : strings.t("tooltip.off")
    onPressed: function(mouseButton) {
      if (mouseButton === Qt.RightButton) root.setEnabled(!root.enabled_)
      else if (root.popupOpen) root.close()
      else root.open()
    }
  }

  component PlainText: Text {
    textFormat: Text.PlainText
    color: Commons.Color.popups.text
    font.family: Style.font.family
    font.pixelSize: Style.font.body
    wrapMode: Text.Wrap
  }

  component Caption: PlainText {
    font.pixelSize: Style.font.caption
    opacity: 0.7
  }

  // A settings field: shows `value`, and on Enter or leaving the field reports
  // a changed, non-empty text through `committed`. It then snaps to the stored
  // value, so a rejected or normalized entry shows what was actually saved.
  component Field: TextField {
    id: field
    property string value: ""
    signal committed(string text)
    width: parent ? parent.width : implicitWidth
    text: value
    font.family: Style.font.family
    font.pixelSize: Style.font.caption
    onValueChanged: text = value
    onEditingFinished: {
      var v = text.trim()
      if (v !== "" && v !== value) committed(v)
      Qt.callLater(function() { field.text = field.value })
    }
  }

  function extsPreview(exts) {
    var shown = exts.slice(0, 6).map(function(e) { return "." + e }).join(" ")
    return exts.length > 6 ? shown + " …" : shown
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.popupOpen
    focusTarget: panelRoot
    contentWidth: panel.fittedContentWidth(Style.space(360))
    contentHeight: panel.fittedContentHeight(column.implicitHeight)

    // Mouse-driven panel with text fields: the only key it handles itself
    // is Esc, to close.
    Item {
      id: panelRoot
      anchors.fill: parent
      focus: true
      Keys.onEscapePressed: root.close()

      // The list grows with custom categories, so the panel scrolls once it
      // would not fit on screen.
      Flickable {
        id: flick
        anchors.fill: parent
        contentWidth: width
        contentHeight: column.implicitHeight
        clip: true
        interactive: contentHeight > height
        boundsBehavior: Flickable.StopAtBounds

        Column {
          id: column
          width: flick.width
          spacing: Style.space(8)

          Item {
            width: parent.width
            implicitHeight: Math.max(titleText.implicitHeight, mainSwitch.implicitHeight)

            PlainText {
              id: titleText
              anchors.left: parent.left
              anchors.right: mainSwitch.left
              anchors.rightMargin: Style.space(8)
              anchors.verticalCenter: parent.verticalCenter
              text: strings.t("title")
              font.pixelSize: Style.font.subtitle
              font.bold: true
            }
            ToggleSwitch {
              id: mainSwitch
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              checked: root.enabled_
              onToggled: root.setEnabled(!root.enabled_)
            }
          }

          Caption {
            width: parent.width
            color: root.errorState ? Commons.Color.urgent : Commons.Color.popups.text
            opacity: root.errorState ? 1 : 0.7
            text: root.errorState ? strings.t("status.error")
                  : root.enabled_ ? strings.t("status.on").arg(root.sourceDir)
                  : strings.t("status.off").arg(root.sourceDir)
          }

          Caption {
            width: parent.width
            visible: root.sessionMoved > 0
            text: strings.tn("status.sorted", root.sessionMoved).arg(Commons.I18n.formatNumber(root.sessionMoved))
          }

          PanelSeparator { width: parent.width }

          PanelSectionHeader { width: parent.width; text: strings.t("source") }
          Field {
            value: root.sourceDir
            onCommitted: function(text) { root.saveSettings({ watchDir: text }) }
          }

          // ---- Built-in categories
          PanelSectionHeader { width: parent.width; text: strings.t("builtin.header") }

          Repeater {
            model: root.categories
            delegate: Column {
              required property var modelData
              width: column.width
              spacing: Style.space(4)

              Toggle {
                width: parent.width
                label: strings.t(modelData.label)
                description: root.extsPreview(modelData.exts)
                checked: root.categoryOn(modelData.key)
                onClicked: {
                  var change = {}
                  change[modelData.key + "On"] = !root.categoryOn(modelData.key)
                  root.saveSettings(change)
                }
              }
              Field {
                value: root.categoryPath(modelData.key, modelData.fallback)
                enabled: root.categoryOn(modelData.key)
                opacity: enabled ? 1 : 0.5
                onCommitted: function(text) {
                  var change = {}
                  change[modelData.key] = text
                  root.saveSettings(change)
                }
              }
            }
          }

          // ---- Custom categories
          PanelSeparator { width: parent.width }
          PanelSectionHeader { width: parent.width; text: strings.t("custom.header") }
          Caption {
            width: parent.width
            text: root.customCategories.length > 0 ? strings.t("custom.hint") : strings.t("custom.empty")
          }

          // Keyed by count, not by the array: a model of the array itself
          // would rebuild every row (and drop the field being typed in) on
          // any settings write.
          Repeater {
            model: root.customCategories.length
            delegate: Column {
              id: customRow
              required property int index
              readonly property var cat: root.customCategories[index] || ({ name: "", exts: [], path: "", on: false })
              readonly property bool confirming: root.confirmRemoveIndex === index
              width: column.width
              spacing: Style.space(4)

              Item {
                width: parent.width
                implicitHeight: Math.max(customToggle.implicitHeight, removeButton.implicitHeight)

                Toggle {
                  id: customToggle
                  anchors.left: parent.left
                  anchors.right: removeButton.left
                  anchors.rightMargin: Style.space(6)
                  anchors.verticalCenter: parent.verticalCenter
                  label: customRow.cat.name
                  description: root.extsPreview(customRow.cat.exts)
                  checked: customRow.cat.on
                  onClicked: root.updateCustom(customRow.index, { on: !customRow.cat.on })
                }
                Button {
                  id: removeButton
                  anchors.right: parent.right
                  anchors.verticalCenter: parent.verticalCenter
                  iconText: "\u{F0A7A}"
                  text: customRow.confirming ? strings.t("custom.removeConfirm") : ""
                  active: customRow.confirming
                  bordered: true
                  tooltipText: strings.t("custom.remove")
                  onClicked: {
                    if (customRow.confirming) {
                      root.removeCustom(customRow.index)
                    } else {
                      root.confirmRemoveIndex = customRow.index
                      confirmTimeout.restart()
                    }
                  }
                }
              }
              Field {
                value: customRow.cat.exts.join(", ")
                placeholderText: strings.t("custom.exts")
                enabled: customRow.cat.on
                opacity: enabled ? 1 : 0.5
                onCommitted: function(text) { root.updateCustom(customRow.index, { exts: text }) }
              }
              Field {
                value: customRow.cat.path
                enabled: customRow.cat.on
                opacity: enabled ? 1 : 0.5
                onCommitted: function(text) { root.updateCustom(customRow.index, { path: text }) }
              }
            }
          }

          // ---- Add a category
          PanelSectionHeader { width: parent.width; text: strings.t("add.header") }

          TextField {
            id: addName
            width: parent.width
            font.family: Style.font.family
            font.pixelSize: Style.font.caption
            placeholderText: strings.t("add.name")
            maximumLength: 40
            onAccepted: addExts.forceActiveFocus()
          }
          TextField {
            id: addExts
            width: parent.width
            font.family: Style.font.family
            font.pixelSize: Style.font.caption
            placeholderText: strings.t("add.exts")
            maximumLength: 400
            onAccepted: addPath.forceActiveFocus()
          }
          TextField {
            id: addPath
            width: parent.width
            font.family: Style.font.family
            font.pixelSize: Style.font.caption
            placeholderText: strings.t("add.path").arg(root.defaultPathFor(root.cleanName(addName.text) || strings.t("add.nameExample")))
            maximumLength: 512
            onAccepted: addButton.submit()
          }

          Item {
            width: parent.width
            implicitHeight: Math.max(addButton.implicitHeight, addStatus.implicitHeight)

            Button {
              id: addButton
              anchors.left: parent.left
              anchors.verticalCenter: parent.verticalCenter
              iconText: "\u{F0415}"
              text: strings.t("add.button")
              bordered: true
              onClicked: submit()

              function submit() {
                var name = root.cleanName(addName.text)
                var error = root.addCustom(addName.text, addExts.text, addPath.text)
                root.addMessageIsError = error !== ""
                if (error !== "") {
                  root.addMessage = error
                  return
                }
                root.addMessage = strings.t("add.added").arg(name)
                addName.text = ""
                addExts.text = ""
                addPath.text = ""
                panelRoot.forceActiveFocus()
              }
            }
            Caption {
              id: addStatus
              anchors.left: addButton.right
              anchors.leftMargin: Style.space(8)
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              visible: root.addMessage !== ""
              color: root.addMessageIsError ? Commons.Color.urgent : Commons.Color.popups.text
              opacity: root.addMessageIsError ? 1 : 0.7
              text: root.addMessage
            }
          }

          PanelSeparator { width: parent.width }

          Row {
            spacing: Style.space(8)
            Button {
              text: strings.t("sortNow")
              bordered: true
              onClicked: root.sortNow()
            }
            Button {
              text: strings.t("showLog")
              bordered: true
              onClicked: {
                opener.command = ["xdg-open", root.logPath]
                opener.running = true
              }
            }
          }

          Caption {
            width: parent.width
            opacity: 0.55
            text: strings.t("hint")
          }
        }
      }
    }
  }
}
