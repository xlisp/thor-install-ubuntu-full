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
| `output/boot-full.img` | 74,354,688 B | `bfe41ddaf0e9ad23eea168ef32f4799c3d52f39998ad069afda6c9cdcc52aa45` | `7.2.10-thor #4`（全内建 GPU/OLED + OTG + 5G + QDSP6/AudioReach + Simple-MUX + `xiaomi,thor` 双麦立体声 `TX_CODEC_DMA_TX_3`） |
| `output/vendor_boot-full-drm.img` | 1,200,128 B | `446d19069f7ecd1eb42e411c718cb04da67657d51b752ba7a397b1660af1d093` | 新版 DTB（TLMM 52 `top_out_mux` + `wcd_tx` `tx-port-mapping = <1 2 3 3>` 双通道无冲突 SoundWire 麦克风） |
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

---

## 6. 通话音质沙哑与桌面 SMPlayer 无声的 3 个深层根因与修复

首次通话测试时，双方反馈「听筒/对方都像收音机一样沙沙响、听不清」，且桌面 SMPlayer 播放视频无声。逐层仪器化排查后定位并根治了 3 个独立根因：

### 6.1 WCD938x 双麦 SoundWire 总线冲突（~60 dB 白噪声底噪）+ `sc8280xp` 单声道钳位
- **现象**：同时开启 `ADC1`（底部麦 AMIC1）与 `ADC4`（顶部麦 AMIC5）时，录音左声道出现高达 `diff_rms = 8622.5`（`SNR = -6.7 dB`）的完全不相关高频白噪声，右声道 `AMIC5` 完全为 `0.0`；关闭 `ADC4` 单开 `ADC1` 后底噪瞬间骤降近 60 dB（`diff_rms = 8.1`）。
- **根因**：
  1. 原设备树沿用 `diting` 的 `qcom,tx-port-mapping = <1 1 2 3>`，导致 WCD938x 的 `DP1`（ADC1/2）与 `DP2`（ADC3/4）同时被分配到 SoundWire Master Port 1 的同一数据通道（`Lane 1, Offset 0`），产生硬件总线冲突；
  2. `sound/soc/qcom/sc8280xp.c` 的 `TX_CODEC_DMA_TX_3` 立体声保护仅白名单了 `xiaomi,diting`，导致 `xiaomi,thor` 在语音通话时被压成单声道。
- **修复**：
  - 在 [output/sm8475-xiaomi-thor.dts](../output/sm8475-xiaomi-thor.dts) 中将 `wcd_tx` 改为 `qcom,tx-port-mapping = <1 2 3 3>`（`DP1` 走 Lane 1 → `SWR_MIC0`，`DP2` 走 Lane 2 → `SWR_MIC5`），并补充 `TX SWR_INPUT5 -> ADC4_OUTPUT` 路由；
  - 在 [output/patches/sc8280xp-thor-dual-mic.patch](../output/patches/sc8280xp-thor-dual-mic.patch) 中为 `xiaomi,thor` 保持 `TX_CODEC_DMA_TX_3` 双声道；
  - UCM2 `HiFi.conf` 与 `thor-voice-call` 将 `TX SMIC MUX1` 改为 `SWR_MIC5`。
- **实测对比**：双麦同时录音底噪降至 `L: drms=34.5 / R: drms=13.9`，1 kHz 声学信噪比双双恢复正常（`L: +15.9 dB`、`R: +12.7 dB`），通话期间 `DP1`（Lane 1）与 `DP2`（Lane 2）零冲突。

