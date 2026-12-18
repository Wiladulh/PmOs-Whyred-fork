> **LEGACY REFERENCE ONLY — NOT AN INSTALLATION GUIDE FOR THE CURRENT NURA EDGE IMAGE.** The observations below describe the retired custom 7.0.14 kernel and manual flashing workflow. Do not apply its partition numbers, module operations, kernel assumptions or commands to the current Nura build. Follow [docs/08-install-from-miui.md](08-install-from-miui.md) for the active build path.

# 经验教训与踩坑总结

> 只列**最终结论与操作规则**，不复述调试经过。每条都在本机真实踩过，造成过返工或变砖风险。
> 步骤类内容在 `docs/03` / `docs/04` / `docs/08`，本文不重复。

## 一、刷机与引导铁律（最高优先级）

1. **`rmmod` / `modprobe -r qcom_smbx` 是绝对红线。** 热卸载充电驱动会触发
   `power_supply` use-after-free：`power_supply_unregister` 警告 → `NULL pointer dereference @ 0x1ac`
   → `Oops` in `notifier_call_chain`。随后用户态假死（`logind` 的 `CreateSession` 全超时，
   SSH 认证通过但 shell 永不开），**只能物理长按电源键**。换模块只走「替换文件 + `mkinitfs` + 重启」。
2. **验证通过前不写分区。** `fastboot boot` 是免费的；写坏 boot 只能靠备份或拆机。
3. **`aboot` 只认 boot 分区（`/dev/mmcblk1p58`）。** 只改 `/boot/boot.img` 或 `extlinux.conf`
   不生效，必须 `dd` 到分区并回读 md5。
4. **回读校验用块数算。** 镜像 25,604,096 B = 6251 × 4096。整段 64 MB 分区算 md5 一定对不上
   （后半段是旧残留），那不是写失败。
5. **从 postmarketOS 里进不去 fastboot。** `adb reboot bootloader` / `reboot bootloader` 无效，
   必须物理「音量下 + 电源」。
6. **改 `/lib/modules` 必须 `mkinitfs`（+ `boot-deploy`）。** initramfs 内嵌一份模块副本，
   会先于 rootfs 加载；不重建等于没改。
   ⚠️ 反过来也成立：`boot-deploy` 会用 `/boot/vmlinuz`（内核包安装的那份）重建 `boot.img`，
   所以在已经刷入本项目镜像的机器上跑它，**会把内核换回没有 Landlock 的原版**。
   顺序只能是"先装模块 → 再刷 boot"，不能反。
7. **boot 镜像不是通用的。** cmdline 里的 `pmos_boot_uuid` / `pmos_root_uuid` 是构建机的
   文件系统 UUID，换机刷必须先改，否则 initramfs 找不到根分区。

## 二、工具链与编译

8. **`struct module` 大小是硬门槛。** 设备内核要求 `.gnu.linkonce.this_module` = **`0x500`（1280 B）**。
   GCC 编出来是 `0x4c0`，clang-18 或"漏了 `ARCH=arm64`"是 `0x540`。差 64 字节 →
   `Invalid module format` / `ENOEXEC`，且不告诉你原因。
9. **工具链只有一条：clang/lld 23.1.6 + `ARCH=arm64 LLVM=1`。** 设备内核由 Alpine clang 23.1.3 +
   `CONFIG_CFI=y` 编译，CFI 与 `struct module` 布局绑死在编译器上。
10. **每次 `make` 都要带 `ARCH=arm64`**，包括 `olddefconfig`。漏一次会被解析成 x86，
    配置看起来正常、编出来的东西全是废的，报错信息也完全对不上病因。
11. **vermagic 必须逐字匹配**：`7.0.14-sdm660 SMP preempt mod_unload aarch64`。
    `CONFIG_LOCALVERSION="-sdm660"` 已在 config 里，命令行**不要**再追加，否则变 `-sdm660-sdm660`。
12. **`/proc/config.gz` 才是设备真实配置。** 源码树里留下的 `.config` 可能是上一次实验的残留，
    拿它编出来的内核"能启动但不匹配"。

## 三、BTF 与模块（最容易返工的一类）

13. **`.BTF` 不匹配是全局问题，不是单模块问题。** 内核与模块由不同版本 `pahole` 生成 BTF 时，
    模块加载返回 `-22`：`failed to validate module [x]: -22` / `BPF: Invalid name`。
    重编内核（pahole 1.25）后，rootfs 里 641 个原厂模块（pahole 1.32）**全部**会被拒载。
    一个一个剥是打地鼠，**要一次性全量剥**。
14. **满屏 `failed to validate module` ≠ 死机。** 那是拒载后反复重试在刷日志，屏幕息屏只是休眠，
    系统一直活着（SSH 还能进）。先看 `dmesg` 具体报错，别急着刷第二遍。
15. **"上次剥没剥 BTF"必须实测，不能凭记忆。** 解包镜像数段数：老内核（pahole 1.32）
    的原厂模块天然匹配，根本不用剥；只有重编内核（pahole 1.25）才需要全量剥。
16. **`.BTF_ids` 不是 `.BTF`。** `nf_nat` / `nf_conntrack` 只带 16 字节的 `.BTF_ids`（正常段）。
    用 `grep '\.BTF'` 会把它们误判成"没剥干净"，必须按段名精确匹配：
    `llvm-readelf -S mod.ko | sed -n 's/^ *\[ *[0-9]*\] *\([^ ]*\) .*/\1/p' | grep -x '.BTF'`。
