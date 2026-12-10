# 10. 功耗诊断、待机优化与 `thor-power` 性能模式切换

> 本文记录 **Xiaomi 12S Ultra（`thor`，Qualcomm SM8475）** 在原生 Ubuntu 26.04（Phosh + Adreno 730 + 5G + GPS）上排查“息屏待机 1 小时掉电 20%”的完整根因定位过程、电池健康度验证结果，以及自研命令行功耗管理工具 **`thor-power`**（开机默认低功耗、跑大模型与开发时一键切换最高性能模式）的设计与使用手册。

---

## 1. 电池健康度诊断

在排查功耗前，先从 ADSP 电量计（`/sys/class/power_supply/qcom-battmgr-bat`）读取实机硬件参数，排除电池老化问题：

| sysfs 节点 | 实测值 | 说明 |
| --- | --- | --- |
| `health` | `Good` | 电池硬件健康状态正常 |
| `state_of_health` | **`89`**（`89%`） | 可用容量约 15.5–16.5 Wh |
| `cycle_count` | **`312`** | 充电循环 312 次，处于正常寿命区间 |
| `internal_resistance` | `100000`（`100 mΩ`） | 内阻正常 |
| `model_name` | `L3_4500mah` | 实机电池识别正常 |

**结论**：电池硬件完全健康。16 Wh 电池每小时掉电 20% 对应 **~3.2 W** 持续待机功耗，属于纯软件与电源管理配置问题。

---

## 2. 息屏待机 ~3.1W–4.5W 耗电的 5 大根因

通过同时采样 `qcom-battmgr-bat`（负值表示放电、正值表示充电）与 `qcom-battmgr-usb`（USB SDP 5V/500mA = 2.42 W），逐项隔离定位出以下 5 个根因：

### 2.1 LPDDR5 内存控制器与系统总线永久锁死在 `INT_MAX`（最大硬件元凶）

- 沿用自 `simpledrm` 调试期的内核启动参数包含 `fw_devlink.sync_state=strict`；
- 设备树中 `1dfa000.crypto`（Qualcomm QCE 加密引擎）对应的驱动在内核配置中为 `=m` 未内建，导致该设备永久处于未绑定状态（`driver=` 为空）；
- `1dfa000.crypto` 是 **`interconnect-1`（`qcom,sm8450-mc-virt`，LPDDR5 内存控制器）** 与 **`1700000.interconnect`（`qcom,sm8450-aggre2-noc`）** 的 consumer，在 `strict` 策略下导致两者 **`state_synced` 永远为 `0`**；
- 检查 `/sys/kernel/debug/interconnect/interconnect_summary` 发现：
  ```text
  llcc_mc@interconnect-1               2147723647   2147483647
  ebi@interconnect-1                   2147723647   2147483647
  qnm_gemnoc_cnoc@1500000.interconnect 2147486647   2147483647
  ```
  LPDDR5 与 GEM NoC 24 小时锁死在开机默认最高带宽（`INT_MAX = 2,147,483,647 kB/s`），无法降频！
- **运行时无刷机修复细节**：Linux `drivers/base/dd.c` 的 `state_synced_store()` 使用 `strcmp("1", buf)`（**不接受结尾换行符 `\n`**，用 `echo 1` 会报 `EINVAL`），必须使用 `printf '1'` 写入：
  ```bash
  printf '1' > /sys/devices/platform/soc@0/1700000.interconnect/state_synced
  printf '1' > /sys/bus/platform/devices/interconnect-1/state_synced
  ```
  触发后 `ebi`/`llcc_mc` 立即从 `2147723647` 回落至正常动态值，**SoC 温度在 30 秒内从 `40.2°C` 降至 `31–32°C`，单此一项节省 ~1.5–2.5 W**。

### 2.2 后台高德原生导航（`gmap`）持续唤醒 GeoClue 与基带 GNSS

- `/usr/local/bin/gmap` 留在后台运行时，通过 `geoclue` 每秒向 `ModemManager` 调用 `GetLocation`，连带触发 `polkitd` 鉴权与 `dbus-daemon` 凭证查询；
- 同时让 Snapdragon X65 基带的 GNSS 卫星引擎（`gps-raw` + `gps-nmea`）保持常开搜星。

### 2.3 RustDesk 后台服务每 0.5 秒制造 D-Bus 短连接风暴

