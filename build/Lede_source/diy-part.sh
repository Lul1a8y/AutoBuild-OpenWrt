#!/bin/bash
# https://github.com/Lul1a8y/AutoBuild-OpenWrt
# diy-part.sh — 权威插件源 + AdGuard Home + MosDNS + 内核6.18 + 编译时间 + 网口修复
# 更新日期: 2026-09-03
# 修复: mosdns feeds冲突(删旧版5.3.4-1→剩5.3.4-5) + AGH禁用自启动 + 编译时间精确到时分
# 2026-09-03: 补拉 geo2txt — luci-app-mosdns v1.7.12 新依赖，kenzok8/small 漏同步，9/2 编译在此失败
# 2026-09-03: 克隆全部 depth 1 + 末尾源码完整性检查（9/2 OpenClash 克隆超时被静默丢弃的教训）

# ===== 第三方源码跟随上游 =====
# 2026-10-30: 按用户要求不钉第三方 package 仓，跟随 master/v5 tip，保留灵活性；
# 实际 HEAD 仍会写入 SOURCE_EXTRA/SOURCE_LOCK，定期构建时据此检查上游变化。
# 如果某次上游改动导致构建失败，再临时在对应 clone 后 checkout 固定 SHA 排查。
SOURCE_EXTRA="${GITHUB_WORKSPACE:-$PWD}/SOURCE_EXTRA.txt"
: > "$SOURCE_EXTRA"

# ===== 内核锁定 6.18 LTS =====
# 2026-10-13: 从 6.6 切到 6.18 做验证版。依据(逐条在 coolsnowwolf/lede 源码上核实, 非推测):
#   - 上游 x86 默认 KERNEL_PATCHVER 已是 6.18; 6.12 只是 KERNEL_TESTING_PATCHVER(testing 线)
#   - include/kernel-6.18 与 target/linux/{x86,generic} 的 config-6.18 / patches-6.18 /
#     pending-6.18 齐全; patches-6.18 含 i225 EEE 补丁(996-intel-igc-i225-i226-disable-eee)
#   - 6.18 是最新 LTS: 官方 EOL Dec 2028(6.6 为 Dec 2027)
#   - 9/11 那次掉内核(6.18.49)的 CI 结论是 success → 本插件集在 6.18 下能编过
# 保留原「匹配任意版本再钉回」+ 自检写法: 上游以后 bump(6.20/7.x) 也不会静默漂移。
# ⚠️ 本分支已并入 main, 发布通道为生产 AutoUpdate; 若从 main 拉测试分支验证,
#    记得把 workflow 里两处 tag 改回 AutoUpdate-618-test, 别误推生产。
X86_MK=target/linux/x86/Makefile
for p in include/kernel-6.18 target/linux/x86/config-6.18 target/linux/x86/patches-6.18 target/linux/generic/pending-6.18; do [ -e "$p" ] || { echo "!! 6.18 内核树缺失: $p, 中止"; exit 1; }; done
ls target/linux/x86/patches-6.18/*i225*i226*eee* >/dev/null 2>&1 || { echo "!! patches-6.18 缺 i225/i226 EEE 补丁, 中止(网卡掉线风险)"; exit 1; }
sed -i -E 's/^KERNEL_PATCHVER:=.*/KERNEL_PATCHVER:=6.18/' "$X86_MK"
grep -qx 'KERNEL_PATCHVER:=6.18' "$X86_MK" || { echo "!! 内核 6.18 pin 未生效($X86_MK), 中止"; exit 1; }
echo "== 内核 pin: $(grep -m1 '^KERNEL_PATCHVER' "$X86_MK") | 上游 testing 线: $(grep -m1 '^KERNEL_TESTING_PATCHVER' "$X86_MK") =="

# ===== 控制台/ttyd 终端需密码登录 =====
# 2026-10-09 修正: 必须写成 uci batch 的「批内语法」(不带 uci 前缀 + TAB 缩进)。
# 原因: 上游 zzz-default-settings 第 2 行就是 `uci -q batch <<-EOF`, 注入行落在 heredoc 内部 ——
# 写成 `uci set ...` 会被 batch 当未知命令静默丢弃(uci cli.c: ret==255 → 报 Unknown command 但继续)。
# 实证: 09-03 与 10-07 两版固件的 /etc/uci-defaults/99-default-settings 第 8 行都只是这行死文本,
# ttylogin 从未生效 → /usr/libexec/login.sh 落到 `exec /bin/ash --login` → 物理键盘/串口/hypervisor
# 控制台免密 root。注入点改用内容锚点(不用行号), 提交由后随的 `uci commit system` 负责,
# 注入后自检, 不通过即中止编译(避免再次静默失效)。
TAB=$'	'
TTL_DEFAULT=package/lean/default-settings/files/zzz-default-settings
TTL_PAT="^${TAB}set system\.@system\[0\]\.ttylogin=1\$"
grep -q "$TTL_PAT" "$TTL_DEFAULT" \
	|| sed -i "/^[[:space:]]*delete system\.ntp\.server\$/a\\${TAB}set system.@system[0].ttylogin=1" "$TTL_DEFAULT"
grep -q "$TTL_PAT" "$TTL_DEFAULT" \
	|| { echo "!! ttylogin 注入失败(上游 zzz-default-settings 结构已变), 中止编译"; exit 1; }
echo "== 控制台登录: $(grep -c 'set system.@system\[0\].ttylogin=1' "$TTL_DEFAULT") 处注入, $TTL_DEFAULT =="

# ===== 添加权威插件源 =====
git clone --depth 1 -b master https://github.com/kenzok8/openwrt-packages package/kenzok8 || { echo "!! kenzok8/openwrt-packages clone 失败"; exit 1; }
git clone --depth 1 -b master https://github.com/kenzok8/small package/kenzok8-small || { echo "!! kenzok8/small clone 失败"; exit 1; }

# ===== geo2txt 补拉：luci-app-mosdns ≥1.7.12 的新依赖（2026-09-03 修复）=====
# 根因: kenzok8/small 同步 luci-app-mosdns 时漏带上游 sbwml/luci-app-mosdns
#       仓库里的 geo2txt 兄弟包 → package/install 阶段报:
#       pkg_hash_check_unresolved: cannot find dependency geo2txt for luci-app-mosdns
# 方案: 从 sbwml 官方 v5 分支克隆后拷贝 geo2txt 目录（同 filetransfer 的 clone+cp 做法，
#       sparse-checkout 在 CI 不稳定不用）
git clone --depth 1 --single-branch -b v5 \
	https://github.com/sbwml/luci-app-mosdns.git /tmp/mosdns-upstream || { echo "!! sbwml/luci-app-mosdns clone 失败"; exit 1; }
