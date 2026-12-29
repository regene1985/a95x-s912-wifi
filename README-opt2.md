# A95X（S912 + QCA9377 SDIO）OpenWrt 定制固件流水线

在 GitHub Actions 里，把「QCA9377 设备树适配 + 驱动/固件就位 + Wi-Fi 面板 + 防掉线 + USB 网卡」一次性打进 img，产出可直接写 U 盘的镜像。

底包：`ophub/amlogic-s9xxx-openwrt` 的 `openwrt_official_amlogic_s912_k6.18.68_2026.12.16.img.gz`（OpenWrt main，内核 6.18.68-ophub）。
设备树适配：复用 `Stress-Puppy/a95x-s912-wifi` 的 `rebuild.py` + `a95x-8223a-sr.delta.xz`，逐字节复现 test1 镜像（SDIO 四线、GPIOX_6 低有效复位、32.768 kHz 时钟）。

## 一、用法（三分钟）

1. Fork `Stress-Puppy/a95x-s912-wifi` 到你自己的账号（仓库根目录已带 `rebuild.py` 和 `a95x-8223a-sr.delta.xz`），或在你的私有仓库里放入这两个文件。
2. 把本目录的内容覆盖到仓库根目录：
   - `.github/workflows/build.yml`（新增；上游那个 `rebuild.yml` 有 `private == true` 守卫，公有 fork 会被跳过，可以删掉）
   - `build/`、`patch/`、`README-opt2.md`
3. 仓库 **Settings → Actions → General** 选 *Read and write permissions*（发布 Release 需要）。
4. **Actions → 构建 A95X S912 QCA9377 固件 → Run workflow**，参数：
   - `sdio_mhz`：先跑 `25`；如果仍掉线再跑一档 `12`
   - `publish_release`：想要 Release 文件就勾上
5. 跑完在 **Artifacts** 或 **Releases** 取 `A95X-S912-QCA9377-OpenWrt-opt2-sdioXXMHz.img.gz`，用 balenaEtcher 写 U 盘。

单次运行约 15–25 分钟（主要花在解压/压缩 2 GB 镜像）。

## 二、这个流水线到底改了什么

| 你的要求 | 实现方式 | 位置 |
|---|---|---|
| 添加 QCA9377 驱动 | 内核 6.18.68 本来就是 `CONFIG_ATH10K=m` + `CONFIG_ATH10K_SDIO=m`（已实测确认）；构建时**盘点** `ath10k_sdio.ko` 是否真在 rootfs，缺了会在报告里明确写出来 | `build/apply-rootfs.sh` 第 3 节 |
| 让驱动认到网卡 | 设备树把 `soc/apb@d0000000/mmc@70000` 从 `disabled` 改成 `okay`，四线、非可移除、`mmc-pwrseq`（GPIOX_6 低有效复位）、32.768 kHz 时钟、`wifi@1 = qcom,qca9377` | `rebuild.py`（沿用上游 delta） |
| 补固件 | 检查 `/lib/firmware/ath10k/QCA9377/hw1.0/{firmware-5.bin,board-2.bin}`，缺了自动从 `kvalo/ath10k-firmware` 拉取 | `apply-rootfs.sh` 第 2 节 |
| 加 Wi-Fi 面板 | LuCI 新增 **状态 → 板载 Wi-Fi**：SDIO 设备/驱动/固件/客户端数/日志一览，三个按钮（应用防掉线 / 重启无线 / 恢复默认） | `patch/luci-app-a95xwifi/` |
| 防止掉线 | ①设备树 SDIO 50 MHz → **25 MHz**（可选 12）②hostapd：`disassoc_low_ack=0`（不再因低 ACK 踢客户端）、`uapsd_advertisement_enabled=0`、`skip_inactivity_poll=1`、`ap_max_inactivity=1800`、`dtim_period=2` ③射频：固定信道 6、HT20、关闭网卡自身 powersave ④看护进程每 5 分钟检查 wlan/hostapd，掉了自动 reload | `build/tune-dtb.py`、`patch/a95xwifi`、`patch/a95xwifi.init` |
| USB 网络支持 | 内核里 `usbnet / cdc_ether / rndis_host / cdc_ncm / cdc_mbim / ax88179_178a / asix …` 全是 `=m`；新增 `/etc/init.d/a95xusbnet` 开机 `modprobe -q` 逐个加载（USB 网口、手机 USB 共享、4G 模块网口模式） | `apply-rootfs.sh` 第 6 节 |
| 生成 img | runner 上 `losetup/mount` 两个分区、原地改文件、`gzip -6` 重新打包 | `.github/workflows/build.yml` |

## 三、构建报告（每次都会生成）

产物里带 `/root/a95x-opt2-build-report.txt`，并在 Actions 的 Summary / Release 说明里贴出，内容形如：

```
DTB  status=okay bus-width=4 max-frequency=25000000Hz 子节点=wifi@1
固件  firmware-5.bin = 693092 字节
模块  ath10k_sdio.ko 存在
USB 网卡模块: usbnet cdc_ether rndis_host ...   （前缀 - 表示镜像里没有）
```

`-` 前缀的模块，说明这块内核虽然编了 `=m`，但 rootfs 没带那个 `.ko`。这部分**无法在流水线里凭空补**（内核模块必须与内核版本严格匹配），只能换一个带全套模块的底包或自编内核。报告会如实标出，不会假装支持。

## 四、已知边界

- 真机行为无法在 CI 里验证：流水线只保证「镜像结构、设备树、文件落位、压缩包校验」正确，扫描/连接/长时间稳定性需要你插上板子实测。
- 25 MHz 比 test1 的 50 MHz 更保守，代价是 2.4 GHz 理论吞吐略降（实测一般仍能跑满百兆宽带）；如果 25 MHz 反而起不来，回到 `50` 再跑一次。
- 首次开机默认**不开热点**（沿用测试版策略），到 **网络 → 无线** 启用；面板里的「应用防掉线参数」是幂等的，随时可点。
- 面板依赖 `iw` 与 rpcd 的 file exec 权限；如果镜像里没有 `iw`，面板会显示「iw 不可用」，但防掉线逻辑仍然生效。

## 五、回滚

- 只想恢复原版设备树：把 U 盘 BOOT 分区里的 `stock/meson-gxm-nexbox-a1.dtb` 覆盖 `dtb/amlogic/meson-gxm-nexbox-a1.dtb`。
- 想撤销防掉线参数：面板点「恢复默认」，或 `a95xwifi revert`。
- 想彻底回到官方：重新写 `openwrt_official_amlogic_s912_k6.12.120` / `k6.18.68` 原包。
