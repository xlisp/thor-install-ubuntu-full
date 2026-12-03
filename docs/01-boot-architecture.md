# 01. 系统启动原理全链路详解（从按下电源键到 Ubuntu 图形桌面）

> 本文以 **Xiaomi 12S Ultra（代号 `thor`，Qualcomm SM8475）** 当前稳定运行的镜像（`boot-full.img` + `vendor_boot-full-simpledrm.img` + `/dev/sda36` Ubuntu 26.04）为例，按时间轴从通电第 0 毫秒开始，完整拆解每一阶段到底发生了什么、为什么这样设计，以及每一步出错时会表现为哪种现象。

---

## 1. 全链路总览

```mermaid
flowchart TD
    A["通电 / 按下电源键"] --> B["Stage 0: PBL -> XBL -> AOP / TZ"]
    B -->|"构建 cmd-db、初始化内存与供电"| C["Stage 1: ABL (UEFI/EDK2)"]
    C -->|"读取 Slot B、匹配 DTB、点亮小米 Logo<br/>保留 splash_region @ 0xb8000000"| D["Stage 2: Linux 7.2.10 内核启动"]
    D -->|"解析 DTB -> RPMh 37路供电 -> UFS / USB / 触摸 / simpledrm"| E["Stage 3: initramfs (/init)"]
    E -->|"拉起 RNDIS+ACM USB 网卡/串口<br/>扫描 ext4 卷标 thor-root (/dev/sda36)"| F["switch_root /newroot /sbin/init"]
    F -->|"USB Gadget 在内核中无缝存活"| G["Stage 4: Ubuntu 26.04 systemd"]
    G -->|"挂载 /lib/firmware -> thor-hw-bringup<br/>拉起 ADSP 电池 + ath11k WiFi + SSH + ADB"| H["Stage 5: LightDM -> Xorg fbdev -> XFCE4"]
    H -->|"自动登录 ubuntu -> thor-start-onboard"| I["亮屏桌面 + STM FTM5 触摸 + onboard 软键盘 + WiFi"]
```

整条链路可以分为 **6 个接力阶段**：每一级只做自己最核心的初始化，然后把硬件现场和接力棒交给下一级。

---

## 2. Stage 0：芯片硬启动（PBL → XBL → AOP / TZ）

这一阶段完全运行在手机出厂固化的高通固件中（我们**不修改**任何这部分分区）：

1. **PBL（Primary Boot Loader）**：固化在 SM8475 SoC 内部只读 ROM 中。通电瞬间复位 CPU，从 UFS 启动分区加载并验签 **XBL**。
2. **XBL（eXtensible Boot Loader）**：初始化 LPDDR5 内存、基础时钟树、SPMI 总线（连接 6 颗高通 PMIC 电源芯片）和 UFS 控制器。
3. **启动协处理器与安全世界**：
   - **TZ / QSEE（TrustZone，EL3/S-EL1）**：运行安全固件，后续 Linux 通过 SCM（Secure Channel Manager）调用它完成固件验签、PAS 子系统启动（如 ADSP/CDSP/GPU ZAP）和关键硬件配置。
   - **AOP（Always-On Processor）**：独立运行的小型低功耗微控制器，接管全部 PMIC 电压、电源域（Power Domain）与片上总线（Interconnect）的实时仲裁。XBL 会把当前主板所有真实存在的电源轨地址表写入共享内存，这就是后面极其关键的 **`cmd-db`（Command Database）**。

---

## 3. Stage 1：ABL（Android Bootloader）选槽位、挑 DTB 与移交屏幕

XBL 之后拉起高通基于 UEFI/EDK2 的 **ABL**（也是我们按「音量下+电源」进入 `FASTBOOT` 时看到的界面）：

