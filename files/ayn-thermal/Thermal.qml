import QtQuick
import Quickshell
import Quickshell.Io
import qs.Ui
import qs.Commons

// CPU/GPU thermal readout for ayn (ASUS Z890 AYW, GTX 1070 + Thermalright
// cooler). Data comes from ./thermals.sh: hwmon (coretemp, nct6799) and
// nvidia-smi. Nothing here needs root: those sysfs nodes are world-readable
// and nvidia-smi is unprivileged.
BarWidget {
  id: root
  moduleName: "ayn.thermal"

  readonly property string scriptPath: Qt.resolvedUrl("thermals.sh").toString().replace(/^file:\/\//, "")
  readonly property bool showFan: setting("showFan", true)

  property string cpu: "?"
  property string gpu: "?"
  property int fanMax: 0
  property string fans: ""
  property string pwr: "?"
  property string util: "?"
  property string vram: "?"

  function refresh() { if (!proc.running) proc.running = true }

  function parse(line) {
    var parts = String(line).trim().split(/\s+/)
    for (var i = 0; i < parts.length; i++) {
      var kv = parts[i].split("=")
      if (kv.length < 2) continue
      var v = kv.slice(1).join("=")
      if (kv[0] === "cpu") root.cpu = v
      else if (kv[0] === "gpu") root.gpu = v
      else if (kv[0] === "fanmax") root.fanMax = parseInt(v) || 0
      else if (kv[0] === "fans") root.fans = v
      else if (kv[0] === "pwr") root.pwr = v
      else if (kv[0] === "util") root.util = v
      else if (kv[0] === "vram") root.vram = v
    }
  }

  readonly property string summary: {
    var s = root.cpu + "\u00b0 " + root.gpu + "\u00b0"
    if (root.showFan && root.fanMax > 0) s += "  " + root.fanMax + "rpm"
    return s
  }

  readonly property string detail: "CPU " + root.cpu + "\u00b0C  GPU " + root.gpu + "\u00b0C  "
    + root.util + "%  " + root.pwr + " W  " + root.vram + " MiB -- fans: "
    + (root.fans !== "" ? root.fans : "none")

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  Process {
    id: proc
    command: ["/bin/sh", root.scriptPath]
    stdout: SplitParser {
      onRead: function(line) { if (line) root.parse(line) }
    }
  }

  Timer {
    interval: 2000
    running: true
    repeat: true
    triggeredOnStart: true
    onTriggered: root.refresh()
  }

  BarIconButton {
    id: button
    width: root.width
    height: root.height
    bar: root.bar
    text: ""
    labelText: root.summary
    tooltipText: root.detail
    onPressed: function(b) { root.refresh() }
  }
}
