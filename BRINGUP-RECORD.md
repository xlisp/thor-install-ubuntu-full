# Xiaomi 12S Ultra（thor）原生 Ubuntu 26.04 点亮实录与重刷手册

> 本文档完整记录了 Xiaomi 12S Ultra（代号 `thor`，SM8475）从最初 `pm8350c` 阻塞无法挂载磁盘，一路排坑点亮 **主线 Linux 7.2.10 + 原生 Ubuntu 26.04 LTS 图形桌面（触屏 / WiFi / 电池 / SSH / ADB / 触控软键盘）** 的全过程、根因分析、全部配置文件/脚本位置，以及**如何安全重刷与重建内核**。

---

## ⚠️ 最高安全守则（必读）

> **绝对不要刷写 `boot_a` / `vendor_boot_a`，也绝对不要执行 `fastboot set_active a`！**
>
> - 本机采用 **A/B 双槽位**：**Slot B** 运行原生 Ubuntu 26.04，**Slot A** 保留原厂 HyperOS。
> - 一旦切换到 Slot A 并启动 Android，HyperOS 检测到 `userdata`（`/dev/sda36`）不是加密 f2fs，会**自动格式化整个 `userdata` 分区，彻底清空 Ubuntu 系统与所有数据**。
> - 所有刷机命令与脚本（`scripts/flash-thor.ps1`）都必须严格锁定在 **Slot B**。

---

## 1. 当前系统状态（已实机验证）

| 模块 | 状态 | 实测详情 |
| --- | --- | --- |
| 内核 | ✅ 可用 | `Linux thor 7.2.10-thor #9 SMP PREEMPT aarch64`（WSL2 全内建 `=y` + 原生 GPU/OLED 修复） |
| 系统与磁盘 | ✅ 可用 | 原生 Ubuntu 26.04 LTS `resolute` arm64，独占 `/dev/sda36`（UFS `userdata`，可用约 221 GB） |
| 屏幕与 GPU 加速 | ✅ 可用 | **原生 Adreno 730（`freedreno FD730` OpenGL 4.6 + GMU v4.0.7）+ Xorg `modesetting`/Glamor + 三星 1440×3200 OLED（60Hz，DSC 720×50，1.36 Gbit/s）** |
| 远程桌面 | ✅ 可用 | **RustDesk 1.5.3（arm64）**，`rustdesk.service` 常驻 + 开机默认自启 GUI + 桌面快捷方式 |
| 触摸屏 | ✅ 可用 | `STM FTM5 Touchscreen`（`&spi4` `990000.spi` + `ldo9` 3.3V，`/dev/input/event2`） |
| 屏幕软键盘 | ✅ 可用 | `onboard` 竖屏停靠底部 + 顶栏右侧永久 **⌨ 键盘按钮**一键显隐 + 桌面与 WiFi 界面联动 |
| WiFi | ✅ 可用 | Qualcomm QCA6490（`1c00000.pcie` + `ath11k_pci`，`wlp1s0`），支持顶栏与 `thor-wifi-ui` 触控配网 |
| 电池与充电 | ✅ 可用 | `adsp` remoteproc + `pmic-glink` + `qcom-battmgr-bat`（实时电量与充放电状态正常） |
| USB 调试通道 | ✅ 可用 | Windows 免驱复合设备：**RNDIS 网卡**（`169.254.42.1` / `172.16.42.1`）+ **ACM 串口**（`COM7`） |
| 远程连接 | ✅ 可用 | `ssh root@169.254.42.1`（免密公钥 / 密码 `thor`）+ `adb connect 169.254.42.1:5555` + RustDesk |
| 槽位安全保护 | ✅ 已加固 | `boot_b` 主/备 GPT 属性已设为 `0x007f`（`successful=1, tries=7`），`misc` BCB 已清空，防误回退 Slot A |
| X 轴线性马达震动 | ⏸ 延后 | 已验证 `i2c2` `0x5a` 芯片为 Awinic `AW8697`（`reg 0x00 = 0x97`），暂未接入键盘（见 §6.2） |

---

## 2. 关键镜像清单与校验值

