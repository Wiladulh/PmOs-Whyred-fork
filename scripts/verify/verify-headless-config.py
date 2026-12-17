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

display_or_touch = re.compile(
    r"^(?:DRM(?:_|$)|FB(?:_|$)|SYSFB(?:_|$)|BACKLIGHT_|LCD_|PANEL_|"
    r"TOUCHSCREEN_|INPUT_TOUCHSCREEN$|HID_MULTITOUCH$)"
)
enabled_display = {
    key: value for key, value in values.items()
    if display_or_touch.match(key) and value not in ("n", "")
}
if enabled_display:
    for key, value in sorted(enabled_display.items()):
        print(f"ERROR: display/touch option still enabled: CONFIG_{key}={value}")
    raise SystemExit(1)

required = {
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

print("PASS: display and touchscreen support disabled")
print("PASS: Wi-Fi, Bluetooth, USB NCM, battery/charging, thermal and Qualcomm transport options retained")
print("NOTE: CONFIG_WWAN remains disabled; this config does not establish internal LTE data support")
