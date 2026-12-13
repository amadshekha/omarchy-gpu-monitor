# GPU Monitor (`amad.gpu-monitor`)

An [Omarchy Linux ](https://omarchy.org) shell bar widget for tracking GPU utilization, temperature, VRAM, power, clocks, and active GPU workloads during AI model training, gaming, and other GPU-bound tasks.

How it will look on your screen:

<img width="564" height="468" alt="screenshot-2026-12-13_17-06-35" src="https://github.com/user-attachments/assets/7d99281b-bb6a-46c6-b748-6e672affe49e" />


<img width="418" height="441" alt="screenshot-2026-12-13_17-03-34" src="https://github.com/user-attachments/assets/b787a061-3af0-4509-bb2b-8b711b247eec" />

<img width="1920" height="1080" alt="screenshot-2026-12-13_17-02-17" src="https://github.com/user-attachments/assets/58ec5d46-825b-4f34-96e1-e72d070d39e3" />




## Features

- **Live Bar Readout**: Displays GPU utilization percentage and temperature (`󰢮 87% 73°C`), with optional VRAM percentage and vertical bar support.
- **Thermal Alerts**: Highlights the bar indicator in the theme's urgent color when temperature reaches the configured hot threshold (default `85°C`).
- **Detailed Popup Card**: Click the bar widget to view:
  - Per-GPU load & temperature bars, VRAM usage (`GB`), power draw (`W`), core clock (`MHz`), fan `%`, and P-state.
  - Real-time utilization sparkline history.
  - Active GPU compute (`Compute`, e.g. PyTorch/CUDA training) and graphics (`Graphics`, e.g. games) processes with PID, SM%, and VRAM usage.
  - Quick controls for manual refresh/probe, `°C` / `°F` toggle, and polling interval (`1s` / `2s` / `5s`).
- **Hybrid Laptop Battery Friendly**: Checks `/sys/class/drm/card*/device/power/runtime_status` before invoking `nvidia-smi`, so sleeping NVIDIA GPUs in `D3cold` stay asleep until a real workload wakes them.
- **Multi-Vendor & Multi-GPU**: Supports NVIDIA (`nvidia-smi`), AMD (`amdgpu` DRM/hwmon sysfs), and Intel integrated fallback (`gt_act_freq_mhz` sysfs).
- **Theme & i18n Native**: Built with `BarWidget`, `WidgetButton`, `PopupCard`, `Style`, `Color`, and `Translations`.

## Installation

Install directly from GitHub with the Omarchy CLI:

```bash
omarchy plugin add https://github.com/amadshekha/omarchy-gpu-monitor.git --enable
```

Or enable manually if already placed in `~/.config/omarchy/plugins/amad.gpu-monitor`:

```bash
omarchy plugin validate ~/.config/omarchy/plugins/amad.gpu-monitor
omarchy plugin enable amad.gpu-monitor
```

## Bar Interactions

- **Left click**: Open or close the telemetry popup card.
- **Right click**: Toggle temperature unit (`°C` / `°F`).
- **Middle click**: Force an immediate refresh / probe.

## Configuration

Configurable via `~/.config/omarchy/shell.json` or Omarchy plugin settings:

| Option | Default | Description |
| --- | --- | --- |
| `pollIntervalMs` | `2000` | Polling interval in milliseconds (`1000`, `2000`, `5000`) |
| `temperatureUnit` | `"C"` | `"C"` (Celsius) or `"F"` (Fahrenheit) |
| `warnTempC` | `75` | Warm temperature highlight threshold (°C) |
| `hotTempC` | `85` | Hot temperature urgent alert threshold (°C) |
| `showVramInBar` | `false` | Show VRAM percentage alongside load and temperature in the bar |
| `historySamples` | `40` | Number of sparkline samples retained per GPU (`20`–`120`) |

## Development & Testing

```bash
python3 tests/test_probe.py
node tests/test_model.mjs
omarchy plugin validate .
omarchy agent look plugin . --set demoScenario=active
```

## License

MIT — see [LICENSE](LICENSE).