所有可直接刷入的成品镜像均保存在 `output/` 目录（原 macOS 产出的 `boot.img` / `vendor_boot.img` 保留不动，新镜像统一带后缀）：

| 文件 | 大小 | SHA-256 | 用途 |
| --- | --- | --- | --- |
| `output/boot-full.img` | 72,065,024 B | `d4b4c2ab93b2f062e156f5e879b5053ea5958760529a5f1f3565f2bc3db3226a` | **当前在用** `boot_b`（Linux 7.2.10-thor `#9` 原生 GPU+OLED 正式版） |
| `output/vendor_boot-full-drm.img` | 1,200,128 B | `23183e0ca1ad2bf4f9e3cc69c9881ea656599a783a869b714ec6b29d05aceb1e` | **当前在用** `vendor_boot_b`（开启原生 Adreno 730 GPU + OLED，默认亮屏） |
| `output/vendor_boot-full-simpledrm.img` | 1,200,128 B | `c727995b4a27ca22fdb6e3651332c0ba97d0d3f5c5be12bcba5c5f7911f3e0e2` | 备用 `vendor_boot_b`（禁用 `mdss`+`dispcc` 回退 `simpledrm` 软渲染） |
| `output/boot-full-v4-backup.img` | 72,065,024 B | `160cbece51a1bcba83887bfadd7054592d1ad03ebaf5c5060208573e8b58213f` | 备份旧版 `#4` 内核 |
| `output/initramfs-rndis.cpio.gz` | 1,065,494 B | `ca65336927b7ce3515f7f6025f9cb225cd4008daf8cee2eb1f48699ab611579f` | Windows 免驱 RNDIS+ACM + `-hupcl` 救援串口 initramfs |
| `output/rootfs-sparse.img` | 553,648,564 B | `fddabbe3afaa66476f8c714d5b02b2a04c926e4441a2afe17ba805ef295e667d` | Ubuntu 26.04 初始稀疏根文件系统（仅彻底重装时刷入 `userdata`） |
| `output/sm8475-xiaomi-thor.dts` | 27 KB | — | 修正后的 `thor` 设备树源码 |
| `output/thor-full.config` | 7.5 KB | — | WSL2 全内建内核配置片段 |
| `output/thor-cmd-db.txt` | 2.9 KB | — | 实机导出的 `/sys/kernel/debug/cmd-db` 电压轨真值表 |

当前稳定版的内核启动参数（写入 `vendor_boot-full-simpledrm.img`）：

```text
console=tty0 earlycon clk_ignore_unused pd_ignore_unused regulator_ignore_unused consoleblank=0 log_buf_len=4M root=PARTLABEL=userdata rw rootwait thor.autoreturn=60 fw_devlink.sync_state=strict
```

---

## 3. 怎么重新刷机（完整操作指南）

### 3.1 进入 Fastboot 模式

- **手机还能 SSH / 开机时**：在手机或电脑执行 `ssh root@169.254.42.1 reboot bootloader`，或 `adb -s 169.254.42.1:5555 reboot bootloader`。
- **手机黑屏 / 卡死时**：长按 **音量下 + 电源键** 约 10 秒，直到出现橙色 `FASTBOOT` 字样，插入 USB 线并在 Windows 终端验证 `fastboot devices` 能看到设备。

### 3.2 场景 A：仅重刷内核与 DTB（推荐，保留全部 Ubuntu 数据）

在 Windows PowerShell 中直接运行本仓库提供的安全刷机脚本（已内置 Slot B 锁定、机型校验与 SHA-256 输出）：

```powershell
cd D:\xiaomi_install_ubuntu_copy

# 预览将执行的 fastboot 命令（不真刷）
.\scripts\flash-thor.ps1 -DryRun

# 正式刷入（仅写 boot_b + vendor_boot_b + erase dtbo_b，保留 Ubuntu 用户数据）
.\scripts\flash-thor.ps1
```

等价的手工 `fastboot` 命令：

```powershell
fastboot flash boot_b        .\output\boot-full.img
fastboot flash vendor_boot_b .\output\vendor_boot-full-simpledrm.img
fastboot erase dtbo_b
fastboot set_active b
fastboot reboot
```

