# 技术原理文档目录（`docs/`）

本目录沉淀了 **Xiaomi 12S Ultra（`thor`，Qualcomm SM8475）原生 Ubuntu 26.04** 移植中最核心的底层系统原理，适合配合实操手册 [../BRINGUP-RECORD.md](../BRINGUP-RECORD.md) 与代码目录 [../scripts/](../scripts/)、[../phone-overlay/](../phone-overlay/) 一起阅读。

| 文档 | 内容摘要 |
| --- | --- |
| **[01-boot-architecture.md](01-boot-architecture.md)** | **系统启动原理全链路**：从通电第 0ms 的 PBL/XBL/AOP → ABL 选槽位与 Continuous Splash 移交 → Linux 7.2.10 内核探测 → `initramfs` 救援与 `switch_root` → Ubuntu `systemd` + `thor-hw-bringup` → XFCE4 桌面与软键盘，附故障阶段定位对照表。 |
| **[02-usb-bootstrap-driver.md](02-usb-bootstrap-driver.md)** | **USB 自举驱动与 Windows 免驱通信**：eUSB2 + NXP PTN3222 + DWC3 硬件依赖链、Linux ConfigFS 复合设备、为什么放弃 CDC NCM 改用 RNDIS+ACM + Microsoft OS 描述符（`MSFT100`）、零管理员权限 APIPA（`169.254.42.1/16`）直连、跨 `switch_root` 不断线与串口/NetworkManager 排坑。 |
| **[03-power-management.md](03-power-management.md)** | **手机电源管理全解**：PMIC（6 颗芯片 37+ 路稳压器）、RPMh 与 AOP 跨核投票仲裁、`cmd-db` 真值表（`pm8350c` 缺 `ldo1` 死锁根因）、Power Domain / Clock / Interconnect 与 `fw_devlink.sync_state`（彻底讲清 `simpledrm` 12.7s/37s 黑屏与卡 Logo 原理）、ADSP + `pmic-glink` 电池充电以及后续低功耗优化路线。 |
| **[04-gpu-oled-bringup.md](04-gpu-oled-bringup.md)** | **Adreno 730 GPU 与三星 1440×3200 OLED 点亮排坑全记录**：如何通过 `/dev/mem` 把 ABL 亮屏现场当标准答案，逐项定位并修复 6 个底层硬件/驱动 Bug（DSI DSC 单分片宽度 `0x2d0`、SM8475 PHY v4.3.2 `VREG_CTRL_0=0x44`、`RGB888` + 精确 `1.36 Gbit/s`、VESA 10bpc/8bpp RC 表、`slice_height=50` 消除百叶窗花屏、`skip_init` 交接与 Slot B A/B 防回退保护）。 |
| **[05-usb-otg-host-bringup.md](05-usb-otg-host-bringup.md)** | **USB OTG 双角色（Host/Device）与 U 盘 / ESP32 外设点亮全记录**：SM8475 eUSB2 + PTN3222 + FSA4480 + ADSP UCSI 硬件拓扑、设备树 `dr_mode = "otg"` 与 `pmic-glink` `connector@0` 绑定、`role-switch-default-mode` 保开机调试、U 盘（UAS/exFAT/NTFS3/中文编码）与 ESP32（CDC-ACM/CP210x/CH341/FTDI/PL2303）全内建驱动、切回电脑自动恢复 `usb0` 及零依赖 U 盘自动挂载。 |
| **[06-5g-cellular-modem-bringup.md](06-5g-cellular-modem-bringup.md)** | **5G 蜂窝基带与手机流量（Snapdragon X65 + IPA v5.1 + QMAPv5）点亮全记录**：内建 `QCOM_IPA`/`RMNET`/`QCOM_RMTFS_MEM` 驱动、提取原厂 `modem_pr` 运营商 MBN 固件、`thor-hw-bringup` 延迟绑定 IPA 与 `rmtfs -r -P -s` 自动拉起 MPSS 基带、`ModemManager` + `NetworkManager` QMAPv5 硬件聚合双栈联网（实测 5G NR SA `n41` 100MHz 室内 103.4 Mbps / 34.9 ms 零丢包）及桌面 `5G 移动数据` 管理工具。 |
| **[07-voice-call-sms-audioreach-bringup.md](07-voice-call-sms-audioreach-bringup.md)** | **5G VoNR / 4G VoLTE 语音通话、中英文短信与 AudioReach 音频全链路点亮记录**：定位并攻克上游 `81voltd` 忽略 `profile_idx_3gpp` 导致中国广电 46015 IMS 注册失败的根因、自研 `thor-imsd` 打通 5G VoNR + SMS-over-IMS 全业务注册、补全内核 QDSP6/AudioReach/Simple-MUX 驱动与 TLMM 52 听筒/外放切换、从本机 `Forte_acdb_cal.acdb` 提取并编译 `XIAOMI-THOR-tplg.bin` 语音图、CS35L41 功放校准 + WCD938x 双麦 + 桌面触屏 `电话`/`短信` 应用与来电振铃通知。 |
