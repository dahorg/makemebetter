import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import qs.Commons
import qs.Commons as Commons
import qs.Ui as Ui

// Bar icon for makemebetter. Polls `bin/makemebetter status` (JSON) and shows
// today's activity, the latest daily summary and its improvement ideas in a
// popup card. All work goes through bin/makemebetter.
Ui.BarWidget {
  id: root
  moduleName: "io.github.dahorg.makemebetter"

  property var status: ({})
  property bool statusLoaded: false
  property bool statusFailed: false
  property bool popupOpen: false
  property string message: ""

  readonly property string helper: localPath(Qt.resolvedUrl("bin/makemebetter"))
  readonly property bool installed: status.installed === true
  readonly property bool trackerDown: installed && status.tracker !== "active"
  readonly property bool summarizing: status.summarizing === true
  readonly property var today: status.today || ({})
  readonly property var latest: status.latest || null
  readonly property var partial: status.partial || null
  readonly property int unreviewedCount: Number(status.unreviewedCount || 0)
  readonly property var remote: status.remote || null
  readonly property bool unreviewed: latest !== null && latest.reviewed !== true
  readonly property var barFacade: root.bar
  readonly property bool hiddenByFullscreen: !!(barFacade && barFacade.underFullscreen === true)

  readonly property color fg: bar ? bar.foreground : Commons.Color.foreground
  readonly property color dim: Qt.rgba(fg.r, fg.g, fg.b, 0.62)

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  function localPath(url) {
    var value = String(url || "")
    if (value.indexOf("file://") === 0) value = value.substring(7)
    try { return decodeURIComponent(value) } catch (error) { return value }
  }

  function refresh() {
    if (!statusProcess.running) statusProcess.running = true
  }

  function updateStatus(raw) {
    try {
      const parsed = JSON.parse(String(raw || ""))
      if (!parsed || typeof parsed !== "object") throw new Error("bad status")
      status = parsed
      statusLoaded = true
      statusFailed = false
    } catch (error) {
      statusFailed = true
    }
  }

  // Run the helper with an argv list; `done(ok, stdout, stderr)` is called on exit.
  function runHelper(args, done) {
    helperRunner.createObject(root, {
      command: [root.helper].concat(args || []),
      done: done || null,
      running: true
    })
  }

  function act(args, okMessage) {
    root.message = ""
    runHelper(args, function(ok, out, err) {
      root.message = ok ? (okMessage || "") : strings.t("error.action").arg(String(err || "").trim().split("\n").pop())
      root.refresh()
    })
  }

  // The folder chooser is its own window: close the card so it isn't in the way.
  // Exit 3 means the chooser was cancelled.
  function pickRemote() {
    root.popupOpen = false
    root.message = ""
    runHelper(["pick-remote"], function(ok, out, err, code) {
      if (!ok && code !== 3)
        root.message = strings.t("error.action").arg(String(err || "").trim().split("\n").pop())
      root.refresh()
    })
  }

  // Terminals and editors are detached so a shell restart doesn't close them.
  function review() {
    if (!root.latest) return
    root.popupOpen = false
    Quickshell.execDetached([root.helper, "review-terminal", String(root.latest.day)])
  }

  function openSummary(day) {
    root.popupOpen = false
    Quickshell.execDetached([root.helper, "open-summary", String(day)])
  }

  // Window classes like com.mitchellh.ghostty read better as the app's own name.
  function appName(cls) {
    var id = String(cls || "")
    try {
      var entry = DesktopEntries.heuristicLookup(id)
      if (entry && entry.name) return String(entry.name)
    } catch (error) {}
    var parts = id.split(".")
    return parts[parts.length - 1] || id
  }

  // /run/media/<user>/SSD/makemebetter reads better as SSD/makemebetter.
  function shortPath(path) {
    return String(path || "").replace(/^\/run\/media\/[^\/]+\//, "").replace(/^\/media\/[^\/]+\//, "")
  }

  function duration(minutes) {
    var m = Math.max(0, Math.floor(Number(minutes || 0)))
    var h = Math.floor(m / 60)
    if (h === 0) return strings.t("time.minutes").arg(Commons.I18n.formatNumber(m))
    return strings.t("time.hoursMinutes").arg(Commons.I18n.formatNumber(h)).arg(Commons.I18n.formatNumber(m % 60))
  }

  function relativeTime(epochSeconds) {
    if (!epochSeconds) return strings.t("time.never")
    var minutes = Math.max(0, Math.floor((Date.now() / 1000 - Number(epochSeconds)) / 60))
    if (minutes < 1) return strings.t("time.justNow")
    if (minutes < 60) return strings.tn("time.minutesAgo", minutes).arg(Commons.I18n.formatNumber(minutes))
    var hours = Math.floor(minutes / 60)
    if (hours < 48) return strings.tn("time.hoursAgo", hours).arg(Commons.I18n.formatNumber(hours))
    var days = Math.floor(hours / 24)
    return strings.tn("time.daysAgo", days).arg(Commons.I18n.formatNumber(days))
  }

  function dayLabel(isoDay) {
    var parts = String(isoDay || "").split("-")
    if (parts.length !== 3) return String(isoDay || "")
    var date = new Date(Number(parts[0]), Number(parts[1]) - 1, Number(parts[2]))
    return date.toLocaleDateString(Qt.locale(Commons.I18n.formatLocale), "dddd d MMMM")
  }

  function tooltip() {
    if (!statusLoaded) return statusFailed ? strings.t("error.status") : strings.t("bar.loading")
    if (!installed) return strings.t("bar.setup")
    if (trackerDown) return strings.t("bar.trackerDown")
    if (summarizing) return strings.t("bar.summarizing")
    if (unreviewedCount > 1) return strings.tn("bar.unreviewedMany", unreviewedCount).arg(Commons.I18n.formatNumber(unreviewedCount))
    if (unreviewed) return strings.t("bar.unreviewed").arg(dayLabel(latest.day))
    return strings.t("bar.today").arg(duration(today.activeMinutes))
  }

  function close() { popupOpen = false }

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  onPopupOpenChanged: if (popupOpen) { message = ""; refresh() }
  Component.onCompleted: { refresh(); setIdle(false) }
  Component.onDestruction: setIdle(false)

  // The recorder logs minutes without keyboard or mouse input as idle, so screen
  // time doesn't count time away from the desk. Idle inhibitors (a playing video)
  // count as active.
  function setIdle(idle) {
    Quickshell.execDetached([root.helper, "idle", idle ? "on" : "off"])
  }

  IdleMonitor {
    enabled: root.installed
    timeout: 180
    respectInhibitors: true
    onIsIdleChanged: root.setIdle(isIdle)
  }

  Ui.WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: "󱍄"
    active: root.trackerDown
    tooltipText: root.popupOpen ? "" : root.tooltip()
    onPressed: function(mouseButton) {
      if (mouseButton === Qt.MiddleButton && root.latest) root.review()
      else root.popupOpen = !root.popupOpen
    }
  }

  // Badge: a summary is waiting to be reviewed, or setup is unfinished.
  Rectangle {
    visible: root.statusLoaded && (root.unreviewedCount > 0 || !root.installed)
    readonly property real diameter: Math.max(4, Style.space(6))
    width: diameter
    height: diameter
    radius: diameter / 2
    color: root.installed ? Commons.Color.accent : Commons.Color.urgent
    border.width: Math.max(1, Style.space(1))
    border.color: Commons.Color.bar.background
    x: root.width / 2 + Style.space(3)
    y: root.height / 2 - Style.space(9)
  }

  component Label: Text {
    textFormat: Text.PlainText
    color: Commons.Color.popups.text
    font.family: Style.font.family
    font.pixelSize: Style.font.body
    width: parent ? parent.width : implicitWidth
    wrapMode: Text.Wrap
  }

  component Hint: Label {
    color: Qt.rgba(Commons.Color.popups.text.r, Commons.Color.popups.text.g, Commons.Color.popups.text.b, 0.62)
    font.pixelSize: Style.font.bodySmall
  }

  component Header: Ui.PanelSectionHeader {
    foreground: Commons.Color.popups.text
    fontFamily: Style.font.family
  }

  Ui.PopupCard {
    id: popup
    anchorItem: root
    bar: root.bar
    owner: root
    open: root.popupOpen
    contentWidth: popup.fittedContentWidth(Style.space(380))
    contentHeight: popup.fittedContentHeight(column.implicitHeight)

    Column {
      id: column
      width: parent.width
      spacing: Style.space(8)

      Label {
        text: "makemebetter"
        font.pixelSize: Style.font.subtitle
        font.bold: true
      }

      // ---------------------------------------------------------- setup --
      Column {
        width: parent.width
        spacing: Style.space(6)
        visible: root.statusLoaded && !root.installed

        Label { text: strings.t("setup.text") }
        Ui.Button {
          text: strings.t("action.install")
          foreground: Commons.Color.popups.text
          selected: true
          bordered: true
          onClicked: root.act(["install"], strings.t("message.installed"))
        }
      }

      Label {
        visible: root.trackerDown
        color: Commons.Color.urgent
        text: strings.t("bar.trackerDown")
      }

      // ---------------------------------------------------------- today --
      Header { width: parent.width; text: strings.t("today.title") }

      Label {
        text: strings.t("today.line")
          .arg(root.duration(root.today.activeMinutes))
          .arg(Commons.I18n.formatNumber(Number((root.today.claude || {}).sessions || 0)))
          .arg(Commons.I18n.formatNumber(Number(root.today.shellCommands || 0)))
          .arg(Commons.I18n.formatNumber(Number(root.today.commits || 0)))
      }
      Hint {
        visible: (root.today.topApps || []).length > 0
        text: (root.today.topApps || []).map(function(a) {
          return strings.t("today.app").arg(root.appName(a.app)).arg(root.duration(a.minutes))
        }).join("  ·  ")
      }

      // -------------------------------------------------------- summary --
      Header {
        width: parent.width
        text: root.latest ? strings.t("summary.title").arg(root.dayLabel(root.latest.day)) : strings.t("summary.none.title")
      }

      Hint {
        visible: !root.latest && !root.partial
        text: strings.t("summary.none")
      }

      Label {
        visible: !!root.latest && String(root.latest.brief || "") !== ""
        text: root.latest ? String(root.latest.brief || "") : ""
        maximumLineCount: 4
        elide: Text.ElideRight
      }

      Column {
        width: parent.width
        spacing: Style.space(3)
        visible: !!root.latest && (root.latest.candidates || []).length > 0

        Label {
          text: root.latest ? strings.tn("summary.ideas", Number(root.latest.candidateCount || 0))
            .arg(Commons.I18n.formatNumber(Number(root.latest.candidateCount || 0))) : ""
          font.bold: true
        }
        Repeater {
          model: root.latest ? (root.latest.candidates || []).slice(0, 5) : []
          delegate: Hint {
            required property var modelData
            text: "•  " + String(modelData)
            maximumLineCount: 1
            elide: Text.ElideRight
          }
        }
        Hint {
          visible: !!root.latest && Number(root.latest.candidateCount || 0) > 5
          text: root.latest ? strings.t("summary.more").arg(Commons.I18n.formatNumber(Number(root.latest.candidateCount) - 5)) : ""
        }
      }

      Hint {
        visible: !!root.latest
        text: root.latest && root.latest.reviewed ? strings.t("summary.reviewed")
          : root.unreviewedCount > 1 ? strings.tn("summary.notReviewedMany", root.unreviewedCount - 1)
              .arg(Commons.I18n.formatNumber(root.unreviewedCount - 1))
          : strings.t("summary.notReviewed")
      }

      Flow {
        width: parent.width
        spacing: Style.space(6)

        Ui.Button {
          visible: !!root.latest
          text: strings.t("action.review")
          tooltipText: strings.t("action.reviewHint")
          foreground: Commons.Color.popups.text
          selected: root.unreviewed
          bordered: true
          onClicked: root.review()
        }
        Ui.Button {
          visible: !!root.latest
          text: strings.t("action.open")
          foreground: Commons.Color.popups.text
          fontSize: Style.font.bodySmall
          onClicked: root.openSummary(root.latest.day)
        }
        Ui.Button {
          visible: !!root.partial
          text: root.partial ? strings.t("action.openToday").arg(String(root.partial.at)) : ""
          tooltipText: strings.t("action.openTodayHint")
          foreground: Commons.Color.popups.text
          fontSize: Style.font.bodySmall
          onClicked: root.openSummary(root.partial.day)
        }
        Ui.Button {
          text: root.summarizing ? strings.t("action.summarizing") : strings.t("action.summarizeNow")
          tooltipText: strings.t("action.summarizeNowHint")
          enabled: !root.summarizing
          iconSpinning: root.summarizing
          foreground: Commons.Color.popups.text
          fontSize: Style.font.bodySmall
          onClicked: root.act(["summarize-now"], strings.t("message.summarizing"))
        }
      }

      // --------------------------------------------------------- footer --
      Ui.PanelSeparator { width: parent.width; foreground: Commons.Color.popups.text }

      Hint {
        text: (!root.remote ? strings.t("remote.none")
          : root.remote.reachable ? strings.t("remote.ok").arg(root.shortPath(root.remote.path)).arg(root.relativeTime(root.remote.lastSync))
          : strings.t("remote.missing").arg(root.shortPath(root.remote.path)))
          + "  ·  " + strings.tn("backlog.open", Number(root.status.backlogOpen || 0))
            .arg(Commons.I18n.formatNumber(Number(root.status.backlogOpen || 0)))
      }

      Flow {
        width: parent.width
        spacing: Style.space(6)

        Ui.Button {
          visible: !!root.remote && root.remote.reachable === true
          text: strings.t("action.sync")
          foreground: Commons.Color.popups.text
          fontSize: Style.font.bodySmall
          onClicked: root.act(["sync"], strings.t("message.synced"))
        }
        Ui.Button {
          visible: root.status.folderPicker === true
          text: root.remote ? strings.t("action.changeRemote") : strings.t("action.chooseRemote")
          tooltipText: strings.t("action.remoteHint")
          foreground: Commons.Color.popups.text
          fontSize: Style.font.bodySmall
          onClicked: root.pickRemote()
        }
        Ui.Button {
          visible: !!root.remote
          text: strings.t("action.unsetRemote")
          tooltipText: strings.t("action.unsetRemoteHint")
          foreground: Commons.Color.popups.text
          fontSize: Style.font.bodySmall
          onClicked: root.act(["remote", "--unset"], strings.t("message.remoteUnset"))
        }
      }

      Label {
        visible: root.message !== ""
        text: root.message
        color: Commons.Color.accent
        font.pixelSize: Style.font.bodySmall
      }
    }
  }

  Process {
    id: statusProcess
    command: [root.helper, "status"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.updateStatus(text)
    }
    onExited: function(exitCode) {
      if (exitCode !== 0) root.statusFailed = true
    }
  }

  Timer {
    // Every few seconds while the card is open or a summary is being written;
    // otherwise every 5 minutes, enough to keep the badge right.
    interval: (root.popupOpen || root.summarizing) && !root.hiddenByFullscreen ? 5000 : 300000
    running: true
    repeat: true
    onTriggered: root.refresh()
  }

  Component {
    id: helperRunner

    Process {
      id: proc
      property var done: null
      stdout: StdioCollector { id: out; waitForEnd: true }
      stderr: StdioCollector { id: err; waitForEnd: true }
      onExited: function(exitCode) {
        var callback = proc.done
        var stdoutText = out.text
        var stderrText = err.text
        Qt.callLater(function() {
          if (typeof callback === "function") callback(exitCode === 0, stdoutText, stderrText, exitCode)
          proc.destroy()
        })
      }
    }
  }
}
