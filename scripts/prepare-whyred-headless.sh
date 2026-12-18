#!/usr/bin/env bash
set -euo pipefail

: "${APORTS:?APORTS must point to the live Nura pmaports checkout}"
: "${DEVICEINFO:?DEVICEINFO must point to the Nura Whyred deviceinfo file}"
: "${WHYRED_PANEL_VARIANT:=tianma}"
: "${PMB_CONFIG:?PMB_CONFIG is required}"
: "${PMB_WORK:?PMB_WORK is required}"
: "${GITHUB_ENV:?GITHUB_ENV is required}"
: "${RUNNER_TEMP:?RUNNER_TEMP is required}"

case "${WHYRED_PANEL_VARIANT}" in
  tianma|shenchao) ;;
  *)
    echo "::error::Unsupported Whyred panel DTB variant: ${WHYRED_PANEL_VARIANT}"
    exit 1
    ;;
esac

DEVICE_DIR="$(dirname "${DEVICEINFO}")"
DEVICE_APKBUILD="${DEVICE_DIR}/APKBUILD"
MODULES_INITFS_FILE="${DEVICE_DIR}/modules-initfs"
KERNEL_APKBUILD="$(find "${APORTS}/device" -type f -path '*/linux-postmarketos-qcom-sdm660/APKBUILD' -print -quit)"

[[ -s "${DEVICEINFO}" && -s "${DEVICE_APKBUILD}" && -s "${MODULES_INITFS_FILE}" ]] || {
  echo "::error::Required Nura Whyred device package files are missing."
  exit 1
}
[[ -n "${KERNEL_APKBUILD}" && -s "${KERNEL_APKBUILD}" ]] || {
  echo "::error::Nura qcom-sdm660 kernel APKBUILD not found."
  exit 1
}

KERNEL_DIR="$(dirname "${KERNEL_APKBUILD}")"
KERNEL_CONFIG="${KERNEL_DIR}/config-postmarketos-qcom-sdm660.aarch64"
[[ -s "${KERNEL_CONFIG}" ]] || {
  echo "::error::Nura qcom-sdm660 kernel config file not found."
  exit 1
}

# pmbootstrap enables the firewall by default during install. Validate the
# kernel against Nura's own nftables category instead of assuming support.
pmbootstrap -c "${PMB_CONFIG}" -p "${APORTS}" -w "${PMB_WORK}" -j 2 \
  kconfig check --arch aarch64 --file "${KERNEL_CONFIG}" --categories nftables

grep -Fqx 'CONFIG_DRM_PANEL_SYNAPTICS_TD4310=m' "${KERNEL_CONFIG}" || {
  echo "::error::Expected modular Synaptics TD4310 panel driver is absent or changed."
  exit 1
}
grep -Fqx 'CONFIG_RMI4_CORE=m' "${KERNEL_CONFIG}" || {
  echo "::error::Expected modular RMI4 touchscreen core is absent or changed."
  exit 1
}
grep -Fqx 'CONFIG_RMI4_I2C=m' "${KERNEL_CONFIG}" || {
  echo "::error::Expected modular RMI4 I2C touchscreen driver is absent or changed."
  exit 1
}
grep -Fq 'sdm660-mainline/linux' "${KERNEL_APKBUILD}" || {
  echo "::error::Nura kernel source repository changed; DTB preflight needs review."
  exit 1
}
grep -Fq 'dtbs_install' "${KERNEL_APKBUILD}" && grep -Fq 'sdm636*' "${KERNEL_APKBUILD}" || {
  echo "::error::Nura kernel package no longer installs the sdm636 DTB family as expected."
  exit 1
}
grep -Fq '_tag="v$pkgver-sdm660"' "${KERNEL_APKBUILD}" || {
  echo "::error::Nura kernel source tag convention changed; DTB preflight needs review."
  exit 1
}

