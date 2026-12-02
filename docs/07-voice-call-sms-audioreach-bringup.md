# 07. 5G VoNR / 4G VoLTE 语音通话、中英文短信与 AudioReach 音频全链路点亮记录

> 本文完整记录 **Xiaomi 12S Ultra（`thor`，Qualcomm SM8475 / 骁龙 8+ Gen 1）** 在主线 Linux `7.2.10` + 原生 Ubuntu 26.04 上，如何从零打通 **5G VoNR / 4G VoLTE IMS 注册（自研 `thor-imsd`）+ SMS-over-IMS 中英文短信收发 + AudioReach 声卡/语音通话硬件图（`XIAOMI-THOR-tplg.bin`）+ 双 CS35L41 功放保护校准 + TLMM 52 听筒/外放切换 + WCD938x 双模拟麦克风 + XFCE4 桌面触屏 `电话` / `短信` 与来电振铃通知** 的全部底层原理、踩坑根因与实机验证记录。

---

## 1. 全链路架构总览

高通 SM8475 的蜂窝语音与短信由两大并行子系统协同完成：**控制面（IMS VoNR/VoLTE + QMI Voice/WMS）** 与 **硬件语音数据面（MPSS ↔ ADSP AudioReach VCPM ↔ CS35L41 / WCD938x）**。

```mermaid
flowchart LR
    subgraph Control["控制面：VoNR / VoLTE IMS & SMS"]
        MPSS["Snapdragon X65 基带<br/>Volte_OpenMkt-Commercial-CBN<br/>(IMSA 33 / IMSS 18 / Voice 9 / WMS 5)"]
        IMSD["自研 thor-imsd<br/>QRTR Service 770 (IMSD)<br/>精准透传 profile_idx_3gpp=2"]
        MM["ModemManager 1.25.95<br/>D-Bus Voice / Messaging / Bearer"]
        UI["桌面触屏应用<br/>thor-phone-ui (电话)<br/>thor-sms-ui (短信)<br/>thor-telephony-notify (来电振铃/通知)"]
    end

    subgraph Audio["音频与硬件语音面：AudioReach"]
        VC["thor-voice-call + thor-voice-pcm<br/>监听 D-Bus 呼叫状态<br/>拉起 hostless MultiMedia3/4"]
        ADSP["ADSP AudioReach (q6apm / q6prm)<br/>XIAOMI-THOR-tplg.bin (102 KB)<br/>Forte_acdb_cal.acdb RX/TX + Fluence ECNS"]
        AMP["2× Cirrus CS35L41 (I2C15 0x42/0x43)<br/>TERTIARY_TDM_RX_0 + CSPL 阻抗保护<br/>TLMM 52 Top MUX (外放 ↔ 听筒)"]
        MIC["WCD938x SoundWire 双模拟麦<br/>TX_CODEC_DMA_TX_3 (AMIC1 + AMIC5)"]
    end

    MPSS <-->|"QRTR 770: START_CONNECTION (p3gpp=2)"| IMSD
    IMSD <-->|"建立 profile-id=2 IPv6 IMS Bearer"| MM
    MPSS <-->|"QMI Voice / WMS over QRTR"| MM
    MM <-->|"D-Bus"| UI
    MM -->|"Call StateChanged (DIALING/ACTIVE)"| VC
    VC -->|"hw:0,2 (RX) & hw:0,3 (TX)"| ADSP
    MPSS <-->|"ADSP 内部 VCPM 语音邮箱"| ADSP
    ADSP -->|"I2S/TDM 48kHz"| AMP
    MIC -->|"SoundWire 48kHz 2ch"| ADSP
```

---

## 2. 关键根因排查与技术突破

### 2.1 为什么中国广电（46015）必须先打通 IMS，以及上游 `81voltd` 失败的 2 个根因

实机插卡为中国广电（`46015`，`Volte_OpenMkt-Commercial-CBN` MBN 已自动激活），该运营商**无 2G/3G 电路域（CS: `detached`）**，语音与短信完全依赖 **5G VoNR / 4G VoLTE IMS**。未注册 IMS 时：
- 发送短信返回 `QMI protocol error (53): 'NetworkNotReady'`；
- 拨打电话停留在 `dialing` 无法呼通。

