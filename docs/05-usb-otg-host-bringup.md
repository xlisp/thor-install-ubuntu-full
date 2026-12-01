# 05. USB OTG 双角色（Host/Device）与 U 盘 / ESP32 外设点亮全记录

> 本文完整记录 **Xiaomi 12S Ultra（`thor`，SM8475）** 在主线 Linux `7.2.10` + 原生 Ubuntu 26.04 上，如何排查并修复“接入 OTG 转接头、U 盘、ESP32 开发板完全无反应”的问题，打通 **Type-C UCSI 自动角色切换（Host ↔ Device）+ 全内建外设驱动 + U 盘自动挂载 + 切回电脑自动恢复 USB 调试网卡/串口** 的完整链路。

---

## 1. 现象与硬件拓扑分析

### 1.1 故障现象
- 手机接电脑（Mac / Windows）时，USB 调试网卡（`usb0` / `169.254.42.1`）与 ACM 串口（`/dev/ttyGS0`）工作正常；
- 但拔掉电脑、给手机接入 **Type-C OTG 转接头 + U 盘 / ESP32 / 键鼠** 时完全无反应：`dmesg` 无任何 USB 枚举日志、`/dev/sd*` 与 `/dev/ttyUSB*`/`/dev/ttyACM*` 均不出现，且系统内 `/sys/class/usb_role/` 为空、`lsusb` 无任何 Root Hub。

### 1.2 Xiaomi 12S Ultra (`thor`) USB Type-C 硬件架构
通过核对原厂反编译设备树 [handoff/src/fdt/thor.dts](../handoff/src/fdt/thor.dts) 与实机 `i2c-1`（`&i2c5` / `994000.i2c`）寄存器转储，确认 `thor` 的 Type-C 硬件链路如下：

```mermaid
flowchart LR
    TC["Type-C 接口<br/>CC1/CC2 + D+/D- + VBUS"] -->|"CC 检测 & 5V OTG Boost"| ADSP["PM8350B + ADSP 固件<br/>(charger_pd / UCSI)"]
    ADSP -->|"pmic-glink RPMSG"| UCSI["Linux pmic_glink.ucsi.0<br/>/sys/class/typec/port0"]
    UCSI -->|"usb-role-switch<br/>connector@0 <-> usb_1_dwc3_hs"| DWC3["Synopsys DWC3<br/>a600000.usb (dr_mode=otg)"]
    DWC3 -->|"Host: xhci-hcd<br/>Device: UDC Gadget"| EUSB["SM8475 eUSB2 PHY<br/>88e3000.phy (1.2V)"]
    EUSB <-->|"eUSB2 <-> USB2 3.3V"| PTN["NXP PTN3222 @ i2c5 0x4f<br/>(eUSB2 中继器)"]
    PTN <-->|"USB 2.0 D+/D-"| FSA["FSA4480 @ i2c5 0x42<br/>(模拟音频/USB 切换开关)"]
    FSA <--> TC
```

实机验证的关键硬件事实：
1. **原生 USB 2.0 High-Speed 硬件规格**：原厂 `thor.dts` 中 `usb_qmp_dp_phy: ssphy@88e8000` 为 `status = "disabled"`，`dwc3@a600000` 声明 `maximum-speed = "high-speed"` + `dr_mode = "otg"` + `usb-role-switch`。小米 12S Ultra 的 Type-C 物理上仅走 eUSB2（480 Mbps），无需开启 USB3 QMP PHY。
2. **ADSP 固件原生托管 CC 识别与 5V OTG VBUS 升压**：开机运行 `thor-hw-bringup` 拉起 ADSP 后，`/sys/class/typec/port0/` 已正常出现，`data_role`、`power_role` 均可被 `pmic_glink.ucsi.0` 正确上报。
3. **实机 `i2c-1`（`&i2c5`）芯片寄存器确认**：
   - **`0x42`（FSA4480）**：`0x00 = 0x09`（芯片 ID），`0x04 = 0x98`（`ENABLE_DEVICE | ENABLE_USB`），`0x05 = 0x18`（`SEL_USB`），说明上电默认即处于 USB D+/D- 直通模式，不会阻断数据信号；
   - **`0x4f`（NXP PTN3222）**：`0x07 = 0x22`、`0x08 = 0x63`、`0x09 = 0x02`、`0x0f = 0x09`，确认为真品 NXP PTN3222，支持 eUSB2 Host/Device 模式自动识别（与骁龙 X Elite 笔记本主线用法一致）。

