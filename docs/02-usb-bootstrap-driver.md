# 02. 关键的 USB 自举驱动与 Windows 免驱通信全解

> 手机上移植主线 Linux 最大的难题是：**没有网口、没有 HDMI、没有物理键盘、前期甚至没有屏幕**。在 WiFi 和屏幕尚未点亮之前，**USB 自举驱动（USB Device Gadget）**就是唯一能够把手机变成“插上线就能 SSH + 串口调试的 Linux 机器”的生命线。
>
> 本文完整拆解 Xiaomi 12S Ultra（SM8475 `thor`）上 USB 硬件链路如何从零点亮、如何通过 **ConfigFS + RNDIS + ACM + Microsoft OS 描述符** 做到 Windows 免驱免配 IP 即插即用，以及跨 `initramfs → systemd` 存活的全部关键细节。

---

## 1. 为什么叫“USB 自举驱动”？

PC 上平时接触的 USB 都是 **Host 模式**（电脑去识别鼠标/U盘）。而在手机移植 Linux 时，手机需要把自己的 Type-C 接口工作在 **Peripheral（Device / Gadget）模式**，**自己用软件把自己伪装成一块“USB 网卡 + USB 串口”复合设备**插到电脑上：

- **不需要外接任何扩展坞或串口线**，一根普通 Type-C 数据线就同时提供：
  1. **以太网卡（`usb0`）**：直通 TCP/IP，支持 `ssh`、`scp`、`telnet`、`adb connect :5555`、代理共享上网。
  2. **虚拟串口（`/dev/ttyGS0` ↔ Windows `COM7`）**：即使网络栈全崩、甚至还没挂上 Ubuntu 磁盘，也能在 `initramfs` 阶段直接敲 Root Shell 看 `dmesg` 和 `cmd-db`。
- **关键难点在于“自举”**：这条链路必须完全内建在内核（`=y`）和 `initramfs` 中，在系统还什么都没有的时候自己把自己拉起来。

---

## 2. 硬件依赖链：SM8475 上让 USB 控制器“现身”必须跨过的 5 道关

在现代高通 SM8475（骁龙 8+ Gen 1）上，USB 2.0 并不直接从 SoC 引脚直出到 Type-C 口——先进制程（4nm）的 SoC IO 电压已经降到了 **1.2V（eUSB2）**，无法直接兼容传统 **3.3V USB 2.0** 电平，必须经过一颗外置电平转换中继芯片！

完整的硬件与内核驱动依赖链如下：

```mermaid
flowchart LR
    A["PM8350C / PM8350B<br/>RPMh 稳压器<br/>(vreg_l2b_3p07, vreg_s10b_1p8<br/>pm8350c_gpios 7)"] --> B["i2c5 (994000.i2c)<br/>qcom-geni-i2c"]
    B --> C["NXP PTN3222 @ 0x4f<br/>eUSB2 1.2V <-> USB2 3.3V<br/>中继芯片 (phy-nxp-ptn3222)"]
    C --> D["Qualcomm eUSB2 PHY<br/>(phy-qcom-snps-eusb2)"]
    D --> E["Synopsys DWC3 控制器<br/>a600000.usb (dr_mode=peripheral)"]
    E --> F["Linux UDC 子系统<br/>/sys/class/udc/a600000.usb"]
    F --> G["USB Gadget ConfigFS<br/>RNDIS (usb0) + ACM (ttyGS0)"]
```

### 我们实际踩过并解决的第一道生死关
- **现象**：早期系统启动后 `/sys/class/udc/` 完全是空的，Windows 设备管理器里什么都看不到。
- **根因**：`PTN3222` 中继芯片的复位引脚接在 **`pm8350c_gpios 7`** 上，而整个 `pm8350c` 稳压器组又因为多写了一路 `thor` 实机 `cmd-db` 里不存在的 `ldo1` 导致探测失败 `-ENODEV`；整条依赖链从最左侧断掉，所有下游设备全部永久 `-517`（`-EPROBE_DEFER`）。
- **解决**：
  1. 在 `sm8475-xiaomi-thor.dts` 中删除不存在的 `pm8350c` `ldo1`，让 `pm8350c` 全部电压轨和 GPIO 恢复正常。
  2. 在 `thor-full.config` 中把整条链路的驱动全部编译进内核（`=y`），绝不依赖 `/lib/modules`：
     - `CONFIG_I2C_QCOM_GENI=y`
     - `CONFIG_PHY_NXP_PTN3222=y`（eUSB2 中继器）
     - `CONFIG_PHY_QCOM_SNPS_EUSB2=y`（高通 eUSB2 PHY）
     - `CONFIG_USB_DWC3=y` + `CONFIG_USB_DWC3_QCOM=y` + `CONFIG_USB_DWC3_GADGET=y`
     - `CONFIG_USB_CONFIGFS=y` + `CONFIG_USB_CONFIGFS_RNDIS=y` + `CONFIG_USB_CONFIGFS_ACM=y` + `CONFIG_USB_CONFIGFS_F_FS=y`

