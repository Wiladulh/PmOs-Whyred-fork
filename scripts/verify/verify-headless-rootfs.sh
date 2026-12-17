#!/usr/bin/env bash
set -euo pipefail

[[ $# -ge 1 && $# -le 2 ]] || { echo "usage: verify-headless-rootfs.sh <rootfs-directory> [expected-module-signer]" >&2; exit 2; }
rootfs="$1"
expected_signer="${2:-}"
release="7.0.14-sdm660"
expected_vermagic="$release SMP preempt mod_unload aarch64"
module_tree="$rootfs/lib/modules/$release"

fail() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 1
}

require_file() {
  [[ -s "$rootfs$1" ]] || fail "missing or empty: $1"
}

require_line() {
  grep -Fqx "$2" "$rootfs$1" || fail "missing line in $1: $2"
}

[[ -d "$rootfs/etc" ]] || fail "not a rootfs directory: $rootfs"
apkdb="$rootfs/lib/apk/db/installed"
require_file /lib/apk/db/installed

for package in whyred-headless device-xiaomi-whyred linux-postmarketos-qcom-sdm660 alsa-ucm-conf-qcom-sdm660 networkmanager networkmanager-wwan modemmanager modemmanager-systemd soc-qcom soc-qcom-modem soc-qcom-modem-systemd bootmac swclock-offset 81voltd msm-modem msm-modem-uim-selection q6voiced qcom-diag qcom-diag-systemd qrtr rmtfs rmtfs-systemd tqftpserv tqftpserv-systemd openssh-server-pam-systemd sudo kmod firmware-xiaomi-whyred firmware-qcom-adreno-a530 msm-firmware-loader soc-qcom-sdm660 soc-qcom-sdm660-rproc linux-firmware-qca; do
  grep -Fqx "P:$package" "$apkdb" || fail "package not installed: $package"
done

grep -A1 -Fx "P:linux-postmarketos-qcom-sdm660" "$apkdb" | grep -Fqx "V:7.0.14-r2" || fail "unexpected Nura sdm660 kernel package version"

if grep -E '^P:postmarketos-ui-(phosh|plasma-mobile|gnome|sxmo|weston|sway)$' "$apkdb"; then
  fail "graphical UI package found in headless rootfs"
fi

require_file /etc/ssh/sshd_config.d/10-whyred-headless.conf
require_line /etc/ssh/sshd_config.d/10-whyred-headless.conf "PermitRootLogin no"
require_line /etc/ssh/sshd_config.d/10-whyred-headless.conf "PasswordAuthentication no"
require_line /etc/ssh/sshd_config.d/10-whyred-headless.conf "PubkeyAuthentication yes"
require_file /home/giebux/.ssh/authorized_keys
grep -qE '^(ssh-ed25519|ssh-rsa|ecdsa-sha2-)' "$rootfs/home/giebux/.ssh/authorized_keys" || fail "authorized_keys has no supported SSH public key"

require_file /etc/sudoers.d/90-whyred-headless
require_line /etc/sudoers.d/90-whyred-headless "giebux ALL=(ALL) NOPASSWD: ALL"
mode="$(stat -c '%a' "$rootfs/etc/sudoers.d/90-whyred-headless")"
[[ "$mode" == "440" ]] || fail "sudoers mode is $mode, expected 440"

for service in NetworkManager ModemManager bluetooth bootmac-bluetooth sshd sshdgenkeys systemd-networkd 81voltd diag-router msm-modem-uim-selection q6voiced qrtr-ns rmtfs rmtfs-dir tqftpserv msm-firmware-loader msm-firmware-loader-unpack swclock-offset-boot swclock-offset-shutdown; do
  link="$rootfs/usr/lib/systemd/system/multi-user.target.wants/$service.service"
  [[ -L "$link" ]] || fail "service is not enabled: $service"
  target="$(readlink "$link")"
  [[ -e "$rootfs/usr/lib/systemd/system/multi-user.target.wants/$target" || -e "$rootfs/usr/lib/systemd/system/$target" ]] || fail "broken service link: $service -> $target"
done

require_file /etc/systemd/network/10-whyred-usb0.network
require_line /etc/systemd/network/10-whyred-usb0.network "Address=172.16.42.1/16"
require_file /etc/NetworkManager/conf.d/10-whyred-usb-unmanaged.conf
require_line /etc/NetworkManager/conf.d/10-whyred-usb-unmanaged.conf "unmanaged-devices=interface-name:usb0"

require_file /etc/modules-load.d/99-whyred-headless.conf
for module in qcom_smbx qcom_smbb pmi8998_fg qcom_battmgr usb_f_ncm ath10k_snoc btqca btqcomsmd qcom_wcnss_pil qcom_q6v5_wcss qcom_q6v5_mss qcom_common qcom_q6v5 qcom_sysmon qcom_pil_info mdt_loader rmtfs_mem qrtr_smd qrtr_tun rmnet ipa qmi_helpers msm; do
  require_line /etc/modules-load.d/99-whyred-headless.conf "$module"
done

[[ -d "$module_tree/kernel" ]] || fail "missing installed kernel module tree"
for metadata in modules.order modules.dep modules.alias modules.builtin; do
  [[ -s "$module_tree/$metadata" ]] || fail "missing kernel module metadata: $metadata"
done

module_count=0
while IFS= read -r module; do
  [[ -n "$module" ]] || continue
  [[ "$module" == *.ko ]] || fail "unexpected modules.order entry: $module"
  module_path="${module#kernel/}"
  case "$module_path" in
    /*|../*|*/../*|*/..) fail "unsafe modules.order path: $module" ;;
  esac
  installed="$module_tree/kernel/$module_path.zst"
  [[ -s "$installed" ]] || fail "built module missing from rootfs: $installed"
  zstd -tq "$installed"
  module_count=$((module_count + 1))