### 3.3 场景 B：从零完整重装（重置 `userdata` + 恢复桌面与全部工具）

> ⚠️ 此操作会覆盖 `userdata` 分区并清空原有 Ubuntu 数据！脚本会要求手动输入 `FLASH-THOR-FULL` 二次确认。

1. **刷入内核 + DTB + 初始 Ubuntu rootfs**：
   ```powershell
   .\scripts\flash-thor.ps1 -Mode Full
   ```
2. **等待首次开机约 30~60 秒**（自动 `resize2fs` 扩容 221 GB 并建立 USB RNDIS 网络），验证 SSH 连通：
   ```powershell
   ssh root@169.254.42.1 "df -h /"
   ```
3. **部署桌面、软键盘、WiFi UI、ADB 与常用开发工具**：
   先给手机连上 WiFi（或借电脑代理），再一键运行仓库内的 `scripts/provision-phone.sh`：
   ```powershell
   scp -r .\phone-overlay .\scripts\provision-phone.sh root@169.254.42.1:/tmp/
   ssh root@169.254.42.1 "bash /tmp/provision-phone.sh"
   ```
   脚本会自动完成：创建 `ubuntu` 用户、安装 XFCE4 / `onboard` / `adbd` / `git` / `vim` / `python3` / `ping` / `ifconfig` 等软件包、覆盖部署全部 `phone-overlay/` 配置与脚本、创建 `*.mdt -> *.mbn` 固件软链并拉起桌面与硬件服务。

### 3.4 场景 C：在 Ubuntu 运行中免 Fastboot 在线更新 `vendor_boot_b` / `boot_b`

只要 SSH 在线，不需要进 Fastboot 也能在几秒内更新 Slot B 引导镜像（写入后务必核对 SHA-256 再重启）：

```powershell
# 1. 上传镜像到手机 /tmp
scp .\output\vendor_boot-full-simpledrm.img root@169.254.42.1:/tmp/vb.img

# 2. 写入 vendor_boot_b（对应 /dev/sde54）并做 SHA-256 回读校验
ssh root@169.254.42.1 "dd if=/tmp/vb.img of=/dev/disk/by-partlabel/vendor_boot_b bs=4096 conv=fsync && sync && head -c 1200128 /dev/disk/by-partlabel/vendor_boot_b | sha256sum"

# 3. 校验无误后重启
ssh root@169.254.42.1 "reboot"
```

更新 `boot_b` 同理，目标路径为 `/dev/disk/by-partlabel/boot_b`。

### 3.5 场景 D：在 WSL2（Ubuntu 24.04）重新编译内核与镜像

如果修改了 `output/sm8475-xiaomi-thor.dts`、`output/thor-full.config` 或面板驱动，可以直接在 WSL2 中一键重建 `boot-full.img` 与两套 `vendor_boot` 镜像：

```powershell
wsl -d Ubuntu-24.04 -u root bash /mnt/d/xiaomi_install_ubuntu_copy/scripts/build-kernel-wsl.sh
```