MOSDNS_SHA="$(git -C /tmp/mosdns-upstream rev-parse HEAD 2>/dev/null || true)"
[ -n "$MOSDNS_SHA" ] || { echo "!! 无法读取 sbwml/luci-app-mosdns HEAD"; exit 1; }
cp -r /tmp/mosdns-upstream/geo2txt package/kenzok8-small/geo2txt
printf 'sbwml/luci-app-mosdns (geo2txt): %s\n' "$MOSDNS_SHA" >> "$SOURCE_EXTRA"
rm -rf /tmp/mosdns-upstream

# ===== 默认IP 192.168.50.2 =====
CONFIG_GENERATE="package/base-files/files/bin/config_generate"
[ -f "$CONFIG_GENERATE" ] || { echo "!! 找不到 $CONFIG_GENERATE"; exit 1; }
sed -i "s/192.168.1.1/192.168.50.2/g" "$CONFIG_GENERATE"
grep -q '192\.168\.50\.2' "$CONFIG_GENERATE" || { echo "!! 默认 IP 未改写为 192.168.50.2"; exit 1; }

# ===== 主机名 Openwrt =====
sed -i "s/hostname='LEDE'/hostname='Openwrt'/g" "$CONFIG_GENERATE"
grep -q "hostname='Openwrt'" "$CONFIG_GENERATE" || { echo "!! 默认主机名未改写为 Openwrt"; exit 1; }
if grep -q "hostname='LEDE'" "$CONFIG_GENERATE"; then
	echo "!! 默认主机名仍残留 hostname='LEDE'"
	exit 1
fi

# ===== 删除 feeds 冲突包（用权威源/官方源替换）=====
rm -rf feeds/luci/applications/luci-app-openclash
rm -rf feeds/luci/applications/luci-app-passwall
rm -rf feeds/luci/applications/luci-app-passwall2
rm -rf feeds/luci/applications/luci-app-mosdns
rm -rf feeds/luci/applications/luci-app-adguardhome
rm -rf feeds/packages/net/mosdns
rm -rf package/kenzok8-small/luci-app-passwall2

# 删除 kenzok8/small 里自带的 openclash/ssr-plus，用官方最新源替换 =====
rm -rf package/kenzok8-small/luci-app-openclash
rm -rf package/kenzok8-small/luci-app-ssr-plus

# 2026-09-04: kenzok8/small 9/3 新加入 clashoo(mihomo runtime wrapper)
# 其 luci-i18n-clashoo-zh-cn 写死 DEFAULT:=LUCI_LANG_zh_Hans||(ALL&&m)
# → defconfig 自动勾入 → 服务页莫名多 clashoo；这里直接删源，杜绝自动带入
rm -rf package/kenzok8-small/clashoo
rm -rf package/kenzok8-small/luci-app-clashoo

# kenzok8 的 argon 主题/配置与 feeds/luci 冲突，且依赖不存在的 wget-any
# feeds/luci (coolsnowwolf) 已自带 argon，删除 kenzok8 版本避免递归依赖
rm -rf package/kenzok8/luci-theme-argon
rm -rf package/kenzok8/luci-app-argon-config

# ===== luci-mod-status 概览页说明 =====
# LEDE openwrt-25.12 的 luci-mod-status 用 ucode template (index.ut) + JS 视图
# .ut 优先级 > .htm，所以 autocore 的 index.htm 不会被 LuCI 使用
# autocore index.htm 依赖 luci.tools.status（openwrt-25.12 已删除此模块）
# 删 index.ut 会导致 LuCI 回退到 .htm → 报错，所以不要删 index.ut
# 自定义概览页内容通过修改 JS 视图实现（在工作流 yml 中处理）

# ===== 官方源 clone =====
git clone --depth 1 -b master https://github.com/vernesong/OpenClash.git package/openclash || { echo "!! OpenClash clone 失败"; exit 1; }
git clone --depth 1 -b master https://github.com/fw876/helloworld.git package/helloworld || { echo "!! helloworld clone 失败"; exit 1; }

# ===== kenzok8/openwrt-packages 嵌套目录修复 =====
# kenzok8 仓库有些包存在 pkg/pkg/Makefile 嵌套，编译系统会跳过
for dir in package/kenzok8/*/; do
    base=$(basename "$dir")
    if [ -d "$dir/$base" ] && [ -f "$dir/$base/Makefile" ]; then
        if ! mv "$dir/$base"/* "$dir/"; then
            echo "!! 嵌套包迁移失败: $dir/$base"
            exit 1
        fi
        [ -f "$dir/Makefile" ] || { echo "!! 嵌套包迁移后缺少 $dir/Makefile"; exit 1; }
        rm -rf "${dir:?}/${base:?}"
    fi
done

# ===== 补回 buildroot 扫描签名（2026-10-21）=====
# buildroot 收录一个包只认一句话（include/scan.mk）:
#   find -L package -name Makefile | xargs grep -aHE 'call (Build/DefaultTargets|BuildPackage|KernelPackage)'
# Makefile 里没有 "call BuildPackage" 字样的包根本不会进 tmp/.packageinfo,
# 于是 Kconfig 里没有它的符号, .config 里写了 =y 也会被静默丢弃 —— 不报错, 固件里就是没有。
# 2026-10-19 kenzok8 把 luci-app-adguardhome 末尾的签名注释和 $(eval ...) 一起删了,
# 结果 10-20 那版固件 ADH 连 LuCI 壳子都不见了(核心本来就不编)。
# 这里对 kenzok8 源整体兜底: 缺签名的补一行注释 + 一行 eval(重复 BuildPackage 无副作用)。
for mk in package/kenzok8/*/Makefile; do
	[ -f "$mk" ] || continue
	grep -qE 'call (BuildPackage|KernelPackage|Build/DefaultTargets)' "$mk" && continue
	pkg="$(sed -n 's/^PKG_NAME:=//p' "$mk" | head -1)"
	[ -n "$pkg" ] || pkg="$(basename "$(dirname "$mk")")"
	printf '\n# call BuildPackage - OpenWrt buildroot signature\n$(eval $(call BuildPackage,%s))\n' "$pkg" >> "$mk"
	echo "== 补回扫描签名: $pkg (上游 Makefile 缺 call BuildPackage) =="
done

# ===== AdGuard Home：删核心只留 LuCI 壳子 =====
# Lullaby 决定不预装 AGH 核心，只保留 luci-app 前端，之后自己下载配置
# 原因：AGH 核心随开机自启动（postinst enable + S95AdGuardHome），
# 没有 yaml 配置 → 走 web 向导 → 53 端口跟 dnsmasq 冲突 → DNS 异常
# uci-defaults 方案不可靠（postinst 在安装时就 enable 了，比 uci-defaults 早）

