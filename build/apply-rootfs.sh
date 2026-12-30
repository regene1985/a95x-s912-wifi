#!/bin/sh
# 把补丁写入已挂载的 OpenWrt rootfs（btrfs）。
# 用法: ROOT=/mnt/root SDIO_MHZ=25 sh build/apply-rootfs.sh
#   ROOT 为空时表示直接写当前系统（在板子上跑时）
#   FETCH_FIRMWARE=1 时，若镜像里缺 QCA9377 固件会尝试联网补齐（构建机上用）
set -eu

ROOT=${ROOT:-}
SDIO_MHZ=${SDIO_MHZ:-25}
FETCH_FIRMWARE=${FETCH_FIRMWARE:-0}
HERE=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
P="$HERE/patch"
REPORT="$ROOT/root/a95x-opt2-build-report.txt"

log() { printf '[apply-rootfs] %s\n' "$*"; }
rep() { printf '%s\n' "$*" >>"$REPORT"; }
warn() { printf '[apply-rootfs][WARN] %s\n' "$*"; rep "WARN  $*"; }

put() { # put <src> <dst-in-rootfs> <mode>
	[ -f "$1" ] || { warn "补丁文件缺失: $1"; return 0; }
	install -D -m "$3" "$1" "$ROOT$2"
}

rm -f "$REPORT"
rep "A95X S912 / QCA9377 OpenWrt 构建报告  $(date -u '+%F %T UTC')"
rep "版本: opt2-consolidated（稳定性 + 首帧速度 合并版）"
rep "SDIO 目标频率: ${SDIO_MHZ} MHz"
rep "-----------------------------------------------"

# ---------- 1. 设备树：确认 SDIO 已适配（rebuild.py 已写入，这里只校验） ----------
log "检查 BOOT 分区设备树是否已适配"
DTB_GUESS=""
for d in /mnt/boot /boot /tmp/boot; do
	[ -f "$d/dtb/amlogic/meson-gxm-nexbox-a1.dtb" ] && DTB_GUESS="$d/dtb/amlogic/meson-gxm-nexbox-a1.dtb" && break
done
if [ -n "$DTB_GUESS" ]; then
	if out=$(python3 "$HERE/build/dtb-check.py" "$DTB_GUESS" 2>&1); then
		rep "DTB  $out"; log "设备树 $out"
	else
		warn "设备树校验失败: $out"
	fi
else
	warn "没找到 BOOT 分区（构建机需先挂载 p1 到 /mnt/boot）"
fi

# ---------- 2. 固件：QCA9377 的 firmware-5.bin / board-2.bin ----------
FW="$ROOT/lib/firmware/ath10k/QCA9377/hw1.0"
need_fw=0
for f in firmware-5.bin board-2.bin; do
	[ -s "$FW/$f" ] || need_fw=1
done
if [ "$need_fw" = 1 ] && [ "$FETCH_FIRMWARE" = 1 ]; then
	log "镜像缺 QCA9377 固件，尝试联网补齐"
	mkdir -p "$FW"
	BASE="https://raw.githubusercontent.com/kvalo/ath10k-firmware/master/QCA9377/hw1.0"
	for f in firmware-5.bin board-2.bin; do
		[ -s "$FW/$f" ] && continue
		curl -fsSL --retry 3 --max-time 120 "$BASE/$f" -o "$FW/$f" || warn "下载 $f 失败"
	done
fi
for f in firmware-5.bin board-2.bin; do
	if [ -s "$FW/$f" ]; then
		rep "固件  $f = $(wc -c <"$FW/$f") 字节"
	else
		warn "缺固件 $f（ath10k_sdio 无法初始化网卡）"
	fi
done

# ---------- 2.5 构建期直接改写 /etc/config/wireless（不依赖首启脚本）----------
WL="$ROOT/etc/config/wireless"
if [ -f "$WL" ]; then
	if python3 "$HERE/build/fix-wireless.py" "$WL" >/tmp/wl.out 2>/tmp/wl.err; then
		rep "出厂 wireless 已在构建期改写（开机即生效，无需首启脚本）"
		while IFS= read -r l; do rep "  | $l"; done </tmp/wl.out
	else
		warn "改写 wireless 失败，回落首启脚本：$(cat /tmp/wl.err)"
	fi
else
	warn "镜像内无 /etc/config/wireless，改由首启脚本创建"
fi