我们在排查 Ubuntu 26.04 自带的上游 `81voltd 1.1.0-1` 时，连破两个隐藏 Bug：
1. **systemd 沙箱阻断 QRTR**：上游 `81voltd.service` 配置了 `PrivateNetwork=yes`，导致进程在隔离网络命名空间中打开 `AF_QIPCRTR` 直接报 `Address family not supported by protocol` 退出；
2. **`81voltd` 忽略了基带请求的 `profile_idx_3gpp`**：抓包确认基带通过 QRTR Service 770 发出的 `IMSD_START_CONNECTION`（`0x0020`）请求体明确携带了：
   ```text
   apn='ims' ip_fam=1 (IPv6) prof_sel=2 p3gpp=2 conn=100 sub=1
   ```
   但上游 `81voltd` 的 `qvd-server.c` 丢弃了 `p3gpp=2`，只把 `apn="ims"` 传给 ModemManager，导致 ModemManager 落回默认 Profile 3（`cbnet`），被基带以 `verbose call end reason (2,236): [internal] call-already-present` 拒绝。

**最终解法**：自研 [phone-overlay/usr/local/sbin/thor-imsd](../phone-overlay/usr/local/sbin/thor-imsd)（`thor-imsd.service` 替代 `81voltd.service`，并声明 `Before=rmtfs.service`）：
- 发布 QRTR Service 770 v1，完整解析 `struct wds_spec` 中的 `profile_idx_3gpp`；
- 使用 `profile-id=2,ip-type=ipv6,allow-roaming=yes,multiplex=requested` 在 `qmapmux0.0` 上建立独立的 IPv6-only IMS Bearer（获取运营商真实 IPv6 地址如 `240a:42c6:1810:87a:...`）；
- 通过 `IMSD_CONNECTION_CHANGED`（`0x0020` indication）将 IPv6 地址回传给基带。

回传完成后不到 1 秒，通过 QMI IMSA（Service 33，先 `Bind 0x0033` 绑定 subscription 0）即查询到**全业务满格注册**：
- `IMS Registration Status (0x12)` = **`2`（Registered）**，返回真实 SIP/TEL URI（`sip:+86...@gd.ims.mnc015.mcc460.3gppnetwork.org`）；
- `SMS (0x10) = 2 (FULL)`、`VoIP/VoNR (0x11) = 2 (FULL)`、`VT (0x12) = 2 (FULL)`、`UT (0x16) = 2 (FULL)`。

### 2.2 内核声卡与 AudioReach 语音通路为什么此前一片空白

1. **父级 Kconfig 静默压级为 `=m`**：此前 `output/thor-full.config` 虽然写了 `CONFIG_SND_SOC_SC8280XP=y`、`CONFIG_SND_SOC_QDSP6_APM_LPASS_DAI=y`，但未显式开启父级符号 `CONFIG_SND_SOC_QCOM=y` 与 `CONFIG_SND_SOC_QDSP6=y`，导致整个 QDSP6/AudioReach 与 `sc8280xp` 声卡驱动都被 `olddefconfig` 压级为 `=m`；进而缺少 `q6prm_lpass_clocks`，使 `3440000.pinctrl`、`3210000.soundwire`、`33b0000.soundwire` 与 `va_macro`/`rx_macro`/`tx_macro` 全部卡死在 `devices_deferred`；
2. **补齐听筒/外放物理切换开关（TLMM 52）**：核对本机原厂反编译设备树 `handoff/src/fdt/thor.dts`（第 13043 行 `cs35l41@43`：`spk-sw-gpios = <60 52 0>`，`rcv_gpio_high/low`），确认顶部 CS35L41 功放后端的模拟开关由 **TLMM GPIO 52** 控制（低电平 = 顶部外放扬声器，高电平 = 顶部听筒）。在 [output/sm8475-xiaomi-thor.dts](../output/sm8475-xiaomi-thor.dts) 中新增 `top_out_mux`（`simple-audio-mux`，`Top MUX`）并挂载到 `&sound` 的 `aux-devs`，同时内建 `CONFIG_SND_SOC_SIMPLE_MUX=y`；
3. **内核 hostless 语音图支持**：确认内核树 `sound/soc/qcom/qdsp6/q6apm.c` 与 `sc8280xp.c` 已包含 `AR_MODULE_CFG_PLAYBACK_LINKS`、`q6apm_graph_open_peer_links()` 及 `tertiary-mi2s` 时钟/双声道功放补丁，无需再额外打补丁。

