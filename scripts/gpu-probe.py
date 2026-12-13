#!/usr/bin/env python3
"""Low-overhead GPU telemetry probe for Omarchy GPU Monitor.

Supports:
  - NVIDIA GPUs via nvidia-smi (respecting D3cold runtime_status so hybrid
    laptops are never woken from sleep just to poll).
  - AMD GPUs via DRM/hwmon sysfs (gpu_busy_percent, VRAM, temp, power, clock).
  - Intel GPUs via DRM sysfs (gt_act_freq_mhz) as fallback when no dGPU exists.
"""

from __future__ import annotations

import glob
import json
import os
import re
import shutil
import subprocess
import sys
from typing import Any

MAX_GPUS = 16
MAX_PROCESSES = 12
MAX_NAME_LEN = 96
CMD_TIMEOUT_S = 2.5


def read_text(path: str) -> str:
    try:
        with open(path, "r", encoding="utf-8", errors="replace") as handle:
            return handle.read().strip()
    except OSError:
        return ""


def parse_float(value: str) -> float | None:
    text = (value or "").strip()
    if not text or text in {"-", "[N/A]", "N/A", "[Not Supported]", "Not Supported"}:
        return None
    try:
        num = float(text)
    except ValueError:
        return None
    if num != num:  # NaN check
        return None
    return num


def sanitize_label(value: str, fallback: str = "Unknown") -> str:
    cleaned = re.sub(r"[\x00-\x1f\x7f<>]", "", (value or "")).strip()
    if not cleaned:
        return fallback
    return cleaned[:MAX_NAME_LEN]


def discover_drm_devices(drm_root: str = "/sys/class/drm") -> list[dict[str, Any]]:
    devices: list[dict[str, Any]] = []
    seen_slots: set[str] = set()
    for card_path in sorted(glob.glob(os.path.join(drm_root, "card[0-9]*"))):
        base = os.path.basename(card_path)
        if "-" in base:
            continue
        dev_dir = os.path.join(card_path, "device")
        if not os.path.isdir(dev_dir):
            continue
        vendor = read_text(os.path.join(dev_dir, "vendor")).lower()
        device_id = read_text(os.path.join(dev_dir, "device")).lower()
        uevent = read_text(os.path.join(dev_dir, "uevent"))
        slot_match = re.search(r"^PCI_SLOT_NAME=(.+)$", uevent, re.MULTILINE)
        slot = slot_match.group(1).strip() if slot_match else os.path.realpath(dev_dir)
        if slot in seen_slots:
            continue
        seen_slots.add(slot)
        runtime_status = read_text(os.path.join(dev_dir, "power", "runtime_status")).lower()
        power_state = read_text(os.path.join(dev_dir, "power_state"))
        devices.append(
            {
                "card": base,
                "card_path": card_path,
                "dev_dir": dev_dir,
                "vendor": vendor,
                "device_id": device_id,
                "slot": slot,
                "runtime_status": runtime_status,
                "power_state": power_state,
            }
        )
    return devices[:MAX_GPUS]