### 6.2 `Forte_acdb_cal.acdb` 缺少 `NETWORK=LTE` 校准键、音量衰减与回声参考通道数不匹配
- **根因**：解析本机 `cal_b0000044.p`（RX DevPP）与 `cal_b00000b1.p`（TX DevPP）发现：
  1. Fortemedia RX（`0x41c2` / `0x1000ff51`）和 TX（`0x41ff` / `0x1000ff50`）各有 20 组按 `SR + NETWORK` 索引的校准表，原 `voice-tplg.py` 未传 `VCPM_CAL_KEY_ID_NETWORK`（`0x080011B5 = 0x080011BA` LTE），导致两端核心算法均在未校准态运行；
  2. `0x41d4` RX 音量表共 11 档（`0..10`），其中 **`0` 为最大音量 `0.0 dB`（`0x2000`）**，原 `VOLUME_LEVEL = 4` 实际衰减了 `-9.0 dB`；同时 `thor` 原厂 `mixer_paths_overlay_static.xml` 听筒增益为 `T Analog PCM Volume = 12, T Digital PCM Volume = 817`（此前仅设 `0 / 769`）；
  3. 回声参考 MFC `0x4447` 在本机 ACDB 中要求单声道（`01003000`），原脚本传了 `ffff`。
- **修复**：更新 [scripts/thor-voice-tplg.py](../scripts/thor-voice-tplg.py)（传入 `NETWORK=LTE`、`VOLUME_LEVEL=0`、`0x4447` 1ch）重编 `XIAOMI-THOR-tplg.bin`，并将 `thor-callaudio` / `thor-voice-call` 听筒默认电平对齐原厂 `817 / 12`。

### 6.3 桌面 SMPlayer / PipeWire 开机 `Dummy Output` 与来电功放抢占 `-110`
- **根因**：
  1. PipeWire `spa-acp` 探测 UCM2 `HiFi` Profile 时会同时试探 `hw:0,0` 与 `hw:0,1`；开机瞬间 `MultiMedia1`/`MultiMedia2` 路由尚未打开且 CS35L41 正在加载 DSP1 固件，导致 PipeWire 丢弃 `HiFi` Profile 退化为 `Dummy Output`（SMPlayer/mpv 无声）；
  2. 若媒体播放刚结束（PipeWire 仍在 5 秒挂起窗口内占用 `hw:0,0`）即发起或接听通话，直接切走 `MultiMedia1` 会触发 `cs35l41: Enable(1) failed: -110`。
- **修复**：
  - `thor-speaker-protection` 加载完保护固件后即打开默认 `MultiMedia1`/`MultiMedia2` 与双麦路由再生成 `/run/thor/amp-media`；
  - 新增用户级 systemd drop-in [phone-overlay/etc/systemd/user/wireplumber.service.d/10-thor-wait-audio.conf](../phone-overlay/etc/systemd/user/wireplumber.service.d/10-thor-wait-audio.conf) 等待 `/run/thor/amp-media` 就绪后再启动 WirePlumber；
  - `thor-voice-call` 在通话开始前自动将 PipeWire `XIAOMITHOR` 设备切为 `off` 释放 `hw:0,0`/`hw:0,1`，通话结束后自动切回 `HiFi`；`thor-telephony-notify` 优先使用 `pw-play` 播放铃声与短信提示音。

### 6.4 呼入提示“无法接通”的根因：`ModemManager 1.25.95` Netlink UAF 崩溃 + `thor-imsd` 断连未上报
- **根因**：
  1. Ubuntu 26.04 仓库自带的 `modemmanager 1.25.95-1ubuntu1` 存在上游已知 `src/mm-netlink.c:242` use-after-free 漏洞（`transaction_complete()` 在释放 `tr` 后仍调用 `tr->completion_fn`），每次 5G↔4G 切换或重建 `qmapmux0.x` 时直接 `SIGSEGV`，连带销毁 IMS Bearer；
  2. 原版 `thor-imsd` 在收到基带 `STOP_CONNECTION`（`0x0021`）后仅回了 response，未补发 `IMSD_CONNECTION_CHANGED`（`addr=None` 断连指示），且未监控 IMS Bearer 远端消失，导致基带一直以为旧连接未释放、不再发送新的 `START_CONNECTION`，从而呼入提示“无法接通”。
