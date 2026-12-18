# 从 MIUI 装 postmarketOS（全流程起点）

> 目标：把一台**出厂 MIUI** 的 whyred 变成能 SSH 登录的 postmarketOS（内核 `7.0.14-sdm660`）。
> 这是整条链路的第 0 步——本仓库的 boot 镜像**不含 rootfs**，没有这一步，后面刷什么都进不去系统。
>
> 🔴 **会清空 userdata（约 55 GB）**：照片、应用、微信记录全没。先备份。
> 🔴 前提：Bootloader 已解锁（[`docs/01`](01-prerequisites.md) §0）。未解锁不要往下看。
> 🔴 本流程**不刷**原厂固件、不刷 `vbmeta`、不碰 `antirbpass`（whyred 上根本没有这个分区），
> 因此不会触发 ARB 熔断。

## 0. 先确认三件事

```bash
adb devices                       # 能看到序列号
adb shell getprop ro.product.device      # whyred
adb shell getprop ro.boot.flash.locked   # 0
adb shell getprop ro.build.version.release   # 9（MIUI 9.9.3 实测）
```

顺手把 fastboot 侧的变量一次读完（**只读，不改任何东西**）：

```bash
adb reboot bootloader
fastboot getvar anti              # 4
fastboot getvar unlocked          # yes
fastboot getvar current-slot      # 空 → A-only，无 A/B
fastboot getvar max-download-size # 512MB
fastboot reboot                   # 回 MIUI，稍后正式刷
```

## 1. 主机准备 `pmbootstrap`

建议在 Linux 主机运行 `pmbootstrap`；WSL 并非官方支持环境。安装依赖并从 Nura 官方 Git 仓库安装当前版本：

```bash
sudo apt install -y python3 git openssl procps kpartx cryptsetup parted e2fsprogs android-sdk-platform-tools
git clone --depth=1 https://gitlab.nura.eco/nura/pmbootstrap.git ~/pmbootstrap
mkdir -p ~/.local/bin
ln -s "$HOME/pmbootstrap/pmbootstrap.py" ~/.local/bin/pmbootstrap
export PATH="$HOME/.local/bin:$PATH"
pmbootstrap --version
```

不要固定写死旧版本号；构建时使用的版本和 Git commit 应记录在产物的 `FIRMWARE-MANIFEST.txt`。

## 2. `pmbootstrap init`

```bash
pmbootstrap init
```

交互选项（本项目验证过的组合）：

| 选项 | 值 |
|---|---|
| vendor | `xiaomi` |
| device codename | `whyred` |
| 用户界面 | `none`（headless，无 GUI） |
| init 系统 | `systemd` |
| 并行编译任务 | `2`（内存 8 GB 的 VM 上稳妥值） |
| 时区 | `Asia/Jakarta` |

> `edge` 分支的内核就是 **7.0.14**（wiki 页面上写的 6.14 是旧信息）。
> 本项目的所有产物都绑定这个版本。

### 网络不通时的处理

`pmbootstrap` 要拉内核源码 tarball（249 MB）。若 `github.com:443` 超时：

1. `codeload.github.com` 通常仍可用，可手工下载后放进缓存目录；
2. 目录是 `~/.local/var/pmbootstrap/cache_distfiles/`，文件名必须是 `linux-v7.0.14-sdm660.tar.gz`；
3. 校验 sha512 必须是 `83f7e717…`（完整值见 [`docs/02`](02-tools.md) §3），不一致说明下坏了。

```bash
curl -fL -o ~/.local/var/pmbootstrap/cache_distfiles/linux-v7.0.14-sdm660.tar.gz \
  https://codeload.github.com/sdm660-mainline/linux/tar.gz/refs/tags/v7.0.14-sdm660
sha512sum ~/.local/var/pmbootstrap/cache_distfiles/linux-v7.0.14-sdm660.tar.gz
```

## 3. 配置 SSH 公钥并执行 `pmbootstrap install`

当前 pmbootstrap 使用配置项注入 SSH 公钥，不再使用旧式 `install --files` 参数。官方配置说明：<https://docs.nura.eco/pmbootstrap/main/ssh-keys.html>

```bash
pmbootstrap config ssh_keys True
pmbootstrap config ssh_key_glob "$HOME/.ssh/id_ed25519.pub"
pmbootstrap install
```

