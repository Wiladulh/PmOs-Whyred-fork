> **DEPRECATED — DO NOT USE FOR THE CURRENT NURA EDGE IMAGE.** This document describes the previous custom-kernel workflow. Follow [docs/08-install-from-miui.md](08-install-from-miui.md) instead. Do not flash its artifacts or run its commands against the current Nura image.

# 分区与引导布局

> whyred 是 **A-only**（无 A/B 槽）、**GPT 分区表**、**无外置 SD 卡**。
> 本项目只碰 `boot` 分区；rootfs 在 `userdata` 里的 loop 镜像上。
> 偏移与分区号以你机器的 `by-name` 为准，本文只列本项目涉及的部分。

## 1. 关键分区

| 分区（by-name） | 设备节点 | 大小 | 本项目是否碰 |
|---|---|---|---|
| `boot` | `/dev/mmcblk1p58` | 64 MiB | ✅ **刷机只写这里** |
| `userdata` | `/dev/mmcblk1p59`（以 `by-name` 为准） | ≈55 GiB（`0xCD77F7E00`） | ⚠️ 装 pmOS 时写入（会清空），之后 rootfs 在里面 |
| `system` | — | — | ⚠️ 装 pmOS 时 `fastboot erase system` |
| `vbmeta` / `vbmetabak` | — | 64 KiB 级 | ❌ 不刷（whyred 不需要） |
| `aboot` / `xbl` / `tz` / `modem` / `persist` 等 | — | — | ❌ **一律不动**（动了会变砖或丢基带校准） |

> `antirbpass` 分区在 whyred 上**不存在**。网上一些 whyred 教程里的
> `fastboot flash antirbpass dummy.img` 是给别的机型走 SD 卡引导用的，本机不适用。

## 2. boot 分区内部布局

```
偏移 0        1 page (4096 B)  Android boot header v0
                              ├ kernel_size   @ 8   = 12,945,480
                              ├ kernel_addr   @ 12  = 0x8000
                              ├ ramdisk_size  @ 16  = 12,649,023
                              ├ ramdisk_addr  @ 20  = 0x1000000
                              ├ page_size     @ 36  = 4096
                              └ cmdline       @ 64  (512 B, 含 pmos_*_uuid)
4096          kernel 字段       gzip(Image) + 追加 DTB        （12,945,480 B）
12,951,552    ramdisk 字段      zstd 压缩的 cpio initramfs     （12,649,023 B）
25,600,575    ── 镜像结束 ──
64 MiB        分区末尾（其余为旧内容残留，属正常）
```

**aboot 只解析这个 header**，然后按 `kernel_size` / `ramdisk_size` 取两段数据。
所以内核变大而不改 `kernel_size`，DTB 会被截断、ramdisk 错位——这是"刷完黑屏"的头号原因。

## 3. rootfs 在哪里

装完 postmarketOS 之后，`userdata` 里是一个 loop 镜像：

```
/dev/mmcblk1p59 (userdata, ≈55 GiB)
└── 文件系统
    └── xiaomi-whyred.img (sparse, 逻辑 ≈2.9 GiB)
        ├── p1  boot 相关
        └── p2  ext4 rootfs  ← 挂载为 /（≈49.3 GiB 可用 44.7 GiB）
```

因此：

- `pmos_root_uuid` 是**这个 loop 里文件系统的 UUID**，用 `findmnt -no UUID /` 取，
  不要去分区表里找；
- 重刷 boot 不会影响 rootfs；
- 想重装系统就重走 [`docs/08`](08-install-from-miui.md)，会重新写 userdata。

## 4. 备份（刷机前必做）

```bash
# 设备上：boot 分区整段
sudo dd if=/dev/mmcblk1p58 of=/root/bootpart-stock.img bs=4M status=progress
md5sum /root/bootpart-stock.img          # 记下来

# 顺手把 /boot 与模块树也留一份
sudo cp -a /boot/boot.img /root/boot.img.stock
sudo tar cf /root/modules-stock.tar -C /lib/modules 7.0.14-sdm660
```

把 `bootpart-stock.img` 拷到电脑上。回退：

```bash
sudo dd if=/root/bootpart-stock.img of=/dev/mmcblk1p58 bs=4M conv=fsync && sync
```

> **MIUI 状态下拿不到这份备份**：国行 MIUI 没有 root，`adb shell dd` 会 `Permission denied`。
> 两条路：① 先临时刷一个 recovery，在 recovery 里 `dd`；② 直接装 pmOS，装完立刻做上面这份备份
> （注意此时 `boot` 已经是 pmOS 的镜像，不是原厂的了——要原厂 boot 只能走路线 ①）。

## 5. 自查命令

```bash
# 分区表与分区号（设备上，需要 root）
ls -l /dev/block/by-name/ | sed -n '1,40p'
cat /proc/partitions

# 分区大小
sudo blockdev --getsize64 /dev/block/by-name/boot

# fastboot 侧（只读）
fastboot getvar all 2>&1 | grep -E 'partition-type:|partition-size:|current-slot|anti|max-download'
```

`current-slot` 为空、`partition-type:boot` 存在、`anti: 4`，就说明是标准的 A-only whyred。

## 6. 不要做的事

- **不要** `fastboot flash` 任何 `aboot` / `xbl` / `tz` / `modem` / `persist` 分区。
- **不要**为了"清干净"去 `fastboot erase userdata`——pmOS 的 rootfs 就在里面。
- **不要**在 lk2nd 之类二次引导环境里刷 boot（whyred 不需要 lk2nd，原厂 aboot 直接引导）。
- **不要**跨机型套用本文的分区号：`mmcblk1p58` 是这台机器的，换机型请先用第 5 节自查。