- **修复**：
  - 在手机端拉取源码打入上游补丁 [output/patches/modemmanager-netlink-uaf.patch](../output/patches/modemmanager-netlink-uaf.patch)（commit `9317cbc4`），编译安装 `modemmanager 1.25.95-1ubuntu1thor1` 与 `libmm-glib0`，并通过 [phone-overlay/etc/apt/preferences.d/modemmanager-thor.pref](../phone-overlay/etc/apt/preferences.d/modemmanager-thor.pref) 与 [phone-overlay/etc/systemd/system/ModemManager.service.d/10-thor-modemmanager.conf](../phone-overlay/etc/systemd/system/ModemManager.service.d/10-thor-modemmanager.conf) 锁定版本并启用 `--test-quick-suspend-resume`；
  - 更新 [phone-overlay/usr/local/sbin/thor-imsd](../phone-overlay/usr/local/sbin/thor-imsd)：在 `STOP_CONNECTION` 后主动回发 `CONNECTION_CHANGED (disconnected)`，并新增 8 秒周期 IMS Bearer 看门狗自动通知基带重建。
- **实测验证**：整机冷启动 + 射频 `low-power → online` 切换压力测试下，`ModemManager` **零崩溃**，`thor-imsd` 3 秒内自动完成 `STOP_CONNECTION → START_CONNECTION` 并同时保持 `ims`（profile 2 IPv6）与 `cbnet` 双 Bearer 在线，IMSA 注册状态 `2 (Registered)`、`VoIP/SMS = 2 (FULL)`，`10099` 3 秒内接通。

### 6.5 5G SA 小区 EPS Fallback（5G→4G 语音回落）导致呼入提示“无法接通”
- **现象**：在 `ModemManager` 零崩溃且 IMS 满格注册的状态下，本机呼出正常清晰，但外部手机拨打本机仍提示“无法接通”；同时日志显示本机驻留在室内弱信号 5G SA 小区（`n41` ARFCN `504990`、RSRP `-103 dBm`、SNR `-2.0 dB`），每次发起呼叫基带均需先触发 5G→4G EPS Fallback（`radio interface: lte`、`cs-domain-not-available`），呼出延迟最长 38 秒，呼入寻呼回落则直接超时失败。
- **修复**：
  - 将基带模式切换为 **4G LTE 直连 VoLTE**（`mmcli -m 0 --set-allowed-modes=4g`）后，信号立即由 28% 升至 **62%**，IMS 与数据双 Bearer 保持在线，`10099` 呼出 **2 秒直通**，**外部手机呼入立即响铃接通、双方通话清晰**；
  - 在 [phone-overlay/usr/local/sbin/thor-imsd](../phone-overlay/usr/local/sbin/thor-imsd) 中增加开机一次性读取 `/etc/thor-modem-mode`（默认 `4g` 保证来电稳定接通），并在桌面 [thor-5g-ui](../phone-overlay/usr/local/bin/thor-5g-ui) 新增 **`4G VoLTE（通话稳）`** 一键切换按钮，用户可按需随时在 4G VoLTE 与 4G/5G 间切换。

---

## 7. 最终真机端到端验收清单（全部实测通过）

- [x] **外部手机呼入本机**：4G VoLTE 下立即响铃、桌面弹出 `电话` 接听界面、接听后双向语音清晰无杂音；
- [x] **本机呼出外部手机 / `10099`**：2 秒接通，听筒与免提外放清晰、对方收音清晰无沙沙底噪；
- [x] **中英文短信收发**：发送与实时接收 UTF-8 中文短信正常，带桌面通知与提示音；
- [x] **桌面多媒体音频（PipeWire / SMPlayer / mpv）**：冷启动自动就绪 `Built-in Audio Speakers` 与 `Internal Microphones`（无 `Dummy Output`），视频播放声音正常，来电自动释放声卡、挂断自动恢复；
- [x] **ModemManager 与 IMS 长时稳定**：修复 `mm-netlink.c:242` UAF 崩溃并加锁防覆盖，`thor-imsd` 具备 `STOP_CONNECTION` 断连上报与 8 秒看门狗自动重建。
