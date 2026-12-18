#!/bin/sh
# 在设备上部署 qcom_smbx 充电限流模块。
#
#   ./deploy-module.sh qcom_smbx-7.0.14-sdm660-v2.ko.zst
#
# 做四件事：备份原模块 → 替换 → 写 modprobe.d 参数 → 重建 initramfs 并写 boot 分区。
#
# 🔴 全程不执行 rmmod / modprobe -r：热卸载充电驱动会触发 power_supply
#    use-after-free 内核 Oops，随后用户态假死，只能物理重启。
# 🔴 写分区后必须回读 md5，不一致就停下。
set -eu

echo >&2 'ABORTED: legacy custom-kernel deployment script; do not run against current Nura edge firmware.'
echo >&2 'Use docs/08-install-from-miui.md. No device files or partitions were changed.'
exit 2

MOD=${1:?用法: $0 <qcom_smbx-*.ko.zst>}
KVER=$(uname -r)
DST=/lib/modules/$KVER/kernel/drivers/power/supply/qcom_smbx.ko.zst
BOOT_PART=${BOOT_PART:-/dev/mmcblk1p58}
CONF=/etc/modprobe.d/s2-charge.conf
STAMP=$(date +%Y%m%d-%H%M)

[ "$(id -u)" = 0 ] || { echo "需要 root"; exit 1; }
[ -f "$MOD" ] || { echo "找不到 $MOD"; exit 1; }
[ -f "$DST" ] || { echo "找不到现有模块 $DST（内核版本不对？）"; exit 1; }

echo "== 1/5 备份"
cp -a "$DST" "$DST.stock-$STAMP"
cp -a /boot/boot.img "/boot/boot.img.bak-$STAMP"
dd if="$BOOT_PART" of="/root/bootpart.bak-$STAMP" bs=4M status=none
echo "   $DST.stock-$STAMP"
echo "   /boot/boot.img.bak-$STAMP"
echo "   /root/bootpart.bak-$STAMP"

echo "== 2/5 替换模块"
cp "$MOD" "$DST"
depmod -a "$KVER"

echo "== 3/5 写参数"
if [ ! -f "$CONF" ]; then
	printf 'options qcom_smbx charge_end_soc=95 charge_resume_soc=85\n' > "$CONF"
fi
cat "$CONF"

echo "== 4/5 重建 initramfs 与 boot 镜像"
mkinitfs
boot-deploy
ls -l /boot/boot.img

echo "== 5/5 写 boot 分区并回读校验"
SZ=$(stat -c%s /boot/boot.img)
BLK=$((SZ / 4096))
WANT=$(md5sum /boot/boot.img | cut -d' ' -f1)
dd if=/boot/boot.img of="$BOOT_PART" bs=4M conv=fsync status=none
sync
GOT=$(dd if="$BOOT_PART" bs=4096 count=$BLK 2>/dev/null | md5sum | cut -d' ' -f1)
echo "   want=$WANT"
echo "   got =$GOT"
[ "$WANT" = "$GOT" ] || { echo "🔴 回读不一致，不要重启，用 /root/bootpart.bak-$STAMP 回退"; exit 1; }

echo
echo "完成。现在 reboot，起来后确认："
echo "  lsmod | grep qcom_smbx"
echo "  cat /sys/module/qcom_smbx/parameters/charge_end_soc"
echo "  dmesg | grep charge-limit"
echo "回退：dd if=/root/bootpart.bak-$STAMP of=$BOOT_PART bs=4M conv=fsync && reboot"
