# Sony IMX989 一英寸大底主摄像头点亮记录（Xiaomi 12S Ultra / thor）

> 本文记录在 Xiaomi 12S Ultra（`thor`，SM8475）原生主线 Linux `7.2.10-thor+` + Ubuntu 26.04 LTS 上，从零完成 **Sony IMX989（1 英寸 50.3 MP，3-trio MIPI C-PHY @ 2.947 Gsym/s）**、**AK7316 对焦马达**、**P24C128F 校准 EEPROM**、**PM8008I + PM8010J 双相机 PMIC**、**CAMSS/CSIPHY v2.1.3**、以及 **Adreno 730 OpenGL ES 3.2 硬件加速 libcamera Software ISP + 对比度自动对焦 + 桌面相机应用** 全链路点亮的完整硬件逆向与排坑过程。

---

## 1. 硬件拓扑逆向（Vendor DTB + CamX Sensormodule + Sensor `.so`）

从厂商 `thor.dtb`（`handoff/src/fdt/thor.dtb`）与手机 `super` 分区 `vendor_a`（`com.qti.sensormodule.thor_semco_imx989_wide.bin`、`com.qti.sensor.thor_semco_imx989_wide.so`）提取出完整板级参数：

| 子系统 | 硬件参数 | 来源验证 |
| --- | --- | --- |
| 图像传感器 | **Sony IMX989**（Semco 模组，Model ID `0x0989` @ reg `0x0016`，实测硅片版本 `rev 0x10`） | `sensormodule.bin` + 实机 I2C 探测 |
| 控制总线 | **CCI0 Master 1**（`&cci0_i2c1`），7-bit 从机地址 `0x10`（8-bit `0x20`） | `thor.dtb` `qcom,cam-sensor0` |
| 主时钟 MCLK | `CAM_CC_MCLK2_CLK`（`TLMM 102`），**19.2 MHz** | `thor.dtb` `clocks = <camcc 80>` |
| 复位引脚 | `TLMM 126`（`GPIO_ACTIVE_LOW`） | `qcom,cam-sensor0` `gpio-reset` |
| **MIPI 路由切换** | **`TLMM 180`（`CAM_MIPISEL0`）低电平 = 直连 SoC CSIPHY1**（高电平为外部 ISPv3 通道） | `cam_sensor_util.c` `POWER_CFG_VAL_TYPE_EX` (`0x2000`) 分析 |
| MIPI CSI-2 接口 | **CSIPHY1**（`port@1`），**3-trio MIPI C-PHY**，OP_PLL `19.2 / 2 * 307 = 2947.2 Msym/s`（V4L2 `link_freq = 1473.6 MHz`） | `qcom,cam-sensor0` `csiphy-sd-index = 1` + 模式 PLL 寄存器 |
| 对焦马达（VCM） | **Asahi Kasei AK7316** @ `&cci0_i2c1 0x0c`（与 AK7314 寄存器完全兼容：10-bit `<< 6` @ `0x00`，模式 `0x02`：`0x00` 激活 / `0x40` 待机） | `thor_semco_imx989_ak7316_wide_actuator` |
| 模组 EEPROM | **Puya P24C128F**（16 KB 只读）@ `&cci0_i2c1 0x50` | `thor_semco_imx989_p24c128f_wide_eeprom` |
| 相机电源树（6 路） | 1. `vaf`: `pm8010j_l6` (3.104 V, RPMh `ldoj6`)<br>2. `vois`: `camera_wide_ois_vaf_ldo` (`TLMM 183`, 3.104 V)<br>3. `vana`: `camera_wide_avdd_ldo` (`TLMM 171`, 2.800 V)<br>4. `vcustom1`: `pm8010j_l4` (1.800 V, RPMh `ldoj4`)<br>5. `vio`: `pm8008i_l4` (1.800 V, `&i2c5 0x08/0x09`, 兼 CCI0 上拉)<br>6. `vdig`: `pm8010j_l1` (1.152 V, RPMh `ldoj1`) | `thor.dtb` + `thor-cmd-db.txt` + `powerSetting` |
| 模拟增益公式 | Sony 14-bit 反比增益：`gain = 16384 / (16384 - code)`，`code ∈ [0..16128]`（1x ~ 64x），黑电平 `64`（10-bit `0x40`） | 反汇编 `com.qti.sensor.thor_semco_imx989_wide.so` |
| 拜耳阵列序 | 厂商 `streamOn` 写 `0x0101 = 0x03`（HFLIP+VFLIP），输出 **`BGGR`（`SBGGR10_1X10`）** | 实机 8 色条像素级逐条验证 |

