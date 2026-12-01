# 06. 5G 蜂窝基带与手机流量（Snapdragon X65 + IPA v5.1 + QMAPv5）点亮全记录

> 本文完整记录 **Xiaomi 12S Ultra（`thor`，Qualcomm SM8475 / 骁龙 8+ Gen 1）** 在主线 Linux `7.2.10` + 原生 Ubuntu 26.04 上，如何从零排查并打通内置 **Snapdragon X65 5G 基带（MPSS）+ Qualcomm IPA v5.1 硬件加速器 + RmNet QMAPv5 硬件聚合 + RMTFS/TQFTPSERV/ModemManager/NetworkManager** 全栈链路，最终实现开机零干预自动注册 **5G NR SA（`n41` 100MHz）**、IPv4/IPv6 双栈联网、WiFi/5G 自动无缝切换以及实测室内 **103.4 Mbps / 34.9 ms 零丢包** 的完整排坑与实现细节。

---

## 1. 手机 5G 基带在主线 Linux 下的完整架构

高通 SM8475（骁龙 8+ Gen 1）内置 **Snapdragon X65 5G 基带处理器（MPSS，Modem Processor SubSystem）** 与 **IPA v5.1（IP Accelerator）** 硬件数据面引擎。与传统 USB 外挂上网卡不同，SoC 内部基带在主线 Linux 中采用 **控制面与数据面彻底分离** 的架构：

```mermaid
flowchart LR
    subgraph Hardware["硬件与 UFS 持久化存储"]
        SIM["SIM 卡槽 (UIM1)<br/>中国广电 46015 / 移动 / 联通 / 电信"]
        EFS["UFS EFS 分区<br/>modemst1 / modemst2 / fsg / fsc<br/>(IMEI / NV / 射频校准)"]
        MBN["原厂 modem_b 分区提取<br/>/lib/firmware/.../modem_pr/<br/>(53 MB 运营商 MBN 与 .so)"]
    end

    subgraph Subsys["高通协处理器与内核子系统"]
        MPSS["MPSS 5G 基带 (Snapdragon X65)<br/>remoteproc3 (qcom,sm8450-mpss-pas)<br/>firmware: modem.mbn"]
        RMTMEM["共享内存驱动<br/>qcom_rmtfs_mem (/dev/qcom_rmtfs_mem1)<br/>0xf8700000 (2.5 MB)"]
        PDM["内核内建 PD-Mapper & QRTR NS<br/>qcom_pd_mapper (Service 64)<br/>net/qrtr/ns.c"]
        IPA["Qualcomm IPA v5.1 硬件引擎<br/>3f40000.ipa (ipa_fws.mbn)<br/>物理原始网卡: rmnet_ipa0"]
        RMNET["内核 RmNet MAP 驱动 (CONFIG_RMNET=y)<br/>虚拟多路复用网卡: qmapmux0.0@rmnet_ipa0<br/>QMAPv5 聚合 + 硬件校验和卸载 + fq_codel"]
    end

    subgraph Userspace["Ubuntu 26.04 用户态服务栈"]
        RMTFS["rmtfs (-r -P -s)<br/>远程 EFS 文件系统 + 自动拉起基带"]
        TFTP["tqftpserv<br/>QRTR TFTP 按需分发 MBN/.so"]
        MM["ModemManager 1.25.95<br/>(qcom-soc 插件, AF_QIPCRTR)"]
        NM["NetworkManager<br/>(5G-Cellular 双栈路由/DNS)"]
        UI["桌面触屏工具 thor-5g-ui<br/>(Polkit 免密控制)"]
    end

    SIM --> MPSS
    EFS <--> RMTFS
    RMTFS <--> RMTMEM
    RMTMEM <-->|"DMA 扇区读写"| MPSS
    MBN --> TFTP
    TFTP -->|"QRTR Service 4096 (TFTP)"| MPSS
    PDM <-->|"保护域映射 msm/modem/root_pd"| MPSS
    MPSS <-->|"控制面: QMI over QRTR (qrtr://0)"| MM
    MM <-->|"D-Bus"| NM
    UI <-->|"nmcli / mmcli"| NM
    UI <-->|"mmcli"| MM
    MPSS <-->|"数据面: GSI/DMA 高速硬件通道"| IPA
    IPA <-->|"8KB RX 聚合帧 (QMAPv5)"| RMNET
    RMNET -->|"IPv4 + IPv6 默认路由 (metric 700)"| NM
```

