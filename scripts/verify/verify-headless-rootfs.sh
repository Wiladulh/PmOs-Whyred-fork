#!/bin/sh
set -eu

rootfs=${1:?usage: verify-headless-rootfs.sh <rootfs-directory>}
fail() {
    printf 'ERROR: %s\n' "$*" >&2
    exit 1
}
require_file() {
    [ -s "$rootfs$1" ] || fail "missing or empty: $1"
}
require_line() {
    grep -Fqx "$2" "$rootfs$1" || fail "missing line in $1: $2"
}

[ -d "$rootfs/etc" ] || fail "not a rootfs directory: $rootfs"
apkdb="$rootfs/lib/apk/db/installed"
require_file /lib/apk/db/installed

for package in whyred-headless networkmanager networkmanager-wwan modemmanager openssh-server-pam-systemd sudo kmod; do
    grep -Fqx "P:$package" "$apkdb" || fail "package not installed: $package"
done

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
[ "$mode" = "440" ] || fail "sudoers mode is $mode, expected 440"

for service in NetworkManager ModemManager bluetooth sshd sshdgenkeys systemd-networkd; do
    link="$rootfs/usr/lib/systemd/system/multi-user.target.wants/$service.service"
    [ -L "$link" ] || fail "service is not enabled: $service"
    target="$(readlink "$link")"
    [ -e "$rootfs/usr/lib/systemd/system/multi-user.target.wants/$target" ] || [ -e "$rootfs/usr/lib/systemd/system/$target" ] || fail "broken service link: $service -> $target"
done

require_file /etc/systemd/network/10-whyred-usb0.network
require_line /etc/systemd/network/10-whyred-usb0.network "Address=172.16.42.1/16"
require_file /etc/NetworkManager/conf.d/10-whyred-usb-unmanaged.conf
require_line /etc/NetworkManager/conf.d/10-whyred-usb-unmanaged.conf "unmanaged-devices=interface-name:usb0"

require_file /etc/modules-load.d/99-whyred-headless.conf
require_line /etc/modules-load.d/99-whyred-headless.conf "qcom_smbx"
require_line /etc/modules-load.d/99-whyred-headless.conf "usb_f_ncm"
require_file /lib/modules/7.0.14-sdm660/kernel/drivers/power/supply/qcom_smbx.ko.zst
for module in $(find "$rootfs/lib/modules/7.0.14-sdm660" -type f \( -name '*.ko.zst' -o -name '*.ko' \)); do
    name="$(basename "$module" | tr '[:upper:]' '[:lower:]')"
    case "$name" in
        *panel*|*touchscreen*|*synaptics*|*goodix*|*novatek*|*nvt*|*ft5*|*rmi4*|*edt*|*backlight*|*lcd*|*drm*|*mdss*|*dsi*|*simpledrm*|*fb*|*hid_multitouch*)
            fail "display/touch module remains in rootfs: $name"
            ;;
    esac
done
require_file /usr/local/bin/whyred-health

printf 'Headless rootfs verification passed: %s\n' "$rootfs"