---

## 2. 三层根因定位

在实机检查设备树、`/proc/config.gz` 与用户态配置后，定位出导致 OTG 不可用的 **3 个叠加根因**：

| 层级 | 根因 | 实机证据 |
| --- | --- | --- |
| **1. 设备树（核心根因）** | `&usb_1` 写死了 `dr_mode = "peripheral"`，且 `pmic-glink` 下缺少 `connector@0` 端口图（OF graph） | `/sys/class/usb_role/` 为空；`dwc3_drd_init()` 根本不会执行；`pmic_glink.ucsi.0` 检测到外设插入也找不到 `usb_role_switch` 对象去通知 DWC3 切入 Host 模式 |
| **2. 内核驱动（外设与文件系统缺失）** | 本移植不部署 `/lib/modules`，而原内核大量 USB 外设与文件系统驱动为 `=m` 或未启用 | `/lib/modules` 不存在；`/proc/config.gz` 中 `USB_ACM=m`、`USB_SERIAL=m`、`CP210X=m`、`FTDI_SIO=m`，且 `CH341`、`PL2303`、`USB_UAS`、`EXFAT_FS`、`NTFS3_FS`、`NLS_UTF8`、`NLS_CODEPAGE_936` 全部未配置 |
| **3. 用户态体验与恢复** | 切回 Device 后 `usb0` 需重新配 IP；系统未装 `udisks2` 不会自动挂 U 盘；`ubuntu` 用户无串口组权限 | `dwc3` 从 `host` 切回 `device` 会重建 `a600000.usb` UDC 与 `usb0` 接口（初始 `DOWN` 无 IP）；`id ubuntu` 不在 `dialout`/`plugdev` 组，非 root 无法打开 `/dev/ttyUSB*`/`/dev/ttyACM*` |

---

## 3. 完整修复方案

### 3.1 设备树修改（[output/sm8475-xiaomi-thor.dts](../output/sm8475-xiaomi-thor.dts)）

将 `&usb_1` 从固定 `peripheral` 改为 `otg` 双角色模式，并将 `pmic-glink` 的 `connector@0` 与 `sm8450.dtsi` 预定义的 `&usb_1_dwc3_hs` 端点双向绑定：

```dts
&usb_1 {
	/* eUSB2 only (no USB3 QMP PHY on thor); dual-role via pmic-glink UCSI */
	dr_mode = "otg";
	maximum-speed = "high-speed";
	role-switch-default-mode = "peripheral";
	qcom,select-utmi-as-pipe-clk;

	phys = <&usb_1_hsphy>;
	phy-names = "usb2-phy";

	status = "okay";
};

&usb_1_dwc3_hs {
	remote-endpoint = <&pmic_glink_hs_in>;
};
```

```dts
	pmic-glink {
		compatible = "qcom,sm8450-pmic-glink", "qcom,pmic-glink";
		#address-cells = <1>;
		#size-cells = <0>;

		connector@0 {
			compatible = "usb-c-connector";
			reg = <0>;
			power-role = "dual";
			data-role = "dual";

			ports {
				#address-cells = <1>;
				#size-cells = <0>;

				port@0 {
					reg = <0>;

					pmic_glink_hs_in: endpoint {
						remote-endpoint = <&usb_1_dwc3_hs>;
					};
				};
			};
		};
	};
```