def parse_nvidia_smi_gpus(raw: str) -> list[dict[str, Any]]:
    gpus: list[dict[str, Any]] = []
    for line in (raw or "").splitlines():
        line = line.strip()
        if not line:
            continue
        parts = [part.strip() for part in line.split(",")]
        if len(parts) < 11:
            continue
        idx = int(parse_float(parts[0]) or len(gpus))
        name = sanitize_label(parts[1], "NVIDIA GPU")
        util_gpu = parse_float(parts[2])
        util_mem = parse_float(parts[3])
        mem_used = parse_float(parts[4])
        mem_total = parse_float(parts[5])
        temp_c = parse_float(parts[6])
        power_w = parse_float(parts[7])
        power_limit_w = parse_float(parts[8])
        clock_mhz = parse_float(parts[9])
        pstate = sanitize_label(parts[10], "") if parts[10] not in {"[N/A]", "N/A"} else ""
        fan_pct = parse_float(parts[11]) if len(parts) > 11 else None
        gpus.append(
            {
                "id": f"nvidia:{idx}",
                "index": idx,
                "vendor": "nvidia",
                "dedicated": True,
                "name": name,
                "sleeping": False,
                "utilization": round(max(0.0, min(100.0, util_gpu)), 1) if util_gpu is not None else None,
                "memoryUtilization": round(max(0.0, min(100.0, util_mem)), 1) if util_mem is not None else None,
                "vramUsedMiB": round(max(0.0, mem_used), 1) if mem_used is not None else None,
                "vramTotalMiB": round(max(0.0, mem_total), 1) if mem_total is not None else None,
                "temperatureC": round(temp_c, 1) if temp_c is not None else None,
                "powerW": round(max(0.0, power_w), 1) if power_w is not None else None,
                "powerLimitW": round(max(0.0, power_limit_w), 1) if power_limit_w is not None else None,
                "clockMHz": int(round(clock_mhz)) if clock_mhz is not None else None,
                "pstate": pstate,
                "fanPercent": round(max(0.0, min(100.0, fan_pct)), 0) if fan_pct is not None else None,
            }
        )
        if len(gpus) >= MAX_GPUS:
            break
    return gpus


def parse_nvidia_pmon(raw: str) -> list[dict[str, Any]]:
    procs: list[dict[str, Any]] = []
    for line in (raw or "").splitlines():
        stripped = line.strip()
        if not stripped or stripped.startswith("#"):
            continue
        cols = stripped.split()
        if len(cols) < 10:
            continue
        gpu_idx = parse_float(cols[0])
        pid = parse_float(cols[1])
        proc_type = cols[2]
        sm_pct = parse_float(cols[3])
        mem_pct = parse_float(cols[4])
        enc_pct = parse_float(cols[5])
        dec_pct = parse_float(cols[6])
        cmd = sanitize_label(" ".join(cols[9:]), "")
        if pid is None or not cmd or cmd == "-":
            continue
        procs.append(
            {
                "gpuIndex": int(gpu_idx) if gpu_idx is not None else 0,
                "pid": int(pid),
                "type": proc_type if proc_type in {"C", "G", "C+G"} else "G",
                "smPercent": int(round(sm_pct)) if sm_pct is not None else 0,
                "memPercent": int(round(mem_pct)) if mem_pct is not None else 0,
                "encPercent": int(round(enc_pct)) if enc_pct is not None else 0,
                "decPercent": int(round(dec_pct)) if dec_pct is not None else 0,
                "vramMiB": None,
                "command": os.path.basename(cmd)[:MAX_NAME_LEN],
            }
        )
    procs.sort(key=lambda p: (p["smPercent"] + p["memPercent"], p["pid"]), reverse=True)
    return procs[:MAX_PROCESSES]


def parse_nvidia_compute_apps(raw: str) -> dict[int, float]:
    vram_by_pid: dict[int, float] = {}
    for line in (raw or "").splitlines():
        stripped = line.strip()
        if not stripped:
            continue
        parts = [part.strip() for part in stripped.split(",")]
        if len(parts) < 3:
            continue
        pid = parse_float(parts[0])
        mem = parse_float(parts[2])
        if pid is not None and mem is not None:
            vram_by_pid[int(pid)] = round(max(0.0, mem), 1)
    return vram_by_pid


def run_cmd(args: list[str]) -> str | None:
    try:
        proc = subprocess.run(
            args,
            capture_output=True,
            text=True,
            timeout=CMD_TIMEOUT_S,
            check=False,
        )
    except (OSError, subprocess.TimeoutExpired):
        return None
    if proc.returncode != 0:
        return None
    return proc.stdout