require_kernel_option() {
  local option="$1"
  grep -Eq "^CONFIG_${option}=(y|m)$" "${KERNEL_CONFIG}" || {
    echo "::error::Nura kernel config lacks required USB gadget option CONFIG_${option}."
    exit 1
  }
}

for option in USB_GADGET USB_LIBCOMPOSITE USB_CONFIGFS USB_CONFIGFS_NCM USB_F_NCM USB_U_ETHER USB_DWC3 USB_DWC3_QCOM; do
  require_kernel_option "${option}"
done
if ! grep -Fqx 'CONFIG_USB_DWC3_GADGET=y' "${KERNEL_CONFIG}" && \
   ! grep -Fqx 'CONFIG_USB_DWC3_DUAL_ROLE=y' "${KERNEL_CONFIG}"; then
  echo "::error::Nura kernel does not configure DWC3 for gadget or dual-role operation."
  exit 1
fi

KERNEL_PKGVER="$(sed -nE 's/^pkgver=([^[:space:]]+)$/\1/p' "${KERNEL_APKBUILD}" | head -n1)"
[[ -n "${KERNEL_PKGVER}" ]] || {
  echo "::error::Could not read Nura kernel package version."
  exit 1
}
KERNEL_TAG="v${KERNEL_PKGVER}-sdm660"
DTB_MAKEFILE="${RUNNER_TEMP}/whyred-qcom-dtb-Makefile"
curl --fail --silent --show-error --location \
  "https://raw.githubusercontent.com/sdm660-mainline/linux/${KERNEL_TAG}/arch/arm64/boot/dts/qcom/Makefile" \
  --output "${DTB_MAKEFILE}"
grep -Fq "sdm636-xiaomi-whyred-${WHYRED_PANEL_VARIANT}.dtb" "${DTB_MAKEFILE}" || {
  echo "::error::Selected Whyred DTB is not listed by kernel source tag ${KERNEL_TAG}: ${WHYRED_PANEL_VARIANT}"
  exit 1
}
WHYRED_COMMON_DTSI="${RUNNER_TEMP}/sdm636-xiaomi-whyred-common.dtsi"
curl --fail --silent --show-error --location \
  "https://raw.githubusercontent.com/sdm660-mainline/linux/${KERNEL_TAG}/arch/arm64/boot/dts/qcom/sdm636-xiaomi-whyred-common.dtsi" \
  --output "${WHYRED_COMMON_DTSI}"
python3 - "${WHYRED_COMMON_DTSI}" <<'PY'
import pathlib
import re
import sys

source = pathlib.Path(sys.argv[1]).read_text()
usb_controller = re.search(r"&usb3_dwc3\s*\{([^}]*)\}", source, re.S)
usb_phy = re.search(r"&usb3\s*\{([^}]*)\}", source, re.S)
if not usb_controller or not re.search(r"(?m)^\s*dr_mode\s*=\s*\"peripheral\";\s*$", usb_controller.group(1)):
    raise SystemExit("Whyred DTB source does not configure DWC3 in USB peripheral/gadget mode")
if not usb_phy or not re.search(r"(?m)^\s*status\s*=\s*\"okay\";\s*$", usb_phy.group(1)):
    raise SystemExit("Whyred DTB source does not enable the USB3 controller")
print("Verified Whyred DTB source: USB3 enabled, DWC3 peripheral mode")
PY

python3 - "${DEVICEINFO}" "${MODULES_INITFS_FILE}" "${DEVICE_APKBUILD}" "${WHYRED_PANEL_VARIANT}" <<'PY'
import pathlib
import re
import sys

deviceinfo_path = pathlib.Path(sys.argv[1])
modules_path = pathlib.Path(sys.argv[2])
apkbuild_path = pathlib.Path(sys.argv[3])
variant = sys.argv[4]

dtb_by_variant = {
    "tianma": "qcom/sdm636-xiaomi-whyred-tianma",
    "shenchao": "qcom/sdm636-xiaomi-whyred-shenchao",
}
expected_dtb = dtb_by_variant[variant]