一旦这 5 环全部打通，内核启动 1 秒内就会在 `/sys/class/udc/` 出现 **`a600000.usb`**。

---

## 3. 软件层核心：为什么放弃 CDC NCM，改用 RNDIS + ACM + MS OS 描述符？

### 3.1 CDC NCM 在 Windows 下的坑
原始 macOS 移植方案用的是 **CDC NCM + ACM** 复合设备：
- macOS / Linux 原生支持 CDC NCM。
- 但在 **Windows 10/11** 上，将 CDC NCM 与 CDC ACM 打包在同一个 USB 复合设备下时，Windows 的 `usbnem` / 复合设备枚举器经常匹配失败，设备管理器报 **黄色感叹号 / 驱动错误**，根本生成不了网卡。

### 3.2 终极解法：IAD 复合类 + RNDIS + Microsoft OS Descriptor 1.0
通过 Linux 内核的 **USB Gadget ConfigFS**（见 [phone-overlay/usr/local/sbin/thor-usb-gadget](file:///d:/xiaomi_install_ubuntu_copy/phone-overlay/usr/local/sbin/thor-usb-gadget)），我们按 Windows 官方规范精准构造了以下 USB 描述符：

```sh
# 1. 使用 Linux Foundation 标准复合设备 VID/PID + IAD（Interface Association Descriptor）
echo 0x1d6b > "$G/idVendor"
echo 0x0105 > "$G/idProduct"
echo 0x0200 > "$G/bcdUSB"
echo 0xEF   > "$G/bDeviceClass"      # Miscellaneous Device Class
echo 0x02   > "$G/bDeviceSubClass"   # Common Class
echo 0x01   > "$G/bDeviceProtocol"   # Interface Association Descriptor (IAD)

# 2. 创建两个功能：RNDIS 网卡 (usb0) + ACM 串口 (ttyGS0)
mkdir -p "$G/functions/rndis.usb0" "$G/functions/acm.GS0"

# 3. 写入 Microsoft OS 1.0 兼容 ID（让 Windows 自动加载内置 usb8023/rndismp 驱动！）
echo "RNDIS"   > "$G/functions/rndis.usb0/os_desc/interface.rndis/compatible_id"
echo "5162001" > "$G/functions/rndis.usb0/os_desc/interface.rndis/sub_compatible_id"

echo 1         > "$G/os_desc/use"
echo 0xcd      > "$G/os_desc/b_vendor_code"
echo "MSFT100" > "$G/os_desc/qw_sign"

# 4. 绑定到配置 c.1 与 os_desc，最后写入 UDC 正式上电枚举
ln -s "$G/functions/rndis.usb0" "$G/configs/c.1/"
ln -s "$G/functions/acm.GS0"    "$G/configs/c.1/"
ln -s "$G/configs/c.1"          "$G/os_desc/"
echo "$udc" > "$G/UDC"
```

**这段代码的巧妙之处**：
- 当 Windows 插入这台手机时，会先查询字符串索引 `0xEE`，读到签名 **`MSFT100`**，再发厂商控制请求 `0xcd` 获取 Extended Compat ID Descriptor，看到 **`RNDIS` / `5162001`** 后：
  - 接口 0/1 自动绑定 Windows 自带的 **Remote NDIS Compatible Device**（免装任何 `.inf` 驱动！）；
  - 接口 2/3 自动绑定 Windows 自带的 **`usbser.sys`（USB 串行设备 COM7）**！

---

## 4. 零管理员权限联网：APIPA `169.254.42.1/16` 技巧

通常手机 USB 网卡只配 `172.16.42.1/24`，但 Windows 新插上一块没有 DHCP 服务器的网卡时，无法自动获得 `172.16.42.x` 地址，用户不得不以管理员身份手动配置静态 IP。

我们的解法是在 `thor-usb-gadget` 里给手机 `usb0` **同时绑定两个 IP**：

```sh
ip link set "$ifname" up
ip addr replace 172.16.42.1/24 dev "$ifname"    # 兼容 macOS / Linux 脚本
ip addr add    169.254.42.1/16 dev "$ifname"    # Windows 零配置直连！
```

**原理**：Windows 网卡收不到 DHCP 响应时，会自动通过 **RFC 3927 APIPA（链路本地地址）** 给自己分配一个 `169.254.x.x/16` 的地址。因为手机的 `169.254.42.1/16` 与它处于同一个 `/16` 子网，**插上 USB 线后无需任何配置、无需管理员权限，直接 `ssh root@169.254.42.1` 秒连！**

---

## 5. 解决的 3 个隐蔽运行时大坑

就算 USB 枚举成功，在完整启动周期中我们还排掉了 3 个非常隐蔽的断连坑：

### 坑 1：initramfs → Ubuntu `switch_root` 期间如何不断线？
- `initramfs` 的 `/init` 抢在挂载磁盘前先执行 `/thor-usb-gadget start`。
- 执行 `switch_root /newroot /sbin/init` 时，用户态进程被替换，但 **ConfigFS 创建的 USB Gadget 结构体驻留在内核内存中**，不会因切换根文件系统而销毁！
- 切入 Ubuntu 后，`thor-usb-gadget.service` 检测到 `/sys/kernel/config/usb_gadget/thor` 已存在，直接跳过重建，只重新确认 `usb0` 的 `UP` 状态和两个 IP，整条 USB 链路**零断流平滑交接**。

### 坑 2：USB 串口 `COM7` 枚举瞬间 Shell 死亡 & Ubuntu 串口只回显不给提示符
- **initramfs 阶段**：Windows 首次打开/关闭 `COM7` 时会拉低 DTR/RTS 触发 `SIGHUP`，如果直接 `exec sh < /dev/ttyGS0` 会导致 Shell 瞬间退出、串口变哑巴。
  - **修复**：在 `initramfs-rndis.cpio.gz` 中改为 `while` 复活循环，并在每次打开 `/dev/ttyGS0` 时执行 `stty -hupcl` 忽略挂断信号。
- **Ubuntu 阶段**：原 rootfs 的 `/etc/systemd/system/serial-getty@ttyGS0.service.d/autologin.conf` 里误写了 `%t`（runtime dir）而不是 `%I`（实例设备名 `ttyGS0`），导致 `agetty` 启动失败，串口只能回显字符却出不来登录提示符。
  - **修复**：改为 `--autologin root %I $TERM`（见 [autologin.conf](file:///d:/xiaomi_install_ubuntu_copy/phone-overlay/etc/systemd/system/serial-getty@ttyGS0.service.d/autologin.conf)）。

### 坑 3：装完桌面和 NetworkManager 后，USB SSH 突然失联
- 安装 `network-manager` 后，NetworkManager 会把 `usb0` 当成普通有线网卡，不断尝试向电脑发 DHCP 请求；超时失败后就会把 `usb0` **自动 down 掉并清掉 `169.254.42.1`**，直接踢断 SSH！
- **修复**：添加 [phone-overlay/etc/NetworkManager/conf.d/99-unmanaged-usb0.conf](file:///d:/xiaomi_install_ubuntu_copy/phone-overlay/etc/NetworkManager/conf.d/99-unmanaged-usb0.conf)：
  ```ini
  [keyfile]
  unmanaged-devices=interface-name:usb0
  ```
  让 NetworkManager 只管 WiFi（`wlp1s0`），彻底放手 `usb0`。

---

## 6. ADB 通道是如何叠加在 USB 网卡上的？

虽然内核已打开 `CONFIG_USB_CONFIGFS_F_FS=y`（支持原生 USB FunctionFS ADB），但为了不破坏已经完美免驱的 `RNDIS + ACM` 复合 USB 描述符，我们在 Ubuntu 中把 `adbd` 配置为 **TCP 5555 模式**（见 [thor-adbd.service](file:///d:/xiaomi_install_ubuntu_copy/phone-overlay/etc/systemd/system/thor-adbd.service)）：

```ini
Environment=ADB_TCP_PORT=5555
Environment=ADBD_PORT=5555
ExecStart=/usr/sbin/adbd
```

Windows 侧直接通过 USB 网卡走高速 TCP 连接（并将 Windows `~/.android/adbkey.pub` 预置到手机授权目录）：

```powershell
adb connect 169.254.42.1:5555
adb -s 169.254.42.1:5555 shell
```

这样一根 USB 线同时拥有 **SSH + ADB + COM7 串口 + 2323 应急 Telnet** 四条通道，互不冲突。
