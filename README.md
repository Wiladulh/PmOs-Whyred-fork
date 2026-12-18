# whyred-linux

> 把一台 Redmi Note 5（代号 **whyred**，SDM636 / 骁龙 636）从 **MIUI 改造成 7×24 内网 Linux 服务器**：
> postmarketOS 内核 `7.0.14-sdm660` + **Landlock** + **满充电压 4.082 V** + 充电限流模块。
>
> 本仓库提供**从 MIUI 开始的全流程**、**可复现的编译链**、**已在真机验证的最终产物**，
> 以及两条刷机路线：① 下载源码自己编译；② 用我们编译好的产物快速刷机。

## 🔴 开始之前（不满足就别动手）

| 门槛 | 怎么确认 | 不满足的后果 |
|---|---|---|
| **Bootloader 已解锁** | `adb shell getprop ro.boot.flash.locked` → `0` | `fastboot flash` 直接被拒 |
| **机型是 whyred** | `adb shell getprop ro.product.device` → `whyred` | 刷了别人的镜像，起不来 |
| **能进 fastboot** | 关机后「音量下 + 电源」→ `fastboot devices` 有序列号 | 无法刷写/救援 |
| **已备份 boot 分区** | 64 MiB，见 [`docs/07`](docs/07-partition-map.md) 第 4 节 | 出问题没有后悔药 |

**未解锁怎么办**：MIUI 里登录小米账号 → 开发者选项绑定设备 → 开「OEM 解锁」→ 官方 **Mi Unlock** 工具解锁。
新账号通常要等约 7 天，**解锁会清空全部数据**。解锁后「OEM 解锁」开关变灰并提示"引导加载程序已解锁"，
这是正常状态，不要再折腾它。

**从 MIUI 装 Linux 会清空 userdata（约 55 GB）**：照片、应用、聊天记录全没，先备份。
只升级 boot（手机已在跑 postmarketOS）则不动数据。

## 这是什么 / 不是什么

- **是**：一条在真机上跑通的改造路径 —— MIUI → postmarketOS → 自编内核（Landlock）→ 降压限充，
  产物可下载、镜像可逐字节复现，可作为同 SoC（sdm630/636/660）机型的参考。
- **不是**：Android ROM，不是一键 root，也不是通用高通刷机教程。只针对 `whyred` + 内核 `7.0.14-sdm660`。
- **风险**：涉及 boot 分区写入，操作不当会进不了系统。按 [`docs/06`](docs/06-lessons.md) 的铁律来，
  每一步都能回退。本项目按原样提供，不附带任何担保。

## 目标机与最终状态

| 项目 | 值 |
|---|---|
| 机型 | Redmi Note 5 / Note 5 Pro（**whyred**，SDM636，6 GB RAM / 64 GB eMMC，A-only 分区） |
| 系统 | postmarketOS edge，`linux-postmarketos-qcom-sdm660` **7.0.14-r2** |
| 内核 | 主线 Linux **7.0.14-sdm660**（上游 `sdm660-mainline/linux` tag `v7.0.14-sdm660`），clang/LLD **23.1.6** 编译 |
| 安全 | `CONFIG_SECURITY_LANDLOCK=y`，`landlock` 在 LSM 链首位 |
| 充电 | DTB `voltage-max-design-microvolt = 4,082,304`（4.082 V，低于原厂 4.408 V） |
| 限流模块 | `qcom_smbx` v2，参数 `charge_end_soc=95` / `charge_resume_soc=85` |
| 引导 | 原厂 aboot 直接引导 `boot` 分区（`/dev/mmcblk1p58`，64 MiB）；**不用** lk2nd |
| 已知边界 | 85–95 循环物理上跑不起来（见 [`docs/09`](docs/09-charge-limit.md) §5）；modem/通话未通；suspend 不可用 |

## 完整链路：从 MIUI 到最终 Linux