**两个关键设计细节**：
1. **为什么必须加 `role-switch-default-mode = "peripheral"`**：
   内核启动早期（`initramfs` 阶段）`/lib/firmware` 尚未挂载，ADSP 还没启动，`pmic_glink.ucsi` 此时还未注册。设置默认模式为 `peripheral` 后，DWC3 在开机瞬间即处于外设模式，确保 **`initramfs` 阶段救援串口与 USB 调试网卡 100% 保持原样可用**；待进入 Ubuntu 由 `thor-hw-bringup` 启动 ADSP 后，UCSI 接管动态角色切换（插 OTG/U 盘/ESP32 自动切 `host`，插电脑或空闲回 `device`）。
2. **`fw_devlink.sync_state=strict` 兼容性**：
   `connector@0` 与 `usb@a600000` 互指 `remote-endpoint` 构成对称环路，`fw_devlink` 在启动早期自动识别并破环（`Fixed dependency cycle(s)`），不会阻塞 `a600000.usb` 或 `pmic-glink` 任一方的探测，也不会影响 `sync_state`。

---

### 3.2 内核全内建驱动补齐（[output/thor-full.config](../output/thor-full.config)）

由于系统不部署 `/lib/modules`，全部外设与文件系统驱动均设为 `=y` 内建进内核镜像：

| 类别 | 新增内建配置（`=y`） | 覆盖设备 / 场景 |
| --- | --- | --- |
| **U 盘 / 移动硬盘与文件系统** | `CONFIG_USB_UAS`、`CONFIG_EXFAT_FS`、`CONFIG_NTFS3_FS`、`CONFIG_NTFS3_LZX_XPRESS`、`CONFIG_NLS_UTF8`、`CONFIG_NLS_CODEPAGE_936`、`CONFIG_NLS_ASCII`（原有 `USB_STORAGE`、`BLK_DEV_SD`、`VFAT_FS` 已 `=y`） | FAT32 / exFAT / NTFS / ext4 格式的 U 盘与移动硬盘，支持 UTF-8 与 GBK 中文文件名 |
| **ESP32 / USB 转串口** | `CONFIG_USB_ACM`、`CONFIG_USB_SERIAL`、`CONFIG_USB_SERIAL_GENERIC`、`CONFIG_USB_SERIAL_CP210X`、`CONFIG_USB_SERIAL_CH341`、`CONFIG_USB_SERIAL_FTDI_SIO`、`CONFIG_USB_SERIAL_PL2303`、`CONFIG_USB_SERIAL_WWAN`、`CONFIG_USB_SERIAL_OPTION` | **ESP32-S2/S3/C3/C6 原生 USB-CDC/JTAG**（`/dev/ttyACM*`）、CP2102/CP2104、CH340/CH341/CH9102、FT232、PL2303（`/dev/ttyUSB*`） |
| **USB 网卡 / 扩展坞** | `CONFIG_USB_USBNET`、`CONFIG_USB_NET_CDCETHER`、`CONFIG_USB_NET_CDC_NCM`、`CONFIG_USB_NET_RNDIS_HOST`、`CONFIG_USB_RTL8152`、`CONFIG_USB_NET_AX8817X`、`CONFIG_USB_NET_AX88179_178A` | Realtek RTL8152/8153、ASIX AX88179、Type-C 扩展坞千兆网口、手机 USB 共享网络 |
| **HID / 音频 / 摄像头** | `CONFIG_USB_HIDDEV`、`CONFIG_HID_MULTITOUCH`、`CONFIG_SND_HWDEP`、`CONFIG_SND_RAWMIDI`、`CONFIG_SND_USB_AUDIO`、`CONFIG_MEDIA_SUPPORT`、`CONFIG_VIDEO_DEV`、`CONFIG_USB_VIDEO_CLASS` | USB 键鼠、触控板、USB-C DAC 耳机/声卡、UVC 免驱摄像头 |

---

### 3.3 用户态自动恢复、U 盘自动挂载与串口权限