- `rustdesk.service`（`--service` + `--server`）每 0.5 秒新建一条 D-Bus 连接向 `systemd-logind` 轮询活跃会话（开机 1.5 小时内新建超过 12,200 次连接）；
- 导致 `rustdesk`（3.4%）+ `dbus-daemon`（1.8%）+ `polkitd`（1.0%）持续消耗 CPU，并将系统定时中断推高至 **433 次/秒**，阻止 CPU 集群进入深睡。
- 实测仅停止 GPS/GeoClue 与 RustDesk，系统估算功耗即从 **3.10 W 降至 1.57 W**（USB 500mA 供电下电池从 `-228 mA` 倒扣变为 `+133 mA` 净充电），定时中断下降近 4 倍。

### 2.4 8 核全开、GPU/UFS/PCIe 未调优与重型服务常驻

- 全部 8 颗核心（含 3.19 GHz Cortex-X2 超大核、3 颗 2.75 GHz A710 大核）和 900 MHz Adreno 730 GPU 在待机时无频点限制；
- `ollama.service`（本地 `gemma4:latest` 大模型）、`rustdesk.service`、`nginx.service`、`thor-adbd.service` 全部开机自启常驻；
- PCIe ASPM 为 `default`（未开 `powersave`），UFS `auto_hibern8` 与 `clkgate_delay_ms` 均为 `150 ms`。

### 2.5 息屏未启用系统级休眠（`suspend_stats = 0`）

- [99_thor-phosh.gschema.override](../phone-overlay/usr/share/glib-2.0/schemas/99_thor-phosh.gschema.override) 中出于早期调试需要设置了 `enable-suspend=false` 与 `sleep-inactive-battery-type='nothing'`，息屏后整机仍处于完全唤醒状态；
- 同时内核 cmdline 仍带 `clk_ignore_unused pd_ignore_unused regulator_ignore_unused`，息屏后 `disp_cc_pll0`（975 MHz）与 `mmcx` 尚未完全释放。

---

## 3. `thor-power` 功耗与性能模式管理工具

为兼顾**日常低功耗待机**与**本地跑大模型（Ollama / Gemma 4）及开发编译时的满血性能**，在手机上部署了统一命令行工具与开机默认低功耗服务：

- 主程序：[../phone-overlay/usr/local/bin/thor-power](../phone-overlay/usr/local/bin/thor-power)
- 开机默认低功耗服务：[../phone-overlay/etc/systemd/system/thor-power.service](../phone-overlay/etc/systemd/system/thor-power.service)（`enabled`，位于 `thor-hw-bringup.service` 之后自动执行 `thor-power low`）
- 免密切换规则：[../phone-overlay/etc/sudoers.d/thor-power](../phone-overlay/etc/sudoers.d/thor-power)（`ubuntu` 用户直接执行，无需输入密码）
- 自动化部署集成：[../scripts/provision-phone.sh](../scripts/provision-phone.sh)（取消 `ollama`/`rustdesk`/`nginx`/`thor-adbd` 开机自启，启用 `thor-power.service`）

### 3.1 模式策略对照

| 调节项 | `low`（默认低功耗模式） | `perf`（大模型 / 开发高性能模式） | `turbo`（极限锁频模式） |
| --- | --- | --- | --- |
| DDR / NoC 互联 | 自动触发 `state_synced=1` 动态降频 | 同左（负载时动态满带宽） | 同左 |
| 在线 CPU 核心 | `cpu0–4`（4 小核 + 1 大核），下线 `cpu5–7` | **8 核全开**（`cpu0–7`） | **8 核全开**（`cpu0–7`） |
| CPU 调速器与上限 | `schedutil`，`policy0 ≤ 1.32 GHz`，`policy4 ≤ 1.21 GHz` | `schedutil`，全解锁 `2.02 / 2.75 / 3.19 GHz` | `performance` 锁死最高频 `2.02 / 2.75 / 3.19 GHz` |
| GPU（Adreno 730） | `220–364 MHz`（60Hz Phosh 流畅） | `220–900 MHz` 全速按需 | `580–900 MHz` |
| UFS 闪存电源管理 | `clkgate_delay_ms=10`，`auto_hibern8=5ms` | `clkgate_delay_ms=150`，`auto_hibern8=150ms` | 同 `perf` |
| PCIe ASPM & Wi-Fi | ASPM `powersave` + Wi-Fi `power_save on` | ASPM `default` + Wi-Fi `power_save off`（低延迟） | 同 `perf` |
| VM 脏页回写 | `vm.dirty_writeback_centisecs=1500`（15s） | `500`（默认 5s） | `500` |
| 重型开发/AI 服务 | **停止** `ollama` / `rustdesk` / `nginx` / `thor-adbd`（保留 SSH / 5G / Wi-Fi / 电话短信） | **启动** `ollama` / `rustdesk` / `nginx` / `thor-adbd` | 同 `perf` |
| 基带 GPS 清理 | 清理残留 `gps-raw`/`gps-nmea` 采集（GeoClue 仍可按需拉起） | 保持现状 | 保持现状 |