deviceinfo = deviceinfo_path.read_text()
dtb_lines = re.findall(r'(?m)^deviceinfo_dtb="([^"]+)"[ \t]*$', deviceinfo)
if len(dtb_lines) != 1:
    raise SystemExit(f"Expected exactly one base deviceinfo_dtb; found {len(dtb_lines)}")

accepted_dtbs = {
    "qcom/sdm636-xiaomi-whyred",
    "qcom/sdm636-xiaomi-whyred-tianma",
    "qcom/sdm636-xiaomi-whyred-shenchao",
}
if dtb_lines[0] not in accepted_dtbs:
    raise SystemExit(f"Unrecognized upstream Whyred DTB setting: {dtb_lines[0]}")

deviceinfo = re.sub(
    r'(?m)^deviceinfo_dtb="[^"]+"[ \t]*$',
    f'deviceinfo_dtb="{expected_dtb}"',
    deviceinfo,
    count=1,
)
if not re.search(r'(?m)^deviceinfo_append_dtb="true"[ \t]*$', deviceinfo):
    raise SystemExit("Nura Whyred deviceinfo no longer enables DTB appending")
deviceinfo_path.write_text(deviceinfo)

module_lines = modules_path.read_text().splitlines()
tokens = {
    line.strip()
    for line in module_lines
    if line.strip() and not line.lstrip().startswith("#")
}
panel_modules = {"panel-tianma-td4310", "panel-synaptics-td4310"}
touch_modules = {"rmi_core", "rmi_i2c"}

if not tokens.intersection(panel_modules):
    raise SystemExit("Expected Whyred TD4310 panel module entry was not found")
if not touch_modules.issubset(tokens):
    raise SystemExit("Expected RMI4 touchscreen module entries were not found")

required_modules = {"msm", "pmi8998_fg", "qcom_smbx", "qcom-spmi-rradc"}
if not required_modules.issubset(tokens):
    raise SystemExit("Nura Whyred modules-initfs changed; required non-display modules are missing")

filtered = [
    line for line in module_lines
    if line.strip() not in panel_modules | touch_modules
]
modules_path.write_text("\n".join(filtered) + "\n")
remaining = {
    line.strip()
    for line in modules_path.read_text().splitlines()
    if line.strip() and not line.lstrip().startswith("#")
}
if remaining.intersection(panel_modules | touch_modules):
    raise SystemExit("Headless initramfs still contains a panel or touchscreen module")

apkbuild = apkbuild_path.read_text()
pkgrel_match = re.search(r'(?m)^pkgrel=(\d+)$', apkbuild)
if not pkgrel_match:
    raise SystemExit("Could not find numeric pkgrel in device-xiaomi-whyred APKBUILD")
new_pkgrel = int(pkgrel_match.group(1)) + 1
apkbuild = re.sub(
    r'(?m)^pkgrel=\d+$',
    f"pkgrel={new_pkgrel}",
    apkbuild,
    count=1,
)
apkbuild_path.write_text(apkbuild)

print(f"Headless overlay: DTB={expected_dtb}, pkgrel={new_pkgrel}")
print("Removed from initramfs: TD4310 panel and RMI4 touchscreen modules")
PY

pmbootstrap -c "${PMB_CONFIG}" -p "${APORTS}" -w "${PMB_WORK}" -j 2 checksum --changed
pmbootstrap -c "${PMB_CONFIG}" -p "${APORTS}" -w "${PMB_WORK}" -j 2 checksum --verify device-xiaomi-whyred
pmbootstrap -c "${PMB_CONFIG}" -p "${APORTS}" -w "${PMB_WORK}" -j 2 build -i device-xiaomi-whyred