### 2.3 从本机 Android 分区只读提取固件与 `Forte_acdb_cal.acdb` 语音拓扑

完全只读挂载/映射本机原厂分区（零写入 Android 分区）：
- **`persist/audio/crus_calr.bin`**：提取本机出厂唯一扬声器直流阻抗校准值（`T: 9169 = 6.56 Ω`、`B: 9420 = 6.74 Ω`），由 [thor-speaker-protection](../phone-overlay/usr/local/sbin/thor-speaker-protection) 写入 CS35L41 CSPL 保护固件；
- **`super` → `vendor_a`（`losetup -r` + `fsck.erofs`）**：
  - 提取 CS35L41 保护固件到 `/lib/firmware/cirrus/cs35l41-dsp1-spk-prot-thor{,-b,-t}.{wmfw,bin}`；
  - 核对 `/vendor/etc/audio/sku_cape/mixer_paths_overlay_static.xml` 确认 `thor` 麦克风路由为 `AMIC1`（ADC1）+ `AMIC5`（ADC4）；
  - 提取 `thor` 专属 ACDB **`Forte_acdb_cal.acdb`**，并用交叉编译的 `acdb-query` 查询语音 RX/TX 图与校准数据；
- **关键映射修正**：对比 `Forte_acdb_cal.acdb` 的 `sg_b0000045.spf` 与 `rx/conn.spf`，发现 `thor` 与 `diting` 仅有两处十六进制 ID 差异：
  - RX 渲染器容器 ID：`0xE0000002`（`diting` 为 `0xE0000036`）→ 映射到 `0x4006`；
  - RX 硬件 TDM Sink 端点 ID：`0x428F`（`mid=0x700100e`，携带两条关键定时控制链路 `0x428f <-> 0x41b1` 与 `0x428f <-> 0x41db`）→ 映射到 `0x6061`；
- 最终使用 `alsatplg` 零报错编出 **`/lib/firmware/qcom/sm8450/XIAOMI-THOR-tplg.bin`（102 KB）**：
  ```text
  voice: 6 subgraphs, 8 containers, 49 modules, 52 connections,
  control links rx 6 tx 3 (+2 at playback), persistent cal rx 18216 B tx 48096 B
  ```

---

## 3. 内核与镜像变更清单

| 镜像文件 | 大小 | SHA-256 | 说明 |
| --- | --- | --- | --- |
| `output/boot-full.img` | 74,354,688 B | `0c76fc648139448a36b8af401505cfc9f21032fc29dcb52390f8e8bea8e52680` | `7.2.10-thor #3`（全内建 GPU/OLED + OTG + 5G + QDSP6/AudioReach + Simple-MUX） |
| `output/vendor_boot-full-drm.img` | 1,200,128 B | `0461c5e728a13a8c8dc060942cdeb55bee2c16c72d196dab30e7669dfc844b85` | 新版 DTB（新增 TLMM 52 `top_out_mux` 听筒/外放切换） |
| `output/boot-full-5g-backup.img` | 73,490,432 B | `241d9e92f8529108223834655bc154537ca05ad71d63c1fd2b37c08aaa46a08e` | 升级前 5G 内核备份 |
| `output/vendor_boot-full-drm-5g-backup.img` | 1,200,128 B | `ca547cb90b2e6bcf5f7b3228eb5cea4fdb0868954b2e9a6839637d5b61ab62df` | 升级前 DTB 备份 |

---

## 4. 新增用户态服务与桌面应用

