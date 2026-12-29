import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui

BarWidget {
  id: root
  moduleName: "sojiroh.macvitals"

  // Readings, all 0..1 unless said otherwise.
  property real cpu: 0
  property var cores: []
  property var history: []
  property real memory: 0
  property real memoryUsedGb: 0
  property real memoryTotalGb: 0
  property real swap: 0
  property real swapUsedGb: 0
  property real swapTotalGb: 0
  property real disk: 0
  property real diskUsedGb: 0
  property real diskTotalGb: 0
  property real temperature: -1 // °C, below zero when there is no sensor
  property real load: 0
  property int uptimeSeconds: 0

  // Fans that report a speed range: { path, min, max }, in RPM.
  property var fans: []
  property var fanRpm: []
  // Whether their speed can be set, which takes Apple's SMC driver: a target
  // of 0 means automatic only there.
  property bool fanWritable: false
  // One entry per fan: whether its speed is manual, and that speed, 0..1
  // between the fan's minimum and maximum. Linked fans share both.
  property var fanManual: []
  property var fanLevel: []
  property bool fanLinked: true
  readonly property bool fanAnyManual: {
    for (var i = 0; i < fans.length; i++) if (fanManual[i] === true) return true
    return false
  }
  // Why the fans went back to automatic, as a key of the catalog; empty while all is well.
  property string fanNotice: ""
  // The fans do not hold what is wanted yet.
  property bool fanDirty: false
  property bool fanRenewDue: false
  // The kernel hands a fan back to the firmware unless its target is written
  // again within this long (macsmc_hwmon's fan_lease_s).
  property int fanLeaseSeconds: 120
  // The manual speed is kept outside the widget: the shell rebuilds every plugin
  // widget when it restarts or any plugin's files change, and one that came back
  // on automatic would stop renewing the lease. It lasts for the login session,
  // so a reboot starts with the firmware in charge.
  readonly property string fanStatePath: Quickshell.env("XDG_RUNTIME_DIR") + "/omarchy-macvitals-fan.json"
  // A manual speed is pushed to full at this temperature: nothing else speeds
  // a manual fan up when the machine gets hot. So a manual speed is only set,
  // and only kept, on a temperature reading: see guardFans().
  readonly property real fanHotCelsius: 95
  readonly property bool fanControllable: fanWritable && temperature >= 0
  readonly property real fanSpeed: {
    var sum = 0, count = 0
    for (var i = 0; i < fans.length; i++) {
      if (fanRpm[i] === undefined) continue
      sum += fanSpeedOf(i)
      count++
    }
    return count > 0 ? sum / count : 0
  }

  property bool popupOpen: false
  function close() { popupOpen = false }

  readonly property int historyLength: 60
  readonly property int sparkLength: 8
  // Nothing is read while nobody can see it.
  readonly property bool sampling: !!bar && !bar.barHidden && !bar.sessionLocked && (!underFullscreen || popupOpen)

  property var previousTimes: ({})
  property int ticks: 0
  property string temperaturePath: ""
  // The search for a sensor is over, with or without one.
  property bool temperatureSearched: false

  implicitWidth: vertical ? barSize : row.implicitWidth + Style.space(17)
  implicitHeight: vertical ? label.implicitHeight + Style.space(12) : barSize

  Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  function levelColor(level, base) {
    if (level >= 0.9) return Commons.Color.urgent
    if (level >= 0.75) return Commons.Color.warning
    return base
  }

  function percent(level) {
    return strings.t("percent").arg(I18n.formatNumber(Math.round(Util.clamp(level, 0, 1) * 100)))
  }

  function usage(used, total) {
    // Tenths matter on 16 GB of memory and are noise on a terabyte of disk.
    var decimals = total >= 100 ? 0 : 1
    return strings.t("usage").arg(I18n.formatNumber(used, decimals)).arg(I18n.formatNumber(total, decimals))
  }

  function uptimeText() {
    var minutes = Math.floor(uptimeSeconds / 60)
    var hours = Math.floor(minutes / 60)
    var days = Math.floor(hours / 24)
    if (days > 0) return strings.t("uptime.days").arg(I18n.formatNumber(days)).arg(I18n.formatNumber(hours % 24))
    if (hours > 0) return strings.t("uptime.hours").arg(I18n.formatNumber(hours)).arg(I18n.formatNumber(minutes % 60))
    return strings.t("uptime.minutes").arg(I18n.formatNumber(minutes))
  }

  function parseStat(raw) {
    var lines = String(raw || "").split("\n")
    var previous = previousTimes
    var next = ({})
    var perCore = []
    var total = -1
    for (var i = 0; i < lines.length && i < 600; i++) {
      var match = /^(cpu\d*)\s+(.*)$/.exec(lines[i])
      if (!match) continue
      var fields = match[2].trim().split(/\s+/).slice(0, 8).map(Number)
      if (fields.length < 5 || fields.some(function(n) { return !isFinite(n) })) continue
      var sum = fields.reduce(function(a, b) { return a + b }, 0)
      var idle = fields[3] + fields[4]
      next[match[1]] = [sum, idle]
      var before = previous[match[1]]
      var used = 0
      if (before && sum > before[0]) used = Util.clamp(1 - (idle - before[1]) / (sum - before[0]), 0, 1)
      if (match[1] === "cpu") total = before ? used : -1
      else perCore.push(used)
    }
    previousTimes = next
    cores = perCore
    if (total < 0) return // first reading: nothing to compare against yet
    cpu = total
    history = history.concat([total]).slice(-historyLength)
  }

  function parseMemory(raw) {
    var values = ({})
    var pattern = /^(MemTotal|MemAvailable|SwapTotal|SwapFree):\s+(\d+) kB$/gm
    var match
    while ((match = pattern.exec(String(raw || ""))) !== null) values[match[1]] = Number(match[2])
    var kbPerGb = 1024 * 1024
    if (values.MemTotal > 0 && values.MemAvailable >= 0) {
      memoryTotalGb = values.MemTotal / kbPerGb
      memoryUsedGb = (values.MemTotal - values.MemAvailable) / kbPerGb
      memory = Util.clamp(memoryUsedGb / memoryTotalGb, 0, 1)
    }
    swapTotalGb = (values.SwapTotal || 0) / kbPerGb
    swapUsedGb = Math.max(0, (values.SwapTotal || 0) - (values.SwapFree || 0)) / kbPerGb
    swap = swapTotalGb > 0 ? Util.clamp(swapUsedGb / swapTotalGb, 0, 1) : 0
  }

  function sample() {
    statFile.reload()
    memoryFile.reload()
    if (temperaturePath !== "") temperatureFile.reload()
    if (popupOpen) {
      loadFile.reload()
      uptimeFile.reload()
      for (var i = 0; i < fanInputs.count; i++) fanInputs.objectAt(i).reload()
      if (ticks % 15 === 0) diskProc.running = true
    }
    ticks++
  }

  onPopupOpenChanged: if (popupOpen) { ticks = 0; sample() }

  function fanSpeedOf(index) {
    var fan = fans[index], rpm = fanRpm[index]
    return fan && rpm !== undefined ? Util.clamp((rpm - fan.min) / (fan.max - fan.min), 0, 1) : 0
  }

  // Takes a mode and a speed for every fan, keeps them and sets the fans.
  function applyFans(manual, level) {
    fanManual = manual
    fanLevel = level
    saveFanState()
    writeFans()
  }

  // While the fans are linked, a change to one is a change to all of them.
  function setFanManual(index, on) {
    var manual = [], level = []
    for (var i = 0; i < fans.length; i++) {
      var mine = fanLinked || i === index
      manual.push(mine ? on : fanManual[i] === true)
      // Start from where the fans are, so nothing jumps.
      level.push(mine && on ? (fanLinked ? fanSpeed : fanSpeedOf(i)) : (fanLevel[i] || 0))
    }
    applyFans(manual, level)
  }

  function setFanLevel(index, value) {
    var manual = [], level = []
    for (var i = 0; i < fans.length; i++) {
      manual.push(fanManual[i] === true)
      level.push(fanLinked || i === index ? Util.clamp(value, 0, 1) : (fanLevel[i] || 0))
    }
    applyFans(manual, level)
  }

  // Linking gives every fan the fastest of the manual speeds; with none
  // manual, they all stay automatic.
  function setFanLinked(on) {
    fanLinked = on
    var top = -1
    for (var i = 0; i < fans.length; i++)
      if (fanManual[i] === true) top = Math.max(top, fanLevel[i] || 0)
    if (!on || top < 0) { saveFanState(); return }
    applyFans(fans.map(function() { return true }), fans.map(function() { return top }))
  }

  function fansToFull() {
    var manual = [], level = [], changed = false
    for (var i = 0; i < fans.length; i++) {
      manual.push(fanManual[i] === true)
      level.push(manual[i] ? 1 : (fanLevel[i] || 0))
      if (manual[i] && !(fanLevel[i] >= 1)) changed = true
    }
    if (changed) applyFans(manual, level)
  }

  // Asks for a temperature reading. guardFans() gets the answer, or the lack of one.
  function readTemperature() {
    if (temperaturePath !== "") temperatureFile.reload()
    else if (temperatureSearched) guardFans()
  }

  // Runs on every temperature reading, and when there is none to be had.
  // Restored speeds are set and leases renewed from here, so each rests on a
  // reading just taken; without one, the fans go back to the firmware.
  function guardFans() {
    var renew = fanRenewDue
    fanRenewDue = false
    if (!fanWritable || !fanAnyManual) return
    if (temperature < 0) {
      console.warn("macvitals: no temperature reading, fans back to automatic")
      fanNotice = "fans.unguarded"
      applyFans(fans.map(function() { return false }), fanLevel)
      return
    }
    if (temperature >= fanHotCelsius) fansToFull()
    if (fanDirty) writeFans()
    else if (renew) writeFans(true)
  }

  function saveFanState() {
    var list = []
    for (var i = 0; i < fans.length; i++) list.push({ manual: fanManual[i] === true, level: fanLevel[i] || 0 })
    fanState.setText(JSON.stringify({ linked: fanLinked, fans: list }) + "\n")
  }

  // The speeds this widget had before the shell rebuilt it, or that the widget
  // on another bar has just set.
  function loadFanState(raw) {
    var saved
    try { saved = JSON.parse(raw) } catch (e) { return }
    if (!saved || typeof saved !== "object" || !Array.isArray(saved.fans)) return
    var manual = [], level = [], changed = false
    for (var i = 0; i < saved.fans.length && i < 8; i++) {
      var fan = saved.fans[i] || ({})
      var value = Number(fan.level)
      manual.push(fan.manual === true)
      level.push(isFinite(value) ? Util.clamp(value, 0, 1) : 0)
    }
    for (var j = 0; j < Math.max(manual.length, fanManual.length); j++) {
      var now = manual[j] === true
      if (now !== (fanManual[j] === true) || (now && level[j] !== fanLevel[j])) changed = true
    }
    fanLinked = saved.linked !== false
    fanManual = manual
    fanLevel = level
    if (!changed) return
    fanDirty = true
    // A manual speed waits for a reading taken now; handing the fans back needs none.
    if (fanAnyManual) readTemperature()
    else writeFans()
  }

  FileView {
    id: fanState
    path: root.fanStatePath
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: root.loadFanState(text())
  }

  // A target of 0 hands the fan back to the firmware. Renewing a lease writes
  // only the manual fans: an automatic one holds none.
  function writeFans(renew) {
    if (!fanWritable) return // not found yet: the speeds are written once they are
    // Never a manual speed without a temperature: guardFans() writes it once there is one.
    if (fanAnyManual && temperature < 0) { fanDirty = true; readTemperature(); return }
    if (fanProc.running) { if (!renew) fanDirty = true; return }
    if (!renew) fanDirty = false
    var writes = []
    for (var i = 0; i < fans.length; i++) {
      var fan = fans[i]
      var manual = fanManual[i] === true
      if (renew && !manual) continue
      writes.push(fan.path + "_target", manual ? String(Math.round(fan.min + (fanLevel[i] || 0) * (fan.max - fan.min))) : "0")
    }
    if (writes.length === 0) return
    fanProc.command = ["sh", "-c", "rc=0; while [ $# -ge 2 ]; do printf %s \"$2\" > \"$1\" || rc=1; shift 2; done; exit $rc", "sh"].concat(writes)
    fanProc.running = true
  }

  Process {
    id: fanProc
    onExited: function(exitCode) {
      if (exitCode !== 0) {
        console.warn("macvitals: setting the fan speed failed, back to automatic")
        root.fanNotice = "fans.error"
        // Hand back whichever fans did take the speed.
        if (root.fanAnyManual) {
          root.fanManual = root.fans.map(function() { return false })
          root.fanDirty = true
          root.saveFanState()
        }
      } else if (root.fanAnyManual) {
        root.fanNotice = ""
      }
      if (root.fanDirty) Qt.callLater(root.writeFans)
    }
  }

  // Renews the leases, each on a temperature reading of its own: that is also
  // what keeps an eye on the temperature while the bar is not sampling.
  Timer {
    interval: root.fanLeaseSeconds * 1000 / 3
    repeat: true
    running: root.fanWritable && root.fanAnyManual
    onTriggered: {
      root.fanRenewDue = true
      root.readTemperature()
    }
  }

  Instantiator {
    id: fanInputs
    model: root.fans
    FileView {
      required property var modelData
      required property int index
      path: modelData.path + "_input"
      printErrors: false
      onLoaded: {
        var n = Number(String(text()).trim())
        var next = root.fanRpm.slice()
        next[index] = isFinite(n) && n > 0 ? n : 0
        root.fanRpm = next
      }
    }
  }

  Process {
    running: true
    command: ["sh", "-c", "for f in /sys/class/hwmon/hwmon*/fan*_input; do p=${f%_input}; [ -r \"${p}_min\" ] && [ -r \"${p}_max\" ] || continue; w=0; [ \"$(cat \"${f%/*}/name\" 2>/dev/null)\" = macsmc_hwmon ] && [ -w \"${p}_target\" ] && w=1; echo \"fan $p $(cat \"${p}_min\") $(cat \"${p}_max\") $w\"; done; echo \"lease $(cat /sys/module/macsmc_hwmon/parameters/fan_lease_s 2>/dev/null)\""]
    stdout: SplitParser {
      property var found: []
      property bool writable: true
      onRead: function(line) {
        var fan = /^fan (\/sys\/class\/hwmon\/hwmon\d+\/fan\d+) (\d+) (\d+) ([01])$/.exec(String(line))
        if (fan && found.length < 8) {
          var min = Number(fan[2]), max = Number(fan[3])
          if (!(min > 0) || !(max > min)) return
          found.push({ path: fan[1], min: min, max: max })
          if (fan[4] !== "1") writable = false
          return
        }
        // The last line: every fan has been listed by now.
        var lease = /^lease (\d*)$/.exec(String(line))
        if (!lease) return
        if (Number(lease[1]) >= 10) root.fanLeaseSeconds = Number(lease[1])
        root.fanWritable = writable && found.length > 0
        root.fans = found
        if (root.fanAnyManual) root.writeFans()
      }
    }
  }

  Timer {
    interval: 2000
    repeat: true
    running: root.sampling
    triggeredOnStart: true
    onTriggered: root.sample()
  }

  FileView { id: statFile; path: "/proc/stat"; printErrors: false; onLoaded: root.parseStat(text()) }
  FileView { id: memoryFile; path: "/proc/meminfo"; printErrors: false; onLoaded: root.parseMemory(text()) }
  FileView {
    id: loadFile
    path: "/proc/loadavg"
    printErrors: false
    onLoaded: { var n = parseFloat(text()); root.load = isFinite(n) ? n : 0 }
  }
  FileView {
    id: uptimeFile
    path: "/proc/uptime"
    printErrors: false
    onLoaded: { var n = parseFloat(text()); root.uptimeSeconds = isFinite(n) && n > 0 ? Math.floor(n) : 0 }
  }
  FileView {
    id: temperatureFile
    path: root.temperaturePath
    printErrors: false
    onLoaded: {
      var n = Number(String(text()).trim())
      root.temperature = isFinite(n) && n > 0 && n < 200000 ? n / 1000 : -1
      root.guardFans()
    }
    onLoadFailed: {
      root.temperature = -1
      root.guardFans()
    }
  }

  // Which sensor holds the processor's temperature differs per machine, so it
  // is looked for once at startup: a thermal zone named for the CPU or SoC,
  // else a known CPU hwmon chip. The search prints one line, the sensor's path
  // or "none".
  Process {
    running: true
    command: ["sh", "-c", "for z in /sys/class/thermal/thermal_zone*; do case \"$(cat \"$z/type\" 2>/dev/null)\" in *x86_pkg*|*cpu*|*CPU*|*soc*|*SoC*|*acpitz*) echo \"$z/temp\"; exit;; esac; done; for h in /sys/class/hwmon/hwmon*; do case \"$(cat \"$h/name\" 2>/dev/null)\" in coretemp|k10temp|zenpower|cpu_thermal) echo \"$h/temp1_input\"; exit;; esac; done; echo none"]
    stdout: SplitParser {
      onRead: function(line) {
        var path = String(line).trim()
        if (/^\/sys\/class\/(thermal\/thermal_zone\d+\/temp|hwmon\/hwmon\d+\/temp1_input)$/.test(path)) root.temperaturePath = path
        // A restored manual speed has been waiting for this.
        root.temperatureSearched = true
        root.readTemperature()
      }
    }
  }

  Process {
    id: diskProc
    command: ["df", "-B1", "--output=size,used", "/"]
    stdout: SplitParser {
      onRead: function(line) {
        var match = /^\s*(\d+)\s+(\d+)\s*$/.exec(String(line))
        if (!match) return
        var size = Number(match[1])
        var used = Number(match[2])
        if (!(size > 0) || used < 0) return
        var gb = 1024 * 1024 * 1024
        root.diskTotalGb = size / gb
        root.diskUsedGb = used / gb
        root.disk = Util.clamp(used / size, 0, 1)
      }
    }
  }

  // ------------------------------------------------------------- on the bar

  readonly property color barInk: root.cpu >= 0.9 ? (bar ? bar.urgent : Commons.Color.urgent)
    : root.cpu >= 0.75 ? Commons.Color.warning
    : (bar ? bar.barForeground : Commons.Color.foreground)

  Row {
    id: row
    anchors.centerIn: parent
    spacing: Style.space(6)
    scale: mouseArea.pressed ? 0.94 : 1
    Behavior on scale {
      NumberAnimation { duration: Style.duration(160); easing.type: Easing.Bezier; easing.bezierCurve: Style.easeOut }
    }

    // The last few readings as a row of little columns, newest at the end.
    Item {
      id: spark
      visible: !root.vertical
      width: root.sparkLength * Style.space(3) + (root.sparkLength - 1) * Style.space(1)
      height: Style.space(12)
      anchors.verticalCenter: parent.verticalCenter
      // History reads oldest to newest in every language, like a clock.
      LayoutMirroring.enabled: false

      Repeater {
        model: root.sparkLength
        Rectangle {
          required property int index
          readonly property int at: root.history.length - root.sparkLength + index
          readonly property real value: at >= 0 ? root.history[at] : 0
          x: index * Style.space(4)
          width: Style.space(3)
          height: Math.max(Style.space(2), Math.round(spark.height * value))
          y: spark.height - height
          radius: Math.min(Style.cornerRadius, width / 2)
          color: Util.alpha(root.barInk, 0.35 + 0.65 * ((index + 1) / root.sparkLength))
        }
      }
    }

    Text {
      id: label
      textFormat: Text.PlainText
      anchors.verticalCenter: parent.verticalCenter
      // Wide enough for "100%" would leave a gap all day; two figures is the
      // usual case, and the bar makes room on the rare full load.
      width: Math.max(implicitWidth, twoFigures.width)
      horizontalAlignment: Text.AlignRight
      text: root.vertical ? I18n.formatNumber(Math.round(root.cpu * 100)) : root.percent(root.cpu)
      color: root.barInk
      font.family: root.bar ? root.bar.fontFamily : Style.font.family
      font.pixelSize: Style.font.body
    }

    TextMetrics {
      id: twoFigures
      font: label.font
      text: root.vertical ? "00" : strings.t("percent").arg("00")
    }
  }

  MouseArea {
    id: mouseArea
    anchors.fill: parent
    hoverEnabled: true
    cursorShape: Qt.PointingHandCursor
    acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton
    onClicked: function(mouse) {
      if (root.bar) root.bar.hideTooltip(root)
      if (mouse.button === Qt.MiddleButton) root.openMonitor()
      else root.popupOpen = !root.popupOpen
    }
    onEntered: if (root.bar && !root.popupOpen) root.bar.showTooltip(root, strings.t("tooltip")
      .arg(I18n.formatNumber(Math.round(root.cpu * 100))).arg(I18n.formatNumber(Math.round(root.memory * 100))))
    onExited: if (root.bar) root.bar.hideTooltip(root)
  }

  function openMonitor() {
    root.close()
    if (root.bar) root.bar.run("omarchy-launch-or-focus-tui btop")
  }

  // ------------------------------------------------------------ in the popup

  readonly property color ink: Commons.Color.popups.text
  readonly property color faintInk: Util.alpha(ink, 0.6)

  component PlainText: Text {
    textFormat: Text.PlainText
    color: root.ink
    font.family: Style.font.family
    font.pixelSize: Style.font.body
  }

  // One reading: icon and name, its value at the far end, a filled track under.
  component Meter: Column {
    id: meter
    property string glyph: ""
    property string name: ""
    property string value: ""
    property real level: 0
    property color tint: root.levelColor(level, Commons.Color.accent)

    width: parent ? parent.width : 0
    spacing: Style.space(5)

    Item {
      width: parent.width
      height: Math.max(meterName.implicitHeight, meterValue.implicitHeight)

      Row {
        anchors.left: parent.left
        anchors.verticalCenter: parent.verticalCenter
        spacing: Style.space(8)
        PlainText {
          text: meter.glyph
          color: meter.tint
          font.pixelSize: Style.font.icon
          width: Style.space(16)
          horizontalAlignment: Text.AlignHCenter
          anchors.verticalCenter: parent.verticalCenter
        }
        PlainText { id: meterName; text: meter.name; anchors.verticalCenter: parent.verticalCenter }
      }
      PlainText {
        id: meterValue
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        text: meter.value
        color: root.faintInk
        font.pixelSize: Style.font.bodySmall
      }
    }

    Rectangle {
      width: parent.width
      height: Style.space(6)
      radius: Math.min(Style.cornerRadius, height / 2)
      color: Util.alpha(root.ink, 0.1)

      Rectangle {
        anchors.left: parent.left
        height: parent.height
        radius: parent.radius
        width: Math.max(height, parent.width * Util.clamp(meter.level, 0, 1))
        visible: meter.level > 0.001
        color: meter.tint
        // Eased so a new reading slides rather than jumps.
        Behavior on width {
          enabled: popup.visible
          NumberAnimation { duration: Style.duration(180); easing.type: Easing.OutCubic }
        }
      }
    }
  }

  // The slider takes its knob border and defaults from a bar; here it sits on a popup.
  QtObject {
    id: popupPalette
    readonly property color foreground: root.ink
    readonly property color background: Commons.Color.popups.background
  }

  PopupCard {
    id: popup
    anchorItem: root
    bar: root.bar
    owner: root
    open: root.popupOpen
    contentWidth: popup.fittedContentWidth(Style.space(340))
    contentHeight: popup.fittedContentHeight(column.implicitHeight)

    Column {
      id: column
      width: parent.width
      spacing: Style.space(14)

      // Title and uptime.
      Item {
        width: parent.width
        height: title.implicitHeight
        PlainText {
          id: title
          anchors.left: parent.left
          text: strings.t("title")
          font.pixelSize: Style.font.subtitle
          font.bold: true
        }
        PlainText {
          anchors.right: parent.right
          anchors.baseline: title.baseline
          visible: root.uptimeSeconds > 0
          text: root.uptimeText()
          color: root.faintInk
          font.pixelSize: Style.font.caption
        }
      }

      // CPU: the big number, the last two minutes, and every core.
      BorderSurface {
        id: cpuCard
        width: parent.width
        height: cpuColumn.implicitHeight + Style.space(24)
        radius: Style.cornerRadius
        color: Util.alpha(root.ink, 0.04)
        borderSpec: Border.none()

        readonly property color tint: root.levelColor(root.cpu, Commons.Color.accent)

        Column {
          id: cpuColumn
          anchors.left: parent.left
          anchors.right: parent.right
          anchors.top: parent.top
          anchors.margins: Style.space(12)
          spacing: Style.space(10)

          Item {
            width: parent.width
            height: cpuValue.implicitHeight

            Column {
              anchors.left: parent.left
              anchors.bottom: parent.bottom
              anchors.bottomMargin: Style.space(4)
              spacing: Style.space(2)
              Row {
                spacing: Style.space(6)
                PlainText {
                  text: "\u{F061A}"
                  color: cpuCard.tint
                  font.pixelSize: Style.font.icon
                  anchors.verticalCenter: parent.verticalCenter
                }
                PlainText { text: strings.t("cpu"); font.bold: true; anchors.verticalCenter: parent.verticalCenter }
              }
              PlainText {
                text: strings.tn("cpu.detail", root.cores.length)
                  .arg(I18n.formatNumber(root.load, 2)).arg(I18n.formatNumber(root.cores.length))
                color: root.faintInk
                font.pixelSize: Style.font.caption
              }
            }

            PlainText {
              id: cpuValue
              anchors.right: parent.right
              text: root.percent(root.cpu)
              color: cpuCard.tint
              font.pixelSize: Style.font.displayLarge
              font.bold: true
            }
          }

          Canvas {
            id: chart
            width: parent.width
            height: Style.space(64)
            // A chart of time runs the same way in every language.
            LayoutMirroring.enabled: false

            readonly property color stroke: cpuCard.tint
            readonly property color grid: Util.alpha(root.ink, 0.08)
            readonly property var points: root.history
            onPointsChanged: if (popup.visible) requestPaint()
            onStrokeChanged: requestPaint()
            onGridChanged: requestPaint()
            onVisibleChanged: if (visible) requestPaint()
            Connections {
              target: popup
              function onVisibleChanged() { if (popup.visible) chart.requestPaint() }
            }

            onPaint: {
              var ctx = getContext("2d")
              ctx.reset()
              var w = width, h = height
              ctx.strokeStyle = grid
              ctx.lineWidth = 1
              for (var g = 0; g <= 2; g++) {
                var gy = Math.round((h - 1) * g / 2) + 0.5
                ctx.beginPath(); ctx.moveTo(0, gy); ctx.lineTo(w, gy); ctx.stroke()
              }

              var data = points
              if (!data || data.length < 2) return
              var step = w / (root.historyLength - 1)
              var startX = w - (data.length - 1) * step
              var top = 2, span = h - 3
              function px(i) { return startX + i * step }
              function py(i) { return top + span * (1 - Math.max(0, Math.min(1, data[i]))) }

              ctx.beginPath()
              ctx.moveTo(px(0), py(0))
              for (var i = 1; i < data.length; i++) {
                var midX = (px(i - 1) + px(i)) / 2
                ctx.bezierCurveTo(midX, py(i - 1), midX, py(i), px(i), py(i))
              }
              ctx.lineWidth = 1.5
              ctx.lineJoin = "round"
              ctx.strokeStyle = stroke
              ctx.stroke()

              ctx.lineTo(px(data.length - 1), h)
              ctx.lineTo(px(0), h)
              ctx.closePath()
              var fill = ctx.createLinearGradient(0, 0, 0, h)
              fill.addColorStop(0, Qt.rgba(stroke.r, stroke.g, stroke.b, 0.35))
              fill.addColorStop(1, Qt.rgba(stroke.r, stroke.g, stroke.b, 0.02))
              ctx.fillStyle = fill
              ctx.fill()
            }
          }

          // One column per core.
          Item {
            id: coreStrip
            width: parent.width
            height: Style.space(22)
            visible: root.cores.length > 1 && root.cores.length <= 128
            readonly property real gap: root.cores.length > 32 ? 1 : Style.space(3)
            readonly property real slot: root.cores.length > 0 ? (width + gap) / root.cores.length : 0

            Repeater {
              model: coreStrip.visible ? root.cores.length : 0
              Rectangle {
                required property int index
                readonly property real value: root.cores[index] || 0
                x: index * coreStrip.slot
                width: Math.max(1, coreStrip.slot - coreStrip.gap)
                height: coreStrip.height
                radius: Math.min(Style.cornerRadius, Style.space(2))
                color: Util.alpha(root.ink, 0.08)

                Rectangle {
                  anchors.bottom: parent.bottom
                  width: parent.width
                  radius: parent.radius
                  height: Math.max(Style.space(2), parent.height * value)
                  color: root.levelColor(parent.value, Commons.Color.accent)
                  opacity: 0.45 + 0.55 * parent.value
                  Behavior on height {
                    enabled: popup.visible
                    NumberAnimation { duration: Style.duration(180); easing.type: Easing.OutCubic }
                  }
                }
              }
            }
          }
        }
      }

      Meter {
        glyph: "\u{F035B}"
        name: strings.t("memory")
        level: root.memory
        value: root.usage(root.memoryUsedGb, root.memoryTotalGb)
      }

      Meter {
        visible: root.swapTotalGb > 0
        glyph: "\u{F04E1}"
        name: strings.t("swap")
        level: root.swap
        value: root.usage(root.swapUsedGb, root.swapTotalGb)
      }

      Meter {
        visible: root.diskTotalGb > 0
        glyph: "\u{F02CA}"
        name: strings.t("disk")
        level: root.disk
        value: root.usage(root.diskUsedGb, root.diskTotalGb)
      }

      Meter {
        visible: root.temperature >= 0
        glyph: "\u{F050F}"
        name: strings.t("temperature")
        // 30 °C reads as an empty track and 100 °C as a full one.
        level: Util.clamp((root.temperature - 30) / 70, 0, 1)
        value: strings.t("degrees").arg(I18n.formatNumber(Math.round(root.temperature)))
      }

      // Fans: how fast they turn, and a speed of your own when the firmware's is not the one you want.
      Column {
        width: parent.width
        visible: root.fans.length > 0
        spacing: Style.space(6)

        Meter {
          glyph: "\u{F0210}"
          name: strings.t("fans")
          level: root.fanSpeed
          // A fan at full speed is doing its job, not a warning.
          tint: Commons.Color.accent
          value: strings.t("rpm").arg(root.fanRpm.map(function(n) { return I18n.formatNumber(n) }).join(" · "))
        }

        PlainText {
          width: parent.width
          visible: text !== ""
          wrapMode: Text.WordWrap
          // Also said in place of the controls, while there is no reading to offer them on.
          text: root.fanNotice !== "" ? strings.t(root.fanNotice)
            : root.fanWritable && root.temperature < 0 ? strings.t("fans.unguarded") : ""
          color: Commons.Color.urgent
          font.pixelSize: Style.font.bodySmall
        }

        // One control for all the fans while they are linked, else one each.
        Repeater {
          model: root.fanControllable ? (root.fanLinked ? 1 : root.fans.length) : 0

          Column {
            id: fanControl
            required property int index
            readonly property bool manual: root.fanManual[index] === true
            readonly property string number: I18n.formatNumber(index + 1)

            width: parent ? parent.width : 0
            spacing: Style.space(6)

            Item {
              width: parent.width
              height: Math.max(fanMode.implicitHeight, fanSwitch.implicitHeight)

              PlainText {
                id: fanMode
                anchors.left: parent.left
                anchors.right: fanSwitch.left
                anchors.rightMargin: Style.space(8)
                anchors.verticalCenter: parent.verticalCenter
                elide: Text.ElideRight
                text: !fanControl.manual
                  ? (root.fanLinked ? strings.t("fans.auto") : strings.t("fan.auto").arg(fanControl.number))
                  : root.fanLinked ? strings.t("fans.manual").arg(root.percent(fanSlider.liveValue))
                  : strings.t("fan.manual").arg(fanControl.number).arg(root.percent(fanSlider.liveValue))
                color: root.faintInk
                font.pixelSize: Style.font.bodySmall
              }
              ToggleSwitch {
                id: fanSwitch
                anchors.right: parent.right
                // Its hover ring sits outside the track; the track is what lines up with the edge.
                anchors.rightMargin: -cursorPad
                anchors.verticalCenter: parent.verticalCenter
                checked: fanControl.manual
                foreground: root.ink
                onToggled: root.setFanManual(fanControl.index, !fanControl.manual)
              }
            }

            PanelSlider {
              id: fanSlider
              width: parent.width
              visible: fanControl.manual
              bar: popupPalette
              trackColor: Util.alpha(root.ink, 0.1)
              fillColor: Commons.Color.accent
              knobColor: root.ink
              value: root.fanLevel[fanControl.index] || 0
              // Written on release: every write is a round trip to the fan controller.
              onReleased: function(level) { root.setFanLevel(fanControl.index, level) }
            }
          }
        }

        Item {
          width: parent.width
          height: Math.max(linkLabel.implicitHeight, linkSwitch.implicitHeight)
          visible: root.fanControllable && root.fans.length > 1

          PlainText {
            id: linkLabel
            anchors.left: parent.left
            anchors.right: linkSwitch.left
            anchors.rightMargin: Style.space(8)
            anchors.verticalCenter: parent.verticalCenter
            wrapMode: Text.WordWrap
            text: strings.t("fans.linked")
            color: root.faintInk
            font.pixelSize: Style.font.bodySmall
          }
          ToggleSwitch {
            id: linkSwitch
            anchors.right: parent.right
            anchors.rightMargin: -cursorPad
            anchors.verticalCenter: parent.verticalCenter
            checked: root.fanLinked
            foreground: root.ink
            onToggled: root.setFanLinked(!root.fanLinked)
          }
        }
      }

      Button {
        anchors.horizontalCenter: parent.horizontalCenter
        iconText: "\u{F018D}"
        text: strings.t("open.monitor")
        foreground: root.ink
        bordered: true
        onClicked: root.openMonitor()
      }
    }
  }
}