# 1. 删除 AGH 核心包源码（不编译核心二进制）
rm -rf package/kenzok8/adguardhome

# 2. 删除 luci-app-adguardhome 自带的预置 yaml
rm -f package/kenzok8/luci-app-adguardhome/root/etc/AdGuardHome.yaml

# 3. 修改 luci-app Makefile：
#    - 删掉 postinst 里的 enable（自启动根因）
#    - INCLUDE_binary 默认 y→n（不默认打包核心）
#    - 删掉 LUCI_DEPENDS 里的核心依赖声明
AGH_LUCI_MK="$(find package/kenzok8 -path '*/luci-app-adguardhome/Makefile' -print -quit 2>/dev/null)"
if [ -n "$AGH_LUCI_MK" ] && [ -f "$AGH_LUCI_MK" ]; then
	sed -i '/define Package\/luci-app-adguardhome\/postinst/,/^endef$/d' "$AGH_LUCI_MK"
	# 只改 INCLUDE_binary 这个 config 块, 避免上游新增其它 default y 时被一起关掉。
	sed -i '/^config PACKAGE_\$(PKG_NAME)_INCLUDE_binary/,/^config /{s/^\([[:space:]]*default[[:space:]]*\)y[[:space:]]*$/\1n/}' "$AGH_LUCI_MK"
	# 2026-10-28: 原来按 /INCLUDE_binary:adguardhome/d 删整行, 而上游这一行是
	#   LUCI_DEPENDS:=+ca-certs +curl +wget-ssl +PACKAGE_$(PKG_NAME)_INCLUDE_binary:adguardhome
	# 删整行会把 ca-certs/curl/wget-ssl 一起丢掉 —— 当前只是被 target 默认包(curl)和
	# luci-app-autoupdate 的 +wget-ssl 偶然兜住; 一旦关掉 OTA, ADH 的"更新核心"就下不动。
	# 只摘掉那一个条件依赖, 其余保留。
	sed -i 's|+PACKAGE_\$(PKG_NAME)_INCLUDE_binary:adguardhome||' "$AGH_LUCI_MK"
	grep -q 'LUCI_DEPENDS:=.*ca-certs.*curl.*wget-ssl' "$AGH_LUCI_MK" || {
		echo "!! AdGuardHome 的 LUCI_DEPENDS 没保住 ca-certs/curl/wget-ssl: $(grep -n 'LUCI_DEPENDS' "$AGH_LUCI_MK" | head -1)"
		exit 1
	}
	if grep -q 'INCLUDE_binary:adguardhome' "$AGH_LUCI_MK"; then
		echo "!! AdGuardHome 的 INCLUDE_binary 条件依赖没摘掉(缺省会连核心一起编)"
		exit 1
	fi
	if ! awk '
		index($0, "config PACKAGE_$(PKG_NAME)_INCLUDE_binary") == 1 { inblk = 1; next }
		inblk && $0 ~ /^config / { exit }
		inblk && $0 ~ /^[[:space:]]*default[[:space:]]+n[[:space:]]*$/ { found = 1 }
		END { exit(found ? 0 : 1) }
	' "$AGH_LUCI_MK"; then
		echo "!! AdGuardHome 的 INCLUDE_binary 默认值不是 n(核心会被无条件打包)"
		exit 1
	fi
fi
# 4. 2026-10-28: 删除失效的 update_core.sh 架构 sed。
# 上游 detect_arch() 现在已包含 x86_64|x86-64|amd64, 原来的 ^x86)$ 锚点匹配不到;
# 留着只会让人误以为补丁生效, 实际是死代码。

# ===== MosDNS v5 依赖保障 =====
# kenzok8/small 的 luci-app-mosdns 现为 v1.7.12（2026-09 实测），依赖：
# +mosdns +uclient-fetch +v2ray-geoip +v2ray-geosite +geo2txt +ucode
# mosdns/v2ray-geoip/v2ray-geosite 在 package/kenzok8-small/ 内自带
# geo2txt 由本文件上方从 sbwml/luci-app-mosdns(v5) 补拉
# .config 已显式声明这些运行时依赖
# 注意：不能在这里替换 feeds/packages/lang/golang
# 因为第二次 feeds update -a 会重置该目录

# ===== 修复 luci getFeatures 正则（2026-09-06 初修 / 2026-09-11 修正）=====
# 症状A(9/6): LuCI 接口→lan→DHCP 常规里 force、DHCP-Options 等 dnsmasq-only 选项消失
# 症状B(9/11, 由 A 的错误修法引入): LuCI 报 RPCError
#   "RPC call to luci/getFeatures failed with error -32000: Object not found"
#   —— rpcd 里整个 luci 对象都没了(ttyd/文件传输等所有 luci.* 依赖一起遭殃)
# 根因: coolsnowwolf/luci 把官方的 fd.read('line') 改成 fd.read('all') 读全文; 而 ucode
#   的 regex flag 只有 g/i/s, 且 s 的语义是**清掉 POSIX REG_NEWLINE**(^/$ 只锚整串、
#   点号吃换行), 与 "multiline" 的直觉相反 → /^Compile time options: (.+)$/s 永远匹配
#   不上(dnsmasq --version 首行是版本号) → result.dnsmasq 为空 →
#   hasSystemFeature('dnsmasq')=false → 选项被藏 (odhcpd 段有 result.odhcpd=false 兜底)
# 9/6 的错误修法: 给两处加 m flag。ucode 不认 m, 多余字符让整个 ucode 文件解析失败 →
#   rpcd 加载不了 luci 对象 → 所有 luci.* RPC 报 -32000 (9/11 固件实测故障)
# 正解(9/11): 直接**去掉那个 s** —— 不加任何 flag 时 ucode 就是 REG_NEWLINE 语义
#   (^/$ 按行锚定、点号不吃换行), 正是这里需要的行为
# 自检: 两处正则各查一次 + 严禁残留 m flag(再犯就是整个 rpcd ucode 崩)
LUCI_RPC_LUCI=feeds/luci/modules/luci-base/root/usr/share/rpcd/ucode/luci
if [ -f "$LUCI_RPC_LUCI" ]; then
	sed -i 's#\$/sm#\$/#g; s#\$/s#\$/#g' "$LUCI_RPC_LUCI"
	# 自检(2026-09-20 改负向断言): 不再要求"修后字面量存在"——上游 2026-09-13 6409fcb1
	#   已自行把 dnsmasq 处改成 /Compile time options: ([^\n]+)/, 旧写法 grep 字面量必然失配 → 误杀编译
	if grep -qE '\$/[a-z]*[sm]' "$LUCI_RPC_LUCI"; then
		echo "!! luci rpcd ucode 残留 s/m flag(ucode 只认 g/i/s; s 会关掉按行锚定, m 会让 rpcd 整个加载失败), 中止"; exit 1
	fi
	grep -q 'getFeatures' "$LUCI_RPC_LUCI" || { echo "!! luci getFeatures 段缺失(上游结构漂移?), 中止"; exit 1; }
	echo "== luci getFeatures 正则修正完成(去 s flag; 兼容上游自修形态 ([^\n]+)) =="