---

## 2. 攻克的 6 个关键底层坑

1. **CSIPHY v2.1.3 缺失 >2.5 Gsym/s 速率表**：
   - 原 `linux-diting` 的 `data_rate_regs_sm8450_cphy[]` 最高仅覆盖 `5700 Mbps`（2.5 Gsym/s），而 IMX989 C-PHY 运行在 `2947.2 Msym/s`（`6719.6 Mbps`）。
   - 补丁 [camss-sm8450-cphy-3gsps.patch](../output/patches/camss-sm8450-cphy-3gsps.patch) 补齐 `6840 Mbps`（3.0 GSpS：`0x0270=0x01, 0x0274=0x00, 0x0278=0x17`）与 `7980 Mbps`（3.5 GSpS）速率表，C-PHY 一次锁定零错帧。
2. **PM8008I 无中断线 & 压差约束冲突**：
   - `thor` 上 `pm8008i@8` 未接中断引脚，主线 `qcom-pm8008.c` 直接调用 `devm_regmap_add_irq_chip_fwnode(..., 0, ...)` 会以 `-EINVAL` 失败；
   - 且主线 `qcom-pm8008-regulator.c` 将 LDO3/4 `min_dropout_uV` 硬编码为 `300 mV`，而 `thor` 上 `vdd-l3-l4` 接 `vreg_s1c_1p86`（上限 `2.024 V < 1.8 + 0.3 V`），会导致 LDO4 1.8 V 使能失败。
   - 补丁 [pm8008-noirq-and-dropout.patch](../output/patches/pm8008-noirq-and-dropout.patch) 在 `!client->irq` 时直接注册 `pm8008-regulator` 子设备，并将 LDO3/4 压差对齐厂商 DT 的 `56 mV`（`1.856 V <= 1.880 V`）。
3. **MIPI 路由开关 `TLMM 180` (`CAM_MIPISEL0`)**：
   - CamX `powerUpSequence` 中 `CUSTOM_GPIO1` 出现 `0x2001` 与 `0x0` 两项；源码分析确认 `0x2000` 为 `POWER_CFG_VAL_TYPE_EX`（仅用于外挂 ISPv3），直连 SoC 路径须驱动 `TLMM 180 = 0`（低电平）。
4. **IMX989 4 路并行像素管线与 VFE 时钟上限**：
   - IMX989 内部 4 路并行等效像素时钟达 `4.39 GHz`，直接上报 `V4L2_CID_PIXEL_RATE` 会触发 CAMSS VFE `Pixel clock is too high for VFE`；将 `(hts, pixel_rate)` 等比除以 2（`hts = 7216`, `pixel_rate = 2195.2 MHz`）保持行周期与 30.00 fps 帧率精确不变，同时使 VFE RDI 时钟需求落入安全区间。
5. **内置 `=y` 驱动早于 rootfs 挂载导致的固件 `-ENOENT`**：
   - `thor` 采用全内置 `=y` 无模块架构，`imx989` 在开机 `t=0.8s` 即完成探测；驱动改为在 `probe()` 阶段仅校验芯片 ID `0x0989` 与版本号 `rev 0x10`，在首次 `enable_streams()` 时延迟加载并缓存 `imx989-wide.camregs`，实现开机零干预自动就绪。
6. **libcamera `DmaBufAllocator` 优先占用 32 MB 小 CMA 堆导致帧分配失败**：
   - 启用 `CONFIG_DMABUF_HEAPS_CMA=y` 会暴露 `/dev/dma_heap/reserved`（32 MB），`libcamera` 优先于 `/dev/dma_heap/system` 打开它导致第 3 帧 `ENOMEM`。关闭 `CONFIG_DMABUF_HEAPS_CMA`、仅保留 `CONFIG_DMABUF_HEAPS_SYSTEM=y` + `CONFIG_UDMABUF=y` 后彻底解决。

---

## 3. 产出文件索引

