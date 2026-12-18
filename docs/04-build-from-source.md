> **DEPRECATED — DO NOT USE FOR THE CURRENT NURA EDGE IMAGE.** This document describes the previous custom-kernel workflow. Follow [docs/08-install-from-miui.md](08-install-from-miui.md) instead. Do not flash its artifacts or run its commands against the current Nura image.

# 路线 B：从源码编译

> 目标：从上游源码出发，得到与 `releases/boot-7.0.14-sdm660-landlock.img`（md5 `bb539434…`）
> **逐字节相同**的 boot 镜像。
>
> 时间：8 核 x86_64 全量编译约 35 分钟，打包与校验 1 分钟。
> 只改模块不改内核时，可跳过第 2 步的全量编译（见第 5 步）。
> 前提：已读 [`docs/01`](01-prerequisites.md) 与 [`docs/06`](06-lessons.md)。

## 0. 准备工具链

```bash
# LLVM 23 只能从 apt.llvm.org 取，发行版仓库没有
wget -qO- https://apt.llvm.org/llvm-snapshot.gpg.key | sudo tee /etc/apt/trusted.gpg.d/apt.llvm.org.asc >/dev/null
. /etc/os-release
echo "deb http://apt.llvm.org/${UBUNTU_CODENAME}/ llvm-toolchain-${UBUNTU_CODENAME}-23 main" \
  | sudo tee /etc/apt/sources.list.d/llvm-23.list
sudo apt update
sudo apt install -y clang-23 lld-23 llvm-23 pahole zstd device-tree-compiler \
                    gzip cpio python3 bison flex bc libssl-dev libelf-dev

export PATH=/usr/lib/llvm-23/bin:$PATH
clang --version     # 期望 23.1.6
ld.lld --version    # 期望 23.1.6
```

> 🔴 只用 clang/lld 23.1.6，`make` 每次都带 `ARCH=arm64`。用 GCC 或别的版本，
> 模块的 `struct module` 会差 64 字节，设备内核直接 `Invalid module format`。

## 1. 取源码

```bash
mkdir -p ~/whyred && cd ~/whyred
wget https://github.com/sdm660-mainline/linux/archive/refs/tags/v7.0.14-sdm660.tar.gz
sha512sum v7.0.14-sdm660.tar.gz
# 期望 83f7e717b8adc9049e828a27629e7347be2fa0aef6c8404608059410cebaafa0c2659317b615634fbd5d83f9a245bcf1a64e5d2cd0d8e3ec8aeaa3dcf0e51298
tar xzf v7.0.14-sdm660.tar.gz
export SRC=~/whyred/linux-7.0.14-sdm660
```

包内目录名没有前导 `v`（`linux-7.0.14-sdm660`），这是上游打包方式。

## 2. 配置并编译内核

```bash
cd $SRC
cp ~/whyred/whyred-linux/config/kernel/config-7.0.14-sdm660-landlock .config

export PATH=/usr/lib/llvm-23/bin:$PATH
make ARCH=arm64 LLVM=1 olddefconfig
make -j$(nproc) ARCH=arm64 LLVM=1 Image
```

**验收（编完立刻做）：**

```bash
ls -l arch/arm64/boot/Image                                  # 32,483,840 B
grep -cE 'landlock_(create_ruleset|add_rule|restrict_self)' System.map   # 3
./scripts/extract-ikconfig vmlinux | grep -E 'LANDLOCK|SECURITY_NETWORK' # 都是 =y
```

用同一套工具链时 `Image` 的 md5 是 `9ba5333d715b8d570f0cab9a2d386122`。

配置的来源与差异（只有 34 行）见 [`config/kernel/README.md`](../config/kernel/README.md)。
如果要从设备自己的配置出发：`ssh <device> 'zcat /proc/config.gz' > .config`，
再打开 `CONFIG_SECURITY_LANDLOCK=y`（会强制 `CONFIG_SECURITY_NETWORK=y`）。

## 3. 编 DTB（满充电压 4.082 V）

```bash
cd $SRC
patch -p1 < ~/whyred/whyred-linux/config/kernel/patches/0001-dts-whyred-charge-voltage.patch
make ARCH=arm64 LLVM=1 qcom/sdm636-xiaomi-whyred.dtb
# 产出 arch/arm64/boot/dts/qcom/sdm636-xiaomi-whyred.dtb，57,249 B，md5 3f9b7652…
```

```bash
dtc -I dtb -O dts arch/arm64/boot/dts/qcom/sdm636-xiaomi-whyred.dtb | grep -A1 voltage-max
# voltage-max-design-microvolt = <0x3e4a80>;   ← 0x3e4a80 = 4,082,304 µV
```

> 不改也能启动，只是满充电压维持 4.408 V。要改就改 DTS 让 `dtc` 去算，
> **不要**手改二进制再心算十六进制（`0x3e4a80` 是 4.082 V，不是 4.15 V）。

## 4. 准备 initramfs

**A. 用仓库提供的（推荐，能精确复现 `bb539434…`）**

```bash
curl -fL -o build-inputs/initramfs-7.0.14-sdm660.cpio.zst \
  https://github.com/superfreazy/whyred-linux/releases/download/v1.0.0/initramfs-7.0.14-sdm660.cpio.zst
md5sum build-inputs/initramfs-7.0.14-sdm660.cpio.zst   # 0e354994…
```