fi

# ===== 翻译微调 =====
sed -i 's/"管理权"/"改密码"/g' feeds/luci/modules/luci-base/po/zh_Hans/base.po

# ===== 菜单归类调整 =====

# --- 访问控制 → 系统/管控 菜单 ---
sed -i 's/services/control/g' feeds/luci/applications/luci-app-accesscontrol/luasrc/controller/mia.lua 2>/dev/null || true
sed -i 's/services/control/g' feeds/luci/applications/luci-app-accesscontrol/luasrc/view/mia/mia_status.htm 2>/dev/null || true
sed -i 's|admin/services|admin/control|g' feeds/luci/applications/luci-app-accesscontrol/root/usr/share/luci/menu.d/luci-app-accesscontrol.json 2>/dev/null || true

# --- OpenList → NAS 菜单 ---
sed -i 's|admin/services/openlist|admin/nas/openlist|g' feeds/luci/applications/luci-app-openlist/root/usr/share/luci/menu.d/luci-app-openlist.json 2>/dev/null || true

# --- NAS 类别标题 → 网络储存 (2026-09-06) ---
# luci-base.json 把 admin/nas 标题写死 "NAS"(JSON title 字面显示, po 无 NAS 条目不走翻译)
# → LuCI 侧栏显示英文 "NAS"；用户要求中文"网络储存"(与 GFW 标题改法同款)
sed -i 's/"title": "NAS"/"title": "网络储存"/g' feeds/luci/modules/luci-base/root/usr/share/luci/menu.d/luci-base.json 2>/dev/null || true
grep -q '"title": "网络储存"' feeds/luci/modules/luci-base/root/usr/share/luci/menu.d/luci-base.json 2>/dev/null || echo "!! NAS→网络储存 标题替换未生效(上游结构漂移?)"

# --- 文件浏览器 → 服务菜单 (从 NAS 移过来) ---

# --- Wol → 网络菜单 ---
sed -i 's/services/network/g' feeds/luci/applications/luci-app-wol/root/usr/share/luci/menu.d/luci-app-wol.json 2>/dev/null || true

# --- nlbwmon → 网络菜单 ---
sed -i 's/services/network/g' feeds/luci/applications/luci-app-nlbwmon/root/usr/share/luci/menu.d/luci-app-nlbwmon.json 2>/dev/null || true

# --- ttyd → 系统菜单 ---
sed -i 's/services/system/g' feeds/luci/applications/luci-app-ttyd/root/usr/share/luci/menu.d/luci-app-ttyd.json 2>/dev/null || true

# ===== GFW 菜单归类 =====
# 修改 LuCI 内置 VPN 类别名称 → GFW
sed -i 's/"title": "VPN"/"title": "GFW"/g' feeds/luci/modules/luci-base/root/usr/share/luci/menu.d/luci-base.json 2>/dev/null || true
sed -i '/^msgid "VPN"$/,/^msgstr/s/^msgstr "VPN"/msgstr "GFW"/' feeds/luci/modules/luci-base/po/zh_Hans/base.po 2>/dev/null || true

# ⚠️ GFW 父类别 = luci-base 内置 admin/vpn(上方已把标题 VPN→GFW), 无需插入
# (旧版插入 entry({"admin","vpn"},firstchild()...) 的模式 services"} 永无匹配
#  —— entry 实际形态是 services", (后面跟逗号) —— 属死代码, 已删)

# --- 精确迁移函数 (2026-09-04) ---
# 旧版 find+sed 's/services/vpn/g' 是无差别全词替换, 上游实测会误伤:
#   * OpenClash 英文文案 "...related services for routing..." → "related vpn"
#   * settings.lua translate 注释、controller 里 pending_services 等服务列表变量
# 新版只替换 LuCI admin 路径引用五种形态, 文案/变量一概不碰:
#   {"admin", "services"..} / ("admin", "services"..) / 'admin','services'
#   admin/services 斜杠路径 / CSS data-page="admin-services-*" / [[admin]],[[services]]
# 替换后自检: 仍残留 admin 路径形态 → 上游源码结构漂移, 中止编译(防静默漏迁移)
gfw_migrate() {
	local dir="$1" name="$2"
	find "$dir" -type f \( -name '*.lua' -o -name '*.htm' -o -name '*.js' \) \
		-exec sed -i \
		-e 's/"admin", "services"/"admin", "vpn"/g' \
		-e "s/'admin', 'services'/'admin', 'vpn'/g" \
		-e "s/'admin','services'/'admin','vpn'/g" \
		-e 's|admin/services|admin/vpn|g' \
		-e 's/admin-services-/admin-vpn-/g' \
		-e 's/\[\[admin\]\], \[\[services\]\]/[[admin]], [[vpn]]/g' {} +
	local RESIDUAL
	RESIDUAL=$(find "$dir" -type f \( -name '*.lua' -o -name '*.htm' -o -name '*.js' \) \
		-exec grep -lE "\"admin\", \"services\"|admin/services|admin-services-|'admin', ?'services'" {} + 2>/dev/null) || true
	if [ -n "$RESIDUAL" ]; then
		echo "!! $name admin/services 迁移残留(上游结构可能漂移): $RESIDUAL"
		exit 1
	fi
	echo "== $name 菜单已迁移至 GFW(admin/vpn), 无残留 =="
}

# --- OpenClash → GFW 菜单 (vernesong 官方源) ---
OC_CTRL=$(find package/openclash -path '*/controller/openclash.lua' -print -quit 2>/dev/null)
if [ -n "$OC_CTRL" ] && [ -f "$OC_CTRL" ]; then
	gfw_migrate package/openclash OpenClash
fi

# --- PassWall → GFW 菜单 (kenzok8/small) ---
PW_CTRL=$(find package/kenzok8-small -path '*/controller/passwall.lua' -print -quit 2>/dev/null)
if [ -n "$PW_CTRL" ] && [ -f "$PW_CTRL" ]; then
	gfw_migrate package/kenzok8-small/luci-app-passwall PassWall
fi