### 开机自举时序（为什么启动顺序极其关键）

在原生 Ubuntu 启动过程中，由于 `initramfs` 阶段不携带上百 MB 的基带固件，整个 5G 基带链路必须按严格依赖顺序拉起：

```mermaid
sequenceDiagram
    participant K as Linux 7.2.10 内核 (initramfs)
    participant H as thor-hw-bringup.service
    participant T as tqftpserv.service
    participant R as rmtfs.service (-r -P -s)
    participant I as 3f40000.ipa (IPA v5.1)
    participant M as remoteproc3 (MPSS 基带)
    participant MM as ModemManager + NetworkManager

    K->>K: 0.37s 注册 /dev/qcom_rmtfs_mem1 与 remoteproc3 (offline)
    K->>I: 0.379s 早期 ipa_probe() 请求 ipa_fws.mbn -> -ENOENT (无 rootfs，正常退出)
    Note over K,H: switch_root 挂载 Ubuntu userdata 根文件系统 (/lib/firmware 就绪)
    H->>I: 写入 3f40000.ipa -> /sys/bus/platform/drivers/ipa/bind
    I->>I: TrustZone PAS 15 鉴权加载 ipa_fws.mbn -> IPA setup completed
    T->>T: 注册 QRTR Service 4096 (TFTP)，映射 /lib/firmware/.../thor/
    R->>R: 打开 /dev/qcom_rmtfs_mem1 与 GPT 分区 modemst1/modemst2/fsg/fsc
    R->>R: 注册 QRTR RMTFS 服务
    R->>M: -s 参数自动匹配 -mpss-pas 并写入 "start" 到 remoteproc3/state
    M->>R: 通过 QRTR 读取 EFS (IMEI / NV / 射频校准)
    M->>T: 通过 QRTR TFTP 按需拉取 modem_pr MBN / 动态库
    M->>I: SMP2P + IPA QMI 握手 -> 注册网卡 rmnet_ipa0
    MM->>M: 扫描到 qrtr://0 (QMI) + rmnet_ipa0 (net)，创建 qcom-soc modem0
    M->>MM: 读取 USIM (46015 中国广电)，附着 5G NR SA (nr5g-41 100MHz)
    MM->>RMNET: 通过 QMI WDA 协商 QMAPv5 + Netlink 创建 qmapmux0.0
    NM->>NM: 自动激活 5G-Cellular，下发 IPv4 + IPv6 地址/路由/DNS
```

---

## 2. 逐层排查与根因定位

接手时，手机的 GPU/OLED、WiFi、触屏、电池充电、USB OTG 均已就绪，但插上 SIM 卡后系统内既无蜂窝网卡也无 ModemManager 设备。我们按 **设备树 → 内核驱动 → 固件与分区 → 用户态服务 → 射频与吞吐** 五个层级逐一排查，确认所有事实如下：

### 2.1 设备树与原厂内存布局核对（100% 吻合，无需改 DTB）

首先将 [output/sm8475-xiaomi-thor.dts](../output/sm8475-xiaomi-thor.dts)、主线 `sm8450.dtsi` 与本机原厂反编译设备树 [handoff/src/fdt/thor.dts](../handoff/src/fdt/thor.dts) 逐项比对：

| 内存区域 / 节点 | 原厂 `thor.dts` | 本机 `sm8475-xiaomi-thor.dts` + `sm8450.dtsi` | 核对结论 |
| --- | --- | --- | --- |
| `ipa_fw_mem` | `0x8b900000`, size `0x10000` | `0x8b900000`, size `0x10000` | 完全一致 |
| `ipa_gsi_mem` | `0x8b910000`, size `0xa000` | `0x8b910000`, size `0xa000` | 完全一致 |
| `mpss_mem` | `0x8bc00000`, size `0x13200000` | `0x8bc00000`, size `0x13200000` | 完全一致 |
| `rmtfs_mem` | 动态分配（size `0x280000`, client-id `1`） | `0xf8700000`, size `0x280000`, `qcom,client-id = <1>`, `QCOM_SCM_VMID_MSS_MSA` | 位于原厂可用内存段 `0xf4600000..0x100000000` 内，无冲突 |
| `&ipa` | `pas-ids = <15>`, `ipa_fws`, `ipa_gsi_mem` | `qcom,gsi-loader = "self"`, `memory-region = <&ipa_gsi_mem>`, `ipa_fws.mbn`, `status = "okay"` | 完全一致 |
| `&remoteproc_mpss` | `qcom,sm8450-mpss-pas` | `firmware-name = "qcom/sm8475/xiaomi/thor/modem.mbn"`, `status = "okay"` | 完全一致 |

