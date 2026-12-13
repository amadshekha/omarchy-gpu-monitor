.pragma library

var MAX_GPUS = 16
var MAX_PROCESSES = 12
var MAX_TEXT_LEN = 96
var GPU_GLYPH = "\u{F08AE}"

function sanitizeText(value, maxLen, fallback) {
  var limit = maxLen > 0 ? maxLen : MAX_TEXT_LEN
  var text = String(value === undefined || value === null ? "" : value)
  text = text.replace(/[\x00-\x1f\x7f]/g, " ")
  text = text.replace(/</g, "\u2039").replace(/>/g, "\u203A")
  text = text.replace(/\s+/g, " ").replace(/^\s+|\s+$/g, "")
  if (!text) return fallback !== undefined ? fallback : ""
  if (text.length > limit) text = text.slice(0, limit - 1) + "\u2026"
  return text
}

function clampNumber(value, minVal, maxVal) {
  if (value === null || value === undefined || value === "") return null
  var n = Number(value)
  if (!isFinite(n)) return null
  if (n < minVal) return minVal
  if (n > maxVal) return maxVal
  return n
}

function normalizeGpu(raw, index, cachedNames) {
  if (!raw || typeof raw !== "object") return null
  var id = sanitizeText(raw.id, 32, "gpu:" + index)
  var vendor = sanitizeText(raw.vendor, 16, "unknown").toLowerCase()
  var sleeping = !!raw.sleeping
  var rawName = sanitizeText(raw.name, 64, "GPU")
  var cached = cachedNames && cachedNames[id] ? sanitizeText(cachedNames[id], 64, "") : ""
  var name = sleeping && rawName === "NVIDIA Discrete GPU" && cached ? cached : rawName

  return {
    id: id,
    index: typeof raw.index === "number" && isFinite(raw.index) ? Math.round(raw.index) : index,
    vendor: vendor,
    dedicated: raw.dedicated !== false,
    name: name,
    sleeping: sleeping,
    utilization: sleeping ? 0 : clampNumber(raw.utilization, 0, 100),
    memoryUtilization: sleeping ? null : clampNumber(raw.memoryUtilization, 0, 100),
    vramUsedMiB: sleeping ? null : clampNumber(raw.vramUsedMiB, 0, 1048576),
    vramTotalMiB: sleeping ? null : clampNumber(raw.vramTotalMiB, 0, 1048576),
    temperatureC: sleeping ? null : clampNumber(raw.temperatureC, -20, 150),
    powerW: sleeping ? null : clampNumber(raw.powerW, 0, 2000),
    powerLimitW: sleeping ? null : clampNumber(raw.powerLimitW, 0, 2000),
    clockMHz: sleeping ? null : clampNumber(raw.clockMHz, 0, 10000),
    pstate: sanitizeText(raw.pstate, 16, ""),
    fanPercent: sleeping ? null : clampNumber(raw.fanPercent, 0, 100)
  }
}

function normalizeProcess(raw) {
  if (!raw || typeof raw !== "object") return null
  var pid = Number(raw.pid)
  if (!isFinite(pid) || pid <= 0) return null
  var procType = String(raw.type || "G")
  if (procType !== "C" && procType !== "G" && procType !== "C+G") procType = "G"
  return {
    gpuIndex: typeof raw.gpuIndex === "number" && isFinite(raw.gpuIndex) ? Math.round(raw.gpuIndex) : 0,
    pid: Math.round(pid),
    type: procType,
    smPercent: clampNumber(raw.smPercent, 0, 100) || 0,
    memPercent: clampNumber(raw.memPercent, 0, 100) || 0,
    encPercent: clampNumber(raw.encPercent, 0, 100) || 0,
    decPercent: clampNumber(raw.decPercent, 0, 100) || 0,
    vramMiB: clampNumber(raw.vramMiB, 0, 1048576),
    command: sanitizeText(raw.command, 48, "process")
  }
}

function parseTelemetry(rawText, cachedNames) {
  var parsed
  try {
    parsed = typeof rawText === "string" ? JSON.parse(rawText || "{}") : rawText
  } catch (e) {
    return null
  }
  if (!parsed || typeof parsed !== "object") return null

  var nextCached = {}
  if (cachedNames && typeof cachedNames === "object") {
    for (var key in cachedNames) nextCached[key] = cachedNames[key]
  }

  var gpusOut = []
  var rawGpus = Array.isArray(parsed.gpus) ? parsed.gpus : []
  for (var i = 0; i < rawGpus.length && gpusOut.length < MAX_GPUS; i++) {
    var gpu = normalizeGpu(rawGpus[i], i, nextCached)
    if (!gpu) continue
    if (!gpu.sleeping && gpu.name && gpu.name !== "NVIDIA Discrete GPU") {
      nextCached[gpu.id] = gpu.name
    }
    gpusOut.push(gpu)
  }

  var procsOut = []
  var rawProcs = Array.isArray(parsed.processes) ? parsed.processes : []
  for (var j = 0; j < rawProcs.length && procsOut.length < MAX_PROCESSES; j++) {
    var proc = normalizeProcess(rawProcs[j])
    if (proc) procsOut.push(proc)
  }

  return {
    gpus: gpusOut,
    processes: procsOut,
    cachedNames: nextCached
  }
}

