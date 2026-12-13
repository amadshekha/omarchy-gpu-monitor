import QtQuick

Item {
  id: root

  property var values: []
  property real minValue: 0
  property real maxValue: 100
  property color lineColor: "#ffffff"
  property color fillColor: Qt.rgba(lineColor.r, lineColor.g, lineColor.b, 0.18)
  property color guideColor: Qt.rgba(lineColor.r, lineColor.g, lineColor.b, 0.12)

  onValuesChanged: canvas.requestPaint()
  onLineColorChanged: canvas.requestPaint()
  onFillColorChanged: canvas.requestPaint()
  onWidthChanged: canvas.requestPaint()
  onHeightChanged: canvas.requestPaint()

  Canvas {
    id: canvas
    anchors.fill: parent
    antialiasing: true

    onPaint: {
      var ctx = getContext("2d")
      var w = width
      var h = height
      ctx.clearRect(0, 0, w, h)
      if (w <= 2 || h <= 2) return

      // Subtle mid and base guide lines.
      ctx.strokeStyle = root.guideColor
      ctx.lineWidth = 1
      ctx.beginPath()
      ctx.moveTo(0, Math.round(h * 0.5) + 0.5)
      ctx.lineTo(w, Math.round(h * 0.5) + 0.5)
      ctx.moveTo(0, h - 0.5)
      ctx.lineTo(w, h - 0.5)
      ctx.stroke()

      var pts = root.values || []
      if (pts.length === 0) return

      var span = Math.max(1, root.maxValue - root.minValue)
      var padTop = 2
      var padBottom = 2
      var usableH = Math.max(2, h - padTop - padBottom)
      var count = pts.length

      function xAt(idx) {
        if (count === 1) return w
        return (idx / (count - 1)) * w
      }

      function yAt(val) {
        var norm = Math.max(0, Math.min(1, (Number(val) - root.minValue) / span))
        return padTop + usableH * (1 - norm)
      }

      if (count === 1) {
        var singleY = yAt(pts[0])
        ctx.strokeStyle = root.lineColor
        ctx.lineWidth = 1.5
        ctx.beginPath()
        ctx.moveTo(0, singleY)
        ctx.lineTo(w, singleY)
        ctx.stroke()
        return
      }

      ctx.beginPath()
      ctx.moveTo(xAt(0), h)
      for (var i = 0; i < count; i++) {
        ctx.lineTo(xAt(i), yAt(pts[i]))
      }
      ctx.lineTo(xAt(count - 1), h)
      ctx.closePath()
      ctx.fillStyle = root.fillColor
      ctx.fill()

      ctx.beginPath()
      ctx.moveTo(xAt(0), yAt(pts[0]))
      for (var j = 1; j < count; j++) {
        ctx.lineTo(xAt(j), yAt(pts[j]))
      }
      ctx.strokeStyle = root.lineColor
      ctx.lineWidth = 1.5
      ctx.lineJoin = "round"
      ctx.lineCap = "round"
      ctx.stroke()
    }
  }
}