**B. 在设备上重建**（改了模块时用这个）

前提：`/lib/modules/7.0.14-sdm660` 里已经是剥过 BTF 的模块（整包替换见 [`docs/03`](03-flash-prebuilt.md) §3.1）。
如果你刚编了新的 `qcom_smbx.ko.zst`，先把它放进去：

```bash
# 设备上
sudo cp qcom_smbx-7.0.14-sdm660-v2.ko.zst \
        /lib/modules/7.0.14-sdm660/kernel/drivers/power/supply/qcom_smbx.ko.zst
sudo depmod -a 7.0.14-sdm660
sudo mkinitfs                    # 只重建 /boot/initramfs
# 取出 /boot/initramfs 作为 --initramfs 输入
```

> 🔴 **不要在这里跑 `boot-deploy`。** 它会用 `/boot/vmlinuz`（内核包安装的那份，没有 Landlock）
> 重建 `/boot/boot.img`。本路线的 boot 镜像由第 6 步的 `pack-boot-img.py` 生成，
> 内核来自你刚编的 `Image`，不需要 `boot-deploy` 插手。

## 5. 编充电限流模块（可选）

```bash
cd $SRC
patch -p1 < ~/whyred/whyred-linux/config/kernel/patches/0002-qcom_smbx-charge-limiter.patch
export PATH=/usr/lib/llvm-23/bin:$PATH
make ARCH=arm64 LLVM=1 modules_prepare
make -j$(nproc) ARCH=arm64 LLVM=1 drivers/power/supply/qcom_smbx.ko

# 验收三件套
llvm-readelf -SW drivers/power/supply/qcom_smbx.ko | grep this_module   # 必须 000500
modinfo drivers/power/supply/qcom_smbx.ko | grep vermagic               # 7.0.14-sdm660 SMP preempt mod_unload aarch64
modinfo drivers/power/supply/qcom_smbx.ko | grep parm                   # charge_end_soc / charge_resume_soc

# 剥 BTF 并压缩
llvm-objcopy --remove-section=.BTF drivers/power/supply/qcom_smbx.ko
zstd -19 -q -f -o qcom_smbx.ko.zst drivers/power/supply/qcom_smbx.ko
```

模块行为与参数见 [`docs/09`](09-charge-limit.md)。

编出来的 `.ko.zst` 要进 initramfs 才算生效：按第 4 步 B 把它放进 `/lib/modules/…/qcom_smbx.ko.zst`
→ `depmod` → `mkinitfs`，然后拿新的 `/boot/initramfs` 回第 6 步打包。

## 6. 打包 boot 镜像

```bash
python3 scripts/build/pack-boot-img.py \
  --template <你自己的原厂 boot.img> \
  --image  $SRC/arch/arm64/boot/Image \
  --dtb    $SRC/arch/arm64/boot/dts/qcom/sdm636-xiaomi-whyred.dtb \
  --initramfs build-inputs/initramfs-7.0.14-sdm660.cpio.zst \
  -o boot-new.img
```

`--template` 只用来继承 header（cmdline、地址、`page_size=4096`）。用自己机器的 dump，
它同时带来你自己的 `pmos_boot_uuid` / `pmos_root_uuid`：

```bash
sudo dd if=/dev/mmcblk1p58 of=/tmp/boot-stock.img bs=4M status=progress
```

脚本做两件必须做的事：拼 `gzip -n -9 -c(Image) + DTB`，并**更新 header 偏移 8 的 `kernel_size`**。

## 7. 校验

```bash
python3 scripts/verify/verify-boot-img.py boot-new.img \
  --expect-version 7.0.14-sdm660 --expect-voltage 4082304
```

期望：

```
kernel     : gzip OK, stream 12888231 B -> 32483840 B Image
dtb        : 57249 bytes, magic OK
  voltage  : 4082304 uV (expect 4082304) OK
ramdisk    : zstd OK, 29225984 bytes of cpio
modules    : 26 found in initramfs
  with BTF : 0
RESULT     : PASS
```

```bash
md5sum boot-new.img      # 用仓库的 initramfs + 同样工具链 → bb539434ec8239d9f15f6c91b92adde9
```

不一致时按顺序查：`Image` 的 md5 → DTB 是否 57,249 B 且电压正确 → initramfs 的 md5 →
模板 header 的 cmdline 是否被改过。

## 8. 刷入

编译只产出镜像，刷机步骤见 [`docs/03`](03-flash-prebuilt.md) 第 4–8 步
（先 `fastboot boot` 临时验证，通过后再写分区）。

## 9. 人工介入节点

| # | 步骤 | 需要人做什么 |
|---|---|---|
| 1 | 0 | 装 LLVM 23，确认 `clang --version` 是 23.1.6 |
| 2 | 1 | 校验源码 tarball 的 sha512 |
| 3 | 2 | 看 `Image` 大小与 System.map 里的三个 landlock 符号 |
| 4 | 3 | 确认 DTB 电压是 `0x3e4a80` |
| 5 | 4B | 在设备上 `mkinitfs`（需要设备在线） |
| 6 | 7 | 看 `RESULT: PASS` 并对 md5 |