def probe_amd_drm(dev: dict[str, Any], index: int) -> dict[str, Any] | None:
    dev_dir = dev["dev_dir"]
    if dev["runtime_status"] == "suspended":
        return {
            "id": f"amd:{index}",
            "index": index,
            "vendor": "amd",
            "dedicated": True,
            "name": f"AMD GPU ({dev['card']})",
            "sleeping": True,
            "utilization": 0.0,
            "memoryUtilization": None,
            "vramUsedMiB": None,
            "vramTotalMiB": None,
            "temperatureC": None,
            "powerW": None,
            "powerLimitW": None,
            "clockMHz": None,
            "pstate": "D3cold",
            "fanPercent": None,
        }

    util = parse_float(read_text(os.path.join(dev_dir, "gpu_busy_percent")))
    vram_used_b = parse_float(read_text(os.path.join(dev_dir, "mem_info_vram_used")))
    vram_total_b = parse_float(read_text(os.path.join(dev_dir, "mem_info_vram_total")))

    temp_c = None
    power_w = None
    power_cap_w = None
    clock_mhz = None
    fan_pct = None

    for hwmon_dir in sorted(glob.glob(os.path.join(dev_dir, "hwmon", "hwmon*"))):
        if temp_c is None:
            t = parse_float(read_text(os.path.join(hwmon_dir, "temp1_input")))
            if t is not None:
                temp_c = round(t / 1000.0, 1)
        if power_w is None:
            p = parse_float(read_text(os.path.join(hwmon_dir, "power1_average")))
            if p is None:
                p = parse_float(read_text(os.path.join(hwmon_dir, "power1_input")))
            if p is not None:
                power_w = round(p / 1_000_000.0, 1)
        if power_cap_w is None:
            cap = parse_float(read_text(os.path.join(hwmon_dir, "power1_cap")))
            if cap is not None:
                power_cap_w = round(cap / 1_000_000.0, 1)
        if clock_mhz is None:
            freq = parse_float(read_text(os.path.join(hwmon_dir, "freq1_input")))
            if freq is not None:
                clock_mhz = int(round(freq / 1_000_000.0))
        if fan_pct is None:
            pwm = parse_float(read_text(os.path.join(hwmon_dir, "pwm1")))
            pwm_max = parse_float(read_text(os.path.join(hwmon_dir, "pwm1_max"))) or 255.0
            if pwm is not None and pwm_max > 0:
                fan_pct = round(max(0.0, min(100.0, (pwm / pwm_max) * 100.0)), 0)

    vram_used_mib = round(vram_used_b / (1024 * 1024), 1) if vram_used_b is not None else None
    vram_total_mib = round(vram_total_b / (1024 * 1024), 1) if vram_total_b is not None else None
    mem_util = None
    if vram_used_mib is not None and vram_total_mib and vram_total_mib > 0:
        mem_util = round(min(100.0, (vram_used_mib / vram_total_mib) * 100.0), 1)

    if util is None and temp_c is None and vram_total_mib is None:
        return None

    return {
        "id": f"amd:{index}",
        "index": index,
        "vendor": "amd",
        "dedicated": True,
        "name": f"AMD Radeon ({dev['card']})",
        "sleeping": False,
        "utilization": round(max(0.0, min(100.0, util)), 1) if util is not None else None,
        "memoryUtilization": mem_util,
        "vramUsedMiB": vram_used_mib,
        "vramTotalMiB": vram_total_mib,
        "temperatureC": temp_c,
        "powerW": power_w,
        "powerLimitW": power_cap_w,
        "clockMHz": clock_mhz,
        "pstate": "",
        "fanPercent": fan_pct,
    }