# --- SSR-Plus → GFW 菜单 (fw876/helloworld) ---
# ⚠️ 9/5 run 33954986489 日志铁证: 编译走 feeds/helloworld/luci-app-ssr-plus
#    (make[3]: Entering directory '.../feeds/helloworld/luci-app-ssr-plus'),
#    diy clone 的 package/helloworld 是第二副本未被编译选中 → 旧代码只迁 package/ 版 = 无效,
#    SSRPLUS 实测仍挂服务菜单。真实编译源 + diy 副本都迁(各自独立文件, 幂等)。
#    feeds 区 sed 在二次 feeds update 后保留生效(同 GFW 分类改名/OpenList 迁移机制)。
SSR_CTRL=$(find feeds/helloworld/luci-app-ssr-plus package/helloworld/luci-app-ssr-plus \
	-path '*/controller/shadowsocksr.lua' -print -quit 2>/dev/null)
if [ -n "$SSR_CTRL" ] && [ -f "$SSR_CTRL" ]; then
	for SSR_DIR in feeds/helloworld/luci-app-ssr-plus package/helloworld/luci-app-ssr-plus; do
		[ -d "$SSR_DIR" ] || continue
		gfw_migrate "$SSR_DIR" SSR-Plus
	done
fi

# --- MosDNS → GFW 菜单 (kenzok8/small, JS-based, 使用 menu.d JSON) ---
sed -i 's|admin/services/mosdns|admin/vpn/mosdns|g' package/kenzok8-small/luci-app-mosdns/root/usr/share/luci/menu.d/luci-app-mosdns.json 2>/dev/null || true

# --- ZeroTier & IPSec → LEDE feeds openwrt-25.12 已在 admin/vpn/，无需修改 ---

# ===== AdGuard Home 只留 LuCI 壳子，核心已删除 =====

# ===== 权限修复 =====
chmod -R a+rX package/kenzok8 package/kenzok8-small package/openclash package/helloworld feeds/luci/applications/luci-app-filetransfer

# ===== MosDNS 版本修复 + 启动优化 =====
# ⚠️ 真实版本格局(2026-09-05 run 日志 + GitHub 实测):
#   - helloworld feed(fw876/helloworld, feeds.conf 自带): mosdns 5.3.4-1, 仅 203-205 补丁
#   - coolsnowwolf feeds/packages/net/mosdns: 5.3.4-1, 仅 203-205 补丁
#   - kenzok8/small(package/kenzok8-small/mosdns): 5.3.4-r12, patches 203-222,
#     216-222 = stats_api 插件(luci-app-mosdns v1.7.12 默认生成 config 所需)
# feeds install -a -f 时 helloworld 会 "Overriding core package 'mosdns' with version
# from helloworld" 顶掉 core → 不处理则固件编到原版 → stats_api FATAL crash loop。
# 本文件的 rm 跑在 workflow 第二次 feeds update -a 之前会被还原, 真正删除+自检在
# .github/workflows/compile-openwrt.yml「加载设置」步骤(feeds install 之后)。
# 下方 mosdns init 的 sed 在 diy-part 阶段对 kenzok8-small 生效, 缓存重放由 yml 兜底。
# mosdns init START=75 在 x86 设备上启动太早导致 DNS 重定向失败
# 降低启动优先级: START=75 → START=99，确保网络就绪后再启动
# 参考: https://github.com/sbwml/luci-app-mosdns/issues/253
MOSDNS_INIT="$(find package/kenzok8-small -path '*/init.d/mosdns' -print -quit 2>/dev/null)"
if [ -n "$MOSDNS_INIT" ] && [ -f "$MOSDNS_INIT" ]; then
	sed -i 's/^START=75$/START=99/' "$MOSDNS_INIT"
	# 确保默认配置文件路径为 /var/etc/mosdns.json（UCI 自动生成模式）
	sed -i 's|^CONF=.*|CONF="/var/etc/mosdns.json"|' "$MOSDNS_INIT"
	# 2026-09-04: 上游 generate_config() 生成 /var/etc/mosdns.json 时带 log.size 键,
	# 老固件曾编入不带 size 支持的 mosdns → FATAL "'log' has invalid keys: size" crash loop
	# 只删 json_add_string 行: 原版/补丁版二进制都兼容
	# (config_get log_size 保留——纯读取无副作用, 且 LuCI 界面"日志大小"项仍有效)
	sed -i '/json_add_string "size" "\$log_size"/d' "$MOSDNS_INIT"
	# 2026-10-28: 上面三条 sed 全是"按上游字面量替换", kenzok8/small 每天同步, 一旦写法变了
	# 就静默失效 —— 后果分别是开机 DNS 重定向失败 / mosdns 读错配置 / crash loop, 三种都表现为
	# "偶尔断流"。改为逐条断言, 不通过就中止构建而不是产出一个会断 DNS 的固件。
	grep -qx 'START=99' "$MOSDNS_INIT" || {
		echo "!! mosdns init 的 START 未改成 99(上游写法变了): $(grep -n '^START=' "$MOSDNS_INIT" | head -1)"
		exit 1
	}
	grep -qx 'CONF="/var/etc/mosdns.json"' "$MOSDNS_INIT" || {
		echo "!! mosdns init 的 CONF 未指向 /var/etc/mosdns.json: $(grep -n '^CONF=' "$MOSDNS_INIT" | head -1)"
		exit 1
	}
	if grep -qF 'json_add_string "size" "$log_size"' "$MOSDNS_INIT"; then
		echo "!! mosdns init 仍会注入 log.size 键(旧 mosdns 二进制会 crash loop)"
		exit 1
	fi
else
	echo "!! 未找到 mosdns 的 init 脚本(package/kenzok8-small 结构变了), 跳过 START/CONF 修补会断 DNS"
	exit 1
fi

# ===== 概览页修复：board.json 定义网络拓扑 =====
# LEDE openwrt-25.12 用 DSA 模式，br-lan 端口由 board.json 定义
# 没有 board.json → config_generate 只把 eth0 加入 br-lan
# 有 board.json → 系统根据 network.ports 自动配置 br-lan 包含的所有端口
# J4125: 4x i225-V 2.5G, eth0/eth2/eth3 = LAN, eth1 = WAN
mkdir -p target/linux/x86/base-files/etc
cat > target/linux/x86/base-files/etc/board.json << 'BJEOF'
{
  "model": {
    "id": "x86-64",
    "name": "J4125 x86_64 Router"
  },
  "network": {
    "lan": {
      "protocol": "static",
      "ports": [
        "eth0",
        "eth2",
        "eth3"
      ]
    },
    "wan": {
      "protocol": "dhcp",
      "ports": [
        "eth1"
      ]
    }
  }
}
BJEOF