- **内核驱动与补丁**：
  - [output/imx989.c](../output/imx989.c)（Sony IMX989 V4L2 传感器驱动）
  - [output/patches/imx989-kconfig-makefile.patch](../output/patches/imx989-kconfig-makefile.patch)
  - [output/patches/camss-sm8450-cphy-3gsps.patch](../output/patches/camss-sm8450-cphy-3gsps.patch)
  - [output/patches/pm8008-noirq-and-dropout.patch](../output/patches/pm8008-noirq-and-dropout.patch)
  - [output/patches/ak7375-add-ak7316.patch](../output/patches/ak7375-add-ak7316.patch)
  - [output/sm8475-xiaomi-thor.dts](../output/sm8475-xiaomi-thor.dts) & [output/thor-full.config](../output/thor-full.config)
- **固件提取脚本**（不提交厂商二进制，本地一键从 `vendor_a` 生成）：
  - [scripts/extract-imx989-camregs.py](../scripts/extract-imx989-camregs.py) -> `/lib/firmware/qcom/sm8475/xiaomi/thor/imx989-wide.camregs`
- **libcamera 0.7.0 补丁（手机本机编译签名 `.deb`：`0.7.0-1ubuntu2thor1`）**：
  - [output/patches/0002-libcamera-software_isp-Add-focus-control.patch](../output/patches/0002-libcamera-software_isp-Add-focus-control.patch)
  - [output/patches/0003-ipa-libipa-Add-Sony-IMX989-sensor-helper-and-prop.patch](../output/patches/0003-ipa-libipa-Add-Sony-IMX989-sensor-helper-and-prop.patch)
  - [output/patches/0004-software_isp-Contrast-detection-autofocus.patch](../output/patches/0004-software_isp-Contrast-detection-autofocus.patch)
  - [output/patches/0005-software_isp-AWB-highlight-clip-fix-and-manual-AE-AWB.patch](../output/patches/0005-software_isp-AWB-highlight-clip-fix-and-manual-AE-AWB.patch)（修复泛绿/高光发粉 + 手动曝光/增益/白平衡控制）
- **手机端用户态配置与桌面应用**：
  - [phone-overlay/usr/share/libcamera/ipa/simple/imx989.yaml](../phone-overlay/usr/share/libcamera/ipa/simple/imx989.yaml)
  - [phone-overlay/etc/udev/rules.d/60-thor-camera.rules](../phone-overlay/etc/udev/rules.d/60-thor-camera.rules)
  - [phone-overlay/usr/local/bin/thor-camera-ui](../phone-overlay/usr/local/bin/thor-camera-ui) & [phone-overlay/home/ubuntu/Desktop/Camera.desktop](../phone-overlay/home/ubuntu/Desktop/Camera.desktop)
  - [phone-overlay/usr/local/bin/thor-cam](../phone-overlay/usr/local/bin/thor-cam)（命令行 / HTTP 自动化拍摄工具，见第 5 节）

---

## 4. 实机验证结果

- **I2C / 设备探测**：`imx989 1-0010`（Model `0x0989`, `rev 0x10`）、`ak7375 1-000c`（`focus_absolute 0..1023`）、`at24 1-0050`（16 KB EEPROM）、`pm8008i` 7 路 LDO、`pm8010j` 7 路 LDO 全部零报错自动探测。
- **RAW10 裸流采集**：`4096×3072`、`4096×2304`、`1920×1080`、`1280×720` 四档全通；8 色条精确匹配 `BGGR`（`0.0 / 1023.0` 零错比特）；模拟增益 `1x / 16x / 64x` 暗噪声标准差 `0.50 → 0.96 → 2.44`。
- **libcamera + Adreno 730 GPU 软 ISP + 自动对焦**：
  - `cam -l` 零警告识别 `Internal back camera (/base/soc@0/cci@ac15000/i2c-bus@1/camera@10)`；
  - `IPASoft: Exposure 8-10024, gain 1-64`，自动启用 **Mesa 26.0.8 OpenGL ES 3.2（Adreno 730 EGL）** 去拜耳；
  - `1920×1440` 稳定 **30.00 fps**，`4096×3072`（12.6 MP）最高 **30.00 fps**；
  - 暴露完整 `AfMode`（`Manual / Auto / Continuous`）、`AfTrigger` 与 `LensPosition [0..100]` 控制；
  - **5 色温分区色彩校正矩阵（CCM）**：基于 IMX989 标定参数在 `imx989.yaml` 中配置 `2300K / 2900K / 4000K / 5000K / 6500K` 五段 3×3 CCM（运行于 Adreno 730 GPU 着色器，无额外 CPU 开销），同时配合 `Contrast=1.12` / `Saturation=1.05`（第二轮彻底修复泛绿见下文 patch 0005）；
  - **类 iPhone 点击对焦（Touch-to-Focus）**：`thor-camera-ui` 在点击取景框任意位置后，将屏幕坐标精确逆映射至原始传感器 ROI 区域，使用 `AfModeManual` + 管线元数据同步（等待 `LensPosition` 到位并稳定 1 帧曝光），执行「粗扫（EEPROM 标定无穷远~微距区间）→ 细扫 → 抛物线亚步长峰值拟合」锁定焦点，并在取景框绘制动画黄色对焦框 → 合焦转绿；
  - **MP4 视频录制（H.264 + PipeWire AAC 音频）**：`thor-camera-ui` 内置后台 `ffmpeg` 编码线程，将原始 `bgr0` 帧流式送入 `libx264`（NEON 加速旋转）并同步采集 PipeWire 默认麦克风（`48 kHz` 立体声 AAC），实测 `1440×1920 @ 30 fps` 零丢帧（`written=140, dropped=0`），支持录制期间实时点击切换焦点，视频保存至 `~/Videos/DCIM/VID_*.mp4`。