实机 `/proc/device-tree/reserved-memory/memory@f8700000`、`3f40000.ipa`、`/sys/class/remoteproc/remoteproc3`（`modem`）均已存在于当前 `vendor_boot-full-drm.img` 的 DTB 中，因此**本次修复无需改动设备树，只需更新内核镜像与用户态**。

### 2.2 内核内建能力核查（发现 3 个关键 `=m` 缺失 + 1 个隐藏依赖陷阱）

由于本移植架构不部署 `/lib/modules`，所有需要的驱动必须编译为 `=y` 内建。检查实机 `/proc/config.gz` 发现：

1. **已内建且无需重复造轮子的部分**：
   - `CONFIG_QCOM_Q6V5_PAS=y`：SM8475 的 MPSS 走 PAS 通道（而非旧平台的 `qcom_q6v5_mss`），`remoteproc3` 已注册就绪；
   - `CONFIG_QRTR=y`、`CONFIG_QRTR_SMD=y`：且 Linux 7.2.10 已将 `net/qrtr/ns.c`（QRTR Name Service）编入内核；
   - `CONFIG_QCOM_PD_MAPPER=y`：核查内核源码 `drivers/soc/qcom/qcom_pd_mapper.c`，确认 `qcom,sm8475` 映射至 `sm8350_domains`，已包含 `mpss_root_pd_gps`（`msm/modem/root_pd`，`instance_id = 180`，服务 `gps/gps_service`），与本机 `modem_b` 分区中 `modemr.jsn` **完全一致**。因此**不要**安装用户态 `protection-domain-mapper`（避免和内核 PD-Mapper 抢占 QRTR Service 64/66）。
2. **缺失导致基带彻底不可用的 `=m` 驱动**：
   - `CONFIG_QCOM_IPA=m` → 实机 `3f40000.ipa` 无驱动绑定，导致 `qnoc-sm8450` 多个 interconnect 的 `sync_state()` 永远卡在 `pending due to 3f40000.ipa`，且无 `rmnet_ipa0` 网卡；
   - `CONFIG_RMNET=m` → 缺少 QMAP/QMAPv5 多路复用与硬件校验和卸载驱动，无法建立 `qmapmux0.0` 数据通道；
   - `CONFIG_QCOM_RMTFS_MEM=m` → `/dev/qcom_rmtfs_mem1` 不存在，`rmtfs` 启动时直接报错退出：
     ```text
     failed to open /dev/qcom_rmtfs_mem1: No such file or directory
     falling back to uio access
     failed to open /dev/qcom_rmtfs_uio1: No such file or directory
     falling back to /dev/mem access
     failed to mmap: Invalid argument
     ```
   - `CONFIG_QRTR_TUN=m`、`CONFIG_RPMSG_CHAR=m`、`CONFIG_RPMSG_CTRL=m`、`CONFIG_WWAN=m`。
3. **编译时发现的 Kconfig 隐藏依赖陷阱**：
   - 首次将 `CONFIG_WWAN=y` 写入配置片段并执行 `olddefconfig` 后，校验脚本捕获到 `CONFIG_WWAN` 被静默降级回了 `=m`；
   - 查看 `drivers/net/wwan/Kconfig` 发现：`config WWAN` 声明了 `depends on GNSS || GNSS = n`，而 arm64 `defconfig` 默认 `CONFIG_GNSS=m`，导致 `WWAN` 上限被锁死为 `=m`；
   - 补加 `CONFIG_GNSS=y` 后，所有蜂窝与 GNSS 核心选项全部成功内建为 `=y`。

### 2.3 IPA 早期探测失败与手动重绑机理