# ===== 2026-10-17: board.json 结构自检(JSON 合法 / 四口齐全 / 端口不重复 / WAN=eth1) =====
# 映射写错或漏口的后果: WAN 口被并进 br-lan → 环路 / LAN 全断, 只能靠实机救。
python3 - <<'PY' || { echo "!! board.json 自检失败"; exit 1; }
import json
p = "target/linux/x86/base-files/etc/board.json"
d = json.load(open(p, encoding="utf-8"))
net = d["network"]
lan, wan = net["lan"]["ports"], net["wan"]["ports"]
allp = lan + wan
assert len(allp) == len(set(allp)), f"端口重复: {allp}"
assert set(allp) == {"eth0", "eth1", "eth2", "eth3"}, f"端口集合不符: {allp}"
assert wan == ["eth1"], f"WAN 必须是 eth1, 实际 {wan}"
assert lan == ["eth0", "eth2", "eth3"], f"LAN 必须 eth0/eth2/eth3, 实际 {lan}"
print(f"== board.json OK: LAN={lan} WAN={wan} ==")
PY

# ===== x86 generic 板型网口注册 =====
# ⚠️ 已删除：02_network sed 注入和 network config sed
# 根因：sed 的 \n 转义在 dash/sh 下不生效为换行，导致 02_network 脚本语法错误
#       → board.d 执行失败 → 网络配置生成异常 → kmodloader 卡住
# board.json 已定义 network.ports，config_generate 会读取并配置 br-lan
# 不需要额外修改 02_network 和 /etc/config/network

# ===== 固件编译日期（精确到时分）=====
# openwrt-25.12 概览页用 JS 视图（index.ut + 10_system.js）
# 编译时间通过 yml 工作流中的 sed 插入 10_system.js 实现
# yml 中 Compile_Date 环境变量已在 "加载设置" 步骤设置
# 不需要在此脚本中设置 COMPILE_TIME

# ===== 修复 luci-theme-argon 依赖 =====
sed -i 's/+@wget-any //g' feeds/luci/themes/luci-theme-argon/Makefile 2>/dev/null || true

# --- 系统菜单→文件传输（上传+安装ipk）---
# luci-app-filetransfer 在 coolsnowwolf/luci master 分支，openwrt-25.12 已移除
# ⚠️ 必须同时获取 luci-lib-fs（filetransfer 的依赖），否则编译缺少依赖被跳过
# ⚠️ 必须拷贝到 feeds/luci/applications/ 而非 package/，因为 Makefile 里的
# `include ../../luci.mk` 是相对 feeds/luci/applications/ 的路径
# ⚠️ 必须添加 menu.d JSON，LuCI 23.05+ 的菜单树从 menu.d 生成，缺了菜单不显示
# ⚠️ 必须添加 ACL 权限文件，否则 rpcd 不授权页面访问
# 不用 sparse-checkout（CI 环境经常失败），clone depth 1 后直接 cp
git clone --depth 1 --single-branch -b master \
	https://github.com/coolsnowwolf/luci.git /tmp/ft-luci || { echo "!! coolsnowwolf/luci clone 失败"; exit 1; }
LUCI_SHA="$(git -C /tmp/ft-luci rev-parse HEAD 2>/dev/null || true)"
[ -n "$LUCI_SHA" ] || { echo "!! 无法读取 coolsnowwolf/luci HEAD"; exit 1; }
# 2026-10-28: 先删除目标再拷贝。若上游 feed 以后重新加入同名包,
# `cp -r src dest/` 会嵌套成 dest/src/, 导致实际编译的是旧版。
rm -rf feeds/luci/applications/luci-app-filetransfer feeds/luci/libs/luci-lib-fs
cp -r /tmp/ft-luci/applications/luci-app-filetransfer feeds/luci/applications/
cp -r /tmp/ft-luci/libs/luci-lib-fs feeds/luci/libs/
printf 'coolsnowwolf/luci (luci-app-filetransfer, luci-lib-fs): %s\n' "$LUCI_SHA" >> "$SOURCE_EXTRA"
# 2026-10-28: 不要在这里删 /tmp/ft-luci —— 下面的 i18n 块还要从它复制
# po/zh-cn 或 po/zh_Hans/filetransfer.po; 删除动作移到 i18n 块之后。

# ⚠️ feeds 索引在 diy-part 之前就已生成(见日志 "Create index file './feeds/luci.index'"),
#    新拷进来的 luci-lib-fs 不在索引里 → filetransfer 依赖解析不到 →
#    编译期只告警、打包期 opkg 硬失败 (run 39067947542: package/install Error 255)。
#    修法: 只重建索引(不拉代码) + 显式安装 + 断言, 缺了当场失败而不是等 5 小时。
if [ -d feeds/luci/libs/luci-lib-fs ]; then
	./scripts/feeds update -i luci >/dev/null 2>&1 || {
		echo "!! 重建 luci feed 索引失败" >&2
		exit 1
	}
	./scripts/feeds install luci-lib-fs >/dev/null 2>&1 || true
	if [ ! -e package/feeds/luci/luci-lib-fs ]; then
		echo "!! luci-lib-fs 未安装到 package/feeds/luci, luci-app-filetransfer 依赖会缺失, 中止构建" >&2
		exit 1
	fi
else
	echo "!! feeds/luci/libs/luci-lib-fs 不存在(上游目录结构可能已变), 中止构建" >&2
	exit 1
fi

# 2026-10-28: 不要再用 13 条手写 .po 覆盖上游完整翻译。
# 上游 coolsnowwolf/luci 的 po/zh-cn 或 po/zh_Hans 里是完整 18 条, 包含
# "Couldn't open file:" / "File name" / "Size" 等页面常用串; 之前删掉它
# 只留手写条目, 结果很多文字仍是英文。
# 注意: 上游 master 新目录是 po/zh_Hans, 旧目录是 po/zh-cn, 两个都要探测;
# 之前只找 zh-cn, 找不到就 fallback 成 header+7 条, 结果 .lmo 只有 7 条。
FT_PO_SRC=""
for cand in \
	"/tmp/ft-luci/applications/luci-app-filetransfer/po/zh-cn/filetransfer.po" \
	"/tmp/ft-luci/applications/luci-app-filetransfer/po/zh_Hans/filetransfer.po"; do
	[ -f "$cand" ] && { FT_PO_SRC="$cand"; break; }
