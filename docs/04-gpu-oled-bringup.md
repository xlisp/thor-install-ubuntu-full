# 04. Adreno 730 GPU 与三星 1440×3200 OLED 面板点亮排坑全记录

> 本文完整记录 **Xiaomi 12S Ultra（`thor`，SM8475）** 在主线 Linux `7.2.10` 上，如何从最初启用原生 DRM/MSM 后“GPU 能跑但屏幕全黑”，一路通过 `/dev/mem` 寄存器级比对 ABL 亮屏现场与主线黑屏现场，逐个排查并修复 **6 个底层硬件/驱动缺陷**，最终实现 **1440×3200 原生 OLED 清晰亮屏 + Adreno 730 (`freedreno FD730` OpenGL 4.6) + Xorg Glamor 硬件加速** 的完整过程。

---

## 1. 排障总览：从黑屏到百叶窗花屏再到丝滑清晰

整个点亮过程经历了 4 个清晰的阶段：

```mermaid
flowchart LR
    A["阶段 1: simpledrm 软渲染<br/>亮屏但拖动/输入卡顿"] -->|"启用 mdss + dispcc + modesetting"| B["阶段 2: 原生 DRM 黑屏<br/>FD730 GPU 已通，但 OLED 无光<br/>gpio116=LOW, TE=0, 2.5 FPS 超时"]
    B -->|"/dev/mem 对比 ABL 亮屏现场<br/>修复 DSC 宽度 / RGB888 / PHY LDO / skip_init"| C["阶段 3: 亮屏但百叶窗花屏<br/>桌面可见且拖动飞快 52+ FPS<br/>gpio116=HIGH, TE=60Hz, 零超时"]
    C -->|"对齐精确 1.36 Gbit/s<br/>DSC slice_height 25 -> 50"| D["阶段 4: 完美清晰亮屏<br/>1440x3200 + FD730 OpenGL 4.6<br/>Glamor 硬件加速 + RustDesk"]
```

| 阶段 | 内核版本 | 硬件体征 | 屏幕现象 |
| --- | --- | --- | --- |
| 初始 DRM | `#4` | `FD730` 未开 Glamor（`AccelMethod none`），DSI 时钟仅 680 Mbit/s，DSC RC 表错误 | 黑屏 |
| 调通 GPU | `#5` / `#6` | `glamor` on `FD730` (OpenGL 4.6) 就绪，时钟提至 1.36 Gbit/s，但 `gpio116=LOW`、`DSI TIMEOUT=1` | 黑屏 |
| 寄存器对齐 + 解耦 | `#7` + `skip_init=1` | `gpio116=HIGH`、`gpio86` TE 精确 60.00 Hz、`DSI TIMEOUT=0`、`glxgears` 52+ FPS | 亮屏且流畅，但呈水平“百叶窗”条纹花屏 |
| 终版修复 | `#8` / `#9` | `dsi0_pll_bit_clk = 1359.7 MHz`、`pclk0 = 226.6 MHz`、DSC `720×50`（10bpc/8bpp） | **清晰正常、拖动窗口与打字飞快** |

---

## 2. 核心方法论：用 `/dev/mem` 把 ABL 亮屏现场当“标准答案”

在 `simpledrm` 模式下，屏幕之所以亮着，是因为高通 **ABL（UEFI 显示驱动）** 已经把 `DSI0_CTRL (0xae94000)`、`DSI0_PHY_CMN (0xae94400)`、`DSI0_PHY_LN (0xae94600/800)`、`DPU_INTF1 (0xae36000)` 以及面板 GPIO 全部配置成了能正常工作的值。

因此我们在同一台真机上分别采集了：
1. **ABL 亮屏现场**（`simpledrm` 下通过 `/dev/mem` 只读寄存器 + `/sys/kernel/debug/gpio`）；
2. **主线 DRM 黑屏现场**（`#6` 内核下同地址只读）。

> ⚠️ **注意**：切勿在 `simpledrm`（`disp_cc` 已禁用）或 DPU 运行时休眠状态下用 `/dev/mem` 读取未开时钟的 `DPU_DSC0 (0xae81000)`，会触发硬件 SError 立即重启。读取 DSC 寄存器状态应在内核驱动 `dpu_hw_dsc_1_2.c` 的配置路径内打印。

### 关键硬件体征与寄存器 Diff 表

