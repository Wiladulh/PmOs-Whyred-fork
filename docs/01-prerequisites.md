> **DEPRECATED — DO NOT USE FOR THE CURRENT NURA EDGE IMAGE.** This document describes the previous custom-kernel workflow. Follow [docs/08-install-from-miui.md](08-install-from-miui.md) instead. Do not flash its artifacts or run its commands against the current Nura image.

# 前置条件

## 0. 🔴 三条硬门槛（缺一条就别开始）

### ① Bootloader 必须已解锁

```bash
adb shell getprop ro.boot.flash.locked        # 0 = 已解锁
adb shell getprop ro.boot.verifiedbootstate   # orange = 已解锁
adb shell getprop ro.secureboot.lockstate     # unlocked
```

`flash.locked=0` 才能 `fastboot flash` 任何分区。**没解锁就刷，`fastboot` 会直接拒绝**，
不会变砖，但也别指望能绕过。

未解锁的做法：MIUI 里登录小米账号 → 开发者选项 → 绑定账号与设备 → 开「OEM 解锁」→
用官方 **Mi Unlock** 工具解锁。新账号通常要等约 7 天，解锁会**清空全部数据**，先备份。

> 常见误判：解锁之后，「OEM 解锁」开关会变成灰色并提示"引导加载程序已解锁"——这是**正常状态**，
> 不是没开。别再去折腾它。

### ② 机型必须是 whyred

```bash
adb shell getprop ro.product.device    # whyred
adb shell getprop ro.board.platform    # sdm660
```

本项目所有产物都绑定 `whyred`（Redmi Note 5 / Note 5 Pro，SDM636）。
同代号但硬件不同的机器（例如 Note 5 的其它衍生型号）不要试。

### ③ 必须能进 fastboot，并且有一份原厂 boot 备份

```bash
# 关机后「音量下 + 电源」→
fastboot devices          # 应看到序列号，例如 3650a8ab
fastboot getvar anti      # 本项目验证机为 4
fastboot getvar unlocked  # yes
```

进 fastboot 后第一件事是备份（[`docs/07`](07-partition-map.md) 第 4 节）：
`boot` 分区 64 MB，这是唯一的后悔药。

> **不要用 `adb reboot bootloader` 在 Linux 里反复试**：从 postmarketOS 里进不去 fastboot，
> 从 MIUI 里可以。物理按键永远最可靠。

---

## 1. 设备与目标状态

| 项 | 要求 |
|---|---|
| 机型 | Redmi Note 5 / Note 5 Pro，代号 **whyred**（SDM636 / 骁龙 636，6 GB RAM / 64 GB eMMC） |
| Bootloader | **已解锁**（见 §0） |
| 当前系统 | MIUI（全新开始）或已装 postmarketOS `7.0.14-sdm660`（只想升级 boot） |
| 电量 | ≥ 50%，或全程插 USB。引导阶段没有充电保护 |
| 数据 | 从 MIUI 装 Linux **会清空 userdata（约 55 GB）**；只升级 boot 则不动数据 |
| 分区 | A-only（无 A/B 槽），无外置 SD 卡，分区表里**没有 `antirbpass`** |
| 刷机风险 | 涉及 boot 分区写入。按 [`docs/06`](06-lessons.md) 的铁律操作，并先做备份 |

## 2. 引导与分区（先理解再动手）

- **`aboot` 只读 boot 分区**（`/dev/mmcblk1p58`，64 MiB）。
  改 `extlinux.conf`、只覆盖 `/boot/boot.img` 都不会影响引导——必须 `dd` 到分区。
- 系统（rootfs）在 **userdata 里的 loop 镜像**上，不在独立分区。
  所以「重刷 boot」与「重装 rootfs」是两件独立的事。
- 分区表与自查方法见 [`docs/07`](07-partition-map.md)。

## 3. 主机环境

| 项 | 要求 |
|---|---|
| 系统 | **Linux x86_64**（Ubuntu 24.04 实测）。`pmbootstrap` 明确不支持 WSL |
| 虚拟化 | VMware/VirtualBox 均可，手机 USB 需**直通给虚拟机**；首次插线会弹窗问"连主机还是虚拟机"，选虚拟机 |
| 权限 | root / sudo（`fastboot`、`mkinitfs`、`dd` 都要） |
| 磁盘 | 只刷机：≈100 MB；自己编内核：源码 249 MB + 构建树约 20–30 GB |
| 工具 | `adb`/`fastboot`、`pmbootstrap`、clang/lld 23、`dtc`、`zstd`、`cpio`（版本见 [`docs/02`](02-tools.md)） |

> Windows 侧 `fastboot` 需要额外驱动，且 `adb reboot bootloader` 后容易认不到设备。
> 直接把 USB 直通给 Linux 虚拟机，省掉这一整类问题。

## 4. 网络

- 设备侧：2.4 GHz WiFi 即可（`whyred` 的 `ath10k` 在 5 GHz 也能用，但 2.4 G 更稳）。
- 主机侧：`pmbootstrap` 要访问 pmOS 镜像源与 `github.com`。
  **`github.com:443` 不通时 `codeload.github.com` 往往可用**，内核 tarball 也可以预置到
  `~/.local/var/pmbootstrap/cache_distfiles/`（见 [`docs/08`](08-install-from-miui.md) 第 2 节）。
- 调试通道：设备起来后走 WiFi SSH（`ssh <用户>@<IP>`）；
  USB gadget 会给对端一块 `172.16.42.0/16` 网卡，手机侧是 `172.16.42.1`。

## 5. 人工介入节点（提前知道什么时候要你动手）

| # | 节点 | 为什么脚本代劳不了 |
|---|---|---|
| 1 | **解锁 Bootloader** | 需小米账号 + 手机屏幕确认 + 等待期 |
| 2 | **进 fastboot**：关机后「音量下 + 电源」 | 从 Linux 里进不去，必须物理按键 |
| 3 | **拔插 USB**（主机 / 虚拟机之间切换） | 物理动作，且要盯着虚拟机的 USB 弹窗 |
| 4 | **首次开机等待 60–120 秒** | phosh 首启会做一次初始化，急不得 |
| 5 | **判断是否继续下一步** | 验证不过就必须停手，这需要人拍板 |
| 6 | **重启后确认是冷启动** | `fastboot boot` 的临时启动与冷启动极易混淆 |

## 6. 动手前自检清单

- [ ] `ro.boot.flash.locked=0`、`fastboot getvar unlocked=yes`
- [ ] `ro.product.device=whyred`
- [ ] 已 dump 自己机器的 boot 分区（64 MB）并存到电脑上
- [ ] 已按 [`releases/CHECKSUMS.md`](../releases/CHECKSUMS.md) 校验要用到的镜像
- [ ] 已读完 [`docs/06`](06-lessons.md) 的铁律
- [ ] 明确这次是 `fastboot boot`（临时、不写分区）还是真刷写
