> **DEPRECATED — DO NOT USE FOR THE CURRENT NURA EDGE IMAGE.** This document describes the previous custom-kernel workflow. Follow [docs/08-install-from-miui.md](08-install-from-miui.md) instead. Do not flash its artifacts or run its commands against the current Nura image.

# 充电限流模块 `qcom_smbx`（v2）

> 给 PM660 充电驱动加一个**按电量停充**的开关：`charge_end_soc` / `charge_resume_soc`，默认 `95 / 85`。
> 源码补丁 `config/kernel/patches/0002-qcom_smbx-charge-limiter.patch`，
> 预编译 `releases/qcom_smbx-7.0.14-sdm660-v2.ko.zst`（已在 boot 镜像的 initramfs 里）。
>
> ⚠️ 它**做不到**"85–95 循环"，原因见第 5 节。装之前先读完。

## 1. 它做了什么

在 `drivers/power/supply/qcom_smbx.c` 里加一个 1 Hz 的 delayed work：

```
SOC >= charge_end_soc      → 置 USBIN_CMD_IL(0x340) 的 USBIN_SUSPEND_BIT，停充
SOC <= charge_resume_soc   → 清 suspend 位 + 重跑 APSD（最多 15 次）+ 恢复 SDP 限流，复充
两者之间                    → 保持上一个状态（滞回）
```

两个关键实现点：

- **恢复必须重跑 APSD。** 只清 suspend 位不够：输入路径不会自己重建，用户态也碰不到这个寄存器，
  所以恢复逻辑放在内核里，循环等 `P_PATH_VALID_INPUT_POWER_SOURCE_STS_BIT`。
- **`battery_psy` 可能还没注册。** 模块在 initramfs 阶段就加载，那时 `qcom-battery` 未必存在，
  所以 worker 每秒重试查找，而不是 probe 时找一次就放弃。

## 2. 参数

| 参数 | 默认 | 含义 |
|---|---|---|
| `charge_end_soc` | 95 | SOC ≥ 此值 → 停充。**写 0 = 禁用并立即恢复输入** |
| `charge_resume_soc` | 85 | SOC ≤ 此值 → 复充 |

持久化（开机即生效，模板见 [`config/device/s2-charge.conf`](../config/device/s2-charge.conf)）：

```bash
sudo cp config/device/s2-charge.conf /etc/modprobe.d/s2-charge.conf
```

运行时调整（不需要重启、不需要重载模块）：

```bash
# 立即停充（把门限压到当前电量以下）
echo 90 | sudo tee /sys/module/qcom_smbx/parameters/charge_end_soc
# 立即恢复充电（禁用限流）
echo 0  | sudo tee /sys/module/qcom_smbx/parameters/charge_end_soc
```

写参数会通过 `module_param_cb` 直接唤醒 worker，不用等下一个 1 Hz 周期。

日志（`dmesg | grep charge-limit`）：

```
charge-limit: suspend input at SOC=97%
charge-limit: resume input
charge-limit: disabled by param, resume input
```

## 3. 部署

模块在 initramfs 里，必须走「换文件 + 重建 initramfs + 写 boot 分区 + 重启」。
设备上一条命令（脚本会做备份、替换、写参数、重建、回读校验）：

```bash
scp releases/qcom_smbx-7.0.14-sdm660-v2.ko.zst scripts/flash/deploy-module.sh <device>:/tmp/
ssh <device> 'sudo sh /tmp/deploy-module.sh /tmp/qcom_smbx-7.0.14-sdm660-v2.ko.zst'
sudo reboot
```

脚本 `scripts/flash/deploy-module.sh` 的等价手工步骤：

```bash
sudo cp /lib/modules/7.0.14-sdm660/kernel/drivers/power/supply/qcom_smbx.ko.zst{,.stock}
sudo cp qcom_smbx-7.0.14-sdm660-v2.ko.zst \
        /lib/modules/7.0.14-sdm660/kernel/drivers/power/supply/qcom_smbx.ko.zst
sudo depmod -a 7.0.14-sdm660
sudo cp config/device/s2-charge.conf /etc/modprobe.d/s2-charge.conf
sudo mkinitfs && sudo boot-deploy
sudo dd if=/boot/boot.img of=/dev/mmcblk1p58 bs=4M conv=fsync && sync
```

> 用本仓库的 boot 镜像时，模块与参数已经就位，只需要第 2 节的运行时调整（可选）。
> 🔴 **任何情况下都不要 `rmmod qcom_smbx`**，见 [`docs/06`](06-lessons.md) 第 1 条。

> 🔴 **`boot-deploy` 会用 `/boot/vmlinuz` 重建 `boot.img`**，而那份内核是内核包装的（没有 Landlock）。
> 所以本节适合的场景是：**你打算自己生成 boot 镜像**（先装模块 → 再 `boot-deploy` → 再按
> [`docs/03`](03-flash-prebuilt.md) 第 6 步写分区）。已经刷了本项目镜像的机器不要再跑 `boot-deploy`，
> 否则下次重启内核就退回原版了；那种情况下模块本来就已经在镜像里，什么都不用装。

## 4. 验证

```bash
lsmod | grep qcom_smbx                                    # 已加载
cat /sys/module/qcom_smbx/parameters/charge_end_soc       # 95
dmesg | grep charge-limit                                 # suspend / resume 记录
```

想确认"真的停住了"：把 `charge_end_soc` 写到当前电量以下，看
`qcom-battery/current_now` 是否趋 0，并且**不要在挂起窗口内读 `capacity`**（那是假读数）。

## 5. 边界：为什么"85–95 循环"跑不起来

这是本项目最贵的结论，装之前必须理解：

**`USBIN_SUSPEND` 只挂起"给电池充电"这条路，不切断 VBUS 对整机的供电。**

PM660 就是这么设计的——否则一停充整机就断电。后果：

- USB 常插时，系统负载直接吃 VBUS，电池**不放电**；
- 电池停在停充那一刻的电量浮着，永远掉不到 85%；
- 于是"停充 → 掉到 85% → 复充"的循环，**第一步就不成立**。

实测：suspend 状态下双核满载 5 分钟，电池电压不降反升 11 mV、`capacity` 恒定不动；
挂起窗口里的 `ibat = -310 mA`「放电」是电量计的假读数。

| 用法 | 可行 | 说明 |
|---|---|---|
| 手动停充 / 恢复（写参数） | ✅ | 想立刻停止充电时最方便 |
| 高温停充、长期插电时按 SOC 停一次 | ✅ | 停住就一直停着，直到重启 |
| 真正的 85–95 循环 | ❌ | 物理前提不成立，改 C 代码也修不好 |
| 靠它"延长电池寿命" | ⚠️ | 只能让电池少充那一次，之后仍会浮在满电 |

**想真的降低满充程度，改 DTB 的恒压目标**（`config/kernel/patches/0001`，本项目取 4,082,304 µV）：

- 生效前提：电池要先真实放电到新门限以下，再充电才会按新门限截止；
- 长期插电、电池不放电时，短期内看不到变化，属正常；
- 代价是可用容量变少（4.082 V 约对应 75–85% SOC），对电池寿命是好事。