| 模块 / 寄存器 | 物理偏移 | ABL 亮屏现场（标准答案） | 主线 `#6` 黑屏现场 | 根因解读 |
| --- | --- | --- | --- | --- |
| `gpio116`（ESD 状态） | TLMM 116 | **`in high`** | `in low` | 三星 DDIC 异常/休眠指示（低有效） |
| `gpio86`（TE 同步） | TLMM 86 | **`in high`（60Hz 脉冲）** | `in low` | 面板未输出 TE，导致 DPU 推帧等待超时（掉到 2.5 FPS） |
| `DSI_CMD_CFG0` | `0xae94040` | **`0x06100008`** (`RGB888`) | `0x00000009` (`RGB101010`) | DSC 模式下高通下游固定覆写为 `RGB888`（24bpp 打包） |
| `DSI_TIMEOUT_STATUS` | `0xae940c0` | **`0x00000000`** | `0x00000001` | HS TX 超时标志置位 |
| `DSI_CMD_COMPRESSION_CTRL` | `0xae942a8` | **`0x00003901`** | `0x39003901` | 高 16 位 `STREAM1` 残留垃圾值 `0x3900` |
| `DSI_CMD_COMPRESSION_CTRL2` | `0xae942ac` | **`0x000002d0` (`720`)** | `0x000005a0` (`1440`) | **`STREAM0_SLICE_WIDTH` 写成了 2 倍（双分片总宽而非单分片 720）** |
| `PHY_CMN_CLK_CFG0 / 1` | `0xae94410/14` | **`0x31` / `0x31`** | `0x51` / `0x30` | ABL 用 `RGB888` 推算 `pclk = 226.6 MHz`、`bitclk = 1.36 Gbit/s` |
| `PHY_CMN_VREG_CTRL_0` | `0xae94420` | **`0x00000044`** | `0x00000053` | SM8475 DSI PHY `v4.3.2` (`REV_ID0=0x25`) LDO 配置值应为 `0x44` |

---

## 3. 逐项修复的 6 个底层 Bug 详解

### Bug #1：`DSI_COMMAND_COMPRESSION_MODE_CTRL2` 分片宽度翻倍（`dsi_host.c`）