1. **读取当前激活槽位（Slot B）**：
   - ABL 读取 GPT 分区属性，确认激活槽位为 **`b`**（Slot A 保留原厂 HyperOS，永不激活）。
   - 加载 `boot_b`（[boot-full.img](file:///d:/xiaomi_install_ubuntu_copy/output/boot-full.img)，Android Boot Image v4，内含未压缩的 69 MB ARM64 Linux `Image`）。
   - 加载 `vendor_boot_b`（[vendor_boot-full-simpledrm.img](file:///d:/xiaomi_install_ubuntu_copy/output/vendor_boot-full-simpledrm.img)，内含 **DTB 设备树**、**`initramfs-rndis.cpio.gz`** 和 **内核命令行 `cmdline`**）。
   - 因为刷机时已 `fastboot erase dtbo_b`，ABL 不会把原厂 Android 的 DTBO 叠加到主线 DTB 上（避免节点冲突）。
2. **DTB 匹配机制（`qcom,msm-id` & `qcom,board-id`）**：
   - 主线 Linux 上游 DTB 默认不带 `qcom,msm-id` 和 `qcom,board-id`，但高通 ABL 必须靠这两个属性才能识别“这份 DTB 属于本机”。
   - 因此打包阶段用 `fdtput` 注入了与真机一致的 ID：
     - `qcom,msm-id = <531 65536 540 65536 530 65536>`
     - `qcom,board-id = <65544 0>`
   - 如果漏掉这两项，ABL 会直接拒绝启动并卡在 Fastboot。
3. **Continuous Splash（连续亮屏移交）**：
   - ABL 自身带有高通官方显示驱动，在启动瞬间已经通过 MIPI-DSI 点亮了 1440×3200 OLED 屏幕并画出小米 Logo，帧缓冲位于物理内存 `0xb8000000`（大小 `0x2b00000`，约 43 MB）。
   - ABL 在把控制权交给 Linux 之前，会检查 DTB 中是否存在 `/reserved-memory/splash_region`（且 `label = "cont_splash_region"`）：
     - **存在**：ABL 认为操作系统会接管这块显存，于是**保持面板和显示时钟开启**，直接跳进 Linux！
     - **不存在**：ABL 会在跳转前**主动关屏断电**，导致后续 `simpledrm` 全黑。
4. **跳转内核**：ABL 拼接好最终 `cmdline`，把 DTB 物理地址放入 `x0` 寄存器，关闭 MMU，跳入 Linux `Image` 入口。

---

## 4. Stage 2：Linux 7.2.10 内核启动与驱动探测

当前稳定版启动参数：

```text
console=tty0 earlycon clk_ignore_unused pd_ignore_unused regulator_ignore_unused consoleblank=0 log_buf_len=4M root=PARTLABEL=userdata rw rootwait thor.autoreturn=60 fw_devlink.sync_state=strict
```

内核启动后发生的关键事件按依赖顺序展开：

### 4.1 基础设施与核心供电链
1. **CPU / 内存 / 保留区**：解析 `/reserved-memory`，保护好 `splash_region (0xb8000000)`、`ramoops (0xa7000000)` 和 `adsp`/`cdsp`/`rmtfs` 内存区不被内核普通分配器覆盖。
2. **`cmd-db` → `rpmh-rsc` → `qcom-rpmh-regulator`**：
   - 读取 AOP 在内存中建立的 `cmd-db`，向 6 颗 PMIC 注册全部 **37 路 RPMH 稳压器**（关键修正：删除 `thor` 实机 `cmd-db` 中不存在的 `pm8350c` `ldo1`，否则整颗 `pm8350c` 探针报 `-ENODEV`，导致后面所有依赖 `ldo10`/`ldo9` 的外设全部卡死 `-517`）。
3. **时钟与总线互联**：加载 `gcc-sm8450`、`qcom-rpmhpd`（电源域）、`qnoc-sm8450`（片上互联总线）。

### 4.2 `simpledrm` 接管屏幕（为什么不会黑屏）
- DTB 中 `/chosen/framebuffer@b8000000` 声明了 `compatible = "simple-framebuffer"`（1440×3200, `a8r8g8b8`）。
- 内核 `simpledrm` 驱动直接映射 `0xb8000000` 并暴露出 `/dev/dri/card0` 与 `/dev/fb0`，内核控制台（`tty0`）立刻在屏幕上滚动输出。
- **三个保活机制共同防止屏幕熄灭**（详见 [03-power-management.md](03-power-management.md)）：
  1. DTB 中**同时禁用** `/soc@0/display-subsystem@ae00000`（MDSS）和 `/soc@0/clock-controller@af00000`（DISPCC），防止显示时钟被重置卡死在小米 Logo。
  2. `regulator_ignore_unused` + `clk_ignore_unused` + `pd_ignore_unused`，防止内核在 ~37 秒时回收“无驱动认领”的面板供电与时钟。
  3. `fw_devlink.sync_state=strict`，防止 12.7 秒 `sync_state` 超时强制关闭 `MMCX` 电源域和显示互联总线。

### 4.3 核心外设就位（全部内建 `=y`）
- **UFS 闪存**：`ldo10` 就位 → `qmp-ufs` PHY → `ufshcd-qcom` → 识别所有 SCSI 块设备 `/dev/sda`~`/dev/sdf`，其中 **`/dev/sda36` 就是 224 GB 的 `userdata` 分区**。
- **USB 控制器**：`i2c5` → `nxp,ptn3222` eUSB2 中继器 → `qcom-eusb2-phy` → `dwc3`（`a600000.usb`）→ 暴露 UDC 设备控制器 `/sys/class/udc/a600000.usb`。
- **触摸屏**：`ldo9` (3.3V) + `ldo2c` (1.8V) → `spi4 (990000.spi)` → `st,ftm5-spi` → 注册 `/dev/input/event2`（`STM FTM5 Touchscreen`）。
- **WiFi PCIe 链路**：`wcn6855-pmu` 电源时序 → `qmp-pcie` PHY → `1c00000.pcie` → 枚举出 PCI 设备 `0000:01:00.0`（QCA6490）。此时因根文件系统还未挂载，`/lib/firmware` 尚不可读，`ath11k_pci` 与 `adsp` 留待进入 Ubuntu 后由 `thor-hw-bringup.service` 拉起。

---

## 5. Stage 3：`initramfs` 早期用户态（`/init`）

内核解压 `vendor_boot_b` 里的 `initramfs-rndis.cpio.gz` 到内存根文件系统，执行 `/init`（静态 `busybox` 脚本）：

1. **挂载 API 文件系统**：`/proc`、`/sys`、`/dev`、`/sys/kernel/config`（configfs）。
2. **立刻拉起 USB 复合设备（抢在挂载磁盘之前！）**：
   - 调用 `/thor-usb-gadget start`，在 `/sys/kernel/config/usb_gadget/thor` 创建 **RNDIS + ACM** 复合设备并绑定到 `a600000.usb`，给 `usb0` 配置 `172.16.42.1/24` 与 `169.254.42.1/16`。
   - **设计精髓**：即使后面 UFS 坏了、文件系统挂不上，USB 串口（`COM7`）和 USB 网络（`169.254.42.1` telnet `:2323`）也已经在线，永不“盲调”。
3. **启动应急救援通道**：
   - 在 `/dev/ttyGS0` 启动带 `stty -hupcl` 的自动复活 Root Shell。
   - 在端口 `2323` 启动 `telnetd` 救援 Shell（使用 `chroot /proc/1/root /bin/sh`，切换根后依然能连进 Ubuntu）。
4. **定位真正的 Ubuntu 根分区**：
   - 遍历 `/sys/block/*/*/`，直接读取每个分区偏移 `1080` 字节的 ext4 魔数 `0x53ef` 和偏移 `1144` 字节的卷标，找到卷标为 **`thor-root`** 的分区（即 `/dev/sda36`）。
5. **切换根目录（`switch_root`）**：
   - 将 `/dev/sda36` 以读写方式挂载到 `/newroot`。
   - 杀掉 initramfs 里的临时串口 Shell（释放 `/dev/ttyGS0` 给 Ubuntu 的 `serial-getty@ttyGS0`），执行：
     ```sh
     exec switch_root /newroot /sbin/init
     ```
   - **关键特性**：Linux 内核中的 `configfs` USB Gadget 对象**不会**随 `switch_root` 销毁，USB 连接（网卡与串口）在切入 Ubuntu 的瞬间无缝保持不断！

### 如果 Stage 3 找不到根分区怎么办？（防变砖机制）
- initramfs 不会直接 Kernel Panic，而是会在屏幕打印一整页彩色/文本诊断摘要（内核版本、UDC 状态、块设备列表、稳压器数量、`ldo10` 是否注册、状态位码）。
- 此时按一下 **音量下键**，脚本会向 `PMK8350 SDAM`（`nvram@7100` 偏移 `0x48`）写入重启原因字节 `0x04` 并触发 `sysrq-b` 立即重启回 Fastboot；如果不按键，也会在 `thor.autoreturn=60` 秒后自动退回 Fastboot。

---

## 6. Stage 4 & 5：Ubuntu 26.04 `systemd` 与 XFCE4 桌面启动

`switch_root` 后，PID 1 变为 Ubuntu 26.04 的 `/sbin/init`（`systemd`），并行拉起整套现代 Linux 系统：

1. **基础文件系统与网络保护**：
   - 挂载 `/`（`/dev/sda36`，221 GB ext4），`/lib/firmware` 变为可读。
   - `thor-usb-gadget.service` 确认 `usb0` IP（`169.254.42.1/16` & `172.16.42.1/24`）在线。
   - `NetworkManager` 启动时读取 `/etc/NetworkManager/conf.d/99-unmanaged-usb0.conf`，跳过 `usb0` 避免打断 USB SSH。
2. **硬件二次点亮（`thor-hw-bringup.service`）**：
   - 在 `local-fs.target` 之后、`NetworkManager.service` 之前运行 `/usr/local/sbin/thor-hw-bringup`：
     - 向 `/sys/class/remoteproc/remoteproc*/state` 写入 `start`，拉起 **`adsp`** 和 **`cdsp`** → 内核加载 `/lib/firmware/qcom/sm8475/xiaomi/thor/adsp.mbn` → `pmic-glink` 建立通道 → **`qcom-battmgr-bat` 电池/充电驱动上线**。
     - 将 `0000:01:00.0` 重新写入 `/sys/bus/pci/drivers/ath11k_pci/bind` → 加载 QCA6490 固件与 `Xiaomi_thor` 校准数据 → **`wlp1s0` WiFi 网卡上线**并由 NetworkManager 自动回连已知热点。
3. **远程与调试服务**：
   - `ssh.service` 监听端口 22（USB `169.254.42.1` 与 WiFi 双通道可达）。
   - `thor-adbd.service` 启动 `adbd` 监听 TCP 5555（`adb connect 169.254.42.1:5555`）。
   - `serial-getty@ttyGS0.service` 接管 USB 串口 `COM7` 并自动登录 `root`。
4. **图形界面与触控交互**：
   - `lightdm.service` 启动 `Xorg`（加载 `10-thor-fbdev.conf` 使用 `/dev/fb0`，并由 `libinput` 接管 `STM FTM5 Touchscreen`）。
   - LightDM 通过 `50-thor.conf` 自动登录用户 **`ubuntu`** 并启动 **`xfce4-session`**。
   - XFCE4 加载用户配置：
     - `xsettings.xml`：`WindowScalingFactor=2` + `Xft/DPI=96`（1440×3200 逻辑分辨率 720×1600）。
     - `xfwm4.xml`：`use_compositing=false`、`vblank_mode=off`（消除 `simpledrm` 软渲染卡顿）。
     - `xfce4-desktop.xml`：`single-click=true`（触屏单击打开桌面图标）。
     - `xfce4-panel.xml`：顶部 40px 单栏，右侧常驻 **⌨ 键盘一键切换按钮（`plugin-6` → `/usr/local/bin/thor-toggle-kb`）**、系统托盘（`nm-applet`、`onboard`、电源管理）与时钟。
   - 自启动项 `thor-onboard.desktop` 执行 `/usr/local/bin/thor-start-onboard`：关闭物理侧键误判与漂移悬浮窗，拉起 `onboard` 并在开机后通过 D-Bus 主动弹出，停靠在屏幕底部，即可直接触控打字操作。

---

## 7. 启动故障快速定位对照表

| 看到的现象 | 卡在哪个阶段 | 典型原因 |
| --- | --- | --- |
| 直接掉回 Fastboot，屏幕不切内核 | Stage 1 (ABL) | DTB 缺少 `qcom,msm-id` / `qcom,board-id` 或 `vendor_boot` 镜像头错误；或 `misc` 分区残留 `boot-recovery`（用 `fastboot continue` 跳过并清空 `misc` 前 64 字节） |
| 出现小米 Logo 后直接黑屏，但 SSH 正常 | Stage 2 (内核) | `splash_region` 名不对 / 缺少 `regulator_ignore_unused` / 误用 `fw_devlink.sync_state=timeout` |
| 画面永久卡在小米 Logo，但 SSH 正常 | Stage 2 (内核) | `CONFIG_SM_DISPCC_8450=y` 且 DTB 未禁用 `/soc@0/clock-controller@af00000` |
| 屏幕显示 `thor diagnostics`，`ldo10` 为空且无 `sd*` 磁盘 | Stage 2→3 | `pm8350c` 某路稳压器不在 `cmd-db` 导致 UFS/USB 全部 `-517` |
| 串口 `COM7` 连上立刻断开或只回显无提示符 | Stage 3→4 | initramfs 缺 `-hupcl`，或 `serial-getty@ttyGS0` 误写 `%t` 而非 `%I` |
| 桌面起来了但没 WiFi、没电池电量 | Stage 4 | `thor-hw-bringup.service` 未运行或 `/lib/firmware` 缺少 `*.mdt -> *.mbn` 软链 |
| 桌面起来了但触摸软键盘弹不出来 | Stage 5 | `onboard` `hide-on-key-press=true` 被侧键锁死，用 `/usr/local/bin/thor-toggle-kb` 解除 |

---

## 8. 致命防呆指南：A/B 防回退、`misc` 卡 Fastboot 与 TWRP 安全红线

> **血泪教训**：本机 Slot A 保留原厂 HyperOS（Android 15），Slot B 运行原生 Ubuntu（根文件系统在共享的 `userdata` ext4 分区）。**只要在 Slot A 激活状态下正常启动一次 HyperOS，HyperOS 会发现 `userdata` 不是加密 Android 分区并直接格式化 `userdata`，瞬间清空整个 Ubuntu 系统！**

### 8.1 为什么会「什么都没操作」就自动切回 Slot A？
高通 A/B 引导机制在 `/dev/sde` 的 GPT 分区表里为 `boot_b`（`idx=42`）维护了 8 位启动属性（位于 64-bit `attrs` 的 bit 48~55）：
- `bit 48..49`：`priority`（优先级，`3` = 当前槽位，`2` = 备用槽位）
- `bit 50`：`active`（`1` = 激活）
- `bit 51..53`：`tries_remaining`（剩余尝试次数，默认 `7`）
- `bit 54`：`successful_boot`（`1` = 已确认启动成功，**置 1 后不再递减 `tries_remaining`**）
- `bit 55`：`unbootable`（`1` = 不可启动）

**触发链路**：
1. 每次通过 `fastboot set_active b`（包括运行 `scripts/flash-thor.ps1` 重刷内核）时，Bootloader 会把 `boot_b` 的 `successful_boot` 重置为 **`0`**、`tries_remaining` 重置为 **`7`**（`attrs = 0x003f000000000000`）。
2. Ubuntu 不会像 Android 那样调用 `bootctrl` HAL 上报启动成功，因此**每重启一次，`slot-retry-count:b` 就减 1**。
3. 重启满 **7 次** 后，`slot-retry-count:b` 归零，ABL 将 Slot B 标为 `slot-unbootable:b:yes`，并**自动将 `current-slot` 切回 `a`**！此时如果直接重启进系统，就会启动 HyperOS 清空 Ubuntu。

### 8.2 永久防回退操作（每次 `fastboot set_active b` 后务必执行一次）

**① 进入 Fastboot 时先检查槽位状态**：
```bash
fastboot getvar current-slot
fastboot getvar slot-successful:b
fastboot getvar slot-retry-count:b
```
如果发现 `current-slot: a`，**切勿直接 `fastboot reboot`**！必须先执行 `fastboot set_active b` 再重启。

**② 进入 Ubuntu 后，在手机端将 `/dev/sde` 主/备 GPT 中 `boot_b` 的 `successful_boot`（bit 54）置为 `1`（`0x003f... → 0x007f...`）并重算主备 CRC32**：
```bash
python3 scripts/thor_serial.py run '
python3 - << "PYEOF"
import os, struct, zlib
DEV, LBA = "/dev/sde", 4096
crc32 = lambda d: zlib.crc32(d) & 0xffffffff
def check_hdr(hdr, tbl):
    assert hdr[:8] == b"EFI PART"
    hsize, hcrc = struct.unpack_from("<II", hdr, 12)
    pcrc = struct.unpack_from("<I", hdr, 88)[0]
    assert crc32(hdr[:16] + b"\x00"*4 + hdr[20:hsize]) == hcrc
    assert crc32(tbl) == pcrc
    return hsize
with open(DEV, "r+b", buffering=0) as f:
    f.seek(LBA); p_hdr = bytearray(f.read(LBA))
    p_my, p_alt = struct.unpack_from("<QQ", p_hdr, 24)
    p_plba = struct.unpack_from("<Q", p_hdr, 72)[0]
    n, esz = struct.unpack_from("<II", p_hdr, 80)
    f.seek(p_plba * LBA); p_tbl = bytearray(f.read(n * esz))
    p_hsz = check_hdr(bytes(p_hdr), bytes(p_tbl))
    f.seek(p_alt * LBA); b_hdr = bytearray(f.read(LBA))
    b_plba = struct.unpack_from("<Q", b_hdr, 72)[0]
    f.seek(b_plba * LBA); b_tbl = bytearray(f.read(n * esz))
    b_hsz = check_hdr(bytes(b_hdr), bytes(b_tbl))
    assert p_tbl == b_tbl
    for i in range(n):
        off = i * esz
        if p_tbl[off+56:off+128].decode("utf-16le").rstrip("\x00") == "boot_b":
            old = struct.unpack_from("<Q", p_tbl, off + 48)[0]
            new = old | (1 << 54)
            struct.pack_into("<Q", p_tbl, off + 48, new)
            struct.pack_into("<Q", b_tbl, off + 48, new)
            print(f"boot_b idx={i}: 0x{old:016x} -> 0x{new:016x}")
            break
    new_pcrc = crc32(bytes(p_tbl))
    for hdr, hsz in ((p_hdr, p_hsz), (b_hdr, b_hsz)):
        struct.pack_into("<I", hdr, 88, new_pcrc)
        struct.pack_into("<I", hdr, 16, 0)
        struct.pack_into("<I", hdr, 16, crc32(bytes(hdr[:hsz])))
    check_hdr(bytes(p_hdr), bytes(p_tbl)); check_hdr(bytes(b_hdr), bytes(b_tbl))
    f.seek(p_plba * LBA); f.write(p_tbl); f.seek(p_my * LBA); f.write(p_hdr)
    f.seek(b_plba * LBA); f.write(b_tbl); f.seek(p_alt * LBA); f.write(b_hdr)
    os.fsync(f.fileno())
    print("OK: Slot B marked successful_boot=1")
PYEOF
'
```
完成后 `boot_b` 属性变为 `0x007f000000000000`（`succ=1`），此后正常重启任意次数都不会再扣 `tries` 或回退到 Slot A。

### 8.3 `misc` 分区残留 `boot-recovery` 导致无限掉回 Fastboot
- **现象**：`current-slot: b` 且 `slot-retry-count:b` 保持 `7` 不变，但每次 `fastboot reboot` 都直接掉回 Fastboot。
- **原因**：`/dev/disk/by-partlabel/misc` 头部（BCB）残留了 `boot-recovery` 字符串，ABL 尝试以 Slot B 启动 Recovery 失败后退回 Fastboot。
- **解法**：
  1. 先执行 `fastboot continue` 绕过 BCB 进入 Ubuntu；
  2. 进入 Ubuntu 后清空 `misc` 前 64 字节：
     ```bash
     dd if=/dev/zero of=/dev/disk/by-partlabel/misc bs=64 count=1 conv=fsync
     ```

### 8.4 TWRP（`recovery_a` / `recovery_b`）安全使用红线
- 本机已刷入 `skkk` 维护的 `thor` TWRP（[twrp-3.7.1_12-v9.0_A15-thor-skkk.img](../output/twrp-3.7.1_12-v9.0_A15-thor-skkk.img)）到 `recovery_a` 与 `recovery_b`。刷入 `recovery` 分区本身**不影响** Ubuntu。
- **架构限制**：该 TWRP 为 Android Boot Image v4（`kernel_size = 0`），仅含 ramdisk，启动时必须借用当前槽位的 `boot` + `vendor_boot` + `dtbo`：
  - **Slot B 下无法启动 TWRP**（`boot_b` 是主线 Linux 内核且 `dtbo_b` 已擦除）；
  - 如需使用 TWRP，必须在 Fastboot 下切到 Slot A 后执行 `fastboot reboot recovery`。
- **绝对红线**：
  1. 离开 TWRP 前，**必须先将激活槽位切回 Slot B**（TWRP 内 `Reboot -> Slot B`，或重启回 Fastboot 执行 `fastboot set_active b`），**严禁在 Slot A 下点「重启系统」**；
  2. 如果 TWRP 在 Slot A 下异常崩溃自动重启，请立刻长按 **音量下 + 电源** 拦截回 Fastboot，防止自动落入 HyperOS；
  3. 严禁在 TWRP 内执行「格式化 Data / Wipe Data」或刷入 Android ROM。
