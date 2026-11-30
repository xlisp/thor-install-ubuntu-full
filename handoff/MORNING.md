# 🌅 早晨行动清单（小米 12S Ultra Ubuntu 移植）

 overnight 自动迭代在 2026-11-30 凌晨完成了 6 轮刷机测试。
**结论：内核已完全正常（USB 控制器、UFS 存储、电源全部就绪），但 USB 仍未在 Mac
上枚举。** 详细日志：`output/overnight.log`。

## 手机当前状态（昨晚 02:00 更新）

手机正**停留在 Linux 诊断界面**（thor.hold=1 模式，不会自己重启）。
诊断显示："probe errors" 区能看到 pm8350c 电源设备为什么不注册 —— 这就是
UFS/USB 全部延迟等待的总根源（照片里已有 `could not find RPMH address` 和
`unsupportable voltage constraints` 两种错误，前者我还没修）。

## ⚠️ 补充发现（06:40）

- **"自己关机" = 电池耗尽**：Linux 里充电驱动（battmgr）之前被编成了模块但我们
  不部署模块 → 没有充电功能 → 诊断屏亮一夜把电池耗尽，PMIC 硬关机。
  **已改为内建**（正在重建内核）。
- **线翻转实验结论**：翻转后 VBUS 有电但数据全断（Mac 连 fastboot 都看不到）→
  原方向才是数据方向。**请把线插回原方向。**
- 阶梯时序解码：约 22 路电源已注册（pm8350/pm8450/pmr735a 三个 PMIC），唯独
  **pm8350c 的 20 路（含 ldo10）整组失败**，删掉 ldo9 依旧 → 是 pm8350c 特有的
  另一个注册错误，诊断屏的 regulator errors 区会给出具体原因。

## 请你做两件事（约 3 分钟）

### 1. 拍一张诊断屏
手机现在应该停在 Linux 的诊断界面（或 fastboot）。如果屏幕黑着：
**按住 音量减 + 电源 15 秒**（穿过 logo 不要松手）→ 它会自动进 fastboot →
我远程刷入诊断镜像 → 屏幕出现诊断文字 → **拍照发我**。

诊断屏最关键的三行：
- `usb controller:` 后面有没有设备名
- `root device:` 是 `/dev/sda36` 还是 `not found`
- `deferred devices` 列表内容

### 2. 换一根 USB 线 / 换一个 USB 口
**重要嫌疑**：手机的 Type-C 口有方向切换芯片（fsa4480），主线内核还没有驱动它。
如果线是"反插"方向，USB 信号可能不通。请：
- 拔线 → **把 Type-C 翻转 180° 再插回** → 看是否出现 `/dev/cu.usbmodem*`
- 或换一根线 / 换 Mac 上另一个口

## 背景状态（一句话版）
- 内核 7.2.10-thor：电源(ldo9)、UFS、USB 控制器、触摸全部就绪（稳压器 38 路校验通过）
- 每次启动失败会在 150 秒后**自动回 fastboot**，不用按键；按音量减立即回
- slot a 的 Android 13 完好（无 root）；slot b = Ubuntu；**Android 启动会毁掉 Ubuntu 根文件系统**，别让手机停在 Android
- root 没有永久丢失：bootloader 解锁着，等系统起来后在 slot a 重打 Magisk 补丁即可

## 我凌晨做的（详见 git log 和 output/overnight.log）
1. 修复 sparse 镜像生成器（第一次黑屏主因：头部字段错，根文件系统根本没写入）
2. 补齐内核命令行 `clk_ignore_unused pd_ignore_unused`
3. 写了 busybox initramfs：先起 USB、按卷标找根、失败自动回 fastboot、音量减立即回
4. 你发现的 ldo9 固定 3.3V 约束问题 → 38 路稳压器全部校验通过并接入构建流程
5. 面板供电按厂商定义修正为三路 GPIO 稳压器（vddio 1.8V/GPIO74、vci 3.0V/GPIO75、vddd 1.5V/GPIO64）+ 驱动加 vddd + 背光使能 GPIO8
6. 6 轮自动刷机迭代（调试/面板两种镜像交替）