- **色彩修复（第二轮，patch 0005）**：
  - **根因**：原版 libcamera 软 ISP 的灰世界 AWB 把**过曝像素**也计入 R/G/B 均值，加上 GPU 着色器在应用 `CCM×AWB` 合成矩阵之前不做裁剪，导致：
    1. 有大块白色/高光的场景 AWB 增益被拉偏（蓝增益顶到 4.0），整体泛绿；
    2. 已饱和的高光被 CCM 负系数「掰」成粉/品红色（白桌面发粉）。
  - **修复**：`swstats_cpu.cpp` 统计时剔除 ≥240/255 的饱和像素；`awb.cpp` 加入时域平滑（α=0.3）；着色器改为「黑电平扣除 → 白平衡增益 → **裁剪到 [0,1]** → CCM」；`imx989.yaml` 恢复为厂商标定的 5 段 CCM 原值（行和=1.0，不再人为压绿）。
  - **实测**：修复后多张实拍 `G/R ≈ 1.00–1.02`、`G/B ≈ 1.01–1.04`，白墙/白色充电器呈中性白，木纹自然，高光不再发粉。
- **照片分辨率**：相机 App 默认改为 **4096×3072 全幅 12.6 MP**（之前默认 1920×1440 预览档，所以照片只有几百 KB），JPEG `quality=97`、`4:4:4` 不降采样色度，实拍单张 **6–11 MB**。
- **录像音量**：机身 DMIC 原始电平很低（人声峰值仅约 −23 dBFS），录像音轨默认加 `highpass 80 Hz → +24 dB → alimiter 0.95` 处理，人声响亮且不爆音（`thor-cam video --audio-gain N` 可调）。
- **专业手动模式（M 手动）**：相机 App 顶部 `M 手动` 按钮展开快门（1/10000 s – 30 ms）与增益（1×–64×）对数滑块；`∞` 按钮一键锁无穷远（星空/远景）；`AF/MF` 切换手动对焦滑块。底层通过 patch 0005 新增的 `AeEnable / ExposureTime / AnalogueGain / ExposureValue / AwbEnable / ColourGains` libcamera 控件实现，任何 libcamera 程序（`cam`、`qcam`、Python）均可使用。

---

## 5. 命令行 / 自动化拍摄：`thor-cam`

[thor-cam](../phone-overlay/usr/local/bin/thor-cam) 是一个不依赖图形界面的命令行 + HTTP 控制工具，供脚本、识别、自动化拍照、流星监测等外部程序调用。

> [!IMPORTANT]
> 相机同一时间只能被一个进程占用。运行 `thor-cam` 前请先关闭桌面「相机」App（否则报 `No IMX989 camera found`）。

### 5.1 拍照 `thor-cam photo`