| 组件 | 路径 | 职责 |
| --- | --- | --- |
| VoNR / VoLTE IMS 守护进程 | [phone-overlay/usr/local/sbin/thor-imsd](../phone-overlay/usr/local/sbin/thor-imsd) + `thor-imsd.service` | 发布 QRTR Service 770，按基带 `profile_idx_3gpp` 建立 IPv6 IMS Bearer 并回传 IP |
| CS35L41 功放保护校准 | [phone-overlay/usr/local/sbin/thor-speaker-protection](../phone-overlay/usr/local/sbin/thor-speaker-protection) + `thor-speaker-protection.service` | 开机自动加载 CS35L41 保护 DSP 固件并写入本机 `crus_calr.bin` 阻抗校准 |
| 语音通话音频路由守护 | [phone-overlay/usr/local/libexec/thor-voice-call](../phone-overlay/usr/local/libexec/thor-voice-call) + `thor-voice-pcm` + `thor-voice-call.service` | 监听 ModemManager 呼叫状态，自动切换听筒/麦克风并拉起 `hw:0,2` / `hw:0,3` hostless 语音图 |
| 通话音频控制工具 | [phone-overlay/usr/local/bin/thor-callaudio](../phone-overlay/usr/local/bin/thor-callaudio) | CLI 切换听筒 (`earpiece`) / 免提外放 (`speaker`) / 静音 (`mute`/`unmute`) / 通话音量 (`vol`) |
| 桌面触屏 **`电话`** | [phone-overlay/usr/local/bin/thor-phone-ui](../phone-overlay/usr/local/bin/thor-phone-ui) + `Desktop/Phone.desktop` | 大按钮触屏拨号盘、VoNR/VoLTE 状态与本机号码显示、来电接听/拒接、免提/听筒切换、静音、音量滑块、通话中 DTMF 按键音、通话记录 |
| 桌面触屏 **`短信`** | [phone-overlay/usr/local/bin/thor-sms-ui](../phone-overlay/usr/local/bin/thor-sms-ui) + `Desktop/SMS.desktop` | 完整 UTF-8 中文收发、按联系人快捷筛选、历史持久化、实时新短信刷新、集成软键盘按钮 |
| 来电振铃与短信后台监听 | [phone-overlay/usr/local/bin/thor-telephony-notify](../phone-overlay/usr/local/bin/thor-telephony-notify) + `.config/autostart/` | 桌面会话常驻监听来电（外放播放铃声 + 自动弹出 `电话` 接听界面）与新短信（提示音 + 桌面通知） |
| ALSA UCM2 配置 | [phone-overlay/usr/share/alsa/ucm2/conf.d/sm8450/XIAOMI-THOR.conf](../phone-overlay/usr/share/alsa/ucm2/conf.d/sm8450/XIAOMI-THOR.conf) + `HiFi.conf` | 向 ALSA / PipeWire 暴露 `XIAOMI-THOR` HiFi 扬声器与双模拟麦克风 |

---

## 5. 真机实测验收结果

1. **声卡与零延迟探测**：
   - `/proc/asound/cards`：`0 [XIAOMITHOR]: sm8450 - XIAOMI-THOR`；
   - `/proc/asound/pcm`：`MultiMedia1 Playback`、`MultiMedia2 Capture`、`MultiMedia3 Voice`、`MultiMedia4 Voice` 全部就绪；
   - `/sys/kernel/debug/devices_deferred`：**为空（0 个延迟探测）**；
   - 外放播放 660Hz 正弦波与提示音清晰响亮；双模拟麦 `arecord -D hw:XIAOMITHOR,1 -c 2` 实测采得真实语音信号（L_rms `5619.1` / R_rms `503.1`）。
2. **中英文短信实测收发**：
   - 向中国广电 `10099` 发送短信 `CXHF` → **`successfully sent the SMS`**；
   - 3 秒内收到 `10099` 实时中文回复（`【中国广电】尊敬的客户，您好！...`）及运营商推送短信，UTF-8 中文显示完整。
3. **5G VoNR 语音通话与来电实测**：
   - 拨打 `10099` 1.5 秒内完成 `0 -> 1 (DIALING) -> 2 (RINGING_OUT) -> 4 (ACTIVE)` 接通；
   - 同步实测捕获外部打入本机的来电（`state 3 = RINGING_IN`）；
   - 开启 `q6apm` / `audioreach` 内核动态调试日志确认通话瞬间 4 个音频图一次性打开成功（**零报错**）：
     ```text
     qcom-apm: graph 120 open: 1 sub-graphs, 2 modules, 1 connections
     qcom-apm: graph 3 open: 2 sub-graphs, 26 modules, 30 connections, 288 B extra (48096 B persistent cal)
     qcom-apm: graph 2 open: 4 sub-graphs, 23 modules, 23 connections, 392 B extra (18216 B persistent cal)
     qcom-apm: graph 56 open: 1 sub-graphs, 2 modules, 2 connections
     ```
4. **长时稳定性**：连续运行 **7 小时 51 分钟** 后复检，5G NR SA、VoNR IMS 注册、全部 7 个底层 systemd 服务零掉线、零重启。