done < "$module_tree/modules.order"

installed_count="$(find "$module_tree/kernel" -type f -name '*.ko.zst' | wc -l | tr -d ' ')"
[[ "$module_count" -gt 0 && "$installed_count" -eq "$module_count" ]] || fail "module count mismatch: modules.order=$module_count installed=$installed_count"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
first_signer=""
while IFS= read -r -d '' module; do
  zstd -q -d -c "$module" > "$tmp/module.ko"
  vermagic="$(modinfo -F vermagic "$tmp/module.ko")"
  [[ "$vermagic" == "$expected_vermagic" ]] || fail "wrong vermagic in $module: $vermagic"
  signer="$(modinfo -F signer "$tmp/module.ko")"
  sig_id="$(modinfo -F sig_id "$tmp/module.ko")"
  sig_hashalgo="$(modinfo -F sig_hashalgo "$tmp/module.ko")"
  [[ -n "$signer" && -n "$sig_id" && "$sig_hashalgo" == "sha512" ]] || fail "missing or invalid signature metadata: $module"
  if [[ -z "$first_signer" ]]; then
    first_signer="$signer"
  elif [[ "$signer" != "$first_signer" ]]; then
    fail "inconsistent module signer in $module"
  fi
  name="$(basename "$module" .ko.zst)"
  case "$name" in
    *panel*|*touchscreen*|*synaptics*|*goodix*|*novatek*|*nvt*|*ft5*|*rmi4*|*edt*|*backlight*|*lcd*|*mdss*|*dsi*|*simpledrm*|*fbcon*|*fbtft*|*fb_sys_fops*|*hid_multitouch*|drm_kms_helper|drm_panel*)
      fail "display/touch module remains in rootfs: $name"
      ;;
  esac
done < <(find "$module_tree/kernel" -type f -name '*.ko.zst' -print0)

for expected in ath10k_core ath10k_snoc btqca btqcomsmd usb_f_ncm qrtr qrtr-smd qrtr-tun rmnet ipa qmi_helpers qcom_battmgr qcom_smbb qcom_smbx qcom_common qcom_q6v5 qcom_q6v5_pas qcom_q6v5_mss qcom_q6v5_wcss qcom_sysmon qcom_wcnss_pil qcom_pil_info mdt_loader rmtfs_mem; do
  grep -Fq "/$expected.ko" "$module_tree/modules.order" || fail "required module missing: $expected"
done

require_file /usr/lib/firmware/ath10k/WCN3990/hw1.0/board-2.bin
require_file /usr/lib/firmware/ath10k/WCN3990/hw1.0/firmware-5.bin
require_file /usr/lib/firmware/postmarketos/a512_zap.mbn
require_file /usr/local/bin/whyred-health

[[ -z "$expected_signer" || "$first_signer" == "$expected_signer" ]] || fail "module signer mismatch: expected $expected_signer, got $first_signer"
printf 'Headless rootfs verification passed: modules=%s signer=%s rootfs=%s\n' "$module_count" "$first_signer" "$rootfs"
