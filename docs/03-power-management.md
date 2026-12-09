# 03. 什么是手机电源管理？（PMIC / RPMh / cmd-db / 电源域 / 电池管理全解）

> 在这次 Xiaomi 12S Ultra（SM8475 `thor`）移植 Ubuntu 的过程中，几乎所有最棘手的硬骨头——**UFS/USB 死锁、12.7 秒黑屏、37 秒黑屏、卡小米 Logo、没有电池电量显示**——追根溯源，**全部都是“电源管理”问题**。
>
> 本文用通俗且贴近底层硬件的方式，讲清楚现代手机 SoC 上的电源管理到底是什么、由哪 6 层组成，以及每一层在 `thor` 上是如何工作的。

---

## 1. 为什么手机的电源管理比电脑复杂得多？

台式机插着市电，主板给 CPU 供一个主电压、外设接 5V/12V 就能一直跑；但手机只有一块 ~4860 mAh 的锂电池，却塞进了 CPU、GPU、5G 基带、ADSP、CDSP、UFS 闪存、OLED 屏幕、触摸 IC、WiFi 芯片、线性马达、多颗摄像头等几十个子系统。

如果所有电路一直通电，手机不到半小时就会发烫没电。因此现代高通骁龙平台建立了一套极其精细的 **分级按需供电与仲裁体系**，核心思想只有一句话：

> **“谁要用，谁投票申请；没人用，立刻降压/断时钟/断电！”**

---

## 2. SM8475（thor）电源管理的 6 层架构

```mermaid
flowchart TD
    subgraph Linux["Linux 内核 (APPS 应用处理器)"]
        DRV["外设驱动<br/>(UFS / USB / 触摸 / WiFi / 显示)"]
        REG["Regulator 框架<br/>(qcom-rpmh-regulator)"]
        PD["Power Domain 框架<br/>(qcom-rpmhpd: CX/MX/MMCX/GX)"]
        CLK["Clock 时钟框架<br/>(GCC / DISPCC / GPUCC)"]
        ICC["Interconnect 总线带宽框架<br/>(qnoc-sm8450)"]
        BATT["电池/快充驱动<br/>(pmic-glink -> qcom-battmgr-bat)"]
    end

    subgraph FW["协处理器与硬件仲裁"]
        CMDDB["cmd-db 共享内存地址表<br/>(XBL 启动时写入)"]
        AOP["AOP (Always-On Processor)<br/>RPMh 资源仲裁微控制器"]
        ADSP["ADSP (Audio/Power DSP)<br/>电池电量/快充/USB-C 策略"]
    end

    subgraph HW["物理电源芯片 (SPMI 总线)"]
        PMICS["6 颗高通 PMIC<br/>PM8350 / PM8350B / PM8350C<br/>PM8450 / PMK8350 / PMR735A<br/>(37+ 路 LDO / SMPS 稳压器)"]
        BAT["锂电池 + Type-C 充电 IC"]
    end

    DRV --> REG & PD & CLK & ICC
    REG & PD & ICC -->|"查表获取硬件地址"| CMDDB
    REG & PD & ICC -->|"通过 RPMh RSC 邮箱发送投票"| AOP
    AOP -->|"汇总 Linux/Modem/ADSP 投票<br/>取最大值下发"| PMICS
    BATT <-->|"RPMsg / Glink 通信"| ADSP
    ADSP <--> PMICS
    PMICS --> BAT
```

下面逐层拆解这 6 个核心概念：

---

## 3. 第一层：PMIC 与 Regulator（物理供电轨）

**PMIC（Power Management IC，电源管理芯片）** 是主板上的物理供电管家，把电池的 ~3.8V 直流电转换成各种芯片需要的精确电压（0.5V、0.95V、1.2V、1.8V、2.5V、3.0V、3.3V 等）：

- **SMPS / Buck（开关降压稳压器）**：效率高、电流大，给 CPU、GPU、内存或作为其他 LDO 的上游电源（名字如 `vreg_s10b_1p8`）。
- **LDO（低压差线性稳压器）**：噪声低、电压稳，给 UFS、触摸屏、屏幕面板、射频、传感器等外设供电（名字如 `vreg_l9c_3p3`、`vreg_l10c_3p3`）。

Xiaomi 12S Ultra（`thor`）主板上共有 **6 颗高通 PMIC**（外加一颗相机/显示用 PM8010）：

| PMIC | 主要职责 |
| --- | --- |
| `PM8350` | 核心 SoC 供电、按键（`pmic_pwrkey`/`pmic_resin`）、通用 LDO/SMPS |
| `PM8350B` | 电池充电管理、USB-C PD/Type-C、部分外设供电（如 `vreg_l2b_3p07` 给 eUSB2 中继器） |
| `PM8350C` | 显示/触摸/UFS 外设供电（如 `ldo9` 3.3V 给 STM FTM5 触摸、`ldo10` 给 UFS、`ldo12` 1.8V 给屏幕 VDDIO、`gpio7` 给 eUSB2 复位） |
| `PM8450` | 大电流 CPU/GPU 辅助供电 |
| `PMK8350` | 系统时钟源、RTC 实时时钟、SDAM 非易失小内存（重启进 Fastboot 标志位就写在这里的 `0x48`） |
| `PMR735A` | 射频/外设专用稳压器 |