脚本位置：[scripts/build-kernel-wsl.sh](file:///d:/xiaomi_install_ubuntu_copy/scripts/build-kernel-wsl.sh)。

---

## 4. 排坑与硬件点亮技术实录

### 4.1 根因 #1：`pm8350c-rpmh-regulators` 探测失败 `-ENODEV`（阻塞 UFS / USB / PCIe）

- **现象**：最早刷入 macOS 编译的初始镜像后，内核一直卡在 initramfs，UFS 磁盘、USB 控制器和 PCIe 全部 `-517`（`-EPROBE_DEFER`），缺少 `ldo10`。
- **定位**：通过 `initramfs` 串口救援 Shell 导出实机 `/sys/kernel/debug/cmd-db`（存档见 [output/thor-cmd-db.txt](file:///d:/xiaomi_install_ubuntu_copy/output/thor-cmd-db.txt)），逐条核对 PM8350C 全部电压轨：
  - `ldoc1`（`ldo1`）是 `thor` 的 `cmd-db` 中**唯一不存在**的 PM8350C 轨！高通 `qcom-rpmh-regulator` 驱动在遍历子节点时只要遇到一个不存在的轨，就会直接返回 `-ENODEV` 导致整个 `pm8350c`（包含 UFS 必需的 `ldo10` 和触摸必需的 `ldo9`）全部注册失败。
  - `ldoc9`（`ldo9`）在 `cmd-db` 偏移 `0x41400` 处**真实存在**。
- **修复**：在 [output/sm8475-xiaomi-thor.dts](file:///d:/xiaomi_install_ubuntu_copy/output/sm8475-xiaomi-thor.dts) 中删除 `pm8350c` 的 `ldo1` 节点，恢复 `ldo9`（`3296000..3304000` uV）并挂回 `touchscreen@0` 的 `avdd-supply`，同时移除配置错误的 `regulator-backlight-en` / `lcd_backlight_en`。修复后全部 37 路 RPMH 稳压器通过 `handoff/scripts/verify-regulators.py`，UFS、USB、PCIe 瞬间全部就位。

### 4.2 根因 #2：USB 串口与 Windows 驱动通信

- **串口无 Shell**：Ubuntu rootfs 的 `/etc/systemd/system/serial-getty@ttyGS0.service.d/autologin.conf` 里误写了 `%t` 导致 `agetty` 无法绑定设备，改为 `%I` 后恢复；initramfs 的 `/dev/ttyGS0` 救援 Shell 在 Windows 枚举串口时会收到 SIGHUP 退出，改为 `stty -hupcl` + 循环拉起解决。
- **Windows 识别不到 USB 网卡**：原 `CDC NCM` 复合 gadget 在 Windows 下报驱动错误。改为 **RNDIS + ACM** 复合设备（`idVendor=0x1d6b`、`idProduct=0x0105`、IAD 类 `0xEF/0x02/0x01` + Microsoft OS 描述符 `MSFT100` / `RNDIS` / `5162001`），手机端同时配置 `172.16.42.1/24` 与 APIPA `169.254.42.1/16`，Windows **免装驱动、无需管理员改 IP** 即插即通。
- **SSH 断连保护**：添加 `phone-overlay/etc/NetworkManager/conf.d/99-unmanaged-usb0.conf`，禁止 NetworkManager 接管 `usb0`，确保 USB SSH 永远不掉线。

### 4.3 根因 #3：`simpledrm` 黑屏 / 37 秒熄屏 / 卡小米 Logo

在未启用原生面板驱动时，要让 ABL 移交的 `simpledrm` 帧缓冲持续保持亮屏与刷新，**以下三个条件缺一不可**：

1. **`regulator_ignore_unused`**：防止内核在启动 ~37 秒后关闭未声明消费者的 `panel_vddio`/`panel_vci`/`panel_vddd` 导致屏幕突然黑掉。
2. **`fw_devlink.sync_state=strict`**（**切勿**用 `timeout`）：用 `timeout` 会导致 `qcom-rpmhpd` 和 `qnoc-sm8450` 在 12.7 秒强制执行 `sync_state()` 关掉 `MMCX` 与显示总线互联导致黑屏。
3. **同时禁用 `mdss`（`/soc@0/display-subsystem@ae00000`）和 `disp_cc`（`/soc@0/clock-controller@af00000`）**：当内核内建了 `CONFIG_SM_DISPCC_8450=y` 后，即使禁用了 `mdss`，只要 `disp_cc-sm8450` 正常 probe 就会重置显示时钟，让画面永久定格在小米 Logo。两处同时 `status = "disabled"` 后 `simpledrm` 彻底稳定。

### 4.4 根因 #4：全内建内核与开机硬件拉起（WiFi / 触摸 / 电池）

- 在 WSL2 Ubuntu 24.04 中解压 `linux-src.tar.gz`，将 WiFi（`PHY_QCOM_QMP_PCIE`、`POWER_SEQUENCING_QCOM_WCN`、`MHI_BUS_PCI_GENERIC`、`QRTR_SMD/MHI`、`ATH11K/PCI`）、触摸（`SPI_QCOM_GENI`、`TOUCHSCREEN_ST_FTM5_SPI`）、电池/DSP（`QCOM_Q6V5_PAS`、`QCOM_PMIC_GLINK`、`BATTERY_QCOM_BATTMGR`）、USB RNDIS/ACM/FFS、DRM/MSM 时钟链全部设为 `=y`（配置见 [output/thor-full.config](file:///d:/xiaomi_install_ubuntu_copy/output/thor-full.config)）。
- 由于内核启动早期 `/lib/firmware` 尚未挂载，新增持久服务 `thor-hw-bringup.service`（脚本见 [phone-overlay/usr/local/sbin/thor-hw-bringup](file:///d:/xiaomi_install_ubuntu_copy/phone-overlay/usr/local/sbin/thor-hw-bringup)），在 `local-fs.target` 之后启动 `adsp`/`cdsp` 并重新绑定 `ath11k_pci 0000:01:00.0`，同时为 `/lib/firmware/qcom/sm8475/xiaomi/thor/*.mdt` 建立 `*.mbn` 软链。
- 顺带重装 `ca-certificates` 并执行 `update-ca-certificates --fresh`，修复 `curl`/HTTPS 报 error 77 的问题。

### 4.5 根因 #5：XFCE4 桌面缩放、卡顿与触控 WiFi 配网

- **字体巨大到屏幕塞不下**：原先同时开了 `WindowScalingFactor=2` 和 `Xft/DPI=240`，叠加出 ~5x 巨型字体。调整为 `WindowScalingFactor=2` + `Xft/DPI=96`（见 [phone-overlay/home/ubuntu/.config/xfce4/xfconf/xfce-perchannel-xml/xsettings.xml](file:///d:/xiaomi_install_ubuntu_copy/phone-overlay/home/ubuntu/.config/xfce4/xfconf/xfce-perchannel-xml/xsettings.xml)），布局立即正常。
- **终端输入卡顿**：`simpledrm` 无硬件加速，开启 `xfwm4` 合成器会触发全屏 1440×3200 软件重绘。关闭 `use_compositing=false`、`vblank_mode=off` 并关闭终端光标闪烁后明显顺滑。
- **桌面图标双击没反应 + WiFi 配网不便**：开启 XFCE 桌面单击启动（`single-click=true`），添加 polkit 授权规则（[50-thor-nm.rules](file:///d:/xiaomi_install_ubuntu_copy/phone-overlay/etc/polkit-1/rules.d/50-thor-nm.rules)）免去 `ubuntu` 用户管理 WiFi 的提权弹窗，并编写触控友好的 GTK3 WiFi 工具 [thor-wifi-ui](file:///d:/xiaomi_install_ubuntu_copy/phone-overlay/usr/local/bin/thor-wifi-ui)。

### 4.6 根因 #6：触摸软键盘 `onboard` 弹不出来

实机抓取 `onboard -d debug` 与 X11 窗口栈后，确认由 3 个问题叠加导致：

1. **物理侧键误判成外接键盘**：`GlobalKeyListener` 监听了手机的 `pmic_pwrkey`（电源键）、`pmic_resin`（音量键）和 `gpio-keys`，默认 `hide-on-key-press=true` 导致一按侧键就会暂停自动弹出长达 **1800 秒（30 分钟）**；同时 `tablet-mode-detection-enabled=true` 因缺少 `acpid` 报错。
2. **悬浮切换图标 HiDPI 漂移**：`onboard` 的 `IconPalette` 在 `scale=2` 下每次刷新坐标都会减半，最终漂移到 `(6, 3)` 被顶部 40px `xfce4-panel` 完全盖住，无法点击。
3. **重复执行 `onboard` 无法切换显隐**：桌面图标和 WiFi 工具直接调用 `onboard`，在后台已有实例时无法可靠切换。

**最终修复方案**：
- [phone-overlay/usr/local/bin/thor-start-onboard](file:///d:/xiaomi_install_ubuntu_copy/phone-overlay/usr/local/bin/thor-start-onboard)：关闭 `hide-on-key-press`、`tablet-mode-detection` 与漂移的 `icon-palette`，设置竖屏停靠高度 `440`，开机登录后主动弹出。
- [phone-overlay/usr/local/bin/thor-toggle-kb](file:///d:/xiaomi_install_ubuntu_copy/phone-overlay/usr/local/bin/thor-toggle-kb)：通过会话 D-Bus（`org.onboard.Onboard.Keyboard.ToggleVisible` / `Show`）一键切换并清除 `AutoShowPaused`，进程未启动时自动拉起。
- 在 `xfce4-panel` 顶部右侧增加永久 **⌨ 键盘启动器按钮**（`plugin-6`，见 [xfce4-panel.xml](file:///d:/xiaomi_install_ubuntu_copy/phone-overlay/home/ubuntu/.config/xfce4/xfconf/xfce-perchannel-xml/xfce4-panel.xml)），并将桌面 **软键盘** 图标和 WiFi 工具的 **弹出键盘** 按钮全部指向 `thor-toggle-kb`。

---

## 5. 代码与配置文件索引

```text
xiaomi_install_ubuntu_copy/
├── BRINGUP-RECORD.md                     ★ 本文档（完整排坑记录与重刷手册）
├── README.md                             项目总览
├── scripts/                              ★ 自动化刷机 / 编译 / 手机配置脚本
│   ├── flash-thor.ps1                    Windows 安全刷机脚本（锁定 Slot B，支持 BootOnly/Full）
│   ├── build-kernel-wsl.sh               WSL2 一键编译内核与两套 vendor_boot 镜像
│   └── provision-phone.sh                Ubuntu 26.04 手机端一键安装桌面/工具并部署 overlay
├── phone-overlay/                        ★ 手机端全部自定义脚本与系统配置（与实机一致）
│   ├── usr/local/sbin/
│   │   ├── thor-usb-gadget               Windows 免驱 RNDIS+ACM USB gadget
│   │   └── thor-hw-bringup               开机拉起 ADSP/CDSP 与绑定 ath11k WiFi
│   ├── usr/local/bin/
│   │   ├── thor-wifi-ui                  触控 GTK3 WiFi 扫描连接界面
│   │   ├── thor-start-onboard            开机配置并启动 onboard 软键盘
│   │   └── thor-toggle-kb                D-Bus 一键切换/拉起软键盘
│   ├── etc/
│   │   ├── systemd/system/               thor-hw-bringup / thor-adbd / ttyGS0 autologin
│   │   ├── NetworkManager/conf.d/        99-unmanaged-usb0.conf（保护 USB SSH）
│   │   ├── polkit-1/rules.d/             50-thor-nm.rules（免密管理 WiFi）
│   │   ├── lightdm/lightdm.conf.d/       50-thor.conf（自动登录 ubuntu XFCE）
│   │   └── X11/xorg.conf.d/              10-thor-fbdev.conf
│   └── home/ubuntu/
│       ├── Desktop/                      软键盘 / 终端 / WiFi 连接 桌面图标
│       └── .config/                      autostart 与 XFCE4 面板/缩放/无合成配置
└── output/                               ★ 可直接刷机的镜像与源码产出
    ├── boot-full.img                     当前在用内核镜像
    ├── vendor_boot-full-simpledrm.img    当前在用稳定亮屏 vendor_boot
    ├── vendor_boot-full-drm.img          实验用原生 GPU/OLED vendor_boot
    ├── initramfs-rndis.cpio.gz           RNDIS+ACM initramfs
    ├── rootfs-sparse.img                 Ubuntu 26.04 初始 rootfs
    ├── sm8475-xiaomi-thor.dts            修正后设备树
    ├── thor-full.config                  全内建内核配置
    ├── panel-xiaomi-l1-38-0c-0a.c        OLED 面板驱动
    └── thor-cmd-db.txt                   实机 cmd-db 电压轨转储
```

---

## 6. 后续待续项目（已探明硬件信息，供下一阶段直接接着做）

### 6.1 ✅ Adreno 730 硬件 GPU + 原生 1440×3200 OLED 面板（已解决！）

详见专题文档 **[docs/04-gpu-oled-bringup.md](docs/04-gpu-oled-bringup.md)**。核心突破是通过 `/dev/mem` 逐寄存器比对 ABL 亮屏现场与主线黑屏现场，共修复 6 项底层缺陷：
1. `dsi_host.c`：`REG_DSI_COMMAND_COMPRESSION_MODE_CTRL2` 改为写入单分片宽度 `dsc->slice_chunk_size`（`720 / 0x2d0`，原代码误写 `1440 / 0x5a0`）并清零 `CTRL` 高 16 位；
2. `dsi_phy_7nm.c`：SM8475 DSI PHY `v4.3.2`（`REVISION_ID0 = 0x25`）的 `VREG_CTRL_0` 修正为与 ABL 一致的 `0x44`（原主线为 `0x53`）；
3. `panel-xiaomi-l1-38-0c-0a.c`：`dsi->format` 改为与 ABL 一致的 `MIPI_DSI_FMT_RGB888`，配合 `XIAOMI_L1_PCLK = 226666667` / `HFP` 精准命中 `1.36 Gbit/s`（`1359.7 MHz`），并将 DSC RC 表修正为 VESA 1.1 10bpc/8bpp；
4. `panel-xiaomi-l1-38-0c-0a.c`：`ctx->dsc.slice_height` 改为 **`50`**（匹配原厂 `thor.dts` 与 ABL），彻底消除 25px 水平百叶窗花屏；
5. `panel-xiaomi-l1-38-0c-0a.c`：默认启用 `skip_init=true`（复用 ABL 已点亮的 DDIC 状态并在 `unprepare` 中加保护，同时保留修好 `0x9e` 129B 长度与指令顺序的 `xiaomi_l1_on()`）；
6. Xorg 改用 `modesetting` 自动启用 `glamor`（`FD730` OpenGL 4.6），并同步安装 **RustDesk 1.5.3** 与完成 Slot B `boot_b` GPT `successful=1` 防回退保护。

### 6.2 X 轴线性马达震动（AW8697）

- **已实机验证的硬件接线**（来自 `handoff/src/fdt/thor.dts` 并在真机读出芯片 ID）：
  - I2C 总线：`&i2c2`（`i2c@988000`，`qup_i2c2_data_clk` = `gpio8`/`gpio9`，`bias-pull-up`，`drive-strength = <2>`，400 kHz）
  - 从机地址：`0x5a`
  - 复位引脚：`TLMM gpio89`（拉高释放复位）
  - 中断引脚：`TLMM gpio90`（上拉输入）
  - 实机读寄存器 `0x00 = 0x97`，确认为 **Awinic AW8697**（非 AW86927）。
- 当前已还原为干净的 `vendor_boot-full-simpledrm.img`（未开启 `i2c2`，未改动 `onboard`），后续若要加按键震动，只需开启 `i2c2` 并用 RAM/CONT 模式写入短点击波形挂载到 `onboard` 的 `Keyboard.key_down` 即可。

---

## 7. 日常使用速查表

| 通道 / 项目 | 命令或信息 |
| --- | --- |
| USB SSH（推荐，免配置） | `ssh root@169.254.42.1`（密码 `thor`，已配好 Windows `~/.ssh/id_ed25519` 免密） |
| WiFi SSH（不插线） | `ssh root@<手机WiFi_IP>`（在手机终端执行 `ifconfig wlp1s0` 查看） |
| ADB over TCP | `adb connect 169.254.42.1:5555` → `adb -s 169.254.42.1:5555 shell` |
| USB 串口救援 | Windows `COM7`（115200 8N1，自动登录 `root`） |
| 桌面用户 | `ubuntu`（密码 `ubuntu`，开机自动登录 XFCE4） |
| 开关软键盘 | 点屏幕顶栏右上角 **⌨ 键盘图标**，或点桌面 **软键盘**，或命令 `/usr/local/bin/thor-toggle-kb` |
| 连接 WiFi | 点桌面 **WiFi 连接**（`thor-wifi-ui`），或命令行 `nmcli dev wifi connect "<SSID>" password "<密码>"` |
| 安全重刷内核（保数据） | `.\scripts\flash-thor.ps1`（Fastboot 模式下） |