function pickPrimaryGpu(gpus) {
  if (!gpus || gpus.length === 0) return null
  var bestActive = null
  var bestSleeping = null
  for (var i = 0; i < gpus.length; i++) {
    var g = gpus[i]
    if (!g) continue
    if (!g.sleeping) {
      if (!bestActive) {
        bestActive = g
      } else if (g.dedicated && !bestActive.dedicated) {
        bestActive = g
      } else if (g.dedicated === bestActive.dedicated) {
        var gLoad = g.utilization !== null ? g.utilization : -1
        var bLoad = bestActive.utilization !== null ? bestActive.utilization : -1
        if (gLoad > bLoad) bestActive = g
      }
    } else if (!bestSleeping && g.dedicated) {
      bestSleeping = g
    }
  }
  return bestActive || bestSleeping || gpus[0]
}

function activeDedicatedCount(gpus) {
  if (!gpus || gpus.length === 0) return 0
  var count = 0
  for (var i = 0; i < gpus.length; i++) {
    if (gpus[i] && gpus[i].dedicated && !gpus[i].sleeping) count++
  }
  return count
}

function displayTemperature(tempC, unit) {
  if (tempC === null || tempC === undefined || !isFinite(Number(tempC))) return null
  var c = Number(tempC)
  return unit === "F" ? (c * 9 / 5) + 32 : c
}

function formatNum(value, decimals, formatFn) {
  var dec = decimals > 0 ? decimals : 0
  if (typeof formatFn === "function") return formatFn(value, dec)
  return dec > 0 ? Number(value).toFixed(dec) : String(Math.round(Number(value)))
}

function formatTemp(tempC, unit, formatFn) {
  var val = displayTemperature(tempC, unit)
  if (val === null) return "--"
  var suffix = unit === "F" ? "\u00B0F" : "\u00B0C"
  return formatNum(val, 0, formatFn) + suffix
}

function formatTempShort(tempC, unit, formatFn) {
  var val = displayTemperature(tempC, unit)
  if (val === null) return "--"
  return formatNum(val, 0, formatFn) + "\u00B0"
}

function formatVram(usedMiB, totalMiB, formatFn) {
  if (usedMiB === null || totalMiB === null || totalMiB <= 0) return "--"
  var usedGiB = usedMiB / 1024.0
  var totalGiB = totalMiB / 1024.0
  var dec = totalGiB >= 10 ? 1 : 1
  return formatNum(usedGiB, dec, formatFn) + " / " + formatNum(totalGiB, dec, formatFn) + " GB"
}

function vramPercent(gpu) {
  if (!gpu || gpu.vramUsedMiB === null || gpu.vramTotalMiB === null || gpu.vramTotalMiB <= 0) {
    return gpu && gpu.memoryUtilization !== null ? gpu.memoryUtilization : 0
  }
  return Math.max(0, Math.min(100, (gpu.vramUsedMiB / gpu.vramTotalMiB) * 100))
}

function tempSeverity(tempC, warnTempC, hotTempC) {
  if (tempC === null || tempC === undefined || !isFinite(Number(tempC))) return "none"
  var t = Number(tempC)
  var warn = isFinite(Number(warnTempC)) ? Number(warnTempC) : 75
  var hot = isFinite(Number(hotTempC)) ? Number(hotTempC) : 85
  if (t >= hot) return "hot"
  if (t >= warn) return "warm"
  return "cool"
}

function barLabel(primary, activeCount, unit, showVram, idleText, unavailableText, formatFn) {
  if (!primary) return GPU_GLYPH + " " + unavailableText
  if (primary.sleeping) return GPU_GLYPH + " " + idleText

  var parts = [GPU_GLYPH]
  if (activeCount > 1) parts.push(formatNum(activeCount, 0, formatFn) + "\u00D7")
  if (primary.utilization !== null) {
    parts.push(formatNum(primary.utilization, 0, formatFn) + "%")
  }
  if (showVram && primary.vramTotalMiB !== null && primary.vramTotalMiB > 0) {
    parts.push(formatNum(vramPercent(primary), 0, formatFn) + "%M")
  }
  if (primary.temperatureC !== null) {
    parts.push(formatTemp(primary.temperatureC, unit, formatFn))
  }
  return parts.join(" ")
}