17. **设备上没有 `readelf` / `zstd` / `objcopy`。** 在设备上 `readelf -S | grep -c .BTF`
    会因为命令不存在返回 0，看起来像"已经剥了"，是假象。判断一律在电脑上做。
18. **剥 `.BTF` 只删调试信息**：不改 vermagic、不改行为、不改 `this_module` 大小。
    它是让新 pahole 内核接受旧 pahole 模块的唯一手段，不是 hack。

## 四、打包与镜像

19. **内核变大必须同步改 `kernel_size`（header 偏移 8）。** 字段偏移：
    `kernel_size`@8、`kernel_addr`@12、`ramdisk_size`@16、`ramdisk_addr`@20。
    内核从 12,830,395 长到 12,945,480 而不改，aboot 会按旧长度截断——DTB 被切尾、ramdisk 错位，
    症状是黑屏或"起来了但没 WiFi"。
20. **`kernel` 字段 = `gzip(Image) + 追加 DTB`，gzip 参数固定 `-n -9 -c`**
    （`XFL=02`、`OS=03`、mtime=0）。参数变了镜像就不是同一个字节流，无法用 md5 复现。
21. **`page_size` 是 4096**，不是 Android 常见的 2048。用错对齐，ramdisk 偏移就错。
22. **电压换算用工具，别心算。** `0x3e4a80` = 4,082,304 µV（4.082 V），不是 4.15 V；
    4.15 V 是 `0x3f52f0`。改电压请改 DTS 让 `dtc` 算，或 `python3 -c 'print(hex(4150000))'`。
23. **DTB 从源码编出来与设备里的原厂 DTB 一致**（57,249 B），只有电压那 3 个字节不同。
    所以"改 DTB"应该改 DTS 重新编，而不是 `fdtput` 手改二进制。

## 五、充电与判据（判据错一次，结论全错）

24. **挂起窗口内的 `vbat` / `ibat` / `capacity` 全是假读数。** `USBIN_SUSPEND` 生效后电量计
    读数会冻结/虚高（读到 4.44 V 而实际 4.24 V）。这个窗口里做的任何"在充电/在放电"判断都不可信。
25. **`online` 从 0 变 1 不等于真的在取电。** 要看 `iin` 和 `icl`。`online=1` + `iin=0` +
    `icl` 被 AICL 压到 25 mA + `cst=Full` 锁存，是"看起来恢复了、实际没充电"的经典组合。
26. **判据只来自物理层**：`qcom-battery/current_now`（本项目实测约定：**负=放电、正=充电**）+
    `iin`/`icl`。不要用 `charger/status`、`current_max` 的回读值——那是驱动想设的值，不是实际电流。
27. **满载放电测试是识别假读数的好办法。** 怀疑"在放电"时，双核 `sha256sum` 满载 5 分钟：
    电压不降反升，就说明读数在骗你。
28. **`USBIN_SUSPEND` 不切断 VBUS 对整机的供电。** USB 常插时系统负载直接吃 VBUS，电池不放电、
    永远浮在满电，所以「85→95 循环」物理上跑不起来。软件层再改 C 代码也修不好。
    要真的少充，只能降 DTB 的恒压目标（本项目取 4.082 V）。

## 六、安装（pmbootstrap）与网络

29. **`pmbootstrap` 只能在 Linux 上跑**，官方明确不支持 WSL。
30. **`github.com:443` 不通时 `codeload.github.com` 往往可用**；内核 tarball 可预置到
    `~/.local/var/pmbootstrap/cache_distfiles/linux-v7.0.14-sdm660.tar.gz`，sha512 必须是 `83f7e717…`。
31. **whyred 不需要刷 `vbmeta`，也没有 `antirbpass` 分区。** wiki 的三步
    （`flash_kernel` / `flash_rootfs --partition userdata` / `erase system`）就够；
    `pmbootstrap install` 打印的 vbmeta 提示是通用模板。
32. **`fastboot getvar` 的第一行可能是 `< waiting for any device >`。**
    解析时按 `anti: *[0-9]+` 提取，别把首行当返回值——本项目曾因此触发安全检查、自动回 MIUI。
33. **刷完不要按"仅 900MB 可用"去扩容。** 系统会自动占满 userdata：`/` 挂到 loop 镜像上，
    49.3 GB 可用 44.7 GB，`-E` 扩容不需要。
34. **密集 SSH 重连会被节流**：TCP 通、认证过、命令没输出。单连接、慢操作；
    出现"认证成功但会话打不开"先等，别反复重连。

## 七、判断纪律（贯穿所有操作）

35. **先拿日志再改东西。** 一次只改日志指出的那一个点，禁止无日志试错。
36. **同一个报错出现在 20 个模块上，答案不是修 20 次，是找共同前提。**
37. **用户给的拓扑/现象当硬约束。** "216 是 WiFi、217 是 USB"这类信息搞错一次就白忙一整轮。
38. **动手前先定终态判据与止损条件**，一次验证失败即停并报告；技术可行 ≠ 现在值得做。
39. **玄学状态（SSH 断、服务卡死）优先物理重启验证**，别在异常里连续试错。