def probe_intel_drm(dev: dict[str, Any], index: int) -> dict[str, Any] | None:
    card_path = dev["card_path"]
    act_freq = parse_float(read_text(os.path.join(card_path, "gt_act_freq_mhz")))
    max_freq = parse_float(read_text(os.path.join(card_path, "gt_max_freq_mhz")))
    if act_freq is None:
        act_freq = parse_float(read_text(os.path.join(card_path, "gt", "gt0", "rps_act_freq_mhz")))
    if max_freq is None:
        max_freq = parse_float(read_text(os.path.join(card_path, "gt", "gt0", "rps_max_freq_mhz")))
    if act_freq is None:
        return None
    util_est = None
    if max_freq and max_freq > 0:
        util_est = round(max(0.0, min(100.0, (act_freq / max_freq) * 100.0)), 1)
    return {
        "id": f"intel:{index}",
        "index": index,
        "vendor": "intel",
        "dedicated": False,
        "name": f"Intel Graphics ({dev['card']})",
        "sleeping": False,
        "utilization": util_est,
        "memoryUtilization": None,
        "vramUsedMiB": None,
        "vramTotalMiB": None,
        "temperatureC": None,
        "powerW": None,
        "powerLimitW": None,
        "clockMHz": int(round(act_freq)),
        "pstate": "",
        "fanPercent": None,
    }


def collect_telemetry(include_processes: bool = False, force_wake: bool = False) -> dict[str, Any]:
    drm_devices = discover_drm_devices()
    nvidia_devs = [d for d in drm_devices if d["vendor"] == "0x10de"]
    amd_devs = [d for d in drm_devices if d["vendor"] == "0x1002"]
    intel_devs = [d for d in drm_devices if d["vendor"] == "0x8086"]

    gpus: list[dict[str, Any]] = []
    processes: list[dict[str, Any]] = []

    nvidia_smi = shutil.which("nvidia-smi")
    nvidia_all_sleeping = bool(nvidia_devs) and all(d["runtime_status"] == "suspended" for d in nvidia_devs)

    if nvidia_devs and nvidia_all_sleeping and not force_wake:
        for idx, dev in enumerate(nvidia_devs):
            gpus.append(
                {
                    "id": f"nvidia:{idx}",
                    "index": idx,
                    "vendor": "nvidia",
                    "dedicated": True,
                    "name": "NVIDIA Discrete GPU",
                    "sleeping": True,
                    "utilization": 0.0,
                    "memoryUtilization": None,
                    "vramUsedMiB": None,
                    "vramTotalMiB": None,
                    "temperatureC": None,
                    "powerW": None,
                    "powerLimitW": None,
                    "clockMHz": None,
                    "pstate": "D3cold",
                    "fanPercent": None,
                }
            )
    elif nvidia_smi and (not nvidia_all_sleeping or force_wake or not nvidia_devs):
        raw_gpus = run_cmd(
            [
                nvidia_smi,
                "--query-gpu=index,name,utilization.gpu,utilization.memory,memory.used,memory.total,temperature.gpu,power.draw,power.limit,clocks.gr,pstate,fan.speed",
                "--format=csv,noheader,nounits",
            ]
        )
        if raw_gpus:
            gpus.extend(parse_nvidia_smi_gpus(raw_gpus))
            if include_processes and gpus:
                raw_pmon = run_cmd([nvidia_smi, "pmon", "-c", "1"])
                processes = parse_nvidia_pmon(raw_pmon or "")
                raw_apps = run_cmd(
                    [
                        nvidia_smi,
                        "--query-compute-apps=pid,process_name,used_memory",
                        "--format=csv,noheader,nounits",
                    ]
                )
                vram_map = parse_nvidia_compute_apps(raw_apps or "")
                for proc in processes:
                    if proc["pid"] in vram_map:
                        proc["vramMiB"] = vram_map[proc["pid"]]

    for idx, dev in enumerate(amd_devs):
        gpu = probe_amd_drm(dev, len(gpus) + idx)
        if gpu:
            gpus.append(gpu)

    if not gpus:
        for idx, dev in enumerate(intel_devs):
            gpu = probe_intel_drm(dev, idx)
            if gpu:
                gpus.append(gpu)

    return {
        "gpus": gpus[:MAX_GPUS],
        "processes": processes[:MAX_PROCESSES],
    }


def main(argv: list[str]) -> int:
    include_processes = "--processes" in argv
    force_wake = "--wake" in argv
    payload = collect_telemetry(include_processes=include_processes, force_wake=force_wake)
    print(json.dumps(payload, separators=(",", ":")))
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
