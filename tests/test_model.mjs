import assert from "node:assert/strict";
import fs from "node:fs";
import path from "node:path";
import vm from "node:vm";
import { fileURLToPath } from "node:url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const modelSource = fs
  .readFileSync(path.join(__dirname, "..", "Model.js"), "utf8")
  .replace(/^\.pragma\s+library\s*/m, "");

const ctx = vm.createContext({});
vm.runInContext(modelSource, ctx);

// Minimal Translations mock matching Commons.Translations.t().arg() behavior.
function makeString(str) {
  const s = new String(str);
  s.arg = function (val) {
    let idx = 1;
    let out = String(this);
    while (!out.includes("%" + idx) && idx < 10) idx++;
    return makeString(out.replace("%" + idx, String(val)));
  };
  return s;
}

const catalog = JSON.parse(
  fs.readFileSync(path.join(__dirname, "..", "i18n", "en.json"), "utf8")
);
const mockStrings = {
  t(key) {
    return makeString(catalog[key] ?? key);
  },
};

// 1. Markup neutralization regression tests for tooltip & untrusted names
{
  const payload = ctx.parseTelemetry(
    JSON.stringify({
      gpus: [
        {
          id: "nvidia:0",
          vendor: "nvidia",
          dedicated: true,
          name: '<img src="https://example.invalid/tracker">RTX 4050',
          sleeping: false,
          utilization: 84,
          vramUsedMiB: 4096,
          vramTotalMiB: 6144,
          temperatureC: 76,
        },
      ],
      processes: [
        {
          pid: 999,
          type: "C",
          smPercent: 80,
          memPercent: 50,
          command: '<script>alert(1)</script>python3',
        },
      ],
    }),
    {}
  );

  assert.equal(payload.gpus.length, 1);
  assert.ok(!payload.gpus[0].name.includes("<"));
  assert.ok(!payload.gpus[0].name.includes(">"));
  assert.ok(!payload.processes[0].command.includes("<"));
  assert.ok(!payload.processes[0].command.includes(">"));

  const tooltip = ctx.buildTooltip(payload.gpus[0], "C", true, mockStrings);
  assert.ok(!tooltip.includes("<"));
  assert.ok(!tooltip.includes(">"));
  assert.ok(tooltip.includes("84%"));
  assert.ok(tooltip.includes("76°C"));
}

// 2. Sleeping GPU keeps cached name & formats idle cleanly
{
  const first = ctx.parseTelemetry(
    JSON.stringify({
      gpus: [{ id: "nvidia:0", name: "NVIDIA GeForce RTX 4050 Laptop GPU", sleeping: false, utilization: 10, temperatureC: 45 }],
      processes: [],
    }),
    {}
  );
  const second = ctx.parseTelemetry(
    JSON.stringify({
      gpus: [{ id: "nvidia:0", name: "NVIDIA Discrete GPU", sleeping: true, utilization: 0, temperatureC: null }],
      processes: [],
    }),
    first.cachedNames
  );
  assert.equal(second.gpus[0].name, "NVIDIA GeForce RTX 4050 Laptop GPU");
  const label = ctx.barLabel(second.gpus[0], 0, "C", false, "Idle", "No GPU");
  assert.equal(label, "\u{F08AE} Idle");
}

// 3. Temperature conversion, severity thresholds, and multi-GPU selection
{
  assert.equal(ctx.formatTemp(75, "C"), "75°C");
  assert.equal(ctx.formatTemp(75, "F"), "167°F");
  assert.equal(ctx.tempSeverity(70, 75, 85), "cool");
  assert.equal(ctx.tempSeverity(75, 75, 85), "warm");
  assert.equal(ctx.tempSeverity(85, 75, 85), "hot");

  const primary = ctx.pickPrimaryGpu([
    { id: "intel:0", dedicated: false, sleeping: false, utilization: 20 },
    { id: "nvidia:0", dedicated: true, sleeping: false, utilization: 92, temperatureC: 86 },
  ]);
  assert.equal(primary.id, "nvidia:0");
  assert.equal(ctx.barLabel(primary, 1, "C", false, "Idle", "No GPU"), "\u{F08AE} 92% 86°C");
}

// 4. History ring buffer cap
{
  let hist = {};
  for (let i = 0; i < 50; i++) {
    hist = ctx.appendHistory(hist, [{ id: "nvidia:0", sleeping: false, utilization: i, temperatureC: 40 + i }], 20);
  }
  assert.equal(hist["nvidia:0"].load.length, 20);
  assert.equal(hist["nvidia:0"].load[19], 49);
}

console.log("All Model.js tests passed!");