DEVICE_PKGVER="$(sed -nE 's/^pkgver=([^[:space:]]+)$/\1/p' "${DEVICE_APKBUILD}" | head -n1)"
DEVICE_PKGREL="$(sed -nE 's/^pkgrel=([^[:space:]]+)$/\1/p' "${DEVICE_APKBUILD}" | head -n1)"
[[ -n "${DEVICE_PKGVER}" && -n "${DEVICE_PKGREL}" ]] || {
  echo "::error::Could not read locally built Whyred device package version."
  exit 1
}
DEVICE_OVERLAY_VERSION="${DEVICE_PKGVER}-r${DEVICE_PKGREL}"

{
  printf 'device_overlay_version=%s\n' "${DEVICE_OVERLAY_VERSION}"
  printf 'whyred_panel_variant=%s\n' "${WHYRED_PANEL_VARIANT}"
} >> "${GITHUB_ENV}"
, usb_controller.group(1)):
    raise SystemExit("Whyred DTB source does not configure DWC3 in USB peripheral/gadget mode")
if not usb_phy or not re.search(r'(?m)^\s*status\s*=\s*"okay";\s* "${DEVICEINFO}" "${MODULES_INITFS_FILE}" "${DEVICE_APKBUILD}" "${WHYRED_PANEL_VARIANT}" <<'PY'
import pathlib
import re
import sys

deviceinfo_path = pathlib.Path(sys.argv[1])
modules_path = pathlib.Path(sys.argv[2])
apkbuild_path = pathlib.Path(sys.argv[3])
variant = sys.argv[4]

dtb_by_variant = {
    "tianma": "qcom/sdm636-xiaomi-whyred-tianma",
    "shenchao": "qcom/sdm636-xiaomi-whyred-shenchao",
}
expected_dtb = dtb_by_variant[variant]

deviceinfo = deviceinfo_path.read_text()
dtb_lines = re.findall(r'(?m)^deviceinfo_dtb="([^"]+)"[ \t]*$', deviceinfo)
if len(dtb_lines) != 1:
    raise SystemExit(f"Expected exactly one base deviceinfo_dtb; found {len(dtb_lines)}")

accepted_dtbs = {
    "qcom/sdm636-xiaomi-whyred",
    "qcom/sdm636-xiaomi-whyred-tianma",
    "qcom/sdm636-xiaomi-whyred-shenchao",
}
if dtb_lines[0] not in accepted_dtbs:
    raise SystemExit(f"Unrecognized upstream Whyred DTB setting: {dtb_lines[0]}")

deviceinfo = re.sub(
    r'(?m)^deviceinfo_dtb="[^"]+"[ \t]*$',
    f'deviceinfo_dtb="{expected_dtb}"',
    deviceinfo,
    count=1,
)
if not re.search(r'(?m)^deviceinfo_append_dtb="true"[ \t]*$', deviceinfo):
    raise SystemExit("Nura Whyred deviceinfo no longer enables DTB appending")
deviceinfo_path.write_text(deviceinfo)

module_lines = modules_path.read_text().splitlines()
tokens = {
    line.strip()
    for line in module_lines
    if line.strip() and not line.lstrip().startswith("#")
}
panel_modules = {"panel-tianma-td4310", "panel-synaptics-td4310"}
touch_modules = {"rmi_core", "rmi_i2c"}

if not tokens.intersection(panel_modules):
    raise SystemExit("Expected Whyred TD4310 panel module entry was not found")
if not touch_modules.issubset(tokens):
    raise SystemExit("Expected RMI4 touchscreen module entries were not found")

required_modules = {"msm", "pmi8998_fg", "qcom_smbx", "qcom-spmi-rradc"}
if not required_modules.issubset(tokens):
    raise SystemExit("Nura Whyred modules-initfs changed; required non-display modules are missing")

filtered = [
    line for line in module_lines
    if line.strip() not in panel_modules | touch_modules
]
modules_path.write_text("\n".join(filtered) + "\n")
remaining = {
    line.strip()
    for line in modules_path.read_text().splitlines()
    if line.strip() and not line.lstrip().startswith("#")
}
if remaining.intersection(panel_modules | touch_modules):
    raise SystemExit("Headless initramfs still contains a panel or touchscreen module")

apkbuild = apkbuild_path.read_text()
pkgrel_match = re.search(r'(?m)^pkgrel=(\d+)$', apkbuild)
if not pkgrel_match:
    raise SystemExit("Could not find numeric pkgrel in device-xiaomi-whyred APKBUILD")
new_pkgrel = int(pkgrel_match.group(1)) + 1
apkbuild = re.sub(
    r'(?m)^pkgrel=\d+$',
    f"pkgrel={new_pkgrel}",
    apkbuild,
    count=1,
)
apkbuild_path.write_text(apkbuild)

print(f"Headless overlay: DTB={expected_dtb}, pkgrel={new_pkgrel}")
print("Removed from initramfs: TD4310 panel and RMI4 touchscreen modules")
PY

pmbootstrap -c "${PMB_CONFIG}" -p "${APORTS}" -w "${PMB_WORK}" -j 2 checksum --changed
pmbootstrap -c "${PMB_CONFIG}" -p "${APORTS}" -w "${PMB_WORK}" -j 2 checksum --verify device-xiaomi-whyred
pmbootstrap -c "${PMB_CONFIG}" -p "${APORTS}" -w "${PMB_WORK}" -j 2 build -i device-xiaomi-whyred

DEVICE_PKGVER="$(sed -nE 's/^pkgver=([^[:space:]]+)$/\1/p' "${DEVICE_APKBUILD}" | head -n1)"
DEVICE_PKGREL="$(sed -nE 's/^pkgrel=([^[:space:]]+)$/\1/p' "${DEVICE_APKBUILD}" | head -n1)"
[[ -n "${DEVICE_PKGVER}" && -n "${DEVICE_PKGREL}" ]] || {
  echo "::error::Could not read locally built Whyred device package version."
  exit 1
}
DEVICE_OVERLAY_VERSION="${DEVICE_PKGVER}-r${DEVICE_PKGREL}"

{
  printf 'device_overlay_version=%s\n' "${DEVICE_OVERLAY_VERSION}"
  printf 'whyred_panel_variant=%s\n' "${WHYRED_PANEL_VARIANT}"
} >> "${GITHUB_ENV}"
, usb_phy.group(1)):
    raise SystemExit("Whyred DTB source does not enable the USB3 controller")