### 3.2 常用命令速查

```bash
# 查看当前模式、电池健康度、实时电流/估算功率、CPU/GPU/DDR/GPS 及重型服务状态
thor-power
thor-power status

# 切换到低功耗模式（日常待机，也是开机默认状态）
thor-power low          # 别名: eco / off / save / powersave

# 切换到最高性能模式（跑 Ollama 大模型、编译、开 RustDesk/ADB 开发时用）
thor-power perf         # 别名: high / on / dev / performance / boost

# 切换到极限锁频模式（短时压测/跑分，CPU 锁定 performance 最高频）
thor-power turbo        # 别名: max

# 在 low ↔ perf 之间一键切换
thor-power toggle

# 每 2 秒实时监控电池电流、估算整机功率、SoC/电池温度与 CPU 频点
thor-power watch
thor-power watch 1      # 自定义刷新间隔（秒）

# 独立控制 GPS / 蓝牙
thor-power gps off|on|status
thor-power bt  off|on|status
```

### 3.3 实机输出示例

```text
================ thor-power status ================
Profile       : LOW
Battery       : 87% (Charging) | Health: Good, SOH: 89%, Cycles: 312, Temp: 31.0C
Power (USB)   : Bat 4.261V -77mA (-0.33W) | USB 4.87V 497mA (2.42W) | Est. Sys ~2.46W
CPUs Online   : 0-4 (SoC temp: 31C)
  policy0     : gov=schedutil   cur=1324 MHz  max=1324 MHz  (cpus: 0 1 2 3)
  policy4     : gov=schedutil   cur=1209 MHz  max=1209 MHz  (cpus: 4)
  policy7     : offline
GPU (Adreno)  : cur=220 MHz  range=220-364 MHz (simple_ondemand)
DDR/Bus Sync  : state_synced=1 | PCIe ASPM: powersave | UFS Hibern8: 5ms | WiFi PS: on
GPS / GeoClue : GNSS=off | geoclue=active
  [!] Note: 'gmap' (高德导航) is running in background and may keep GPS/GeoClue active.
Dev/AI Daemons: ollama=inactive rustdesk=inactive nginx=inactive thor-adbd=inactive
===================================================
```

> **日常使用提示**：如果导航结束后未关闭 `gmap`（高德原生导航），`thor-power status` 会自动给出 `[!] Note` 提醒；执行 `killall gmap && thor-power gps off` 即可彻底停止后台定位轮询。

---

## 4. 内核级真休眠（`deep` + RTC + `thor-resuspend`）实现与验证

仅靠用户态 `low` 模式（保持整机唤醒）实测息屏待机仍约 ~10%/h（~1.6–1.9 W，过夜 7 小时电量耗尽）。为达到接近安卓的超长待机，已进一步完成全栈内核 + 用户态真休眠打通：

### 4.1 内核与纯净 DRM `vendor_boot` 升级

- **内建电源管理驱动**（[../output/thor-full.config](../output/thor-full.config)）：
  - `CONFIG_RTC_DRV_PM8XXX=y`：启用 `/dev/rtc0`（PMK8350 硬件 RTC 与 `rtcwake` 定时唤醒）；
  - `CONFIG_QCOM_STATS=y`：启用 `/sys/kernel/debug/qcom_stats/`（实时观测 APSS / Modem / ADSP / CDSP / DDR 硬件睡眠与频点驻留统计）；
  - `CONFIG_CRYPTO_DEV_QCE=y`：原生绑定 `1dfa000.crypto`，开机即自然完成 `interconnect-1` 与 `1700000.interconnect` 的 `sync_state()`；
  - `CONFIG_CPU_FREQ_GOV_POWERSAVE=y`。
- **拆分 DRM 与 SimpleDRM 启动参数**（[../scripts/build-kernel-macos.sh](../scripts/build-kernel-macos.sh)）：
  - `vendor_boot-full-simpledrm.img` 保持原有 `*_ignore_unused` 与 `fw_devlink.sync_state=strict` 作为安全救援镜像；
  - `vendor_boot-full-drm.img` 移除 `clk_ignore_unused`、`pd_ignore_unused`、`regulator_ignore_unused`、`consoleblank=0`，并切换为 `fw_devlink.sync_state=timeout`。实机启动后全部互联/时钟/电源域零未同步，30+ 路闲置 PMIC LDO 及 `gfx`/`ebi`/`cx_ao`/`lmx`/`lcx` 均自动断电，DDR 自动回落至 `547 MHz`。

