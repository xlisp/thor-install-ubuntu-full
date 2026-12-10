# Xiaomi 12S Ultra（thor）原生 Ubuntu 移植

> 在小米 12S Ultra 上运行**真正的原生 Ubuntu**（apt/debootstrap，非 Ubuntu Touch、
> 非 Halium、非 chroot/proot），基于上游稳定版主线内核 + 自研设备树与面板驱动。
> 参考并复用同 SoC 姊妹机型 Xiaomi 12T Pro（diting）的成熟移植
> [royka1/diting-ubuntu](https://github.com/royka1/diting-ubuntu)。

| 检查项 | 结果 |
| --- | --- |
| 设备 | Xiaomi 12S Ultra（2203121C，代号 `thor`） |
| SoC | Qualcomm SM8475（骁龙 8+ Gen 1，taro 平台） |
| 原系统 | HyperOS 3.0.6.0.VLACNXM（Android 15，中国版 ROM，保留于 Slot A） |
| Bootloader | ✅ 已解锁（运行于 Slot B，严禁切回 Slot A 以防清空 Ubuntu `userdata`；每次 `fastboot set_active b` 后务必重设 `boot_b` `successful_boot=1`，详见 [docs/01-boot-architecture.md](docs/01-boot-architecture.md#8-致命防呆指南ab-防回退misc-卡-fastboot-与-twrp-安全红线)） |
| 主线内核 | ✅ `7.2.10-thor+`（全内建 `=y`：原生 Adreno 730 GPU/OLED + USB OTG 全外设 + 5G IPA/RmNet/RMTFS + AudioReach 声卡/语音通话/听筒切换 + **Sony IMX989 1英寸主摄/CAMSS C-PHY/AK7316 对焦/PM8008I+PM8010J**，[output/boot-full.img](output/boot-full.img)） |
| 图形与 GPU | ✅ **Adreno 730（`freedreno FD730` OpenGL 4.6 + Glamor 硬件加速）** + 原生 1440×3200 三星 OLED 面板（[docs/04-gpu-oled-bringup.md](docs/04-gpu-oled-bringup.md)） |
| 5G 移动网络 | ✅ **Snapdragon X65 5G NR SA + IPA v5.1 + QMAPv5 双栈（IPv4/IPv6）**，开机自动联网、断 WiFi 自动切换、室内实测 103.4 Mbps / 34.9 ms（[docs/06-5g-cellular-modem-bringup.md](docs/06-5g-cellular-modem-bringup.md)） |
| GPS / GNSS 卫星定位 | ✅ **Snapdragon X65 基带 QMI LOC 多星座（GPS/GLONASS/Galileo）NMEA + GeoClue 按需定位**（补丁版 `libqmi 1.38.0-1thor1` + `ModemManager 1.25.95-1ubuntu1thor2` 支持 `AFW` 客户端鉴权与 Position Report 回退，[docs/09-gps-gnss-qmi-loc-bringup.md](docs/09-gps-gnss-qmi-loc-bringup.md)） |
| 电话 / 短信 / 音频 | ✅ **双向 VoLTE/VoNR 清晰通话（呼出 + 呼入响铃接听）+ 中英文短信 + PipeWire/SMPlayer 桌面音频全通**（自研 `thor-imsd`、修复 `ModemManager` netlink UAF、`XIAOMI-THOR-tplg.bin`、`CS35L41` 双功放校准 + TLMM 52 听筒切换 + `WCD938x` 双通道无冲突麦克风 + 桌面 `电话`/`短信`，[docs/07-voice-call-sms-audioreach-bringup.md](docs/07-voice-call-sms-audioreach-bringup.md)） |
| 主摄像头（1 英寸大底） | ✅ **Sony IMX989（50.3 MP 1 英寸传感器，3-trio MIPI C-PHY @ 2.947 Gsym/s）+ AK7316 对焦马达 + P24C128F EEPROM**，Adreno 730 OpenGL ES 3.2 GPU 加速 `libcamera` 软 ISP 30 fps 实时出图、5 段 CCM 色彩校正、类 iPhone 点击对焦/手动对焦、12.6 MP 拍照、H.264+AAC 录像、专业手动模式（快门/增益/白平衡）与桌面 `相机` 应用，另附 `thor-cam` 命令行/HTTP 自动化拍摄工具（[docs/08-imx989-camera-bringup.md](docs/08-imx989-camera-bringup.md)） |
| USB OTG | ✅ **Type-C 双角色（Host ↔ Device）**，UCSI 自动切换，内置 U 盘（FAT32/exFAT/NTFS3 自动挂载）与 ESP32 串口驱动（[docs/05-usb-otg-host-bringup.md](docs/05-usb-otg-host-bringup.md)） |
| 用户态 | ✅ Ubuntu 26.04 LTS `resolute` arm64（221 GB UFS + 10 GB Swap + **Phosh Wayland 手机壳**（`phoc` + `Stevia` 软键盘 + XWayland）+ RustDesk 1.5.3 + 触摸 + WiFi + 5G 流量 + 电话/短信/音频 + **IMX989 1英寸主摄相机** + SSH/ADB） |
| 详细点亮与重刷文档 | 📖 **[BRINGUP-RECORD.md](BRINGUP-RECORD.md)**（全过程排坑、安全重刷步骤、脚本与配置索引） |

> **🎉 最新进展（2026-12-09）**：
> - **深度休眠（`deep` + `thor-resuspend`）与 `thor-power` 功耗管理**：内建 `CONFIG_RTC_DRV_PM8XXX`/`CONFIG_QCOM_STATS`/`CONFIG_CRYPTO_DEV_QCE` 并为原生 DRM `vendor_boot` 移除 `*_ignore_unused` 改用 `fw_devlink.sync_state=timeout`（30+ 路闲置 LDO 与 `gfx`/`ebi`/`cx_ao` 自动断电、DDR 回落 547 MHz）；打通电池闲置自动硬件深睡 + 防小米 ADSP 8 分钟误唤醒 `thor-resuspend` 钩子 + **`thor-power`** 一键切换（默认 `low` 低功耗自动休眠，跑大模型/开发切 `thor-power perf` 自动加休眠锁 + 8 核 3.19GHz 满血，[docs/10-power-optimization-and-thor-power.md](docs/10-power-optimization-and-thor-power.md)）；
> - **GPS / GNSS 卫星定位与 GeoClue 全链路打通**：定位 SM8475 基带拒绝启动定位（`QMI protocol error (46): 'GeneralError'`）源于高通新固件的 `AFW` 客户端鉴权门控；本机合入上游补丁重编安装 `libqmi 1.38.0-1thor1` 与 `ModemManager 1.25.95-1ubuntu1thor2`（保留 netlink UAF 修复，重排 LOC 注册顺序并增加 Position Report NMEA 回退）且开启 Phosh 定位开关，实机打通 GPS/GLONASS/Galileo 多星座 NMEA 输出与 GeoClue 自动按需唤醒（[docs/09-gps-gnss-qmi-loc-bringup.md](docs/09-gps-gnss-qmi-loc-bringup.md)）；
> - **Sony IMX989 一英寸大底主摄全链路点亮**：逆向提取 `thor` 双相机 PMIC（PM8010J + PM8008I）与 `TLMM 180` MIPI 开关、14-bit 增益公式及 2.947 Gsym/s 3-trio C-PHY 速率表；自研 [imx989.c](output/imx989.c) 驱动并补齐 CSIPHY v2.1.3 3.0/3.5 GSpS 速率档、PM8008 无 IRQ/56mV 压差与 AK7316 对焦马达；手机本机编译签名版 `libcamera 0.7.0-1ubuntu2thor1`（启用 **Adreno 730 OpenGL ES 3.2 GPU 硬件去拜耳 30 fps** + **AK7316 对比度自动对焦**），桌面新增触屏 **`相机`** 应用（[docs/08-imx989-camera-bringup.md](docs/08-imx989-camera-bringup.md)）；
> - **双向清晰电话、中英文短信与 PipeWire 桌面音频全通**：攻克上游 `81voltd` 忽略 `profile_idx_3gpp`、Ubuntu 26.04 `ModemManager 1.25.95` netlink UAF 段错误、`WCD938x` SoundWire 双麦总线冲突、`Forte_acdb_cal.acdb` 缺失 `NETWORK=LTE` 校准键、PipeWire 开机 `Dummy Output` 以及 5G SA 小区 EPS Fallback 呼入失败等全部底层问题；实机实现 **呼出/呼入双向清晰通话 + 听筒/免提切换 + 中英文短信收发 + SMPlayer/PipeWire 桌面视频音频 + 来电自动让出/恢复声卡**（[docs/07-voice-call-sms-audioreach-bringup.md](docs/07-voice-call-sms-audioreach-bringup.md)）；
> - **GPU 与原生 OLED**：已彻底打通 **Adreno 730 GPU 硬件加速（OpenGL 4.6 / Glamor）与原生 1440×3200 三星 OLED 面板**，窗口拖动与打字丝滑流畅，并已预装 **RustDesk 1.5.3**；
> - **5G 手机蜂窝流量**：已打通 **Snapdragon X65 基带 + IPA v5.1 + RmNet QMAPv5 + RMTFS/TQFTPSERV/ModemManager/NetworkManager**，开机零干预自动注册 **5G NR SA（`n41` 100MHz）**、获取 IPv4/IPv6 双栈地址，断 WiFi 自动切 5G（实测 `ping` 34.9 ms、室内 8 线程 103.4 Mbps 零丢包），桌面自带 **`5G 移动数据`** 触屏管理工具（支持一键换卡切四大运营商 APN）；
> - **USB OTG 外设**：已打通 Type-C UCSI 自动主从切换，插 U 盘自动挂载 `/media/ubuntu/`、直连 ESP32 串口免权限、切回电脑自动恢复 USB 调试网卡；
> - **基础硬件全通**：UFS（221 GB）、触摸屏（STM FTM5）、WiFi（QCA6490 `ath11k`）、电池/充电（ADSP `battmgr`）、Windows 免驱 USB RNDIS 网络与串口（`ssh root@169.254.42.1` / `COM7`）、ADB TCP 5555、触控软键盘（`onboard` + 顶栏一键 ⌨ 切换按钮）均已实机稳定可用，且已为 Slot B 写入 GPT `successful=1` 防回退保护。
>
> - 快速安全重刷内核（保留 Ubuntu 数据，仅刷 Slot B，默认原生 GPU+OLED）：
>   - **macOS**：`./scripts/flash-thor-macos.sh`（刷完自动回标 `successful_boot=1`；如需回退 `simpledrm` 传 `--display simpledrm`，全量重装传 `--mode full`，仅补标永不回退传 `--mark-only`）
>   - **Windows**：`.\scripts\flash-thor.ps1`（如需回退 `simpledrm` 传 `-Display SimpleDRM`）
> - 完整点亮排坑记录、校验值与重装手册见：**[BRINGUP-RECORD.md](BRINGUP-RECORD.md)**
> - 底层原理专题文档（启动全链路 / USB 自举 / 电源管理 / **GPU+OLED** / **USB OTG** / **5G 蜂窝流量**）见：**[docs/README.md](docs/README.md)**
> - 手机端全部自定义脚本与配置文件已归档在 **[phone-overlay/](phone-overlay/)**，自动化脚本见 **[scripts/](scripts/)**。

## 目录

- [1. 可行性调研结论](#1-可行性调研结论)
- [2. 硬件逆向：从厂商 DTB 提取 thor 板级参数](#2-硬件逆向从厂商-dtb-提取-thor-板级参数)
- [3. 移植架构与产出清单](#3-移植架构与产出清单)
- [4. 面板驱动的诞生过程](#4-面板驱动的诞生过程)
- [5. 设备树 sm8475-xiaomi-thor.dts](#5-设备树-sm8475-xiaomi-thordts)
- [6. 内核配置](#6-内核配置)
- [7. Ubuntu rootfs 的构建](#7-ubuntu-rootfs-的构建)
- [8. boot/vendor_boot 镜像与 ABL 细节](#8-bootvendor_boot-镜像与-abl-细节)
- [9. macOS 交叉编译：踩过的 9 个坑与全部解法](#9-macos-交叉编译踩过的-9-个坑与全部解法)
- [10. 目录结构](#10-目录结构)
- [11. 构建与刷机操作手册](#11-构建与刷机操作手册)
  - [分区大小（256G 版实测）与双槽位安全网](#分区大小256g-版实测与双槽位安全网)
  - [配置 Swap 交换空间](#配置-swap-交换空间)
- [12. 当前状态与已知限制](#12-当前状态与已知限制)
- [13. 硬件点亮路线图：刷入后什么能用？](#13-硬件点亮路线图刷入后什么能用)
- [14. 刷入 Ubuntu 后，Mac 还能用 adb 连接吗？](#14-刷入-ubuntu-后mac-还能用-adb-连接吗)
- [15. 与 Ubuntu Touch 的对比：好处和区别](#15-与-ubuntu-touch-的对比好处和区别)
- [16. 致谢与参考](#16-致谢与参考)

---

## 1. 可行性调研结论

2026-11 调研（研究记录见对话与 [postmarketOS wiki](https://wiki.postmarketos.org/wiki/Xiaomi_12S_Ultra_(xiaomi-thor))）：

**thor 没有任何现成移植**：

- postmarketOS（现更名 Nura）的 thor 页面是"not booting"占位页，pmaports 无 `device-xiaomi-thor` 包
- 主线内核 `arch/arm64/boot/dts/qcom/` 无任何小米 SM8450/SM8475 手机
- 小米从未发布 12S 系列内核源码（[MiCode issue #4782](https://github.com/MiCode/Xiaomi_Kernel_OpenSource/issues/4782)，甚至删过 mayfly 的源码）
- sm8450-mainline 社区组织有 cupid/zeus/pipa 树，但无 thor

**但 taro 平台 SoC 级支持已成熟**，姊妹机型有完整可用的原生 Ubuntu：

| 机型 | 代号 | 项目 | 完成度 |
| --- | --- | --- | --- |
| 小米 12T Pro | diting（同 SM8475） | royka1/diting-ubuntu（Ubuntu 26.04 + Phosh，内核 7.2.10） | 电话/短信/5G/120Hz/GPU/WiFi/BT/音频全可用 |
| 小米 Pad 6 Pro | liuqin（同 SM8475） | yzddmr6/xiaomipad-6pro-mainline（Ubuntu 26.04 + GNOME） | 平板全功能 |

因此策略确定为：**fork diting 的 SoC 级成果（内核补丁系列 + 构建系统 + 部署知识），
自研 thor 的板级部分（设备树 + 面板驱动 + 配置）**。diting 与 thor 共享：
UFS/USB(eUSB2+PTN3222)/WCN6855 WiFi/QUP 布局/内存 carveout/PMIC 拓扑，差异集中在
面板、触摸固件、扬声器接线与 5 路电压约束。

**Bootloader 解锁（关键路径）**：中国版 HyperOS 3 需小米社区 App 申请（等级+答题），
**每账号每年仅 1 台**，通过后绑定设备等 **72 小时** 才能执行 `fastboot flashing unlock`。
本仓库所有构建工作就是为了等这 72h 期间完成"解锁即可刷"。

## 2. 硬件逆向：从厂商 DTB 提取 thor 板级参数

手机还在 Android 上时，通过 adb 读取 `/sys/firmware/fdt` 的反编译产物
（[sm8450-mainline/fdt](https://github.com/sm8450-mainline/fdt) 的 `thor.dtb`），
用两个自写脚本提取：

- **`scripts/fdt_extract.py`**：基于 fdt 仓库自带 pyfdt，绕开其把裸整数误判为
  phandle 的打印缺陷，输出**原始词值**并正确解析真 phandle 引用
- **`scripts/regdiff.py`**：对比 thor 与 diting 的全部 73 个 rpmh-regulator 叶节点约束

### 决定性发现

1. **真实面板不是 Sharp 节点**。厂商 DTB 的 `chosen/bootargs` 里明确写着
   `msm_drm.dsi_display0=qcom,mdss_dsi_l1_38_0c_0a_dsc_cmd`——真实面板是
   `l1_38_0c_0a`（"xiaomi 38 0c 0a cmd mode dsc dsi panel"），Sharp `sharp_qhd_plus_dsc_cmd`
   只是同文件里的未启用备选。误用 Sharp 的双 DSI 方案会白费功夫（l1 是**单 DSI**）。
2. **面板参数**：1440×3200 LTPO AMOLED，单 DSI 4-lane，cmd 模式，DSC 1.1
   （10bpc/8bpp，slice 720×50×2），LTPO 8 档刷新率（120/90/60/40/30/24/10/1Hz），
   背光走 DCS 0x51（16-bit 大端反相 DBV，min 4 / max 2047），复位 GPIO106。
3. **触摸与 diting 同接线**：STMicro FTM5 在 QUP SE4 `spi@990000`，IRQ TLMM 21 /
   复位 TLMM 20；供电直接用 PMIC 轨（avdd=L9C 3.3V，vdd=L2C 1.8V），
   固件 `st_fts_l1.ftb` 以 10 倍分辨率上报（14400×32000）。
4. **扬声器**：双 Cirrus CS35L41（0x42=B / 0x43=T），I2C15(0x880000) 400kHz，
   复位 TLMM 24/66，中断 TLMM 63/88——diting 同款只是地址不同。
5. **电压约束 diff（12 处，5 路实质差异）**：L3C 2.7V(diting 3.3V)、L7C 3.304V、
   L9C 3.3V 固定、L11C 3.008V 固定、L12C 1.8V 固定；thor 还多一颗
   PM8010 显示 PMIC（7 路 LDO，暂无消费者，未纳入）。
6. **ABL 引导 ID 与 diting 完全一致**：`qcom,msm-id <531 65536 540 65536 530 65536>`、
   `qcom,board-id <65544 0>`、splash 缓冲同为 `0xb8000000 + 0x2b00000`。
7. 内存 carveout（ADSP 0x9fd00000/0x3100000 等）与主线 sm8450.dtsi 默认值一致；
   ramoops 布局同 diting（0xa7000000，2MiB console + 2MiB pmsg），失败启动的
   内核日志可从 Android pstore 读回。

提取的完整原始 DTS 存档在 `backup/thor-raw-dts.txt` 与 `backup/diting-raw-dts.txt`；
厂商命令序列生成的 C 代码存档在 `backup/on60.c` / `backup/on120.c` / `backup/off.c`。

## 3. 移植架构与产出清单

```
Android boot v4 (A/B, header 4, pagesize 4096)
├── boot.img        61M  内核 Image（未压缩 arm64，约 64MB）
└── vendor_boot.img 124K  mainline DTB + cmdline（无 initramfs，内核直挂 rootfs）
userdata (sda36) ─── rootfs.img 12G ext4（首启 resize2fs 扩满分区）
```

| 产出 | 说明 |
| --- | --- |
| `output/boot.img` | mainline Image + 注入 ABL id 的 DTB |
| `output/vendor_boot.img` | DTB 载体，cmdline `console=tty0 earlycon fw_devlink.sync_state=timeout root=/dev/sda36 rw` |
| `output/rootfs.img` | Ubuntu 26.04 arm64，127 包（base 87 + 依赖闭包 40），e2fsck 0 错误，稀疏文件实占 427M |

**关键驱动全部内建**（`=y`）：UFS/QMP PHY/inline crypto、eUSB2+PTN3222+configfs gadget、
DRM/DSI/面板/触摸、CS35L41、CAMCC、ramoops/pstore——首启不依赖 initramfs 和模块加载。

## 4. 面板驱动的诞生过程

`thor-port/panel-xiaomi-l1-38-0c-0a.c`（内核树内同名文件，Makefile/Kconfig/binding 已加）。

厂商 DT 的命令 blob 格式（从 lmdpdg 生成器源码逆向确认）：

```
[dtype 1B][ctrl 1B][vc 1B][flags 1B][wait_ms 1B][dlen BE16][payload...]
```

自写 **`scripts/gen_l1_panel_cmds.py`** 把 `qcom,mdss-dsi-on-command`（60Hz：74 条 / 977B，
120Hz：79 条 / 1027B）与 `off-command` 解析成 `mipi_dsi_dcs_write_seq_multi()` 代码，
再手工整合为带 60/120Hz 双时序分支的完整 DRM 面板驱动：

- 复位时序按厂商 `qcom,mdss-dsi-reset-sequence <0 1 1 10>`（低 1ms → 高 10ms）
- DCS 背光：16-bit 大端 DBV（`qcom,mdss-dsi-bl-inverted-dbv`），max 2047
- DSC：slice 720×50×2，10bpc/8bpp，block prediction；RC 参数复用
  diting/NT37705 级 "nvt" 表（厂商 0x9e 私有配置内嵌 initial_xmit_delay=512 /
  initial_offset=6144，与 diting 完全一致，佐证共享 RC 基础参数）
- 模式：porches 用厂商值（h: 16/32/32，v: 8/24/24）；60Hz preferred；
  `drm_mode_vrefresh()` 判当前时序（新内核已移除 `mode.vrefresh` 字段）

主线 msm DPU/DSI 基础设施对本面板的全部需求（bonded-DSC 拓扑选择、
`dsi_adjust_pclk_for_compression` 的 bonded 分支、命令只发 master 链路）均已原生支持，
无需改 msm 驱动。

## 5. 设备树 sm8475-xiaomi-thor.dts

`thor-port/sm8475-xiaomi-thor.dts`，安装进内核树 `arch/arm64/boot/dts/qcom/`，
Makefile 追加 `sm8475-xiaomi-thor.dtb`。

- 基于 `sm8475.dtsi` + 6 颗 PMIC dtsi；`/delete-node/` 覆盖 adsp/rmtfs/xbl 与 diting 相同
- `regulators-0..3`：电压按 thor 厂商值（见 §2 第 5 条），注释逐条标来源
- 面板：`panel@0` compatible `xiaomi,l1-38-0c-0a`，vddio=L12C，vci=GPIO186 固定稳压
  （`panel_vci` regulator-fixed），复位 GPIO106，TE GPIO86 `mdp_vsync`
- 触摸 `&spi4`：`st,ftm5-spi`，`touchscreen-size-x/y = <14400 32000>`
- 扬声器 `&i2c15`：CS35L41@0x42/0x43，tertiary MI2S（gpio121-124）接 `&sound`
  （`qcom,sm8450-sndcard`，model XIAOMI-THOR）
- WCD938x 编解码 + SoundWire rx/tx（与 diting 相同，耳机口不存在）
- WiFi/BT：`wcn6855-pmu`（GPIO 80/81/82/204）+ `pcieport0` QCA6490
  （`pci17cb,1103`，calibration-variant "Xiaomi_thor"）+ `&uart20` BT
- USB：`dr_mode="peripheral"`，high-speed，eUSB2 PHY + PTN3222@i2c5 0x4f
- chosen framebuffer 1440×3200@0xb8000000；reserved-memory 与厂商一致
- 固件路径约定 `qcom/sm8475/xiaomi/thor/*.mbn`（首启从手机 modem_ 分区自提取，
  qcom_mdt 加载器自动解析 `.mdt`+`bNN` 分段）

DTB 构建后校验：`scripts/verify-dtb.sh` 反编译核对 13 项关键节点/属性（当前 13/13 PASS；
splash 改名与 ABL id 在 mkbootimg 阶段注入，故不在 DTB 校验范围）。

## 6. 内核配置

`thor-port/thor.config`：arm64 defconfig 之上的碎片（构建脚本校验每一项必须存活）。
要点：关键驱动 `=y`（见 §3）；`CONFIG_DRM_MIPI_DSI=y`/`BACKLIGHT_CLASS_DEVICE=y`/
`SOUND`+`SND_SOC`+`CS35L41=y` 父级钉住（否则 defconfig 的 `=m` 会把子选项压成 m）；
Ubuntu 用户态特性（AppArmor、squashfs 全压缩、binderfs/PSI for Waydroid、
nftables/iptables legacy 大全家桶）；pstore/ramoops 调试；FTRACE/KPROBE。

已知取舍：`CONFIG_NETFILTER_XT_TARGET_TCPMSS`、`IP{,6}_NF_TARGET_REJECT` 被
移除——APFS 大小写不敏感卷上 `xt_TCPMSS.c` 与 `xt_tcpmss.c` 等撞名文件无法共存
（见 §9 第 8 条）。Waydroid netd 的 TCPMSS 钳制/REJECT 规则缺失，属可接受限制。

## 7. Ubuntu rootfs 的构建

macOS 无 root、无 Docker 的前提下自研管线（`scripts/build-rootfs.sh` +
`scripts/fetch-debs.py`，一个 230 行的 mini-debootstrap）：

1. **基底**：Ubuntu 官方 `ubuntu-base-26.04-base-arm64.tar.gz`（TUNA 镜像，87 包，
   仅含 apt/dpkg/e2fsprogs——**连 systemd 都没有**）
2. **依赖解析**：fetch-debs.py 拉 TUNA ubuntu-ports 的 `Packages.gz` 索引，
   以 `systemd systemd-sysv openssh-server iproute2 kmod udev netbase
   ca-certificates locales sudo nano less` 为种子做 BFS 依赖解析（含 Provides），
   下载 .deb 后 `ar x` + 解包 `data.tar`（macOS bsdtar 透明解 .zst/.xz），
   **把 control 注册进 dpkg status 数据库**（设备上 apt 视其为已装）
3. **overlay**（`thor-port/rootfs-overlay/`）：
   - `thor-usb-gadget`（configfs NCM+ACM，手机侧 172.16.42.1/24）+ systemd 服务
   - `thor-first-boot`：chown 树归 root（镜像在 macOS 构建，inode 属主是构建用户）→
     `resize2fs` 扩满分区 → 生成 machine-id → `ssh-keygen -A` → 启用预置公钥
   - `thor-firmware-setup`：只读挂载 `modem_$slot` FAT 分区，复制全部 `.mdt`+`bNN`
     到 `/lib/firmware/qcom/sm8475/xiaomi/thor/`（主线 qcom_mdt 加载器按
     `.mbn` 名自动回退解析分段文件）——不需要 diting 那套 erofs/dm 提取
   - `/etc/fstab`（sda36）、静态 `resolv.conf`（223.5.5.5 / 119.29.29.29 走 Mac NAT）、
     apt 源指 TUNA、sshd_config（StrictModes no + 仅公钥）、serial-getty@ttyGS0
4. **打包**：`scripts/build-image.sh` 用自编译的 e2fsprogs `mke2fs -t ext4 -d` 一次
   成像（免 root 免挂载），`e2fsck -fn` 校验，`debugfs` 抽查属主/内容

属主策略：镜像内文件 uid=501（macOS 无法 sudo 归零），**设备端首启 chown 回 root**，
且 first-boot.service 先于 ssh（drop-in `After=first-boot.service`），SSHD StrictModes 关闭。

## 8. boot/vendor_boot 镜像与 ABL 细节

`thor-port/thor-mkbootimg`（移植自 diting 的 mkbootimg 包装，去 initramfs 化）：

1. 校验内核是未压缩 arm64 Image（魔数 `ARMd`，偏移 56）
2. `fdtput` 注入 `qcom,msm-id` / `qcom,board-id`（上游弃用属性，ABL 选 DTB 仍依赖）
3. **splash 区改名**：`/reserved-memory/memory@b8000000` → `splash_region` +
   `label=cont_splash_region`——否则 ABL 日志 "Splash region not found" 并**直接关屏**，
   simple-framebuffer 全黑
4. `mkbootimg.py`（AOSP，jbeich 镜像下载 + gki 导入免死补丁）组 header v4 镜像，
   dtb_offset 0x1f00000，尺寸守卫 boot 192M / vendor_boot 96M

`scripts/flash-thor.sh`：`flash boot_b vendor_boot_b` + `erase dtbo_b`（厂商 overlay
不能叠在 mainline DTB 上）+ `set_active b` + `flash userdata rootfs.img`。

## 9. macOS 交叉编译：踩过的 9 个坑与全部解法

宿主：Intel macOS 15.8（x86_64），无 Docker。工具链：Android NDK r30 clang 21
（`--target=aarch64-linux-gnu`），HOSTCC 固定 Apple clang（NDK clang 无 SDK 头）。

| # | 坑 | 解法 |
| --- | --- | --- |
| 1 | 系统 make 3.81，内核要求 ≥4.0 | `brew install make`，PATH 用 gnubin |
| 2 | NDK clang 编 HOST 工具缺 `sys/types.h` | `HOSTCC=/usr/bin/clang`（目标码仍 NDK clang） |
| 3 | `merge_config.sh` 用 GNU `readlink -m` | 废用之：直接 `cat fragment >> .config` + `olddefconfig`，构建脚本自带逐行存活校验 |
| 4 | defconfig 的 `DRM/SND=m` 把子选项压级（`LOST` 校验报错） | 片段显式钉 `DRM_MIPI_DSI=y`、`SND_SOC_CS35L41=y` 等父级 |
| 5 | 无 `<elf.h>` | `downloads/hostinc/` shim：NDK bionic elf.h 依赖链太深且 `ELF64_ST_TYPE` 递归悬空，最终以 jsdelivr 拉取 **glibc 4483 行 elf.h** + 自写 `features.h` 兜底；`HOSTCFLAGS=-I…/hostinc` |
| 6 | modpost 缺 `byteswap.h` / macOS `uuid_t` 撞内核 typedef | byteswap 用 clang builtin 三行实现；`scripts/mod/file2alias.c` 本地补丁 `#define uuid_t uuid_kernel_t` |
| 7 | gen-kernel-hwcaps.sh 的 BSD sed 不支持 GNU `\+` → `KERNEL_HWCAP_*` 全空 → asm-offsets 编译失败 | `brew install gnu-sed`，`downloads/hostbin/sed` 符号链接注入 PATH（第 4 次定位到的隐藏最深的坑） |
| 8 | APFS 大小写不敏感：`xt_TCPMSS.c`/`xt_tcpmss.c`、`ipt_REJECT.c` 等撞名丢失 | 从配置碎片移除 3 个目标（见 §6 取舍） |
| 9 | 内核源码在 clang 21 下的严格性：q6apm `__free(cleanup)` 声明跨 goto（gcc 容忍 clang 拒绝）、面板新 API（`mode.vrefresh` 已移除）、`gen_init_cpio` 缺 O_LARGEFILE/copy_file_range | q6apm 声明提升到函数顶（NULL 安全）；面板改 `drm_mode_vrefresh()`；gen_init_cpio 加宏守卫 + read/write 回退实现 |

配套工具链：`brew` 的 dtc（fdtput/fdtget 注入）、自编译 e2fsprogs（brew 屡次网络
失败后改从 GitHub tytso/e2fsprogs v1.47.2 源码 `./configure && make`，
装到 `/usr/local/opt/e2fsprogs-local/`）。

构建脚本（幂等，全量重建 ≈ 40-60 分钟，增量秒级）：

- **`scripts/build-kernel-macos.sh`**：defconfig → 碎片合并+校验 → `Image dtbs modules`
  → 产出 `thor-build/arch/arm64/boot/{Image, dts/qcom/sm8475-xiaomi-thor.dtb}`，
  日志 `output/kernel-build.log`
- **`scripts/build-rootfs.sh`** → **`scripts/build-image.sh`**：staging → rootfs.img →
  boot/vendor_boot 镜像

## 10. 目录结构

```
xiaomi_install_ubuntu/
├── README.md                    本文档
├── thor-port/                   ★ 全部自研移植产物（进内核树/打包的源）
│   ├── panel-xiaomi-l1-38-0c-0a.c   面板驱动（DRM panel）
│   ├── xiaomi,l1-38-0c-0a.yaml      DT binding
│   ├── sm8475-xiaomi-thor.dts       板级设备树
│   ├── thor.config                  内核配置碎片
│   ├── thor-mkbootimg               boot 镜像组装（ABL 注入）
│   └── rootfs-overlay/              设备端 overlay（systemd 单元/首启脚本/配置）
├── scripts/                     构建与运维管线
│   ├── build-kernel-macos.sh    内核交叉编译（含全部 shim 注入）
│   ├── build-rootfs.sh          rootfs staging（调 fetch-debs）
│   ├── fetch-debs.py            mini-debootstrap（依赖解析/下载/解包/dpkg 注册）
│   ├── build-image.sh           mke2fs 成像 + mkbootimg
│   ├── gen_l1_panel_cmds.py     厂商命令 blob → C 代码转换器
│   ├── fdt_extract.py           厂商 DTB 原始字段提取
│   ├── regdiff.py               两机 regulator 约束 diff
│   ├── verify-dtb.sh            DTB 构建 13 项校验
│   ├── flash-thor.sh            fastboot 刷机（boot_b/vendor_boot_b/dtbo/userdata）
│   └── thor-usb-net.sh          Mac 侧 USB 网卡 up/down/NAT/ssh
├── output/                      ★ 可刷产物（boot.img / vendor_boot.img / rootfs.img / 构建日志）
├── backup/                      原始 DTS 反编译存档 + 生成的面板命令 C 代码
├── downloads/                   NDK r30、Ubuntu base tar、mkbootimg.py、hostinc shim、hostbin(gnu-sed)、deb 缓存
├── rootfs-staging/              rootfs 树（chown 后为 root 属主）
├── thor-build/                  内核 O= 构建目录
└── src/                         参考项目（克隆）
    ├── diting-ubuntu/           diting 移植（补丁系列/构建系统/文档）
    ├── linux-diting/            内核树 v7.2.10（含 thor 分支 thor/v7.2.10）
    ├── fdt/                     各机型厂商 DTB 反编译（thor.dtb 是硬件参数之源）
    ├── lineage-kernel-sm8450/   LineageOS 厂商内核（面板/触摸参考）
    ├── android-mainline-port/   yzddmr6 的移植方法论手册
    └── linux-mdss-dsi-panel-driver-generator-master/  lmdpdg 面板驱动生成器

---
~/PyPro/xiaomi_install_ubuntu main*
❯ du -sh *
3.6M	backup
3.8G	downloads
488M	output
 36K	README.md
188M	rootfs-staging
 52K	scripts
3.4G	src
9.0G	thor-build
120K	thor-port
 12K	zcode_log.txt

~/PyPro/xiaomi_install_ubuntu main*
❯ du -sh output/*
 61M	output/boot.img
196K	output/kernel-build.log
427M	output/rootfs.img
124K	output/vendor_boot.img

~/PyPro/xiaomi_install_ubuntu main*
❯

```

## 11. 构建与刷机操作手册

### 完整重建（换内核源/配置后）

```bash
cd /Users/xlisp/PyPro/xiaomi_install_ubuntu
./scripts/build-kernel-macos.sh          # Image + DTB（日志 output/kernel-build.log）
./scripts/verify-dtb.sh                  # DTB 13 项校验
./scripts/build-rootfs.sh                # staging（增量：deb 已缓存）
./scripts/build-image.sh                 # rootfs.img + boot.img + vendor_boot.img
```

### 解锁 Bootloader（一次性，人工步骤）

1. 设置 → 我的设备 → 全部参数 → 连点 OS 版本 7 次进开发者模式
2. 更多设置 → 开发者选项 → 打开「设备解锁/OEM 解锁」
3. 小米社区 App → BL 解锁 → 申请权限（等级+答题，每账号每年 1 台）
4. 开发者选项 → 设备解锁状态 → 「绑定账号和设备」→ **等 72 小时**
   （期间勿退出账号/恢复出厂/刷机）
5. `adb reboot bootloader` 后 `fastboot flashing unlock`（手机音量键确认，清空数据）

### 分区大小（256G 版实测）与双槽位安全网

从运行中的 Android 读出的实测值（`dumpsys diskstats`）：

| 分区 | 大小 | 说明 |
| --- | --- | --- |
| **userdata（sda36）** | **224 GiB**（234,872,812 KiB） | 刷 Linux 的目标盘；当前为 f2fs+FBE，整体覆盖 |
| boot_a / boot_b | 192 MiB（0xC000000） | taro 同代验证值；boot.img 61M 放置余量充足 |
| vendor_boot_a / vendor_boot_b | 96 MiB（0x6000000） | vendor_boot.img 仅 124K |
| dtbo_a / dtbo_b | ~4 MiB | 刷机时 `erase`（厂商 overlay 不可叠加主线 DTB） |
| super | ~10 GiB | 动态分区容器（system/vendor/product…），**完全不碰** |
| modem_/bluetooth_/dsp_/persist | 数 GiB | 固件分区，首启只读挂载提取，永不写入 |

刷机到 bootloader 后可看精确字节数（只读）：

```bash
fastboot getvar all 2>&1 | grep "partition-size"
```

**双槽位安全网**：刷机脚本只写 **slot b**（boot_b/vendor_boot_b + userdata），
slot a 的 HyperOS 原封不动。Linux 起不来时一条命令回 Android：

```bash
fastboot set_active a     # 回原厂系统（modem 固件/persist/数据分区表均未动）
```

注意 userdata 被覆盖后原 Android **数据**不可恢复（系统本身可随时用小米线刷包重装）。

### 刷机与首启

```bash
adb reboot bootloader
./scripts/flash-thor.sh                  # 或 --boot-only 仅换内核迭代
# 首次开机 2-3 分钟（固件提取 + resize2fs），指示：
./scripts/thor-usb-net.sh up             # Mac 侧网卡 + pf NAT
./scripts/thor-usb-net.sh ssh            # ssh root@172.16.42.1
# 调试：重启回 Android 读 pstore；或 cat /sys/fs/pstore/console-ramoops-0
```

### 桌面环境（网络通了以后）

```sh
apt install phosh phoc phosh-mobile-settings   # 电话壳
# 或 gnome-shell（平板体验）；GPU/加速后续随固件提取到位
```

### 配置 Swap 交换空间

刷入后的初始 rootfs 默认 **Swap 为 0**：`/etc/fstab` 仅挂载了根分区 `/`（`/dev/sda36`，ext4），未创建 swapfile；内核已原生开启 `CONFIG_SWAP=y`（未编译 `CONFIG_ZRAM` / `CONFIG_ZSWAP`），因此可直接通过 swapfile 扩展虚拟内存。

对于 10 GiB 物理内存 + 221 GiB UFS 的本机，日常与轻度大模型/编译场景配置 **10 GiB Swap** 即可（总可用虚拟内存 20 GiB，既能防 OOM 又减少 UFS 空间占用与写入磨损；**切勿把 `/` 剩余空间全部划给 Swap**，避免根目录满导致无法登录或系统异常）：

```bash
# 在手机端以 root 执行（当前已配置为 10G，按需可自行调整）
fallocate -l 10G /swapfile
chmod 600 /swapfile
mkswap /swapfile
swapon /swapfile

# 开机自动挂载
grep -q '^/swapfile ' /etc/fstab || echo '/swapfile	none	swap	sw	0	0' >> /etc/fstab

# 降低 swappiness，优先使用 10G LPDDR5 内存，减少 UFS 写入与卡顿
echo 'vm.swappiness=10' > /etc/sysctl.d/99-swap.conf
sysctl -p /etc/sysctl.d/99-swap.conf

# 验证
swapon --show && free -h
```

## 12. 当前状态与已知限制

> 完整排坑过程、镜像 SHA-256 与重刷指南请查看 **[BRINGUP-RECORD.md](BRINGUP-RECORD.md)** 与专题技术文档 **[docs/README.md](docs/README.md)**。

| 阶段 | 状态 | 说明 |
| --- | --- | --- |
| 可行性调研 / 硬件逆向 | ✅ 完成 | 从厂商 DTB 与实机 `cmd-db` 提取完整板级参数 |
| Bootloader 解锁 & 刷机点亮 | ✅ 完成 | Slot B 稳定运行 `Linux 7.2.10-thor` + Ubuntu 26.04 LTS（221 GB），已写入 `successful=1` 防回退保护 |
| **Adreno 730 GPU + 原生三星 OLED** | ✅ **已完成** | `freedreno FD730` OpenGL 4.6 + Glamor 硬件加速 + 原生 1440×3200 三星 OLED（`vendor_boot-full-drm.img`，详见 [docs/04-gpu-oled-bringup.md](docs/04-gpu-oled-bringup.md)） |
| **5G 蜂窝移动网络（手机流量）** | ✅ **已完成** | Snapdragon X65 基带 + IPA v5.1 + RmNet QMAPv5 + `rmtfs`/`tqftpserv`/`ModemManager`/`NetworkManager`，开机自动连接 5G NR SA（`n41` 100MHz）IPv4/IPv6 双栈，断 WiFi 延迟 34.9 ms、室内 103.4 Mbps 零丢包，附桌面 `5G 移动数据` 管理工具（详见 [docs/06-5g-cellular-modem-bringup.md](docs/06-5g-cellular-modem-bringup.md)） |
| **USB OTG 双角色（Host / Device）** | ✅ **已完成** | `dr_mode = "otg"` + `pmic-glink` UCSI 自动角色切换，全内建 U 盘（FAT32/exFAT/NTFS3 自动挂载）与 ESP32 串口/USB 网卡驱动，切回电脑自动恢复 `usb0`（详见 [docs/05-usb-otg-host-bringup.md](docs/05-usb-otg-host-bringup.md)） |
| UFS / USB RNDIS+ACM / SSH / ADB | ✅ 已验证 | Windows 免驱 RNDIS（`ssh root@169.254.42.1`）+ 串口 + `adb 169.254.42.1:5555` + RustDesk 1.5.3 |
| 触摸 / 桌面 / 软键盘 / WiFi / 电池充电 | ✅ 已验证 | XFCE4 + STM FTM5 触摸 + `onboard`（顶栏 ⌨ 一键开关）+ QCA6490 `ath11k`（`wlp1s0` + `thor-wifi-ui`）+ ADSP `battmgr` |
| **5G VoNR 语音通话、短信与 AudioReach 音频** | ✅ **已完成** | 自研 `thor-imsd` 打通 5G VoNR + SMS-over-IMS 全业务注册，内建 QDSP6/AudioReach + `Forte_acdb_cal.acdb` 语音图 + CS35L41 双功放校准 + TLMM 52 听筒/外放切换 + WCD938x 双麦 + 桌面 `电话`/`短信` 触屏应用与来电振铃（详见 [docs/07-voice-call-sms-audioreach-bringup.md](docs/07-voice-call-sms-audioreach-bringup.md)） |
| **Sony IMX989 一英寸主摄 + AK7316 自动对焦** | ✅ **已完成** | 自研 `imx989.c`（3-trio MIPI C-PHY @ 2.947 Gsym/s）+ PM8010J/PM8008I + CSIPHY v2.1.3 3.0 GSpS + AK7316 对焦马达 + P24C128F EEPROM + 签名版 `libcamera 0.7.0-1ubuntu2thor1`（Adreno 730 GPU 软 ISP 30 fps + 对比度自动对焦）+ 桌面 `相机` 应用（详见 [docs/08-imx989-camera-bringup.md](docs/08-imx989-camera-bringup.md)） |
| X 轴线性马达（AW8697） | ⏸ 待接入 | 已实机验证 `i2c2` `0x5a` 芯片 ID 为 `0x97`（AW8697），暂未接入键盘震动 |
| 副摄（超广角/潜望/前摄）/ 屏下指纹 / NFC | ⏸ 待接入 | 主摄 IMX989 已全通；其余副摄可复用同套路线逐颗追加；超声波指纹与 NQ NFC 无主线开源栈 |

**快捷重刷（Windows PowerShell，严格锁定 Slot B）**：

```powershell
# 仅重刷内核与 DTB（保留全部 Ubuntu 数据，默认原生 GPU+OLED）
.\scripts\flash-thor.ps1

# 如需临时回退 simpledrm 软渲染
.\scripts\flash-thor.ps1 -Display SimpleDRM

# 彻底重装（连 userdata 初始 rootfs 一起重置，需手动二次确认）
.\scripts\flash-thor.ps1 -Mode Full

# 在 WSL2 重新编译内核与镜像
wsl -d Ubuntu-24.04 -u root bash /mnt/d/xiaomi_install_ubuntu_copy/scripts/build-kernel-wsl.sh
```

> ⚠️ **安全警告**：切勿刷写 `boot_a` / `vendor_boot_a` 或执行 `fastboot set_active a`，启动 Slot A 的 HyperOS 会自动格式化 `userdata` 并清空 Ubuntu！

**当前已知限制**：
- 蜂窝**5G 移动数据流量**已完整可用，但语音通话出声与外放依赖尚未适配的 `thor` 专属 AudioReach 音频拓扑（tplg）
- 相机（IMX989）、线性马达（AW8697）、蓝牙音频、屏下指纹与 NFC 尚未接入
- 历史 `output/boot.img` 与 `output/vendor_boot.img` 为早期首版，**日常刷机请使用 `output/boot-full.img` 与 `output/vendor_boot-full-drm.img`**（`output/vendor_boot-full-simpledrm.img` 仅作应急备用）

## 13. 硬件点亮路线图：刷入后什么能用？

对标同 SoC 姊妹机 diting（12T Pro）的实测成果——那是这条路线的"已完成时"：
电话/短信/5G 注册、语音通话出声、约 330 Mbit/s 移动数据、120Hz 屏幕、GPU（Turnip
Vulkan）、WiFi、双扬声器、SLPI 传感器、双后摄，全部在 diting 上验证过。thor 的
问题只是"什么时候把同一条路走完"，而不是"能不能走"。

### 分阶段预期

| 阶段 | 功能 | 当前进度与依据 |
| --- | --- | --- |
| **P0：基础点亮** | 原生 OLED 亮屏、USB RNDIS+ACM + OTG 双角色、UFS 根文件系统、触摸（FTM5）、按键、RTC、充电状态（pmic-glink） | ✅ **全部已完成** |
| **P1：GPU 与协处理器** | Adreno 730 GPU 硬件加速（freedreno/OpenGL 4.6/Glamor）、MPSS/ADSP/CDSP 启动 | ✅ **全部已完成**（[docs/04-gpu-oled-bringup.md](docs/04-gpu-oled-bringup.md)） |
| **P2：无线与 5G 流量** | WiFi（ath11k + QCA6490）、**5G NR SA 移动数据（IPA v5.1 + QMAPv5 + rmtfs + ModemManager）**、蓝牙（hpnv21）、短信 | ✅ **WiFi 与 5G 移动数据已完成**（[docs/06-5g-cellular-modem-bringup.md](docs/06-5g-cellular-modem-bringup.md)）；蓝牙固件与短信应用待收尾 |
| **P3：音频** | 扬声器/麦克风/听筒、通话出声、AudioReach 拓扑 | ⏸ 待接入（CS35L41+WCD938x 驱动已内建；缺 thor 专属拓扑 tplg 与 ACDB） |
| **P4：进阶外设** | 相机（IMX989）、视频编解码（iris）、传感器（SLPI/libssc）、NFC | ⏸ 待接入（单项均为社区已知工程） |

### 📷 IMX989 主摄：现在不能拍，路径已经明确

**现状（刷入首发）**：不能拍照。这不是 CAMSS 层的问题，而是**主线上没有 IMX989
传感器驱动**——内核相机栈（CAMSS/CCI/CSIPHY）对 SM8450/SM8475 是现成的（diting
的 C-PHY 主摄 + D-PHY 超广角都已出图），缺的是"怎么跟这颗 1 英寸大底说话"。

整条路 diting 已经趟过一遍：它的主摄 S5KHP1（三星 2 亿像素，C-PHY 三组 trio）
就是从零写的驱动——`samsung,s5khp1.c` + 寄存器表以 `.camregs` 固件形式加载 +
C-PHY CAMSS 补丁（含每 trio 速率设置）。thor 要做的是"照抄方法论、换一颗传感器"：

1. **驱动**：仿照 `video-s5khp1` 写 `sony,imx989` 驱动（I2C 探测、供电时序、模式
   表、曝光/gain 语义）。IMX989 的 D-PHY/C-PHY 选择以厂商 camx 配置为准
2. **寄存器表**：从 Android 侧提取（见下），生成 `imx989.camregs` 固件，复用
   diting 的 register-table-as-firmware 机制
3. **用户态**：libcamera + 软 ISP（diting 补丁：udmabuf、dma-buf 系统堆、libcamera
   传感器支持），GNOME Snapshot / libcamera-apps 出图；无硬件 ISP，Leica 调色
   自然也没有——原始画面直出
4. **期望进度**：裸数据预览（低分辨率 raw 流）≈ 数周；可用拍照（完整模式表 +
   ISP 调优）≈ 1-2 个月；副摄（48MP 超广 / 48MP 潜望 / 前摄）逐颗追加，
   每颗都比主摄容易

**关键好消息：数据随时可取**。相机寄存器表与驱动配置藏在 Android 的
`/vendor/lib64/camx*`、`/odm` 与传感器模块数据里——**slot a 的 Android 保留着**，
刷完 Ubuntu 后 `fastboot set_active a` 切回去用 adb 随便提取；或者用 diting 的
只读设备映射（lpmeta + dmsetup + fsck.erofs）直接从 Linux 读 super 里的 vendor。
不存在"刷机后相机永远没戏"的问题。

### 📞 电话 / 短信 / 5G 移动数据（5G 流量已点亮 ✅）

调制解调器子系统（Snapdragon X65 基带 + IPA v5.1 + RmNet QMAPv5 + `rmtfs` + `tqftpserv` + `ModemManager`）的 **5G 移动数据链路现已完整打通**（详见 [docs/06-5g-cellular-modem-bringup.md](docs/06-5g-cellular-modem-bringup.md)）：
- 开机零人工干预自动绑定 `3f40000.ipa` 并由 `rmtfs -r -P -s` 拉起 MPSS 基带；
- 实机已自动激活运营商 MBN 并注册 **5G NR SA（`nr5g-41` 100MHz）**，获得 IPv4/IPv6 双栈地址与 DNS；
- 断 WiFi 纯 5G 默认路由 `ping` 延迟 `34.9 ms`，室内 8 线程实测 `103.4 Mbps`（QMAPv5 硬件聚合，0 丢包/0 重传）；
- 桌面提供 **`5G 移动数据`** 触屏工具（支持开关流量、切换 5G/4G、一键换卡切四大运营商 APN）。

语音通话出声仍依赖 P3 音频拓扑（AudioReach tplg + ACDB），后续补齐音频拓扑后即可打通语音通话。

### 📶 WiFi / 蓝牙

- **WiFi：QCA6490（WCN6855 家族）+ 主线 ath11k，PCIe 通路与 diting 完全一致**。
  通用固件（amss/m3/board-2.bin）来自 `linux-firmware` 包；需从设备提取的是校准
  数据（`bdwlan.bin`，persist 分区或 vendor wlan 目录），配合 DTS 里已写的
  `qcom,calibration-variant = "Xiaomi_thor"` 加载。这是 P2 里最快点亮的一项
- **蓝牙**：wcn6855-bt 走 UART20，固件 `hpnv21` + `hpbtfw21.tlv` 在 bluetooth_
  FAT 分区（sde37）——需给 `thor-firmware-setup` 加一段挂载复制（几行脚本），
  另外蓝牙地址用 diting 的 `*-bt-address` 方案从 persist 读取后写入 DTS

### 🔊 音频 / 扬声器

驱动层（CS35L41 双功放 + WCD938x 编解码 + SoundWire + ADSP AudioReach）与
diting 共享、内核侧零风险。缺的是 **thor 专属 AudioReach 拓扑**（tplg 二进制 +
ACDB 参数查询；diting 有整套工具链：acdb-query + audioreach-topology 宏）。
前置依赖 ADSP 固件加载成功（P1）。拓扑正确后，扬声器、麦克风、通话出声一起到位。

### 🚫 长期难产项（提前说清）

- **屏下指纹**（超声波）：无主线方案，未知时间
- **NFC**：NQ 系列 NFC 需厂商 NCI 栈，未排期
- **Leica 影像调色 / 长焦算法**：不存在于任何主线方案——相机永远是"能拍"而非"原厂画质"
- **USB3 / DP-alt 模式**：需要 pmic-glink UCSI 角色切换，diting 也还是 USB2 peripheral

## 14. 刷入 Ubuntu 后，Mac 还能用 adb 连接吗？

**能。** adb 的设备端是 `adbd` 守护进程，走 USB 的 ADB 协议；它是普通用户态程序，
不依赖 Android 内核——Ubuntu Touch（Halium）正是这样做的（Halium 保留 Android
内核 + adbd）。原生 Linux 设备上同样可行：

```sh
# 手机上（刷入后、有网络时执行一次）
apt install adbd          # universe 源，v34.0.5（Provides: android-tools-adbd）
systemctl enable --now adbd
# 之后每次开机由 systemd 拉起 adbd，Mac 侧 adb devices 即可见
```

工作原理与条件：

- adbd 在设备侧使用 **functionfs（ffs）** gadget 功能，把 USB 接口交给 adbd 自绘——
  我们的内核配置已包含 `CONFIG_USB_CONFIGFS_F_FS=y`（原为 F_FS gadget 预留），无需改内核
- adb 会话即 root@172.16.42.1 之外的另一条独立通道：`adb shell` / `adb push` /
  `adb logcat`（Linux 上没有 Android logcat，但 `journalctl -f` 起同样作用）

与 Ubuntu Touch 的差异（诚实说明）：

| 时机 | Ubuntu Touch | 本项目（原生 Ubuntu） |
| --- | --- | --- |
| 装完系统即可用 adb？ | ✅ adbd 在 Halium initramfs 里，开机即在线 | ⚠️ 需先装 `android-tools-adbd` 包；adb 自 Ubuntu 用户态起来后才可用 |
| 半砖（内核启动失败）时 adb？ | ✅ 常常还能连上（initramfs 阶段） | ❌ 用 **pstore/ramoops** 替代：内核日志落在厂商 ramoops 区（0xa7000000），**暖重启回 slot a 的 Android** 后 `cat /sys/fs/pstore/console-ramoops-0` 直接读 |
| 推荐日常通道 | adb | **USB NCM 网络 + ssh**（172.16.42.1）：完整 TCP/IP，scp/rsync/端口转发/多会话都可用，体验优于 adb |

`scripts/thor-usb-net.sh` 提供的 NCM 网络是本项目的一等公民调试通道；adb 是可选的
便利补充。早期 bring-up（屏幕还没点亮、网络还没起）靠 ramoops 回读，这在 diting
移植里被验证为最高效的迭代方式。

## 15. 与 Ubuntu Touch 的对比：好处和区别

先说一个事实：**Ubuntu Touch 根本没有 12S Ultra 的移植**（UBports 设备列表里没有
thor），所以对本机而言这不是二选一——原生 Ubuntu 是唯一的"真 Linux"路线。但对比
仍有价值，它说明了两种技术路线的本质差异：

| 维度 | Ubuntu Touch（Halium 路线） | 本项目（主线内核路线） |
| --- | --- | --- |
| **内核** | Android 厂商内核（HyperOS 的 6.x）+ libhybris 补丁 | **上游主线稳定版**（7.2.10，与 PC 同源），持续跟进 kernel.org |
| **驱动方式** | 复用 Android 二进制 blob（libhybris 桥接） | 全部上游驱动（freedreno GPU、ath11k WiFi、qcom_mdt 固件加载器），无 Android 残留 |
| **用户态** | Lomiri/Unity8 + 自研 click 包体系，apt 可用但非一等公民 | **真 Ubuntu**：完整 apt/dpkg 生态（5 万+ arm64 包）、systemd、snap/flatpak |
| **能装什么** | UT 商店 + 有限的 native app | 浏览器/IDE/编译器/Docker（内核 namespace/cgroup 齐全）/Waydroid（容器里跑 Android 应用） |
| **内核更新** | 绑定 UBports 设备维护者的移植节奏 | 直接吃上游 stable；SoC 级支持随主线自动受益 |
| **硬件能力上限** | 受限于厂商内核的旧驱动栈 | 跟随主线演进：新 GPU 特性、新文件系统、新安全机制 |
| **调试体验** | adb / UT 工具 | ssh over USB 网络、`journalctl`、pstore、FTRACE/KPROBE（已编入内核）、标准 Linux 工具全家桶 |
| **多系统** | 双系统方案复杂 | **A/B 槽位原生支持**：slot b 跑 Ubuntu、slot a 留 HyperOS，`fastboot set_active` 一键切换 |
| **安全更新** | 依赖 Halium blob 的 EOL 风险 | 主线 LTS + Ubuntu 26.04（2031 年支持期） |
| **成本** | 成熟设备的移植几乎零成本 | 需要自研设备树/面板驱动（本项目已完成的工作） |

**这个路线的真实代价（不回避）**：

1. **前期投入大**——面板点亮、设备树、固件提取都要自己做（本文档记录的全部工作）；
   UT 在有 Halium 移植的设备上是"刷完即用"
2. **相机最难**——IMX989 大底多摄的 CAMSS 主线支持是长期工程（diting 也只做到
   双后摄阶段）；UT 靠 Android blob 反而容易出图
3. **外设逐步点亮**——WiFi/音频/调制解调器按优先级分阶段；好在同 SoC 的 diting
   已把"电话/短信/5G 数据"跑通（IPA v5.1 + rmtfs），移植路径是复刻而非探路

### 磁盘布局：为什么 Ubuntu Touch apt 只有 2G，而我们没有限制

UT 的经典痛点（如在三星 S10 上）：apt 装几个包就满，因为根文件系统只是 Android
data 分区里一个 **2~4GB 的固定大小 loop 镜像**（rootfs.img），真正的大分区只能
手动 mount 到 /home。这是 UT 的架构使然——它要用 system-image OTA 推固定尺寸的
只读镜像，且必须与 Android 数据共存。

本项目没有这个概念层：

| | Ubuntu Touch | 本项目 |
| --- | --- | --- |
| 根文件系统 | data 分区内的 rootfs.img 循环镜像（2~4GB） | **直接格式化整个 userdata 物理分区**（sda36，224 GiB）为 ext4 |
| Android 分区布局 | 保留（寄生共存） | 已被覆盖，不复存在 |
| apt 可用空间 | 镜像内剩余空间（很快满） | 首启 `resize2fs` 自动扩满 **~224G**，apt/docker/一切共享 |
| /home 怪癖 | 需手动挂载 data 分区 | 无，单一目录树 |
| 扩容方式 | 手动扩 loop 镜像 + resize（麻烦） | 自动（first-boot 服务），12G 只是种子大小 |

`df -h /` 在首启后直接看到 ~220G 可用，没有任何"镜像装满"式的风险。

**一句话总结**：Ubuntu Touch 是"在 Android 内核上借一个 Linux 桌面"，本项目是
"给这台手机一颗真正的 Linux 心脏"。前者换皮快、上限低；后者起手慢、上限是
一台真正的口袋 Linux 工作站。

## 16. 致谢与参考

- [royka1/diting-ubuntu](https://github.com/royka1/diting-ubuntu) +
  [royka1/linux-diting](https://github.com/royka1/linux-diting)——本项目的事实标准：
  SoC 级补丁、内核配置、boot 布局、固件策略、USB gadget 脚本的直接来源
- [sm8450-mainline](https://github.com/sm8450-mainline)（fdt 仓库、cupid 主线树）
- [yzddmr6/android-mainline-port](https://github.com/yzddmr6/android-mainline-port)——
  SM8475 移植方法论
- [LineageOS android_kernel_xiaomi_sm8450](https://github.com/LineageOS/android_kernel_xiaomi_sm8450)——
  厂商面板/触摸驱动参考
- [msm8916-mainline/linux-mdss-dsi-panel-driver-generator](https://github.com/msm8916-mainline/linux-mdss-dsi-panel-driver-generator)——
  厂商命令 blob 格式的权威定义
- [AOSP mkbootimg](https://android.googlesource.com/platform/system/tools/mkbootimg/)（jbeich 镜像）
- TUNA 镜像（Ubuntu ports / ubuntu-cdimage）

---
*个人实验性移植，未与 Xiaomi/Canonical/postmarketOS 有任何关联。固件不随镜像分发
（每台设备从自己的 Android 分区提取）。解锁 Bootloader 有变砖风险，操作自负。*