通过阅读 `drivers/net/ipa/ipa_main.c`（第 586–916 行）确认：
- 当设备树配置 `qcom,gsi-loader = "self"` 时，`ipa_probe()` 在内核启动 `0.379s` 执行，立刻同步调用 `ipa_firmware_load()` → `request_firmware(&fw, "qcom/sm8475/xiaomi/thor/ipa_fws.mbn", dev)`；
- 此时系统仍在 `initramfs` 中，`/lib/firmware` 尚未挂载，`request_firmware()` 返回 `-ENOENT (-2)`，`ipa_probe()` 优雅回滚并注销探测；
- 这与 `ath11k_pci`（WiFi）的原理完全一致：待 Ubuntu 挂载根文件系统后，必须在 `thor-hw-bringup` 中显式执行：
  ```sh
  echo 3f40000.ipa > /sys/bus/platform/drivers/ipa/bind
  ```
  即可顺利通过 TrustZone（`IPA_PAS_ID = 15`）鉴权加载 `ipa_fws.mbn`，打印 `IPA driver setup completed successfully`。

### 2.4 固件补齐与 `tqftpserv` / `rmtfs` 内部行为验证

1. **原厂 `modem_b` 分区隐藏着 5G 运营商核心文件**：
   - 检查实机 `/lib/firmware/qcom/sm8475/xiaomi/thor/`，此前仅有 `modem.mdt` + `modem.b00..b31` 与 `ipa_fws.mdt` + `ipa_fws.b00..b04`，**完全缺失 `modem_pr/` 与 `*.jsn`**；
   - 只读挂载 `/dev/disk/by-partlabel/modem_b`（VFAT）发现 `/image/` 下包含：
     - 7 个保护域描述文件：`adspr.jsn`、`adspua.jsn`、`battmgr.jsn`、`cdspr.jsn`、`modemr.jsn`、`slpir.jsn`、`slpius.jsn`；
     - **`modem_pr/`（53 MB）**：包含 `mcfg/configs/mcfg_hw/`、`mcfg/configs/mcfg_sw/`（运营商 VoLTE/5G MBN 配置）及 `so/*.mbn`（基带按需动态加载模块）。
   - 通过 `strings /usr/bin/tqftpserv` 核实：`tqftpserv` 会扫描 `/sys/class/remoteproc` 定位固件目录 `/lib/firmware/qcom/sm8475/xiaomi/thor/`，并将基带请求的 `/readonly/firmware/image/...` 自动映射到该目录。因此将 `modem_pr/` 与 `*.jsn` 完整复制到 `/lib/firmware/qcom/sm8475/xiaomi/thor/` 后，`tqftpserv` 即可无缝响应基带请求。
2. **`rmtfs -r -P -s` 内部机制验证**：
   - 通过 `strings -n 3 /usr/bin/rmtfs` 核实 Ubuntu 26.04 自带的 `rmtfs 1.1.1-2` 行为：
     - `-r`：直接读写真实物理存储分区；
     - `-P`：自动按 `/dev/disk/by-partlabel` 解析 GPT 分区名，原生匹配 `modemst1`、`modemst2`、`fsg`、`fsc`；
     - `-s`：在自身 QRTR 服务注册完成后，遍历 `/sys/class/remoteproc/` 找到兼容属性含 `-mpss-pas` 的节点（即 `remoteproc3`）并**自动写入 `start` 启动基带**（停止服务时同步写 `stop`）。
   - 因此只需保证 `rmtfs.service` 在 `thor-hw-bringup.service`（IPA 绑定完毕）和 `tqftpserv.service` 之后启动，基带就会按“IPA 就绪 → TFTP 就绪 → RMTFS 就绪 → MPSS 启动”的零竞态顺序自动拉起。

---

## 3. 完整修复方案与改动清单

### 3.1 内核配置与编译刷写

在 [output/thor-full.config](../output/thor-full.config) 末尾追加 5G 蜂窝与网络队列配置：

```ini
# === 5G Cellular Modem (Qualcomm X65 MPSS + IPA v5.1 + RmNet QMAPv5 + RMTFS) ===
CONFIG_QCOM_IPA=y
CONFIG_RMNET=y
CONFIG_QCOM_RMTFS_MEM=y
CONFIG_QRTR_TUN=y
CONFIG_RPMSG_CHAR=y
CONFIG_RPMSG_CTRL=y
CONFIG_GNSS=y
CONFIG_WWAN=y
CONFIG_IPV6_ROUTER_PREF=y
CONFIG_IPV6_ROUTE_INFO=y
CONFIG_NET_SCH_FQ_CODEL=y
```

> 说明：`CONFIG_IPV6_ROUTER_PREF=y` 与 `CONFIG_IPV6_ROUTE_INFO=y` 确保中国四大运营商 5G IPv6 网络的路由器通告（RA）与路由信息完整生效；`CONFIG_NET_SCH_FQ_CODEL=y` 为 `rmnet_ipa0` / `qmapmux0.0` 提供低延迟抗缓冲区膨胀队列调度。

