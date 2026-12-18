# 工具清单（版本 / 来源）

> 第三方工具只列版本与下载地址，源码与二进制不随本仓库分发。
> 下表所有版本都是本项目真机验证过的组合，**换版本前先读 [`docs/06`](06-lessons.md) 第一节**。

## 1. 刷机与主机工具

| 工具 | 版本 | 来源 / 安装 |
|---|---|---|
| Android Platform Tools（`adb` / `fastboot`） | 验证用 34.0.5 / 34.0.4 | <https://developer.android.com/tools/releases/platform-tools> |
| `pmbootstrap` | versi terbaru dari Git Nura; versi dan commit dicatat di `FIRMWARE-MANIFEST.txt` | <https://gitlab.nura.eco/nura/pmbootstrap>；`git clone --depth=1 https://gitlab.nura.eco/nura/pmbootstrap.git`，然后将 `pmbootstrap.py` 软链到 `~/.local/bin/pmbootstrap` |
| Python 3 | 3.10+ | <https://www.python.org/downloads/>；`scripts/` 下的打包 / 改 cmdline / 校验脚本用 |
| `dtc`（device tree compiler） | 1.6.x+ | `apt install device-tree-compiler`；源码 <https://git.kernel.org/pub/scm/utils/dtc/dtc.git> |
| `zstd` | 1.5.x+ | `apt install zstd`；initramfs 与 `.ko.zst` 都是 zstd 压缩 |
| `cpio` | 2.13+ | `apt install cpio`；解 initramfs |
| `gzip` | 1.12+ | 系统自带；打包内核时固定用 `gzip -n -9 -c` |
| `md5sum` / `sha256sum` | coreutils | 校验产物，**刷机前必用** |

## 2. 交叉编译工具链（唯一可用组合）

| 用途 | 工具 | 版本 | 来源 |
|---|---|---|---|
| 内核编译 | **clang + lld + llvm** | **23.1.6** | <https://apt.llvm.org/> 的 `llvm-23` 源：`apt install clang-23 lld-23 llvm-23` |
| BTF 生成 / 校验 | `pahole`（dwarves） | 1.25 | `apt install pahole`；源码 <https://git.kernel.org/pub/scm/devel/pahole/pahole.git> |
| 剥 BTF / 看段表 | `llvm-objcopy`、`llvm-readelf` | 随 `llvm-23` | 同上 |
| 内核配置 | `make` + `bc` + `bison` + `flex` + `libssl-dev` + `libelf-dev` | 系统包 | `apt install build-essential bc bison flex libssl-dev libelf-dev` |

```bash
export PATH=/usr/lib/llvm-23/bin:$PATH
clang --version     # 期望 23.1.6
ld.lld --version    # 期望 23.1.6
```

> 🔴 **不要用 GCC，也不要用别的 clang 版本。** 设备内核由 Alpine clang 23.1.3 + `CONFIG_CFI=y`
> 编译，`struct module` 布局与编译器绑死。GCC 编出来的模块 `.gnu.linkonce.this_module` 是 `0x4c0`，
> 别的 clang 是 `0x540`，设备内核要 **`0x500`（1280 B）**——差 64 字节就 `Invalid module format` 拒载，
> 且不告诉你原因。

## 3. 内核与设备源码

| 组件 | 版本 / tag | 来源 |
|---|---|---|
| 主线内核（sdm660） | `v7.0.14-sdm660` | <https://github.com/sdm660-mainline/linux> |
| 内核包配方 | `linux-postmarketos-qcom-sdm660` **7.0.14-r2** | Nura `pmaports` → `device/testing/linux-postmarketos-qcom-sdm660/APKBUILD` |
| 设备包 | `device-xiaomi-whyred` | postmarketOS `pmaports` → `device/testing/device-xiaomi-whyred` |
| 设备文档 | — | <https://wiki.postmarketos.org/wiki/Xiaomi_Redmi_Note_5_(xiaomi-whyred)> |

内核源码 tarball 的 sha512：`83f7e717b8adc9049e828a27629e7347be2fa0aef6c8404608059410cebaafa0c2659317b615634fbd5d83f9a245bcf1a64e5d2cd0d8e3ec8aeaa3dcf0e51298`。

## 4. 系统镜像与固件

| 组件 | 版本 | 来源 / 说明 |
|---|---|---|
| postmarketOS 用户态 | edge 分支，内核 `7.0.14-sdm660` | `pmbootstrap init` 选 `xiaomi-whyred`；`pmbootstrap install` 生成（见 [`docs/08`](08-install-from-miui.md)） |
| 用户界面 | `none`（无 GUI，headless） | 与本仓库 headless 构建配置一致，见 [`docs/08`](08-install-from-miui.md) 第 2 节 |
| WiFi / GPU 固件 | 由 `device-xiaomi-whyred` 依赖带入 | 无需手工放置 |
| initramfs | `mkinitfs`（pmOS 自带）生成 | 打包 boot 镜像时的 ramdisk 来源 |

> 本项目**不需要**原厂固件包（MIUI 线刷包）、不需要 `antirbpass`、也不需要刷 `vbmeta`。
> 装 Linux 全程不触碰原厂 bootloader 与 ARB 计数器。