### 4.2 息屏自动深睡与防半夜误唤醒（`thor-resuspend`）

- **Phosh 电池自动休眠**（[../phone-overlay/usr/share/glib-2.0/schemas/99_thor-phosh.gschema.override](../phone-overlay/usr/share/glib-2.0/schemas/99_thor-phosh.gschema.override)）：
  - `enable-suspend=true`、`idle-delay=60`（60 秒息屏）、`idle-dim=true`；
  - `sleep-inactive-battery-type='suspend'`、`sleep-inactive-battery-timeout=120`（电池供电闲置 2 分钟进入硬件 `deep` 深睡）；
  - `sleep-inactive-ac-type='nothing'`（插 USB/充电器开发或充电时不自动休眠）。
- **防短按电源键误关机**（[../phone-overlay/etc/systemd/logind.conf.d/10-thor-powerkey.conf](../phone-overlay/etc/systemd/logind.conf.d/10-thor-powerkey.conf)）：设置 `HandlePowerKey=ignore`，由 Phosh 统一处理锁屏/唤醒。
- **防 Xiaomi ADSP 8 分钟误唤醒**（移植自 `diting-ubuntu`）：
  - 小米 SM8475 的 ADSP 充电固件每 480 秒会广播一次 `0x50` 厂商消息把 APSS 从深睡唤醒；基带 QMI 网络状态变更也可能偶发唤醒系统。
  - 部署 [../phone-overlay/usr/lib/systemd/system-sleep/thor-resuspend](../phone-overlay/usr/lib/systemd/system-sleep/thor-resuspend)、[../phone-overlay/usr/local/libexec/thor-resuspend](../phone-overlay/usr/local/libexec/thor-resuspend) 与 [../phone-overlay/etc/systemd/system/thor-resuspend.service](../phone-overlay/etc/systemd/system/thor-resuspend.service)：每次从休眠醒来后检查是否有电源/音量键中断、亮屏触摸输入、正在通话、插着 USB/充电器或存在休眠锁；若均为否，15 秒后自动执行 `systemctl suspend` 回到深睡。
- **与 `thor-power` 无缝联动**（[../phone-overlay/etc/systemd/system/thor-power-inhibit.service](../phone-overlay/etc/systemd/system/thor-power-inhibit.service)）：
  - `thor-power low`（开机默认）：释放休眠锁，允许息屏自动深睡与 `thor-resuspend`；
  - `thor-power perf` / `turbo`：自动拉起 `systemd-inhibit --what=sleep --mode=block` 休眠锁，保证跑大模型/SSH 开发编译时绝不中途休眠；
  - 新增 `thor-power sleep`（立即休眠）与 `thor-power sleep-test [秒数]`（自动 RTC 休眠唤醒与统计自检）。

### 4.3 实机休眠验证结果（内核 `#13`）

- 直接 RTC 休眠测试（`rtcwake -m mem -s 15`）：`suspend_stats: success=1, fail=0`，APSS 硬件深睡 `293,756,193` XO ticks（**15.30 秒**，完整睡满闹钟周期），USB/Wi-Fi/5G/屏幕全自动恢复；
- 完整 `systemd` 休眠链路测试（`rtcwake -m no -s 15 && systemctl suspend`）：`suspend_stats: success=2, fail=0`，APSS 深睡 **13.07 秒**，`thor-resuspend.service` 钩子自动触发并正确识别 USB 供电保持唤醒，唤醒后 Wi-Fi（`wlp1s0`）、5G/LTE（`qmapmux0.0` 双栈）与 Phosh 会话均零异常恢复。

### 4.4 后续可继续深挖的微调项

如果拔线整夜实测后发现深睡续航仍未压到 ~1%/h，可按实测结果继续推进：
1. 在 [../output/panel-xiaomi-l1-38-0c-0a.c](../output/panel-xiaomi-l1-38-0c-0a.c) 的 `skip_init=true` 路径下验证仅发送 DCS `0x28`/`0x10`（Display Off + Sleep In）与 `0x11`/`0x29`（不复位不断电），进一步关闭 OLED DDIC 休眠电流；
2. 为 Phosh 合入 `diting-ubuntu` 的暗屏唤醒补丁（`/run/thor-resuspend.dark`），防止无人值守误唤醒期间短暂亮屏。
