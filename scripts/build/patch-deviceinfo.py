#!/usr/bin/env python3
"""Remove display/touch modules from Whyred initramfs deviceinfo."""
from __future__ import annotations

import sys
from pathlib import Path

if len(sys.argv) != 2:
    raise SystemExit(f"usage: {sys.argv[0]} <pmaports-deviceinfo>")

path = Path(sys.argv[1])
if not path.is_file():
    raise SystemExit(f"deviceinfo not found: {path}")

text = path.read_text(encoding="utf-8")
marker = "# BEGIN whyred-headless initramfs filter"
if marker in text:
    print("deviceinfo already patched")
    raise SystemExit(0)

if "deviceinfo_modules_initfs" not in text:
    raise SystemExit("deviceinfo has no deviceinfo_modules_initfs setting; refusing to guess")

snippet = r'''
# BEGIN whyred-headless initramfs filter
_whyred_headless_modules=""
for _whyred_module in $deviceinfo_modules_initfs; do
	case "$_whyred_module" in
		*panel*|*touchscreen*|*synaptics*|*goodix*|*novatek*|*nvt*|*ft5*|*rmi4*|*edt*|*backlight*|*lcd*|*drm*|*mdss*|*dsi*|*simpledrm*|*fb*)
			;;
		*)
			_whyred_headless_modules="$_whyred_headless_modules $_whyred_module"
			;;
	esac
done
for _whyred_required_module in qcom_smbx usb_f_ncm; do
	case " $_whyred_headless_modules " in
		*" $_whyred_required_module "*) ;;
		*) _whyred_headless_modules="$_whyred_headless_modules $_whyred_required_module" ;;
	esac
done
deviceinfo_modules_initfs="$_whyred_headless_modules"
unset _whyred_headless_modules _whyred_module _whyred_required_module
# END whyred-headless initramfs filter
'''
path.write_text(text.rstrip() + "\n" + snippet, encoding="utf-8")
print(f"patched {path}")