- **问题**：本面板单行 2 个 DSC slice（`720 × 2 = 1440`），且原厂要求 1 个 DSI 长包发送整行 2 个 slice（`qcom,mdss-dsc-slice-per-pkt = <2>`，因此 `STREAM0_CTRL` 的 `WC = 1441`）。但 `dsi_update_dsc_timing()` 在把 `bytes_per_pkt` 改成 `1440` 时，误把 **`STREAM0_SLICE_WIDTH`** 也写成了 `1440 (0x5a0)`，而硬件寄存器需要的是**单分片字节数 `dsc->slice_chunk_size = 720 (0x2d0)`**；同时保留了 `CTRL` 高 16 位残留值 `0x3900`。
- **修复**（`drivers/gpu/drm/msm/dsi/dsi_host.c`，存档见 [output/patches/dsi_host.c](file:///d:/xiaomi_install_ubuntu_copy/output/patches/dsi_host.c)）：
  ```c
  if (is_cmd_mode) {
      reg_ctrl = reg;
      reg_ctrl2 = DSI_COMMAND_COMPRESSION_MODE_CTRL2_STREAM0_SLICE_WIDTH(dsc->slice_chunk_size);
      dsi_write(msm_host, REG_DSI_COMMAND_COMPRESSION_MODE_CTRL, reg_ctrl);
      dsi_write(msm_host, REG_DSI_COMMAND_COMPRESSION_MODE_CTRL2, reg_ctrl2);
  }
  ```

### Bug #2：SM8475 DSI PHY `v4.3.2` LDO 稳压值错误（`dsi_phy_7nm.c`）

- **问题**：原厂 [thor.dts](file:///d:/xiaomi_install_ubuntu_copy/handoff/src/fdt/thor.dts) 声明 PHY 为 `qcom,dsi-phy-v4.3.2`，实测 `REVISION_ID0 = 0x25`（minor version 2）。主线 `sm8450` 走了 `DSI_PHY_7NM_QUIRK_V4_3` 分支，将 `VREG_CTRL_0` 设成默认值 `0x53`，而 ABL 实测为 `0x44`（与 `V5_2` 一致）。
- **修复**（`drivers/gpu/drm/msm/dsi/phy/dsi_phy_7nm.c`，存档见 [output/patches/dsi_phy_7nm.c](file:///d:/xiaomi_install_ubuntu_copy/output/patches/dsi_phy_7nm.c)）：
  ```c
  } else if ((phy->cfg->quirks & DSI_PHY_7NM_QUIRK_V4_3)) {
      if (!phy->cphy_mode &&
          (readl(base + REG_DSI_7nm_PHY_CMN_REVISION_ID0) & 0xf0) == 0x20)
          vreg_ctrl_0 = 0x44;
      ...
  }
  ```

### Bug #3：DSI 像素格式、链路时钟与 DSC RC 参数表（[panel-xiaomi-l1-38-0c-0a.c](file:///d:/xiaomi_install_ubuntu_copy/output/panel-xiaomi-l1-38-0c-0a.c)）

- **问题 3a（时钟慢了一半 + 格式不对）**：最初按原始 porch 计算的 DSI 位时钟只有 `~544–680 Mbit/s`（远低于原厂 `0x510ff400 = 1.36 Gbit/s`），且 `dsi->format = MIPI_DSI_FMT_RGB101010` 导致 `DSI_CMD_CFG0 = 0x9` 与 ABL 的 `0x8 (RGB888)` 不一致。
- **问题 3b（DSC RC 表抄错芯片）**：原驱动 `xiaomi_l1_set_rc_params()` 误用了 `diting` 诺瓦泰（Novatek `l12`）的 RC 表（`max_qp[0]=8`、`first_line_bpg_offset=13`），与 `thor` 三星 DDIC 的 VESA DSC 1.1 10bpc/8bpp 参数（`max_qp[0]=4`、`first_line_bpg_offset=12`）不符。
- **修复**：
  - 将 `dsi->format` 改为 `MIPI_DSI_FMT_RGB888`（保持 `dsc.bits_per_component = 10`、`bits_per_pixel = 8 << 4`）；
  - 设置 `XIAOMI_L1_PCLK = 226666667`（`1.36 Gbit/s * 4 lanes / 24 bpp`），`XIAOMI_L1_HFP(fps)` 扣除 `dsi_adjust_pclk_for_compression()` 折算后的 `384`（`1440 * 8 / 30`），实测精准命中：
    - `dsi0_pll_bit_clk = 1,359,703,125 Hz`（**1.36 Gbit/s**）
    - `disp_cc_mdss_pclk0_clk = 226,617,188 Hz`
    - `disp_cc_mdss_byte0_clk = 169,962,890 Hz`
  - 逐字节反解原厂 `0x9e` PPS，写入精确的 `min_qp`、`max_qp`、`bpg_offset` 与 `first_line_bpg_offset = 12`。

### Bug #4：冷复位初始化解耦与 `thor-120hz.desktop` 误关面板

- **现象**：即使修完上述寄存器，执行 `xiaomi_l1_reset() + xiaomi_l1_on()` 后 `gpio116` 仍变低且 DCS 读回全 0。通过增加 `skip_init=1` 开关跳过复位/重发初始化，直接复用 ABL 已点亮的 DDIC 状态后：
  - **`gpio116` 立刻保持 `HIGH`**，**`gpio86` 输出精准 60.00 Hz TE 脉冲**，**`DSI_TIMEOUT_STATUS = 0x00000000`**，`glxgears` 从 `2.5 FPS` 跃升至 **`52+ FPS`**！
- **连带坑**：首次测试 `skip_init=1` 时，前 19 秒正常亮着，19.7 秒突然熄灭——查 `dmesg` 发现是开机自启的 `/home/ubuntu/.config/autostart/thor-120hz.desktop` 执行了 `xrandr --rate 120`，触发 `xiaomi_l1_unprepare()` 把面板复位断电了。
- **修复**：
  - 在 [panel-xiaomi-l1-38-0c-0a.c](file:///d:/xiaomi_install_ubuntu_copy/output/panel-xiaomi-l1-38-0c-0a.c) 中默认 `skip_init = true`（保留 ABL 已点亮的三星 LTPO 面板状态，同时在 `xiaomi_l1_unprepare()` 中也受 `skip_init` 保护，避免意外 DPMS/切模式把面板关黑）；
  - 同步修正了 `xiaomi_l1_on()` 中 `0x9e` 多出的 1 字节 `0x00`（`130 -> 129` 字节）及 60Hz/120Hz 指令顺序，留作后续调试冷唤醒的干净基础；
  - 停用 `thor-120hz.desktop`，稳定运行 60Hz。

### Bug #5：“百叶窗一样一行一行花屏”的终极根因——`dsc.slice_height = 25` vs `50`

- **现象**：解耦测试亮屏后，Ubuntu 桌面已经清晰可见且拖动终端飞快，但整屏呈现等间距的水平“百叶窗”条纹花屏。
- **原理分析**：
  - 在 DSC 1.1 中，每个 slice 顶部会重置预测器与码率控制（RC）状态。
  - 原厂 [thor.dts](file:///d:/xiaomi_install_ubuntu_copy/handoff/src/fdt/thor.dts) 第 25295 行明确声明 **`qcom,mdss-dsc-slice-height = <50>;`**，ABL 在点亮屏幕时正是按 **`slice_height = 50`** 配置了三星 DDIC；
  - 而我们之前在 `#5–#7` 内核中把 DPU 编码器改成了 `slice_height = 25`，导致：
    - 第 0–24 行正常解码；
    - 第 25 行 DPU 重置了新 slice，但面板还在继续按第 0 个 slice（50 行高）解码 → 第 25–49 行整条花掉；
    - 第 50 行两边同时开始新 slice → 第 50–74 行又清晰；
    - 如此每 25 行交替清晰/花屏，视觉上就是完美的**水平百叶窗花屏**！
- **修复**：将 `ctx->dsc.slice_height` 改回 **`50`**（支持模块参数 `dsc_slice_height` 覆盖），刷入 `#8` 重启瞬间百叶窗彻底消失，画面锐利清晰、拖动与键盘输入极度流畅！

### Bug #6：Xorg 开启 Glamor 硬件加速 & Slot B A/B 防回退保护

1. **Xorg 配置**（[10-thor-drm.conf](file:///d:/xiaomi_install_ubuntu_copy/phone-overlay/etc/X11/xorg.conf.d/10-thor-drm.conf)）：
   - 切为 `Driver "modesetting"` + `Option "DRI" "3"`（去掉旧的 `AccelMethod "none"`），Xorg 启动时自动加载 `glamoregl`，绑定 **`FD730` OpenGL 4.6**，并关闭 `BlankTime/StandbyTime/SuspendTime/OffTime` 防止熄屏。
2. **A/B 槽位 `successful=1` 防回退保护（关键经验！）**：
   - 调试过程中因连续 7 次重启且 Linux 不会调用 Android `bootctl mark-boot-successful`，Slot B 的 `tries_remaining` 耗尽，ABL 自动切回 Slot A 并写入了 `misc` BCB（`boot-recovery` / `--prompt_and_wipe_data`）。
   - 解决方法：在 Ubuntu 中清空 `/dev/disk/by-partlabel/misc` 前 2048 字节，并直接修改 `/dev/sde` 主/备 GPT 表中 `boot_b`（第 43 分区）的属性位 `0x003f -> 0x007f`（置位 bit 54 `successful=1`、bit 51..53 `tries=7`，并重算主/备 GPT CRC32）。之后即使意外重启也永远锁定在 Slot B，彻底杜绝误回 Slot A 触发清空 `userdata` 的风险。

---

## 4. 最终实机验证清单

| 检查项 | 实测结果 |
| --- | --- |
| 内核版本 | `Linux thor 7.2.10-thor #9 SMP PREEMPT aarch64`（无每帧调试日志刷屏） |
| 屏幕显示 | 1440×3200 @ 60Hz 原生 OLED 清晰亮屏，零花屏、零闪烁、拖动与打字丝滑 |
| GPU 加速 | `glxinfo -B`: `Vendor: freedreno`, `Device: FD730`, `Accelerated: yes`, `OpenGL 4.6` |
| Xorg 后端 | `modesetting` + `glamor X acceleration enabled on FD730` + `DRI3` |
| 硬件链路指标 | `gpio116=in high`、`gpio86=60.00 Hz TE`、`DSI_TIMEOUT=0x0`、`bitclk=1359.7 MHz` |
| 槽位安全 | `boot_b` GPT 属性 `0x007f`（`active=1, successful=1, tries=7`），`misc` BCB 已清空 |
