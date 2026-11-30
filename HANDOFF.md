# 交接文档：小米 12S Ultra (thor) 主线 Ubuntu 移植 — 当前卡点

给接手的 AI/工程师：以下是设备的全部事实、已验证/已排除的结论、当前症状和
明确的未解问题。相关文件清单见文末。

## 设备与目标

- 小米 12S Ultra，代号 **thor**，SoC **SM8475**（骁龙 8+ Gen 1，taro），256GB
- 原系统 HyperOS 3.0.6（Android 15，中国版）；bootloader **已解锁**（orange）
- 目标：主线 Linux 7.2.10 + 原生 Ubuntu 26.04 arm64（非 Ubuntu Touch/Halium）
- 参考基座：同 SoC 的 diting（小米 12T Pro）移植 royka1/diting-ubuntu + linux-diting
  （该机已完整可用：电话/5G/WiFi/GPU/Phosh）
- 宿主：Intel macOS 15.8，NDK r30 clang 交叉编译，无 sudo/无 Docker
- fastboot 可用（刷入/擦除/getvar 正常）；`fastboot fetch` **不支持**（无 max-fetch-size）

## 当前症状（本质卡点）

刷入 boot_b + vendor_boot_b + userdata(12G ext4 sparse) 后：

1. 内核启动**成功**：控制台输出完整内核日志（屏幕上可见），initramfs 的 /init 正常运行
2. 但四个设备**探测失败返回 -517（EPROBE_DEFER）**，且**永远不再重试成功**：
   - `1d84000.ufshc`（UFS 主机，124ms 后 517）
   - `1d80000.phy`（UFS QMP PHY）
   - `88e3000.phy`（eUSB2 PHY）
   - `a600000.usb`（dwc3）
   - `1c80000.pcie`（PCIe，同样 517）
3. 因此：无 UFS 磁盘 → 无法挂根；无 USB 设备节点 → Mac 看不到任何枚举
4. 内核日志在 initramfs 启动后**停止滚动**（无新探测尝试）——供应商从未就绪
5. 约 1-5 分钟后手机断电关机（电池驱动问题，已单独修复，见下）

### 照片中的关键 dmesg 行

```
probe of 1d84000.ufshc returned 517 after 124303 usecs
probe of 88e3000.phy returned 517 after 0 usecs
probe of 1d80000.phy returned 517 after 5 usecs
probe of 1c80000.pcie returned 517 after 3 usecs
platform: wait for supplier /soc@0/17a00000/regulators-1/ldo10   ← 等待 ldo10
could not find RPMH address for resource ldo1X                   ← cmd-db 查询失败！
failed to load regulatorydb                                       (-2, 次要)
PM: genpd: Not disabling unused power domains
```

`could not find RPMH address for resource XXX` 出自
`drivers/regulator/qcom-rpmh-regulator.c` 的 `rpmh_regulator_init_vreg()`：
`cmd_db_read_addr(resource_name)` 返回 0 → **return -ENODEV → 整个
pm8350c-regulators 平台设备 probe 中止** → 该 PMIC 的全部 20 路电源
（含 ldo10 = UFS/USB PHY 的 vdda-pll）都不存在 → 上面的 -517 连锁。

## 已验证/已排除的事实

1. **电压约束全部合法**：`scripts/verify-regulators.py` 解析内核
   `qcom-rpmh-regulator.c` 的 linear_range 表并逐路核对 DTB 的
   [min,max] 约束——38 路全部有可选档位。ldo9 曾有 3300000..3300000
   非法约束（PLDO 步进 8000，3.3V 不在档位上）——已修复为
   3296000..3304000，甚至**整路删除**——pm8350c 依旧不注册。
   → 约束不是根因。
2. **阶梯时序解码**（initramfs 按电源注册数量延迟不同时间再回 fastboot，
   Mac 测返回时刻）：**恰好 15-29 路电源已注册**。我们的设备树共
   pm8350(b)=10 路 + pm8350c(c)=20 路 + pm8450(h)=3 路 + pmr735a(e)=9 路。
   15-29 与 "pm8350+pm8450+pmr735a = 22 路注册、唯 pm8350c 失败" 完全吻合。
3. 三个 PMIC（b/h/e）注册成功 → **rpmh-rsc、cmd-db 基础设施、regulator core
   本身都工作正常**——唯独 pm8350c 这个设备的 probe 失败。
4. `CONFIG_*` 链全部内建：QCOM_RPMH/QCOM_COMMAND_DB/REGULATOR_QCOM_RPMH/
   SPMI_MSM_PMIC_ARB/QCOM_RPMHPD 全 =y。
5. 首次失败时的两处环境问题已修：sparse 镜像生成器头部字段错（根文件系统
   从未写入）已重写+校验；内核命令行已补 `clk_ignore_unused pd_ignore_unused`。
6. UFS/USB 的 -517 在 5.1 秒的**首次探测**时出现是正常的（当时电源未注册）；
   关键是之后永不重试成功 = 供应商真的从未出现。
7. 电池耗尽会硬关机（PMIC 行为）；`CONFIG_BATTERY_QCOM_BATTMGR=y` 已加入
   （曾为 =m，从不部署模块）。

## 未解问题（请重点分析）

**为什么 qcom,pm8350c-rpmh-regulators 的 probe 失败/不发生，而
pm8350/pm8450/pmr735a 都成功？** 证据点：

- 旧照片（ldo9 修复前）同时存在两种错误：
  `unsupportable voltage constraints 3300000-3300000`（ldo9，已修）和
  `could not find RPMH address for resource ldo1X`（OCR 不清，X 未知）。
  **cmd-db 查询失败**的嫌疑最大：thor 的 cmd-db 可能缺少我们引用的某路
  资源（每板 cmd-db 由 XBL 生成，只包含该板实际使用的资源；diting 的文档
  记载过先例：pm8450 ldo4 "listed in the vendor DT, but absent from this
  unit's cmd-db"，他们在 DTS 里删除了该路才成功）。
- **候选失败资源**：我们 DT 中没有消费者的 pm8350c 电源（从 thor 视角可能
  根本没上板）：ldo11（固定 3008000）、ldo13（3000000）最可疑——它们的
  消费者在我们的设备树里一个都没有。cmd-db 查询失败会打印
  `could not find RPMH address for resource ldoc11/ldoc13`——诊断屏
  的 regulator errors 区应能看到资源名。
- 我们的 pm8350c 节点（regulators-1）有 20 个子节点；若 probe 在迭代中
  任一子节点返回错误，**整个设备失败且已注册的电源全部注销**（devm）。

## 请执行的诊断/修复建议

1. 在 `rpmh_regulator_init_vreg()` 的 cmd-db 失败分支把 `return -ENODEV`
   改为 `continue`（跳过该路，其余照常注册）——这会让 pm8350c 即使某路
   资源缺失也完成注册，ldo10 出现，UFS/USB 全部恢复。这是**最小试验**。
2. 或在 DTS 中逐个删除无消费者的电源节点（ldo11、ldo13、ldo3/4/5/6/8）
   直到注册成功，再逐个回加定位坏点。
3. 若 1/2 后 ldo10 出现但 UFS PHY 仍 defer，查 cmd-db 的
   `qcom,board-id`/`pmic` 上下文差异（thor vs diting 的 PMIC 组合差异）。

## 需要拷贝的文件清单

见仓库根目录 `HANDOFF-FILES.txt`（每行一个文件+说明）。
设备树厂商基准：`src/fdt/thor.dts`（反编译，含 bootargs 证明真实面板是
l1_38_0c_0a 而非 Sharp）与 `src/fdt/thor.dtb`。
