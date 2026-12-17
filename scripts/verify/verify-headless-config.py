#!/usr/bin/env python3
"""Validate the Whyred headless kernel configuration."""
from __future__ import annotations

import re
import sys
from pathlib import Path

if len(sys.argv) != 2:
    raise SystemExit(f"usage: {sys.argv[0]} <kernel-config>")

path = Path(sys.argv[1])
if not path.is_file():
    raise SystemExit(f"config not found: {path}")

values: dict[str, str] = {}
for line in path.read_text(encoding="utf-8").splitlines():
    match = re.fullmatch(r"CONFIG_([A-Z0-9_]+)=(.*)", line)
    if match:
        values[match.group(1)] = match.group(2)
    else:
        match = re.fullmatch(r"# CONFIG_([A-Z0-9_]+) is not set", line)
        if match:
            values[match.group(1)] = "n"

display_exact = {
    "FB", "SYSFB", "BACKLIGHT_CLASS_DEVICE", "LCD_CLASS_DEVICE",
    "INPUT_TOUCHSCREEN", "HID_MULTITOUCH",
    "DRM_MSM_KMS", "DRM_MSM_KMS_FBDEV", "DRM_MSM_MDSS",
    "DRM_MSM_MDP4", "DRM_MSM_MDP5", "DRM_MSM_DPU", "DRM_MSM_DP", "DRM_MSM_HDMI",
    "DRM_MSM_DSI", "DRM_MSM_HDMI", "DRM_PANEL", "DRM_MIPI_DSI",
    "DRM_BRIDGE", "DRM_PANEL_BRIDGE", "DRM_AUX_BRIDGE",
    "DRM_AUX_HPD_BRIDGE", "DRM_DISPLAY_CONNECTOR", "DRM_KMS_HELPER",
    "DRM_FBDEV_EMULATION", "DRM_PANIC", "DRM_SYSFB_HELPER",
    "DRM_SIMPLEDRM", "DRM_GUD", "DRM_UDL", "DRM_EFIDRM",
    "DRM_LOAD_EDID_FIRMWARE", "DRM_DP_AUX_BUS", "DRM_CLIENT",
    "DRM_CLIENT_DEFAULT",
}
display_prefixes = (
    "BACKLIGHT_", "LCD_", "PANEL_", "TOUCHSCREEN_", "DRM_PANEL_",
    "DRM_MSM_DSI_", "DRM_BRIDGE_", "DRM_DISPLAY_", "DRM_FBDEV_",
    "DRM_CLIENT_", "FB_", "DRM_DISPLAY_",
)
enabled_display = {
    key: value for key, value in values.items()
    if (key in display_exact or key.startswith(display_prefixes))
    and value not in ("n", "")
}
if enabled_display:
    for key, value in sorted(enabled_display.items()):
        print(f"ERROR: display/touch option still enabled: CONFIG_{key}={value}")
    raise SystemExit(1)

required = {
    "DRM": "y",
    "SECURITY_LANDLOCK": "y",
    "SECURITY_NETWORK": "y",
    "BPF_LSM": "y",
    "DRM_MSM": "m",
    "DRM_MSM_GPU_STATE": "y",
    "DRM_ACCEL": "y",
    "INPUT": "y",
    "INPUT_PM8941_PWRKEY": "y",
    "POWER_SUPPLY": "y",
    "THERMAL": "y",
    "QCOM_TSENS": "y",
    "BATTERY_QCOM_BATTMGR": "m",
    "CHARGER_QCOM_SMBB": "m",
    "CHARGER_QCOM_SMB2": "m",
    "QRTR": "m",
    "QRTR_SMD": "m",
    "QRTR_TUN": "m",
    "RMNET": "m",
    "QCOM_IPA": "m",
    "QCOM_QMI_HELPERS": "m",
    "USB_F_NCM": "m",
    "USB_CONFIGFS_NCM": "y",
    "BT_QCA": "m",
    "BT_QCOMSMD": "m",
    "ATH10K_SNOC": "m",
}
failed = False
for key, expected in required.items():
    actual = values.get(key, "n")
    if actual != expected:
        print(f"ERROR: CONFIG_{key}={actual}; expected {expected}")
        failed = True

if values.get("WWAN", "n") != "n":
    print("ERROR: CONFIG_WWAN must remain disabled; LTE data support is not established")
    failed = True

if failed:
    raise SystemExit(1)

print("PASS: panel, display-output, backlight, framebuffer and touchscreen paths disabled")
print("PASS: Adreno MSM GPU, Wi-Fi, Bluetooth, USB NCM, battery/charging, thermal and Qualcomm transport retained")
print("NOTE: CONFIG_WWAN remains disabled; this config does not establish internal LTE data support")
