> **DEPRECATED — DO NOT USE FOR THE CURRENT NURA EDGE IMAGE.** This document describes the previous custom-kernel workflow. Follow [docs/08-install-from-miui.md](08-install-from-miui.md) instead. Do not flash its artifacts or run its commands against the current Nura image.

# 路线 A：用预编译产物刷机

> 目标：在**已装好 postmarketOS `7.0.14-sdm660`** 的 whyred 上，换上本项目的 boot 镜像，
> 得到「内核带 Landlock + 满充电压 4.082 V + 充电限流模块」的启动环境。
>
> **刷机只写 boot 分区**（`/dev/mmcblk1p58`，64 MiB），不动 rootfs、不动 userdata，数据全保留。
> 前提：Bootloader 已解锁、已读 [`docs/01`](01-prerequisites.md) 与 [`docs/06`](06-lessons.md)。
>
> 🔴 **如果你是全新 MIUI 机器**：先走 [`docs/08`](08-install-from-miui.md) 把 postmarketOS 装上。
> 本仓库的 boot 镜像**不含 rootfs**，直接刷只会落到 initramfs 应急 shell。

## 0. 下载与校验（不能跳）

```bash
REPO=/path/to/whyred-linux
cd "$REPO"
BASE=https://github.com/superfreazy/whyred-linux/releases/download/v1.0.0
curl -fL -o releases/boot-7.0.14-sdm660-landlock.img    $BASE/boot-7.0.14-sdm660-landlock.img
curl -fL -o releases/modules-7.0.14-sdm660-nobtf.tar.gz $BASE/modules-7.0.14-sdm660-nobtf.tar.gz

# 可选：只在"单独更新充电限流模块"时才需要，本路线不用（它已含在上面两个文件里）
# curl -fL -o releases/qcom_smbx-7.0.14-sdm660-v2.ko.zst $BASE/qcom_smbx-7.0.14-sdm660-v2.ko.zst

md5sum -c <<'EOF'
bb539434ec8239d9f15f6c91b92adde9  releases/boot-7.0.14-sdm660-landlock.img
fb46b7e6fe5475707597b5601d54a331  releases/modules-7.0.14-sdm660-nobtf.tar.gz
EOF
```

校验不通过就不要刷。完整清单与 sha256 见 [`releases/CHECKSUMS.md`](../releases/CHECKSUMS.md)。

## 1. 备份（三份，缺一不可）

📌 **人工节点 ①**：在设备上执行，并把 `bootpart-stock.img` 拷到电脑上存好。

```bash
sudo dd if=/dev/mmcblk1p58 of=/root/bootpart-stock.img bs=4M status=progress
sudo cp -a /boot/boot.img /root/boot.img.stock
sudo tar cf /root/modules-stock.tar -C /lib/modules 7.0.14-sdm660
md5sum /root/bootpart-stock.img
```

## 2. 把 cmdline 里的 UUID 换成你自己的

镜像的 cmdline 里带着**构建那台机器的文件系统 UUID**，直接刷到你的手机上会找不到根分区：

```
pmos_boot_uuid=f102e239-… pmos_root_uuid=a89426e5-…
```

先查自己的（设备上）：

```bash
findmnt -no UUID /          # -> pmos_root_uuid
findmnt -no UUID /boot      # -> pmos_boot_uuid（/boot 未单独挂载时：sudo blkid /dev/mmcblk1p58）
```

再在**电脑上**改写（只动 header 里的 512 字节 cmdline，内核 / DTB / initramfs 一个字节不碰）：

```bash
python3 scripts/flash/set-cmdline.py releases/boot-7.0.14-sdm660-landlock.img \
  --boot-uuid <你的 boot UUID> --root-uuid <你的 root UUID> \
  -o boot-mine.img

python3 scripts/flash/set-cmdline.py boot-mine.img --print   # 确认改对
md5sum boot-mine.img                                          # 记下新 md5，第 6 步要用
```

> 改完 md5 就不再是 `bb539434…`，这是正常的——`bb539434…` 只对构建那台机器成立。

## 3. 换掉 rootfs 内核模块

新内核的 BTF 由 `pahole 1.25` 生成，设备原厂的 641 个模块是 `pahole 1.32` 的，
**不换就会被逐个拒载**（`failed to validate module: -22`），WiFi 首当其冲。

### 3.1 整包替换（本路线用这个）

```bash
scp releases/modules-7.0.14-sdm660-nobtf.tar.gz <device>:/tmp/
# 设备上：
sudo tar xzf /tmp/modules-7.0.14-sdm660-nobtf.tar.gz -C /lib/modules
sudo depmod -a 7.0.14-sdm660
find /lib/modules/7.0.14-sdm660 -name '*.ko.zst' | wc -l    # 期望 641
```