确保 `~/.ssh/id_ed25519.pub` 是公钥文件；不要将私钥放入镜像或仓库。

- 约 30 分钟，headless 的 `ui=none` 不会安装 phosh 桌面；耗时取决于 rootfs 包下载与安装。
- 产物：`boot.img`（≈25 MB）+ `xiaomi-whyred.img`（sparse ≈1.9 GB）。
- 这一步**不编译内核**：直接用 pmOS 官方预编译的 `linux-postmarketos-qcom-sdm660-7.0.14-r2`。
  想自己编，见 [`docs/04`](04-build-from-source.md)。

## 4. 刷写：三步，不多不少

📌 **人工节点 ①**：手机关机 → 「音量下 + 电源」→ 进 fastboot → USB 插到 Linux 主机（或直通给 VM）。

```bash
# ① 内核（boot 分区）
pmbootstrap flasher flash_kernel
# ② 根文件系统（写进 userdata，sparse 分片推送）
pmbootstrap flasher flash_rootfs --partition userdata
# ③ 抹掉 Android 的 system，避免它干扰
fastboot erase system
# ④ 重启
fastboot reboot
```

等价的原生 fastboot 写法（`flasher` 内部就是这两条）：

```bash
fastboot flash boot boot.img
fastboot flash userdata xiaomi-whyred.img
fastboot erase system
fastboot reboot
```

> **不需要** `flash_vbmeta`。whyred 的安装只需要这三步；`pmbootstrap install` 打印的 vbmeta 提示
> 是通用模板，本机不用执行。
> **不要**刷 `antirbpass`：那是别的机型走 SD 卡引导用的，whyred 没有这个分区，也没有外置 SD。

## 5. 首次开机

📌 **人工节点 ②**：拔线 → 按电源开机 → **等 60–120 秒**（phosh 首启要做一次初始化）。

```bash
# USB gadget 会给主机一块 172.16.42.0/16 的网卡，手机侧是 172.16.42.1
ping -c3 172.16.42.1
ssh <用户名>@172.16.42.1 'uname -r; uptime; systemctl --failed --no-legend'
```

**唯一成功判据** = `uname -r` 返回 `7.0.14-sdm660` + SSH 通 + `systemctl --failed` 为空。
USB 枚举到 `18d1:d001`、`Sending OKAY`、返回码 0 都不算。

## 6. 装完之后的状态（后续步骤的起点）

| 项 | 实测值 |
|---|---|
| 内核 | `7.0.14-sdm660`（`#3-postmarketos-qcom-sdm660`） |
| rootfs | 在 userdata 的 loop 镜像上：`/` 49.3 GB，可用 44.7 GB |
| 模块 | `/lib/modules/7.0.14-sdm660`（641 个 `.ko.zst`，**全部带 `.BTF`**） |
| 显示 | phosh 正常（选了 `console` 则无图形） |
| WiFi | 若 init 里填了 SSID，开机会自动连；否则 `nmtui` / `iwctl` 手动连 |
| 数据 | userdata 已被清空，原 MIUI 数据不可恢复 |

到这里，一台「能跑 Linux 的 whyred」就有了。接下来按需选择：

| 想要 | 去做 |
|---|---|
| 只要能用，不改内核 | 到此为止 |
| 要 **Landlock**（沙箱 LSM） | [`docs/04`](04-build-from-source.md) 编内核 → [`docs/03`](03-flash-prebuilt.md) 刷入 |
| 要**降低满充电压**（4.408 V → 4.082 V） | 同上（DTB 补丁在 `config/kernel/patches/0001`） |
| 要**按电量停充** | [`docs/09`](09-charge-limit.md) |
| 想直接用我们编好的 | [`docs/03`](03-flash-prebuilt.md) |

## 7. 回退到 MIUI

本流程没有备份原厂 system/userdata（已被覆盖），回退需要 **MIUI 官方线刷包**（Fastboot 版）：

```bash
# 解压官方包后（内含 flash_all.sh）
./flash_all.sh          # 会重新写回全部分区，包括 boot / system / userdata
```

> 线刷包会顺带把 ARB 计数器按包内版本处理。whyred 出厂 `anti=4`，只要不刷更高 anti 的包就不会熔断。