# ---------- 3. 内核模块盘点：ath10k_sdio + USB 网卡 ----------
KMOD_DIR=""
for d in "$ROOT"/lib/modules/*/; do
	[ -d "$d" ] && KMOD_DIR="$d"
done
if [ -n "$KMOD_DIR" ]; then
	KV=$(basename "$KMOD_DIR")
	rep "内核   $KV"
	if find "$KMOD_DIR" -name 'ath10k_sdio.ko*' | grep -q .; then
		rep "模块   ath10k_sdio.ko 存在"
	else
		warn "ath10k_sdio.ko 不在 rootfs（内核 config 有 =m，但模块文件未打入）"
	fi
	usb_list=""
	for m in usbnet cdc_ether rndis_host cdc_ncm cdc_mbim cdc_eem ax88179_178a asix dm9601 smsc95xx mcs7830; do
		if find "$KMOD_DIR" -name "$m.ko*" | grep -q .; then
			usb_list="$usb_list $m"
		else
			usb_list="$usb_list -$m"
		fi
	done
	rep "USB 网卡模块:$usb_list   （前缀 - 表示镜像里没有）"
else
	warn "找不到 /lib/modules，模块清单跳过"
fi

# ---------- 4. 管理脚本 / 服务 / 首启默认值 ----------
log "安装 a95xwifi 管理脚本与服务"
put "$P/a95xwifi" /usr/sbin/a95xwifi 755
put "$P/a95xwifi.init" /etc/init.d/a95xwifi 755
put "$P/90-a95xwifi" /etc/uci-defaults/90-a95xwifi 755
put "$P/a95x-band" /usr/sbin/a95x-band 755
rep "工具   a95x-band 5g|2g|status 一键切频段（单 phy，2.4G/5G 不能同时开）"

# 关键：不链接到 /etc/rc.d —— 开机绝不自动跑「自愈 reload」，
# 历史上的周期性掉线就是它造成的。需要时手工 /etc/init.d/a95xwifi start。
mkdir -p "$ROOT/etc/rc.d"
rm -f "$ROOT/etc/rc.d/S99a95xwifi" "$ROOT/etc/rc.d/K10a95xwifi" 2>/dev/null || true

# 出厂 /etc/config/wireless：镜像里直接带完整配置，开机即最终状态，不依赖任何首启脚本
# （历次失败根因：底包不带该文件，首启脚本跑在配置生成之前 → 静默空跑）
if [ ! -s "$ROOT/etc/config/wireless" ]; then
	put "$P/wireless-default" /etc/config/wireless 644
	log "已内置 /etc/config/wireless（5G/ch36/VHT20/18dBm + 防掉线 7 项）"
	rep "出厂   已内置 /etc/config/wireless 全文（SSID A95X-WiFi / 5G / ch36 / VHT20 / 18dBm）"
else
	log "镜像自带 wireless，交由 fix-wireless.py 块级改写"
	rep "出厂   镜像自带 /etc/config/wireless，已块级改写"
fi
if [ -s "$ROOT/etc/config/wireless" ]; then
	miss=""
	for k in disassoc_low_ack ap_max_inactivity skip_inactivity_poll dtim_period ieee80211w wpa_group_rekey; do
		grep -q "$k" "$ROOT/etc/config/wireless" || miss="$miss $k"
	done
	if [ -z "$miss" ]; then
		rep "校验   防掉线 6 项在镜像内均已存在（无需开机后 SSH 再跑命令）"
	else
		warn "镜像内 wireless 缺参数:$miss"
	fi
fi

# 首启兜底：参数漂移或被重置时自动重写（每次开机检查，在位则不动）
put "$P/91-a95x-ap" /etc/uci-defaults/91-a95x-ap 755
put "$P/92-a95x-net" /etc/uci-defaults/92-a95x-net 755
put "$P/ap-defaults" /usr/libexec/a95x-ap-defaults 755
put "$P/a95xfirstboot.init" /etc/init.d/a95xfirstboot 755
ln -sf ../init.d/a95xfirstboot "$ROOT/etc/rc.d/S95a95xfirstboot"
rep "出厂   lan 静态 / DNS 固定上游 / IPv6 通告关闭 / flow offload 由 92-a95x-net 首启写入"
rep "看护   a95xwifi 未设为开机自启（仅手动执行，避免定时 wifi reload）"
rep "守卫   a95xfirstboot(S95) 每次开机校验参数漂移，在位则不动、缺失才重写并 reload 一次"
if [ -s "$ROOT/usr/libexec/a95x-ap-defaults" ] && [ -x "$ROOT/etc/init.d/a95xfirstboot" ]; then
	rep "校验   守卫服务与出厂参数脚本均已就位"
else
	warn "守卫服务或出厂参数脚本缺失"
fi

# ---------- 5. LuCI 面板 ----------
log "安装 LuCI 面板「板载 Wi-Fi」"
L="$P/luci-app-a95xwifi"
mkdir -p "$ROOT/usr/share/luci/menu.d" "$ROOT/usr/share/rpcd/acl.d" \
	"$ROOT/www/luci-static/resources/view/a95xwifi"
put "$L/root/usr/share/luci/menu.d/luci-app-a95xwifi.json" /usr/share/luci/menu.d/luci-app-a95xwifi.json 644
put "$L/root/usr/share/rpcd/acl.d/luci-app-a95xwifi.json" /usr/share/rpcd/acl.d/luci-app-a95xwifi.json 644
put "$L/htdocs/luci-static/resources/view/a95xwifi/overview.js" /www/luci-static/resources/view/a95xwifi/overview.js 644

# ---------- 6. USB 网络：开机加载网卡驱动 ----------
log "安装 USB 网卡开机加载服务"
cat >"$ROOT/etc/init.d/a95xusbnet" <<'EOS'
#!/bin/sh /etc/rc.common
# 开机加载 USB 网卡驱动（USB 网口 / 手机 USB 共享 / 4G 模块的网口模式）
START=19
STOP=90
start() {
	for m in usbnet cdc_ether rndis_host cdc_ncm cdc_mbim cdc_eem \
	         ax88179_178a asix dm9601 smsc95xx mcs7830 huawei_cdc_ncm qmi_wwan; do
		modprobe -q "$m" 2>/dev/null
	done
}
EOS
chmod 755 "$ROOT/etc/init.d/a95xusbnet"
ln -sf ../init.d/a95xusbnet "$ROOT/etc/rc.d/S19a95xusbnet"

# ---------- 7. 收尾 ----------
if [ -d "$ROOT/tmp" ]; then
	rm -f "$ROOT"/tmp/luci-indexcache* 2>/dev/null || true
	rm -rf "$ROOT"/tmp/luci-modulecache 2>/dev/null || true
fi
rep "-----------------------------------------------"
rep "完成。开机即出 AP：A95X-WiFi / a95x12345（可在 LuCI 无线页改）"
log "完成，报告写入 /root/a95x-opt2-build-report.txt"
cat "$REPORT"