print("Verified Whyred DTB source: USB3 enabled, DWC3 peripheral mode")
PY

python3 - "${DEVICEINFO}" "${MODULES_INITFS_FILE}" "${DEVICE_APKBUILD}" "${WHYRED_PANEL_VARIANT}" <<'PY'
import pathlib
import re
import sys

deviceinfo_path = pathlib.Path(sys.argv[1])
modules_path = pathlib.Path(sys.argv[2])
apkbuild_path = pathlib.Path(sys.argv[3])
variant = sys.argv[4]

dtb_by_variant = {
    "tianma": "qcom/sdm636-xiaomi-whyred-tianma",
    "shenchao": "qcom/sdm636-xiaomi-whyred-shenchao",
}
expected_dtb = dtb_by_variant[variant]

deviceinfo = deviceinfo_path.read_text()
dtb_lines = re.findall(r'(?m)^deviceinfo_dtb="([^"]+)"[ \t]*$', deviceinfo)
if len(dtb_lines) != 1:
    raise SystemExit(f"Expected exactly one base deviceinfo_dtb; found {len(dtb_lines)}")

accepted_dtbs = {
    "qcom/sdm636-xiaomi-whyred",
    "qcom/sdm636-xiaomi-whyred-tianma",
    "qcom/sdm636-xiaomi-whyred-shenchao",
}
if dtb_lines[0] not in accepted_dtbs:
    raise SystemExit(f"Unrecognized upstream Whyred DTB setting: {dtb_lines[0]}")

