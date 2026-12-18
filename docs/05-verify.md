> **LEGACY REFERENCE ONLY — NOT VALID FOR THE CURRENT NURA EDGE IMAGE.** These checks describe the retired custom 7.0.14 kernel, Landlock and manual boot-flash workflow. Do not use their expected kernel version, voltage, module or partition values to accept the current Nura image. Use [docs/08-install-from-miui.md](08-install-from-miui.md) and the Nura device-specific first-boot checks instead.

# 验证与验收

> 判据原则：**只看设备侧终态证据**。编译通过、`fastboot boot ... OKAY`、返回码 0、
> 枚举到 USB、`dd` 回读一致，都是过程信号，不算成功。

## 1. 开机验收（唯一判据组合）

```bash
ssh <用户>@<设备IP> '
  uname -r                                       # 7.0.14-sdm660
  uptime                                         # 秒级递增，说明真起来了
  dmesg | grep -c "failed to validate module"    # 0
  cat /sys/kernel/security/lsm                   # 含 landlock
  ip -br addr show wlan0                         # UP + 有 IP
  ip -br addr show usb0                          # UP
'
```

成功判据 = 六项同时满足：版本对 + uptime 正常 + BTF 报错为 0 + landlock 在 LSM 链里 +
`wlan0` 有地址 + `usb0` UP。

## 2. 冷启动确认（区分 `fastboot boot` 与真刷入）

```bash
uptime                       # 很小（< 10 分钟）说明是刚起来的
cat /proc/cmdline            # 含 pmos_boot_uuid；没有 fastboot 相关痕迹
md5sum /boot/boot.img        # 等于你写进去的那个 md5
```

`fastboot boot` 的临时启动里，`/boot/boot.img` 还是旧的——这两项一对比就能分辨。

## 3. 功能逐项验收

| 功能 | 命令 / 判据 |
|---|---|
| Landlock | `zcat /proc/config.gz \| grep -E 'LANDLOCK\|SECURITY_NETWORK'` 都是 `=y`；`cat /sys/kernel/security/lsm` 里 `landlock` 排在最前 |
| 满充电压 | `cat /sys/class/power_supply/qcom-battery/voltage_max_design` = `4082304`（找不到就用 `grep -r 4082304 /sys/class/power_supply/*/voltage_max_design`） |
| 充电模块 | `lsmod \| grep qcom_smbx`；`cat /sys/module/qcom_smbx/parameters/charge_end_soc` = `95` |
| 充电动作 | `dmesg \| grep charge-limit` 有 `suspend input at SOC=..%` / `resume input` |
| WiFi | `wlan0` 有 IP、`ip route` 默认路由在 `wlan0`；`lsmod \| grep -E 'ath10k_snoc\|cfg80211\|rfkill'` 齐全 |
| USB gadget | `usb0` UP，对端能 `ping 172.16.42.1`；`lsmod \| grep -E 'usb_f_ncm\|libcomposite'` |
| QMI / remoteproc | `lsmod \| grep -E 'qrtr\|q6v5'`；`cat /sys/class/remoteproc/remoteproc1/state` = `running` |
| 桌面（若装了 phosh） | `systemctl is-active greetd`；屏幕有画面 |
| 系统健康 | `systemctl --failed --no-legend` 为空 |

> 充电相关只看 `qcom-battery/current_now` 与 `iin`/`icl`，且要避开 `USBIN` 挂起窗口——
> 挂起期间 `vbat`/`ibat`/`capacity` 全是假读数。原因见 [`docs/06`](06-lessons.md) 第六节。

## 4. 常见"假成功"陷阱

| 现象 | 为什么不算成功 |
|---|---|
| `fastboot boot` 返回 OKAY | 只是把镜像送进内存并跳转，可能启动失败后回到旧系统 |
| 枚举到 USB `18d1:d001` | 只说明 gadget 起了，不代表用户态可用 |
| `dd` 回读 md5 一致 | 只证明"我写的 = 我读的"，不证明这个镜像能启动 |
| `online=1`、`iin=0` | 看着像在充电，实际没取电；要看 `iin`/`icl` |
| 屏幕黑屏 | 可能只是背光为 0（headless 配置），先 SSH 看 `uname -r` |
| `systemctl status` 是 active | 服务 active ≠ 功能可用（例如 `bluetoothd` 在跑但 `hci0` 是 DOWN） |

## 5. 通道与凭据

- 主通道：WiFi SSH（`ssh <用户>@<wlan IP>`）。
- 备通道：USB gadget，手机侧 `172.16.42.1/16`，对端网卡拿 `172.16.42.2`。
- `pmbootstrap install --files` 注入的公钥在 rootfs 里；没注入就用安装时设的密码登录，登录后立刻改。
- 单连接、慢操作。密集重连会触发 sshd 节流：TCP 通、认证过、命令没输出。