function verticalLines(primary, unit, idleText, unavailableText, formatFn) {
  if (!primary) return [GPU_GLYPH, "--"]
  if (primary.sleeping) return [GPU_GLYPH, idleText]
  var lines = [GPU_GLYPH]
  if (primary.utilization !== null) lines.push(formatNum(primary.utilization, 0, formatFn) + "%")
  if (primary.temperatureC !== null) lines.push(formatTempShort(primary.temperatureC, unit, formatFn))
  return lines
}

function appendHistory(historyMap, gpus, maxSamples) {
  var limit = Math.max(10, Math.min(120, Number(maxSamples) || 40))
  var next = {}
  if (historyMap && typeof historyMap === "object") {
    for (var key in historyMap) {
      next[key] = historyMap[key]
    }
  }
  if (!gpus) return next
  for (var i = 0; i < gpus.length; i++) {
    var g = gpus[i]
    if (!g) continue
    var prev = next[g.id] || { load: [], temp: [] }
    var nextLoad = prev.load.slice()
    var nextTemp = prev.temp.slice()
    nextLoad.push(g.sleeping ? 0 : (g.utilization !== null ? g.utilization : 0))
    nextTemp.push(g.sleeping ? 0 : (g.temperatureC !== null ? g.temperatureC : 0))
    if (nextLoad.length > limit) nextLoad = nextLoad.slice(nextLoad.length - limit)
    if (nextTemp.length > limit) nextTemp = nextTemp.slice(nextTemp.length - limit)
    next[g.id] = { load: nextLoad, temp: nextTemp }
  }
  return next
}

function buildTooltip(primary, unit, showVram, strings, formatFn) {
  if (!primary) return sanitizeText(strings.t("widget.tooltip.unavailable"), 160, "")
  var name = sanitizeText(primary.name, 48, "GPU")
  if (primary.sleeping) {
    return sanitizeText(strings.t("widget.tooltip.sleeping").arg(name), 160, "")
  }
  var loadStr = primary.utilization !== null ? formatNum(primary.utilization, 0, formatFn) : "--"
  var tempStr = formatTemp(primary.temperatureC, unit, formatFn)
  if (showVram && primary.vramTotalMiB !== null && primary.vramTotalMiB > 0) {
    var vramStr = formatVram(primary.vramUsedMiB, primary.vramTotalMiB, formatFn)
    return sanitizeText(
      strings.t("widget.tooltip.activeWithVram").arg(name).arg(loadStr).arg(vramStr).arg(tempStr),
      180,
      ""
    )
  }
  return sanitizeText(
    strings.t("widget.tooltip.active").arg(name).arg(loadStr).arg(tempStr),
    180,
    ""
  )
}

function demoPayload(scenario) {
  if (scenario === "active") {
    return {
      gpus: [
        {
          id: "nvidia:0",
          index: 0,
          vendor: "nvidia",
          dedicated: true,
          name: "NVIDIA GeForce RTX 4050 Laptop GPU",
          sleeping: false,
          utilization: 87,
          memoryUtilization: 78,
          vramUsedMiB: 4812,
          vramTotalMiB: 6141,
          temperatureC: 73,
          powerW: 78.4,
          powerLimitW: 115,
          clockMHz: 2310,
          pstate: "P0",
          fanPercent: 64
        }
      ],
      processes: [
        { gpuIndex: 0, pid: 41820, type: "C", smPercent: 79, memPercent: 68, vramMiB: 4120, command: "python3" },
        { gpuIndex: 0, pid: 29104, type: "G", smPercent: 8, memPercent: 10, vramMiB: 420, command: "Hyprland" }
      ]
    }
  }
  if (scenario === "hot") {
    return {
      gpus: [
        {
          id: "nvidia:0",
          index: 0,
          vendor: "nvidia",
          dedicated: true,
          name: "NVIDIA GeForce RTX 4050 Laptop GPU",
          sleeping: false,
          utilization: 99,
          memoryUtilization: 94,
          vramUsedMiB: 5820,
          vramTotalMiB: 6141,
          temperatureC: 88,
          powerW: 112.6,
          powerLimitW: 115,
          clockMHz: 2490,
          pstate: "P0",
          fanPercent: 95
        }
      ],
      processes: [
        { gpuIndex: 0, pid: 55102, type: "C", smPercent: 98, memPercent: 92, vramMiB: 5510, command: "torchrun" }
      ]
    }
  }
  if (scenario === "sleeping") {
    return {
      gpus: [
        {
          id: "nvidia:0",
          index: 0,
          vendor: "nvidia",
          dedicated: true,
          name: "NVIDIA GeForce RTX 4050 Laptop GPU",
          sleeping: true,
          utilization: 0,
          memoryUtilization: null,
          vramUsedMiB: null,
          vramTotalMiB: null,
          temperatureC: null,
          powerW: null,
          powerLimitW: null,
          clockMHz: null,
          pstate: "D3cold",
          fanPercent: null
        }
      ],
      processes: []
    }
  }
  return null
}