1. **OTG Host → Device 切回电脑自动恢复 `usb0` 网卡**：
   - 更新 [phone-overlay/usr/local/sbin/thor-usb-gadget](../phone-overlay/usr/local/sbin/thor-usb-gadget)：新增 `configure` 子命令，并在 `start` 检测到 `$G` 目录已存在但 `$G/UDC` 为空时自动重新写入 UDC；
   - 新增 udev 规则 [phone-overlay/etc/udev/rules.d/99-thor-usb0.rules](../phone-overlay/etc/udev/rules.d/99-thor-usb0.rules)：
     ```udev
     ACTION=="add", SUBSYSTEM=="udc", KERNEL=="a600000.usb", RUN+="/usr/local/sbin/thor-usb-gadget start"
     ACTION=="add", SUBSYSTEM=="net", KERNEL=="usb0", RUN+="/usr/local/sbin/thor-usb-gadget configure"
     ```
   - 原理：DWC3 从 Host 切回 Device 时，内核 `gadget_match_driver()` 自动重新绑定 ConfigFS gadget 并创建新的 `usb0` 网卡，udev 立刻触发 `configure` 将 `usb0` 拉起并重新绑定 `172.16.42.1/24` 与 `169.254.42.1/16`。

2. **零依赖 U 盘自动挂载 / 拔出自动卸载**：
   - 新增脚本 [phone-overlay/usr/local/sbin/thor-usb-mount](../phone-overlay/usr/local/sbin/thor-usb-mount)、systemd 模板单元 [phone-overlay/etc/systemd/system/thor-usb-mount@.service](../phone-overlay/etc/systemd/system/thor-usb-mount@.service) 与 udev 规则 [phone-overlay/etc/udev/rules.d/99-thor-usb-automount.rules](../phone-overlay/etc/udev/rules.d/99-thor-usb-automount.rules)；
   - 仅匹配 `ENV{ID_BUS}=="usb"` 且二次校验 `/sys/class/block/<dev>` 路径包含 `/usb`，**绝不触碰内部 UFS 存储**；
   - 通过 systemd 全局挂载命名空间自动将 `vfat` / `exfat` / `ntfs3` / `ext4` 挂载到 `/media/ubuntu/<卷标>`（`uid=1000,gid=1000,utf8`），桌面文件管理器（Thunar）与终端立即可读写；借助 `BindsTo=dev-%i.device`，拔出 U 盘时自动 `umount -l` 并清理空目录；
   - 同时预置了 [phone-overlay/etc/polkit-1/rules.d/51-thor-udisks2.rules](../phone-overlay/etc/polkit-1/rules.d/51-thor-udisks2.rules) 以备后续安装 `udisks2` 时免密挂载。

3. **ESP32 非 root 串口访问权限**：
   - 在真机执行 `usermod -aG dialout,plugdev ubuntu`，并同步更新 [scripts/provision-phone.sh](../scripts/provision-phone.sh)，使 `ubuntu` 桌面用户可直接运行 `esptool`、`minicom`、`screen`、`picocom` 或 VS Code / PlatformIO 访问 `/dev/ttyACM*` 与 `/dev/ttyUSB*`。

---

## 4. 编译、刷写与真机验证

### 4.1 编译与镜像校验
在 macOS 上使用 Android NDK r30 Clang 21 基于完整补丁集（包含 GPU/OLED 修复的 `dsi_host.c`、`dsi_phy_7nm.c`、`panel-xiaomi-l1-38-0c-0a.c`）重建内核与 DTB，旧版 `#9` 镜像保留备份：

| 镜像文件 | 大小 | SHA-256 | 说明 |
| --- | --- | --- | --- |
| `output/boot-full.img` | 73,150,464 B | `a2d27dc1284b4d357d82b79d30bb8362a5ffedee19217a3848fd74a6e249af43` | 新版 OTG + 全外设内建内核 |
| `output/vendor_boot-full-drm.img` | 1,200,128 B | `ca547cb90b2e6bcf5f7b3228eb5cea4fdb0868954b2e9a6839637d5b61ab62df` | 新版 DTB（OTG + UCSI + 原生 GPU/OLED） |
| `output/vendor_boot-full-simpledrm.img` | 1,200,128 B | `6b441d4d2cf18c135b9b1febabd948370c1de920427957fc72951df42781bdbd` | 备用 simpledrm 镜像（同含 OTG DTB） |
| `output/boot-full-v9-backup.img` | 72,065,024 B | `d4b4c2ab93b2f062e156f5e879b5053ea5958760529a5f1f3565f2bc3db3226a` | 原 `#9` 内核备份（随时可回退） |
| `output/vendor_boot-full-drm-v9-backup.img` | 1,200,128 B | `23183e0ca1ad2bf4f9e3cc69c9881ea656599a783a869b714ec6b29d05aceb1e` | 原 `#9` vendor_boot 备份 |