```
出厂 MIUI（Android 9 / anti=4 / 已解锁 BL）
   │
   │  ① 装系统   docs/08-install-from-miui.md
   │     pmbootstrap init → install → fastboot flash boot / userdata / erase system
   ▼
postmarketOS 7.0.14-sdm660（能 SSH，rootfs 在 userdata 的 loop 镜像里）
   │
   │  ② 编内核   docs/04-build-from-source.md      ← 要改配置/DTS 才需要，可跳过
   │     clang-23 + ARCH=arm64 LLVM=1 → Image + DTB + 模块 → 打包 boot.img
   ▼
boot-7.0.14-sdm660-landlock.img（Landlock + 4.082 V + 限流模块）
   │
   │  ③ 刷 boot  docs/03-flash-prebuilt.md
   │     备份 → 改 cmdline UUID → 换 rootfs 模块 → fastboot boot 试启动 → dd 分区 → 回读
   ▼
最终状态  ←—— ④ 验收  docs/05-verify.md
```

只想"升级 boot"的，直接从 ③ 开始；全新 MIUI 机器必须从 ① 开始（本仓库的 boot 镜像**不含 rootfs**）。

## 两条路线（按目标选一条）

| 路线 | 适合谁 | 文档 |
|---|---|---|
| **A. 用预编译产物刷机** | 只想拿到 Landlock + 降压限充的成品 | [`docs/03-flash-prebuilt.md`](docs/03-flash-prebuilt.md) |
| **B. 从源码自己编译** | 要改内核配置 / DTS / 充电逻辑 | [`docs/04-build-from-source.md`](docs/04-build-from-source.md) |

两条路线汇合于同一套「备份 → 临时启动验证 → 写 boot 分区 → 回读校验」流程。
编译路线只是多出"产出 Image / DTB / 模块"的前半段。

## 下载预编译产物

二进制不进 Git 仓库，作为 **GitHub Releases** 资产分发（与 `virgo-linux` / `A688T-Linux` 一致）：

- 最新发布：<https://github.com/superfreazy/whyred-linux/releases/latest>
- 本配方对应版本 `v1.0.0`：<https://github.com/superfreazy/whyred-linux/releases/tag/v1.0.0>

下载到 `releases/`（原料放 `build-inputs/`），按 [`releases/CHECKSUMS.md`](releases/CHECKSUMS.md) 校验后再刷：

| 资产 | 用途 |
|---|---|
| `boot-7.0.14-sdm660-landlock.img` | **要刷的 boot 分区镜像**（25,604,096 B，md5 `bb539434…`） |
| `modules-7.0.14-sdm660-nobtf.tar.gz` | 641 个 rootfs 模块，`.BTF` 已剥净，刷 boot 前先换 |
| `qcom_smbx-7.0.14-sdm660-v2.ko.zst` | 充电限流模块单文件。**可选**：上面两个文件里都已经包含它，只在"单独更新这一个模块"时才需要（[`docs/09`](docs/09-charge-limit.md) §3） |
| `initramfs-7.0.14-sdm660.cpio.zst` | 仅精确重建镜像时需要（放 `build-inputs/`） |

> 🔴 **boot 镜像不含 rootfs。** 它只负责内核 + initramfs，用户态由 userdata 里的 loop 镜像提供。
> 全新 MIUI 机器必须先按 [`docs/08`](docs/08-install-from-miui.md) 装好系统。
>
> 🔴 **cmdline 里是构建那台机器的文件系统 UUID**。换机刷之前用
> `scripts/flash/set-cmdline.py` 改成自己的（[`docs/03`](docs/03-flash-prebuilt.md) 第 2 步），
> 否则 initramfs 找不到根分区。

## 前置条件（精要）

- **设备**：whyred 一台、电量 ≥ 50%、USB 数据线、2.4 GHz WiFi。
  Bootloader 已解锁（见开头），`anti=4` 不必处理——本项目不刷原厂固件，不触发 ARB。
- **主机**：Linux x86_64（Ubuntu 24.04 实测），手机 USB 直通给虚拟机；`adb`/`fastboot`；root/sudo。
- **工具**（版本与来源见 [`docs/02`](docs/02-tools.md)）：`pmbootstrap` versi terbaru dari repositori Git Nura (versi/commit dicatat di manifest build), clang/lld **23.1.6**、
  `pahole` 1.25、`dtc`、`zstd`、`cpio`。