```bash
# 自动曝光 + 中心自动对焦，12.6MP，输出 JSON 元数据
thor-cam photo -o ~/Pictures/DCIM/a.jpg --json

# 点哪对哪：ROI 对焦在画面左上 (u,v 为旋转后画面的归一化坐标)
thor-cam photo --roi 0.3,0.3 -o roi.jpg

# 全手动：快门 20ms、增益 4x、手动白平衡 R/B、镜头位置 30
thor-cam photo --exposure 20000 --gain 4 --wb-gains 1.6,2.2 --lens 30 -o manual.jpg

# 星空/流星延时：无穷远、30ms、32x，每 2 秒一张共 600 张
thor-cam photo --size 1920x1440 --focus infinity --exposure 30000 --gain 32 \
               --count 600 --interval 2 -o ~/Pictures/DCIM/sky_{i}.jpg

# 输出到 stdout 直接喂给其它程序
thor-cam photo --size 1920x1440 -o - | python3 detect.py

# 指定镜头拍摄：--camera wide (1x主摄) / ultra (0.5x超广角) / tele (5x长焦)
thor-cam photo --camera ultra -o ~/Pictures/DCIM/ultra.jpg --json
```

---

## 6. 多摄扩展、双指缩放切镜头与 PyTorch 流星循环录制

### 6.1 多摄硬件与驱动状态（SM8475 量产版 `thor_24.dts`）

| 镜头 | 传感器 / 模组 | 总线与从机地址 | 时钟 / 复位 / 电源 | 当前状态 |
| --- | --- | --- | --- | --- |
| **1x 主摄** | Sony IMX989（1 英寸）+ AK7316 AF | `cci0_i2c1 @ 0x10` | `MCLK2 (gpio102)`, `rst gpio126`, `mipisel gpio180` | ✅ 全功能（12.6MP / 录像 / AF / 手动） |
| **0.5x 超广角** | Sony IMX586（4-lane D-PHY）+ AK7314 AF | `cci0_i2c0 @ 0x1a` | `MCLK1 (gpio101)`, `rst gpio60`, `AVDD gpio107`, `pm8008i_l1/l4/l5` | ✅ 已点亮（12MP `3992×3000` + GPU ISP + AF） |
| **5x 潜望长焦** | Sony IMX586（3-trio C-PHY）+ SEM1217S OIS | `cci1_i2c0 @ 0x1a` | `MCLK0 (gpio100)`, `rst gpio128`, `AVDD gpio174`, `pm8008i_l2/l4/l6/l7` | ⚠️ 驱动/固件/DTB 已就绪；`cci1` 总线与 OIS/陀螺仪 (`0x61`/`0x35`) 已应答，传感器 `0x1a` 暂 NACK 待进一步排查 |
| **前置 32MP** | OmniVision OV32C | `cci1_i2c1 @ 0x18` (`cci3`) | `gpio208/209` 受 TrustZone AON 保护 | ⚠️ `ov32c.c` 与固件已就绪；为避免触发 TZ XPU 重启，主线 TLMM 暂不触碰 `gpio208/209` |

> **关键硬件踩坑记录**：
> 1. 生产版 SM8475 `thor`（`thor_24.dts`）上，超广角复位引脚为 **`gpio60`**，底扬声器 `cs35l41@42` 复位为 **`gpio24`**（早期 SM8450 工程板 `thor_21` 是反的，混用会导致扬声器与超广角冲突）。
> 2. `cci3`（`gpio208/209`）由 TrustZone AON 保护，主线 `&cci1` 必须覆写 `pinctrl-0 = <&cci2_default>` 避免触碰 `gpio208/209`。

### 6.2 双指缩放与自动切换光学镜头

[thor-camera-ui](../phone-overlay/usr/local/bin/thor-camera-ui) 现已支持：
- **双指捏合缩放**（`Gtk.GestureZoom`）与底部快捷倍率栏（`0.5x | 1x | 2x | 5x | 10x`，最高 `20x`）；
- **自动光学镜头切换**：缩放 `< 0.95x` 自动切至 **0.5x 超广角 IMX586**，`0.95x ~ 5x` 使用 **1x 主摄 IMX989**，`>= 5.0x` 在长焦在线时自动切至 **5x 潜望长焦**（否则平滑使用主摄高像素数码裁切）；
- 预览、拍照、录像与点击对焦 ROI 均同步适配当前缩放倍率。

### 6.3 主摄流星循环录制 + PyTorch 自动检测