---

## 4. 第二层：RPMh 与 AOP（为什么 Linux 不能直接改电压？）

手机里**不只运行着 Linux（APPS）**：同一时刻，**5G 基带（Modem）**、**ADSP**、**CDSP** 也在独立运行，它们经常共用同一路电源轨（比如大家都用 1.8V 的 `vreg_s10b_1p8`）。

如果 Linux 觉得自己不用了就直接把 `1.8V` 关掉，正在工作的基带或 ADSP 就会瞬间掉电崩溃！

因此高通设计了 **RPMh（Resource Power Manager Hardened）+ AOP（Always-On Processor）** 投票机制：
1. Linux（以及 Modem、ADSP）都不直接写 PMIC 电压寄存器，而是通过硬件邮箱（**RPMh RSC**）向独立微控制器 **AOP** 发送“投票”（Vote）：“我需要 `ldoc9` 至少 3.3V”。
2. AOP 汇总所有处理器的投票，**取最高需求值**真正配置给 PMIC。
3. 只有当**所有处理器**都撤回投票时，AOP 才会真正关闭这路电源。

---

## 5. 第三层：`cmd-db`（实机电压轨真值表 —— `pm8350c` 死锁根因）

Linux 怎么知道 `ldoc10`、`ldoc9` 在 RPMh 硬件邮箱里的地址是多少？答案就是 **`cmd-db`（Command Database）**。

