#!/usr/bin/env python3
"""Configure Nura deviceinfo and modules-initfs for a headless Whyred build."""
from __future__ import annotations

import re
import sys
from pathlib import Path

FORBIDDEN = (
    "panel",
    "touchscreen",
    "synaptics",
    "goodix",
    "novatek",
    "nvt",
    "ft5",
    "rmi4",
    "edt",
    "backlight",
    "lcd",
    "drm",
    "mdss",
    "dsi",
    "simpledrm",
    "fbcon",
    "fbtft",
    "fb_sys_fops",
    "hid_multitouch",
)
REQUIRED = ("qcom_smbx", "usb_f_ncm")
DEVICEINFO_MARKER = "# BEGIN whyred-headless deviceinfo"
MODULES_MARKER = "# BEGIN whyred-headless modules-initfs"


def set_deviceinfo_value(text: str, key: str, value: str) -> str:
    line = f'{key}="{value}"'
    pattern = re.compile(rf"^{re.escape(key)}=.*$", re.MULTILINE)
    if pattern.search(text):
        return pattern.sub(line, text)
    return text.rstrip() + "\n" + line + "\n"


def patch_deviceinfo(path: Path) -> None:
    text = path.read_text(encoding="utf-8")
    if DEVICEINFO_MARKER in text:
        text = text.split(DEVICEINFO_MARKER, 1)[0].rstrip() + "\n"
    text = re.sub(r"^deviceinfo_modules_initfs=.*\n?", "", text, flags=re.MULTILINE)
    text = re.sub(r"^deviceinfo_dev_touchscreen=.*\n?", "", text, flags=re.MULTILINE)
    for key, value in (
        ("deviceinfo_no_framebuffer", "true"),
        ("deviceinfo_drm", "false"),
        ("deviceinfo_usb_network_function", "ncm.usb0"),
    ):
        text = set_deviceinfo_value(text, key, value)
    text = text.rstrip() + (
        f"\n{DEVICEINFO_MARKER}\n"
        "# Display and touchscreen are intentionally unsupported in this image.\n"
        "# END whyred-headless deviceinfo\n"
    )
    path.write_text(text, encoding="utf-8")


def is_forbidden(module: str) -> bool:
    name = module.rsplit("/", 1)[-1].lower()
    for suffix in (".ko.zst", ".ko.xz", ".ko.gz", ".ko"):
        if name.endswith(suffix):
            name = name[: -len(suffix)]
            break
    return any(pattern in name for pattern in FORBIDDEN)


def patch_modules_file(path: Path) -> None:
    text = path.read_text(encoding="utf-8")
    if MODULES_MARKER in text:
        text = text.split(MODULES_MARKER, 1)[0].rstrip() + "\n"

    kept: list[str] = []
    present: set[str] = set()
    for raw in text.splitlines():
        body, separator, comment = raw.partition("#")
        tokens = body.split()
        retained = [token for token in tokens if not is_forbidden(token)]
        for token in retained:
            present.add(token.rsplit("/", 1)[-1])
        if retained:
            kept.append(" ".join(retained) + (f" #{comment}" if separator else ""))
        elif separator:
            kept.append(f"#{comment}")
        elif not tokens:
            kept.append("")

    for module in REQUIRED:
        if module not in present:
            kept.append(module)

    result = "\n".join(kept).rstrip()
    result += (
        f"\n{MODULES_MARKER}\n"
        "# qcom_smbx provides charging support; usb_f_ncm provides USB recovery networking.\n"
        "# END whyred-headless modules-initfs\n"
    )
    path.write_text(result, encoding="utf-8")


def main() -> None:
    if len(sys.argv) != 2:
        raise SystemExit(f"usage: {sys.argv[0]} <pmaports-device-directory>")

    device_dir = Path(sys.argv[1]).resolve()
    if device_dir.is_file():
        device_dir = device_dir.parent
    deviceinfo = device_dir / "deviceinfo"
    if not deviceinfo.is_file():
        raise SystemExit(f"deviceinfo not found in: {device_dir}")

    modules_files = sorted(
        path for path in device_dir.glob("modules-initfs*") if path.is_file()
    )
    if not modules_files:
        raise SystemExit(
            f"no modules-initfs file found in {device_dir}; refusing obsolete deviceinfo_modules_initfs fallback"
        )

    patch_deviceinfo(deviceinfo)
    for modules_file in modules_files:
        patch_modules_file(modules_file)
        print(f"patched modules-initfs: {modules_file}")
    print(f"patched deviceinfo: {deviceinfo}")


if __name__ == "__main__":
    main()
