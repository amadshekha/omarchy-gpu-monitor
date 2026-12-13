#!/usr/bin/env python3
"""Unit tests for scripts/gpu-probe.py."""

import importlib.util
import os
import unittest

SCRIPT_PATH = os.path.join(
    os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
    "scripts",
    "gpu-probe.py",
)

spec = importlib.util.spec_from_file_location("gpu_probe", SCRIPT_PATH)
assert spec and spec.loader
gpu_probe = importlib.util.module_from_spec(spec)
spec.loader.exec_module(gpu_probe)


class TestGpuProbe(unittest.TestCase):
    def test_parse_nvidia_smi_gpus(self):
        sample = (
            "0, NVIDIA GeForce RTX 4050 Laptop GPU, 82, 41, 4096, 6141, 74.5, 78.2, 115.0, 2280, P0, [N/A]\n"
            "1, NVIDIA RTX 4090, 12, 8, 1200, 24564, 51, 95.0, 450.0, 1800, P2, 35\n"
        )
        gpus = gpu_probe.parse_nvidia_smi_gpus(sample)
        self.assertEqual(len(gpus), 2)
        self.assertEqual(gpus[0]["name"], "NVIDIA GeForce RTX 4050 Laptop GPU")
        self.assertEqual(gpus[0]["utilization"], 82.0)
        self.assertEqual(gpus[0]["temperatureC"], 74.5)
        self.assertIsNone(gpus[0]["fanPercent"])
        self.assertEqual(gpus[1]["fanPercent"], 35.0)
        self.assertEqual(gpus[1]["pstate"], "P2")

    def test_parse_nvidia_pmon_and_compute_apps(self):
        pmon = (
            "# gpu   pid  type    sm   mem   enc   dec   jpg   ofa   command\n"
            "    0  1234     C    74    62     0     0     -     -   /usr/bin/python3\n"
            "    0  5678     G    12     8     0     0     -     -   cyberpunk.exe\n"
            "    0     -     -     -     -     -     -     -     -   -\n"
        )
        procs = gpu_probe.parse_nvidia_pmon(pmon)
        self.assertEqual(len(procs), 2)
        self.assertEqual(procs[0]["pid"], 1234)
        self.assertEqual(procs[0]["type"], "C")
        self.assertEqual(procs[0]["command"], "python3")
        self.assertEqual(procs[1]["type"], "G")

        apps = gpu_probe.parse_nvidia_compute_apps("1234, /usr/bin/python3, 4120\n")
        self.assertEqual(apps[1234], 4120.0)

    def test_sanitize_label_strips_markup_and_control_chars(self):
        dirty = "GPU <img src=\"https://example.invalid/x\">\x00\n"
        cleaned = gpu_probe.sanitize_label(dirty)
        self.assertNotIn("<", cleaned)
        self.assertNotIn(">", cleaned)
        self.assertNotIn("\x00", cleaned)


if __name__ == "__main__":
    unittest.main()