在 macOS 上使用 Android NDK r30 Clang 增量编译内核（保留全部既有 GPU/OLED/触屏/WiFi/OTG 补丁），打包镜像并严格锁定 Slot B 刷入（旧版 OTG 内核备份为 `output/boot-full-otg-backup.img`）：

```bash
fastboot flash boot_b output/boot-full.img
fastboot set_active b
fastboot reboot
```

| 镜像文件 | 大小 | SHA-256 | 说明 |
| --- | --- | --- | --- |
| `output/boot-full.img` | 73,490,432 B | `241d9e92f8529108223834655bc154537ca05ad71d63c1fd2b37c08aaa46a08e` | 新版内核（`7.2.10-thor #2`，全内建 OTG + 5G IPA/RmNet/RMTFS） |
| `output/boot-full-otg-backup.img` | 73,150,464 B | `a2d27dc1284b4d357d82b79d30bb8362a5ffedee19217a3848fd74a6e249af43` | 升级前 OTG 内核备份（随时可回退） |

### 3.2 手机固件补齐与 EFS 安全备份

在手机上只读挂载 `modem_b` 复制 `modem_pr` 与 `*.jsn`，并在首次启动基带前备份 EFS 分区（25 MB）：

```bash
mkdir -p /tmp/mnt_modem /root/efs-backup
mount -o ro /dev/disk/by-partlabel/modem_b /tmp/mnt_modem
cp -a /tmp/mnt_modem/image/modem_pr /lib/firmware/qcom/sm8475/xiaomi/thor/
cp -a /tmp/mnt_modem/image/*.jsn /lib/firmware/qcom/sm8475/xiaomi/thor/
umount /tmp/mnt_modem && rmdir /tmp/mnt_modem

for p in modemst1 modemst2 fsg fsc; do
    dd if="/dev/disk/by-partlabel/${p}" of="/root/efs-backup/${p}.bin" bs=1M status=none
done
```

### 3.3 用户态软件包与系统服务编排

1. **安装 Ubuntu 26.04 原生蜂窝栈**：
   ```bash
   apt-get install -y --no-install-recommends \
       rmtfs tqftpserv qrtr-tools modemmanager libqmi-utils mobile-broadband-provider-info
   ```
   （已同步写入 [scripts/provision-phone.sh](../scripts/provision-phone.sh)，重刷时自动安装并提取 `modem_pr`。）

2. **更新 [phone-overlay/usr/local/sbin/thor-hw-bringup](../phone-overlay/usr/local/sbin/thor-hw-bringup)**：
   在启动 `adsp`/`cdsp` 与绑定 `ath11k_pci` 之后，新增绑定 `3f40000.ipa`：
   ```sh
   if [ -e /sys/bus/platform/devices/3f40000.ipa ] && [ ! -e /sys/bus/platform/devices/3f40000.ipa/driver ]; then
       echo 3f40000.ipa > /sys/bus/platform/drivers/ipa/bind 2>/dev/null || true
   fi
   ```

3. **更新 [phone-overlay/etc/systemd/system/thor-hw-bringup.service](../phone-overlay/etc/systemd/system/thor-hw-bringup.service)**：
   将顺序声明为 `Before=rmtfs.service NetworkManager.service`。

4. **新增 [phone-overlay/etc/systemd/system/rmtfs.service.d/10-thor-order.conf](../phone-overlay/etc/systemd/system/rmtfs.service.d/10-thor-order.conf)**：
   ```ini
   [Unit]
   After=thor-hw-bringup.service tqftpserv.service
   Wants=thor-hw-bringup.service tqftpserv.service
   ```

5. **配置 NetworkManager 自动连接**：
   ```bash
   nmcli con add type gsm ifname "*" con-name "5G-Cellular" apn cbnet connection.autoconnect yes
   ```
   NetworkManager 默认将 WiFi 路由 metric 设为 `600`、蜂窝移动数据 metric 设为 `700`，自动实现“连 WiFi 优先走 WiFi，断 WiFi 或出门无缝切 5G”。