通过 Fastboot 严格锁定 Slot B 刷入（`fastboot flash boot_b` + `fastboot flash vendor_boot_b` + `fastboot set_active b` + `fastboot reboot`）。

### 4.2 真机验证结果
1. **内核与硬件回归检查**：
   - `uname -a`：`Linux thor 7.2.10-thor #1 SMP PREEMPT Tue Dec  1 22:00:05 CST 2026 aarch64 GNU/Linux`；
   - Adreno 730 GPU（`/dev/dri/card1`、`renderD128`）、原生 OLED 亮屏、WiFi（`wlp1s0`）、USB 调试串口（`/dev/cu.usbmodemthor013`）与 USB 网卡（`169.254.42.1`）全部正常。
2. **Type-C UCSI 与 DWC3 角色开关链路确认**：
   ```text
   /sys/class/usb_role/a600000.usb-role-switch/role = device
   /sys/class/typec/port0/supplier:platform:a600000.usb -> .../virtual/devlink/platform:a600000.usb--typec:port0
   ```
3. **内置驱动与文件系统确认**：
   - `/proc/filesystems`：`ext4`、`vfat`、`exfat`、`ntfs3`；
   - `/sys/bus/usb/drivers/` 与 `/sys/bus/usb-serial/drivers/`：`usb-storage`、`uas`、`cdc_acm`、`cp210x`、`ch341`、`ftdi_sio`、`pl2303`、`usbhid`、`r8152`、`ax88179_178a`、`cdc_ether`、`cdc_ncm`、`rndis_host`、`snd-usb-audio`、`uvcvideo` 全部注册就位。
4. **实机 `device → host → device` 动态切换验证（通过 WiFi SSH 执行）**：
   - 切入 `host` 后，`xhci-hcd.0.auto` 零报错拉起 USB Root Hub：
     ```text
     Bus 001 Device 001: ID 1d6b:0002 Linux Foundation 2.0 root hub
     Bus 002 Device 001: ID 1d6b:0003 Linux Foundation 3.0 root hub
     ```
   - 切回 `device` 后，3 秒内自动恢复 `a600000.usb` UDC、`usb0`（`UP,LOWER_UP`，`172.16.42.1/24` + `169.254.42.1/16`）以及 Mac 侧 `/dev/cu.usbmodemthor013`。

---

## 5. 日常使用与排障速查

| 场景 / 命令 | 说明 |
| --- | --- |
| 插 U 盘 | 自动挂载到 `/media/ubuntu/<卷标>`；查看日志：`journalctl -t thor-usb-mount -n 20` |
| 插 ESP32 | 原生 USB（S2/S3/C3/C6）为 `/dev/ttyACM0`，CP2102/CH340/FT232 为 `/dev/ttyUSB0`，`ubuntu` 用户可直接读写 |
| 查看当前 USB 角色 | `cat /sys/class/usb_role/a600000.usb-role-switch/role` 与 `cat /sys/class/typec/port0/data_role` |
| 手动强制切换角色（调试用） | `echo host > /sys/class/usb_role/a600000.usb-role-switch/role` 或 `echo device > ...` |
| 查看外设枚举日志 | `lsusb`、`lsblk`、`dmesg \| grep -iE "usb\|xhci\|ttyACM\|ttyUSB\|sd[a-z]" \| tail -n 30` |
| 紧急回退至 `#9` | Fastboot 下刷回 `output/boot-full-v9-backup.img` 到 `boot_b` 及 `output/vendor_boot-full-drm-v9-backup.img` 到 `vendor_boot_b` |
