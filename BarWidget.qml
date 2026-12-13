import QtQuick
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Model.js" as Model

BarWidget {
  id: root
  moduleName: "amad.gpu-monitor"

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  // Configurable via shell.json or manifest defaults; demoScenario lets preview
  // tooling inspect active/hot/sleeping states without mutating hardware.
  property string demoScenario: ""
  property bool popupOpen: false
  property bool probePending: false
  property bool wakeRequested: false
  property var gpus: []
  property var processes: []
  property var cachedGpuNames: ({})
  property var historyByGpu: ({})

  property int overridePollIntervalMs: 0
  property string overrideTemperatureUnit: ""

  readonly property int pollIntervalMs: overridePollIntervalMs > 0
    ? overridePollIntervalMs
    : Math.max(500, Math.min(30000, Number(setting("pollIntervalMs", 2000)) || 2000))
  readonly property string temperatureUnit: overrideTemperatureUnit !== ""
    ? overrideTemperatureUnit
    : (setting("temperatureUnit", "C") === "F" ? "F" : "C")
  readonly property real warnTempC: Number(setting("warnTempC", 75)) || 75
  readonly property real hotTempC: Number(setting("hotTempC", 85)) || 85
  readonly property bool showVramInBar: setting("showVramInBar", false) === true
  readonly property int historySamples: Math.max(10, Math.min(120, Number(setting("historySamples", 40)) || 40))

  readonly property string probeScriptPath: decodeURIComponent(
    String(Qt.resolvedUrl("scripts/gpu-probe.py")).replace(/^file:\/\//, "")
  )

  readonly property var primaryGpu: Model.pickPrimaryGpu(gpus)
  readonly property int activeCount: Model.activeDedicatedCount(gpus)
  readonly property string tempSeverity: primaryGpu
    ? Model.tempSeverity(primaryGpu.temperatureC, warnTempC, hotTempC)
    : "none"
  readonly property bool isHot: tempSeverity === "hot"
  readonly property bool isSleeping: primaryGpu ? primaryGpu.sleeping === true : false

  readonly property string displayText: Model.barLabel(
    primaryGpu,
    activeCount,
    temperatureUnit,
    showVramInBar,
    strings.t("widget.idle"),
    strings.t("widget.unavailable"),
    Commons.I18n.formatNumber
  )
  readonly property var verticalLinesModel: Model.verticalLines(
    primaryGpu,
    temperatureUnit,
    strings.t("widget.idle"),
    strings.t("widget.unavailable"),
    Commons.I18n.formatNumber
  )

  readonly property bool opened: popupOpen
  function open() { popupOpen = true; refreshNow(false) }
  function close() { popupOpen = false }
  function toggle() {
    popupOpen = !popupOpen
    if (popupOpen) refreshNow(false)
  }

  function applyDemoIfSet() {
    if (!demoScenario) return false
    var payload = Model.demoPayload(demoScenario)
    if (!payload) return false
    gpus = payload.gpus
    processes = payload.processes
    historyByGpu = Model.appendHistory(historyByGpu, gpus, historySamples)
    return true
  }

  function refreshNow(forceWake) {
    if (applyDemoIfSet()) return
    if (forceWake) wakeRequested = true
    if (probeProc.running) {
      probePending = true
      return
    }
    var args = [probeScriptPath]
    if (popupOpen) args.push("--processes")
    if (wakeRequested) {
      args.push("--wake")
      wakeRequested = false
    }
    probeProc.command = args
    probeProc.running = true
  }

  function toggleTemperatureUnit() {
    var nextUnit = temperatureUnit === "F" ? "C" : "F"
    overrideTemperatureUnit = nextUnit
    persistSetting("temperatureUnit", nextUnit)
  }

  function cycleInterval() {
    var nextMs = pollIntervalMs <= 1000 ? 2000 : (pollIntervalMs <= 2000 ? 5000 : 1000)
    overridePollIntervalMs = nextMs
    persistSetting("pollIntervalMs", nextMs)
  }

  function persistSetting(key, value) {
    var entry = { id: root.moduleName }
    for (var k in root.settings) {
      if (k !== "id") entry[k] = root.settings[k]
    }
    entry[key] = value
    root.settings = entry
    if (root.bar && root.bar.shell && typeof root.bar.shell.updateEntryInline === "function") {
      root.bar.shell.updateEntryInline(root.moduleName, entry)
    }
  }

  function severityColor(severity, fallbackColor) {
    if (severity === "hot") return Commons.Color.urgent
    if (severity === "warm") return Commons.Color.warning
    return fallbackColor
  }

  onDemoScenarioChanged: applyDemoIfSet()

  Component.onCompleted: {
    if (!applyDemoIfSet()) refreshNow(false)
  }

  Translations {
    id: strings
    directory: Qt.resolvedUrl("i18n")
  }

  Process {
    id: probeProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        if (root.demoScenario !== "") return
        var result = Model.parseTelemetry(text, root.cachedGpuNames)
        if (result) {
          root.cachedGpuNames = result.cachedNames
          root.gpus = result.gpus
          root.processes = result.processes
          root.historyByGpu = Model.appendHistory(root.historyByGpu, result.gpus, root.historySamples)
        }
      }
    }
    stderr: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        if (text && text.trim() !== "") console.warn("amad.gpu-monitor:", text.trim())
      }
    }
    onExited: {
      if (root.probePending) {
        root.probePending = false
        Qt.callLater(function() { root.refreshNow(false) })
      }
    }
  }

  Timer {
    interval: root.pollIntervalMs
    running: root.demoScenario === ""
    repeat: true
    onTriggered: root.refreshNow(false)
  }

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: root.vertical ? "" : root.displayText
    labelVisible: !root.vertical
    hasVisualContent: root.vertical ? root.verticalLinesModel.length > 0 : root.displayText !== ""
    fixedHeight: root.vertical ? root.verticalLinesModel.length * Style.bar.iconSlot : -1
    active: root.isHot
    dimmed: root.isSleeping && !root.popupOpen
    horizontalMargin: 8.5
    verticalPadding: 6
    tooltipText: root.popupOpen ? "" : Model.buildTooltip(
      root.primaryGpu,
      root.temperatureUnit,
      root.showVramInBar,
      strings,
      Commons.I18n.formatNumber
    )

    onPressed: function(mouseButton) {
      if (mouseButton === Qt.RightButton) root.toggleTemperatureUnit()
      else if (mouseButton === Qt.MiddleButton) root.refreshNow(true)
      else root.toggle()
    }

    Column {
      visible: root.vertical
      anchors.fill: parent

      Repeater {
        model: root.verticalLinesModel

        OpticalGlyph {
          required property string modelData
          width: button.width
          height: Style.bar.iconSlot
          text: modelData
          fontFamily: button.fontFamily
          fontSize: modelData.length > 3 ? button.fontSize * 0.85 : button.fontSize
          color: root.isHot ? button.activeColor : button.foreground
        }
      }
    }
  }

  PopupCard {
    id: popup
    anchorItem: root
    bar: root.bar
    owner: root
    open: root.popupOpen
    contentWidth: popup.fittedContentWidth(Style.space(360))
    contentHeight: popup.fittedContentHeight(popupColumn.implicitHeight, Style.space(540))

    Column {
      id: popupColumn
      width: parent.width
      spacing: Style.space(10)

      // Header
      Row {
        width: parent.width
        spacing: Style.space(8)

        PlainText {
          id: headerIcon
          text: Model.GPU_GLYPH
          color: root.severityColor(root.tempSeverity, Commons.Color.accent)
          font.family: Style.font.family
          font.pixelSize: Style.font.iconLarge
          anchors.verticalCenter: parent.verticalCenter
        }

        Column {
          width: parent.width - headerIcon.implicitWidth - statusPill.implicitWidth - Style.space(16)
          anchors.verticalCenter: parent.verticalCenter
          spacing: Style.space(1)

          PlainText {
            width: parent.width
            text: strings.t("widget.title")
            color: Commons.Color.popups.text
            font.family: Style.font.family
            font.pixelSize: Style.font.title
            font.bold: true
            elide: Text.ElideRight
          }

          PlainText {
            width: parent.width
            text: root.gpus.length > 0
              ? strings.tn("popup.gpu.count", root.gpus.length).arg(Commons.I18n.formatNumber(root.gpus.length))
              : strings.t("popup.status.unavailable")
            color: Commons.Color.muted
            font.family: Style.font.family
            font.pixelSize: Style.font.caption
            elide: Text.ElideRight
          }
        }

        BorderSurface {
          id: statusPill
          anchors.verticalCenter: parent.verticalCenter
          implicitWidth: statusText.implicitWidth + Style.space(12)
          implicitHeight: statusText.implicitHeight + Style.space(6)
          radius: Style.cornerRadius
          color: "transparent"
          borderSpec: Border.controlSpec(
            "normal",
            root.isSleeping ? Commons.Color.muted : root.severityColor(root.tempSeverity, Commons.Color.popups.text),
            Commons.Color.accent
          )

          PlainText {
            id: statusText
            anchors.centerIn: parent
            text: !root.primaryGpu
              ? strings.t("popup.status.unavailable")
              : (root.primaryGpu.sleeping
                  ? strings.t("popup.status.sleeping")
                  : strings.t("popup.status.active"))
            color: root.isSleeping
              ? Commons.Color.muted
              : root.severityColor(root.tempSeverity, Commons.Color.popups.text)
            font.family: Style.font.family
            font.pixelSize: Style.font.caption
            font.bold: true
          }
        }
      }

      PanelSeparator {
        foreground: Commons.Color.popups.text
      }

      // GPU cards
      Repeater {
        model: root.gpus

        BorderSurface {
          required property var modelData
          readonly property var gpu: modelData
          readonly property var hist: root.historyByGpu[gpu.id] || { load: [], temp: [] }
          readonly property string gpuSeverity: Model.tempSeverity(gpu.temperatureC, root.warnTempC, root.hotTempC)
          readonly property color accentTint: root.severityColor(gpuSeverity, Commons.Color.accent)

          width: popupColumn.width
          implicitHeight: gpuCardCol.implicitHeight + Style.space(20)
          radius: Style.cornerRadius
          color: Qt.rgba(Commons.Color.popups.text.r, Commons.Color.popups.text.g, Commons.Color.popups.text.b, 0.04)
          borderSpec: Border.controlSpec("normal", Commons.Color.popups.text, Commons.Color.accent)

          Column {
            id: gpuCardCol
            anchors.fill: parent
            anchors.margins: Style.space(10)
            spacing: Style.space(8)

            // GPU name + P-state
            Row {
              width: parent.width
              spacing: Style.space(6)

              PlainText {
                width: parent.width - (pstateLabel.visible ? pstateLabel.implicitWidth + Style.space(6) : 0)
                text: gpu.name
                color: Commons.Color.popups.text
                font.family: Style.font.family
                font.pixelSize: Style.font.body
                font.bold: true
                elide: Text.ElideRight
                anchors.verticalCenter: parent.verticalCenter
              }

              PlainText {
                id: pstateLabel
                visible: gpu.pstate !== ""
                text: gpu.pstate
                color: Commons.Color.muted
                font.family: Style.font.family
                font.pixelSize: Style.font.caption
                font.bold: true
                anchors.verticalCenter: parent.verticalCenter
              }
            }

            // Sleeping message when D3cold
            PlainText {
              visible: gpu.sleeping
              width: parent.width
              wrapMode: Text.WordWrap
              text: strings.t("popup.processes.sleeping") + " " + strings.t("popup.sleepingHint")
              color: Commons.Color.muted
              font.family: Style.font.family
              font.pixelSize: Style.font.bodySmall
            }

            // Active telemetry
            Column {
              visible: !gpu.sleeping
              width: parent.width
              spacing: Style.space(8)

              // Load + Temperature headline row
              Row {
                width: parent.width
                spacing: Style.space(12)

                // Compute Load column
                Column {
                  width: (parent.width - Style.space(12)) / 2
                  spacing: Style.space(4)

                  Row {
                    width: parent.width
                    PlainText {
                      width: parent.width - loadVal.implicitWidth
                      text: strings.t("popup.metric.load")
                      color: Commons.Color.muted
                      font.family: Style.font.family
                      font.pixelSize: Style.font.caption
                    }
                    PlainText {
                      id: loadVal
                      text: gpu.utilization !== null
                        ? Commons.I18n.formatNumber(gpu.utilization, 0) + "%"
                        : "--"
                      color: Commons.Color.popups.text
                      font.family: Style.font.family
                      font.pixelSize: Style.font.body
                      font.bold: true
                    }
                  }

                  Rectangle {
                    width: parent.width
                    height: Style.space(6)
                    radius: height / 2
                    color: Qt.rgba(Commons.Color.popups.text.r, Commons.Color.popups.text.g, Commons.Color.popups.text.b, 0.12)

                    Rectangle {
                      width: gpu.utilization !== null ? Math.max(0, Math.min(parent.width, parent.width * (gpu.utilization / 100))) : 0
                      height: parent.height
                      radius: height / 2
                      color: Commons.Color.accent

                      Behavior on width {
                        NumberAnimation { duration: Style.duration(180); easing.type: Easing.OutCubic }
                      }
                    }
                  }
                }

                // Temperature column
                Column {
                  width: (parent.width - Style.space(12)) / 2
                  spacing: Style.space(4)

                  Row {
                    width: parent.width
                    PlainText {
                      width: parent.width - tempVal.implicitWidth
                      text: strings.t("popup.metric.temp")
                      color: Commons.Color.muted
                      font.family: Style.font.family
                      font.pixelSize: Style.font.caption
                    }
                    PlainText {
                      id: tempVal
                      text: Model.formatTemp(gpu.temperatureC, root.temperatureUnit, Commons.I18n.formatNumber)
                      color: accentTint
                      font.family: Style.font.family
                      font.pixelSize: Style.font.body
                      font.bold: true
                    }
                  }

                  Rectangle {
                    width: parent.width
                    height: Style.space(6)
                    radius: height / 2
                    color: Qt.rgba(Commons.Color.popups.text.r, Commons.Color.popups.text.g, Commons.Color.popups.text.b, 0.12)

                    Rectangle {
                      readonly property real tempRatio: gpu.temperatureC !== null
                        ? Math.max(0, Math.min(1, gpu.temperatureC / 100))
                        : 0
                      width: parent.width * tempRatio
                      height: parent.height
                      radius: height / 2
                      color: accentTint

                      Behavior on width {
                        NumberAnimation { duration: Style.duration(180); easing.type: Easing.OutCubic }
                      }
                    }
                  }
                }
              }

              // VRAM bar (if available)
              Column {
                visible: gpu.vramTotalMiB !== null && gpu.vramTotalMiB > 0
                width: parent.width
                spacing: Style.space(4)

                Row {
                  width: parent.width
                  PlainText {
                    width: parent.width - vramVal.implicitWidth
                    text: strings.t("popup.metric.vram")
                    color: Commons.Color.muted
                    font.family: Style.font.family
                    font.pixelSize: Style.font.caption
                  }
                  PlainText {
                    id: vramVal
                    text: Model.formatVram(gpu.vramUsedMiB, gpu.vramTotalMiB, Commons.I18n.formatNumber)
                    color: Commons.Color.popups.text
                    font.family: Style.font.family
                    font.pixelSize: Style.font.bodySmall
                    font.bold: true
                  }
                }

                Rectangle {
                  width: parent.width
                  height: Style.space(6)
                  radius: height / 2
                  color: Qt.rgba(Commons.Color.popups.text.r, Commons.Color.popups.text.g, Commons.Color.popups.text.b, 0.12)

                  Rectangle {
                    width: parent.width * (Model.vramPercent(gpu) / 100)
                    height: parent.height
                    radius: height / 2
                    color: Commons.Color.accent

                    Behavior on width {
                      NumberAnimation { duration: Style.duration(180); easing.type: Easing.OutCubic }
                    }
                  }
                }
              }

              // Sparkline history
              Column {
                visible: hist.load.length > 1
                width: parent.width
                spacing: Style.space(3)

                PlainText {
                  text: strings.t("popup.history")
                  color: Commons.Color.muted
                  font.family: Style.font.family
                  font.pixelSize: Style.font.caption
                }

                Sparkline {
                  width: parent.width
                  height: Style.space(34)
                  values: hist.load
                  minValue: 0
                  maxValue: 100
                  lineColor: Commons.Color.accent
                }
              }

              // Secondary metrics row: Power / Clock / Fan
              Row {
                width: parent.width
                spacing: Style.space(10)
                visible: gpu.powerW !== null || gpu.clockMHz !== null || gpu.fanPercent !== null

                PlainText {
                  visible: gpu.powerW !== null
                  text: strings.t("popup.metric.power") + ": "
                    + Commons.I18n.formatNumber(gpu.powerW || 0, 1)
                    + (gpu.powerLimitW !== null ? " / " + Commons.I18n.formatNumber(gpu.powerLimitW, 0) : "")
                    + " W"
                  color: Commons.Color.muted
                  font.family: Style.font.family
                  font.pixelSize: Style.font.caption
                }

                PlainText {
                  visible: gpu.clockMHz !== null
                  text: Commons.I18n.formatNumber(gpu.clockMHz || 0, 0) + " MHz"
                  color: Commons.Color.muted
                  font.family: Style.font.family
                  font.pixelSize: Style.font.caption
                }

                PlainText {
                  visible: gpu.fanPercent !== null
                  text: strings.t("popup.metric.fan") + ": " + Commons.I18n.formatNumber(gpu.fanPercent || 0, 0) + "%"
                  color: Commons.Color.muted
                  font.family: Style.font.family
                  font.pixelSize: Style.font.caption
                }
              }
            }
          }
        }
      }

      // Processes section
      Column {
        visible: root.primaryGpu !== null
        width: parent.width
        spacing: Style.space(6)

        PanelSectionHeader {
          width: parent.width
          foreground: Commons.Color.popups.text
          text: strings.t("popup.processes")
        }

        PlainText {
          visible: root.processes.length === 0
          width: parent.width
          wrapMode: Text.WordWrap
          text: root.isSleeping
            ? strings.t("popup.processes.sleeping")
            : strings.t("popup.processes.none")
          color: Commons.Color.muted
          font.family: Style.font.family
          font.pixelSize: Style.font.bodySmall
        }

        Repeater {
          model: root.processes

          Row {
            required property var modelData
            width: popupColumn.width
            spacing: Style.space(8)

            BorderSurface {
              id: procBadge
              anchors.verticalCenter: parent.verticalCenter
              implicitWidth: procBadgeText.implicitWidth + Style.space(8)
              implicitHeight: procBadgeText.implicitHeight + Style.space(2)
              radius: Style.cornerRadius
              color: Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.14)
              borderSpec: Border.controlSpec("normal", Commons.Color.accent, Commons.Color.accent)

              PlainText {
                id: procBadgeText
                anchors.centerIn: parent
                text: modelData.type === "C"
                  ? strings.t("popup.process.compute")
                  : (modelData.type === "C+G"
                      ? strings.t("popup.process.both")
                      : strings.t("popup.process.graphics"))
                color: Commons.Color.popups.text
                font.family: Style.font.family
                font.pixelSize: Style.font.caption
              }
            }

            PlainText {
              anchors.verticalCenter: parent.verticalCenter
              width: parent.width - procBadge.implicitWidth - procStats.implicitWidth - Style.space(16)
              text: modelData.command + " (" + modelData.pid + ")"
              color: Commons.Color.popups.text
              font.family: Style.font.family
              font.pixelSize: Style.font.bodySmall
              elide: Text.ElideRight
            }

            PlainText {
              id: procStats
              anchors.verticalCenter: parent.verticalCenter
              text: modelData.vramMiB !== null
                ? Commons.I18n.formatNumber(modelData.smPercent, 0) + "% \u00B7 "
                  + Commons.I18n.formatNumber(modelData.vramMiB / 1024, 1) + " GB"
                : Commons.I18n.formatNumber(modelData.smPercent, 0) + "% SM"
              color: Commons.Color.muted
              font.family: Style.font.family
              font.pixelSize: Style.font.caption
            }
          }
        }
      }

      PanelSeparator {
        foreground: Commons.Color.popups.text
      }

      // Footer controls
      Row {
        width: parent.width
        spacing: Style.space(6)

        Button {
          bordered: true
          foreground: Commons.Color.popups.text
          fontSize: Style.font.bodySmall
          text: root.isSleeping ? strings.t("popup.action.wake") : strings.t("popup.action.refresh")
          onClicked: root.refreshNow(root.isSleeping)
        }

        Button {
          bordered: true
          foreground: Commons.Color.popups.text
          fontSize: Style.font.bodySmall
          text: strings.t("popup.action.unit").arg(root.temperatureUnit)
          onClicked: root.toggleTemperatureUnit()
        }

        Button {
          bordered: true
          foreground: Commons.Color.popups.text
          fontSize: Style.font.bodySmall
          text: strings.t("popup.action.interval").arg(Commons.I18n.formatNumber(root.pollIntervalMs / 1000, 0))
          onClicked: root.cycleInterval()
        }
      }
    }
  }
}
