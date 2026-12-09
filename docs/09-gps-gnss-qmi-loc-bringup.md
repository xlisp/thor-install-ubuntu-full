# 09. GPS / GNSS 卫星定位（QMI LOC + AFW 鉴权 + GeoClue）点亮记录

> 本文完整记录 **Xiaomi 12S Ultra（`thor`，Qualcomm SM8475 / 骁龙 8+ Gen 1）** 在主线 Linux `7.2.10` + 原生 Ubuntu 26.04（Phosh）上，如何定位并修复高通基带内置 GNSS 引擎报 `QMI protocol error (46): 'GeneralError'` 无法启动的根因，通过补丁重编 `libqmi` 与 `ModemManager` 打通 **QMI LOC 多星座（GPS / GLONASS / Galileo）NMEA 定位数据流** 与 **GeoClue 桌面端到端按需定位**。

---

## 1. 全链路架构总览

高通 SM8475 的卫星定位由 Snapdragon X65 基带（MPSS）内置的 GNSS 引擎提供，**不通过独立的 `/dev/gnss*` 字符设备**，而是运行在 QRTR 总线的 **QMI LOC（Location Service v2，Service ID `16`）** 之上。

```mermaid
flowchart LR
    MPSS["Snapdragon X65 MPSS 基带<br/>QRTR Service 16 (Location / PDS v2)<br/>Node 0 / Port 92"]
    PROXY["qmi-proxy + libqmi 1.38.0-1thor1<br/>QMI_LOC_REG_EVENTS (0x0021)<br/>TLV 0x10='MM', TLV 0x11=AFW(1)"]
    MM["ModemManager 1.25.95-1ubuntu1thor2<br/>先 Register Events (AFW) 再 LOC Start<br/>支持 NMEA 与 Position Report 回退"]
    GC["geoclue.service<br/>Phosh 隐私定位开关<br/>org.gnome.system.location enabled=true"]
    APP["应用层<br/>浏览器 / 地图 / mmcli"]

    MPSS <-->|"QRTR / QMI LOC"| PROXY
    PROXY <-->|"libqmi-glib5"| MM
    MM <-->|"D-Bus Modem.Location"| GC
    GC <-->|"D-Bus GeoClue2"| APP
    MM -.->|"命令行调试"| APP
```

---

## 2. 故障现象与根因排查

### 2.1 初始现象

在已完成 5G 基带点亮（[06-5g-cellular-modem-bringup.md](06-5g-cellular-modem-bringup.md)）的实机上检查定位状态：
- `qrtr-lookup` 可见 `Service 16 (Location service ~ PDS v2)` 已在 `Node 0, Port 92` 正常注册；
- `mmcli -m 0 --location-status` 已识别到基带支持 `3gpp-lac-ci, gps-raw, gps-nmea, agps-msa, agps-msb`，但默认仅启用了 `3gpp-lac-ci`（基站信息）；
- 手动执行 `mmcli -m 0 --location-enable-gps-raw` / `--location-enable-gps-nmea` 或 `qmicli -p -d qrtr://0 --loc-start` 均直接失败：

```text
error: couldn't setup location gathering: 'GDBus.Error:org.freedesktop.ModemManager1.Error.MobileEquipment.PhoneFailure:
QMI protocol error: Couldn't enable location 'gps-nmea' gathering:
Couldn't start GPS engine: QMI protocol error (46): 'GeneralError''
```

### 2.2 抓包定位根因

通过 `qmicli -v -p -d qrtr://0 --loc-start` 查看原始 QMI 交互报文：
1. 发送 `QMI_LOC_START (0x0022)` 后，基带立即返回 `FAILURE: GeneralError (0x002E / 46)`；
2. 紧接着收到一条 `Position Report (0x0024)` indication，其 `Session Status (0x01)` 为 `07:00:00:00`（`7` = `eQMI_LOC_SESS_STATUS_ENGINE_LOCKED_V02`；顺带发现 `libqmi` 头文件中将该枚举值误写为 `6`，导致翻译为 `(null)`）；
3. 排查 `engine-lock`：查询 `qmicli -p -d qrtr://0 --loc-get-engine-lock` 为 `mt`（仅锁 Mobile Terminated），临时设为 `none` 后 `--loc-start` **依然返回 `GeneralError (46)`**，排除引擎锁原因。

### 2.3 根本原因：高通新基带的 AFW 客户端身份门控