done
[ -n "$FT_PO_SRC" ] || {
	echo "!! 找不到 filetransfer 的完整 po(zh-cn/zh_Hans 都不存在), 拒绝只发 7 条残缺翻译" >&2
	exit 1
}
FT_PO_DST="feeds/luci/applications/luci-app-filetransfer/po/zh_Hans/filetransfer.po"
mkdir -p "$(dirname "$FT_PO_DST")"
sed 's/^"Language: zh_CN\\n"$/"Language: zh_Hans\\n"/' "$FT_PO_SRC" > "$FT_PO_DST"
# 旧 header 可能是 Language: zh_CN; 统一成 zh_Hans(文件名/包名仍是 zh-cn)
sed -i 's/^"Language: zh_CN\\n"$/"Language: zh_Hans\\n"/' "$FT_PO_DST"

append_msg() {
	grep -qF "msgid \"$1\"" "$FT_PO_DST" || \
		printf '\nmsgid "%s"\nmsgstr "%s"\n' "$1" "$2" >> "$FT_PO_DST"
}
append_msg "Delete" "删除"
append_msg "Install ipk file ?" "安装 ipk 文件？"
append_msg "Submit" "提交"
append_msg "Upload and Install ipk File" "上传并安装 ipk 文件"
append_msg "Upload File" "上传文件"
append_msg "Upload log" "上传日志"
append_msg "Uploaded Files" "已上传的文件"

# 防回归: 完整 po 至少 10 条, 且必须有 FileTransfer; 否则说明又 fallback 了。
[ "$(grep -c '^msgid ' "$FT_PO_DST")" -ge 10 ] || {
	echo "!! filetransfer 翻译只有 $(grep -c '^msgid ' "$FT_PO_DST") 条, 疑似 fallback" >&2
	exit 1
}
grep -q '^msgid "FileTransfer"$' "$FT_PO_DST" || {
	echo "!! filetransfer 翻译缺 FileTransfer 条目" >&2
	exit 1
}

# 旧版 po/zh-cn 与 po/zh_Hans 会生成同名 i18n 包, 只保留 zh_Hans
rm -rf feeds/luci/applications/luci-app-filetransfer/po/zh-cn

# menu.d 的 title 走 luci-base 域, 补一条确保顶部菜单也是“文件传输”
BASE_PO="feeds/luci/modules/luci-base/po/zh_Hans/base.po"
if [ -f "$BASE_PO" ] && ! grep -q '^msgid "FileTransfer"$' "$BASE_PO"; then
	printf '\nmsgid "FileTransfer"\nmsgstr "文件传输"\n' >> "$BASE_PO"
fi

# i18n 块已用完 /tmp/ft-luci, 现在清理
rm -rf /tmp/ft-luci

# --- 添加 menu.d JSON（LuCI 23.05+ 菜单树依赖 menu.d，缺了菜单不显示）---
mkdir -p feeds/luci/applications/luci-app-filetransfer/root/usr/share/luci/menu.d
cat > feeds/luci/applications/luci-app-filetransfer/root/usr/share/luci/menu.d/luci-app-filetransfer.json << 'MDEOF'
{
	"admin/system/filetransfer": {
		"title": "文件传输",
		"order": 89,
		"action": {
			"type": "view",
			"path": "filetransfer"
		},
		"depends": {
			"acl": [
				"luci-app-filetransfer"
			]
		}
	}
}
MDEOF

# --- 添加 ACL 权限文件（rpcd 需要授权才能访问页面）---
mkdir -p feeds/luci/applications/luci-app-filetransfer/root/usr/share/rpcd/acl.d
cat > feeds/luci/applications/luci-app-filetransfer/root/usr/share/rpcd/acl.d/luci-app-filetransfer.json << 'ACLEOF'
{
	"luci-app-filetransfer": {
		"description": "Grant access to FileTransfer",
		"read": {
			"ubus": {
				"file": [
					"list",
					"read",
					"stat"
				]
			}
		},
		"write": {
			"cgi-io": [
				"upload",
				"download"
			],
			"ubus": {
				"file": [
					"list",
					"read",
					"write",
					"remove",
					"exec"
				]
			},
			"file": {
				"/tmp/upload": [
					"list",
					"read",
					"write"
				]
			}
		}
	}
}
ACLEOF

# --- UPnP 翻译 ---
sed -i 's/msgstr "UPnP"/msgstr "UPnP设置"/g' feeds/luci/applications/luci-app-upnp/po/zh_Hans/upnp.po 2>/dev/null || true

# ===== 源码完整性检查（2026-09-03）=====
# 9/2 教训: OpenClash 克隆被 GitHub 掐断(early EOF, 挂1h后失败)但脚本无 set -e,
# 继续跑 → defconfig 静默丢弃 luci-app-openclash → 差点编出没有 OpenClash 的固件
# 任何源缺失立即中止, 别浪费 4 小时编残废固件
for f in \
  package/kenzok8/luci-app-adguardhome/Makefile \
  package/kenzok8-small/luci-app-mosdns/Makefile \
  package/kenzok8-small/geo2txt/Makefile \
  package/openclash/luci-app-openclash/Makefile \
  package/helloworld/luci-app-ssr-plus/Makefile \
  feeds/luci/applications/luci-app-filetransfer/Makefile \
  feeds/luci/libs/luci-lib-fs/Makefile; do
  [ -f "$f" ] || { echo "!! 缺少 $f — 上游源克隆/同步失败，中止编译"; exit 1; }
done
echo "== 关键源码完整性检查通过 =="

# ===== Intel 微码早期加载 (2026-12-16) =====
# 背景: 内核走 late loading 时, 启动早期仍会暴露 RFDS 等微码修订; 需要 GRUB 阶段
# 通过 initrd 提前加载。方案:
#   1) intel-microcode 包用 iucode-tool 生成 earlyfw cpio, 安装到 /boot/intel-ucode.img
#   2) x86 镜像 Build/combined 会把根文件系统的 /boot/ 复制进启动分区
#   3) GRUB 正常启动项在 linux 后加 initrd /boot/intel-ucode.img, 并去掉 noinitrd
# failsafe 启动项保持 noinitrd 不动。所有插入点都做断言, 上游结构变化就中止构建。
MICROCODE_MK=package/firmware/intel-microcode/Makefile
GRUB_PC_CFG=target/linux/x86/image/grub-pc.cfg
GRUB_EFI_CFG=target/linux/x86/image/grub-efi.cfg
IMAGE_MK=target/linux/x86/image/Makefile
for f in "$MICROCODE_MK" "$GRUB_PC_CFG" "$GRUB_EFI_CFG" "$IMAGE_MK"; do
    [ -f "$f" ] || { echo "!! 微码修复所需文件缺失: $f"; exit 1; }
done
grep -qE '(^|[[:space:]])intel-microcode([[:space:]]|$)' target/linux/x86/Makefile || {
    echo "!! intel-microcode 不在 x86 默认包列表, 微码不会进固件"; exit 1; }