6. **Polkit 权限与桌面触屏管理工具**：
   - 更新 [phone-overlay/etc/polkit-1/rules.d/50-thor-nm.rules](../phone-overlay/etc/polkit-1/rules.d/50-thor-nm.rules)，同时对 `ubuntu` 放行 `org.freedesktop.NetworkManager.*` 与 `org.freedesktop.ModemManager1.*` 免密操作；
   - 新增 GTK3 触屏应用 [phone-overlay/usr/local/bin/thor-5g-ui](../phone-overlay/usr/local/bin/thor-5g-ui) 及桌面入口 [phone-overlay/home/ubuntu/Desktop/5G.desktop](../phone-overlay/home/ubuntu/Desktop/5G.desktop)（桌面图标 **`5G 移动数据`**），支持查看运营商/制式/信号/IPv4/IPv6、开关 5G 流量、切换 `4G/5G（优先 5G）` 或 `仅 5G SA`、以及换卡一键切换 `cbnet`/`cmnet`/`3gnet`/`ctnet` APN。

---

## 4. 调试中踩过的两个真实坑与解决过程

### 坑 1：`nmcli con add` + 立刻 `nmcli con up` 引发 ModemManager 1.25.95 竞态崩溃
- **现象**：首次执行 `nmcli con add ... autoconnect yes` 紧接着在下一行执行 `nmcli con up "5G-Cellular"` 时，报错 `The base network connection was interrupted`，日志中 `ModemManager` 出现 `status=11/SEGV`。
- **根因**：`nmcli con add ... autoconnect yes` 在 `22:40:06.034` 已经立即触发了自动拨号并正在创建 `qmapmux0.0`，48ms 后 `nmcli con up` 又强行打断正在建立的 QMAP 多路复用会话（`disconnecting for new activation request`），触发了 ModemManager 1.25.95 在 QMAP mux 快速取消重连时的空指针缺陷。
- **验证与规避**：systemd 自动拉起 ModemManager 后，凭借 `autoconnect yes` 自动单次完成拨号并稳定连接；在 `thor-5g-ui` 修改 APN 时也改为先 `down` 再 `up` 避免竞态。

### 坑 2：首次测速仅 `800 kB/s`（~6.4 Mbps），远低于 5G 应有水平
- **现象**：首次连通后用 `curl` 测速仅 ~800 kB/s。
- **排查**：
  1. 执行 `qmicli -d qrtr://0 --nas-get-rf-band-info` 与 `--nas-get-signal-info`，发现基带当时因室内信号波动回落到了极弱的 4G LTE（`eutran-39`，RSRP `-112 dBm`，SNR `-0.2 dB`）；
  2. 同时确认原厂商用 MBN `Volte_OpenMkt-Commercial-CBN` 已正确激活（`qmicli --pdc-list-configs=software`），且 `qmapmux0.0` 已成功启用 `INGRESS_DEAGGREGATION`、`INGRESS_MAP_CKSUMV5`、`EGRESS_MAP_CKSUMV5`；
  3. 切换回 5G NR SA 后，基带立即驻留 **`nr5g-41`（n41 2.6GHz，100 MHz 带宽，`RSRP -98 dBm / SNR 6.5 dB`）**，再恢复为 `allowed: 4g, 5g; preferred: 5g` 后持续稳定保持在 5G NR SA；
  4. 单线程测速因 QQ CDN 单连接限速仅 ~3.17 MB/s，改用 8 线程并发后吞吐瞬间飙升至 **103.4 Mbps（12.92 MB/s）**，且 `rmnet_ipa0` 硬件聚合稳定工作在 **4.71 包/帧**（平均 ~7 KB/帧，贴近 `ipa_data-v5.1.c` 的 8192 字节 RX 缓冲上限），全程 **0 丢包、0 错误、0 TCP 重传**，证实 IPA v5.1 + QMAPv5 数据面硬件卸载全速正常。

---

## 5. 真机验证记录

### 5.1 冷重启零干预全自动拉起验证
执行 `reboot` 后不到 40 秒，系统自动达到如下状态：