现代高通平台（SM8350 / SM8450 / SM8475 / SM7635 等）的基带 GNSS 固件对定位请求实施了客户端身份校验：
- 仅允许已注册为 **Android Framework（`AFW`，Application Framework）** 类型的客户端启动卫星定位；未声明类型的客户端默认被视为非框架客户端（`NFW`），直接拒绝 `QMI_LOC_START` 并返回 `GeneralError (46)`；
- 原始 `ModemManager 1.25.95` 存在两个问题：
  1. **调用顺序相反**：先发 `QMI_LOC_START (0x0022)`，成功后再发 `QMI_LOC_REG_EVENTS (0x0021)`，基带在 `START` 时尚未收到客户端身份声明；
  2. **缺少扩展 TLV**：Ubuntu 26.04 官方 `libqmi 1.38.0-1` 的 `QmiMessageLocRegisterEventsInput` 仅包含 `event_registration_mask (0x01)`，未建模高通 `qmiLocRegEventsReqMsgT_v02` 的客户端识别 TLV：
     - `TLV 0x10`：`Client String ID`（最多 4 字符，如 `"MM"` / `"MHAL"`）
     - `TLV 0x11`：`Client Type`（`uint32` 枚举：`1 = AFW`，`2 = NFW`，`3 = PRIVILEGED`）
     - `TLV 0x12`：`Enable Positioning Request Notification`（`boolean`）

### 2.4 QRTR 原始报文验证硬件通路

在修改系统软件包之前，通过 Python `socket(AF_QIPCRTR=42)` 直接向 `Node 0, Port 92` 发送带 `TLV 0x10 = "MHAL"`、`TLV 0x11 = 1 (AFW)` 的 `QMI_LOC_REG_EVENTS (0x0021)`，再发送 `QMI_LOC_SET_NMEA_TYPES (0x003E)` 与 `QMI_LOC_START (0x0022)`：
- `REG_EVENTS`、`SET_NMEA_TYPES`、`LOC_START`、`LOC_STOP` 全部返回 `00000000`（`SUCCESS`）；
- 8 秒内立即收到 **39 条 NMEA 句子**（`$GPGGA`、`$GPRMC`、`$GPGSA`、`$GPGSV`、`$GPVTG`）、7 条 `SV_INFO` 与 8 条 `POS_REPORT`，**确认 SM8475 基带 GNSS 硬件、固件与 QRTR 通路均完好，无需修改内核驱动**。

---

## 3. 补丁与打包修复方案

所有补丁均已归档至 [../output/patches/](../output/patches/)，并在手机本机以标准 Debian/Ubuntu 源码包方式编译为 `.deb` 安装（编译产物备份于手机 `/home/ubuntu/thor-gps-debs/`）。

### 3.1 `libqmi` (`1.38.0-1thor1`)

- **补丁文件**：[../output/patches/libqmi-loc-afw-client-id.patch](../output/patches/libqmi-loc-afw-client-id.patch)（上游 commit `532de37`）
- **改动内容**：
  - `data/qmi-service-loc.json`：为 `Register Events` 新增 `0x10`（Client String ID）、`0x11`（Client Type）、`0x12`（Enable Positioning Request Notification）三个可选 TLV；
  - `src/libqmi-glib/qmi-enums-loc.h`：新增 `QmiLocClientType` 枚举（`QMI_LOC_CLIENT_TYPE_AFW = 1` 等）；
  - `debian/libqmi-glib5.symbols`：补充 8 个新增导出符号以通过 `DPKG_GENSYMBOLS_CHECK_LEVEL=4` 检查。
- **安装产物**：`libqmi-glib5`、`libqmi-glib-dev`、`libqmi-utils`、`libqmi-proxy`、`gir1.2-qmi-1.0`（版本 `1.38.0-1thor1`）。

### 3.2 `ModemManager` (`1.25.95-1ubuntu1thor2`)

- **补丁文件**：
  1. [../output/patches/modemmanager-netlink-uaf.patch](../output/patches/modemmanager-netlink-uaf.patch)（保留 `1.25.95-1ubuntu1thor1` 已包含的上游 `9317cbc4` netlink use-after-free SEGV 修复）；
  2. [../output/patches/modemmanager-qmi-loc-afw-and-pos-report.patch](../output/patches/modemmanager-qmi-loc-afw-and-pos-report.patch)（上游 MR `!1463`，适配至 `1.25.95` 的 `src/mm-shared-qmi.c`）。