grep -q 'STAGING_DIR_ROOT)/boot/' "$IMAGE_MK" || {
    echo "!! x86 镜像不再复制根文件系统的 /boot/, 微码 earlyfw 不会进入启动分区"; exit 1; }

# --- intel-microcode: 生成 earlyfw 并安装到 /boot ---
if ! grep -qF -- '--write-earlyfw=$(PKG_BUILD_DIR)/intel-ucode.img' "$MICROCODE_MK"; then
    awk '
        { print }
        /--write-firmware=.*intel-ucode-ipkg/ {
            print "\t$(STAGING_DIR)/../host/bin/iucode_tool -q \\"
            print "\t\t--write-earlyfw=$(PKG_BUILD_DIR)/intel-ucode.img $(PKG_BUILD_DIR)/$(MICROCODE).bin"
            added = 1
        }
        END { exit(added ? 0 : 1) }
    ' "$MICROCODE_MK" > "$MICROCODE_MK.tmp" || {
        rm -f "$MICROCODE_MK.tmp"
        echo "!! 未找到 intel-microcode 的 --write-firmware 命令(上游结构已变)"; exit 1; }
    mv "$MICROCODE_MK.tmp" "$MICROCODE_MK"
fi
if ! grep -qF -- '$(INSTALL_DATA) $(PKG_BUILD_DIR)/intel-ucode.img $(1)/boot/intel-ucode.img' "$MICROCODE_MK"; then
    awk '
        { print }
        /INSTALL_DATA.*intel-ucode-ipkg/ {
            print "\t$(INSTALL_DIR) $(1)/boot"
            print "\t$(INSTALL_DATA) $(PKG_BUILD_DIR)/intel-ucode.img $(1)/boot/intel-ucode.img"
            added = 1
        }
        END { exit(added ? 0 : 1) }
    ' "$MICROCODE_MK" > "$MICROCODE_MK.tmp" || {
        rm -f "$MICROCODE_MK.tmp"
        echo "!! 未找到 intel-microcode 的固件安装段(上游结构已变)"; exit 1; }
    mv "$MICROCODE_MK.tmp" "$MICROCODE_MK"
fi
grep -qF -- '--write-earlyfw=$(PKG_BUILD_DIR)/intel-ucode.img' "$MICROCODE_MK" || {
    echo "!! intel-microcode earlyfw 生成命令缺失"; exit 1; }
grep -qF -- '$(INSTALL_DATA) $(PKG_BUILD_DIR)/intel-ucode.img $(1)/boot/intel-ucode.img' "$MICROCODE_MK" || {
    echo "!! intel-microcode 的 /boot/intel-ucode.img 安装命令缺失"; exit 1; }

# --- GRUB: 仅正常启动项加载 earlyfw; failsafe 保留 noinitrd ---
patch_grub_ucode() {
    local cfg="$1"
    if grep -qF 'initrd /boot/intel-ucode.img' "$cfg"; then
        return 0
    fi
    awk '
        /^[[:space:]]*linux / {
            linux_count++
            if ($0 ~ /failsafe=true/) {
                failsafe_count++
            } else if (!patched) {
                if ($0 !~ /[[:space:]]noinitrd([[:space:]]|$)/) { bad = 1 }
                sub(/[[:space:]]+noinitrd([[:space:]]+|$)/, " ")
                print
                print "\tinitrd /boot/intel-ucode.img"
                patched = 1
                next
            }
        }
        { print }
        END {
            if (bad || linux_count != 2 || failsafe_count != 1 || patched != 1) exit 1
        }
    ' "$cfg" > "$cfg.tmp" || {
        rm -f "$cfg.tmp"
        echo "!! GRUB 模板结构不符合预期(需要 2 个 linux 启动项且主项含 noinitrd): $cfg"; exit 1; }
    mv "$cfg.tmp" "$cfg"
}
patch_grub_ucode "$GRUB_PC_CFG"
patch_grub_ucode "$GRUB_EFI_CFG"
for f in "$GRUB_PC_CFG" "$GRUB_EFI_CFG"; do
    [ "$(grep -cF 'initrd /boot/intel-ucode.img' "$f")" -eq 1 ] || {
        echo "!! $f 的 initrd 数量不是 1"; exit 1; }
    [ "$(grep -cF 'noinitrd' "$f")" -eq 1 ] || {
        echo "!! $f 的 noinitrd 不再只剩 failsafe 项"; exit 1; }
done
echo "== Intel 微码 early-initrd 修复完成: intel-ucode.img + GRUB initrd =="

# ===== 移除 LEDE 默认自带的旧 ddns-scripts 全家桶（2026-12-10）=====
# 背景: 仓库 .config 里只有 ddns-go 三项, 但 include/target.mk 的 DEFAULT_PACKAGES
# 默认带 "ddns-scripts_aliyun ddns-scripts_dnspod luci-app-ddns", defconfig 会无条件
# 把它们带进固件 —— 刷完后 LuCI 里会多出一个「动态 DNS」菜单和空实例, 与 ddns-go 并存。
# 影响: 202612101344 版固件 manifest 实测含 luci-app-ddns / ddns-scripts /
# ddns-scripts-services / ddns-scripts_aliyun / ddns-scripts_dnspod 五个包。
# 处理: 只从默认包列表移除这三项; ddns-go / luci-app-ddns-go / 其 zh-cn i18n 保持不动。
TARGET_MK="include/target.mk"
if [ -f "$TARGET_MK" ]; then
  awk '
    /ddns-scripts_aliyun|ddns-scripts_dnspod|luci-app-ddns/ {
      lead=""; if (match($0, /^[ \t]+/)) lead=substr($0,1,RLENGTH);
      out="";
      for (i=1;i<=NF;i++) {
        if ($i=="ddns-scripts_aliyun" || $i=="ddns-scripts_dnspod" || $i=="luci-app-ddns") continue;
        out = out (out==""?"":" ") $i;
      }
      print lead out; next
    }
    { print }
  ' "$TARGET_MK" > "${TARGET_MK}.tmp" && mv "${TARGET_MK}.tmp" "$TARGET_MK"
  for p in ddns-scripts_aliyun ddns-scripts_dnspod luci-app-ddns; do
    if grep -qE "(^|[[:space:]])${p}([[:space:]]|$)" "$TARGET_MK"; then
      echo "!! 旧 ddns 包 ${p} 仍残留在 ${TARGET_MK} — 中止编译"
      exit 1
    fi
  done
  echo "== 已从 DEFAULT_PACKAGES 移除旧 ddns（保留 ddns-go）=="
else
  echo "!! 找不到 ${TARGET_MK} — 中止编译"
  exit 1
fi