这个包里已经包含 **`qcom_smbx` v2**（充电限流模块，md5 `9df73f41…`），
所以本路线**不需要**再单独安装 `qcom_smbx-7.0.14-sdm660-v2.ko.zst`——
boot 镜像的 initramfs 里也是同一个文件。

> 本包的 `.BTF` 已全量剥净（`with_btf=0`）。要在自己机器上复核，用
> `scripts/build/strip-btf.sh <解包目录> --check`，**不要**在设备上判断（设备没有 `readelf`/`zstd`）。
> **不需要** `mkinitfs`：新 initramfs 已打包在 boot 镜像里。

### 3.2 只想单独换限流模块？

适用于「内核已经对了（7.0.14 + 剥过 BTF），只想更新/回退 `qcom_smbx` 一个模块」。
做法与完整说明见 [`docs/09`](09-charge-limit.md) §3，最短路径是仓库里的脚本：

```bash
scp releases/qcom_smbx-7.0.14-sdm660-v2.ko.zst scripts/flash/deploy-module.sh <device>:/tmp/
ssh <device> 'sudo sh /tmp/deploy-module.sh /tmp/qcom_smbx-7.0.14-sdm660-v2.ko.zst'
sudo reboot
```

脚本会依次：备份原模块与 boot 分区 → 替换 `.ko.zst` → 写 `/etc/modprobe.d/s2-charge.conf`
→ `depmod` → `mkinitfs` + `boot-deploy` → `dd` 写 boot 分区 → 回读 md5。**全程不执行 `rmmod`。**

> 🔴 **顺序很重要。** `boot-deploy` 会用 `/boot/vmlinuz`（由内核包安装的那份）重建 `boot.img`。
> 如果你已经刷了本项目的 boot 镜像，再跑一次 `boot-deploy` 会把内核换回**没有 Landlock 的原版**。
> 所以：要么用本仓库镜像（模块已在里面，跳过本节），要么在**刷 boot 之前**做这一步。

## 4. 临时启动测试（不写分区）

📌 **人工节点 ②**：关机 → 「音量下 + 电源」→ 进 fastboot → USB 插电脑。

```bash
fastboot devices            # 应看到序列号
fastboot boot boot-mine.img # 只启动，不写入
```

断电即回旧内核，这是**零风险**的验证方式。趁这次把 [`docs/05`](05-verify.md) 的清单跑完。

## 5. 验证（不过就不许写分区）

📌 **人工节点 ③**：逐条看结果，自己拍板要不要继续。

```bash
uname -r                                             # 7.0.14-sdm660
dmesg | grep -c "failed to validate module"          # 0
cat /sys/kernel/security/lsm                         # 含 landlock
ip -br addr show wlan0                               # UP + 有 IP
ip -br addr show usb0                                # UP
```

完整判据见 [`docs/05`](05-verify.md)。

## 6. 写入 boot 分区

📌 **人工节点 ④**：确认上面全过，再执行。

```bash
scp boot-mine.img <device>:/tmp/boot-new.img
# 设备上：
sudo cp /tmp/boot-new.img /boot/boot.img
sudo dd if=/tmp/boot-new.img of=/dev/mmcblk1p58 bs=4M conv=fsync status=progress
sync

# 回读校验：25,604,096 B = 6251 个 4 KiB 块
sudo dd if=/dev/mmcblk1p58 bs=4096 count=6251 2>/dev/null | md5sum
# 必须等于第 2 步记下的 md5
```

也可以用 fastboot：`fastboot flash boot boot-mine.img`（等价，但没有回读这一步）。

> 🔴 **`aboot` 只读 boot 分区。** 只覆盖 `/boot/boot.img` 或改 `extlinux.conf` 都不影响引导，
> 必须 `dd` 到 `/dev/mmcblk1p58`，否则重启后还是旧内核。

## 7. 重启并确认是冷启动

📌 **人工节点 ⑤**：

```bash
sudo reboot
# 起来后：
uname -r; uptime          # uptime 很小 = 真的重启过，不是 fastboot boot 那次
cat /proc/cmdline         # 含 pmos_boot_uuid
```

再跑一遍 [`docs/05`](05-verify.md) 的清单。

## 8. 回退

```bash
# 恢复 boot 分区
sudo dd if=/root/bootpart-stock.img of=/dev/mmcblk1p58 bs=4M conv=fsync && sync

# 若新内核已经跑过，模块也要还原
sudo rm -rf /lib/modules/7.0.14-sdm660
sudo tar xf /root/modules-stock.tar -C /lib/modules
sudo depmod -a 7.0.14-sdm660
sudo reboot
```

> 🔴 **不要**用 `rmmod qcom_smbx` 来"恢复"任何东西，见 [`docs/06`](06-lessons.md) 第 1 条。