- 开机最早期由 XBL 把“本主板真实接了哪些供电轨 → 对应 RPMh 地址”写进一段固定共享内存。
- Linux 启动后可以通过 `/sys/kernel/debug/cmd-db` 读出这张真值表（本项目已完整导出并保存在 [output/thor-cmd-db.txt](file:///d:/xiaomi_install_ubuntu_copy/output/thor-cmd-db.txt)）。

### 我们在 `thor` 上遇到的经典案例
- 早期设备树照搬了姊妹机 `diting` 的 `pm8350c` 节点，里面多写了 `ldo1`（对应 `cmd-db` 名称 `ldoc1`）。
- 导出 `thor` 实机 `cmd-db` 后发现：**`thor` 根本没有 `ldoc1`，而 `ldoc9` 在 `0x41400` 真实存在**。
- Linux 的 `qcom-rpmh-regulator` 驱动有一个严格行为：**只要该 PMIC 下任意一个子节点在 `cmd-db` 查不到，整个 PMIC 驱动立刻报错 `-ENODEV` 并回滚退出！**
- 于是仅仅因为多了一个 `ldo1`，导致整颗 `pm8350c` 的 10 多路电全军覆没，UFS（要 `ldo10`）、USB（要 `pm8350c_gpios 7`）、触摸（要 `ldo9`）全部卡死在 `-517`（`-EPROBE_DEFER`）。删掉 `ldo1` 一行后，37 路稳压器瞬间全部通过校验！

---

## 6. 第四层：Power Domain、Clock、Interconnect 与 `fw_devlink` / `sync_state()`

除了外置 PMIC 的电压，SoC 内部还有三个同样实行“不用就关”的子系统：

| 子系统 | 作用 | 例子 |
| --- | --- | --- |
| **Power Domain（电源域，`qcom-rpmhpd`）** | 控制 SoC 内部一整块功能区的供电开关与电压档位（Corner） | `CX`（核心逻辑）、`MX`（内存逻辑）、`MMCX`（多媒体/显示域）、`GX`（GPU 域） |
| **Clock（时钟，`GCC`/`DISPCC`/`GPUCC`）** | 给每个硬件模块提供精准工作频率，关掉时钟就能省电 | `disp_cc-sm8450`（显示子系统时钟）、`gpu_cc-sm8450`（GPU 时钟） |
| **Interconnect（片上互联，`qnoc-sm8450`）** | 控制片上总线（NoC）的数据通道与带宽投票 | 显示引擎读取显存 `0xb8000000` 所需的 `MNOC -> DDR` 带宽通道 |

### 关键机制：Linux 的“回收未认领资源”与 `sync_state()`
开机时，Bootloader（ABL）为了显示小米 Logo，已经提前把屏幕供电（`panel_vddio`/`panel_vci`）、`MMCX` 电源域、显示时钟 `DISPCC` 和 `MNOC` 总线带宽全部打开了。

但当 Linux 启动完成进入 `late_initcall` 后，电源管理框架会做一次“大扫除”：
1. **Regulator 清理（~37 秒）**：把所有“没有任何内核驱动认领（consumer=0）”的稳压器全部关掉。
2. **Clock / PD 清理**：把所有没人认领的时钟和电源域全部关掉。
3. **`fw_devlink` + `sync_state()`（~12.7 秒）**：Linux 会跟踪设备树里每个供电方（supplier，如 `qcom-rpmhpd`、`qnoc-sm8450`）对应的所有使用方（consumer）。一旦所有使用方驱动都加载完毕（或者 `fw_devlink.sync_state=timeout` 到达 10 秒超时！），内核就会调用供电方的 `sync_state()` 回调，把 Bootloader 遗留的默认投票全部撤销，完全按 Linux 当前的投票状态重新下发！

### 这完美解释了我们遇到的 3 次 `simpledrm` 黑屏/卡死！

在使用 `simpledrm`（复用 ABL 显存，不加载真正的 `mdss` 显示驱动）时：

| 曾遇到的故障 | 底层电源管理原因 | 我们的精确解法 |
| --- | --- | --- |
| **开机 37 秒后突然黑屏** | 没有面板驱动认领 `panel_vddio`/`panel_vci`，内核 37 秒后自动关掉了面板稳压器 | cmdline 加入 `regulator_ignore_unused` |
| **开机 12.7 秒后突然黑屏** | cmdline 用了 `fw_devlink.sync_state=timeout`，超时触发 `qcom-rpmhpd` 与 `qnoc-sm8450` 的 `sync_state()`，瞬间撤掉了 ABL 留下的 `MMCX` 电源域和显示总线带宽 | 改为 `fw_devlink.sync_state=strict`（加上 `clk_ignore_unused pd_ignore_unused`） |
| **重启后永久卡在小米 Logo** | 编译进了 `CONFIG_SM_DISPCC_8450=y`；即使禁用了 `mdss`，`disp_cc` 驱动 probe 时依然会初始化/复位显示时钟，冻结了 ABL 连续刷新 | 在 `vendor_boot-full-simpledrm.img` 中**同时禁用** `mdss@ae00000` 与 `clock-controller@af00000` |

---

## 7. 第五层：电池电量与充电管理（ADSP + PMIC Glink + `battmgr`）

在老手机上，Linux 直接通过 I2C 读一颗电量计芯片就能知道电量；但在骁龙 8 Gen 1 / 8+ Gen 1（SM8475）上，**电池电量计算、温度保护、快充协议（PD/QC）与 USB-C 角色管理全部运行在 ADSP（一颗独立的 Hexagon DSP）固件中**！

通信路径如下：
1. 开机挂载 `/lib/firmware` 后，[thor-hw-bringup](file:///d:/xiaomi_install_ubuntu_copy/phone-overlay/usr/local/sbin/thor-hw-bringup) 向 `/sys/class/remoteproc/remoteproc*/state` 写入 `start`，由内核 `qcom_q6v5_pas` 通过 TrustZone 验签并启动 **`adsp`**（加载 `qcom/sm8475/xiaomi/thor/adsp.mbn`）。
2. ADSP 启动后，通过共享内存消息通道 **GLINK / RPMsg** 与 Linux 的 `qcom_pmic_glink` 建立连接。
3. 挂在 `pmic_glink` 下的 **`qcom_battmgr`** 驱动自动注册标准 Linux 电源节点：
   - `/sys/class/power_supply/qcom-battmgr-bat/capacity`（实时电量百分比，例如 `93`）
   - `/sys/class/power_supply/qcom-battmgr-bat/status`（`Charging` / `Discharging` / `Full`）
   - `/sys/class/power_supply/qcom-battmgr-bat/voltage_now` / `current_now`
4. 桌面上的 `xfce4-power-manager` 与终端开机欢迎语就能直接读取真实电量与充电状态。

---

## 8. 第六层：当前功耗现状与优化进展

- **早期 `simpledrm` 阶段**：为了保住 ABL 点亮的屏幕，内核挂着 `clk_ignore_unused pd_ignore_unused regulator_ignore_unused fw_devlink.sync_state=strict`，且屏幕常亮，待机功耗较高。
- **当前原生 GPU + OLED 阶段（已完成用户态/运行时功耗优化）**：
  1. 已定位息屏待机 1 小时掉电 20% 的 5 大根因（`1dfa000.crypto` 阻塞 `interconnect-1` 导致 LPDDR5 锁死 `INT_MAX`、`gmap`/GeoClue/GNSS 后台轮询、`rustdesk` 0.5s D-Bus 风暴、8 核/GPU/重型服务开机常驻及 Phosh 未开休眠）；
  2. 已上线 **`thor-power`** 命令行工具与开机默认低功耗服务 `thor-power.service`（日常低功耗默认启动，跑 Ollama 大模型与开发时执行 `thor-power perf` 一键满血），详见 **[10-power-optimization-and-thor-power.md](10-power-optimization-and-thor-power.md)**；
  3. **后续深度休眠路线**：下次重编 DRM 专用 `vendor_boot` 时移除 `clk_ignore_unused`/`pd_ignore_unused`/`regulator_ignore_unused` 并改回 `fw_devlink.sync_state=timeout`，内建 `CONFIG_QCOM_STATS=y`/`CONFIG_RTC_DRV_PM8XXX=y`/`CONFIG_CRYPTO_DEV_QCE=y`，验证息屏 `s2idle` 自动休眠与来电/电源键唤醒。