- **改动内容**：
  - 将 LOC 启动流程重排为 **先 `QMI_LOC_REG_EVENTS`（携带 `QMI_LOC_CLIENT_TYPE_AFW` 与 `"MM"`）→ 再 `QMI_LOC_START`**（与高通原厂 Android HAL 一致；若旧基带拒绝识别 TLV 会自动回退为无识别重试）；
  - 同时订阅 `POSITION_REPORT` 事件，针对仅上报 Position Report 不吐 NMEA 的引擎自动合成 `$GPGGA`/`$GPRMC` 作为兜底（检测到真实 NMEA 后自动停止合成，避免重复）；
  - 适配 `1.25.95` 说明：上游 MR 基于 1.26+（含 `location_cache` / A-GPS 注入事件），回移植到 `1.25.95` 时保留核心的 `NMEA | POSITION_REPORT` 订阅与 `mm_iface_modem_location_gps_update()` 调用，且 `meson.build` 保持 `qmi-glib >= 1.37.95`。
- **安装产物**：`modemmanager`、`libmm-glib0`（版本 `1.25.95-1ubuntu1thor2`）。

### 3.3 锁定包版本与开启 Phosh 定位开关

1. **防止 `apt upgrade` 覆盖自定义包**：
   ```bash
   sudo apt-mark hold libqmi-glib5 libqmi-glib-dev libqmi-proxy libqmi-utils \
                      gir1.2-qmi-1.0 libmm-glib0 modemmanager
   ```
2. **开启桌面定位隐私开关**（之前默认 `false`，导致 `GeoClue` 返回 `AccessDenied: Geolocation disabled for UID 1000`）：
   ```bash
   DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1000/bus \
     gsettings set org.gnome.system.location enabled true
   ```

---

## 4. 实机验证结果

1. **`ModemManager` 启动 GPS 与多星座 NMEA**：
   - `sudo mmcli -m any --location-enable-gps-nmea` 与 `--location-enable-gps-raw` 均返回 `successfully setup location gathering`；
   - 配合 `sudo qmicli -p -d qrtr://0 --loc-set-nmea-types="all"` 与 `--loc-inject-time` 后，实时持续输出 GPS / GLONASS / Galileo 多星座 NMEA 语句：
     ```text
     GPS | nmea: $GPGSA,A,1,,,,,,,,,,,,,,,,*32
         |       $GNGNS,130123.37,,,,,NNN,,,,,,,V*4F
         |       $GPRMC,,V,,,,,,,,,,N,V*29
         |       $GAGSV,1,1,0,7*43
         |       $PQXFI,130123.3,,,,,,,,*65
         |       $GAGGA,130123.37,,,,,0,,,,,,,,*5F
         |       $GPGSV,1,1,0,1*54
         |       $GPGGA,130123.37,,,,,0,,,,,,,,*4E
         |       $GLGSV,1,1,0,1*48
     ```
2. **`GeoClue` 端到端自动联动**：
   - 在关闭手动 GPS 的按需状态下，运行 `Geoclue.Simple.new(..., AccuracyLevel.EXACT)`；
   - `geoclue.service` 按需拉起，自动触发 `ModemManager` 开启 `gps-nmea`（`signals: yes`），并立即返回初始定位，客户端退出后自动释放 GPS 省电。
3. **蜂窝网络回归验证**：
   - 重启 `ModemManager` 后中国广电 4G/5G 数据连接自动恢复 `connected` 状态，无异常掉线。

---

## 5. 日常使用与室外搜星测试命令

> **注意**：`mmcli` 每次只能执行**一个** `--location-*` 动作，合并写在同一条命令中会报 `error: too many Location actions requested`。

### 手动开启并实时观察搜星 / 定位（推荐窗边或室外空旷处）

```bash
sudo mmcli -m any --location-enable-gps-nmea
sudo mmcli -m any --location-enable-gps-raw
sudo mmcli -m any --location-set-gps-refresh-rate=1
watch -n 1 mmcli -m any --location-get
```

（可选）冷启动时可先注入当前系统 UTC 时间加速搜星：

```bash
sudo qmicli -p -d qrtr://0 --loc-inject-time
```

### 测试完毕关闭手动常开（恢复按需省电）

```bash
sudo mmcli -m any --location-disable-gps-nmea
sudo mmcli -m any --location-disable-gps-raw
sudo mmcli -m any --location-set-gps-refresh-rate=30
```

> **冷启动提示**：Linux 侧当前未配置自动下载高通 XTRA 星历，首次室外冷启动搜星通常需要 30 秒 ~ 2 分钟，室内遮挡环境下可见卫星数为 0 属正常现象；一旦拿到首次星历后，热启动会明显变快。