deviceinfo = re.sub(
    r'(?m)^deviceinfo_dtb="[^"]+"[ \t]*$',
    f'deviceinfo_dtb="{expected_dtb}"',
    deviceinfo,
    count=1,
)
if not re.search(r'(?m)^deviceinfo_append_dtb="true"[ \t]*$', deviceinfo):
    raise SystemExit("Nura Whyred deviceinfo no longer enables DTB appending")
deviceinfo_path.write_text(deviceinfo)

module_lines = modules_path.read_text().splitlines()
tokens = {
    line.strip()
    for line in module_lines
    if line.strip() and not line.lstrip().startswith("#")
}
panel_modules = {"panel-tianma-td4310", "panel-synaptics-td4310"}
touch_modules = {"rmi_core", "rmi_i2c"}

if not tokens.intersection(panel_modules):
    raise SystemExit("Expected Whyred TD4310 panel module entry was not found")
if not touch_modules.issubset(tokens):
    raise SystemExit("Expected RMI4 touchscreen module entries were not found")

required_modules = {"msm", "pmi8998_fg", "qcom_smbx", "qcom-spmi-rradc"}
if not required_modules.issubset(tokens):
    raise SystemExit("Nura Whyred modules-initfs changed; required non-display modules are missing")

filtered = [
    line for line in module_lines
    if line.strip() not in panel_modules | touch_modules
]
modules_path.write_text("\n".join(filtered) + "\n")
remaining = {
    line.strip()
    for line in modules_path.read_text().splitlines()
    if line.strip() and not line.lstrip().startswith("#")
}
if remaining.intersection(panel_modules | touch_modules):
    raise SystemExit("Headless initramfs still contains a panel or touchscreen module")

apkbuild = apkbuild_path.read_text()
pkgrel_match = re.search(r'(?m)^pkgrel=(\d+)$', apkbuild)
if not pkgrel_match:
    raise SystemExit("Could not find numeric pkgrel in device-xiaomi-whyred APKBUILD")
new_pkgrel = int(pkgrel_match.group(1)) + 1
apkbuild = re.sub(
    r'(?m)^pkgrel=\d+$',
    f"pkgrel={new_pkgrel}",
    apkbuild,
    count=1,
)
apkbuild_path.write_text(apkbuild)

print(f"Headless overlay: DTB={expected_dtb}, pkgrel={new_pkgrel}")
print("Removed from initramfs: TD4310 panel and RMI4 touchscreen modules")
PY

pmbootstrap -c "${PMB_CONFIG}" -p "${APORTS}" -w "${PMB_WORK}" -j 2 checksum --changed
pmbootstrap -c "${PMB_CONFIG}" -p "${APORTS}" -w "${PMB_WORK}" -j 2 checksum --verify device-xiaomi-whyred
pmbootstrap -c "${PMB_CONFIG}" -p "${APORTS}" -w "${PMB_WORK}" -j 2 build -i device-xiaomi-whyred

DEVICE_PKGVER="$(sed -nE 's/^pkgver=([^[:space:]]+)$/\1/p' "${DEVICE_APKBUILD}" | head -n1)"
DEVICE_PKGREL="$(sed -nE 's/^pkgrel=([^[:space:]]+)$/\1/p' "${DEVICE_APKBUILD}" | head -n1)"
[[ -n "${DEVICE_PKGVER}" && -n "${DEVICE_PKGREL}" ]] || {
  echo "::error::Could not read locally built Whyred device package version."
  exit 1
}
DEVICE_OVERLAY_VERSION="${DEVICE_PKGVER}-r${DEVICE_PKGREL}"

{
  printf 'device_overlay_version=%s\n' "${DEVICE_OVERLAY_VERSION}"
  printf 'whyred_panel_variant=%s\n' "${WHYRED_PANEL_VARIANT}"
} >> "${GITHUB_ENV}"