- **必读**：[`docs/01`](docs/01-prerequisites.md) 与 [`docs/06`](docs/06-lessons.md) 的铁律。

## 仓库结构

```
.
├── docs/                 说明文档（前置 / 工具 / 刷机 / 编译 / 验收 / 踩坑 / 分区 / 从 MIUI 安装 / 限流模块）
├── config/
│   ├── kernel/           已验证的内核 config（stock 与 landlock）、差异 diff、DTS 与驱动补丁
│   └── device/           设备端最终配置（限流模块参数）
├── scripts/
│   ├── build/            打包 boot 镜像、批量剥 .BTF
│   ├── flash/            改 cmdline UUID、部署限流模块
│   └── verify/           解包校验 boot 镜像（内核 / DTB / initramfs / BTF）
├── releases/             【最终产物目录】从 Releases 下载的镜像 + CHECKSUMS.md（镜像本体不入库）
├── build-inputs/         【编译原料目录】initramfs 等打包输入（本体不入库）
└── legacy/               【废弃区】中间版本的说明（本体不入库，仅留 README 溯源）
```

> 三层隔离：`releases/`（最终使用）→ `build-inputs/`（构建原料）→ `legacy/`（废弃）。
> 编新模块时只读 `releases/` 与 `config/`，不会误拿 legacy 里的中间产物。

## 重要约定（铁律摘要）

1. **判据只看终态**：`uname -r`、SSH 通、`dmesg` 里 BTF 报错为 0、`wlan0` 有地址。
   `fastboot boot ... OKAY`、返回码 0、枚举到 USB、`dd` 回读一致都只是过程信号。
2. **`rmmod qcom_smbx` 是红线**：热卸载触发 `power_supply` use-after-free Oops，
   随后用户态假死，只能物理重启。换模块只走「换文件 + `mkinitfs` + 重启」。
3. **验证通过前不写分区**：先 `fastboot boot` 临时启动，全过再 `dd`。
4. **`aboot` 只读 boot 分区**：改 `extlinux.conf` 或只覆盖 `/boot/boot.img` 都无效。
5. **工具链只用 clang/lld 23.1.6，`make` 必带 `ARCH=arm64`**；模块 `this_module` 必须是 `0x500`。
6. **换内核必须全量剥 `.BTF`**：pahole 版本不一致会让 641 个模块被 `-22` 拒载，WiFi 首当其冲。
7. **充电只看 `qcom-battery/current_now` 与 `iin/icl`**，避开 `USBIN` 挂起窗口（那里的读数是假的）。

## 许可

- 本仓库原创脚本、配置、文档采用 GPL-2.0（见 [LICENSE](LICENSE)）——与内核模块的许可保持一致。
- 第三方组件（Linux 内核、postmarketOS、Alpine、clang/LLVM、pahole）各自遵循其原始许可；
  本仓库只引用下载链接与用法，不重新分发其源码。

## 致谢与参考

- 主线内核：[sdm660-mainline/linux](https://github.com/sdm660-mainline/linux)（tag `v7.0.14-sdm660`）。
- 发行版与设备包：[postmarketOS](https://postmarketos.org/) / `pmaports` 的
  `linux-postmarketos-qcom-sdm660`、`device-xiaomi-whyred`。
- 设备文档：[postmarketOS wiki — Xiaomi Redmi Note 5 (xiaomi-whyred)](https://wiki.postmarketos.org/wiki/Xiaomi_Redmi_Note_5_(xiaomi-whyred))。
- 工具链：LLVM 23（<https://apt.llvm.org/>）、dwarves/pahole、dtc、zstd。
- 同类项目：[virgo-linux](https://github.com/superfreazy/virgo-linux)（小米 Note）、
  [A688T-Linux](https://github.com/superfreazy/A688T-Linux)（联想 A688T）。