- **PyTorch 检测引擎**：[thor-meteor-detect](../phone-overlay/usr/local/bin/thor-meteor-detect) 调用机内已有 PyTorch 环境（`/home/ubuntu/ocr/.venv/bin/python`，PyTorch 2.15 + OpenCV 5.1），基于时间维 `Max - Median` 背景扣除 → MAD 噪声估计 → 18 方向 Conv2D 匹配滤波条纹检测 → PCA 线性度 + 持续时间 + 时空单调推进相关性判断流星，单段 10 秒视频分析耗时约 `1.3–1.8s`。
- **桌面一键模式**：点击 `thor-camera-ui` 顶部 **`☄️ 流星`** 按钮，自动切至 1x 主摄、锁焦 `∞`（`19.1`）、设夜景曝光（`30ms`, `32x`），连续 10 秒循环录制，最多保留最近 10 段缓冲；后台异步检测，**有流星自动归档至 `~/Videos/DCIM/meteors/METEOR_*.mp4`（附带最大投影轨迹预览图 `*_streak.jpg` 与 `.json`）**，无流星自动删除。
- **命令行模式**：
```bash
# 默认：10 秒一段、最多保留 10 段缓冲、自动检测并删除无流星片段
thor-cam meteor

# 自定义段长/阈值/保留策略
thor-cam meteor --segment 10 --keep-recent 10 --threshold 0.55 --out-dir ~/Videos/DCIM/meteors
```

| 参数 | 说明 |
|---|---|
| `--size WxH` | 流分辨率：`4096x3072`（默认）/ `1920x1440` / `1920x1080` / `1280x720` |
| `--focus auto\|manual\|infinity\|macro` | 对焦模式；`--lens 0..100` 直接指定镜头位置（无穷远≈19，10 cm 微距≈46） |
| `--roi u,v` | 自动对焦区域中心 |
| `--exposure µs` / `--gain x` | 任一出现即切换为手动曝光 |
| `--ev -2..2` | 自动曝光补偿 |
| `--wb-gains R,B` | 手动白平衡增益 |
| `--count N --interval s` | 连拍 / 延时；`--refocus-each` 每张重新对焦 |
| `--quality` / `--json` / `--rotate` | JPEG 质量、JSON 输出、旋转（默认 90° 竖拍） |

### 5.2 录像 `thor-cam video`

```bash
thor-cam video -d 30 -o clip.mp4                       # 30 秒 1080p + 增强麦克风
thor-cam video -d 0 --segment 300 --no-audio \
    --focus infinity --exposure 30000 --gain 48 \
    -o ~/Videos/DCIM/meteor.mp4                         # 流星整夜录制，每 5 分钟切一段，Ctrl-C/SIGTERM 结束
```

### 5.3 HTTP 控制服务 `thor-cam serve`

```bash
thor-cam serve --port 8765 --size 1920x1440            # 默认只监听 127.0.0.1；局域网访问加 --host 0.0.0.0
```

| 接口 | 作用 |
|---|---|
| `GET /status` | 分辨率、帧率、曝光/增益/色温/镜头位置、录像状态 |
| `GET /frame.jpg?max_w=1280&q=85` | 取最新一帧（给 OpenCV/YOLO 识别用） |
| `GET /mjpeg?max_w=960` | MJPEG 实时流（浏览器 / `cv2.VideoCapture` 可直接打开） |
| `POST /focus` | `{"mode":"auto","u":0.5,"v":0.5,"wait":true}` / `{"mode":"infinity"}` / `{"mode":"manual","lens":30}` |
| `POST /config` | `{"exposure_us":15000,"gain":3}` / `{"ae_enable":true,"ev":0.7}` / `{"wb_gains":[1.6,2.1]}` / `{"awb_enable":true}` |
| `POST /photo` | `{"output":"/path.jpg","autofocus":true}` → 返回 JSON 元数据 |
| `POST /video/start` · `POST /video/stop` | `{"output":"/path.mp4","audio":true,"segment":0}` |

Python 示例：

```python
import cv2, requests
api = "http://127.0.0.1:8765"
requests.post(f"{api}/focus", json={"mode": "auto", "wait": True})
cap = cv2.VideoCapture(f"{api}/mjpeg")
ok, frame = cap.read()                       # 识别...
if ok:
    requests.post(f"{api}/photo", json={"output": "/home/ubuntu/Pictures/DCIM/hit.jpg"})
```

**实测（手机端）**：`photo` 自动/手动 12.6 MP（5–6 MB，手动参数精确生效：`exp=19999µs gain=4.0 wb=[1.6,2.2] lens=30.0`）；`video` 1080×1920 H.264 + AAC 182 帧；连拍 3 张间隔 1 s；`serve` 29.4 fps，`/status /frame.jpg /focus /config /photo /video/* /mjpeg` 全部返回正常。