```text
=== Kernel ===
Linux thor 7.2.10-thor #2 SMP PREEMPT Tue Dec  1 22:32:54 CST 2026 aarch64 GNU/Linux

=== Systemd Services ===
thor-hw-bringup : active
tqftpserv       : active
rmtfs           : active
ModemManager    : active
NetworkManager  : active

=== Remoteproc & IPA ===
remoteproc1: adsp  -> running
remoteproc2: cdsp  -> running
remoteproc3: modem -> running
3f40000.ipa/driver -> ../../../../bus/platform/drivers/ipa

=== NetworkManager & Interface ===
qrtr0        gsm   connected   5G-Cellular
4: rmnet_ipa0: <UP,LOWER_UP> mtu 1500 qdisc fq_codel
5: qmapmux0.0@rmnet_ipa0: <UP,LOWER_UP> mtu 1496 qdisc fq_codel
    inet  10.35.144.211/29
    inet6 240a:42c6:1801:6f58:c8bb:b311:810e:f659/64

=== ModemManager & RF Band ===
operator : CHINA BROADNET (46015)
state    : connected (5gnr)
modes    : allowed: 4g, 5g; preferred: 5g
band     : nr5g-41 (channel 504990), bandwidth: 5gnr-100 (100 MHz)
```

### 5.2 断开 WiFi 纯 5G 闭环验证
主动执行 `nmcli dev disconnect wlp1s0` 断开 WiFi，不指定任何 `-I` 网卡参数，直接走系统默认路由与 DNS：

```text
=== Default IPv4 route (5G only) ===
default via 10.35.144.212 dev qmapmux0.0 proto static metric 700

=== /etc/resolv.conf (5G only) ===
nameserver 2409:8080:2000:3::1
nameserver 2409:8080:2000:3::2
nameserver 43.239.172.1

=== ping -c 3 www.baidu.com ===
PING www.baidu.com (2409:8c54:870:187:0:ff:b0d9:bb1c) 56 data bytes
64 bytes from 2409:8c54:870:187:0:ff:b0d9:bb1c: icmp_seq=1 ttl=51 time=34.9 ms
64 bytes from 2409:8c54:870:187:0:ff:b0d9:bb1c: icmp_seq=2 ttl=51 time=39.6 ms
64 bytes from 2409:8c54:870:187:0:ff:b0d9:bb1c: icmp_seq=3 ttl=51 time=43.4 ms
3 packets transmitted, 3 received, 0% packet loss, rtt min/avg/max = 34.9/39.3/43.4 ms

=== curl -4 https://myip.ipip.net ===
当前 IP：223.160.229.195  来自于：中国 广东   移动
```

### 5.3 5G NR SA 吞吐与链路质量实测
- **测试环境**：室内桌面，`nr5g-41` 100 MHz，RSRP `-98 dBm`，SNR `6.5 dB`；
- **8 线程下行吞吐**：8.06 秒下载 `104.14 MB`，平均 **`12.92 MB/s`（`103.4 Mbps`）**；
- **硬件聚合与误码统计**：
  - `rmnet_ipa0` 接收帧数与 `qmapmux0.0` 解聚合包数比值为 **`4.71 包/帧`**；
  - `RX errors = 0`、`RX dropped = 0`、`TX errors = 0`、`TCP RetransSegs 增量 = 0`、`InCsumErrors = 0`。

---

## 6. 日常使用、换卡与排障速查

| 场景 | 操作方式 / 命令 |
| --- | --- |
| **桌面触屏管理** | 双击桌面 **`5G 移动数据`**（`/usr/local/bin/thor-5g-ui`），可开关流量、切换 `4G/5G（优先 5G）` / `仅 5G SA` 及一键切换运营商 APN |
| **查看 5G 注册与信号** | `mmcli -m 0` |
| **查看实时 5G 频段/带宽/RSRP/SNR** | `qmicli -d qrtr://0 --nas-get-rf-band-info` 与 `qmicli -d qrtr://0 --nas-get-signal-info` |
| **查看当前激活运营商 MBN** | `qmicli -d qrtr://0 --pdc-list-configs=software \| head -n 20` |
| **命令行开关流量** | `nmcli con up 5G-Cellular` / `nmcli con down 5G-Cellular` |
| **更换其他运营商 SIM 卡** | 广电 `cbnet` / 移动 `cmnet` / 联通 `3gnet` / 电信 `ctnet`：<br>`nmcli con mod 5G-Cellular gsm.apn <APN> && nmcli con down 5G-Cellular && nmcli con up 5G-Cellular` |
| **排查基带未启动** | 检查 `systemctl status thor-hw-bringup tqftpserv rmtfs ModemManager`、`cat /sys/class/remoteproc/remoteproc3/state`、`ls -l /sys/bus/platform/devices/3f40000.ipa/driver`、`qrtr-lookup` |
| **紧急回退内核** | Fastboot 下刷回备份：`fastboot flash boot_b output/boot-full-otg-backup.img && fastboot set_active b && fastboot reboot` |
