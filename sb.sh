#!/bin/sh
# ================== 作者和版本信息 ==================
VERSION="3.2.113(2026-12-22)"
AUTHOR="littleDoraemon"
# ================== 作者和版本信息 结束 ==============

# ================== 仓库信息 ==================
# 拆分自拉地址的组成部分：改仓库/组织/脚本名时只改这里，叠加 SB_SCRIPT_URL 可完全覆盖自拉地址
SB_SCRIPT_NAME="sb.sh"

REPO_PATH="jyucoeng/singbox-tools"
SCRIPT_URL="${SB_SCRIPT_URL:-https://raw.githubusercontent.com/${REPO_PATH}/refs/heads/main/${SB_SCRIPT_NAME}}"
# ================== 仓库信息 结束 ==================


# 若没有 bash 则自动安装
if [ -z "${BASH_VERSION}" ]; then
  if command -v apk >/dev/null 2>&1; then
    echo "正在安装 bash..."
    apk add --no-cache bash >/dev/null 2>&1
  fi
  if command -v bash >/dev/null 2>&1; then
    exec bash "$0" "$@"
  else
    echo "错误：需要 bash 运行此脚本，请先安装 bash。" >&2
    exit 1
  fi
fi


# 必须以 root 运行：本脚本会写 /root/doraemon、/etc/systemd、(openrc) init.d、/etc/iptables 等系统目录，
# 非 root 会静默半失败。到执行前尽早拦截。
if [ "$(id -u)" -ne 0 ]; then
    echo "❌ 本脚本需要 root 权限运行，请使用 sudo 或切到 root 用户后重试" >&2
    exit 1
fi

export LANG=en_US.UTF-8

# ================== 文件夹路径配置 ==================
# 统一定义文件夹名称和路径，方便后续修改
SB_FOLDER="doraemon"
SINGBOX_FOLDER_PATH="/root/$SB_FOLDER"
OLD_SINGBOX_FOLDER="/root/agsb" # 旧路径，用于兼容和清理
LOGS_DIR="$SINGBOX_FOLDER_PATH/logs" # 统一日志目录（所有脚本日志集中于此）
INSTALL_LOG="$LOGS_DIR/install.log" # 脚本安装日志（仅保留最近一次安装）
# ================== 文件夹路径配置 结束 ==================

# 创建 root 私有临时文件：优先 mktemp 到系统临时目录，失败再退到 root-only 安装目录；
# 绝不在 mktemp 失败时回退到 /tmp 可预测文件名（root 重定向会跟随本地用户预置的符号链接）
_sb_mktemp_file() {
    local _prefix="${1:-sb}" _f=""
    _f="$(mktemp "${TMPDIR:-/tmp}/${_prefix}.XXXXXX" 2> /dev/null)" || _f=""
    if [ -z "$_f" ]; then
        mkdir -p "$SINGBOX_FOLDER_PATH" 2> /dev/null || true
        _f="$(mktemp "$SINGBOX_FOLDER_PATH/.${_prefix}.XXXXXX" 2> /dev/null)" || _f=""
    fi
    [ -n "$_f" ] || return 1
    printf '%s' "$_f"
}

# ================== 安装命令快照（「安装命令路径」用） ==================
# ⚠️ 必须在下面各参数赋默认值之前采集：晚于此点，hy_sni / nginx_pt / subscribe 等
#    已经被 ${var:-默认值} 填过，就分不清「用户传了」和「脚本默认」，记录出来的命令会变味。
# 覆盖所有可用环境变量控制的安装参数；值为空的不记录（等价于没传）。
_SB_CMD_KEYS="argo_cf_host argo_cf_pt cdn_host cdn_pt \
argo_vmess_cf_host argo_vmess_cf_pt argo_vless_cf_host argo_vless_cf_pt argo_trojan_cf_host argo_trojan_cf_pt \
hy_sni vl_sni vl_sni_pt tu_sni any_sni \
uuid vlrt hypt tupt anypt argo nginx_pt argo_pt agn agk subscribe \
reality_private reality_public name ippz out_ip direct_host \
socks5pt socks5_username socks5_password socks5_wl_flag socks5_ips \
ws_cdn ws_cdn_cf_host ws_cdn_sni ws_cdn_cf_pt \
ws_cdn_vmess_cf_host ws_cdn_vmess_sni ws_cdn_vmess_cf_pt \
ws_cdn_vless_cf_host ws_cdn_vless_sni ws_cdn_vless_cf_pt \
ws_cdn_trojan_cf_host ws_cdn_trojan_sni ws_cdn_trojan_cf_pt \
REPORT_FLAG REPORT_BASE REPORT_MACHINE REPORT_TOKEN REPORT_SOURCE REPORT_EXCLUDE \
SUBMERGE_BASE SUBMERGE_TOKEN SUBMERGE_AUTO \
OS_TUNE_ON_INSTALL DEBUG_FLAG ARGO_HA_CONNECTIONS SB_SCRIPT_URL"
_SB_RAW_ARGS="$*"
_SB_RAW_PAIRS=()
for _k in $_SB_CMD_KEYS; do
    if [ -n "${!_k:-}" ]; then
        _SB_RAW_PAIRS+=("$_k=${!_k}")
    fi
done
unset _k

# ================== 系统优化（外链 vps-tune） ==================
# Alpine / Debian / Ubuntu 的系统层优化统一交给独立仓库 jyucoeng/vps-tune：
# 入口 vps-tune.sh 自己识别系统并调用 tune-alpine.sh / tune-debian.sh。
# sb 只负责「下载 + 语法校验 + 调用」，不再自维护 sysctl 清单。
OS_TUNE_URL="${OS_TUNE_URL:-https://raw.githubusercontent.com/jyucoeng/vps-tune/main/vps-tune.sh}"
OS_TUNE_API="${OS_TUNE_API:-https://api.github.com/repos/jyucoeng/vps-tune/contents/vps-tune.sh?ref=main}"
OS_TUNE_FILE="$SINGBOX_FOLDER_PATH/vps-tune.sh"   # 本地缓存副本（下载失败时复用）
# 额外参数（空格分隔），例如 OS_TUNE_ARGS="--upgrade" sb opt
OS_TUNE_ARGS="${OS_TUNE_ARGS:-${ALPINE_OPT_ARGS:-}}"
# 安装 / 覆盖安装流程里是否自动跑一次（1=是，0=只在 sb opt 手动跑）
OS_TUNE_ON_INSTALL="${OS_TUNE_ON_INSTALL:-${ALPINE_OPT_ON_INSTALL:-1}}"
# ================== 系统优化 结束 ==================

# ================== 沙箱 Nginx 配置 ==================
# ✅ 专用沙箱 nginx：静态二进制 + 独立 prefix，不经包管理器安装，
#    与宝塔/系统 nginx 完全隔离（不碰 /etc/nginx、不 pkill 按名进程、不操作 nginx 服务单元）。
NGINX_STATIC_VER="1.26.3"
SB_NGINX_DIR="$SINGBOX_FOLDER_PATH/nginx"                       # 沙箱 prefix 根
SB_NGINX_BIN="$SB_NGINX_DIR/sbin/nginx"                          # 静态二进制
SB_NGINX_CONF="$SB_NGINX_DIR/conf/nginx.conf"                    # 主配置
SB_NGINX_SUB_CONF="$SB_NGINX_DIR/conf/conf.d/singbox.conf"       # 订阅/ws server 块
SB_NGINX_PID="$SB_NGINX_DIR/logs/nginx.pid"                      # pid 文件
SB_NGINX_SVC="sb-nginx"                                          # 沙箱 Nginx 的服务名（systemd/openrc，与系统 nginx 无关）
# 主下载源（jirutka/nginx-binaries 静态构建），SB_NGINX_URL 可整体覆盖
SB_NGINX_URL_BASE="https://github.com/jirutka/nginx-binaries/raw/binaries"
# 备用下载源（jsDelivr CDN，内容哈希与主源一致），SB_NGINX_URL_BACKUP 可整体覆盖
SB_NGINX_URL_BACKUP="https://cdn.jsdelivr.net/gh/jirutka/nginx-binaries@binaries"
# 内置 SHA256（供应链校验），按架构锁定；SB_NGINX_SHA256 可整体覆盖
SB_NGINX_SHA256_X86_64="76ff943ccf066bbec7fc0aec030c0196ac798e27c6cd4e3c38a1178fdbe1e054"
SB_NGINX_SHA256_AARCH64="7da452c385864390b09dac0fb248407dc7a7602d4ca2df970e8941574a48fd70"
# ================== 沙箱 Nginx 配置 结束 ==============

# ================== 二进制版本缓存 ==================
# 安装/更新成功时把版本号落盘缓存；menu_status_block 优先读缓存，避免对运行中的
# cloudflared/sing-box 反复执行 version 探测（隧道运行时该探测会挂起/超时）。
# ⚠️ 文件名由 SB_SCRIPT_NAME 推导，不要写死 sb00/sb：
#    两个脚本（sb00.sh / sb.sh）除 SB_SCRIPT_NAME 外应完全一致，写死会导致搬用时漏改，
#    且两个脚本放在同一目录下时会互相覆盖版本缓存。
_SB_NAME_ID="${SB_SCRIPT_NAME%.sh}"
SB_VER_FILE="$SINGBOX_FOLDER_PATH/${_SB_NAME_ID}_sb_ver"
CF_VER_FILE="$SINGBOX_FOLDER_PATH/${_SB_NAME_ID}_cf_ver"
NG_VER_FILE="$SINGBOX_FOLDER_PATH/${_SB_NAME_ID}_ng_ver"
# ================== 二进制版本缓存 结束 ==============



# 记录用户是否显式传入 SNI / VLESS 伪装端口（必须在赋默认值之前取）
_SB_ENV_HY_SNI="${hy_sni:-}"
_SB_ENV_VL_SNI="${vl_sni:-}"
_SB_ENV_TU_SNI="${tu_sni:-}"
_SB_ENV_ANY_SNI="${any_sni:-}"

# Environment variables for controlling CDN host and SNI values
# 兼容旧变量名：只传 cdn_host / cdn_pt 时提升为新名，避免旧命令被新落盘默认值盖掉
[ -z "${argo_cf_host:-}" ] && [ -n "${cdn_host:-}" ] && export argo_cf_host="$cdn_host"
[ -z "${argo_cf_pt:-}" ] && [ -n "${cdn_pt:-}" ] && export argo_cf_pt="$cdn_pt"
# CDN 共享参数：新名 argo_cf_host / argo_cf_pt 优先，兼容旧名 cdn_host / cdn_pt
export cdn_host=${argo_cf_host:-${cdn_host:-"saas.sin.fan"}} # Default CDN host for vmess/trojan/vless  cdn.7zz.cn
export hy_sni=${hy_sni:-"www.nazhumi.com"}    # Default SNI for hy2 protocol
export vl_sni=${vl_sni:-"www.nazhumi.com"}    # Default SNI for vless protocol   www.ua.edu www.yahoo.com
export tu_sni=${tu_sni:-"www.nazhumi.com"}    # Default SNI for hy2 protocol
export any_sni=${any_sni:-"www.nazhumi.com"}  # Default SNI for anytls protocol

# Environment variables for ports and other settings
export uuid=${uuid:-''}
# ⚠️ Argo 三协议（vmess/trojan/vless）由 argo=vmess/trojan/vless 决定启用，
#    本地回源端口不接受外部指定：旧变量 trpt/vmpt/vlpt 已彻底废弃（不再读取），
#    端口一律由脚本随机分配（或复用已落盘 port_* 文件），避免 NAT/端口冲突问题。
export port_vm_ws=''
export port_vl_ws=''
export port_tr=''
export port_hy2=${hypt:-''}
export port_vlr=${vlrt:-''}
export port_tu=${tupt:-''}
export port_any=${anypt:-''}
# 记录 socks5 白名单配置是否显式传入（含显式传空，用于覆盖/清除旧落盘值）
_SB_HAS_SOCKS5_WL_FLAG="${socks5_wl_flag+x}"
_SB_HAS_SOCKS5_IPS="${socks5_ips+x}"
export port_socks5=${socks5pt:-''}
export socks5_username=${socks5_username:-''}
export socks5_password=${socks5_password:-''}
export socks5_wl_flag=${socks5_wl_flag:-''}  # socks5 IP白名单开关: true/1=开启, 空/其他=关闭(默认)
export socks5_ips=${socks5_ips:-''}      # socks5 IP白名单列表, 逗号分隔 (如 "1.2.3.4,5.6.7.0/24")

# 出口 IP(out_ip)：仅接受合法 IP（原逻辑不变）；当本机检测 IP 与实际出口 IP 不一致时，用 out_ip 覆盖 server_ip
export out_ip=${out_ip:-''}

# 直连协议对外域名(direct_host)：专门用于"掩盖IP"的域名，与 out_ip / server_ip 逻辑互不干扰
# - 有值且为合法域名 → 写入 direct_host 文件，直连协议(hy2/tuic/vless-reality/anytls/socks5)链接 host 用域名替换真实 IP
# - 未设置/为空/非法   → 不影响；保留已落盘的 direct_host 文件（覆盖重装不丢）
# 说明：Argo/回源协议各有自己的 CDN 域名，不受 direct_host 影响
export direct_host=${direct_host:-''}

# Argo 相关环境变量
# argo 取值：vmess / vless / trojan（可多选，逗号分隔，如 argo=vmess,vless；旧单值照常）
# 不传=不启用 Argo。外部传入值统一转小写、去空格
# ⚠️ 合法校验只作用于“安装/覆盖安装(ins/rep)”时外界传入的 argo；
#    已落盘的配置（vlvm 文件）依然认可，维护命令与菜单不受影响
_normalize_argo() {
    printf '%s' "${1:-}" | tr -d ' \t\r\n' | tr '[:upper:]' '[:lower:]'
}
export argo="$(_normalize_argo "${argo:-}")"
export ARGO_DOMAIN=${agn:-''}
export ARGO_AUTH=${agk:-''}
# 每协议 Argo 优选域名/端口（未设回退 cdn_host/cdn_pt，即旧版统一语义）
export argo_vmess_cf_host=${argo_vmess_cf_host:-''}
export argo_vmess_cf_pt=${argo_vmess_cf_pt:-''}
export argo_vless_cf_host=${argo_vless_cf_host:-''}
export argo_vless_cf_pt=${argo_vless_cf_pt:-''}
export argo_trojan_cf_host=${argo_trojan_cf_host:-''}
export argo_trojan_cf_pt=${argo_trojan_cf_pt:-''}
# 兼容 ipzz / ippz 两种写法：统一归一到 ippz（ipzz 优先，与历史读取顺序一致），
# 再清掉 ipzz，避免菜单/后续逻辑只读其中一个时出现 IP 偏好不一致或残留旧值
if [ -n "${ipzz:-}" ]; then ippz="$ipzz"; fi
unset ipzz 2>/dev/null || true
export ippz=${ippz:-''}
export name=${name:-''}

# ================== ws+ws+tls+cdn 直连（客户端经 CDN/反代到 nginx，不走 Argo） ==================
# 开关：ws_cdn=vmess,vless,trojan（逗号分隔，启用哪些 ws 协议输出 CDN 回源节点）
# ⚠️ 域名可以每个协议不同：优先取各自专属变量，未设则回退共享 ws_cdn_*，再回退 cdn_host/cdn_pt
_normalize_ws_cdn() {
    printf '%s' "${1:-}" | tr -d ' \t\r\n' | tr '[:upper:]' '[:lower:]'
}
# 记录是否显式传入 ws_cdn（含显式传空）：显式空值必须能关闭旧落盘配置，不能被回读覆盖
_SB_HAS_WS_CDN="${ws_cdn+x}"
export ws_cdn="$(_normalize_ws_cdn "${ws_cdn:-}")"
export ws_cdn_cf_host=${ws_cdn_cf_host:-''}        # 共享 CDN 连接地址（未设回退 cdn_host）
export ws_cdn_sni=${ws_cdn_sni:-''}          # 共享 SNI（未设回退 ws_cdn_cf_host）
export ws_cdn_cf_pt=${ws_cdn_cf_pt:-''}            # 共享 CDN 端口（未设回退 cdn_pt）
# 每协议专属覆盖（可选；留空则走共享默认）
export ws_cdn_vmess_cf_host=${ws_cdn_vmess_cf_host:-''}  # vmess 专属 CDN 域名
export ws_cdn_vmess_sni=${ws_cdn_vmess_sni:-''}    # vmess 专属 SNI
export ws_cdn_vmess_cf_pt=${ws_cdn_vmess_cf_pt:-''}      # vmess 专属 CDN 端口
export ws_cdn_vless_cf_host=${ws_cdn_vless_cf_host:-''}   # vless 专属 CDN 域名
export ws_cdn_vless_sni=${ws_cdn_vless_sni:-''}     # vless 专属 SNI
export ws_cdn_vless_cf_pt=${ws_cdn_vless_cf_pt:-''}       # vless 专属 CDN 端口
export ws_cdn_trojan_cf_host=${ws_cdn_trojan_cf_host:-''} # trojan 专属 CDN 域名
export ws_cdn_trojan_sni=${ws_cdn_trojan_sni:-''}   # trojan 专属 SNI
export ws_cdn_trojan_cf_pt=${ws_cdn_trojan_cf_pt:-''}     # trojan 专属 CDN 端口

NGINX_DEFAULT_PORT=8080
readonly ARGO_DEFAULT_PORT=8001

# ✅ Argo 边缘连接数（cloudflared --ha-connections）
# Cloudflare 只看「边缘冗余够不够」来判定隧道状态：1 条 = 面板显示「降级」，
# 4 条（cloudflared 默认值）= 「健康」。早期实现把小内存机器的连接数硬编码成 1 条，
# 现改为常量，调试时只改这一行即可：
#   4 = 默认（健康，推荐）    3 / 2 = 折中     1 = 省内存（面板会显示降级，断线 1~5 秒）
# 也可命令行临时覆盖：ARGO_HA_CONNECTIONS=2 bash sb.sh
# 非法值（空 / 非数字 / 0 / >8）由 argo_ha_flag 忽略，回落到 cloudflared 默认值。
export ARGO_HA_CONNECTIONS="${ARGO_HA_CONNECTIONS:-4}"

# iptables/ip6tables 规则标记常量（用于精确识别本脚本添加的防火墙规则）
readonly IPTABLES_COMMENT_SINGBOX="doraemon_singbox_rule"   # 非socks5协议 + 无白名单时的socks5
readonly IPTABLES_COMMENT_SOCKS5="socks5_rule"              # 有白名单时的socks5

#
# 记录「用户是否显式传了这些参数」（必须在赋默认值之前取）：
# write2SingboxFolders 只在显式传入时才覆盖落盘文件，否则覆盖安装会把已有订阅/端口
# 静默重置成默认值（subscribe=false / nginx_pt=8080）
_SB_ENV_NGINX_PT="${nginx_pt:-}"
_SB_ENV_ARGO_PT="${argo_pt:-}"
_SB_ENV_SUBSCRIBE="${subscribe:-}"
_SB_ENV_WS_CDN="${ws_cdn:-}"

export nginx_pt=${nginx_pt:-$NGINX_DEFAULT_PORT} # 订阅服务端口（Nginx）
export argo_pt=${argo_pt:-$ARGO_DEFAULT_PORT}    # Argo 回源入口端口（本地）

# ✅ 新增订阅开关（默认 false = 只装 nginx 不出订阅）
export subscribe="${subscribe:-false}"

# ✅ Reality 私钥环境变量（仅使用你指定的命名）
# 只需要传私钥即可：脚本会自动计算/复用公钥，保证节点输出一致
export reality_private="${reality_private:-""}"
export reality_public="${reality_public:-""}"

# ✅ Argo 优选端口白名单（仅 https 系端口）
HTTPS_CDN_PORTS=(443 2053 2083 2087 2096 8443)
# ✅ HTTPS 系端口展示串（逗号分隔）：提示语统一用它展示有哪些可选，避免各处手写端口列表
HTTPS_CDN_PORTS_TEXT="$(IFS=,; printf '%s' "${HTTPS_CDN_PORTS[*]}")"
HTTPS_CDN_PORTS_TEXT="${HTTPS_CDN_PORTS_TEXT//,/, }"

# 默认 CDN 端口和 Vless SNI 端口（argo_cf_pt 优先，兼容旧名 cdn_pt）
_SB_ENV_VL_SNI_PT="${vl_sni_pt:-}"
cdn_pt="${argo_cf_pt:-${cdn_pt:-443}}"
vl_sni_pt="${vl_sni_pt:-443}"

v46url="https://icanhazip.com"
# wrapper 在线自拉脚本地址（默认最新 main 分支；可用 SB_SCRIPT_URL 覆盖，如自建镜像）。
# 不固定 commit SHA（避免每次发布都去查 SHA）；由 wrapper 内在的内容/版本校验来
# 发现 CDN 缓存或异常内容（详见 gen_online_wrapper）。

CN_BING="www.bing.com"

v4_ok=false
v6_ok=false

# 调试日志开关（记录启动时是否显式传入，供安装命令记录判断是否沿用旧值）
_SB_ENV_DEBUG_FLAG="${DEBUG_FLAG:-}"
_SB_HAS_DEBUG_FLAG="${DEBUG_FLAG+x}"
export DEBUG_FLAG=${DEBUG_FLAG:-'0'}

# ================== 常量和环境变量 结束 ==================

# 追加一行纯文本到安装日志（未开启时静默跳过）
# 定义放在颜色函数之前：脚本顶部 normalize_cdn_pt 在启动早期就会调用 yellow，
# 那时若 _log_write 还没定义会报 command not found。
_log_write() {
    [ "${INSTALL_LOGGING:-0}" = "1" ] || return 0
    [ "${_SUPPRESS_LOG:-0}" = "1" ] && return 0
    local _s="$*" _re=$'\033\\[[0-9;?]*[A-Za-z]'
    while [[ "$_s" =~ $_re ]]; do
        _s="${_s/"${BASH_REMATCH[0]}"/}"
    done
    printf '%s\n' "$_s" >> "$INSTALL_LOG" 2> /dev/null
    return 0
}

# ================== 颜色函数 ==================
# 每个打印函数在终端显示的同时，把纯文本同步追加写入脚本安装日志
# （_log_write 仅在 run_install_logged 安装期间开启，其余时间为空操作）
white() { printf "\033[1;37m%s\033[0m\n" "$1"; _log_write "$1"; }
black() { printf "\033[1;30m%s\033[0m\n" "$1"; _log_write "$1"; }
red() { printf "\e[1;91m%s\e[0m\n" "$1"; _log_write "$1"; }
green() { printf "\e[1;32m%s\e[0m\n" "$1"; _log_write "$1"; }
yellow() { printf "\e[1;33m%s\e[0m\n" "$1"; _log_write "$1"; }
blue() { printf "\e[1;34m%s\e[0m\n" "$1"; _log_write "$1"; }
purple() { printf "\e[1;35m%s\e[0m\n" "$1"; _log_write "$1"; }
#彩虹打印
gradient() {
    local text="$1"
    local colors=(196 202 208 214 220 190 82 46 51 39 33)
    local i=0
    for ((n = 0; n < ${#text}; n++)); do
        printf "\033[38;5;${colors[i]}m%s\033[0m" "${text:n:1}"
        i=$(((i + 1) % ${#colors[@]}))
    done
    echo
    _log_write "$text"
}
# ================== 颜色函数 ==================

# 布尔判断：true/1/yes/on 都算开启（历史上文档写过 `socks5_wl_flag: true/1=开启`，
# 只认 "true" 会让传 1 的用户白名单静默失效 → 端口对全网放行）
is_true() {
    case "$(printf '%s' "${1:-}" | tr 'A-Z' 'a-z' | tr -d ' \t\r\n')" in
        true | 1 | yes | on) return 0 ;;
        *) return 1 ;;
    esac
}

debug_log() {
    if [ "${DEBUG_FLAG:-0}" = "1" ]; then
        echo -e "$*" >&2
    fi
    return 0
}

debug_print() {
    if [ "${DEBUG_FLAG:-0}" = "1" ]; then
        "$@"
    fi
    return 0
}

get_subscribe_flag() {
    # 本次显式传入/菜单选择优先；否则读落盘值（避免用户不带环境变量执行脚本时失效）
    if [ -n "${_SB_ENV_SUBSCRIBE:-}" ]; then
        echo "${subscribe:-false}"
    elif [ -s "$SINGBOX_FOLDER_PATH/subscribe" ]; then
        cat "$SINGBOX_FOLDER_PATH/subscribe"
    else
        echo "${subscribe:-false}"
    fi
}

# 统一判断工具：只有值严格等于 yes 才视为启用
is_yes() { [ "${1:-}" = "yes" ]; }

# 统计逗号分隔列表的项数（忽略空项）；用于安装参数回显里的「单选/多选」计数
_csv_count() {
    awk -v s="${1:-}" 'BEGIN { n = 0; m = split(s, a, ","); for (i = 1; i <= m; i++) if (a[i] != "") n++; print n }'
}

# 这些变量是你脚本外部用来“开启协议”的标记：
# hypt / vlrt / tupt / anypt / socks5pt
# 只要标记存在，就启用对应协议
# ⚠️ vmess/trojan/vless 协议由 argo（可多选）或 ws_cdn 各自独立决定，
#    旧变量 trpt/vmpt/vlpt 已彻底废弃（脚本不再读取），本地回源端口由脚本随机/复用文件
# argo 多选：任一命中 → 对应 vmp/vlp/trp（Argo inbound），任一 argo 都置 vmag（需要 cloudflared）
if [ -n "$argo" ]; then
    [[ ",$argo," == *",vmess,"* ]]  && vmp=yes
    [[ ",$argo," == *",vless,"* ]]  && vlp=yes
    [[ ",$argo," == *",trojan,"* ]] && trp=yes
    vmag=yes
fi

if [ -n "${hypt+x}" ]; then
    hyp=yes
fi

if [ -n "${vlrt+x}" ]; then
    vlr=yes
fi

if [ -n "${tupt+x}" ]; then
    tup=yes
fi

if [ -n "${anypt+x}" ]; then
    anyp=yes
fi

if [ -n "${socks5pt+x}" ]; then
    socksp=yes
fi

# ws+tls+cdn 回源：独立 CDN inbound（不复用 Argo inbound；不启用 Argo/cloudflared，vmag 不置位）
# ⚠️ 必须各自独立判断：case 语句"第一个匹配即停"，多协议组合（如 vmess,trojan）会漏掉后面的
if [ -n "$ws_cdn" ]; then
    [[ ",$ws_cdn," == *",vmess,"* ]]  && ws_vmp=yes
    [[ ",$ws_cdn," == *",vless,"* ]]  && ws_vlp=yes
    [[ ",$ws_cdn," == *",trojan,"* ]] && ws_trp=yes
fi

# 判断：至少启用一个协议（含 Argo 与 ws_cdn 各自的协议）
any_proto_enabled() {
    is_yes "$vlr" || is_yes "$hyp" || is_yes "$tup" || is_yes "$anyp" || is_yes "$socksp" \
        || is_yes "$vmp" || is_yes "$vlp" || is_yes "$trp" \
        || is_yes "$ws_vmp" || is_yes "$ws_vlp" || is_yes "$ws_trp"
}

# 判断：是否需要 Argo
need_argo() {
    local argo_needed=0 # 0=false, 1=true（用数字更直观）
    local argo_src=""   # debug：值来源
    local argo_val=""   # debug：实际拿来判断的值

    if [ -n "${argo:-}" ]; then
        argo_src="env"
        argo_val="$argo"
        # 支持列表（vmess,vless）或单值（vmess）—— 只要含任一 Argo 协议即可
        if printf '%s' "$argo_val" | grep -qiE 'vmess|vless|trojan'; then
            argo_needed=1
        fi
    elif [ -s "$SINGBOX_FOLDER_PATH/argo" ]; then
        argo_src="file"
        argo_val="$(cat "$SINGBOX_FOLDER_PATH/argo" 2> /dev/null | tr -d '\r\n')"
        if printf '%s' "$argo_val" | grep -qiE 'vmess|vless|trojan'; then
            argo_needed=1
        fi
    elif [ -s "$SINGBOX_FOLDER_PATH/vlvm" ]; then
        argo_src="file"
        argo_val="$(cat "$SINGBOX_FOLDER_PATH/vlvm" 2> /dev/null | tr -d '\r\n')"
        # 支持列表（Vmess,Vless）或单值（Vmess）—— 只要含任一 Argo 协议即可
        if printf '%s' "$argo_val" | grep -qiE 'Vmess|Vless|Trojan'; then
            argo_needed=1
        fi
    else
        argo_src="none"
        argo_val=""
        argo_needed=0
    fi

    debug_log "[调试] need_argo: src=$argo_src val='$argo_val' -> argo_needed=$argo_needed"

    [ "$argo_needed" -eq 1 ]
}

# 已安装/未安装的参数规则检查
# 命令参数转小写，供顶层 guard 大小写不敏感比对
_cmd0="$(printf '%s' "${1:-}" | tr '[:upper:]' '[:lower:]')"

# argo / ws_cdn 合法性校验：仅安装/覆盖安装(ins/rep)时拦截“外界传入”的非法值；
# 已落盘配置（vlvm 文件）依然认可，维护命令(list/node/sub/res/del/logs 等)与菜单不校验、不受影响
if [ "$_cmd0" = "ins" ] || [ "$_cmd0" = "rep" ]; then
    if [ -n "$argo" ] && ! [[ "$argo" =~ ^(vmess|vless|trojan)(,(vmess|vless|trojan))*$ ]]; then
        echo "❌ argo 参数非法：${argo}"
        echo "   argo 支持取值（可多选，逗号分隔）：vmess / vless / trojan，或留空=不启用 Argo"
        echo "   （旧值 vmpt/trpt/vlpt 已废弃，外界传入也不再支持）"
        exit 1
    fi
    if [ -n "$ws_cdn" ] && ! [[ "$ws_cdn" =~ ^(vmess|vless|trojan)(,(vmess|vless|trojan))*$ ]]; then
        echo "❌ ws_cdn 参数非法：${ws_cdn}"
        echo "   ws_cdn 支持取值（可多选，逗号分隔）：vmess / vless / trojan，或留空=不启用"
        exit 1
    fi
fi

# 无参数或 menu 命令（交互式菜单）时跳过“必须设置协议变量”的守卫
if [ -n "$_cmd0" ] && [ "$_cmd0" != "menu" ]; then
    # 收窄为仅匹配本脚本安装路径的 sing-box 进程，避免误判系统中其他 sing-box；
    # 已安装但服务暂时停着（sb.json 还在）也算已安装，允许 sb ins 原地修复
    if pgrep -f "$SINGBOX_FOLDER_PATH/sing-box" > /dev/null 2>&1 \
        || [ -s "$SINGBOX_FOLDER_PATH/sb.json" ]; then
        # 已安装
        if [ "$_cmd0" = "rep" ]; then
            any_proto_enabled || {
                echo "提示：rep重置协议时，请在脚本前至少设置一个协议变量哦，再见！🎯"
                exit 1
            }
        fi
    else
        # 未安装：仅安装/重装类命令（ins/rep）强制要求至少一个协议变量；
        # list/sub/node/rt/logs 等维护命令不受影响（未安装时各命令自会给出相应提示）
        case "$_cmd0" in
            ins | rep)
                any_proto_enabled || {
                    echo "提示：未安装脚本，请在脚本前至少设置一个协议变量哦，再见！🎯"
                    exit 1
                }
                ;;
        esac
    fi
fi

# 判断系统是否支持 systemd
has_systemd() {
    command -v systemctl > /dev/null 2>&1 || return 1
    [ -d /run/systemd/system ] || return 1
    # 可选：更严格，确保 PID1 就是 systemd（不想太严格可删掉这一行）
    [ "$(ps -p 1 -o comm= 2> /dev/null | tr -d '[:space:]')" = "systemd" ] || return 1
    return 0
}

# 安装依赖
install_deps() {
    # 只负责安装“脚本运行必需的通用依赖”
    # ❗不要在这里强装 nginx / cloudflared / glibc（按需安装放到对应函数里）
    # 你脚本里常用的基础命令（按需增删）
    # - curl/wget：下载
    # - jq：解析 JSON
    # - openssl：证书/派生
    # - iptables：放行端口/保存规则
    # - ss：端口检测（来自 iproute2）
    # - lsof：端口占用检测
    # - fuser：用于等待 apt/dpkg 锁（psmisc）
    # - base64/stat/等：coreutils（不同系统差异大时更稳）
    # - xxd：某些本地推导会用到（常见在 vim-common / vim / xxd）
    # - crontab：日志轮转的定时任务（缺了自动补装 cron/cronie/dcron）

    debug_log "【调试】install_deps安装函数开始了……"

    local NEED_CMDS=(
        curl wget jq openssl
        iptables
        ss
        lsof
        fuser
        base64
        xxd
        crontab # 日志轮转的定时任务；缺了按发行版补装 cron/cronie/dcron
    )

    # 失败包记录文件
    local fail_log="$LOGS_DIR/deps_failed.log"
    mkdir -p "$LOGS_DIR" 2> /dev/null || true

    # 找出缺的命令
    local -a missing=()
    local c
    for c in "${NEED_CMDS[@]}"; do
        command -v "$c" > /dev/null 2>&1 || missing+=("$c")
    done

    # 都齐了就直接返回
    if [ "${#missing[@]}" -eq 0 ]; then
        debug_print green "✅ 依赖已齐全，跳过安装"
        return 0
    fi

    yellow "👉 正在安装依赖...（缺少：${missing[*]}）"

    # ==========================================================
    # 通用安装器：逐个安装 + 边装边打印 + 记录失败包
    # 参数：
    #   $1 label: apt-get|yum|dnf|apk
    #   $2 cmd_arr_name: 命令前缀数组名（例如 APT_CMD）
    #   $3 pkgs_arr_name: 包数组名（例如 APT_PKGS）
    # 返回：
    #   0：不代表全成功（会跳过失败包），最终靠“关键命令兜底检查”
    # ==========================================================
    install_pkgs_resilient() {
        local label="$1"
        # 不用 nameref（local -n）：那需要 bash 4.3+，CentOS 7 自带 4.2 会直接报错，
        # 导致依赖安装静默失败。这里按值复制成局部数组，用法完全一致。
        local _cmd_name="$2" _pkgs_name="$3"
        local -a _cmd=() _pkgs=()
        eval "_cmd=(\"\${${_cmd_name}[@]}\")"
        eval "_pkgs=(\"\${${_pkgs_name}[@]}\")"

        local -a failed=()
        local p

        pkg_installed() {
            local pkg="$1"
            case "$label" in
                apt-get)
                    dpkg -s "$pkg" > /dev/null 2>&1
                    ;;
                yum | dnf)
                    rpm -q "$pkg" > /dev/null 2>&1
                    ;;
                apk)
                    apk info -e "$pkg" > /dev/null 2>&1
                    ;;
                *)
                    return 1
                    ;;
            esac
        }

        for p in "${_pkgs[@]}"; do
            # 已安装就直接提示
            if pkg_installed "$p"; then
                green "✅ 已存在依赖包：$p"
                continue
            fi

            yellow "👉 正在安装依赖包：$p"

            # 实时输出安装过程（安装日志会同步记录），失败包记录后跳过
            if "${_cmd[@]}" "$p"; then
                debug_log "【调试】 ✅ 安装成功：$p"
                green "✅ 安装成功：$p"
            else
                red "❌ 安装失败：${p}（已跳过）"
                failed+=("$p")
            fi
        done

        if [ "${#failed[@]}" -gt 0 ]; then
            yellow "❗ 以下包安装失败（已跳过）："
            yellow "   ${failed[*]}"
            {
                echo "----- $(date '+%F %T') ${label} failed pkgs -----"
                printf '%s\n' "${failed[@]}"
            } >> "$fail_log" 2> /dev/null || true
            yellow "📌 失败包已记录到：${fail_log}"
        fi

        return 0
    }

    # =========================
    # Debian/Ubuntu (apt-get)
    # =========================
    if command -v apt-get > /dev/null 2>&1; then
        export DEBIAN_FRONTEND=noninteractive

        # 等待 apt/dpkg 锁（避免死等；默认 180s，可用 APT_LOCK_WAIT 覆盖）
        local max_wait="${APT_LOCK_WAIT:-180}"
        case "$max_wait" in '' | *[!0-9]*) max_wait=180 ;; esac
        local waited=0
        # 全新最小 Debian 可能尚未安装 psmisc（fuser 来自 psmisc），此时交给 apt 自己的锁等待超时
        if command -v fuser > /dev/null 2>&1; then
            while fuser /var/lib/dpkg/lock-frontend > /dev/null 2>&1 \
                || fuser /var/lib/dpkg/lock > /dev/null 2>&1; do
                waited=$((waited + 1))
                if [ "$waited" -ge "$max_wait" ]; then
                    red "❌ apt/dpkg 正在被占用超过 ${max_wait} 秒，退出。"
                    yellow "❗ 可能是 apt-daily / unattended-upgrades 在后台更新。"
                    yellow "👉 你可以稍后再试，或临时增大等待时间：APT_LOCK_WAIT=600"
                    return 1
                fi
                sleep 1
            done
        fi

        # update 尽量稳一点（重试+超时；DPkg::Lock::Timeout 在无 fuser 时兜底等待锁）
        apt-get -o Acquire::Retries=3 \
            -o Acquire::http::Timeout=15 \
            -o Acquire::https::Timeout=15 \
            -o DPkg::Lock::Timeout="$max_wait" \
            update || {
            red "❌ apt-get update 失败（DNS/网络/源不可用）"
            return 1
        }

        local -a APT_PKGS=(
            curl wget jq openssl
            iptables iproute2
            lsof
            psmisc
            coreutils
            ca-certificates
            xxd vim-common # xxd：Debian 12+ 为独立包，旧版由 vim-common 提供（装不上自动跳过）
            cron # 日志轮转用；装完不一定自动启动，install_log_rotate 会负责拉起
        )

        local -a APT_CMD=(
            apt-get -o Acquire::Retries=3
            -o Acquire::http::Timeout=15
            -o Acquire::https::Timeout=15
            -o DPkg::Lock::Timeout="$max_wait"
            install -y
        )

        install_pkgs_resilient "apt-get" APT_CMD APT_PKGS
        green "✅ 依赖安装流程完成（apt-get）"

    # =========================
    # RHEL/CentOS (yum) / Fedora (dnf)
    # =========================
    elif command -v yum > /dev/null 2>&1 || command -v dnf > /dev/null 2>&1; then
        local pm="yum"
        command -v dnf > /dev/null 2>&1 && pm="dnf"

        local -a YUM_DNF_PKGS=(
            curl wget jq openssl
            iptables iproute
            lsof
            psmisc
            coreutils
            ca-certificates
            vim-common # 多数发行版提供 xxd
            cronie # 日志轮转用（RHEL 系的 cron 包名）
        )

        if [ "$pm" = "dnf" ]; then
            local -a DNF_CMD=(dnf install -y)
            install_pkgs_resilient "dnf" DNF_CMD YUM_DNF_PKGS
            green "✅ 依赖安装流程完成（dnf）"
        else
            local -a YUM_CMD=(yum install -y)
            install_pkgs_resilient "yum" YUM_CMD YUM_DNF_PKGS
            green "✅ 依赖安装流程完成（yum）"
        fi

    # =========================
    # Alpine (apk)
    # =========================
    elif command -v apk > /dev/null 2>&1; then
        # Alpine 关键点：
        # - 不跑 apk update（你之前遇到过 apk update 被 Killed）
        # - 逐个 apk add --no-cache，避免“一个包失败导致全盘退出”
        local -a APK_PKGS=(
            curl wget jq openssl
            iptables ip6tables
            iproute2
            lsof
            psmisc
            coreutils
            ca-certificates
        )

        # Alpine 的 crontab 通常由 busybox 自带；只有缺了才装 dcron，避免和 busybox 冲突
        command -v crontab > /dev/null 2>&1 || APK_PKGS+=(dcron)

        local -a APK_CMD=(apk add --no-cache)
        install_pkgs_resilient "apk" APK_CMD APK_PKGS

        # xxd：Alpine 有时在 xxd 包或 vim 包里，做成“可选补齐”
        if ! command -v xxd > /dev/null 2>&1; then
            yellow "👉 尝试补齐 xxd（可选）"
            apk add --no-cache xxd > /dev/null 2>&1 || apk add --no-cache vim > /dev/null 2>&1 || true
            command -v xxd > /dev/null 2>&1 && green "✅ xxd 已可用" || yellow "❗ xxd 仍不可用（不致命，继续）"
        fi

        green "✅ 依赖安装流程完成（apk）"
    else
        red "❌ 未检测到支持的包管理器（apt-get/yum/dnf/apk）"
        return 1
    fi

    # =========================
    # 关键命令兜底检查：缺了就失败
    # =========================
    local -a critical_cmds=(curl jq openssl iptables)
    local miss=0
    for c in "${critical_cmds[@]}"; do
        command -v "$c" > /dev/null 2>&1 || miss=1
    done

    # 下载工具至少要有一个（curl 或 wget）
    if ! command -v curl > /dev/null 2>&1 && ! command -v wget > /dev/null 2>&1; then
        miss=1
    fi

    if [ "$miss" = "1" ]; then
        red "❌ 关键依赖仍缺失（curl/jq/openssl/iptables 或下载工具）"
        yellow "📌 你可以查看失败包记录：${fail_log}"
        yellow "👉 常见原因：源缺失（如 Alpine 缺 community）、网络/DNS、权限不足、低内存被系统杀进程"
        return 1
    fi

    return 0
}

# 检查 IPv4 和 IPv6 的连通性
check_ip_connectivity() {
    local v46url="$1"
    local timeout="${IP_CHECK_TIMEOUT:-2}" # 默认 2 秒（你也可以设成 1）
    local v4="" v6=""

    # IPv4
    v4="$(curl -s4 -m"$timeout" --connect-timeout "$timeout" "$v46url" 2> /dev/null \
        || wget -4 -qO- --tries=1 --timeout="$timeout" "$v46url" 2> /dev/null)"

    debug_log "[调试] check_ip_connectivity函数IPv4: $v4"
    # IPv6
    v6="$(curl -s6 -m"$timeout" --connect-timeout "$timeout" "$v46url" 2> /dev/null \
        || wget -6 -qO- --tries=1 --timeout="$timeout" "$v46url" 2> /dev/null)"
    debug_log "[调试] check_ip_connectivity函数IPv6: $v6"

    # 去掉换行（curl/wget 往往带 \n）
    v4_res="$(printf '%s' "$v4" | tr -d '\r\n')"
    v6_res="$(printf '%s' "$v6" | tr -d '\r\n')"
    #v4和v6中间用 | 分隔然后返回
    local result="$v4_res|$v6_res"

    debug_log "[调试] check_ip_connectivity函数返回值: $result"
    echo "$result"

}

# 生成 sing-box 的 systemd 单元内容（输出到 stdout）
# sbbout() 与 enable_autostart() 共用一份模板：历史上这两处各写各的，
# 服务名一度漂移成 singbox-service / sb 两个单元，同时 enable 时抢同一批端口，
# 后起的那个永远 bind: address already in use → Restart=always 无限重启刷日志。
gen_sb_unit_systemd() {
    local _mem_conf="" _mem_kb=""
    _mem_kb=$(awk '/^MemTotal:/{print $2}' /proc/meminfo 2>/dev/null)
    if [ -n "$_mem_kb" ] && [ "$_mem_kb" -lt 1048576 ]; then
        _mem_conf="Environment=GOMEMLIMIT=$(( _mem_kb * 25 / 100 / 1024 ))MiB
Environment=GOGC=30
Environment=GOMAXPROCS=1"
        if has_memory_cgroup; then
            _mem_conf="${_mem_conf}
MemoryHigh=$(( _mem_kb * 40 / 100 / 1024 ))M
MemoryMax=$(( _mem_kb * 50 / 100 / 1024 ))M"
        fi
    fi
    cat << EOF
[Unit]
Description=sb service
After=network.target
# 关掉启动频率限制：OOM 反复杀进程时 systemd 默认 5 次/10 秒后就放弃（failed），
# 之后没人再拉它。设为 0 让它配合 Restart=always 无限重试，内存缓过来自己就回来了。
StartLimitIntervalSec=0
[Service]
Type=simple
NoNewPrivileges=yes
${_mem_conf}
LimitNOFILE=65535
ExecStartPre=/bin/sh -c '[ -f /etc/iptables/rules.v4 ] && iptables-restore < /etc/iptables/rules.v4 2>/dev/null || true'
ExecStartPre=/bin/sh -c '[ -f /etc/iptables/rules.v6 ] && ip6tables-restore < /etc/iptables/rules.v6 2>/dev/null || true'
ExecStart=$SINGBOX_FOLDER_PATH/sing-box run -c $SINGBOX_FOLDER_PATH/sb.json
StandardOutput=append:$LOGS_DIR/singbox.log
StandardError=append:$LOGS_DIR/singbox.log
Restart=always
RestartSec=5s
[Install]
WantedBy=multi-user.target
EOF
}

# 生成 sing-box 的 openrc 脚本内容（输出到 stdout）
gen_sb_unit_openrc() {
    local _sup_conf
    if command -v supervise-daemon > /dev/null 2>&1; then
        _sup_conf='supervisor="supervise-daemon"
respawn_delay=5
respawn_max=0
respawn_period=60
output_log="'"$LOGS_DIR"'/supervise-singbox.log"'
    else
        _sup_conf='command_background=yes'
    fi
    cat << EOF
#!/sbin/openrc-run
description="sb service"
command="$SINGBOX_FOLDER_PATH/sing-box"
command_args="run -c $SINGBOX_FOLDER_PATH/sb.json"
pidfile="/run/sing-box.pid"
${_sup_conf}
# 小内存机器（<1G，LXC 小鸡常见）：给 Go 运行时一个软上限 + 压低 GC 阈值，
# 避免流量高峰时堆无限增长把容器撑爆、被内核 OOM 直接杀掉（口径与 systemd 分支一致）
_mem_kb=\$(awk '/^MemTotal:/{print \$2}' /proc/meminfo 2>/dev/null)
[ -z "\$GOMEMLIMIT" ] && [ -n "\$_mem_kb" ] && [ "\$_mem_kb" -lt 1048576 ] && export GOMEMLIMIT=\$(( _mem_kb * 25 / 100 ))KiB
[ -z "\$GOGC" ] && [ -n "\$_mem_kb" ] && [ "\$_mem_kb" -lt 1048576 ] && export GOGC=30
[ -z "\$GOMAXPROCS" ] && [ -n "\$_mem_kb" ] && [ "\$_mem_kb" -lt 1048576 ] && export GOMAXPROCS=1
depend() { need net; }
start_pre() {
    [ -f /etc/iptables/rules.v4 ] && iptables-restore < /etc/iptables/rules.v4 2>/dev/null || true
    [ -f /etc/iptables/rules.v6 ] && ip6tables-restore < /etc/iptables/rules.v6 2>/dev/null || true
}
EOF
}

# 开启自启
enable_autostart() {
    local workdir="$SINGBOX_FOLDER_PATH"
    local bin="$workdir/sing-box"
    local cfg="$workdir/sb.json"
    # 服务名必须与 sbbout() 一致：历史上这里叫 singbox-service，而 sbbout 写 sb.service，
    # 两个单元 ExecStart 完全相同，都 enable 后重启机器会双开抢端口。
    local legacy_svc="singbox-service"

    # 只做“已安装才启用”，避免误触发安装
    if [ ! -x "$bin" ] || [ ! -s "$cfg" ]; then
        echo "❗ 未检测到已安装：$bin 或 $cfg 不存在/为空，已跳过开启自启"
        return 1
    fi

    # systemd (Debian/Ubuntu 等)
    if command -v systemctl > /dev/null 2>&1 && [ -d /run/systemd/system ]; then
        # 清掉历史遗留的同程序异名单元
        if [ -f "/etc/systemd/system/${legacy_svc}.service" ]; then
            systemctl disable --now "${legacy_svc}.service" > /dev/null 2>&1
            rm -f "/etc/systemd/system/${legacy_svc}.service"
            systemctl daemon-reload > /dev/null 2>&1
            yellow "  已清理历史遗留的 ${legacy_svc}.service（与 sb.service 重复，会抢端口）"
        fi

        # 已有 sb.service 就保留（sbbout 写的那份带 iptables 恢复/日志重定向/内存上限），只补 enable；
        # 没有才按同一份模板重建
        if [ ! -f "/etc/systemd/system/sb.service" ]; then
            gen_sb_unit_systemd > "/etc/systemd/system/sb.service"
            systemctl daemon-reload > /dev/null 2>&1
        fi

        systemctl enable --now sb.service > /dev/null 2>&1
        if systemctl is-enabled sb.service > /dev/null 2>&1; then
            if systemctl restart sb.service; then
                echo "✅ 已开启开机自启（systemd）：sb"
                return 0
            fi
            red "❌ sb 服务重启失败（systemd），请查看：journalctl -u sb -n 50 --no-pager"
            return 1
        fi
        yellow "⚠ systemctl enable sb.service 失败，开机后可能不会自动启动；可用 systemctl status sb 查看"
        return 1
    fi

    # openrc (Alpine)：服务名固定 sing-box，与 sbbout() 一致
    if command -v rc-service > /dev/null 2>&1 && command -v rc-update > /dev/null 2>&1; then
        if [ -f "/etc/init.d/${legacy_svc}" ]; then
            rc-update del "${legacy_svc}" default > /dev/null 2>&1
            rc-service "${legacy_svc}" stop > /dev/null 2>&1
            rm -f "/etc/init.d/${legacy_svc}"
            yellow "  已清理历史遗留的 ${legacy_svc}（与 sing-box 重复，会抢端口）"
        fi
        if [ ! -f "/etc/init.d/sing-box" ]; then
            gen_sb_unit_openrc > /etc/init.d/sing-box
            chmod +x /etc/init.d/sing-box
        fi
        rc-update add sing-box default > /dev/null 2>&1
        if [ -e "/etc/runlevels/default/sing-box" ]; then
            if rc-service sing-box restart > /dev/null 2>&1; then
                echo "✅ 已开启开机自启（openrc）：sing-box"
                return 0
            fi
            red "❌ sb 服务重启失败（openrc），请查看：$LOGS_DIR/singbox.log"
            return 1
        fi
        yellow "⚠ rc-update add sing-box 失败，开机后可能不会自动启动"
        return 1
    fi

    echo "❗ 未检测到 systemd 或 openrc，无法设置开机自启"
    return 1
}

# 关闭自启
disable_autostart() {
    local _any=0 _u=""

    if command -v systemctl > /dev/null 2>&1 && [ -d /run/systemd/system ]; then
        # 两套名字都收：老的 singbox-service 与现在的 sb
        for _u in sb singbox-service; do
            [ -f "/etc/systemd/system/${_u}.service" ] || continue
            systemctl disable --now "${_u}.service" > /dev/null 2>&1
            rm -f "/etc/systemd/system/${_u}.service"
            _any=1
        done
        [ "$_any" = "1" ] && systemctl daemon-reload > /dev/null 2>&1
        if [ "$_any" = "1" ]; then
            echo "✅ 已关闭开机自启（systemd）：sb"
        else
            echo "ℹ systemd 下未发现 sing-box 服务单元，无需关闭"
        fi
        return 0
    fi

    if command -v rc-service > /dev/null 2>&1 && command -v rc-update > /dev/null 2>&1; then
        for _u in sing-box singbox-service; do
            [ -f "/etc/init.d/${_u}" ] || continue
            rc-update del "${_u}" default > /dev/null 2>&1
            rc-service "${_u}" stop > /dev/null 2>&1
            rm -f "/etc/init.d/${_u}"
            _any=1
        done
        if [ "$_any" = "1" ]; then
            echo "✅ 已关闭开机自启（openrc）：sing-box"
        else
            echo "ℹ openrc 下未发现 sing-box 服务，无需关闭"
        fi
        return 0
    fi

    echo "❗ 未检测到 systemd 或 openrc"
    return 1
}

# 确保快捷命令
# 生成"在线拉取脚本"的 wrapper：
# - 从 SCRIPT_URL（默认最新 main 分支）拉取，不固定 commit SHA（免去每次发布去查 SHA 的维护）
# - 执行前校验内容含有 VERSION 声明，防止错误页/被篡改内容被当成脚本执行
# - 版本与生成 wrapper 时不一致时给出提示（用于发现 raw.githubusercontent 的 CDN 缓存 / 拉取异常）
gen_online_wrapper() {
    # wrapper 里的值会被 bash 再次解析：用 printf %q 安全引用，
    # 避免 SB_SCRIPT_URL 里的 $ / 反引号 / 引号在 wrapper 运行时被展开（甚至执行命令）
    local _q_ver _q_folder _q_url
    _q_ver="$(printf '%q' "$VERSION")"
    _q_folder="$(printf '%q' "$SINGBOX_FOLDER_PATH")"
    _q_url="$(printf '%q' "$SCRIPT_URL")"
    cat << EOF
#!/usr/bin/env bash
set -e
EXPECT_SB_VER=$_q_ver
SB_FOLDER=$_q_folder
SB_URL=$_q_url

_fetch() {
    if command -v curl >/dev/null 2>&1; then
        curl -fLs --max-time 30 "\$1" 2>/dev/null
    elif command -v wget >/dev/null 2>&1; then
        wget -qO- --timeout=30 "\$1" 2>/dev/null
    else
        echo "ERROR: need curl or wget to fetch script." >&2
        echo "Debian/Ubuntu: apt update && apt install -y curl" >&2
        echo "Alpine: apk add --no-cache curl" >&2
        exit 1
    fi
}

_verify_and_run() {
    local _body="\$1" _ver="" _tmp
    shift  # 剔除函数首个参数 _body（整份脚本内容），使 exec 时 "$@" 只含用户原始参数；
           # 否则 300KB+ 脚本会作为 argv 传给新起 /usr/bin/bash → "Argument list too long"
    # 内容自检：必须有 VERSION 声明，防止错误页/被篡改内容被当脚本执行
    printf '%s\n' "\$_body" | grep -qE '^VERSION="[^"]+"' || {
        echo "ERROR: 拉取的脚本内容异常（可能被篡改或网络返回错误页），已中止" >&2
        exit 1
    }
    _ver="\$(printf '%s\n' "\$_body" | sed -n 's/^VERSION="\\([^"]*\\)".*/\\1/p' | head -n1)"
    if [ -n "\$_ver" ] && [ "\$_ver" != "\$EXPECT_SB_VER" ]; then
        echo "⚠️ 线上脚本版本(\$_ver) ≠ 本机期望(\$EXPECT_SB_VER)，可能是 CDN 缓存或拉取异常，可重跑 sb sc 刷新" >&2
    fi
    # 先落盘临时文件再用 bash 执行文件路径，避免把整份脚本塞进 argv 触发
    # "Argument list too long"（ARG_MAX 限制），同时也更可审计
    # \${SB_FOLDER} 必须转义：不转义会在生成 wrapper 时被展开成相对路径 "doraemon/…"
    _tmp="\$(mktemp "\${SB_FOLDER}/.sb-online.XXXXXX" 2>/dev/null || mktemp)"
    printf '%s\n' "\$_body" > "\$_tmp"
    # 拉取内容可能被网络截断：落盘后先做语法检查并确认脚本末尾存在 main 调用，
    # 避免只校验到开头的 VERSION 就执行半截脚本
    if ! bash -n "\$_tmp" 2>/dev/null || ! grep -q '^main ' "\$_tmp" 2>/dev/null; then
        rm -f -- "\$_tmp" 2>/dev/null
        echo "ERROR: 拉取的脚本内容不完整或语法异常（网络截断/错误页），已中止" >&2
        exit 1
    fi
    chmod +x "\$_tmp" 2>/dev/null || true
    # 用 trap 清理临时文件：原来的 exec 会把本进程替换掉，临时文件（约 300KB）永远留在磁盘上
    # 注意：EXIT trap 执行时函数局部变量已失效，必须把路径在注册时展开进 trap 字符串
    trap "rm -f -- \$(printf '%q' "\$_tmp")" EXIT INT TERM
    bash "\$_tmp" "\$@"
    exit \$?
}

if [ -s "\$SB_FOLDER/${SB_SCRIPT_NAME}" ]; then
    exec bash "\$SB_FOLDER/${SB_SCRIPT_NAME}" "\$@"
fi

_body="\$(_fetch "\$SB_URL" || true)"
[ -z "\$_body" ] && {
    echo "ERROR: 无法拉取在线脚本（网络错误），已中止" >&2
    exit 1
}
_verify_and_run "\$_body" "\$@"
EOF
}

ensure_singbox_shortcut() {
    local wrapper="$SINGBOX_FOLDER_PATH/singbox"

    # 软链接目标（按优先级）
    local link_local1="$HOME/.local/bin/singbox"
    local link_local2="$HOME/bin/singbox"
    local link_sys1="/usr/local/bin/singbox"
    local link_sys2="/usr/bin/singbox"

    mkdir -p "$SINGBOX_FOLDER_PATH" "$HOME/.local/bin" "$HOME/bin"

    # ✅ wrapper：优先本地脚本，否则在线拉取脚本（最新分支 + 内容/版本校验）
    # 先写临时文件再原子替换：生成失败时不能把原本可用的 wrapper 截断/删掉
    local _wrap_tmp="${wrapper}.tmp.$$"
    if ! gen_online_wrapper > "$_wrap_tmp" || [ ! -s "$_wrap_tmp" ]; then
        rm -f "$_wrap_tmp" 2> /dev/null
        red "❌ 生成 singbox wrapper 失败：${wrapper}（已保留原有 wrapper，请检查磁盘空间/权限）"
        return 1
    fi
    chmod +x "$_wrap_tmp" 2> /dev/null || true
    if ! mv -f "$_wrap_tmp" "$wrapper" 2> /dev/null; then
        rm -f "$_wrap_tmp" 2> /dev/null
        red "❌ 替换 singbox wrapper 失败：${wrapper}（已保留原有 wrapper）"
        return 1
    fi
    chmod +x "$wrapper" 2> /dev/null || true

    # ✅ 用户级入口（建链接；目标已被其他程序占用时不覆盖）
    if _sb_link_replaceable "$link_local1" "$wrapper"; then
        ln -sf "$wrapper" "$link_local1" 2> /dev/null || true
        chmod +x "$link_local1" 2> /dev/null || true
    fi

    if _sb_link_replaceable "$link_local2" "$wrapper"; then
        ln -sf "$wrapper" "$link_local2" 2> /dev/null || true
        chmod +x "$link_local2" 2> /dev/null || true
    fi

    # ✅ root：系统目录入口（通常立刻生效，且不需要改 PATH）
    if [ "$(id -u)" -eq 0 ]; then
        [ -d "/usr/local/bin" ] || mkdir -p /usr/local/bin 2> /dev/null || true
        if [ -d "/usr/local/bin" ] && [ -w "/usr/local/bin" ]; then
            if _sb_link_replaceable "$link_sys1" "$wrapper"; then
                ln -sf "$wrapper" "$link_sys1" 2> /dev/null || true
                chmod +x "$link_sys1" 2> /dev/null || true
            else
                yellow "⚠️ ${link_sys1} 已被其他程序占用，跳过覆盖（未改动原文件）"
            fi
        elif [ -d "/usr/bin" ] && [ -w "/usr/bin" ]; then
            if _sb_link_replaceable "$link_sys2" "$wrapper"; then
                ln -sf "$wrapper" "$link_sys2" 2> /dev/null || true
                chmod +x "$link_sys2" 2> /dev/null || true
            else
                yellow "⚠️ ${link_sys2} 已被其他程序占用，跳过覆盖（未改动原文件）"
            fi
        fi
    fi

    # ✅ 尽力让“当前 shell”立刻识别（不修改环境文件）
    hash -r 2> /dev/null || true
    command -v rehash > /dev/null 2>&1 && rehash 2> /dev/null || true

    # ✅ 输出结果
    if command -v singbox > /dev/null 2>&1; then
        echo ""
        purple " 已创建快捷命令：singbox（$(command -v singbox)）"
    else
        yellow "❗ 已创建 wrapper/软链接，但当前 PATH 未命中 singbox"
        yellow "👉 你仍可直接运行："
        green "   $wrapper"
        yellow "👉 或用以下任一路径（若已在 PATH 中则可直接敲 singbox）："
        green "   $link_local1"
        green "   $link_local2"
        [ "$(id -u)" -eq 0 ] && {
            green "   $link_sys1"
            green "   $link_sys2"
        }
    fi
}

# 清理快捷命令
# 只删除本脚本创建的快捷入口（软链接指向当前 wrapper 或旧安装目录），
# 不误删用户自己安装的同名命令（如 /usr/bin/sb）
_sb_remove_own_link() {
    local _link="$1" _wrapper="$2" _target=""
    [ -L "$_link" ] || return 0
    _target="$(readlink "$_link" 2> /dev/null)" || return 0
    case "$_target" in
        "$_wrapper" | "$OLD_SINGBOX_FOLDER"/*) rm -f "$_link" 2> /dev/null || true ;;
    esac
}

# 快捷入口目标是否可安全替换：不存在 / 已指向当前 wrapper / 旧安装目录下的入口。
# 用户自己安装的同名命令绝不能覆盖（ln -sf 会直接删掉原文件）。
_sb_link_replaceable() {
    local _link="$1" _wrapper="$2" _target=""
    [ -e "$_link" ] || [ -L "$_link" ] || return 0
    [ -L "$_link" ] || return 1
    _target="$(readlink "$_link" 2> /dev/null)" || return 1
    case "$_target" in
        "$_wrapper" | "$OLD_SINGBOX_FOLDER"/*) return 0 ;;
    esac
    return 1
}

cleanup_singbox_shortcut() {
    local wrapper="$SINGBOX_FOLDER_PATH/singbox"

    local link_local1="$HOME/.local/bin/singbox"
    local link_local2="$HOME/bin/singbox"
    local link_sys1="/usr/local/bin/singbox"
    local link_sys2="/usr/bin/singbox"

    # 1) 删除入口（系统级 + 用户级）
    _sb_remove_own_link "$link_local1" "$wrapper"
    _sb_remove_own_link "$link_local2" "$wrapper"
    rm -f "$wrapper" 2> /dev/null || true

    # root 才能删系统目录入口
    if [ "$(id -u)" -eq 0 ]; then
        _sb_remove_own_link "$link_sys1" "$wrapper"
        _sb_remove_own_link "$link_sys2" "$wrapper"
    fi

    # 2) 刷新命令缓存
    hash -r 2> /dev/null || true
    command -v rehash > /dev/null 2>&1 && rehash 2> /dev/null || true

    # 3) 输出结果
    if command -v singbox > /dev/null 2>&1; then
        yellow "❗ cleanup 已执行，但当前会话仍能找到 singbox：$(command -v singbox)"
        yellow "👉 若你之前把某个路径手动加进 PATH，或 shell 有缓存，重新开一个终端/SSH 会话即可"
    else
        green "✅ 已清理快捷命令（wrapper/软链接）"
    fi
}

# 创建 sb 快捷命令（参照 lwsb.sh 的 /usr/bin/sb：本地脚本优先，否则在线拉取）
ensure_sb_shortcut() {
    local sbw="$SINGBOX_FOLDER_PATH/sb-cmd"

    mkdir -p "$SINGBOX_FOLDER_PATH" 2> /dev/null || true
    # 先写临时文件再原子替换：生成失败时保留原本可用的 sb wrapper
    local _sbw_tmp="${sbw}.tmp.$$"
    if ! gen_online_wrapper > "$_sbw_tmp" || [ ! -s "$_sbw_tmp" ]; then
        rm -f "$_sbw_tmp" 2> /dev/null
        red "❌ 生成 sb wrapper 失败：${sbw}（已保留原有 wrapper，请检查磁盘空间/权限）"
        return 1
    fi
    chmod +x "$_sbw_tmp" 2> /dev/null || true
    if ! mv -f "$_sbw_tmp" "$sbw" 2> /dev/null; then
        rm -f "$_sbw_tmp" 2> /dev/null
        red "❌ 替换 sb wrapper 失败：${sbw}（已保留原有 wrapper）"
        return 1
    fi
    chmod +x "$sbw" 2> /dev/null || true

    local done_link="" _blocked=""
    if [ "$(id -u)" -eq 0 ]; then
        [ -d "/usr/local/bin" ] || mkdir -p /usr/local/bin 2> /dev/null || true
        if [ -d "/usr/local/bin" ] && [ -w "/usr/local/bin" ]; then
            if _sb_link_replaceable /usr/local/bin/sb "$sbw"; then
                ln -sf "$sbw" /usr/local/bin/sb 2> /dev/null || true
                chmod +x /usr/local/bin/sb 2> /dev/null || true
                done_link="/usr/local/bin/sb"
            else
                _blocked="/usr/local/bin/sb"
            fi
        elif [ -d "/usr/bin" ] && [ -w "/usr/bin" ]; then
            if _sb_link_replaceable /usr/bin/sb "$sbw"; then
                ln -sf "$sbw" /usr/bin/sb 2> /dev/null || true
                chmod +x /usr/bin/sb 2> /dev/null || true
                done_link="/usr/bin/sb"
            else
                _blocked="/usr/bin/sb"
            fi
        fi
    fi

    # 尽力让“当前 shell”立刻识别
    hash -r 2> /dev/null || true
    command -v rehash > /dev/null 2>&1 && rehash 2> /dev/null || true

    if [ -n "$done_link" ] && [ -e "$done_link" ]; then
        echo ""
        green " ✅ 已创建快捷命令：sb（${done_link}）"
        echo ""
        print_sb_shortcut_help
    elif [ -n "$_blocked" ]; then
        echo ""
        yellow " ⚠️ 已生成 wrapper，但 ${_blocked} 已被其他程序占用，未覆盖（避免破坏现有命令）"
        green "   可直接运行：$sbw"
    else
        echo ""
        yellow " ⚠️ 已生成 wrapper，但未能写入系统目录，请手动执行："
        green "   ln -sf $sbw /usr/local/bin/sb"
    fi
}

# 罗列 sb 快捷指令及功能（一条一行）
print_sb_shortcut_help() {
    green " 常用指令："
    green "    sb                 打开主菜单"
    green "    sb ins             安装节点"
    green "    sb rep             覆盖式安装/重置"
    green "    sb list            查看节点信息"
    green "    sb list key        查看节点 + vless Reality 私钥"
    green "    sb res             重启 sing-box 和 cloudflared"
    green "    sb rt              分流管理"
    green "    sb node            节点配置修改 (端口/订阅/SNI/Argo)"
    green "    sb sub             订阅管理"
    green "    sb cmd             查看本机最近一次安装用的命令与参数"
    green "    sb report          上报节点到 sub-merge（自动上报层）"
    green "    sb report status   查看上报状态（开关/最近一次时间与结果/地址/凭证）"
    green "    sb report on|off   开关自动上报"
    green "    sb del             卸载（保留二进制）"
    green "    sb delall          卸载全部并清理"
    green "    sb ups             更新 sing-box 内核"
    green "    sb sc              创建/刷新本快捷命令"
    green "    sb sc_off          删除本快捷命令"
    green "    sb autostart       开启开机自启"
    green "    sb autostart_off   关闭开机自启"
    green "    sb nginx_start     启动 Nginx"
    green "    sb nginx_stop      停止 Nginx"
    green "    sb nginx_restart   重启 Nginx"
    green "    sb nginx_status    查看 Nginx 状态"
    green "    sb logs            查看日志菜单（13 项：运行/守护/系统/进阶）"
    green "    sb log_sb 100      查看 Sing-box 运行日志（最近100行）"
    green "    sb log_argo 100    查看 Argo 隧道日志（最近100行）"
    green "    sb log_nginx 100   查看 Nginx 错误日志（最近100行）"
    green "    sb log_nginx_acc 50 查看 Nginx 访问日志（最近50行）"
    green "    sb log_watchdog    查看看门狗日志（拉起/换域名记录）"
    green "    sb log_regen       查看 Argo 重生成/上报日志"
    green "    sb log_journal sb  查看 systemd journal（sb/argo/nginx）"
    green "    sb log_ins         查看最近一次安装日志（全文）"
    green "    sb log_stop        查看服务停止原因日志（排查崩溃用）"
    green "    sb diag            一键生成诊断包 logs/diag-时间.txt"
}

# 清理 sb 快捷命令
cleanup_sb_shortcut() {
    local sbw="$SINGBOX_FOLDER_PATH/sb-cmd"
    if [ "$(id -u)" -eq 0 ]; then
        _sb_remove_own_link /usr/local/bin/sb "$sbw"
        _sb_remove_own_link /usr/bin/sb "$sbw"
    fi
    rm -f "$sbw" 2> /dev/null || true

    hash -r 2> /dev/null || true
    command -v rehash > /dev/null 2>&1 && rehash 2> /dev/null || true

    if command -v sb > /dev/null 2>&1; then
        yellow "❗ cleanup 已执行，但当前会话仍能找到 sb：$(command -v sb)"
        yellow "👉 重新开一个终端/SSH 会话即可"
    else
        green "✅ 已清理 sb 快捷命令"
    fi
}

# sb 快捷命令（查看指令说明页面）
interactive_sb_shortcut_menu() {
    clear
    green "========= [6] sb 快捷命令 ========="
    echo ""
    if command -v sb > /dev/null 2>&1; then
        green " 当前状态：✅ 已安装（$(command -v sb)）"
    else
        yellow " 当前状态：未安装（安装/重装节点时会自动创建）"
    fi
    echo ""
    print_sb_shortcut_help
    echo ""
    menu_pause
}

# 显示菜单
showmode() {
    blue "  ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    green "     Sing-box 一键脚本"
    yellow "    argo协议: vmess/trojan/vless (Argo可多选)"
    yellow "    直连协议: vless reality+hy2+tuic+anytls+socks5(可多选)"
    yellow "    回源协议: vmess/vless/trojan (可多选, 经CDN回源到nginx)"
    green "     Author：$AUTHOR"
    green "     Version: ${VERSION}"
    blue "  ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
}

# ✅ 沙箱 Nginx：下载/校验独立静态二进制（不经包管理器，不碰系统/宝塔 nginx）
# 架构映射：脚本 cpu 为 amd64/arm64，jirutka 构建文件名为 x86_64/aarch64
_sb_nginx_arch() {
    case "${cpu:-}" in
        amd64) echo "x86_64" ;;
        arm64) echo "aarch64" ;;
        *) echo "" ;;
    esac
}

# 沙箱 nginx 运行状态（仅看本脚本 pid 文件，避免误报宝塔/系统 nginx）
# 判断 pid 是否真的是沙箱 nginx 进程。
# 只做 kill -0 是不够的：机器重启后 pid 会被别的进程复用，此时 nginx_stop 会以 root
# 身份给一个无关进程发 TERM/KILL（可能是数据库、sshd 之类）。
_pid_is_sb_nginx() {
    local pid="${1:-}" _exe="" _args=""
    [ -n "$pid" ] || return 1
    kill -0 "$pid" 2> /dev/null || return 1
    if [ -L "/proc/$pid/exe" ]; then
        _exe="$(readlink "/proc/$pid/exe" 2> /dev/null)"
        case "$_exe" in
            "$SB_NGINX_BIN" | "$SB_NGINX_BIN (deleted)") return 0 ;;
            "") : ;;
            *) return 1 ;;
        esac
    fi
    # 没有 /proc 时退化：至少要求命令行含本脚本沙箱路径，避免把系统/宝塔 nginx 误认成自己的
    _args="$(ps -p "$pid" -o args= 2> /dev/null)"
    case "$_args" in
        *"$SB_NGINX_DIR"* | *"$SB_NGINX_BIN"*) return 0 ;;
    esac
    return 1
}

# 按 /proc/<pid>/comm 精确匹配进程名，输出 pid（每行一个）。
# ⚠️ 为什么不用 pgrep：
#   - `pgrep -x sing-box` 在 busybox（Alpine）上是「整条命令行精确匹配」，
#     而 cmdline 是 `/root/doraemon/sing-box run -c ...`，永远匹配不到（实测返回空）；
#   - `pgrep -f <安装路径>/sing-box` 又会匹配到 OpenRC 的 supervise-daemon
#     （命令行是 `supervise-daemon --exec /root/doraemon/sing-box ...`），
#     而守护进程的 pid 更小，`head -1` 一定选到它 —— 面板上就显示成 1M。
pids_by_comm() {
    local _want="${1:-}" _d
    [ -n "$_want" ] || return 0
    for _d in /proc/[0-9]*; do
        [ -r "$_d/comm" ] || continue
        [ "$(cat "$_d/comm" 2> /dev/null)" = "$_want" ] || continue
        printf '%s\n' "${_d#/proc/}"
    done
    return 0
}

# 同名进程的 VmRSS 总和（KB）；一个都没匹配到就什么都不输出
rss_kb_by_comm() {
    local _want="${1:-}" _p _k _sum=0 _hit=""
    [ -n "$_want" ] || return 0
    for _p in $(pids_by_comm "$_want"); do
        _k="$(awk '/VmRSS/{print $2}' "/proc/$_p/status" 2> /dev/null)"
        [ -n "$_k" ] || continue
        _sum=$(( _sum + _k ))
        _hit=1
    done
    [ -n "$_hit" ] && printf '%s\n' "$_sum"
    return 0
}

# 给指定 pid 列表求 VmRSS 总和（KB）；一个都没匹配到就什么都不输出
rss_kb_by_pids() {
    local _p _k _sum=0 _hit=""
    for _p in "$@"; do
        [ -n "$_p" ] || continue
        _k="$(awk '/VmRSS/{print $2}' "/proc/$_p/status" 2> /dev/null)"
        [ -n "$_k" ] || continue
        _sum=$(( _sum + _k ))
        _hit=1
    done
    [ -n "$_hit" ] && printf '%s\n' "$_sum"
    return 0
}

# 精确匹配：comm 等于指定进程名，且 /proc/<pid>/exe 指向指定路径（防止同名系统进程或命令行子串误判）
_sb_bin_pids() {
    local _want="${1:-}" _path="${2:-}" _d _pid _exe
    [ -n "$_want" ] || return 0
    for _d in /proc/[0-9]*; do
        _pid="${_d#/proc/}"
        [ -r "$_d/comm" ] || continue
        [ "$(cat "$_d/comm" 2> /dev/null)" = "$_want" ] || continue
        if [ -n "$_path" ] && [ -L "$_d/exe" ]; then
            _exe="$(readlink "$_d/exe" 2> /dev/null)"
            case "$_exe" in
                "$_path" | "$_path (deleted)") ;;
                *) continue ;;
            esac
        fi
        printf '%s\n' "$_pid"
    done
    return 0
}

# 只结束本脚本自己的二进制进程，并等待退出（超时后强制结束），避免重启时端口未释放
_sb_kill_bin() {
    local _comm="$1" _path="$2" _pid _pids _i=0
    _pids="$(_sb_bin_pids "$_comm" "$_path")"
    [ -n "$_pids" ] || return 0
    for _pid in $_pids; do
        kill -15 "$_pid" 2> /dev/null || true
    done
    while [ "$_i" -lt 5 ]; do
        [ -z "$(_sb_bin_pids "$_comm" "$_path")" ] && return 0
        sleep 1
        _i=$((_i + 1))
    done
    for _pid in $(_sb_bin_pids "$_comm" "$_path"); do
        kill -9 "$_pid" 2> /dev/null || true
    done
    sleep 1
    return 0
}

# 列出「属于本项目 prefix」的 nginx master（只认 exe 精确路径 + cmdline 里的 master process）
#   ⚠️ 不用 pgrep -f：busybox 下语义不同；只看 exe 可以保证宝塔/系统 nginx 绝不会被误认
_sb_nginx_master_pids() {
    local pid exe cmd
    for pid in /proc/[0-9]*; do
        pid="${pid#/proc/}"
        [ -n "$pid" ] || continue
        exe="$(readlink "/proc/${pid}/exe" 2> /dev/null)" || continue
        case "$exe" in
            "$SB_NGINX_BIN" | "$SB_NGINX_BIN (deleted)") ;;
            *) continue ;;
        esac
        cmd="$(tr '\0' ' ' < "/proc/${pid}/cmdline" 2> /dev/null)"
        case "$cmd" in
            *"master process"*) printf '%s\n' "$pid" ;;
        esac
    done
}

# 服务管理器 stop 之后再收一次尾。
#   历史现场：openrc 的 supervise-daemon 起第二份 nginx 时因端口被占失败退出，
#   openrc 按自己 init 脚本里的 pidfile= 把「共用的那个 pid 文件」删了；
#   而真正在服务的那份进程没被碰 → 面板从此永久显示「已停止」。
#   这里只认 exe 精确路径，确认还活着就 TERM→KILL，并清掉 pid 文件。
_sb_nginx_reap_stray() {
    local pid hit
    hit="$(_sb_nginx_master_pids | tr '\n' ' ')"
    if [ -z "${hit// /}" ]; then
        rm -f "$SB_NGINX_PID" 2> /dev/null
        return 0
    fi
    debug_log "【调试】nginx_stop：服务已停，仍发现残留 master（pid:${hit}），清理"
    for pid in $hit; do
        kill -TERM "$pid" 2> /dev/null || true
    done
    sleep 1
    for pid in $hit; do
        kill -0 "$pid" 2> /dev/null && kill -KILL "$pid" 2> /dev/null || true
    done
    rm -f "$SB_NGINX_PID" 2> /dev/null
    return 0
}

sb_nginx_running() {
    local pid
    if [ -s "$SB_NGINX_PID" ]; then
        pid="$(cat "$SB_NGINX_PID" 2> /dev/null | tr -d ' \r\n')"
        if [ -n "$pid" ] && _pid_is_sb_nginx "$pid"; then
            return 0
        fi
    fi
    # 兜底：pid 文件可能被删（服务管理器失败退出时会删、旧版清理也会删），
    # 但进程其实还活着在正常服务。按 exe 认领并把 pid 写回，面板/watchdog/停止流程
    # 立刻恢复对得上号，不至于「明明在跑却显示已停止」。
    pid="$(_sb_nginx_master_pids | head -n1)"
    [ -n "$pid" ] || return 1
    printf '%s\n' "$pid" > "$SB_NGINX_PID" 2> /dev/null
    chmod 600 "$SB_NGINX_PID" 2> /dev/null
    debug_log "【调试】sb_nginx_running：pid 文件缺失/失效，已按 exe 认领存活实例（pid=${pid}）"
    return 0
}

# 写沙箱主配置（daemon/pid/include 全在 prefix 内，不依赖 mime.types）
write_sb_nginx_conf() {
    local _tmp="${SB_NGINX_CONF}.tmp.$$"
    mkdir -p "$SB_NGINX_DIR/sbin" "$SB_NGINX_DIR/conf/conf.d" "$SB_NGINX_DIR/logs" "$SB_NGINX_DIR/temp" 2> /dev/null
    if ! cat > "$_tmp" << 'EOF'
daemon on;
pid logs/nginx.pid;
error_log logs/error.log warn;
events {
    # 128MB 小鸡上 1024 是浪费：每个连接都要占 nginx 的 buffer + 内核 socket 内存，
    # 客户端重连风暴时 512 已经远超实际并发，同时把内存上限压住
    worker_connections 512;
}
http {
    default_type text/plain;
    access_log logs/access.log;
    sendfile on;
    include conf.d/*.conf;
}
EOF
    then
        rm -f "$_tmp" 2> /dev/null
        return 1
    fi
    if ! mv -f "$_tmp" "$SB_NGINX_CONF" 2> /dev/null; then
        rm -f "$_tmp" 2> /dev/null
        return 1
    fi
    return 0
}

# 沙箱 nginx 语法检查（只测本脚本配置，不碰系统 nginx）
sb_nginx_test() {
    [ -x "$SB_NGINX_BIN" ] || return 1
    [ -f "$SB_NGINX_CONF" ] || return 1
    "$SB_NGINX_BIN" -p "$SB_NGINX_DIR/" -c conf/nginx.conf -t > /dev/null 2>&1
}

# 安装沙箱 Nginx（jirutka/nginx-binaries 静态二进制；同版本已存在则跳过下载）
install_nginx_pkg() {
    local arch tmp out cur_ver _expect _src _urls
    arch="$(_sb_nginx_arch)"
    if [ -z "$arch" ]; then
        red "❌ 暂不支持的架构（cpu=${cpu:-unknown}），无法安装沙箱 Nginx"
        return 1
    fi

    # 同版本已安装 → 跳过下载
    if [ -x "$SB_NGINX_BIN" ]; then
        cur_ver="$("$SB_NGINX_BIN" -v 2>&1 | sed -n 's/.*nginx\/\([0-9][0-9.]*\).*/\1/p')"
        if [ "$cur_ver" = "$NGINX_STATIC_VER" ]; then
            green "✅ 沙箱 Nginx 已安装 (v${cur_ver})，跳过下载"
            printf '%s' "$cur_ver" > "$NG_VER_FILE" 2> /dev/null || true
            return 0
        fi
        yellow "沙箱 Nginx 版本不匹配 (当前: ${cur_ver:-unknown}，期望: ${NGINX_STATIC_VER})，开始下载..."
    fi

    yellow "👉 正在下载沙箱 Nginx v${NGINX_STATIC_VER} (${arch})..."
    mkdir -p "$SB_NGINX_DIR/sbin" "$SB_NGINX_DIR/conf/conf.d" "$SB_NGINX_DIR/logs" "$SB_NGINX_DIR/temp" "$LOGS_DIR" 2> /dev/null
    out="$SB_NGINX_BIN"
    tmp="$out.tmp.$$"
    # 下载源顺序：SB_NGINX_URL（整体覆盖）→ 主源 → 备用源
    _src="nginx-${NGINX_STATIC_VER}-${arch}-linux"
    if [ -n "${SB_NGINX_URL:-}" ]; then
        _urls="$SB_NGINX_URL"
    else
        _urls="${SB_NGINX_URL_BASE}/${_src} ${SB_NGINX_URL_BACKUP}/${_src}"
    fi

    # 默认按架构取内置哈希，可 SB_NGINX_SHA256 整体覆盖
    _expect="${SB_NGINX_SHA256:-}"
    if [ -z "$_expect" ]; then
        case "$arch" in
            x86_64)  _expect="$SB_NGINX_SHA256_X86_64" ;;
            aarch64) _expect="$SB_NGINX_SHA256_AARCH64" ;;
        esac
    fi

    # 逐源下载 + 校验；单源失败自动重试一次（防 CDN 截断坏包），全部失败回退/报错
    local _url _attempt _ok=false _last_err
    for _url in $_urls; do
        for _attempt in 1 2; do
            rm -f "$tmp" 2> /dev/null
            yellow "    下载源: $_url (第 ${_attempt} 次)"
            (curl -fLo "$tmp" -# --connect-timeout 5 --max-time 120 --retry 2 --retry-delay 2 "$_url") \
                || {
                    if command -v wget > /dev/null 2>&1; then
                        # --dns-timeout/--read-timeout 为 GNU wget 专有参数，BusyBox wget 会直接报错
                        if wget --version 2> /dev/null | grep -q 'GNU Wget'; then
                            wget -O "$tmp" --tries=2 --timeout=120 --dns-timeout=5 --read-timeout=60 "$_url"
                        else
                            wget -O "$tmp" --tries=2 --timeout=120 "$_url"
                        fi
                    else
                        false
                    fi
                }

            if [ ! -s "$tmp" ]; then
                _last_err="下载文件为空"
                red "❌ 下载失败（${_url}）：$_last_err"
                continue
            fi

            # 拒绝下到 HTML 错误页
            if head -c 15 "$tmp" 2> /dev/null | grep -qi '<'; then
                _last_err="返回内容不是二进制"
                red "❌ 下载失败（${_url}）：$_last_err"
                continue
            fi

            # SHA256 供应链校验
            if [ -n "$_expect" ]; then
                local _computed
                _computed="$(file_sha256 "$tmp")"
                if [ -z "$_computed" ] || [ "$_computed" != "$_expect" ]; then
                    _last_err="SHA256 校验失败（期望 ${_expect}，实际 ${_computed:-无法计算}）"
                    red "❌ 下载失败（${_url}）：$_last_err"
                    continue
                fi
                green "✅ 沙箱 Nginx SHA256 校验通过"
            fi

            _ok=true
            break
        done
        [ "$_ok" = true ] && break
    done

    if [ "$_ok" != true ]; then
        rm -f "$tmp" 2> /dev/null
        # 补救：若磁盘上仍有旧版沙箱 nginx 可用，回退旧版继续（不中断主流程）
        if [ -x "$SB_NGINX_BIN" ] && "$SB_NGINX_BIN" -h > /dev/null 2>&1; then
            yellow "⚠️ 沙箱 Nginx 全部下载源失败（${_last_err:-未知原因}），已回退旧版继续使用 ($($SB_NGINX_BIN -v 2>&1 | head -n1))"
            return 0
        fi
        red "❌ 沙箱 Nginx 安装失败：${_last_err:-下载/校验均未通过}，且无可用旧版回退"
        return 1
    fi

    chmod +x "$tmp" 2> /dev/null
    if ! "$tmp" -v > /dev/null 2>&1; then
        # -v 非零退出属正常（nginx -v 打到 stderr 后退出 0；个别版本退出 1），再确认能执行
        if ! "$tmp" -h > /dev/null 2>&1 && ! "$tmp" -v 2>&1 | grep -qi nginx; then
            rm -f "$tmp" 2> /dev/null
            red "❌ 沙箱 Nginx 二进制无法执行"
            return 1
        fi
    fi
    if ! mv -f "$tmp" "$out" 2> /dev/null; then
        rm -f "$tmp" 2> /dev/null
        red "❌ 沙箱 Nginx 二进制替换失败：$out"
        return 1
    fi
    if ! write_sb_nginx_conf; then
        red "❌ 沙箱 Nginx 主配置写入失败：$SB_NGINX_CONF"
        return 1
    fi

    green "✅ 沙箱 Nginx 安装完成 ($("$SB_NGINX_BIN" -v 2>&1 | head -n1))"
    printf '%s' "$NGINX_STATIC_VER" > "$NG_VER_FILE" 2> /dev/null || true
    return 0
}

# Check if the given port is in the list of HTTPS CDN ports
# ================== 沙箱 Nginx 服务托管（systemd / openrc）==================
# 为什么要托管：沙箱 nginx 原来完全脱离服务管理器，只有 cron 看门狗（每 2 分钟）兜底，
#   → 被 OOM 杀掉最多躺 2 分钟；
#   → 整机重启后根本不起来（pid 文件不在了，而看门狗按设计「没有 pid 文件 = 用户主动停的」不碰）。
# 这里给它建独立 unit，服务名固定为 `sb-nginx`，绝不与系统的 `nginx.service` 撞名。
#
# 两个实现细节：
#   1) nginx.conf 里是 `daemon on;`，所以 unit 用 Type=forking + PIDFile 跟踪 master。
#      不能写 `-g 'daemon off;'` —— 那会和配置文件里的 `daemon on;` 撞
#      "daemon directive is duplicate"，nginx 直接起不来。
#   2) 用 Restart=always 但带熔断（RestartSec=10s / StartLimitBurst=5 / 300s）。
#      nginx 与 sing-box 不同：端口被别人占、配置写错都是**持久性**故障，
#      无限重启只会把 error.log 刷爆；5 次之后停在 failed 等人工介入更合适。
#      用户在菜单里手动启动时会 reset-failed，相当于「我改好了，再试一次」。
_sb_nginx_unit_exists() {
    [ -f "/etc/systemd/system/${SB_NGINX_SVC}.service" ] || [ -f "/etc/init.d/${SB_NGINX_SVC}" ]
}

install_nginx_unit() {
    [ -x "$SB_NGINX_BIN" ] || return 1

    if has_systemd && [ "$EUID" -eq 0 ]; then
        local _unit="/etc/systemd/system/${SB_NGINX_SVC}.service"
        # 已写过同一版模板就跳过，避免每次 ins 都 daemon-reload
        if [ -f "$_unit" ] && grep -q '^# unit-rev: 2$' "$_unit" 2> /dev/null; then
            # 模板已是最新，但仍要确认它真的 enabled：用户可能手工 systemctl disable 过。
            # 重装只重建文件、不重新 enable 的话，重启机器 nginx 就不会起来了。
            if ! systemctl is-enabled "$SB_NGINX_SVC" > /dev/null 2>&1; then
                systemctl enable "$SB_NGINX_SVC" > /dev/null 2>&1
                systemctl is-enabled "$SB_NGINX_SVC" > /dev/null 2>&1 \
                    || yellow "⚠ systemctl enable ${SB_NGINX_SVC} 失败，重启后沙箱 Nginx 可能不会自动启动"
            fi
            return 0
        fi
        cat > "$_unit" << EOF
[Unit]
Description=sb nginx service (sandboxed subscribe/argo gateway)
After=network.target
# unit-rev: 2
# 与 sb.service 不同：nginx 的故障（端口被占/配置写错）多为持久性，
# 重启 5 次仍失败就停在 failed 等人工介入，不无限刷日志。
StartLimitBurst=5
StartLimitIntervalSec=300

[Service]
Type=forking
PIDFile=$SB_NGINX_PID
NoNewPrivileges=yes
LimitNOFILE=65535
ExecStartPre=/bin/sh -c 'test -x "$SB_NGINX_BIN"'
ExecStartPre=/bin/sh -c 'test -f "$SB_NGINX_CONF"'
ExecStart="$SB_NGINX_BIN" -p "$SB_NGINX_DIR/" -c conf/nginx.conf
ExecReload="$SB_NGINX_BIN" -p "$SB_NGINX_DIR/" -c conf/nginx.conf -s reload
ExecStop="$SB_NGINX_BIN" -p "$SB_NGINX_DIR/" -c conf/nginx.conf -s quit
Restart=always
RestartSec=10s
TimeoutStartSec=30
TimeoutStopSec=20

[Install]
WantedBy=multi-user.target
EOF
        systemctl daemon-reload > /dev/null 2>&1
        systemctl enable "$SB_NGINX_SVC" > /dev/null 2>&1
        systemctl is-enabled "$SB_NGINX_SVC" > /dev/null 2>&1 \
            || yellow "⚠ systemctl enable ${SB_NGINX_SVC} 失败，重启后沙箱 Nginx 可能不会自动启动"
        debug_print green "✅ 已启用沙箱 Nginx 服务托管（${SB_NGINX_SVC}.service，随开机自启）"
        return 0
    fi

    if command -v rc-service > /dev/null 2>&1; then
        local _init="/etc/init.d/${SB_NGINX_SVC}"
        if [ -f "$_init" ] && grep -q 'unit-rev: 7' "$_init" 2> /dev/null; then
            # 同上：init 脚本在，也要确认它真的挂进了 default 运行级
            if [ ! -e "/etc/runlevels/default/$SB_NGINX_SVC" ]; then
                rc-update add "$SB_NGINX_SVC" default > /dev/null 2>&1
                [ -e "/etc/runlevels/default/$SB_NGINX_SVC" ] \
                    || yellow "⚠ rc-update add ${SB_NGINX_SVC} 失败，重启后沙箱 Nginx 可能不会自动启动"
            fi
            return 0
        fi
        # nginx 自己会 fork 到后台（conf 里是 `daemon on;`），所以：
        #   1) **不能**挂 supervisor="supervise-daemon" —— 它跟踪的是自己 exec 出来的
        #      那个进程，nginx 父进程 fork 完立刻退出 → 被判定「崩了」→ 每 10 秒重拉，
        #      每次重拉都撞 Address in use，5 次后放弃，服务显示 stopped，真正的 master
        #      成了「孤儿」。nginx error.log 里那一片 `bind() ... failed (98)` 就是它。
        #   2) **也不能**只用 openrc 默认的 started()：它认不出这种「命令已退出但
        #      进程还在」的守护进程，结果 status=stopped / stop=already stopped /
        #      start=already running 三连，实际 master 一直在跑。
        # 做法（与 Alpine 官方 main/nginx/nginx.initd 同思路）：pidfile 由 nginx 自己写，
        # started/start/stop 全部直接用 start-stop-daemon 按 pidfile 判定。
        cat > "$_init" << EOF
#!/sbin/openrc-run
# unit-rev: 7
description="sb nginx service (sandboxed subscribe/argo gateway)"
command="$SB_NGINX_BIN"
command_args="-p \\"$SB_NGINX_DIR/\\" -c conf/nginx.conf"
pidfile="$SB_NGINX_PID"

# openrc 自带的 status/started 判定不出「命令已 fork 退出、进程还在」的守护进程，
# 所以这几个都显式覆盖。用 /proc/<pid>/exe 校验 pid 归属（同时接受
# "command (deleted)"：升级替换二进制后旧 master 的 exe 会带这个后缀，
# 不能因此误判为已停止并重复启动）。发信号也直接按校验过的 pid 发。
_sb_pid_is_ours() {
    [ -s "\$pidfile" ] || return 1
    _sb_ip=\$(cat "\$pidfile" 2>/dev/null | tr -d ' \r\n')
    [ -n "\$_sb_ip" ] || return 1
    kill -0 "\$_sb_ip" 2>/dev/null || return 1
    _sb_ie=\$(readlink "/proc/\$_sb_ip/exe" 2>/dev/null)
    case "\$_sb_ie" in
        "\$command" | "\$command (deleted)") return 0 ;;
        "") return 0 ;;
        *) return 1 ;;
    esac
}

started() {
    _sb_pid_is_ours
}

status() {
    if started; then
        echo "status: started"
        return 0
    fi
    echo "status: stopped"
    return 3
}

start() {
    ebegin "Starting \${RC_SVCNAME}"
    if _sb_pid_is_ours; then
        eend 0
        return 0
    fi
    rm -f "\$pidfile" 2> /dev/null
    eval "set -- \$command_args"
    "\$command" "\$@"
    eend \$?
}

stop() {
    ebegin "Stopping \${RC_SVCNAME}"
    if ! _sb_pid_is_ours; then
        rm -f "\$pidfile" 2> /dev/null
        eend 0
        return 0
    fi
    _sb_np=\$(cat "\$pidfile" 2>/dev/null | tr -d ' \r\n')
    if [ -n "\$_sb_np" ]; then
        kill -QUIT "\$_sb_np" 2> /dev/null || true
        _sb_w=0
        while kill -0 "\$_sb_np" 2> /dev/null && [ "\$_sb_w" -lt 5 ]; do
            sleep 1
            _sb_w=\$((_sb_w + 1))
        done
        if kill -0 "\$_sb_np" 2> /dev/null; then
            kill -TERM "\$_sb_np" 2> /dev/null || true
            sleep 1
        fi
        if kill -0 "\$_sb_np" 2> /dev/null; then
            kill -KILL "\$_sb_np" 2> /dev/null || true
            _sb_w=0
            while kill -0 "\$_sb_np" 2> /dev/null && [ "\$_sb_w" -lt 3 ]; do
                sleep 1
                _sb_w=\$((_sb_w + 1))
            done
        fi
    fi
    # 只有确认进程真的退出才删 pidfile 并报成功，否则服务状态会与实际不符
    if [ -n "\$_sb_np" ] && kill -0 "\$_sb_np" 2> /dev/null; then
        eend 1
        return 1
    fi
    rm -f "\$pidfile" 2> /dev/null
    eend 0
}

reload() {
    ebegin "Reloading \${RC_SVCNAME} configuration"
    # 先确认 pidfile 确实指向本服务的进程，避免重启后 pid 被复用时给无关进程发 HUP
    if ! _sb_pid_is_ours; then
        eend 1
        return 1
    fi
    _sb_np=\$(cat "\$pidfile" 2>/dev/null | tr -d ' \r\n')
    if [ -z "\$_sb_np" ]; then
        eend 1
        return 1
    fi
    kill -HUP "\$_sb_np" 2> /dev/null
    eend \$?
}
EOF
        chmod 755 "$_init" 2> /dev/null
        rc-update add "$SB_NGINX_SVC" default > /dev/null 2>&1
        [ -e "/etc/runlevels/default/$SB_NGINX_SVC" ] \
            || yellow "⚠ rc-update add ${SB_NGINX_SVC} 失败，重启后沙箱 Nginx 可能不会自动启动"
        debug_print green "✅ 已启用沙箱 Nginx 服务托管（/etc/init.d/${SB_NGINX_SVC}，随开机自启）"
        return 0
    fi

    debug_log "【调试】install_nginx_unit：当前环境无 systemd/openrc，跳过服务托管"
    return 0
}

# 统一启动入口：有 unit 就走服务管理器（能 reset 熔断计数），没有就直跑二进制（老行为）
_sb_nginx_start_raw() {
    if _sb_nginx_unit_exists; then
        if command -v systemctl > /dev/null 2>&1 && [ -d /run/systemd/system ]; then
            # 熔断后用户手动触发，视为「我改好了，再试一次」
            if [ "$(systemctl is-failed "$SB_NGINX_SVC" 2> /dev/null)" = "failed" ]; then
                systemctl reset-failed "$SB_NGINX_SVC" > /dev/null 2>&1
            fi
            systemctl start "$SB_NGINX_SVC" > /dev/null 2>&1
            return $?
        fi
        if command -v rc-service > /dev/null 2>&1; then
            rc-service "$SB_NGINX_SVC" start > /dev/null 2>&1
            return $?
        fi
    fi
    "$SB_NGINX_BIN" -p "$SB_NGINX_DIR/" -c conf/nginx.conf
}

# 统一停止入口：返回 0 表示「已交给服务管理器并停好了」，调用方可直接返回
_sb_nginx_stop_raw() {
    # ⚠️ 只有「确实由服务管理器托管、且当前就是 active」时才走 systemctl stop。
    #    否则（老安装升级上来：unit 刚建好但 nginx 还是脚本手工起的那个进程）
    #    systemctl stop 既停不掉它，还会执行 ExecStop=`nginx -s quit`，
    #    拿 pid 文件去误杀一个不受 systemd 管理的进程 —— 状态对不上，容易连环出错。
    if _sb_nginx_unit_exists; then
        if command -v systemctl > /dev/null 2>&1 && [ -d /run/systemd/system ]; then
            case "$(systemctl is-active "$SB_NGINX_SVC" 2> /dev/null)" in
                active | activating | reloading)
                    if ! systemctl stop "$SB_NGINX_SVC" > /dev/null 2>&1; then
                        red "❌ 沙箱 Nginx 服务停止失败（systemd）：systemctl stop $SB_NGINX_SVC"
                        return 2
                    fi
                    _sb_nginx_reap_stray
                    return 0
                    ;;
            esac
            return 1
        fi
        if command -v rc-service > /dev/null 2>&1; then
            if rc-service "$SB_NGINX_SVC" status > /dev/null 2>&1; then
                if ! rc-service "$SB_NGINX_SVC" stop > /dev/null 2>&1; then
                    red "❌ 沙箱 Nginx 服务停止失败（openrc）：rc-service $SB_NGINX_SVC stop"
                    return 2
                fi
                _sb_nginx_reap_stray
                return 0
            fi
            return 1
        fi
    fi
    return 1
}

# 卸载时移除服务托管（先停再取消自启，最后删文件）
remove_nginx_unit() {
    local _svc="$SB_NGINX_SVC"
    if [ -f "/etc/systemd/system/${_svc}.service" ]; then
        systemctl stop "$_svc" > /dev/null 2>&1
        systemctl disable "$_svc" > /dev/null 2>&1
        rm -f "/etc/systemd/system/${_svc}.service" 2> /dev/null
        systemctl daemon-reload > /dev/null 2>&1
        green "  ✓ 已移除沙箱 Nginx 服务托管（${_svc}.service）"
    fi
    if [ -f "/etc/init.d/${_svc}" ]; then
        rc-service "$_svc" stop > /dev/null 2>&1
        rc-update del "$_svc" default > /dev/null 2>&1
        rm -f "/etc/init.d/${_svc}" 2> /dev/null
        green "  ✓ 已移除沙箱 Nginx 服务托管（/etc/init.d/${_svc}）"
    fi
    return 0
}

is_https_cdn_port() {
    local p="${1:-}"
    local x
    for x in "${HTTPS_CDN_PORTS[@]}"; do
        [ "$p" = "$x" ] && return 0
    done
    return 1
}

# ✅规范化 cdn_pt：非法就回退到默认端口（默认 443）
normalize_cdn_pt() {
    local p="${1:-}"
    local fallback="${2:-443}"

    # 空值直接回退
    [ -z "$p" ] && {
        echo "$fallback"
        return 0
    }

    # 非法端口回退
    if ! is_https_cdn_port "$p"; then
        yellow "❗ cdn_pt=$p 非法，仅支持 ${HTTPS_CDN_PORTS_TEXT}，已回退为 ${fallback}" >&2
        echo "$fallback"
        return 0
    fi

    echo "$p"
}

# 规范化任意 TCP/UDP 端口（1-65535）：非法回退 fallback；输出十进制（去前导零）
normalize_port_or() {
    local p="${1:-}" fallback="${2:-443}" n=""
    case "$p" in
        '' | *[!0-9]*)
            yellow "❗ 端口值 ${p:-空} 非法（需 1-65535），已回退为 ${fallback}" >&2
            echo "$fallback"
            return 0
            ;;
    esac
    if [ "${#p}" -gt 5 ]; then
        yellow "❗ 端口值 ${p} 非法（需 1-65535），已回退为 ${fallback}" >&2
        echo "$fallback"
        return 0
    fi
    n=$((10#$p))
    if [ "$n" -lt 1 ] || [ "$n" -gt 65535 ]; then
        yellow "❗ 端口值 ${p} 非法（需 1-65535），已回退为 ${fallback}" >&2
        echo "$fallback"
        return 0
    fi
    echo "$n"
}

# 调用规范化函数
# ✅ 规范化 cdn_pt（让后续写入文件/输出节点都统一）
cdn_pt="$(normalize_cdn_pt "$cdn_pt" 443)"
# vl_sni_pt 是 VLESS Reality 握手伪装端口（1-65535 任意合法端口），不能套用 CDN 443 系白名单
vl_sni_pt="$(normalize_port_or "$vl_sni_pt" 443)"
export vl_sni_pt
export cdn_pt

# ================== 处理tunnel的json ==================

# ================== 端口占用登记（在内存中统一记录，随机端口直接查重） ==================
# 全局关联数组（哈希）：本脚本运行期间所有已被占用的本地端口 → O(1) 查重，替代线性扫描
declare -A SB_TAKEN_PORTS=()
# 全局关联数组（哈希）：系统当前监听的 TCP/UDP 端口快照，由 sb_load_system_ports 一次性加载，
# 避免 rand_port 每次候选都重新 fork ss -ltn / ss -uln 子进程
declare -A SB_SYS_PORTS=()

# 判断两个端口值是否相同（忽略前导零，如 08080 == 8080）
_ports_equal() {
    local _a="${1:-}" _b="${2:-}"
    case "$_a" in '' | *[!0-9]*) return 1 ;; esac
    case "$_b" in '' | *[!0-9]*) return 1 ;; esac
    [ "${#_a}" -le 5 ] || return 1
    [ "${#_b}" -le 5 ] || return 1
    [ "$((10#$_a))" -eq "$((10#$_b))" ]
}

# 登记一个端口为“已占用”（幂等；非法/越界端口忽略）
sb_take_port() {
    local p="$1"
    [ -z "$p" ] && return 0
    # 只接受有效端口号（1-65535）
    case "$p" in *[!0-9]*) return 0 ;; esac
    [ "${#p}" -le 5 ] || return 0
    # 归一化十进制：08080 与 8080 视为同一端口，否则随机分配会重复
    p=$((10#$p))
    { [ "$p" -ge 1 ] && [ "$p" -le 65535 ]; } || return 0
    # 幂等：已登记直接返回
    [ -n "${SB_TAKEN_PORTS[$p]+x}" ] && return 0
    SB_TAKEN_PORTS[$p]=1
    return 0
}

# 判断端口是否已被本脚本登记占用
sb_port_taken() {
    local p="$1"
    [ -n "$p" ] || return 1
    case "$p" in *[!0-9]*) return 1 ;; esac
    [ "${#p}" -le 5 ] || return 1
    p=$((10#$p))
    # +x：只要键存在即命中（值是 1，此处恒真判断用键是否存在）
    [ -n "${SB_TAKEN_PORTS[$p]+x}" ]
}

# 一次性把系统当前监听的 TCP/UDP 端口灌进内存（无 ss 时为空集合，
# rand_port 自动退化为只查本脚本登记端口，等价于旧行为）
sb_load_system_ports() {
    SB_SYS_PORTS=()
    command -v ss > /dev/null 2>&1 || return 0
    local _lp
    while read -r _lp; do
        [ -z "$_lp" ] && continue
        # "0.0.0.0:8080" / "[::]:8443" / ":::8001" → 提取纯端口
        _lp="${_lp##*:}"
        printf '%s' "$_lp" | grep -qE '^[0-9]+$' || continue
        SB_SYS_PORTS[$_lp]=1
    done < <( { ss -ltn 2>/dev/null; ss -uln 2>/dev/null; } | awk '{print $4}' )
}

# 登记所有已知端口：环境变量 / 服务端口 / 已落盘的端口文件
# 这样 rand_port 随机时会主动避开，避免与其他协议/服务端口冲突
sb_take_known_ports() {
    local p f
    for p in "$port_vm_ws" "$port_vl_ws" "$port_tr" "$port_hy2" "$port_vlr" "$port_tu" "$port_any" "$port_socks5"; do
        sb_take_port "$p"
    done
    sb_take_port "${nginx_pt:-$NGINX_DEFAULT_PORT}"
    sb_take_port "${argo_pt:-$ARGO_DEFAULT_PORT}"
    # 已落盘的端口文件（覆盖安装时这些端口仍会被复用，同样算已占用）
    for f in "$SINGBOX_FOLDER_PATH"/port_* "$SINGBOX_FOLDER_PATH/nginx_port" "$SINGBOX_FOLDER_PATH/argoport"; do
        [ -s "$f" ] && sb_take_port "$(tr -d '\r\n' < "$f" 2>/dev/null)"
    done
}

# 脚本启动时先登记已知端口 + 加载系统监听端口快照（CLI 无交互模式在此就位）
sb_take_known_ports
sb_load_system_ports

# 随机端口（最多重试 40 次）
# 第一层：内存快照快速跳过（已知占用直接跳过，安装时连续分配，单次 ss 快照足够）
# 第二层：实时 ss 检测兜底（交互菜单停留时间长，系统端口可能变化，必须保证准确性）
rand_port() {
    # 用法：rand_port [变量名]（推荐）；不传变量名时兼容旧式 $(rand_port)
    # ⚠️ 必须用「变量名」形式调用：$(rand_port) 会开子壳，子壳里的 sb_take_port 不会回写父进程，
    #    导致本次运行内后续随机端口看不到已分配的端口而重复。传变量名时直接 printf -v 到调用方变量。
    local _outvar="${1:-}"
    local p="" tries=0 _ok=0
    while [ "$tries" -lt 40 ]; do
        # 优先用 shuf（最常见）
        if command -v shuf > /dev/null 2>&1; then
            p="$(shuf -i 10000-65535 -n 1)"
        elif command -v awk > /dev/null 2>&1; then
            # 备选：awk + 随机种子（兼容性很好）
            p="$(awk -v s="$(od -An -N4 -tu4 /dev/urandom 2>/dev/null)" 'BEGIN{srand(s); print int(10000 + rand()*55535)}')"
        else
            # 兜底：用时间戳拼一个（保证有结果）
            p=$((($(date +%s) % 55535) + 10000))
        fi
        tries=$((tries + 1))
        case "$p" in '' | *[!0-9]*) continue ;; esac
        [ "$p" -ge 10000 ] && [ "$p" -le 65535 ] || continue
        # 1) 本脚本已登记端口（其他协议/服务端口，含本次运行内已随机出的端口）→ 内存 O(1)
        sb_port_taken "$p" && continue
        # 2) 系统当前已监听端口（内存快照预筛；安装流程集中时命中率高，可跳过 ss fork）
        [ -n "${SB_SYS_PORTS[$p]+x}" ] && continue
        # 3) 实时 ss 检测（交互场景停顿久、系统端口可能变化，必须保证准确性）
        if command -v ss > /dev/null 2>&1; then
            if { ss -ltn 2>/dev/null; ss -uln 2>/dev/null; } | grep -qE "[:.]${p}[[:space:]]"; then
                continue
            fi
        fi
        _ok=1
        break
    done
    if [ "$_ok" != "1" ]; then
        # 随机 40 次仍全被占用（罕见）：顺序找空闲端口，绝不返回已占用端口
        p=10000
        while [ "$p" -le 65535 ]; do
            if ! sb_port_taken "$p" && [ -z "${SB_SYS_PORTS[$p]+x}" ]; then
                if ! command -v ss > /dev/null 2>&1 \
                    || ! { ss -ltn 2>/dev/null; ss -uln 2>/dev/null; } | grep -qE "[:.]${p}[[:space:]]"; then
                    _ok=1
                    break
                fi
            fi
            p=$((p + 1))
        done
    fi
    [ "$_ok" = "1" ] || return 1
    # 随机成功后自动登记，避免本次运行内后续随机端口重复
    sb_take_port "$p"
    if [ -n "$_outvar" ]; then
        printf -v "$_outvar" '%s' "$p"
    else
        printf '%s\n' "$p"
    fi
    return 0
}

# 生成 UUID v4
gen_uuid() {
    local _g
    _g="$(cat /proc/sys/kernel/random/uuid 2>/dev/null)"
    [ -z "$_g" ] && _g="$(uuidgen 2>/dev/null | tr '[:upper:]' '[:lower:]')"
    if [ -z "$_g" ]; then
        _g="$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')"
        # 8-4-4-4-12，version=4 / variant=a；原来的写法漏了第 12、16 位，
        # 末段只剩 11 个字符 → 生成 35 位的非法 UUID
        _g="${_g:0:8}-${_g:8:4}-4${_g:13:3}-a${_g:17:3}-${_g:20:12}"
    fi
    printf '%s' "$_g"
}

# 生成 reality_private（32 字节随机 base64）
gen_reality_private() {
    head -c 32 /dev/urandom 2>/dev/null | base64 | tr -d '\n'
}

gen_socks5_username() {
    tr -dc 'A-Za-z0-9' < /dev/urandom | head -c 10
}

gen_socks5_password() {
    tr -dc 'A-Za-z0-9' < /dev/urandom | head -c 12
}

init_socks5_credentials() {
    if [ -n "${socks5_username:-}" ]; then
        sb_write_atomic "$SINGBOX_FOLDER_PATH/socks5_user" "$socks5_username" 600 || {
            red "❌ 写入 Socks5 用户名文件失败：$SINGBOX_FOLDER_PATH/socks5_user"
            return 1
        }
    elif [ -s "$SINGBOX_FOLDER_PATH/socks5_user" ]; then
        socks5_username=$(cat "$SINGBOX_FOLDER_PATH/socks5_user")
    else
        socks5_username=$(gen_socks5_username)
        sb_write_atomic "$SINGBOX_FOLDER_PATH/socks5_user" "$socks5_username" 600 || {
            red "❌ 写入 Socks5 用户名文件失败：$SINGBOX_FOLDER_PATH/socks5_user"
            return 1
        }
    fi

    if [ -n "${socks5_password:-}" ]; then
        sb_write_atomic "$SINGBOX_FOLDER_PATH/socks5_pass" "$socks5_password" 600 || {
            red "❌ 写入 Socks5 密码文件失败：$SINGBOX_FOLDER_PATH/socks5_pass"
            return 1
        }
    elif [ -s "$SINGBOX_FOLDER_PATH/socks5_pass" ]; then
        socks5_password=$(cat "$SINGBOX_FOLDER_PATH/socks5_pass")
    else
        socks5_password=$(gen_socks5_password)
        sb_write_atomic "$SINGBOX_FOLDER_PATH/socks5_pass" "$socks5_password" 600 || {
            red "❌ 写入 Socks5 密码文件失败：$SINGBOX_FOLDER_PATH/socks5_pass"
            return 1
        }
    fi

    chmod 600 "$SINGBOX_FOLDER_PATH/socks5_user" "$SINGBOX_FOLDER_PATH/socks5_pass" 2> /dev/null || true
    return 0
}

# 初始化 socks5 IP白名单配置：从环境变量或文件加载/保存
init_socks5_whitelist() {
    local _bad_ips=""
    local _old_wl="" _had_wl=0
    if [ -s "$SINGBOX_FOLDER_PATH/socks5_wl_flag" ]; then
        _old_wl="$(cat "$SINGBOX_FOLDER_PATH/socks5_wl_flag" 2> /dev/null | tr -d '\r\n')"
        _had_wl=1
    fi
    # socks5_ips 走 sb_write_atomic / rm -f，失败时旧文件本身未被截断，只需恢复已写入的开关文件
    _socks5_wl_rollback() {
        if [ "$_had_wl" = "1" ]; then
            sb_write_atomic "$SINGBOX_FOLDER_PATH/socks5_wl_flag" "$_old_wl" > /dev/null 2>&1
        else
            rm -f "$SINGBOX_FOLDER_PATH/socks5_wl_flag" 2> /dev/null
        fi
    }
    # ⚠️ 环境变量优先（覆盖安装时显式传值必须能改掉旧配置）；
    #    以前是「文件先覆盖变量」，导致 `socks5_wl_flag=false sb ins` 永远关不掉白名单
    #    显式传空（如 socks5_ips= / socks5_wl_flag=）也要生效，不能回读旧文件
    if [ -z "${_SB_HAS_SOCKS5_WL_FLAG:-}" ] && [ -z "${socks5_wl_flag:-}" ] && [ -s "$SINGBOX_FOLDER_PATH/socks5_wl_flag" ]; then
        socks5_wl_flag=$(cat "$SINGBOX_FOLDER_PATH/socks5_wl_flag" | tr -d '\r\n')
    fi
    if [ -z "${_SB_HAS_SOCKS5_IPS:-}" ] && [ -z "${socks5_ips:-}" ] && [ -s "$SINGBOX_FOLDER_PATH/socks5_ips" ]; then
        socks5_ips=$(cat "$SINGBOX_FOLDER_PATH/socks5_ips" 2> /dev/null)
    fi
    # 统一分隔符（换行/空格/逗号 → 逗号），避免校验器与规则生成器口径不一致
    socks5_ips="$(_socks5_norm_ips "${socks5_ips:-}")"

    # 白名单条目先校验再落盘：含非法 IP/CIDR 时直接失败，避免「显示已开启但规则被跳过」
    if [ -n "${socks5_ips:-}" ]; then
        _bad_ips="$(_socks5_invalid_ip_list "$socks5_ips")"
        if [ -n "$_bad_ips" ]; then
            red "❌ Socks5 白名单包含非法 IP/CIDR：${_bad_ips}"
            red "   请修正 socks5_ips（IPv4 掩码 0-32 / IPv6 掩码 0-128）后重试"
            return 1
        fi
    fi

    # 归一化成 true/false 再落盘：接受 true/1/yes/on 等写法，避免「写了 1 却不生效」
    if is_true "${socks5_wl_flag:-}"; then
        socks5_wl_flag=true
    else
        socks5_wl_flag=false
    fi
    sb_write_atomic "$SINGBOX_FOLDER_PATH/socks5_wl_flag" "$socks5_wl_flag" || {
        red "❌ 写入 Socks5 白名单开关文件失败：$SINGBOX_FOLDER_PATH/socks5_wl_flag"
        return 1
    }

    if [ -n "${socks5_ips:-}" ]; then
        if ! sb_write_atomic "$SINGBOX_FOLDER_PATH/socks5_ips" "$socks5_ips"; then
            if _socks5_wl_rollback; then
                red "❌ 写入 Socks5 白名单 IP 文件失败：$SINGBOX_FOLDER_PATH/socks5_ips（已恢复原白名单配置）"
            else
                red "❌ 写入 Socks5 白名单 IP 文件失败，且恢复原白名单配置失败：$SINGBOX_FOLDER_PATH"
            fi
            return 1
        fi
    elif [ -n "${_SB_HAS_SOCKS5_IPS:-}" ]; then
        # 显式传空：清掉旧落盘白名单，避免下次又恢复旧条目
        if ! rm -f "$SINGBOX_FOLDER_PATH/socks5_ips" 2> /dev/null; then
            if _socks5_wl_rollback; then
                red "❌ 清除旧 Socks5 白名单文件失败：$SINGBOX_FOLDER_PATH/socks5_ips（已恢复原白名单配置）"
            else
                red "❌ 清除旧 Socks5 白名单文件失败，且恢复原白名单配置失败：$SINGBOX_FOLDER_PATH"
            fi
            return 1
        fi
    fi
    return 0
}

# 清除本脚本添加的所有 iptables/ip6tables 规则（通过 --comment 标记识别）
flush_singbox_iptables_rules() {
    local _cmt
    for _cmt in "$IPTABLES_COMMENT_SINGBOX" "$IPTABLES_COMMENT_SOCKS5"; do
        if command -v iptables > /dev/null 2>&1; then
            while iptables -L INPUT -n --line-numbers 2>/dev/null | grep -q "$_cmt"; do
                local _ln
                _ln=$(iptables -L INPUT -n --line-numbers 2>/dev/null | grep "$_cmt" | head -1 | awk '{print $1}')
                [ -n "$_ln" ] && iptables -D INPUT "$_ln" 2>/dev/null || break
            done
        fi
        if command -v ip6tables > /dev/null 2>&1; then
            while ip6tables -L INPUT -n --line-numbers 2>/dev/null | grep -q "$_cmt"; do
                local _ln
                _ln=$(ip6tables -L INPUT -n --line-numbers 2>/dev/null | grep "$_cmt" | head -1 | awk '{print $1}')
                [ -n "$_ln" ] && ip6tables -D INPUT "$_ln" 2>/dev/null || break
            done
        fi
    done
}

# 保存 iptables/ip6tables 规则（跨重启持久化）
_save_iptables_rules() {
    local os_name="" _fail=0
    [ -f /etc/os-release ] && os_name=$(awk -F= '/^NAME/{print $2}' /etc/os-release 2>/dev/null)
    mkdir -p /etc/iptables 2>/dev/null || _fail=1
    # 先写临时文件再原子替换：iptables-save 失败时不能把已保存的规则截成空文件
    local _tmp="/etc/iptables/.rules.tmp.$$"
    if command -v iptables-save > /dev/null 2>&1; then
        if iptables-save > "$_tmp" 2>/dev/null && [ -s "$_tmp" ]; then
            mv -f "$_tmp" /etc/iptables/rules.v4 2>/dev/null || { rm -f "$_tmp" 2>/dev/null; _fail=1; }
        else
            rm -f "$_tmp" 2>/dev/null
            _fail=1
        fi
    fi
    if command -v ip6tables-save > /dev/null 2>&1; then
        if ip6tables-save > "$_tmp" 2>/dev/null && [ -s "$_tmp" ]; then
            mv -f "$_tmp" /etc/iptables/rules.v6 2>/dev/null || { rm -f "$_tmp" 2>/dev/null; _fail=1; }
        else
            rm -f "$_tmp" 2>/dev/null
            _fail=1
        fi
    fi
    if [[ "$os_name" == *"Debian"* || "$os_name" == *"Ubuntu"* ]]; then
        if command -v netfilter-persistent > /dev/null 2>&1; then
            netfilter-persistent save > /dev/null 2>&1 || _fail=1
        fi
    fi
    return "$_fail"
}

# 为所有 sing-box 协议端口添加 iptables ACCEPT 规则（通过 --comment 标记识别）
# socks5 无白名单时用 doraemon_singbox_rule，有白名单时由 apply_socks5_whitelist 处理
apply_singbox_iptables_rules() {
    local sbj="$SINGBOX_FOLDER_PATH/sb.json"
    [ ! -s "$sbj" ] && return 0

    # 获取 socks5 端口和白名单状态
    local port_socks5=""
    local wl_flag=""
    local wl_ips=""
    [ -s "$SINGBOX_FOLDER_PATH/socks5_wl_flag" ] && wl_flag=$(cat "$SINGBOX_FOLDER_PATH/socks5_wl_flag" | tr -d '\r\n')
    [ -s "$SINGBOX_FOLDER_PATH/socks5_ips" ] && wl_ips=$(cat "$SINGBOX_FOLDER_PATH/socks5_ips" | tr -d ' \r\n')
    port_socks5=$(jq -r '.inbounds[]? | select(.tag == "socks5-sb") | .listen_port // empty' "$sbj" 2>/dev/null)
    [ -z "$port_socks5" ] && [ -s "$SINGBOX_FOLDER_PATH/port_socks5" ] && port_socks5=$(cat "$SINGBOX_FOLDER_PATH/port_socks5" | tr -d '\r\n')

    # 获取所有协议端口和标签（排除 socks5）
    local _ports_tags=""
    _ports_tags=$(jq -r '.inbounds[]? | select(.tag != "socks5-sb") | "\(.tag)\t\(.listen_port // empty)"' "$sbj" 2>/dev/null | LC_ALL=C sort -t$'\t' -k2,2n | awk '!seen[$0]++')

    local _has_rule=false _fail=0

    # 根据协议标签判断需要 TCP 还是 UDP
    # TCP: vmess/trojan/vless/anytls
    # UDP: hy2/tuic
    local OLD_IFS="$IFS"
    IFS=$'\n'
    for _pt in $_ports_tags; do
        [ -z "$_pt" ] && continue
        local _tag="${_pt%%	*}"
        local _port="${_pt#*	}"
        [ -z "$_port" ] && continue

        local _need_tcp=false _need_udp=false
        case "$_tag" in
            *hy2*)    _need_udp=true ;;
            *tuic*)   _need_udp=true ;;
            *)        _need_tcp=true ;;
        esac

        if command -v iptables > /dev/null 2>&1; then
            if $_need_tcp; then
                iptables -A INPUT -p tcp --dport "$_port" -j ACCEPT -m comment --comment "$IPTABLES_COMMENT_SINGBOX" 2>/dev/null \
                    && _has_rule=true || _fail=1
            fi
            if $_need_udp; then
                iptables -A INPUT -p udp --dport "$_port" -j ACCEPT -m comment --comment "$IPTABLES_COMMENT_SINGBOX" 2>/dev/null \
                    && _has_rule=true || _fail=1
            fi
        fi
        if command -v ip6tables > /dev/null 2>&1; then
            if $_need_tcp; then
                ip6tables -A INPUT -p tcp --dport "$_port" -j ACCEPT -m comment --comment "$IPTABLES_COMMENT_SINGBOX" 2>/dev/null \
                    && _has_rule=true || _fail=1
            fi
            if $_need_udp; then
                ip6tables -A INPUT -p udp --dport "$_port" -j ACCEPT -m comment --comment "$IPTABLES_COMMENT_SINGBOX" 2>/dev/null \
                    && _has_rule=true || _fail=1
            fi
        fi
    done
    IFS="$OLD_IFS"

    # 为 socks5 端口添加 ACCEPT 规则（仅当无白名单时，socks5 只用 TCP）
    # 白名单开关打开但 IP 列表为空时同样等同于关闭（与界面提示一致），不能漏掉 ACCEPT
    if [ -n "$port_socks5" ] && { ! is_true "$wl_flag" || [ -z "$wl_ips" ]; }; then
        if command -v iptables > /dev/null 2>&1; then
            iptables -A INPUT -p tcp --dport "$port_socks5" -j ACCEPT -m comment --comment "$IPTABLES_COMMENT_SINGBOX" 2>/dev/null \
                && _has_rule=true || _fail=1
        fi
        if command -v ip6tables > /dev/null 2>&1; then
            ip6tables -A INPUT -p tcp --dport "$port_socks5" -j ACCEPT -m comment --comment "$IPTABLES_COMMENT_SINGBOX" 2>/dev/null \
                && _has_rule=true || _fail=1
        fi
    fi

    # 为 Nginx 订阅端口添加 ACCEPT 规则（仅当 Nginx 确实启用：订阅开启 / 启用了 Argo / 启用了 ws_cdn）
    # 注：argo_pt 只被 nginx 监听在 127.0.0.1（回源），走 lo 本机回环，无需公网放行
    if is_true "$(get_subscribe_flag)" || need_argo || [ -n "$(ws_cdn_val ws_cdn)" ]; then
        local port_nginx=""
        [ -s "$SINGBOX_FOLDER_PATH/nginx_port" ] && port_nginx=$(cat "$SINGBOX_FOLDER_PATH/nginx_port" | tr -d '\r\n')
        [ -z "$port_nginx" ] && port_nginx="${nginx_pt:-$NGINX_DEFAULT_PORT}"
        if printf '%s' "$port_nginx" | grep -qE '^[0-9]+$' && [ "$port_nginx" -ge 1 ] && [ "$port_nginx" -le 65535 ]; then
            if command -v iptables > /dev/null 2>&1; then
                iptables -A INPUT -p tcp --dport "$port_nginx" -j ACCEPT -m comment --comment "$IPTABLES_COMMENT_SINGBOX" 2>/dev/null \
                    && _has_rule=true || _fail=1
            fi
            if command -v ip6tables > /dev/null 2>&1; then
                ip6tables -A INPUT -p tcp --dport "$port_nginx" -j ACCEPT -m comment --comment "$IPTABLES_COMMENT_SINGBOX" 2>/dev/null \
                    && _has_rule=true || _fail=1
            fi
        fi
    fi

    if $_has_rule; then _save_iptables_rules || _fail=1; fi
    [ "$_fail" = "0" ] || return 1
    return 0
}

# 统一刷新本脚本的防火墙规则：先清掉旧的（按 --comment 标记识别），再重新按当前配置添加。
# 端口修改/协议变更/白名单开关等场景都走这里，避免规则重复堆积或旧规则残留
refresh_firewall_rules() {
    flush_singbox_iptables_rules
    local _sb_rc=0 _wl_rc=0 _save_rc=0
    apply_singbox_iptables_rules || _sb_rc=$?
    apply_socks5_whitelist || _wl_rc=$?
    _save_iptables_rules || _save_rc=$?
    [ "$_sb_rc" -eq 0 ] || return "$_sb_rc"
    [ "$_wl_rc" -eq 0 ] || return "$_wl_rc"
    return "$_save_rc"
}

# 工具函数：校验 IP/CIDR（IPv4 逐段校验 + 掩码范围；IPv6 宽松校验 + 掩码范围）用于 socks5 白名单
is_valid_cidr() {
    local c="${1:-}" ip="" mask=""
    [ -n "$c" ] || return 1
    # 拒绝嵌入 CR/LF（同上，防跨行绕过）
    [ "$c" = "$(printf '%s' "$c" | tr -d '\r\n')" ] || return 1
    # IPv4（支持 CIDR）
    if printf '%s' "$c" | grep -qE '^([0-9]{1,3}\.){3}[0-9]{1,3}(/[0-9]{1,2})?$'; then
        if printf '%s' "$c" | grep -q '/'; then
            ip="${c%%/*}"
            mask="${c##*/}"
            [ "$mask" -ge 0 ] && [ "$mask" -le 32 ] 2>/dev/null || return 1
        else
            ip="$c"
        fi
        local o1 o2 o3 o4
        IFS='.' read -r o1 o2 o3 o4 <<< "$ip"
        [ "${o1:-0}" -ge 0 ] && [ "${o1:-0}" -le 255 ] && [ "${o2:-0}" -ge 0 ] && [ "${o2:-0}" -le 255 ] \
            && [ "${o3:-0}" -ge 0 ] && [ "${o3:-0}" -le 255 ] && [ "${o4:-0}" -ge 0 ] && [ "${o4:-0}" -le 255 ]
        return $?
    fi
    # IPv6（严格校验地址字面量；若带掩码校验 0-128）
    if printf '%s' "$c" | grep -q ':'; then
        if printf '%s' "$c" | grep -q '/'; then
            ip="${c%%/*}"
            mask="${c##*/}"
            case "$mask" in '' | *[!0-9]*) return 1 ;; esac
            [ "${#mask}" -le 3 ] || return 1
            mask=$((10#$mask))
            [ "$mask" -le 128 ] || return 1
        else
            ip="$c"
        fi
        _is_valid_ipv6_strict "$ip"
        return $?
    fi
    return 1
}

# 规范化 Socks5 白名单列表：逗号/空格/制表符/换行统一成英文逗号，去空项
_socks5_norm_ips() {
    printf '%s' "${1:-}" | tr ', \t\r\n' ',' | sed 's/,,*/,/g; s/^,//; s/,$//'
}

# 返回白名单列表里格式非法的项（空格分隔；全合法则为空）
_socks5_invalid_ip_list() {
    local _raw="${1:-}" _ip _bad=""
    for _ip in $(printf '%s' "$_raw" | tr ',' ' '); do
        [ -n "$_ip" ] || continue
        is_valid_cidr "$_ip" || _bad="${_bad:+$_bad }$_ip"
    done
    printf '%s' "$_bad"
}

# 用 iptables 在网络层限制 socks5 端口的访问（仅白名单 IP 可连接）
# 原理：sing-box route rules 的 source_ip_cidr 匹配的是出站流量源IP（服务器自身），
#       无法过滤客户端连接，因此改用 iptables 在 TCP 层直接拦截非白名单 IP 的连接
apply_socks5_whitelist() {
    local sbj="$SINGBOX_FOLDER_PATH/sb.json"

    # 未启用白名单则跳过
    local wl_flag=""
    [ -s "$SINGBOX_FOLDER_PATH/socks5_wl_flag" ] && wl_flag=$(cat "$SINGBOX_FOLDER_PATH/socks5_wl_flag" | tr -d '\r\n')
    is_true "$wl_flag" || return 0

    # 无白名单 IP 列表则跳过
    [ ! -s "$SINGBOX_FOLDER_PATH/socks5_ips" ] && return 0
    local ips_raw
    # 兼容手工换行/空格分隔的列表：统一成逗号分隔，与校验器/菜单保持同一口径
    ips_raw="$(_socks5_norm_ips "$(cat "$SINGBOX_FOLDER_PATH/socks5_ips" 2> /dev/null)")"
    [ -z "$ips_raw" ] && return 0

    # 获取 socks5 端口
    local port_socks5=""
    if [ -s "$sbj" ]; then
        port_socks5=$(jq -r '.inbounds[]? | select(.tag == "socks5-sb") | .listen_port // empty' "$sbj" 2>/dev/null)
    fi
    [ -z "$port_socks5" ] && [ -s "$SINGBOX_FOLDER_PATH/port_socks5" ] && port_socks5=$(cat "$SINGBOX_FOLDER_PATH/port_socks5" | tr -d '\r\n')
    [ -z "$port_socks5" ] && return 0

    # 逐个 IP 添加 ACCEPT 规则（非法格式跳过并警告）
    local _has_rule=false _valid_ip=false _acc_fail=0 ip
    local OLD_IFS="$IFS"
    IFS=','
    for ip in $ips_raw; do
        IFS="$OLD_IFS"
        ip=$(printf '%s' "$ip" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
        [ -z "$ip" ] && continue
        if ! is_valid_cidr "$ip"; then
            red "❗ 白名单 IP 格式非法，已跳过：${ip}"
            continue
        fi
        _valid_ip=true

        if printf '%s' "$ip" | grep -q ':'; then
            # IPv6 → ip6tables
            if command -v ip6tables > /dev/null 2>&1; then
                if ip6tables -A INPUT -p tcp --dport "$port_socks5" -s "$ip" -j ACCEPT -m comment --comment "$IPTABLES_COMMENT_SOCKS5" 2>/dev/null; then
                    _has_rule=true
                else
                    _acc_fail=1
                fi
            else
                red "❗ 缺少 ip6tables，无法放行 IPv6 白名单项：${ip}"
                _acc_fail=1
            fi
        else
            # IPv4 → iptables
            if command -v iptables > /dev/null 2>&1; then
                if iptables -A INPUT -p tcp --dport "$port_socks5" -s "$ip" -j ACCEPT -m comment --comment "$IPTABLES_COMMENT_SOCKS5" 2>/dev/null; then
                    _has_rule=true
                else
                    _acc_fail=1
                fi
            else
                red "❗ 缺少 iptables，无法放行 IPv4 白名单项：${ip}"
                _acc_fail=1
            fi
        fi
    done
    IFS="$OLD_IFS"

    # 任一白名单 ACCEPT 规则写失败时不能再追加默认 DROP：否则被放行的 IP 也可能一起被拦
    if [ "$_acc_fail" = "1" ]; then
        red "❗ 白名单允许规则(ACCEPT)写入失败，未追加默认拦截规则（socks5 仍可能对所有 IP 开放）"
        return 1
    fi

    # 有白名单 ACCEPT 规则才添加默认 DROP（拦截其余所有 IP）；DROP 写失败不能报成功。
    # sing-box socks5 入站监听 "::"，IPv4/IPv6 两个族都必须有拦截规则，缺任一家族的命令都按失败处理，
    # 不能只放行 IPv4 白名单却让 IPv6 客户端绕过。
    if $_has_rule; then
        local _drop_ok=0 _drop_fail=0
        if command -v iptables > /dev/null 2>&1; then
            if iptables -A INPUT -p tcp --dport "$port_socks5" -j DROP -m comment --comment "$IPTABLES_COMMENT_SOCKS5" 2>/dev/null; then
                _drop_ok=1
            else
                _drop_fail=1
            fi
        else
            _drop_fail=1
        fi
        if command -v ip6tables > /dev/null 2>&1; then
            if ip6tables -A INPUT -p tcp --dport "$port_socks5" -j DROP -m comment --comment "$IPTABLES_COMMENT_SOCKS5" 2>/dev/null; then
                _drop_ok=1
            else
                _drop_fail=1
            fi
        else
            _drop_fail=1
        fi
        if [ "$_drop_ok" = "1" ] && [ "$_drop_fail" = "0" ]; then
            if _save_iptables_rules; then
                green "✅ Socks5 IP白名单已生效（仅允许：${ips_raw}）"
            else
                red "❗ 白名单规则已写入运行时，但持久化保存失败（重启后可能丢失）"
                return 1
            fi
        else
            red "❗ 白名单默认拦截规则(DROP)写入失败（iptables/ip6tables 缺失或权限不足），socks5 仍可能对所有 IP 开放"
            return 1
        fi
    elif [ "$_valid_ip" = false ]; then
        red "❗ 白名单配置无效（IP 全部非法），本次未生效，socks5 仍对所有 IP 开放"
        red "   请修改 $SINGBOX_FOLDER_PATH/socks5_ips 后重试"
        return 1
    else
        red "❗ 白名单规则写入失败（iptables/ip6tables 不可用或权限不足），socks5 仍对所有 IP 开放"
        return 1
    fi
}

# 校验域名（用于 Argo 固定隧道 / vless SNI 等，防注入）
is_valid_domain() {
    local d="${1:-}"
    [ -n "$d" ] || return 1
    # 拒绝嵌入 CR/LF（grep 按行匹配，需先整体校验无换行，防止跨行首行匹配绕过）
    [ "$d" = "$(printf '%s' "$d" | tr -d '\r\n')" ] || return 1
    printf '%s' "$d" | grep -qE '^([a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?\.)+([a-zA-Z]{2,}|[xX][nN]--[a-zA-Z0-9-]{0,57}[a-zA-Z0-9])$'
}

# 校验 Argo token —— 黑名单模式：只拒绝真正会破坏落地处的字符，其余一律放行。
# 放行：A-Za-z0-9 全部可见符号（含 base64 的 '+' '/' 与尾部 '=' 填充）：
#        = + / @ : , . ; # ! * ? & | < > ( ) [ ] { } ~ ^ _ - 等
# 拒绝清单及原因：
#   空白 / 控制字符（CR LF TAB 等）→ systemd ExecStart 按空白分词；写 unit 与 init 脚本时行被断开
#   "   '                          → 破坏引号包裹（unit ExecStart / init 的 command_args / --token "$t"）
#   `   $   \                      → shell 与 init 脚本里会被当作命令替换、变量展开、转义
#   %                              → systemd unit 的指符展开（%i/%n…），% 后接未知字母会让 unit 报错
# 真实 token（base64(base64url(JSON)) + 点分隔 + 尾部 '=' 填充）不会出现上述字符。
is_valid_argo_token() {
    local t="${1:-}"
    [ -n "$t" ] || return 1

    # 空白与控制字符（CR/LF/TAB 及其它不可见字符），防跨行或分词绕过
    case "$t" in
        *[[:space:][:cntrl:]]*) return 1 ;;
    esac

    # 会破坏引号包裹、触发替换或 unit 指符展开的元字符
    case "$t" in
        *'"'*) return 1 ;;
        *"'"*) return 1 ;;
        *'`'*) return 1 ;;
        *'$'*) return 1 ;;
        *'\'*) return 1 ;;
        *'%'*) return 1 ;;
    esac

    return 0
}

# 用法：
# prepare_argo_credentials "<ARGO_AUTH>" "<ARGO_DOMAIN>" "<LOCAL_PORT>"
prepare_argo_credentials() {
    local auth="$1"
    local domain="$2"
    local local_port="$3"

    ARGO_MODE="none"

    # 调试：不要打印敏感凭据本体，仅打印长度/关键信息
    debug_log "【调试】prepare_argo_credentials：开始处理凭据（auth长度=${#auth}，domain=${domain:-<空>}，local_port=${local_port:-<空>}）"

    if [ -z "$auth" ]; then
        debug_log "【调试】prepare_argo_credentials：auth 为空，跳过（ARGO_MODE=none）"
        return 0
    fi

    # ---------- 域名校验（固定隧道必填且必须合法，防止拼进 tunnel.yml/service 造成注入） ----------
    if [ -z "$domain" ] || ! is_valid_domain "$domain"; then
        red "❌ Argo 固定隧道域名非法或为空：${domain:-<空>}"
        red "   域名只能包含字母/数字/'-'/'.'，如 cdn.example.com"
        return 1
    fi

    # ---------- JSON 凭据 ----------
    if echo "$auth" | grep -q 'TunnelSecret'; then
        yellow "检测到 Argo JSON 凭据，使用 credentials-file 模式"
        debug_log "【调试】prepare_argo_credentials：识别为 JSON 凭据（将写入 $SINGBOX_FOLDER_PATH/tunnel.json 并生成 tunnel.yml）"

        if [ -z "$local_port" ]; then
            red "❌ prepare_argo_credentials: LOCAL_PORT 为空"
            debug_log "【调试】prepare_argo_credentials：失败：local_port 为空，无法生成 tunnel.yml"
            return 1
        fi

        case "$local_port" in
            '' | *[!0-9]*)
                red "❌ prepare_argo_credentials: LOCAL_PORT 非法：${local_port:-空}"
                return 1
                ;;
        esac
        if [ "${#local_port}" -gt 5 ] || [ "$((10#$local_port))" -lt 1 ] || [ "$((10#$local_port))" -gt 65535 ]; then
            red "❌ prepare_argo_credentials: LOCAL_PORT 超出范围（1-65535）：${local_port}"
            return 1
        fi
        local_port=$((10#$local_port))

        # 先校验 JSON 是否完整合法，避免截断/坏 JSON 覆盖原本可用的 tunnel 凭据
        local tunnel_id=""
        if command -v jq > /dev/null 2>&1; then
            if ! printf '%s' "$auth" | jq -e '
                type == "object"
                and (.TunnelSecret | type == "string")
                and ((.TunnelSecret | length) > 0)
                and (.TunnelID | type == "string")
                and ((.TunnelID | length) > 0)
            ' > /dev/null 2>&1; then
                red "❌ Argo JSON 凭据不是完整合法 JSON，或缺少非空的 TunnelSecret / TunnelID，原凭据未改动"
                return 1
            fi
            tunnel_id="$(printf '%s' "$auth" | jq -r '.TunnelID // empty' 2> /dev/null)"
        else
            case "$auth" in
                '{'*'}'*) : ;;
                *)
                    red "❌ Argo JSON 凭据格式非法（缺少完整 {} 包裹），原凭据未改动"
                    return 1
                    ;;
            esac
            tunnel_id=$(printf '%s' "$auth" | sed -n 's/.*"TunnelID"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')
        fi

        case "$tunnel_id" in
            '' | *[![:alnum:]._-]*)
                red "❌ Argo JSON 中 TunnelID 缺失或含非法字符"
                debug_log "【调试】prepare_argo_credentials：失败：TunnelID 缺失/非法"
                return 1
                ;;
        esac
        debug_log "【调试】prepare_argo_credentials：已解析 TunnelID（前8位=${tunnel_id:0:8}...）"

        mkdir -p "$SINGBOX_FOLDER_PATH" || {
            red "❌ 创建安装目录失败：$SINGBOX_FOLDER_PATH"
            return 1
        }

        # 原子写入 tunnel.json + tunnel.yml：先写临时文件并校验，失败保留旧凭据
        local _tj="$SINGBOX_FOLDER_PATH/tunnel.json" _ty="$SINGBOX_FOLDER_PATH/tunnel.yml"
        local _tjs="${_tj}.tmp.$$" _tys="${_ty}.tmp.$$"
        local _tjb="${_tj}.bak.$$" _tyb="${_ty}.bak.$$" _tj_old=0 _ty_old=0
        #❗ 如果 ARGO_AUTH 里的 JSON 含有 \n、\r、\uXXXX 之类，echo 在某些 shell/实现里可能会解释转义，导致 tunnel.json 内容被破坏。 改法：用 printf 更可靠
        if ! ( umask 077; printf '%s' "$auth" > "$_tjs" ) 2> /dev/null || ! chmod 600 "$_tjs" 2> /dev/null; then
            rm -f "$_tjs" "$_tys" 2> /dev/null
            red "❌ 写入 tunnel.json 临时文件失败，原凭据未改动"
            return 1
        fi
        # 生成 tunnel.yml（对齐 s4.sh）
        if ! ( umask 077; cat > "$_tys" << EOF
tunnel: $tunnel_id
credentials-file: $SINGBOX_FOLDER_PATH/tunnel.json
protocol: http2

ingress:
  - hostname: ${domain}
    service: http://localhost:${local_port}
    originRequest:
      noTLSVerify: true
  - service: http_status:404
EOF
        ); then
            rm -f "$_tjs" "$_tys" 2> /dev/null
            red "❌ 生成 tunnel.yml 失败，原凭据未改动"
            return 1
        fi
        # 覆盖前先备份旧文件：两个文件任一替换失败都能回滚到原来的一对凭据
        if [ -e "$_tj" ]; then
            if ! cp -p "$_tj" "$_tjb" 2> /dev/null; then
                rm -f "$_tjs" "$_tys" "$_tjb" 2> /dev/null
                red "❌ 备份原 tunnel.json 失败，原凭据未改动"
                return 1
            fi
            _tj_old=1
        fi
        if [ -e "$_ty" ]; then
            if ! cp -p "$_ty" "$_tyb" 2> /dev/null; then
                rm -f "$_tjs" "$_tys" "$_tjb" "$_tyb" 2> /dev/null
                red "❌ 备份原 tunnel.yml 失败，原凭据未改动"
                return 1
            fi
            _ty_old=1
        fi
        if ! chmod 600 "$_tys" 2> /dev/null || ! mv -f "$_tjs" "$_tj" 2> /dev/null || ! mv -f "$_tys" "$_ty" 2> /dev/null; then
            rm -f "$_tjs" "$_tys" 2> /dev/null
            local _t_rb_fail=0
            if [ "$_tj_old" = "1" ]; then
                cp -p "$_tjb" "$_tj" 2> /dev/null || _t_rb_fail=1
            else
                rm -f "$_tj" 2> /dev/null || _t_rb_fail=1
            fi
            if [ "$_ty_old" = "1" ]; then
                cp -p "$_tyb" "$_ty" 2> /dev/null || _t_rb_fail=1
            else
                rm -f "$_ty" 2> /dev/null || _t_rb_fail=1
            fi
            if [ "$_t_rb_fail" = "0" ]; then
                rm -f "$_tjb" "$_tyb" 2> /dev/null
                red "❌ 写入 Argo 凭据文件失败（tunnel.json / tunnel.yml），已回滚原凭据"
            else
                red "❌ 写入 Argo 凭据文件失败（tunnel.json / tunnel.yml），且回滚原凭据部分失败；备份保留：${_tjb} / ${_tyb}"
            fi
            return 1
        fi
        rm -f "$_tjb" "$_tyb" 2> /dev/null
        debug_log "【调试】prepare_argo_credentials：tunnel.json 已写入（大小=$(wc -c "$_tj" 2> /dev/null | awk '{print $1}') 字节）"
        debug_log "【调试】prepare_argo_credentials：tunnel.yml 已生成（回源到 localhost:${local_port}，hostname=${domain:-<空>}）"

        ARGO_MODE="json"
        debug_log "【调试】prepare_argo_credentials：ARGO_MODE 已设为 json"

    else
        # token 模式
        if ! is_valid_argo_token "$auth"; then
            red "❌ Argo token 含有不能写进服务配置的字符：空白（含换行）、双引号、单引号、反引号、美元符、反斜杠、百分号"
            red "   其余字符全部放行（含 = + / @ : , ; # ! * ? & | < > ( ) [ ] { } ~ ^ 等）"
            red "   请确认你粘贴的是完整的 cloudflared token（形如 ey...-xxx.xxx，末端带 '=' 也正常）"
            return 1
        fi
        ARGO_MODE="token"
        debug_log "【调试】prepare_argo_credentials：识别为 token 凭据（ARGO_MODE=token）"
    fi

    export ARGO_MODE
    debug_log "【调试】prepare_argo_credentials：结束（ARGO_MODE=${ARGO_MODE}）"
    return 0
}

# 交互模式（无参数/menu）由 showmode 提供头部，不再打印启动横幅
case "${1:-}" in
    ""|menu|MENU) : ;;
    *)
        echo "~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
        echo "Sing-box 一键无交互脚本🎯 (Sing-box内核版)"
        echo "~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
        ;;
esac

# ================== IP→地区 本地缓存（含后台预取） ==================
# 探测入口：安装/覆盖安装/查看节点等需要展示 IP 地区的路径才会触发 geo_prefetch（幂等）。
# 按 IP 类型分文件缓存，每行 "IP=地区"：
#   .geo4  -> 仅 IPv4；.geo6 -> 仅 IPv6；.geo_out -> 仅 out_ip。
# 读取点 geo_get_ip 先按 IP 查对应本地文件：命中直接返回（不发网络）；未命中先等后台预取写入，仍无则现场查并写回。
GEO_V4_FILE="$SINGBOX_FOLDER_PATH/.geo4"
GEO_V6_FILE="$SINGBOX_FOLDER_PATH/.geo6"
GEO_OUT_FILE="$SINGBOX_FOLDER_PATH/.geo_out"
# 进程内标记：每次脚本运行只启动一轮后台预取（旧版用落盘文件 .geo_started，
# 文件永久存在导致后续每次运行都不再预取，却仍让 geo_get_ip 空等 2 秒）
GEO_PREFETCH_STARTED=0

# 按 IP 类型返回对应缓存文件
geo_file_of() {
    if echo "$1" | grep -q ':'; then echo "$GEO_V6_FILE"; else echo "$GEO_V4_FILE"; fi
}
# 写入 .geo4/.geo6（按 IP 类型），同一 IP 只保留一行（临时文件 + mv 原子替换）
geo_set() {
    local _ip="$1" _region="$2" _f _tmp
    [ -z "$_ip" ] || [ -z "$_region" ] && return 1
    _ip="$(strip_ip_brackets_all "$_ip")"
    [ -n "$_ip" ] || return 1
    # IP 来自网络探测，先严格校验，防止 HTML 错误页/正则元字符污染缓存与 grep
    is_valid_ip_strict "$_ip" || return 1
    _f="$(geo_file_of "$_ip")"
    if ! _tmp="$(mktemp "${_f}.XXXXXX" 2> /dev/null)"; then
        return 1
    fi
    if [ -s "$_f" ]; then
        # 按完整 key 精确匹配（不能用 grep -Fv "ip="：1.2.3.4 会误删 11.2.3.4 的行）
        awk -F= -v ip="$_ip" '$1 != ip' "$_f" > "$_tmp" 2> /dev/null || { rm -f "$_tmp" 2> /dev/null; return 1; }
    else
        : > "$_tmp" 2> /dev/null || { rm -f "$_tmp" 2> /dev/null; return 1; }
    fi
    if ! printf '%s=%s\n' "$_ip" "$_region" >> "$_tmp" 2> /dev/null || ! mv -f "$_tmp" "$_f" 2> /dev/null; then
        rm -f "$_tmp" 2> /dev/null
        return 1
    fi
}
# 写入 .geo_out（out_ip / direct_host 域名），同一 key 只保留一行
geo_set_out() {
    local _ip="$1" _region="$2" _tmp
    [ -z "$_ip" ] || [ -z "$_region" ] && return 1
    _ip="$(strip_ip_brackets_all "$_ip")"
    [ -n "$_ip" ] || return 1
    # 允许 IP 或域名（query_ip_region 也会用 direct_host 域名调用）
    is_valid_ip_strict "$_ip" || is_valid_domain "$_ip" || return 1
    if ! _tmp="$(mktemp "${GEO_OUT_FILE}.XXXXXX" 2> /dev/null)"; then
        return 1
    fi
    if [ -s "$GEO_OUT_FILE" ]; then
        awk -F= -v ip="$_ip" '$1 != ip' "$GEO_OUT_FILE" > "$_tmp" 2> /dev/null || { rm -f "$_tmp" 2> /dev/null; return 1; }
    else
        : > "$_tmp" 2> /dev/null || { rm -f "$_tmp" 2> /dev/null; return 1; }
    fi
    if ! printf '%s=%s\n' "$_ip" "$_region" >> "$_tmp" 2> /dev/null || ! mv -f "$_tmp" "$GEO_OUT_FILE" 2> /dev/null; then
        rm -f "$_tmp" 2> /dev/null
        return 1
    fi
}

geo_prefetch() {
    [ "${GEO_PREFETCH_STARTED:-0}" = "1" ] && return 0
    GEO_PREFETCH_STARTED=1
    {
        local _ip _r
        _ip="$(curl -s4 -m3 --connect-timeout 3 -k "$v46url" 2>/dev/null | tr -d '\r\n')"
        [ -z "$_ip" ] && _ip="$(wget -4 -qO- --tries=1 --timeout=3 "$v46url" 2>/dev/null | tr -d '\r\n')"
        _r="$(awk -F= -v ip="$_ip" '$1==ip{print $2}' "$GEO_V4_FILE" 2>/dev/null | tail -n1)"
        [ -z "$_r" ] && {
            _r="$(curl -s4 -m8 --connect-timeout 3 -k https://ip.fm 2>/dev/null \
                | sed -nE 's/.*Location: ([^,]+(, [^,]+)*),.*/\1/p' | head -n1)"
            [ -z "$_r" ] && _r="$(wget -4 -qO- --tries=1 --timeout=8 https://ip.fm 2>/dev/null \
                | sed -nE 's/.*Location: ([^,]+(, [^,]+)*),.*/\1/p' | head -n1)"
            geo_set "$_ip" "$_r"
        }
    } &
    {
        local _ip _r
        _ip="$(curl -s6 -m3 --connect-timeout 3 -k "$v46url" 2>/dev/null | tr -d '\r\n')"
        [ -z "$_ip" ] && _ip="$(wget -6 -qO- --tries=1 --timeout=3 "$v46url" 2>/dev/null | tr -d '\r\n')"
        _r="$(awk -F= -v ip="$_ip" '$1==ip{print $2}' "$GEO_V6_FILE" 2>/dev/null | tail -n1)"
        [ -z "$_r" ] && {
            _r="$(curl -s6 -m8 --connect-timeout 3 -k https://ip.fm 2>/dev/null \
                | sed -nE 's/.*Location: ([^,]+(, [^,]+)*),.*/\1/p' | head -n1)"
            [ -z "$_r" ] && _r="$(wget -6 -qO- --tries=1 --timeout=8 https://ip.fm 2>/dev/null \
                | sed -nE 's/.*Location: ([^,]+(, [^,]+)*),.*/\1/p' | head -n1)"
            geo_set "$_ip" "$_r"
        }
    } &
}
# 读取 IP 的地区：$1=IP。先查对应类型缓存命中即返回；未命中先等预取写入，仍无则现场查并写回缓存。
geo_get_ip() {
    local _ip _region="" _t=0 _f _json _rn _ci
    _ip="$(strip_ip_brackets_all "${1:-}")"
    [ -z "$_ip" ] && return 1
    _f="$(geo_file_of "$_ip")"
    _region="$(awk -F= -v ip="$_ip" '$1==ip{print $2}' "$_f" 2>/dev/null | tail -n1)"
    if [ -z "$_region" ] && [ "${GEO_PREFETCH_STARTED:-0}" = "1" ]; then
        while [ "$_t" -lt 20 ]; do
            _region="$(awk -F= -v ip="$_ip" '$1==ip{print $2}' "$_f" 2>/dev/null | tail -n1)"
            [ -n "$_region" ] && break
            sleep 0.1; _t=$((_t+1))
        done
    fi
    if [ -z "$_region" ]; then
        # 按指定 IP 查询（ip.fm 只返回请求方自己的 IP，不能用于 out_ip 等非本机出口地址）
        _json="$(curl -s -m2 --connect-timeout 2 "https://ip-api.com/json/${_ip}?fields=status,country,regionName,city" 2>/dev/null)"
        case "$_json" in
            *'"status":"success"'*) ;;
            *) _json="$(curl -s -m2 --connect-timeout 2 "http://ip-api.com/json/${_ip}?fields=status,country,regionName,city" 2>/dev/null)" ;;
        esac
        case "$_json" in
            *'"status":"success"'*)
                _region="$(printf '%s' "$_json" | sed -nE 's/.*"country":"([^"]*)".*/\1/p')"
                _rn="$(printf '%s' "$_json" | sed -nE 's/.*"regionName":"([^"]*)".*/\1/p')"
                _ci="$(printf '%s' "$_json" | sed -nE 's/.*"city":"([^"]*)".*/\1/p')"
                [ -n "$_rn" ] && [ "$_rn" != "$_region" ] && _region="$_region $_rn"
                [ -n "$_ci" ] && [ "$_ci" != "$_rn" ] && _region="$_region $_ci"
                ;;
        esac
        [ -n "$_region" ] && geo_set "$_ip" "$_region"
    fi
    echo "$_region"
}

hostname=$(uname -a | awk '{print $2}')
op=$(cat /etc/redhat-release 2> /dev/null || cat /etc/os-release 2> /dev/null | grep -i pretty_name | cut -d \" -f2)
case $(uname -m) in aarch64) cpu=arm64 ;; x86_64) cpu=amd64 ;; *) echo "目前脚本不支持$(uname -m)架构" && exit 1 ;; esac
mkdir -p "$SINGBOX_FOLDER_PATH"
# Check and set IP version
v4v6() {
    # Check IPv4 connectivity
    debug_log "【调试】 Checking IPv4 and IPv6 connectivity, ready to get IP..."
    debug_log "【调试】 Checking IPv4 connectivity..."
    v4=$(curl -s4 -m2 --connect-timeout 2 -k "$v46url" 2> /dev/null || wget -4 -qO- --tries=2 --timeout=2 "$v46url" 2> /dev/null)
    if [ -n "$v4" ]; then
        v4_ok=true
    else
        v4_ok=false
    fi

    debug_log "【调试】 IPv4 connectivity check completed. ipv4=$v4"

    # Check IPv6 connectivity
    debug_log "【调试】 Checking IPv6 connectivity..."
    v6=$(curl -s6 -m2 --connect-timeout 2 -k "$v46url" 2> /dev/null || wget -6 -qO- --tries=2 --timeout=2 "$v46url" 2> /dev/null)
    if [ -n "$v6" ]; then
        v6_ok=true
    else
        v6_ok=false
    fi
    debug_log "【调试】 IPv6 connectivity check completed. ipv6=$v6"
    debug_log "【调试】 IP connectivity check completed. ipv4=$v4, ipv6=$v6"

}

# 安装参数区打印上报（sub-merge）配置摘要
#   —— 装完才发现「没开上报 / 域名没填 / token 没配」是最常见的返工原因，
#      所以在这里和端口、口令一起展示一次；凭证只显示首尾，避免整段泄露到日志。
submerge_install_summary() {
    submerge_load
    local _mask _mach_disp _ex_disp
    # 完全没配过（无地址、无凭证、未开自动上报）→ 只说一句，不占版面
    if [ -z "$SUBMERGE_BASE" ] && [ -z "$SUBMERGE_TOKEN" ] && ! submerge_auto_enabled; then
        yellow "  节点上报: 未配置（如需汇总到自己的 sub-merge，见 sb report）"
        return 0
    fi
    # 与「安装参数」其它行保持一致：两空格缩进 + 半角冒号 + 值；异常项才用黄色
    if submerge_auto_enabled; then
        green "  节点上报: 已开启"
    else
        yellow "  节点上报: 未开启（本次装完不会自动上报）"
    fi
    if [ -n "$SUBMERGE_BASE" ]; then
        green "  上报域名: ${SUBMERGE_BASE}"
    else
        yellow "  上报域名: 未配置（装完不会上报）"
    fi
    if [ -n "$SUBMERGE_TOKEN" ]; then
        if [ ${#SUBMERGE_TOKEN} -gt 12 ]; then
            _mask="已配置 $(printf '%s' "$SUBMERGE_TOKEN" | cut -c1-6)****$(printf '%s' "$SUBMERGE_TOKEN" | rev | cut -c1-4 | rev)"
        else
            _mask="已配置 ****"
        fi
        green "  上报凭证: ${_mask}"
    else
        yellow "  上报凭证: 未配置"
    fi
    # 安装参数阶段 name 文件还没落盘，优先用本次传入的节点名前缀，显示与最终一致
    _mach_disp="${SUBMERGE_MACHINE:-}"
    if [ -z "${REPORT_MACHINE:-}" ] && [ -z "$(_sb_submerge_conf_get SUBMERGE_MACHINE | tr -d '[:space:]')" ] && [ -n "${name:-}" ]; then
        _mach_disp="$name"
    fi
    green "  上报机器名: ${_mach_disp:-未设置}"
    # 排除项：留空表示什么都上报（v3.2.42 起脚本不再默认塞 socks5）
    _ex_disp="$(submerge_exclude_list)"
    if [ -n "$_ex_disp" ]; then
        green "  排除协议: ${_ex_disp}（这几类不上报，其余照常）"
    else
        green "  排除协议: 无（全部上报）"
    fi
}

# Set up name for nodes and IP version preference
set_sbyx() {
    if [ -n "$name" ]; then
        # 清洗 name：去掉 CR/LF，防止换行/控制符污染节点名与订阅
        name="$(printf '%s' "$name" | tr -d '\r\n')"
        sxname=$name-
        echo "$sxname" > "$SINGBOX_FOLDER_PATH/name"
        echo
        yellow "所有节点名称前缀：$name"
    fi
    debug_print echo "IP版本获取中……请稍候"
    v4v6 # This now sets both v4_ok and v6_ok

    # Determine which connection to prefer based on the availability of IPv4 and IPv6
    local _ip_pref="${ipzz:-${ippz:-}}"
    if [ "$_ip_pref" = "4" ]; then
        if [ "$v4_ok" = true ]; then
            sbyx='ipv4_only'
        else
            sbyx='prefer_ipv4'
        fi
    elif [ "$_ip_pref" = "6" ]; then
        if [ "$v6_ok" = true ]; then
            sbyx='ipv6_only'
        else
            sbyx='prefer_ipv6'
        fi
    elif [ "$v4_ok" = true ] && [ "$v6_ok" = true ]; then
        sbyx='prefer_ipv6'
    elif [ "$v4_ok" = true ] && [ "$v6_ok" != true ]; then
        sbyx='ipv4_only'
    elif [ "$v4_ok" != true ] && [ "$v6_ok" = true ]; then
        sbyx='ipv6_only'
    else
        sbyx='prefer_ipv6' # Default to prefer IPv6 if neither is available
    fi
}

# 计算文件 SHA256（sha256sum 优先，openssl dgst 兜底；均无则返回空）
file_sha256() {
    if command -v sha256sum > /dev/null 2>&1; then
        sha256sum "$1" 2>/dev/null | awk '{print $1}'
    elif command -v openssl > /dev/null 2>&1; then
        openssl dgst -sha256 -r "$1" 2>/dev/null | awk '{print $1}'
    fi
}

# 下载前磁盘预检：sing-box 解压后约 60MB、cloudflared 约 45MB，再叠加日志和包缓存，
# 768MB 的机器很容易见底；写满后 sing-box 落盘失败直接崩，表现出来又是一片连接重置。
# 参数：需要的空闲 MB（默认 120）；可选第二个参数指定要检查的目录（默认安装目录/根）
check_disk_space() {
    local need_mb="${1:-120}" probe_dir="${2:-}" avail_mb="" _probe=""
    if [ -n "$probe_dir" ] && [ -d "$probe_dir" ]; then
        _probe="$probe_dir"
    elif [ -d "$SINGBOX_FOLDER_PATH" ]; then
        _probe="$SINGBOX_FOLDER_PATH"
    else
        _probe="/"
    fi
    avail_mb=$(df -Pm "$_probe" 2>/dev/null | awk 'NR==2 {print $4}')
    [ -n "$avail_mb" ] || return 0
    if [ "$avail_mb" -lt "$need_mb" ]; then
        red "❌ 磁盘剩余 ${avail_mb}MB，低于本次安装所需 ${need_mb}MB（${_probe}）"
        yellow "  先清理再重试，例如：du -sh $SINGBOX_FOLDER_PATH/* /tmp/* 2>/dev/null | sort -h | tail"
        return 1
    fi
    debug_log "【调试】磁盘预检通过：剩余 ${avail_mb}MB（阈值 ${need_mb}MB）"
    return 0
}

# ================== GitHub 发布资产下载（直链 → API 回落） ==================
# 背景：releases/download/<tag>/<file> 会 302 跳到 objects.githubusercontent.com，
# 这条 CDN 链路偶发 504 Gateway Time-out 或返回 HTML 错误页（GitHub 侧问题，与本机网络无关）；
# 而 REST API 的 /releases/assets/<id> 接口同一时刻往往仍然可用，因此按序回落。

# 判断下载结果是否可用：非空，且不是 HTML/网关错误页
dl_result_ok() {
    [ -s "$1" ] || return 1
    if head -c 256 "$1" 2> /dev/null | grep -qiE '<!DOCTYPE|<html|404: Not Found|504 Gateway|502 Bad Gateway' 2> /dev/null; then
        return 1
    fi
    # GitHub API 未带 Accept: application/octet-stream 时会返回 JSON 元数据（以 { 开头）；
    # 这不能当二进制/归档下载成功
    if head -c 1 "$1" 2> /dev/null | grep -q '{'; then
        return 1
    fi
    return 0
}

# 查某个发布里指定资产的 id（tag 传 latest 表示最新发布）
gh_asset_id() {
    local _repo="$1" _tag="$2" _name="$3" _json=""
    if [ "$_tag" = "latest" ]; then
        _json="$(curl -fsSL -m 30 -H 'Accept: application/vnd.github+json' \
            "https://api.github.com/repos/${_repo}/releases/latest" 2> /dev/null)"
    else
        _json="$(curl -fsSL -m 30 -H 'Accept: application/vnd.github+json' \
            "https://api.github.com/repos/${_repo}/releases/tags/${_tag}" 2> /dev/null)"
    fi
    [ -n "$_json" ] || return 0
    printf '%s\n' "$_json" | awk -v want="$_name" '
        /"url": *"https:\/\/api\.github\.com\/repos\/[^"]*\/releases\/assets\/[0-9]+"/ {
            if (match($0, /assets\/[0-9]+/)) id = substr($0, RSTART + 7, RLENGTH - 7)
        }
        index($0, "\"name\": \"" want "\"") { if (id != "") { print id; exit } }
    '
}

# ============ GitHub 下载加固（超时 / 出口族 / 镜像） ============
# 说明：原实现用 --connect-timeout 5 直连 github.com，在跨境线路或 IPv4 出口异常的机器上
# 会在 5 秒内直接打满变 "curl: (28) Connection timed out after 5002 milliseconds"，
# 三次重试全部落在同一个 5 秒窗口里，看起来像"重试无效"，实质是 TCP 根本连不上。
# 这里做三件事：放宽握手超时、逐个地址尝试「默认出口 → 强制 IPv6 → wget」、
# 直链不通时自动套 GitHub 加速镜像（可用 SB_GH_MIRROR 覆盖或设 none 关闭）。
SB_DL_CONNECT_TIMEOUT="${SB_DL_CONNECT_TIMEOUT:-20}"
SB_DL_MIRROR_CONNECT_TIMEOUT="${SB_DL_MIRROR_CONNECT_TIMEOUT:-8}"
SB_DL_MAX_TIME="${SB_DL_MAX_TIME:-300}"
SB_GH_MIRROR="${SB_GH_MIRROR:-https://gh-proxy.com,https://ghproxy.net,https://ghfast.top,https://gh.llkk.cc,https://github.moeyy.xyz}"

# 生成候选地址：直链在前，镜像前缀在后（镜像写法 <mirror>/https://github.com/...）
dl_url_candidates() {
    local _direct="$1" _m
    printf '%s\n' "$_direct"
    case "${SB_GH_MIRROR:-}" in
        "" | none | off | 0 | no) return 0 ;;
    esac
    for _m in $(printf '%s' "$SB_GH_MIRROR" | tr ',' ' '); do
        [ -n "$_m" ] || continue
        printf '%s/%s\n' "$_m" "$_direct"
    done
}

# 单地址下载：默认出口 → 强制 IPv6（IPv4 无出口但 v6 正常）→ wget 兜底
# 用法：dl_fetch_url <url> <dest> [connect_timeout]
dl_fetch_url() {
    local _url="$1" _dest="$2" _ct="${3:-$SB_DL_CONNECT_TIMEOUT}"
    # GitHub release asset API 默认返回 JSON 元数据；必须带 octet-stream 才返回二进制跳转
    local _accept=""
    case "$_url" in
        https://api.github.com/repos/*/releases/assets/*) _accept="Accept: application/octet-stream" ;;
    esac
    local -a _hdr=()
    [ -n "$_accept" ] && _hdr=(-H "$_accept")
    rm -f "$_dest" 2> /dev/null
    if curl -fLo "$_dest" -# "${_hdr[@]}" --connect-timeout "$_ct" --max-time "$SB_DL_MAX_TIME" \
        --retry 2 --retry-delay 2 "$_url" 2> /dev/null && dl_result_ok "$_dest"; then
        return 0
    fi
    rm -f "$_dest" 2> /dev/null
    if curl -fLo "$_dest" -# "${_hdr[@]}" -6 --connect-timeout "$_ct" --max-time "$SB_DL_MAX_TIME" \
        --retry 1 --retry-delay 2 "$_url" 2> /dev/null && dl_result_ok "$_dest"; then
        return 0
    fi
    rm -f "$_dest" 2> /dev/null
    if command -v wget > /dev/null 2>&1; then
        local -a _wg_extra=()
        # --dns-timeout/--read-timeout 是 GNU wget 专有参数，BusyBox wget 会直接报错退出
        if wget --version 2> /dev/null | grep -q 'GNU Wget'; then
            _wg_extra=(--dns-timeout=10 --read-timeout=60)
        fi
        if [ -n "$_accept" ]; then
            wget -qO "$_dest" --header="$_accept" --tries=2 --timeout="$SB_DL_MAX_TIME" ${_wg_extra[@]+"${_wg_extra[@]}"} "$_url" 2> /dev/null \
                && dl_result_ok "$_dest" && return 0
        else
            wget -qO "$_dest" --tries=2 --timeout="$SB_DL_MAX_TIME" ${_wg_extra[@]+"${_wg_extra[@]}"} "$_url" 2> /dev/null \
                && dl_result_ok "$_dest" && return 0
        fi
    fi
    rm -f "$_dest" 2> /dev/null
    return 1
}

# 网络自检提示：下载全挂时告诉用户到底哪一层断了（不做任何修改，只打印）
dl_net_hint() {
    local _v4def _wg
    _v4def="$(ip -4 route show default 2> /dev/null | head -1)"
    if [ -z "$_v4def" ]; then
        red "  ⚠️ 本机没有 IPv4 默认路由（IPv4 出口不可用）"
        yellow "     检查：ip -4 route show default  /  ip -4 addr  /  wg show"
    fi
    _wg="$(wg show 2> /dev/null | grep -A4 '^interface:' | grep 'transfer:' | head -3)"
    if printf '%s' "$_wg" | grep -qE '0 B received'; then
        red "  ⚠️ WireGuard/WARP 隧道只发不收（0 B received）：隧道没有建立，IPv4 实际不通"
        yellow "     处理：重启隧道（wg-quick down warp && wg-quick up warp）或重新注册 WARP 账号"
    fi
    if [ -z "$(curl -s -o /dev/null -4 --connect-timeout 5 -w '%{http_code}' https://api.github.com 2> /dev/null | grep -v '^000$')" ]; then
        yellow "     提示：本机连 api.github.com 也失败，可改用镜像下载："
        yellow "       SB_GH_MIRROR='https://ghfast.top' bash sb.sh install"
        yellow "     或手动把归档放到 /tmp 后再重跑安装（脚本会跳过已存在的文件）"
    fi
}

# 下载 GitHub 发布资产：直链 → 镜像 → API asset 接口；任一成功返回 0
dl_github_release() {
    local _repo="$1" _tag="$2" _asset="$3" _dest="$4" _aid="" _url _direct _ct
    # ⚠️ _tag=latest 时地址必须是 /releases/latest/download/<asset>，
    #    写成 /releases/download/latest/<asset> 会直接 404（GitHub 不把 latest 当 tag 别名），
    #    这正是 cloudflared 内核「版本不匹配 → 下载 404 → 一直失败」的根因。
    if [ "$_tag" = "latest" ]; then
        _direct="https://github.com/${_repo}/releases/latest/download/${_asset}"
    else
        _direct="https://github.com/${_repo}/releases/download/${_tag}/${_asset}"
    fi

    for _url in $(dl_url_candidates "$_direct"); do
        [ -n "$_url" ] || continue
        if [ "$_url" = "$_direct" ]; then
            _ct="$SB_DL_CONNECT_TIMEOUT"
        else
            _ct="$SB_DL_MIRROR_CONNECT_TIMEOUT"
        fi
        if dl_fetch_url "$_url" "$_dest" "$_ct"; then
            debug_log "【调试】发布资产下载成功：$_url"
            case "$_url" in
                "$_direct") : ;;
                *) yellow "  ✅ 已通过镜像下载：$(printf '%s' "$_url" | sed 's#\(https://[^/]*\)/.*#\1#')" ;;
            esac
            return 0
        fi
        debug_log "【调试】发布资产下载失败：$_url"
    done

    _aid="$(gh_asset_id "$_repo" "$_tag" "$_asset")"
    if [ -n "$_aid" ]; then
        debug_log "【调试】直链/镜像均失败，回落 API asset：repo=$_repo tag=$_tag id=$_aid"
        yellow "  直链与镜像均不可用，改用 GitHub API 接口重试…"
        if dl_fetch_url "https://api.github.com/repos/${_repo}/releases/assets/${_aid}" "$_dest"; then
            debug_log "【调试】API asset 下载成功：id=$_aid"
            return 0
        fi
    fi
    rm -f "$_dest" 2> /dev/null
    return 1
}

# ================== GitHub 发布资产下载 结束 ==================

# download Sing-box
# 检测已安装版本，需要更新时下载并安装 sing-box 二进制
update_singbox() {
    local sb_ver="1.13.14"

    # 版本检测：已安装且版本匹配则跳过下载（比较完整版本 token，不能把 1.13.14-rc.1 误判为 1.13.14）
    if [ -x "$SINGBOX_FOLDER_PATH/sing-box" ]; then
        local current_ver
        current_ver=$("$SINGBOX_FOLDER_PATH/sing-box" version 2> /dev/null | head -1 | awk '{print $NF}')
        if [ "$current_ver" = "$sb_ver" ]; then
            green "✅ Sing-box 已安装最新版 (v${sb_ver})，跳过下载"
            printf '%s' "$current_ver" > "$SB_VER_FILE" 2> /dev/null || true
            return 0
        fi
        yellow "Sing-box 版本不匹配 (当前: ${current_ver:-unknown}，期望: ${sb_ver})，开始下载新版..."
    fi

    # # 自定义库（旧源），如需切回取消注释下面这行，注释掉官方下载部分
    # local url="https://github.com/jyucoeng/singbox-tools/releases/download/singbox/sing-box-$cpu"

    # Alpine (musl) 需使用 musl 编译的二进制
    local sb_lib_suffix=""
    if [ -f /etc/alpine-release ]; then
        sb_lib_suffix="-musl"
    fi

    local archive="sing-box-${sb_ver}-linux-${cpu}${sb_lib_suffix}.tar.gz"
    # 本仓库自持源（由 sync-singbox.yml 从上游镜像），如需切回官方源，取消下行注释并注释上行
    local url="https://github.com/jyucoeng/singbox-tools/releases/download/v${sb_ver}/${archive}"
    # local url="https://github.com/SagerNet/sing-box/releases/download/v${sb_ver}/${archive}"
    local _manual_archive="/tmp/${archive}"

    # 下载到 /tmp、解压也在 /tmp，最终替换进安装目录：两处都要有空间
    check_disk_space 120 /tmp || exit 1
    check_disk_space 120 "$SINGBOX_FOLDER_PATH" || exit 1

    # 下载与解压全部放进 mktemp -d 创建的 root 专属目录（700），避免 /tmp 固定路径被本地用户预置/符号链接劫持
    local _work_root=""
    _work_root="$(mktemp -d /tmp/sb-singbox.XXXXXX 2> /dev/null)" || _work_root=""
    if [ -z "$_work_root" ] || [ ! -d "$_work_root" ]; then
        red "❌ 无法创建下载/解压临时目录"
        exit 1
    fi
    local tmp_archive="$_work_root/${archive}"

    # 若 /tmp 下已有手工放好的归档（root 所有、普通文件、非符号链接），复制到私有临时目录使用；
    # 其它情况一律忽略并重新下载，防止本地用户预置恶意归档被 root 执行。
    if [ -e "$_manual_archive" ] || [ -L "$_manual_archive" ]; then
        local _arc_owner=""
        _arc_owner="$(stat -c %u "$_manual_archive" 2> /dev/null || stat -f %u "$_manual_archive" 2> /dev/null || echo "")"
        if [ ! -L "$_manual_archive" ] && [ -f "$_manual_archive" ] && [ "$_arc_owner" = "0" ] && [ -s "$_manual_archive" ]; then
            if ! cp -p "$_manual_archive" "$tmp_archive" 2> /dev/null || ! chmod 600 "$tmp_archive" 2> /dev/null; then
                red "❌ 复制手工归档到临时目录失败：${_manual_archive}"
                rm -rf "$_work_root" 2> /dev/null || true
                exit 1
            fi
            # 手工归档先做完整校验（结构 + 版本）：坏文件直接忽略并改为自动下载，
            # 否则每次安装都会拿同一个坏归档失败，永远走不到网络下载
            local _mok=1 _mwork="" _mbin="" _mver=""
            if head -c 256 "$tmp_archive" | grep -qiE '<!DOCTYPE|<html|404: Not Found' 2> /dev/null; then
                _mok=0
            else
                _mwork="$(mktemp -d /tmp/sb-manual.XXXXXX 2> /dev/null)" || _mwork=""
                if [ -n "$_mwork" ] && tar -xzf "$tmp_archive" -C "$_mwork" 2> /dev/null; then
                    _mbin="$_mwork/sing-box-${sb_ver}-linux-${cpu}${sb_lib_suffix}/sing-box"
                    # 与后面正式解压使用同一路径规则（硬编码归档顶层目录），
                    # 不能在这里用 find 放宽：否则扁平/异名布局的归档通过校验后又在正式解压阶段失败
                    if [ -s "$_mbin" ]; then
                        chmod +x "$_mbin" 2> /dev/null || true
                        _mver="$("$_mbin" version 2> /dev/null | head -1 | awk '/version/{print $NF}')"
                        [ "$_mver" = "$sb_ver" ] || _mok=0
                    else
                        _mok=0
                    fi
                else
                    _mok=0
                fi
                [ -n "$_mwork" ] && rm -rf "$_mwork" 2> /dev/null || true
            fi
            if [ "$_mok" = "1" ] && [ -n "${SINGBOX_ARCHIVE_SHA256:-}" ]; then
                local _msha=""
                _msha="$(file_sha256 "$tmp_archive")"
                [ -n "$_msha" ] && [ "$_msha" = "$SINGBOX_ARCHIVE_SHA256" ] || _mok=0
            fi
            if [ "$_mok" = "1" ]; then
                yellow "  ℹ️ 使用 /tmp 下手工准备的归档：${_manual_archive}（后续仍会做完整性与版本校验）"
            else
                yellow "  ⚠️ /tmp 下的手工归档校验失败（损坏/版本不符），已忽略并改为自动下载：${_manual_archive}"
                rm -f "$tmp_archive" 2> /dev/null || true
            fi
        else
            yellow "  ⚠️ 忽略 /tmp 下非 root 所有/非常规文件的归档：${_manual_archive}，重新下载"
        fi
    fi

    # 三级回落：本仓库直链 → 本仓库 API asset → 上游 SagerNet 同名资产
    # （GitHub 的 releases CDN 偶发 504，API 接口通常仍可用；上游是同一份 musl 构建）
    if [ ! -s "$tmp_archive" ]; then
        if ! dl_github_release "jyucoeng/singbox-tools" "v${sb_ver}" "$archive" "$tmp_archive"; then
            yellow "  本仓库直链与 API 均不可用，回落到上游 SagerNet/sing-box…"
            if ! dl_github_release "SagerNet/sing-box" "v${sb_ver}" "$archive" "$tmp_archive"; then
                debug_log "【调试】update_singbox：三级回落全部失败"
                red "❌ 下载失败：${url}"
                yellow "  已尝试：直链 → GitHub 加速镜像 → API asset → 上游 SagerNet/sing-box"
                dl_net_hint
                yellow "  也可手动下载后放到 ${_manual_archive} 再重跑安装"
                rm -rf "$_work_root" 2> /dev/null || true
                exit 1
            fi
        fi
    fi

    if [ ! -s "$tmp_archive" ]; then
        debug_log "【调试】update_singbox：下载失败：文件为空"
        red "❌ 下载失败：${url}"
        rm -rf "$_work_root" 2> /dev/null || true
        exit 1
    fi

    # 可选校验和（供应链加固）：设置 SINGBOX_ARCHIVE_SHA256=<SHA256> 时强制校验归档文件；
    # 未设置则走原有内容嗅探 + tar 结构 + 版本号三重校验（上游未发布统一 checksum 清单）
    if [ -n "${SINGBOX_ARCHIVE_SHA256:-}" ]; then
        local _computed
        _computed="$(file_sha256 "$tmp_archive")"
        if [ -z "$_computed" ] || [ "$_computed" != "$SINGBOX_ARCHIVE_SHA256" ]; then
            red "❌ sing-box 归档 SHA256 校验失败（期望 ${SINGBOX_ARCHIVE_SHA256}，实际 ${_computed:-无法计算}）"
            rm -rf "$_work_root" 2> /dev/null
            exit 1
        fi
        green "✅ sing-box 归档 SHA256 校验通过"
    fi

    # 完整性校验（运行时）：下载内容不是 HTML 错误页，且是合法 tar.gz 并包含 sing-box 二进制
    if head -c 256 "$tmp_archive" | grep -qiE '<!DOCTYPE|<html|404: Not Found' 2> /dev/null; then
        red "❌ 下载内容异常（疑似 HTML 错误页）：${url}"
        rm -rf "$_work_root" 2> /dev/null
        exit 1
    fi
    if ! tar -tzf "$tmp_archive" 2> /dev/null | grep -q '/sing-box$'; then
        red "❌ 下载的压缩包内未找到 sing-box 二进制（可能损坏或被劫持）：${url}"
        rm -rf "$_work_root" 2> /dev/null
        exit 1
    fi

    debug_log "【调试】update_singbox：下载完成，解压中…"

    local _unpack_dir="$_work_root/sing-box-${sb_ver}-linux-${cpu}${sb_lib_suffix}"
    local _new_bin="$_unpack_dir/sing-box"
    if ! tar -xzf "$tmp_archive" -C "$_work_root" 2> /dev/null; then
        red "❌ 解压失败"
        rm -rf "$_work_root" 2> /dev/null || true
        exit 1
    fi
    rm -f "$tmp_archive" 2> /dev/null
    if [ ! -s "$_new_bin" ]; then
        red "❌ 解压后未找到 sing-box 二进制：${_new_bin}"
        rm -rf "$_work_root" 2> /dev/null || true
        exit 1
    fi
    chmod +x "$_new_bin" 2> /dev/null || true
    # 完整性校验先于覆盖：二进制能运行且版本号必须等于期望版本，失败保留现有可用版本
    sbcore=$("$_new_bin" version 2> /dev/null | head -1 | awk '/version/{print $NF}')
    if [ -z "$sbcore" ] || [ "$sbcore" != "$sb_ver" ]; then
        red "❌ sing-box 校验失败：期望 v${sb_ver}，实际 ${sbcore:-无法运行}（二进制可能损坏或被劫持，已保留旧版本）"
        rm -rf "$_work_root" 2> /dev/null || true
        exit 1
    fi
    # 先复制到安装目录内同文件系统的临时文件，再原子 mv：跨分区直接 mv 失败时不会截断旧二进制
    local _stage_bin="$SINGBOX_FOLDER_PATH/.sing-box.new.$$"
    rm -f "$_stage_bin" 2> /dev/null || true
    if ! cp -f "$_new_bin" "$_stage_bin" 2> /dev/null || ! chmod +x "$_stage_bin" 2> /dev/null; then
        red "❌ 复制新 sing-box 二进制到安装目录失败（已保留旧版本）"
        rm -f "$_stage_bin" 2> /dev/null
        rm -rf "$_work_root" 2> /dev/null || true
        exit 1
    fi
    if ! mv -f "$_stage_bin" "$SINGBOX_FOLDER_PATH/sing-box" 2> /dev/null; then
        red "❌ 替换 sing-box 二进制失败（已保留旧版本）"
        rm -f "$_stage_bin" 2> /dev/null
        rm -rf "$_work_root" 2> /dev/null || true
        exit 1
    fi
    rm -rf "$_work_root" 2> /dev/null || true
    chmod +x "$SINGBOX_FOLDER_PATH/sing-box" 2> /dev/null || true
    debug_log "【调试】update_singbox：Sing-box 版本为 $sbcore"
    green "✅  已安装 Sing-box 正式版内核：${sbcore}"
    printf '%s' "$sbcore" > "$SB_VER_FILE" 2> /dev/null || true
}
# Generate UUID and save to file
insuuid() {
    if [ ! -x "$SINGBOX_FOLDER_PATH/sing-box" ] \
        || ! "$SINGBOX_FOLDER_PATH/sing-box" version > /dev/null 2>&1; then
        update_singbox || return 1
    fi

    local _ufile="$SINGBOX_FOLDER_PATH/uuid"
    if [ -z "$uuid" ] && [ ! -s "$_ufile" ]; then
        uuid="$("$SINGBOX_FOLDER_PATH/sing-box" generate uuid 2> /dev/null)"
        if [ -z "$uuid" ] || ! _uuid_is_valid "$uuid"; then
            red "❌ 生成 uuid 失败或结果非法：${uuid:-空}" >&2
            return 1
        fi
        if ! sb_write_atomic "$_ufile" "$uuid" 600; then
            red "❌ 写入 uuid 文件失败：${_ufile}" >&2
            return 1
        fi
    elif [ -n "$uuid" ]; then
        # 防注入：uuid 会拼进 nginx location 路径 / 订阅地址 / sb.json
        if ! _uuid_is_valid "$uuid"; then
            red "❌ uuid 非法（需为标准 UUID 或 32 位十六进制，且不含空白/换行）：${uuid}" >&2
            return 1
        fi
        if ! sb_write_atomic "$_ufile" "$uuid" 600; then
            red "❌ 写入 uuid 文件失败：${_ufile}" >&2
            return 1
        fi
    fi
    uuid="$(tr -d '\r\n' < "$_ufile" 2> /dev/null)"
    if [ -z "$uuid" ] || ! _uuid_is_valid "$uuid"; then
        red "❌ uuid 文件为空或内容非法：${_ufile}（${uuid:-空}）" >&2
        return 1
    fi
    yellow "UUID密码：$uuid"
    return 0
}

# Generate short_id
get_short_id() {
    # 用法：get_short_id [short_id_file_path]
    # 返回：echo 输出 short_id
    #
    # 优先级：
    # 1) 传了 reality_private → 直接由 reality_private 稳定推导 short_id（并写入文件）
    # 2) 否则                → 读文件；文件无效/不存在则随机生成并落盘

    local sid_file="${1:-$SINGBOX_FOLDER_PATH/short_id}"
    local sid=""

    # 兼容：如果脚本里没有 yellow/green，就用 printf
    command -v yellow > /dev/null 2>&1 || yellow() { printf "%s\n" "$*"; }
    command -v green > /dev/null 2>&1 || green() { printf "%s\n" "$*"; }

    _is_hex() { echo "$1" | grep -qiE '^[0-9a-f]{8}$'; }

    # 由 reality_private 推导一个稳定的 short_id
    # 仅使用 reality_private 推导（更可控、更干净）
    local rp="${reality_private:-}"
    if [ -n "${rp:-}" ]; then
        # 推导方式：sha256(reality_private) 取前 8 位 hex
        if command -v sha256sum > /dev/null 2>&1; then
            sid="$(printf "%s" "$rp" | sha256sum | awk '{print $1}' | cut -c1-8)"
        elif command -v openssl > /dev/null 2>&1; then
            sid="$(printf "%s" "$rp" | openssl dgst -sha256 2> /dev/null | awk '{print $NF}' | cut -c1-8)"
        elif command -v md5sum > /dev/null 2>&1; then
            sid="$(printf "%s" "$rp" | md5sum | awk '{print $1}' | cut -c1-8)"
        else
            # 兜底：仍然随机生成，但会落盘保持后续稳定
            sid="$(head -c 4 /dev/urandom 2> /dev/null | od -An -tx1 | tr -d ' \n' | cut -c1-8)"
        fi

        sid="$(printf '%s' "$sid" | tr 'A-F' 'a-f')"
        if _is_hex "$sid"; then
            # 如果文件存在但不一致，覆盖以保证“只传 reality_private 也稳定一致”
            if [ -f "$sid_file" ]; then
                local old_sid
                old_sid="$(cat "$sid_file" 2> /dev/null | tr -d ' \r\n')"
                old_sid="$(printf '%s' "$old_sid" | tr 'A-F' 'a-f')"
                if [ -n "$old_sid" ] && [ "$old_sid" != "$sid" ]; then
                    yellow "❗ 检测到 short_id 文件与 reality_private 推导值不同，已按 reality_private 覆盖以保证稳定" >&2
                fi
            fi
            if ! sb_write_atomic "$sid_file" "$sid"; then
                red "❌ 写入 short_id 文件失败：${sid_file}" >&2
                return 1
            fi

            debug_log "✅ 【调试】short_id 已由 reality_private 稳定推导, 值: $sid"

            echo "$sid"
            return 0
        fi
    fi

    # 3) 没传 short_id 且未传 reality_private → 文件优先
    if [ -f "$sid_file" ]; then
        sid="$(cat "$sid_file" 2> /dev/null | tr -d ' \r\n')"
        sid="$(printf '%s' "$sid" | tr 'A-F' 'a-f')"
        if _is_hex "$sid"; then
            yellow "从文件中读取 short_id, 值: $sid" >&2
            echo "$sid"
            return 0
        else
            yellow "❗ short_id 文件内容无效（必须是8位hex），将重新生成" >&2
            rm -f "$sid_file" 2> /dev/null
        fi
    fi

    # 4) 随机生成（8位 hex，等价 openssl rand -hex 4）
    if command -v openssl > /dev/null 2>&1; then
        sid="$(openssl rand -hex 4 2> /dev/null)"
    else
        sid=""
    fi
    if [ -z "$sid" ]; then
        sid="$(head -c 4 /dev/urandom 2> /dev/null | od -An -tx1 | tr -d ' \n' | cut -c1-8)"
    fi

    sid="$(printf '%s' "$sid" | tr 'A-F' 'a-f')"
    if ! sb_write_atomic "$sid_file" "$sid"; then
        red "❌ 写入 short_id 文件失败：${sid_file}" >&2
        return 1
    fi
    green "随机生成 short_id, 值: $sid" >&2
    echo "$sid"
    return 0
}

# 从私钥推导公钥，并返回公钥
derive_reality_public_key() {
    local priv="$1"
    local pub=""

    # 私钥为空直接失败
    [ -z "$priv" ] && return 1

    # 1) 本地推导（仅依赖 openssl + base64，不依赖 xxd）
    #    ❗ Debian 12/13 起 /usr/bin/xxd 归属独立 xxd 包，vim-common 不再提供，因此这里不再用 xxd，
    #      改用 printf 直接构造 PKCS#8 DER + openssl pkey -inform DER，只要有 openssl 就能推导。
    if command -v openssl > /dev/null 2>&1; then
        debug_log "🔐 【调试】 derive_reality_public_key: 使用【本地推导】(openssl)"

        local tmp_dir="$SINGBOX_FOLDER_PATH/.tmp_reality"
        ( umask 077; mkdir -p "$tmp_dir" ) 2> /dev/null
        chmod 700 "$tmp_dir" 2> /dev/null || true

        # base64url -> base64 (字符集替换)
        local b64
        b64="$(printf '%s' "$priv" | tr '_-' '/+')"

        # base64 padding 补齐
        local mod=$((${#b64} % 4))
        if [ $mod -eq 2 ]; then
            b64="${b64}=="
        elif [ $mod -eq 3 ]; then
            b64="${b64}="
        elif [ $mod -eq 1 ]; then
            debug_log "❗ 【调试】 derive_reality_public_key: 私钥 base64 长度不合法（mod=1）"
            b64=""
        fi

        if [ -n "$b64" ]; then
            # 尝试多种 base64 decode 方式，兼容 BusyBox / GNU / BSD
            if echo "$b64" | base64 -d > "$tmp_dir/_x25519_priv_raw" 2> /dev/null; then
                :
            elif echo "$b64" | base64 -D > "$tmp_dir/_x25519_priv_raw" 2> /dev/null; then
                :
            elif echo "$b64" | openssl base64 -d -A > "$tmp_dir/_x25519_priv_raw" 2> /dev/null; then
                :
            else
                debug_log "❗ 【调试】 derive_reality_public_key: 本地解码失败（base64 -d/-D/openssl base64 均失败）"
                rm -f "$tmp_dir/_x25519_priv_raw" 2> /dev/null
            fi

            # 校验长度必须为 32 bytes
            if [ -s "$tmp_dir/_x25519_priv_raw" ]; then
                local priv_len
                priv_len="$(stat -c%s "$tmp_dir/_x25519_priv_raw" 2> /dev/null || stat -f%z "$tmp_dir/_x25519_priv_raw" 2> /dev/null || echo 0)"

                if [ "$priv_len" != "32" ]; then
                    debug_log "❗ 【调试】 derive_reality_public_key: 本地解码后长度不为 32 bytes（实际=${priv_len}）"
                    rm -f "$tmp_dir/_x25519_priv_raw" 2> /dev/null
                else
                    # 用 printf 直接拼 PKCS#8 DER（X25519 固定头 + 32 字节原始私钥），
                    # 替代 xxd 的 hex 双向转换，任何 bash + openssl 环境都可用
                    {
                        printf '\x30\x2e\x02\x01\x00\x30\x05\x06\x03\x2b\x65\x6e\x04\x22\x04\x20'
                        cat "$tmp_dir/_x25519_priv_raw"
                    } > "$tmp_dir/_x25519_priv_der"

                    if openssl pkey -inform DER -in "$tmp_dir/_x25519_priv_der" -pubout -outform DER > "$tmp_dir/_x25519_pub_der" 2> /dev/null \
                        && tail -c 32 "$tmp_dir/_x25519_pub_der" > "$tmp_dir/_x25519_pub_raw" 2> /dev/null; then

                        # raw 公钥 -> base64url（无 padding）
                        if command -v base64 > /dev/null 2>&1; then
                            pub="$(base64 < "$tmp_dir/_x25519_pub_raw" 2> /dev/null | tr -d '\n' | tr '+/' '-_' | sed -E 's/=+$//')"
                        else
                            pub="$(openssl base64 -A < "$tmp_dir/_x25519_pub_raw" 2> /dev/null | tr '+/' '-_' | sed -E 's/=+$//')"
                        fi

                        if [ -n "$pub" ]; then
                            debug_log "✅ 【调试】 derive_reality_public_key: 本地推导成功"

                            # 清理临时文件
                            rm -f "$tmp_dir/_x25519_priv_raw" "$tmp_dir/_x25519_priv_der" \
                                "$tmp_dir/_x25519_pub_der" "$tmp_dir/_x25519_pub_raw" 2> /dev/null

                            echo "$pub"
                            return 0
                        else
                            debug_log "❗ 【调试】 derive_reality_public_key: 本地推导成功但编码公钥失败"
                        fi
                    else
                        debug_log "❗ 【调试】 derive_reality_public_key: openssl 推导公钥失败（pkey/pubout）"
                    fi
                fi
            fi
        fi

        # 任何失败路径都必须清理含私钥的临时文件，避免私钥残留在 .tmp_reality
        rm -f "$tmp_dir/_x25519_priv_raw" "$tmp_dir/_x25519_priv_der" \
            "$tmp_dir/_x25519_pub_der" "$tmp_dir/_x25519_pub_raw" 2> /dev/null
        rmdir "$tmp_dir" 2> /dev/null || true

        debug_log "❗ 【调试】 derive_reality_public_key: 本地推导失败"
    else
        debug_log "❗ 【调试】 derive_reality_public_key: 缺少 openssl，本地推导不可用"
    fi

    # ❗ 安全考虑：不再提供“在线推导”兜底。
    # 旧版会把 reality 私钥以 query 参数（?privateKey=...）明文发给第三方
    # （realitykey.cloudflare.now.cc），等于把私钥外发。这里直接返回失败，
    # 由调用方 init_reality_keypair 回退为生成一套新的 keypair。
    debug_log "❌ 【调试】 derive_reality_public_key: 本地推导失败，已拒绝在线推导（私钥不外发），返回失败"
    return 1
}

# ================== Reality Keypair BEGIN ==================

# 打印 Reality Keypair
print_reality_keypair_hint() {
    [ "${1:-0}" = "1" ] || return 0
    [ -n "${reality_private:-}" ] || return 0

    echo
    yellow "🔐 Reality 私钥（请保存，后续可将此参数值放在安装参数里，可保持reality协议节点一致）"
    green "reality_private=${reality_private}"
    echo
}

# 初始化 Reality Keypair
# 标准 base64 → URL-safe base64（兼容旧版 reality.key，sing-box 1.13+ 使用 URL-safe 编码）
_to_urlsafe_base64() {
    local k="$1"
    k="${k//+/-}"      # + → -
    k="${k//\//_}"     # / → _
    k="${k//=/}"       # 去掉 = 填充
    echo "$k"
}

init_reality_keypair() {
    local key_file="$SINGBOX_FOLDER_PATH/reality.key"
    local file_priv="" file_pub=""
    local env_priv="${reality_private:-}"
    local priv="" pub=""
    local print_reality_private=0
    local _need_gen=0

    debug_log "🔑 【调试】init_reality_keypair: 开始初始化 Reality Keypair..."
    debug_log "📌 【调试】init_reality_keypair: key_file=$key_file"

    # 读取文件中的 keypair（如果存在）
    if [ -f "$key_file" ]; then
        file_priv="$(awk -F': ' '/PrivateKey/{print $2; exit}' "$key_file" 2> /dev/null)"
        file_pub="$(awk -F': ' '/PublicKey/{print $2; exit}' "$key_file" 2> /dev/null)"
        # 兼容旧版：标准 base64 → URL-safe base64（sing-box 1.13+ 使用 URL-safe 编码）
        file_priv="$(_to_urlsafe_base64 "$file_priv")"
        file_pub="$(_to_urlsafe_base64 "$file_pub")"
        debug_log "📄 【调试】 init_reality_keypair: 检测到已有 reality.key（priv=${#file_priv} chars, pub=${#file_pub} chars）"
    else
        debug_log "📄 【调试】 init_reality_keypair: 未找到 reality.key（首次安装或文件丢失）"
    fi

    # A) 用户传入了 reality_private（最高优先级）
    if [ -n "$env_priv" ]; then
        debug_log "🧩 【调试】 init_reality_keypair: 使用环境变量 reality_private（优先级最高）"

        # 兼容旧版：标准 base64 → URL-safe base64
        env_priv="$(_to_urlsafe_base64 "$env_priv")"
        priv="$env_priv"

        # 如果文件里私钥与传入相同，则优先复用文件里的公钥（避免变化）；
        # 但仍用私钥本地推导校验一次，防止损坏/过期的 PublicKey 被发布到节点链接
        if [ -n "$file_priv" ] && [ "$file_priv" = "$priv" ] && [ -n "$file_pub" ]; then
            local _dpub=""
            _dpub="$(derive_reality_public_key "$priv" 2> /dev/null)" || _dpub=""
            if [ -z "$_dpub" ]; then
                yellow "⚠️ reality.key 中的私钥无法推导公钥（文件损坏），已重新生成 keypair"
                _need_gen=1
            elif [ "$_dpub" != "$file_pub" ]; then
                yellow "⚠️ reality.key 中的 PublicKey 与 PrivateKey 不匹配，已按私钥重新推导并修正"
                pub="$_dpub"
            else
                pub="$file_pub"
                debug_log "✅ 【调试】 init_reality_keypair: 文件私钥与传入一致，复用文件公钥"
            fi
        else
            debug_log "🔄 【调试】 init_reality_keypair: 尝试由私钥推导公钥（derive_reality_public_key）"
            pub="$(derive_reality_public_key "$priv" 2> /dev/null)" || pub=""

            if [ -n "$pub" ]; then
                debug_log "✅ 【调试】 init_reality_keypair: 推导公钥成功（pub=${#pub} chars）"
            else
                debug_log "❗ 【调试】 init_reality_keypair: 推导公钥失败，将回退为生成新 keypair（这会覆盖 reality_private）"
                yellow "⚠️ 你传入的 reality_private 无法本地推导出公钥，已改用新生成的 keypair"
                yellow "   （若希望固定节点，请用下方打印的新值作为 reality_private）"
                _need_gen=1
            fi
        fi

    # B) 没传私钥，但文件里有 → 直接复用（稳定）；公钥缺失时由私钥推导，不能另生成新密钥
    elif [ -n "$file_priv" ]; then
        if [ -n "$file_pub" ]; then
            local _dpub=""
            _dpub="$(derive_reality_public_key "$file_priv" 2> /dev/null)" || _dpub=""
            if [ -z "$_dpub" ]; then
                yellow "⚠️ 检测到 reality.key 中的私钥无法推导公钥（文件损坏），已重新生成 keypair"
                _need_gen=1
            elif [ "$_dpub" != "$file_pub" ]; then
                yellow "⚠️ reality.key 中的 PublicKey 与 PrivateKey 不匹配，已按私钥重新推导并修正"
                priv="$file_priv"
                pub="$_dpub"
            else
                debug_log "♻️ 【调试】 init_reality_keypair: 未传入 reality_private，复用 reality.key 中的 keypair（稳定模式）"
                export reality_private="$file_priv"
                export reality_public="$file_pub"
                debug_log "✅ 【调试】 init_reality_keypair: 复用成功（priv=${#file_priv} chars, pub=${#file_pub} chars）"
                return 0
            fi
        else
            debug_log "🔄 【调试】 init_reality_keypair: reality.key 只有私钥，尝试本地推导公钥"
            pub="$(derive_reality_public_key "$file_priv" 2> /dev/null)" || pub=""
            if [ -n "$pub" ]; then
                priv="$file_priv"
                debug_log "✅ 【调试】 init_reality_keypair: 已复用文件私钥并推导公钥（pub=${#pub} chars）"
            else
                debug_log "❗ 【调试】 init_reality_keypair: reality.key 私钥无法推导公钥，回退为新生成 keypair"
                yellow "⚠️ 检测到 reality.key 只有无法使用的私钥，已重新生成 keypair"
                _need_gen=1
            fi
        fi

    # C) 既没传私钥，文件也没有 → 首次生成
    else
        debug_log "🆕 【调试】 init_reality_keypair: 无传入私钥且无本地文件，生成新的 Reality Keypair"
        _need_gen=1
    fi

    if [ "$_need_gen" = "1" ]; then
        local kp
        kp="$("$SINGBOX_FOLDER_PATH/sing-box" generate reality-keypair 2> /dev/null)"
        priv="$(awk '/PrivateKey/{print $NF; exit}' <<< "$kp")"
        pub="$(awk '/PublicKey/{print $NF; exit}' <<< "$kp")"

        if [ -z "$priv" ] || [ -z "$pub" ]; then
            debug_log "❗ 【调试】 init_reality_keypair: 生成 keypair 失败（sing-box generate reality-keypair 无输出）"
            return 1
        fi
        print_reality_private=1
        debug_log "✅ 【调试】 init_reality_keypair: 已生成新的 Reality Keypair（priv/pub 均已获得）"
    fi

    # 写入 reality.key（原子落盘，chmod 600；失败保留旧文件并返回错误）
    mkdir -p "$(dirname "$key_file")" 2> /dev/null || return 1
    if ! sb_write_atomic "$key_file" "$(printf 'PrivateKey: %s\nPublicKey: %s' "$priv" "$pub")" 600; then
        red "❌ 写入 Reality 密钥文件失败：${key_file}" >&2
        return 1
    fi

    # 导出环境变量（给后续生成配置用）
    export reality_private="$priv"
    export reality_public="$pub"

    debug_log "💾 【调试】 init_reality_keypair: 已写入 ${key_file}（chmod 600）"
    debug_log "✅ 【调试】 init_reality_keypair: 完成（priv=${#priv} chars, pub=${#pub} chars）"

    # 仅在“新生成私钥”时提示用户保存（避免每次刷屏）
    print_reality_keypair_hint "$print_reality_private"

    return 0
}

# ================== Reality Keypair END ==================

# ================== TLS Self-signed Cert Helper ==================
# 生成自签证书（用于 hy2/tuic），证书的 CN 与 SNI 解耦：
# - 服务端不强制 server_name
# - 客户端可自由改 sni（一般配合 allow_insecure=1）
gen_self_signed_cert() {
    # 用法：gen_self_signed_cert <key_path> <cert_path> <cn> <days>
    local key_path="$1"
    local cert_path="$2"
    local cn="$3"
    local days="${4:-3650}"

    # 已存在就不重复生成（避免 rep 覆盖后证书频繁变化）
    if [ -s "$key_path" ] && [ -s "$cert_path" ]; then
        return 0
    fi

    mkdir -p "$(dirname "$key_path")" 2> /dev/null || return 1
    # P-256 证书即可（私钥从创建起就用 umask 077，避免 chmod 前被其他本地用户读取）
    if ! ( umask 077; openssl ecparam -genkey -name prime256v1 -out "$key_path" ) > /dev/null 2>&1; then
        rm -f "$key_path" 2> /dev/null
        return 1
    fi

    # 优先带 SAN（部分客户端只认 SAN 不认 CN）
    if ! openssl req -new -x509 -days "$days" -key "$key_path" -out "$cert_path" -subj "/CN=${cn}" -addext "subjectAltName=DNS:${cn}" > /dev/null 2>&1; then
        # 兼容旧 openssl：无 -addext 时回退
        if ! openssl req -new -x509 -days "$days" -key "$key_path" -out "$cert_path" -subj "/CN=${cn}" > /dev/null 2>&1; then
            rm -f "$key_path" "$cert_path" 2> /dev/null
            return 1
        fi
    fi
    chmod 600 "$key_path" 2> /dev/null || true
    return 0
}

# Install and configure Sing-box

# 原子写入单行/多行文本到文件：先写同目录临时文件再替换；失败保留原文件并返回 1
# 用法：sb_write_atomic <目标文件> <内容> [权限，如 600]
sb_write_atomic() {
    local _f="$1" _v="$2" _mode="${3:-}" _t="${1}.tmp.$$"
    if [ -n "$_mode" ]; then
        # 含口令/私钥的目标文件：临时文件创建起就用 umask 077，避免写入与 chmod 之间短暂可被其他本地用户读取
        if ! ( umask 077; printf '%s\n' "$_v" > "$_t" ) 2> /dev/null; then
            rm -f "$_t" 2> /dev/null
            return 1
        fi
        if ! chmod "$_mode" "$_t" 2> /dev/null; then
            rm -f "$_t" 2> /dev/null
            return 1
        fi
    elif ! printf '%s\n' "$_v" > "$_t" 2> /dev/null; then
        rm -f "$_t" 2> /dev/null
        return 1
    fi
    if mv -f "$_t" "$_f" 2> /dev/null; then
        return 0
    fi
    rm -f "$_t" 2> /dev/null
    return 1
}

# ⚠️ sb.json 内含全部协议口令，任何 jq 改写（mv 后权限会退化为新建文件的 umask）都必须重新 chmod 600。
# 统一走本函数写回：只有 tmp 非空且是合法 JSON 才覆盖，成功后收紧权限。
# 用法：jq ... "$sbj" > "$tmpj" && sbj_save "$tmpj"
sbj_save() {
    local _tmp="${1:-}" _sbj="$SINGBOX_FOLDER_PATH/sb.json"
    [ -s "$_tmp" ] || return 1
    jq empty "$_tmp" > /dev/null 2>&1 || return 1
    # 先收紧临时文件权限再 mv，避免 sb.json 落盘瞬间按默认 umask 成为可读文件
    chmod 600 "$_tmp" 2>/dev/null || true
    mv -f "$_tmp" "$_sbj" || return 1
    chmod 600 "$_sbj" 2>/dev/null || true
    return 0
}

# 以 600 权限把 jq 结果写入临时文件：sb.json 含全部协议口令，不能按默认 umask
# 创建后等到 sbj_save 才 chmod；调用方随后用 sbj_save 原子替换正式文件。
sbj_jq_write() {
    local _out="$1"; shift
    ( umask 077; jq "$@" > "$_out" )
}

# ================== ws+ws+tls+cdn（CDN 回源）生效值解析 ==================
# 优先级：协议专属({proto}_cdn_*) > 共享(ws_cdn_*) > 现有(cdn_host/cdn_pt)
# 配置来源：环境变量优先，其次落盘文件；空则回退

# 读取单个 ws_cdn 配置值（环境变量 > 落盘新名文件 > 旧名文件兼容；空返回空）
ws_cdn_val() {
     local k="$1" v=""
     v="${!k:-}"
     # 显式传入 ws_cdn（含空值）优先于落盘文件；否则 ws_cdn= 关不掉已启用的 WS-CDN
     if [ "$k" = "ws_cdn" ] && [ -n "${_SB_HAS_WS_CDN:-}" ]; then
         printf '%s' "$v"
         return 0
     fi
     if [ -n "$v" ]; then
         printf '%s' "$v"
         return 0
     fi
     if [ -s "$SINGBOX_FOLDER_PATH/$k" ]; then
         cat "$SINGBOX_FOLDER_PATH/$k"
         return 0
     fi
     # 旧名文件兼容（老安装留下的 cdn_host / ws_cdn_host / {p}_cdn_* 等）
     local _legacy=""
     case "$k" in
         argo_cf_host) _legacy=cdn_host ;;
         argo_cf_pt)   _legacy=cdn_pt ;;
         ws_cdn_cf_host) _legacy=ws_cdn_host ;;
         ws_cdn_cf_pt)   _legacy=ws_cdn_pt ;;
         ws_cdn_vmess_cf_host) _legacy=vmess_cdn_host ;;
         ws_cdn_vmess_sni)     _legacy=vmess_cdn_sni ;;
         ws_cdn_vmess_cf_pt)   _legacy=vmess_cdn_pt ;;
         ws_cdn_vless_cf_host) _legacy=vless_cdn_host ;;
         ws_cdn_vless_sni)     _legacy=vless_cdn_sni ;;
         ws_cdn_vless_cf_pt)   _legacy=vless_cdn_pt ;;
         ws_cdn_trojan_cf_host) _legacy=trojan_cdn_host ;;
         ws_cdn_trojan_sni)     _legacy=trojan_cdn_sni ;;
         ws_cdn_trojan_cf_pt)   _legacy=trojan_cdn_pt ;;
         *) return 0 ;;
     esac
     [ -s "$SINGBOX_FOLDER_PATH/$_legacy" ] && cat "$SINGBOX_FOLDER_PATH/$_legacy"
     return 0
 }

# ---------- Argo 多协议辅助 ----------
# 规范 Argo 协议列表（env argo > 落盘 argo > vlvm 转换），逗号分隔小写
argo_proto_list() {
    local l="${argo:-}"
    [ -n "$l" ] || l="$(cat "$SINGBOX_FOLDER_PATH/argo" 2>/dev/null)"
    [ -n "$l" ] || l="$(cat "$SINGBOX_FOLDER_PATH/vlvm" 2>/dev/null | tr '[:upper:]' '[:lower:]')"
    _normalize_argo "$l"
}
# 判断协议是否启用了 Argo（vmess/vless/trojan）
argo_proto_enabled() {
    local p="$1" list
    list="$(argo_proto_list)"
    [ -n "$list" ] || return 1
    case ",$list," in
        *",$p,"*) return 0 ;;
    esac
    return 1
}
# 生效 Argo 连接地址：协议专属 > 共享 argo_cf_host（新名）> 旧存档 cdn_host
argo_eff_host() {
    local p="$1" h=""
    h="$(ws_cdn_val "argo_${p}_cf_host")"
    [ -n "$h" ] || h="$(ws_cdn_val "argo_cf_host")"
    [ -n "$h" ] || h="$(cat "$SINGBOX_FOLDER_PATH/cdn_host" 2>/dev/null)"
    # 落盘文件缺失/为空时回退安装默认值，避免 _regen_links_body 因 host 为空跳过所有 Argo 节点
    [ -n "$h" ] || h="saas.sin.fan"
    printf '%s' "$h"
}
# 生效 Argo 连接端口：协议专属 > 共享 argo_cf_pt（新名）> 旧存档 cdn_pt；https 系端口，非法回退 443
argo_eff_pt() {
    local p="$1" pt=""
    pt="$(ws_cdn_val "argo_${p}_cf_pt")"
    [ -n "$pt" ] || pt="$(ws_cdn_val "argo_cf_pt")"
    [ -n "$pt" ] || pt="$(cat "$SINGBOX_FOLDER_PATH/cdn_pt" 2>/dev/null)"
    normalize_cdn_pt "${pt:-443}" 443
}

 # 生效 CDN 回源连接地址：protocol 专属 > 共享 ws_cdn_cf_host > 默认 saas.sin.fan
 # ⚠️ ws_cdn（CDN 回源）与 Argo（argo_cf_*）是两套独立共享参数，互不回退，避免命名冲突
ws_cdn_eff_host() {
    local p="$1" h=""
    h="$(ws_cdn_val "ws_cdn_${p}_cf_host")"
    [ -n "$h" ] || h="$(ws_cdn_val "ws_cdn_cf_host")"
    [ -n "$h" ] || h="saas.sin.fan"
    printf '%s' "$h"
}

# 生效 SNI：protocol 专属 > 共享 ws_cdn_sni > Argo 已启用时的 argodomain > 生效 host
#   （最后一跳仅当 host 是域名时回退；host 是优选 IP 时不回退，避免 SNI=IP）
ws_cdn_eff_sni() {
    local p="$1" s="" _h="" _ad=""
    s="$(ws_cdn_val "ws_cdn_${p}_sni")"
    [ -n "$s" ] || s="$(ws_cdn_val "ws_cdn_sni")"
    # 回源域名没配、但本机已有存活的 Argo 隧道：用隧道域名兜底（固定/临时都认），
    # 这样 ws_cdn 节点不必额外准备回源 DNS，Cloudflare 按该域名回源即可
    # （必须确认隧道真的在跑，否则配置里的死域名会被当成 SNI，节点直接不通）
    if [ -z "$s" ] && need_argo && argo_tunnel_alive; then
        _ad="$(argo_pick_domain)"
        if [ -n "$_ad" ] && is_valid_domain "$_ad"; then s="$_ad"; fi
    fi
    if [ -z "$s" ]; then
        _h="$(ws_cdn_eff_host "$p")"
        # IPv4 点分 或 含 ":"（IPv6/带端口）视为 IP，不可当 SNI
        if [ -n "$_h" ] \
           && ! printf '%s' "$_h" | grep -qE '^([0-9]{1,3}\.){3}[0-9]{1,3}$' \
           && ! printf '%s' "$_h" | grep -q ':'; then
            s="$_h"
        fi
    fi
    printf '%s' "$s"
}

# 生效 CDN 回源端口：protocol 专属 > 共享 ws_cdn_cf_pt > 443（仅限 https 系端口，非法回退 443）
# ⚠️ 与 Argo（argo_cf_pt）完全独立，互不回退
ws_cdn_eff_pt() {
    local p="$1" pt=""
    pt="$(ws_cdn_val "ws_cdn_${p}_cf_pt")"
    [ -n "$pt" ] || pt="$(ws_cdn_val "ws_cdn_cf_pt")"
    normalize_cdn_pt "${pt:-443}" 443
}

# 判断某协议是否启用 ws+ws+tls+cdn（开关清单 ws_cdn 是否为逗号分隔包含之）
ws_cdn_proto_enabled() {
    local p="$1" list
    list="$(_normalize_ws_cdn "$(ws_cdn_val "ws_cdn")")"
    [ -n "$list" ] || return 1
    case ",$list," in
        *",$p,"*) return 0 ;;
    esac
    return 1
}

# 订阅的 CDN 域名：共享 ws_cdn_cf_host > vmess 专属 > vless 专属 > trojan 专属，取第一个非空。
# 专属 host 仅在对应协议启用了 ws_cdn 时才借用；固定顺序与 ws_cdn 传参顺序无关，保证可预期
# 订阅的 CDN 域名：共享回源域名 ws_cdn_sni > vmess 专属 > vless 专属 > trojan 专属，取第一个非空。
# ⚠️ 订阅 https 域名必须是「回源域名」(ws_cdn_sni 系列/真实回源域名)，CF 按 Host/SNI 路由回源到 nginx_pt；
#    用 CF 优选域名(ws_cdn_cf_host 系列)做订阅地址会因不匹配回源规则而 530
ws_cdn_sub_host() {
    local h=""
    h="$(ws_cdn_val ws_cdn_sni)"
    [ -n "$h" ] || { ws_cdn_proto_enabled vmess && h="$(ws_cdn_val ws_cdn_vmess_sni)"; }
    [ -n "$h" ] || { ws_cdn_proto_enabled vless && h="$(ws_cdn_val ws_cdn_vless_sni)"; }
    [ -n "$h" ] || { ws_cdn_proto_enabled trojan && h="$(ws_cdn_val ws_cdn_trojan_sni)"; }
    printf '%s' "$h"
}

# 订阅的 CDN 端口：与 ws_cdn_sub_host 选中的协议保持同一档（共享 SNI → 共享端口；
# 回退到某协议专属 SNI 时优先该协议专属端口，再回退共享端口）
ws_cdn_sub_port() {
    local pt=""
    if [ -z "$(ws_cdn_val ws_cdn_sni)" ]; then
        if ws_cdn_proto_enabled vmess && [ -n "$(ws_cdn_val ws_cdn_vmess_sni)" ]; then
            pt="$(ws_cdn_val ws_cdn_vmess_cf_pt)"
        elif ws_cdn_proto_enabled vless && [ -n "$(ws_cdn_val ws_cdn_vless_sni)" ]; then
            pt="$(ws_cdn_val ws_cdn_vless_cf_pt)"
        elif ws_cdn_proto_enabled trojan && [ -n "$(ws_cdn_val ws_cdn_trojan_sni)" ]; then
            pt="$(ws_cdn_val ws_cdn_trojan_cf_pt)"
        fi
    fi
    [ -n "$pt" ] || pt="$(ws_cdn_val ws_cdn_cf_pt)"
    normalize_cdn_pt "${pt:-443}" 443
}

installsb() {
    echo
    echo "=========开始下载/安装Sing-box内核========="

    # 环境变量未显式指定时按落盘配置恢复 Argo / WS-CDN 开关，避免 nginx 仍按旧配置反代而 sb.json 缺 inbound
    if [ -z "${ws_cdn:-}" ] && [ -z "${_SB_ENV_WS_CDN:-}" ] && [ -z "${_SB_HAS_WS_CDN:-}" ]; then
        ws_cdn="$(ws_cdn_val ws_cdn)"
        ws_cdn="$(_normalize_ws_cdn "$ws_cdn")"
    fi
    if [ -z "${argo:-}" ]; then
        argo="$(argo_proto_list 2> /dev/null)"
    fi
    vmp=""; vlp=""; trp=""; vmag=""; ws_vmp=""; ws_vlp=""; ws_trp=""
    if [ -n "$argo" ]; then
        [[ ",$argo," == *",vmess,"* ]]  && vmp=yes
        [[ ",$argo," == *",vless,"* ]]  && vlp=yes
        [[ ",$argo," == *",trojan,"* ]] && trp=yes
        vmag=yes
    fi
    if [ -n "$ws_cdn" ]; then
        [[ ",$ws_cdn," == *",vmess,"* ]]  && ws_vmp=yes
        [[ ",$ws_cdn," == *",vless,"* ]]  && ws_vlp=yes
        [[ ",$ws_cdn," == *",trojan,"* ]] && ws_trp=yes
    fi
    # 本次安装未启用的 WS-CDN 协议：清掉残留端口文件，避免 nginx/端口冲突检查继续误用旧端口
    for _wsp in vmess vless trojan; do
        case ",$ws_cdn," in
            *",$_wsp,"*) ;;
            *) rm -f "$SINGBOX_FOLDER_PATH/port_${_wsp}_ws_cdn" 2> /dev/null || true ;;
        esac
    done
    unset _wsp

    # 版本检测：已安装且版本匹配则提示跳过
    if [ -x "$SINGBOX_FOLDER_PATH/sing-box" ]; then
        local current_ver sb_ver
        sb_ver="1.13.14"
        current_ver=$("$SINGBOX_FOLDER_PATH/sing-box" version 2> /dev/null | head -1 | awk '{print $NF}')
        if [ "$current_ver" = "$sb_ver" ]; then
            green "✅ Sing-box 已安装 (v${current_ver})，跳过下载"
            printf '%s' "$current_ver" > "$SB_VER_FILE" 2> /dev/null || true
        else
            update_singbox
        fi
    else
        update_singbox
    fi

    insuuid || {
        red "❌ UUID 初始化失败，已中止安装"
        return 1
    }
    # 显式传入的 SNI 先校验再落盘，避免把非法域名写进配置/节点链接
    local _sn _snv
    for _sn in hy_sni vl_sni tu_sni any_sni; do
        _snv="${!_sn}"
        if ! is_valid_domain "$_snv"; then
            red "❌ SNI 参数非法：${_sn}=${_snv:-空}（必须是合法域名）"
            return 1
        fi
    done
    write2SingboxFolders || {
        red "❌ 写入配置失败（请检查磁盘空间/权限），已中止安装"
        return 1
    }
    # 落盘后的有效值同样必须合法（覆盖旧版本可能遗留的非法 SNI 文件）
    for _sn in hy_sni vl_sni tu_sni any_sni; do
        _snv="$(tr -d '\r\n' < "$SINGBOX_FOLDER_PATH/$_sn" 2> /dev/null)"
        if ! is_valid_domain "$_snv"; then
            red "❌ SNI 文件内容非法：$SINGBOX_FOLDER_PATH/${_sn}（${_snv:-空}，必须是合法域名）"
            return 1
        fi
    done
    # 落盘值回读：未显式传入时 write2SingboxFolders 会保留已有文件，
    # 后面生成 sb.json 必须用同一份值（否则文件是自定义 SNI、配置却写成默认）
    [ -s "$SINGBOX_FOLDER_PATH/vl_sni" ] \
        && vl_sni="$(tr -d '\r\n' < "$SINGBOX_FOLDER_PATH/vl_sni" 2> /dev/null)"
    [ -s "$SINGBOX_FOLDER_PATH/vl_sni_pt" ] \
        && vl_sni_pt="$(normalize_port_or "$(tr -d '\r\n' < "$SINGBOX_FOLDER_PATH/vl_sni_pt" 2> /dev/null)" 443)"
    [ -s "$SINGBOX_FOLDER_PATH/any_sni" ] \
        && any_sni="$(tr -d '\r\n' < "$SINGBOX_FOLDER_PATH/any_sni" 2> /dev/null)"

    # Generate a self-signed cert for protocols that need TLS (hy2, tuic, anytls)
    if [ -n "$hyp" ] || [ -n "$tup" ] || [ -n "$anyp" ]; then
        gen_self_signed_cert "$SINGBOX_FOLDER_PATH/private.key" "$SINGBOX_FOLDER_PATH/cert.pem" "${CN_BING}" 36500 || {
            red "❌ 生成自签证书失败（hy2/tuic/anytls 需要 TLS 证书），已中止安装"
            return 1
        }
    fi

    # 全流程先写 staging 文件，所有协议都写入成功后再一次性原子替换正式 sb.json：
    # 中途任一协议失败（证书/密钥/jq/磁盘写满）时旧配置保持不动，不会留下残缺配置在原地
    local sbj="$SINGBOX_FOLDER_PATH/.sb.stage.$$"
    local tmpj="$SINGBOX_FOLDER_PATH/.sb.tmp.$$"
    rm -f "$sbj" "$tmpj" 2> /dev/null || true

    # 清掉内容为空/非法的端口文件，避免后续 jq ($port|tonumber) 失败导致静默缺少 inbound
    local _pf _pv
    for _pf in "$SINGBOX_FOLDER_PATH"/port_* "$SINGBOX_FOLDER_PATH/argoport"; do
        [ -e "$_pf" ] || continue
        _pv="$(tr -d '\r\n' < "$_pf" 2> /dev/null)"
        if ! printf '%s' "$_pv" | grep -qE '^[0-9]+$' || [ "$_pv" -lt 1 ] || [ "$_pv" -gt 65535 ]; then
            rm -f "$_pf" 2> /dev/null
            yellow "⚠️ 端口文件 $(basename "$_pf") 内容无效（${_pv:-空}），已清除并重新分配"
        fi
    done

    # 登记本次安装所有已知端口（环境变量 + 服务端口 + 旧端口文件），
    # 让后续 rand_port 随机端口避开，防止多个协议随机/显式端口互相冲突
    sb_take_known_ports

    # ⚠️ 日志级别默认 warn：info 会给每条连接写 2 行（inbound/outbound）、每次 DNS 解析
    #    再写 N 行，小内存机器上既费 CPU 又费 768MB 的盘。排查连接问题时临时切回 info：
    #    jq '.log.level="info"' /root/doraemon/sb.json > /tmp/sb.json && mv /tmp/sb.json /root/doraemon/sb.json && sb res
    # 生成初始 staging 配置；正式 sb.json 此时不动
    if ! sbj_jq_write "$tmpj" -n --arg logfile "$LOGS_DIR/singbox.log" '{log: {disabled: false, level: "warn", timestamp: true, output: $logfile}, inbounds: []}' \
        || ! mv -f "$tmpj" "$sbj" 2> /dev/null; then
        rm -f "$tmpj" "$sbj" 2> /dev/null
        red "❌ 生成 sb.json 失败，已保留原配置"
        return 1
    fi

    # 添加tuic协议
    if [ -n "$tup" ]; then
        if [ -n "$port_tu" ]; then
            echo "$port_tu" > "$SINGBOX_FOLDER_PATH/port_tu"
        elif [ -s "$SINGBOX_FOLDER_PATH/port_tu" ]; then
            port_tu=$(cat "$SINGBOX_FOLDER_PATH/port_tu")
        else
            rand_port port_tu
            echo "$port_tu" > "$SINGBOX_FOLDER_PATH/port_tu"
        fi
        port_tu=$(cat "$SINGBOX_FOLDER_PATH/port_tu")
        yellow "Tuic端口：$port_tu"
        debug_log " [调试] Tuic端口已写入文件：$SINGBOX_FOLDER_PATH/port_tu"

        sbj_jq_write "$tmpj" --arg port "$port_tu" --arg uuid "$uuid" \
            --arg cert "$SINGBOX_FOLDER_PATH/cert.pem" --arg key "$SINGBOX_FOLDER_PATH/private.key" '
            .inbounds += [{
                type: "tuic", tag: "tuic-sb", listen: "::",
                listen_port: ($port | tonumber),
                users: [{uuid: $uuid, password: $uuid}],
                congestion_control: "bbr",
                tls: {enabled: true, alpn: ["h3"], certificate_path: $cert, key_path: $key}
            }]' "$sbj" && mv -f "$tmpj" "$sbj" 2> /dev/null || { red "❌ 写入 sb.json 失败（协议配置未完整写入）"; rm -f "$tmpj" "$sbj" 2> /dev/null; return 1; }
    fi

    # 添加hy2协议
    if [ -n "$hyp" ]; then
        if [ -z "$port_hy2" ] && [ ! -e "$SINGBOX_FOLDER_PATH/port_hy2" ]; then
            rand_port port_hy2
            echo "$port_hy2" > "$SINGBOX_FOLDER_PATH/port_hy2"
        elif [ -n "$port_hy2" ]; then
            echo "$port_hy2" > "$SINGBOX_FOLDER_PATH/port_hy2"
        fi
        port_hy2=$(cat "$SINGBOX_FOLDER_PATH/port_hy2")
        yellow "Hysteria2端口：$port_hy2"
        debug_log " [调试] Hysteria2端口已写入文件：$SINGBOX_FOLDER_PATH/port_hy2"

        sbj_jq_write "$tmpj" --arg port "$port_hy2" --arg uuid "$uuid" \
            --arg cert "$SINGBOX_FOLDER_PATH/cert.pem" --arg key "$SINGBOX_FOLDER_PATH/private.key" '
            .inbounds += [{
                type: "hysteria2", tag: "hy2-sb", listen: "::",
                listen_port: ($port | tonumber),
                users: [{password: $uuid}],
                tls: {enabled: true, alpn: ["h3"], certificate_path: $cert, key_path: $key}
            }]' "$sbj" && mv -f "$tmpj" "$sbj" 2> /dev/null || { red "❌ 写入 sb.json 失败（协议配置未完整写入）"; rm -f "$tmpj" "$sbj" 2> /dev/null; return 1; }
    fi

    # 添加trojan协议
    if [ -n "$trp" ]; then
        if [ -z "$port_tr" ] && [ ! -e "$SINGBOX_FOLDER_PATH/port_tr" ]; then
            rand_port port_tr
            echo "$port_tr" > "$SINGBOX_FOLDER_PATH/port_tr"
        elif [ -n "$port_tr" ]; then
            echo "$port_tr" > "$SINGBOX_FOLDER_PATH/port_tr"
        fi
        port_tr=$(cat "$SINGBOX_FOLDER_PATH/port_tr")
        yellow "Trojan-ws端口 (Argo本地使用, 自动随机)：$port_tr"
        debug_log " [调试] Trojan端口已写入文件：$SINGBOX_FOLDER_PATH/port_tr"

        sbj_jq_write "$tmpj" --arg port "$port_tr" --arg uuid "$uuid" '
            .inbounds += [{
                type: "trojan", tag: "trojan-ws-sb", listen: "::",
                listen_port: ($port | tonumber),
                users: [{password: $uuid}],
                transport: {type: "ws", path: "/\($uuid)-tr"}
            }]' "$sbj" && mv -f "$tmpj" "$sbj" 2> /dev/null || { red "❌ 写入 sb.json 失败（协议配置未完整写入）"; rm -f "$tmpj" "$sbj" 2> /dev/null; return 1; }
    fi

    # 添加vmess协议
    if [ -n "$vmp" ]; then
        if [ -z "$port_vm_ws" ] && [ ! -e "$SINGBOX_FOLDER_PATH/port_vm_ws" ]; then
            rand_port port_vm_ws
            echo "$port_vm_ws" > "$SINGBOX_FOLDER_PATH/port_vm_ws"
        elif [ -n "$port_vm_ws" ]; then
            echo "$port_vm_ws" > "$SINGBOX_FOLDER_PATH/port_vm_ws"
        fi
        port_vm_ws=$(cat "$SINGBOX_FOLDER_PATH/port_vm_ws")
        yellow "Vmess-ws端口 (Argo本地使用, 自动随机)：$port_vm_ws"
        debug_log " [调试] Vmess-ws端口已写入文件：$SINGBOX_FOLDER_PATH/port_vm_ws"

        sbj_jq_write "$tmpj" --arg port "$port_vm_ws" --arg uuid "$uuid" '
            .inbounds += [{
                type: "vmess", tag: "vmess-sb", listen: "::",
                listen_port: ($port | tonumber),
                users: [{uuid: $uuid, alterId: 0}],
                transport: {type: "ws", path: "/\($uuid)-vm"}
            }]' "$sbj" && mv -f "$tmpj" "$sbj" 2> /dev/null || { red "❌ 写入 sb.json 失败（协议配置未完整写入）"; rm -f "$tmpj" "$sbj" 2> /dev/null; return 1; }
    fi

    # 添加vless-ws协议（Argo 本地使用）
    if [ -n "$vlp" ]; then
        # ✅ 先回读已落盘端口（其它协议都有这一步，vless 漏了 → 每次覆盖安装都重新随机，端口一直变）
        if [ -z "$port_vl_ws" ] && [ -s "$SINGBOX_FOLDER_PATH/port_vl_ws" ]; then
            port_vl_ws="$(cat "$SINGBOX_FOLDER_PATH/port_vl_ws" 2> /dev/null | tr -d '\r\n')"
        fi
        if [ -z "$port_vl_ws" ] && [ ! -e "$SINGBOX_FOLDER_PATH/port_vl_ws" ] && [ ! -e "$SINGBOX_FOLDER_PATH/port_vm_ws" ]; then
            rand_port port_vl_ws
            echo "$port_vl_ws" > "$SINGBOX_FOLDER_PATH/port_vl_ws"
        elif [ -n "$port_vl_ws" ]; then
            echo "$port_vl_ws" > "$SINGBOX_FOLDER_PATH/port_vl_ws"
        elif [ -s "$SINGBOX_FOLDER_PATH/port_vm_ws" ] && [ -z "$vmp" ]; then
            # 兼容旧版单 Argo(vless) 场景复用 vmess 端口文件；
            # ⚠️ vmess 协议已启用时必须独立端口，否则 vless-ws-sb 与 vmess-sb 两个 inbound 端口冲突
            port_vl_ws=$(cat "$SINGBOX_FOLDER_PATH/port_vm_ws")
            echo "$port_vl_ws" > "$SINGBOX_FOLDER_PATH/port_vl_ws"
        fi
        # 兜底：以上分支都未命中（如旧 port_vm_ws 文件为空）时重新随机，避免端口为空导致 jq 失败
        if [ -z "$port_vl_ws" ]; then
            rand_port port_vl_ws
            echo "$port_vl_ws" > "$SINGBOX_FOLDER_PATH/port_vl_ws"
        fi
        # 多协议并存兜底：vless 端口不得与 vmess 相同（升级/复用历史可能残留同端口，rand_port 会避开已登记占用）
        if [ -n "$vmp" ] && [ -n "$port_vl_ws" ] && [ -n "$port_vm_ws" ] && [ "$port_vl_ws" = "$port_vm_ws" ]; then
            rand_port port_vl_ws
            echo "$port_vl_ws" > "$SINGBOX_FOLDER_PATH/port_vl_ws"
            yellow "  ↳ Vless 端口与 Vmess 端口冲突，已重新随机为 $port_vl_ws"
        fi
        port_vl_ws=$(cat "$SINGBOX_FOLDER_PATH/port_vl_ws")
        yellow "Vless-ws端口 (Argo本地使用, 自动随机)：$port_vl_ws"
        debug_log " [调试] Vless-ws端口已写入文件：$SINGBOX_FOLDER_PATH/port_vl_ws"

        sbj_jq_write "$tmpj" --arg port "$port_vl_ws" --arg uuid "$uuid" '
            .inbounds += [{
                type: "vless", tag: "vless-ws-sb", listen: "::",
                listen_port: ($port | tonumber),
                users: [{uuid: $uuid}],
                transport: {type: "ws", path: "/\($uuid)-vl"}
            }]' "$sbj" && mv -f "$tmpj" "$sbj" 2> /dev/null || { red "❌ 写入 sb.json 失败（协议配置未完整写入）"; rm -f "$tmpj" "$sbj" 2> /dev/null; return 1; }
    fi

    # ---------- Vmess/Vless/Trojan WS-CDN 回源：独立 CDN inbound（经 CDN 反代到 nginx，不复用 Argo inbound） ----------
    # ws_cdn 列表里每个协议建立独立 CDN ws inbound：独立端口文件 + CDN 专属路径（与 Argo 路径区分开）
    # 路径：/{uuid}-{p}-cdn ；端口文件：port_{p}_ws_cdn
    for _cdp in vmess vless trojan; do
        case "$_cdp" in
            vmess)  [ -n "$ws_vmp" ]  || continue ;;
            vless)  [ -n "$ws_vlp" ]  || continue ;;
            trojan) [ -n "$ws_trp" ]  || continue ;;
        esac
        _cdp_file="port_${_cdp}_ws_cdn"
        _cdp_port=""
        if [ -s "$SINGBOX_FOLDER_PATH/$_cdp_file" ]; then
            _cdp_port="$(cat "$SINGBOX_FOLDER_PATH/$_cdp_file")"
        else
            rand_port _cdp_port
            echo "$_cdp_port" > "$SINGBOX_FOLDER_PATH/$_cdp_file"
        fi
        case "$_cdp" in
            vmess)
                sbj_jq_write "$tmpj" --arg port "$_cdp_port" --arg uuid "$uuid" '
                    .inbounds += [{type:"vmess", tag:"vmess-ws-cdn-sb", listen:"::",
                      listen_port:($port|tonumber), users:[{uuid:$uuid, alterId:0}],
                      transport:{type:"ws", path:"/\($uuid)-vm-cdn"}}]' "$sbj" && mv -f "$tmpj" "$sbj" 2> /dev/null || { red "❌ 写入 sb.json 失败（协议配置未完整写入）"; rm -f "$tmpj" "$sbj" 2> /dev/null; return 1; } ;;
            vless)
                sbj_jq_write "$tmpj" --arg port "$_cdp_port" --arg uuid "$uuid" '
                    .inbounds += [{type:"vless", tag:"vless-ws-cdn-sb", listen:"::",
                      listen_port:($port|tonumber), users:[{uuid:$uuid}],
                      transport:{type:"ws", path:"/\($uuid)-vl-cdn"}}]' "$sbj" && mv -f "$tmpj" "$sbj" 2> /dev/null || { red "❌ 写入 sb.json 失败（协议配置未完整写入）"; rm -f "$tmpj" "$sbj" 2> /dev/null; return 1; } ;;
            trojan)
                sbj_jq_write "$tmpj" --arg port "$_cdp_port" --arg uuid "$uuid" '
                    .inbounds += [{type:"trojan", tag:"trojan-ws-cdn-sb", listen:"::",
                      listen_port:($port|tonumber), users:[{password:$uuid}],
                      transport:{type:"ws", path:"/\($uuid)-tr-cdn"}}]' "$sbj" && mv -f "$tmpj" "$sbj" 2> /dev/null || { red "❌ 写入 sb.json 失败（协议配置未完整写入）"; rm -f "$tmpj" "$sbj" 2> /dev/null; return 1; } ;;
        esac
        yellow "${_cdp}-WS-CDN回源端口(本地, 自动随机)：$_cdp_port"
    done
    unset _cdp _cdp_file _cdp_port

    # 添加vless-reality-vision协议
    if [ -n "$vlr" ]; then
        if [ -z "$port_vlr" ] && [ ! -e "$SINGBOX_FOLDER_PATH/port_vlr" ]; then
            rand_port port_vlr
            echo "$port_vlr" > "$SINGBOX_FOLDER_PATH/port_vlr"
        elif [ -n "$port_vlr" ]; then
            echo "$port_vlr" > "$SINGBOX_FOLDER_PATH/port_vlr"
        fi
        port_vlr=$(cat "$SINGBOX_FOLDER_PATH/port_vlr")
        yellow "VLESS-Reality-Vision端口：$port_vlr"
        debug_log " [调试] VLESS-Reality-Vision端口已写入文件：$SINGBOX_FOLDER_PATH/port_vlr"

        if [ ! -f "$SINGBOX_FOLDER_PATH/reality.key" ]; then
            if ! ( umask 077; "$SINGBOX_FOLDER_PATH/sing-box" generate reality-keypair > "$SINGBOX_FOLDER_PATH/reality.key" 2> /dev/null ) \
                || [ ! -s "$SINGBOX_FOLDER_PATH/reality.key" ]; then
                rm -f "$SINGBOX_FOLDER_PATH/reality.key" 2> /dev/null
                red "❌ 生成 Reality 密钥对失败，已中止安装"
                rm -f "$sbj" "$tmpj" 2> /dev/null
                return 1
            fi
            chmod 600 "$SINGBOX_FOLDER_PATH/reality.key" 2>/dev/null || true
        fi

        # ✅ Reality Keypair：只传私钥即可（自动算公钥/或复用文件），节点输出保持一致
        if ! init_reality_keypair; then
            red "❌ 初始化 Reality 密钥对失败，已中止安装"
            rm -f "$sbj" "$tmpj" 2> /dev/null
            return 1
        fi
        private_key="${reality_private}"
        short_id="$(get_short_id "$SINGBOX_FOLDER_PATH/short_id")"
        if [ -z "$short_id" ]; then
            red "❌ 生成 short_id 失败，已中止安装"
            rm -f "$sbj" "$tmpj" 2> /dev/null
            return 1
        fi

        sbj_jq_write "$tmpj" --arg port "$port_vlr" --arg uuid "$uuid" \
            --arg sni "$vl_sni" --arg sni_pt "$vl_sni_pt" \
            --arg priv_key "$private_key" --arg sid "$short_id" '
            .inbounds += [{
                type: "vless", tag: "vless-reality-vision-sb", listen: "::",
                listen_port: ($port | tonumber),
                users: [{uuid: $uuid, flow: "xtls-rprx-vision"}],
                tls: {
                    enabled: true,
                    server_name: $sni,
                    reality: {
                        enabled: true,
                        handshake: {server: $sni, server_port: ($sni_pt | tonumber)},
                        private_key: $priv_key,
                        short_id: [$sid]
                    }
                }
            }]' "$sbj" && mv -f "$tmpj" "$sbj" 2> /dev/null || { red "❌ 写入 sb.json 失败（协议配置未完整写入）"; rm -f "$tmpj" "$sbj" 2> /dev/null; return 1; }
    fi

    # 添加anytls协议
    if [ -n "$anyp" ]; then
        if [ -n "$port_any" ]; then
            echo "$port_any" > "$SINGBOX_FOLDER_PATH/port_any"
        elif [ -s "$SINGBOX_FOLDER_PATH/port_any" ]; then
            port_any=$(cat "$SINGBOX_FOLDER_PATH/port_any")
        else
            rand_port port_any
            echo "$port_any" > "$SINGBOX_FOLDER_PATH/port_any"
        fi

        # any_sni 也应该保持稳定：优先读取文件，不存在才使用新值
        if [ -s "$SINGBOX_FOLDER_PATH/any_sni" ]; then
            any_sni=$(cat "$SINGBOX_FOLDER_PATH/any_sni")
        else
            echo "$any_sni" > "$SINGBOX_FOLDER_PATH/any_sni"
        fi

        port_any=$(cat "$SINGBOX_FOLDER_PATH/port_any")
        yellow "AnyTLS端口：$port_any"
        debug_log " [调试] AnyTLS端口已写入文件：$SINGBOX_FOLDER_PATH/port_any"

        # 确保证书存在（如果 hy2/tuic 未启用，anytls 需要自己生成）
        if [ ! -s "$SINGBOX_FOLDER_PATH/cert.pem" ] || [ ! -s "$SINGBOX_FOLDER_PATH/private.key" ]; then
            gen_self_signed_cert "$SINGBOX_FOLDER_PATH/private.key" "$SINGBOX_FOLDER_PATH/cert.pem" "${CN_BING}" 36500 || {
                red "❌ 生成 AnyTLS 所需自签证书失败，已中止安装"
                rm -f "$sbj" "$tmpj" 2> /dev/null
                return 1
            }
        fi

        sbj_jq_write "$tmpj" --arg port "$port_any" --arg uuid "$uuid" \
            --arg sni "$any_sni" \
            --arg cert "$SINGBOX_FOLDER_PATH/cert.pem" --arg key "$SINGBOX_FOLDER_PATH/private.key" '
            .inbounds += [{
                 type: "anytls", tag: "anytls-sb", listen: "::",
                listen_port: ($port | tonumber),
                users: [{password: $uuid}],
                tls: {enabled: true, server_name: $sni, certificate_path: $cert, key_path: $key}
            }]' "$sbj" && mv -f "$tmpj" "$sbj" 2> /dev/null || { red "❌ 写入 sb.json 失败（协议配置未完整写入）"; rm -f "$tmpj" "$sbj" 2> /dev/null; return 1; }
    fi

    # 添加 socks5 协议
    if [ -n "$socksp" ]; then
        if [ -n "$port_socks5" ]; then
            echo "$port_socks5" > "$SINGBOX_FOLDER_PATH/port_socks5"
        elif [ -s "$SINGBOX_FOLDER_PATH/port_socks5" ]; then
            port_socks5=$(cat "$SINGBOX_FOLDER_PATH/port_socks5")
        else
            rand_port port_socks5
            echo "$port_socks5" > "$SINGBOX_FOLDER_PATH/port_socks5"
        fi

        init_socks5_credentials || { red "❌ 初始化 Socks5 凭据失败，已中止安装"; rm -f "$sbj" "$tmpj" 2> /dev/null; return 1; }
        init_socks5_whitelist || { red "❌ 初始化 Socks5 白名单配置失败，已中止安装"; rm -f "$sbj" "$tmpj" 2> /dev/null; return 1; }
        port_socks5=$(cat "$SINGBOX_FOLDER_PATH/port_socks5")
        yellow "Socks5端口：$port_socks5"
        debug_log " [调试] Socks5端口已写入文件：$SINGBOX_FOLDER_PATH/port_socks5"
        yellow "Socks5用户名：$socks5_username"
        yellow "Socks5密码：$socks5_password"
        local _wl_flag_val=""
        [ -s "$SINGBOX_FOLDER_PATH/socks5_wl_flag" ] && _wl_flag_val=$(cat "$SINGBOX_FOLDER_PATH/socks5_wl_flag" | tr -d '\r\n')
        if is_true "$_wl_flag_val"; then
            local _wl_ips=""
            [ -s "$SINGBOX_FOLDER_PATH/socks5_ips" ] && _wl_ips=$(cat "$SINGBOX_FOLDER_PATH/socks5_ips" | tr -d '\r\n')
            if [ -n "$_wl_ips" ]; then
                yellow "Socks5白名单：已开启(防火墙规则)（允许：${_wl_ips}）"
            else
                yellow "Socks5白名单：已开启（IP列表为空，等同于关闭）"
            fi
        else
            yellow "Socks5白名单：未开启（所有IP均可访问）"
        fi

        sbj_jq_write "$tmpj" --arg port "$port_socks5" \
            --arg user "$socks5_username" --arg pass "$socks5_password" '
            .inbounds += [{
                type: "socks", tag: "socks5-sb",  listen: "::",
                listen_port: ($port | tonumber),
                users: [{username: $user, password: $pass}]
            }]' "$sbj" && mv -f "$tmpj" "$sbj" 2> /dev/null || { red "❌ 写入 sb.json 失败（协议配置未完整写入）"; rm -f "$tmpj" "$sbj" 2> /dev/null; return 1; }
    fi

    rm -f "$tmpj" 2> /dev/null || true

    # 所有协议均写入 staging 成功后再统一原子替换正式 sb.json（校验 JSON + 收紧权限）
    if ! sbj_save "$sbj"; then
        rm -f "$sbj" "$tmpj" 2> /dev/null
        red "❌ 写入 sb.json 失败，已保留原配置"
        return 1
    fi

    # sb.json 内含全部协议口令，收紧权限
    chmod 600 "$SINGBOX_FOLDER_PATH/sb.json" 2>/dev/null || true

    # setup_warp_config   # 大陆外 VPS 不需要 WARP，注释掉
}
# Netflix/OpenAI/YouTube 走 WARP 解锁，其余直连
# ❗ setup_warp_config 已删除（调用点早已被注释掉，大陆外 VPS 不需要 WARP）。
#    sbbout() 里仍保留对旧 .warp_config 文件的读取逻辑，仅用于兼容历史安装，
#    该文件现在不会再被生成，因此这段分支实际不生效。

# 当前环境是否有可用的 memory cgroup 控制器。
# LXC/OpenVZ 容器里偶尔没有（cgroup v1 未挂 memory 子系统，或 v2 没委派），
# 这种情况下给 systemd 单元写 MemoryHigh/MemoryMax 会被拒（轻则告警、重则单元起不来），
# 所以只在控制器确实存在时才加这两行；GOMEMLIMIT 是 Go 自己的软上限，任何环境都生效。
has_memory_cgroup() {
    if [ -f /sys/fs/cgroup/cgroup.controllers ]; then
        grep -qw memory /sys/fs/cgroup/cgroup.controllers 2> /dev/null
    else
        [ -d /sys/fs/cgroup/memory ]
    fi
}

# ================== 小内存机器瘦身 ==================
# 128MB 的 LXC 小鸡上，systemd + sshd + cron 已经占掉一半内存，再叠加
# sing-box（多协议入站）+ cloudflared（Argo）+ 沙箱 nginx 就是超配。
# 这里只做「不减协议、不动 Argo」的两件事：
#   1) 限制 journald 的占用（默认按磁盘比例留，768MB 盘上能吃掉几十 MB，且常驻内存）
#   2) 停掉 apt 每日自动更新定时器（apt/dpkg/unattended-upgrades 峰值能吃 50MB+，
#      很多 128MB 机器就是凌晨这个窗口被 OOM 杀的）
# 只对 MemTotal < 256MB 生效，大机器完全不动；全部可逆（enable --now 即可恢复）。
low_mem_tune() {
    local _mem_kb="" _t=""
    _mem_kb=$(awk '/^MemTotal:/{print $2}' /proc/meminfo 2>/dev/null)
    [ -n "$_mem_kb" ] || return 0
    if [ "$_mem_kb" -ge 262144 ]; then
        debug_log "【调试】low_mem_tune：MemTotal=$(( _mem_kb / 1024 ))MB ≥ 256MB，跳过瘦身"
        return 0
    fi

    # Alpine/openrc 上没有 journald，也没有 apt 定时器，这两件事都不存在，直接跳过
    if ! command -v systemctl > /dev/null 2>&1 || [ ! -d /run/systemd/system ]; then
        debug_log "【调试】low_mem_tune：非 systemd 环境（Alpine/openrc），无需 journald/apt 瘦身"
        return 0
    fi

    green "🧠 检测到小内存机器（$(( _mem_kb / 1024 ))MB），执行轻量瘦身（不减少协议、不影响 Argo）"

    # journald：限制持久化与运行时占用（768MB 盘上尤其重要）
    if [ -d /etc/systemd/journald.conf.d ] || mkdir -p /etc/systemd/journald.conf.d 2> /dev/null; then
        if cat > /etc/systemd/journald.conf.d/99-sb-lowmem.conf << 'EOF'
[Journal]
SystemMaxUse=16M
RuntimeMaxUse=8M
EOF
        then
            systemctl restart systemd-journald > /dev/null 2>&1 || true
            green "  ✓ journald 上限已收紧（SystemMaxUse=16M）"
        else
            yellow "  ⚠ journald 配置写入失败（已跳过）"
        fi
    fi

    # apt 每日更新：小机器上跑一次 dpkg 就可能把 sing-box 顶进 OOM
    for _t in apt-daily.timer apt-daily-upgrade.timer unattended-upgrades.service; do
        if systemctl list-unit-files --no-legend "$_t" 2> /dev/null | grep -q "^${_t}"; then
            if systemctl disable --now "$_t" > /dev/null 2>&1; then
                green "  ✓ 已停用 ${_t}（需要时 systemctl enable --now $_t 恢复）"
            fi
        fi
    done
    return 0
}

# ================== 系统优化（调用 vps-tune）==================
# 设计取舍：
#   - 不在 sb 里重复实现内核调优：外链仓库更新后 sb 不用跟着发版；
#   - vps-tune.sh 自己识别 Alpine / Debian / Ubuntu 并调用对应后端
#     （tune-alpine.sh / tune-debian.sh），sb 只做「下载 + 校验 + 调用」；
#   - 默认不碰 sshd 登录策略（vps-tune 内部默认 --no-ssh），显式 --ssh 才放开；
#   - 下载失败回退本地缓存，缓存也没有就跳过，绝不阻断安装主流程；
#   - 先 bash -n 校验再执行，避免半截下载被执行。
is_tunable_os() {
    [ -f /etc/alpine-release ] && return 0
    if [ -r /etc/os-release ]; then
        grep -qiE '^(ID|ID_LIKE)=.*(debian|ubuntu)' /etc/os-release 2> /dev/null && return 0
    fi
    return 1
}

os_tune_fetch() {
    local _url="$OS_TUNE_URL" _tmp="${OS_TUNE_FILE}.tmp.$$" _api="$OS_TUNE_API" _u
    mkdir -p "$SINGBOX_FOLDER_PATH" 2> /dev/null
    # raw.githubusercontent 有 CDN 缓存，带时间戳绕开旧副本
    case "$_url" in
        *\?*) : ;;
        *) _url="$_url?ts=$(date +%s)" ;;
    esac
    rm -f "$_tmp" 2> /dev/null
    # API 优先：raw 的 CDN 会长期留旧副本（?ts= 也压不住），旧文件语法合法会被误判成下载成功
    if command -v curl > /dev/null 2>&1; then
        (curl -fsSL --connect-timeout "$SB_DL_CONNECT_TIMEOUT" -m "$SB_DL_MAX_TIME" \
            -H "Accept: application/vnd.github.raw" "$_api" -o "$_tmp" 2> /dev/null) || rm -f "$_tmp"
    fi
    # API 限流 / 403 / 被墙：直链 → 镜像逐个试（国内机器上 raw 常常整个不可达）
    if [ ! -s "$_tmp" ] || ! grep -q 'vps-tune' "$_tmp" 2> /dev/null || ! bash -n "$_tmp" 2> /dev/null; then
        rm -f "$_tmp" 2> /dev/null
        dl_url_candidates "$_url" > "$_tmp.cand" 2> /dev/null
        while IFS= read -r _u; do
            [ -n "$_u" ] || continue
            if dl_fetch_url "$_u" "$_tmp" \
                && grep -q 'vps-tune' "$_tmp" 2> /dev/null && bash -n "$_tmp" 2> /dev/null; then
                break
            fi
            rm -f "$_tmp" 2> /dev/null
        done < "$_tmp.cand"
        rm -f "$_tmp.cand" 2> /dev/null
    fi
    # 先确认是本脚本（防 404 页面），再 bash -n 校验，通过才原子落盘
    if [ -s "$_tmp" ] && grep -q 'vps-tune' "$_tmp" 2> /dev/null && bash -n "$_tmp" 2> /dev/null; then
        if mv -f "$_tmp" "$OS_TUNE_FILE" 2> /dev/null; then
            chmod +x "$OS_TUNE_FILE" 2> /dev/null || true
            return 0
        fi
        rm -f "$_tmp" 2> /dev/null
        return 1
    fi
    rm -f "$_tmp" 2> /dev/null
    return 1
}

# 用法：os_tune [run|dry-run] [--ssh] [其它透传参数]
os_tune() {
    local _mode="run" _allow_ssh=0 _arg _final _rc
    _final="$OS_TUNE_ARGS"

    for _arg in "$@"; do
        case "$_arg" in
            run) _mode="run" ;;
            dry | dry-run | --dry-run) _mode="dry-run" ;;
            --ssh) _allow_ssh=1 ;;
            *) _final="$_final $_arg" ;;
        esac
    done

    if ! is_tunable_os; then
        yellow "当前系统不在 vps-tune 支持范围（Alpine / Debian / Ubuntu），跳过系统优化"
        return 0
    fi

    echo
    green "🧰 系统优化（jyucoeng/vps-tune）"
    if os_tune_fetch; then
        green "  ✓ 已获取最新脚本"
    elif [ -s "$OS_TUNE_FILE" ]; then
        yellow "  ! 下载失败，改用本地缓存副本（可能是旧版）"
    else
        red "  ✗ 下载 vps-tune.sh 失败且无本地缓存，跳过"
        return 1
    fi

    # 环境变量里显式写了 --ssh 也算允许（并从透传参数里摘掉，避免重复传）
    case " $_final " in
        *" --ssh "*)
            _allow_ssh=1
            _final=$(printf '%s' "$_final" | sed 's/--ssh//g; s/  */ /g; s/^ //; s/ $//')
            ;;
    esac
    if [ "$_allow_ssh" = "1" ]; then
        yellow "  ⚠️ 已显式允许处理 sshd（会确保 PasswordAuthentication/PermitRootLogin=yes）"
        _final="$_final --ssh"
    fi
    if [ "$_mode" = "dry-run" ]; then
        _final="$_final --dry-run"
    else
        _final="$_final --apply"
    fi

    debug_log "【调试】执行：bash $OS_TUNE_FILE$_final"
    # shellcheck disable=SC2086
    bash "$OS_TUNE_FILE" $_final
    _rc=$?
    if [ "$_rc" = "0" ]; then
        green "  ✓ 系统优化完成"
    else
        yellow "  ! 系统优化返回码 ${_rc}（非致命，继续）"
    fi
    return "$_rc"
}
# 系统优化子菜单（主菜单 [14] / sb opt menu）
os_tune_menu() {
    local _ch
    if ! is_tunable_os; then
        yellow "当前系统不在 vps-tune 支持范围（Alpine / Debian / Ubuntu）"
        return 1
    fi
    while true; do
        echo ""
        green "  🧰 系统优化（jyucoeng/vps-tune，自动识别 Alpine / Debian / Ubuntu）"
        echo ""
        green "    [1] 立即优化（默认，不改 SSH 登录策略）"
        green "    [2] 优化 + 升级系统包（apk / apt）"
        echo ""
        purple "    [0] 返回"
        echo ""
        reading "  请输入选项: " _ch
        case "$_ch" in
            0|q|Q) return 0 ;;
            1) os_tune run; menu_pause ;;
            2) os_tune run --upgrade; menu_pause ;;
            *) yellow "无效选项"; sleep 1 ;;
        esac
    done
}

# ================== 系统优化函数 结束 ==================

# ================== 日志轮转 ==================
# sing-box / cloudflared 的日志都是追加写入且没有上限：info 级别下 100M 级的 LXC 小鸡
# 一天能写 20M 左右，几百 M 的根分区跑久了会被写满，进而拖垮 nginx / cloudflared。
# 沙箱 nginx 的 access.log 同理：每次订阅拉取、每条 CDN 回源 ws 连接、以及公网扫描
# 都会追加一行，长期不轮转也能堆到上百 M。
# 这里生成一个独立的轮转脚本，用每小时一次的 cron 调用：
#   - 单文件超过自己的阈值就轮转一次，只保留 1 份历史（.1），两档分开：
#     * argo.log → LOG_ROTATE_ARGO_KB（默认 1 MB）：只有它需要「整文件 grep 最新域名」
#       (argo_pick_domain 与看门狗的跟随逻辑)，1 MB 时单次扫描 5~10ms，对 2 分钟一轮的
#       看门狗等于无成本；没降到 256 KB 是因为 .1 只留一份，cloudflared 每次启动（含重试）
#       都写日志，256 KB 十几次就翻篇，真出问题时要看的上一轮隧道记录就没了。
#     * sing-box / 守护进程 / 沙箱 nginx 日志 → LOG_ROTATE_SIZE_KB（默认 10 MB）：这些只被
#       tail -f 和菜单偶尔看，没有整文件扫描需求，压小只会更早丢掉崩溃现场。
#   - 用「复制 + 清空」而不是 mv：sing-box 与 nginx 都以 O_APPEND 打开日志文件，mv 之后
#     进程仍持有旧 inode，新日志会继续写进已改名的文件（看起来像日志丢失）；清空同一个
#     inode 才能让后续写入落回原文件名（nginx 因此也不需要额外的 USR1 reopen）。
LOG_ROTATE_SIZE_KB="${LOG_ROTATE_SIZE_KB:-10240}"   # sing-box / 守护进程 / nginx 日志
LOG_ROTATE_ARGO_KB="${LOG_ROTATE_ARGO_KB:-1024}"    # 只给 argo.log（整文件 grep 最新域名）
LOG_ROTATE_SCRIPT="$SINGBOX_FOLDER_PATH/singbox-log-rotate.sh"
# 服务看门狗：cron 每 2 分钟跑一次，把「异常退出后没被拉起来」的服务补起来
WATCHDOG_SCRIPT="$SINGBOX_FOLDER_PATH/singbox-watchdog.sh"
# 应用 / 守护进程日志（logs/）
LOG_ROTATE_ARGO_FILES="argo.log"
LOG_ROTATE_FILES="singbox.log supervise-singbox.log supervise-argo.log stop_reason.log watchdog.log argo-regen.log"
# 沙箱 nginx 日志（nginx/logs/）
SB_NGINX_LOGS_DIR="$SB_NGINX_DIR/logs"
LOG_ROTATE_NGINX_FILES="access.log error.log"

# 服务重启/重装前保留上一轮日志（崩溃现场）。
# 之前各启动点直接 `: > log` 或 `> log`，一重启就把「为什么停」的唯一证据抹掉；
# 这里统一改成「先 cp -p 成 .prev（只留 1 份），再以 >> 追加」。
# 注意：.prev 不参与轮转也不进菜单首屏，仅在需要时手动 cat。
log_keep_prev() {
    local _f="$1" _sz
    [ -n "$_f" ] || return 0
    [ -s "$_f" ] || return 0
    _sz=$(wc -c < "$_f" 2> /dev/null || echo 0)
    [ "${_sz:-0}" -ge 1024 ] || return 0
    cp -p "$_f" "$_f.prev" 2> /dev/null || true
}

# 取临时 Argo 域名：argo_domain 文件优先，但文件里是 trycloudflare 域名、而 argo.log 最后一条更新时
# 以日志为准（argo.log 追加有序，最后一条即最近一次启动的隧道）→ 文件被写成旧域名时不会一直挂在死域名上。
argo_pick_domain() {
    local _fd="" _ld=""
    _fd="$(tr -d '\r\n' < "$SINGBOX_FOLDER_PATH/argo_domain" 2> /dev/null)"
    # API 请求地址不是隧道域名：旧版本失败时可能误把它写进 argo_domain，读取时直接忽略
    case "$_fd" in api.trycloudflare.com) _fd="" ;; esac
    if [ ! -s "$LOGS_DIR/argo.log" ]; then
        printf '%s' "$_fd"
        return 0
    fi
    _ld="$(grep -aoE '[a-zA-Z0-9.-]+\.trycloudflare\.com' "$LOGS_DIR/argo.log" 2> /dev/null | grep -av '^api\.trycloudflare\.com$' | tail -n1)"
    case "$_fd" in
        *.trycloudflare.com)
            if [ -n "$_ld" ] && [ "$_ld" != "$_fd" ]; then printf '%s' "$_ld"; return 0; fi
            ;;
        "")
            if [ -n "$_ld" ]; then printf '%s' "$_ld"; return 0; fi
            ;;
    esac
    printf '%s' "$_fd"
}

# 生成轮转脚本（幂等，每次安装覆盖）
gen_log_rotate_script() {
    mkdir -p "$LOGS_DIR" 2> /dev/null || return 1
    local _t="${LOG_ROTATE_SCRIPT}.tmp.$$"
    cat > "$_t" << EOF || { rm -f "$_t" 2> /dev/null; return 1; }
#!/bin/sh
# 由 $SB_SCRIPT_NAME 自动生成：日志轮转（copy-truncate，只保留 1 份历史），请勿手改
# rotate-ver: $VERSION
LIMIT_KB=$LOG_ROTATE_SIZE_KB        # sing-box / 守护进程 / 沙箱 nginx
ARGO_LIMIT_KB=$LOG_ROTATE_ARGO_KB    # argo.log 单独一档

rotate_dir() {
    # 全部加 _rd_ 前缀：这个脚本被 . 或 source 时，裸 dir/p/f 会覆盖调用方的同名变量
    _rd_dir="\$1"; _rd_lim="\$2"; shift 2
    for _rd_f in "\$@"; do
        _rd_p="\$_rd_dir/\$_rd_f"
        [ -f "\$_rd_p" ] || continue
        _rd_kb=\$(( \$(wc -c < "\$_rd_p" 2>/dev/null || echo 0) / 1024 ))
        [ "\$_rd_kb" -ge "\$_rd_lim" ] || continue
        cp -p "\$_rd_p" "\$_rd_p.1" 2>/dev/null || continue
        : > "\$_rd_p" 2>/dev/null || true
    done
}

# argo.log：阈值更小（整文件 grep 最新域名那两处只扫它）
rotate_dir "$LOGS_DIR" "\$ARGO_LIMIT_KB" $LOG_ROTATE_ARGO_FILES
# sing-box / 守护进程日志
rotate_dir "$LOGS_DIR" "\$LIMIT_KB" $LOG_ROTATE_FILES
# 沙箱 nginx 日志
rotate_dir "$SB_NGINX_LOGS_DIR" "\$LIMIT_KB" $LOG_ROTATE_NGINX_FILES
EOF
    chmod +x "$_t" 2> /dev/null || true
    if ! mv -f "$_t" "$LOG_ROTATE_SCRIPT" 2> /dev/null; then
        rm -f "$_t" 2> /dev/null
        return 1
    fi
    return 0
}

# cron 守护进程是否在跑（Debian 叫 cron，RHEL/Alpine 叫 crond）
cron_running() {
    # ⚠️ 不能用 pgrep -x：busybox（Alpine）的 -x 是「整条命令行精确匹配」，
    #    crond 的 cmdline 是 `/usr/sbin/crond -c /etc/crontabs -f`，永远匹配不到
    #    （实测：服务明明在跑，却提示「cron 守护进程没在运行」）。
    if [ -n "$(pids_by_comm cron)" ] || [ -n "$(pids_by_comm crond)" ]; then
        return 0
    fi
    # 兜底：/proc 不可用时按 ps 输出匹配
    ps -ef 2> /dev/null | grep -qE '[c]ron(d)?( |$)' && return 0
    ps 2> /dev/null | grep -qE '[c]ron(d)?( |$)' && return 0
    return 1
}

# 确保 cron 守护进程在跑：依赖阶段已补装 cron 包，但容器里装完通常不会自动启动。
# 起不来就返回 1，调用方退回“手动安排”的提示，不影响主流程。
ensure_cron_daemon() {
    command -v crontab > /dev/null 2>&1 || return 1
    if cron_running; then
        return 0
    fi

    # systemd（Debian/Ubuntu/RHEL 等）
    if command -v systemctl > /dev/null 2>&1 && [ -d /run/systemd/system ]; then
        systemctl enable --now cron > /dev/null 2>&1 \
            || systemctl enable --now crond > /dev/null 2>&1 || true
    fi

    # openrc（Alpine：busybox 的 crond，或单独装的 dcron）
    if ! cron_running \
        && command -v rc-update > /dev/null 2>&1 \
        && command -v rc-service > /dev/null 2>&1; then
        rc-update add crond default > /dev/null 2>&1 || true
        rc-service crond start > /dev/null 2>&1 \
            || {
                rc-update add dcron default > /dev/null 2>&1 || true
                rc-service dcron start > /dev/null 2>&1 || true
            }
    fi

    # sysvinit / 没有 systemd 的 Debian 容器
    if ! cron_running && command -v service > /dev/null 2>&1; then
        service cron start > /dev/null 2>&1 \
            || service crond start > /dev/null 2>&1 || true
        if command -v update-rc.d > /dev/null 2>&1; then
            update-rc.d cron defaults > /dev/null 2>&1 || true
        fi
    fi

    # 没有任何 init 的容器：直接拉起守护进程（Debian 的 cron 会自己 daemonize）
    if ! cron_running; then
        if command -v cron > /dev/null 2>&1; then
            cron > /dev/null 2>&1 || true
        elif command -v crond > /dev/null 2>&1; then
            crond -b > /dev/null 2>&1 || true
        fi
    fi

    sleep 1
    cron_running
}

# 读取当前 crontab 到指定文件；仅「确实没有 crontab」时视为空。
# 其它失败（权限/服务异常/命令报错）返回 1，调用方不得用空文件覆盖用户原有 crontab。
crontab_dump_to() {
    local _dest="$1" _err="" _rc=0
    _err="$(crontab -l 2>&1 > "$_dest")"
    _rc=$?
    if [ "$_rc" -eq 0 ]; then
        return 0
    fi
    # 兼容不同 crontab 实现的「用户还没有 crontab」文案：
    #   Debian/cron:  no crontab for root
    #   BusyBox(Alpine): crontab: can't open 'root': No such file or directory
    # 不能把其它 can't open（如权限不足）也当成空 crontab，否则会覆盖用户原有任务。
    case "$_err" in
        *"no crontab for"* | *"no crontab"* | *"can't open"*"No such file or directory"*)
            : > "$_dest" 2> /dev/null || return 1
            return 0
            ;;
    esac
    printf '%s\n' "${_err:-未知错误}" >&2
    return 1
}

# 安装每小时轮转的 cron（已存在则替换，避免重复堆积）
install_log_rotate() {
    gen_log_rotate_script || {
        yellow "⚠ 生成日志轮转脚本失败，保留原有脚本，日志轮转未更新"
        return 1
    }

    # 依赖阶段已经补装 cron 包；这里把守护进程拉起来（容器里装完通常不会自动启动）
    ensure_cron_daemon > /dev/null 2>&1 || true

    if ! command -v crontab > /dev/null 2>&1; then
        yellow "⚠ 未检测到 crontab（自动安装也失败），已生成轮转脚本 ${LOG_ROTATE_SCRIPT}，需自行安排定时执行"
        return 0
    fi
    local ct_tmp
    if ! ct_tmp="$(_sb_mktemp_file crontab)"; then
        yellow "⚠ 无法创建安全的临时文件，为避免覆盖已有定时任务未改动 crontab；日志轮转未更新"
        return 1
    fi
    if ! crontab_dump_to "$ct_tmp" 2> /dev/null; then
        yellow "⚠ 读取现有 crontab 失败，为避免覆盖已有定时任务未改动 crontab；日志轮转未更新（可手动执行 ${LOG_ROTATE_SCRIPT}）"
        rm -f "$ct_tmp"
        return 1
    fi
    if ! sed -i '/singbox-log-rotate/d' "$ct_tmp" 2> /dev/null \
        || ! echo "17 * * * * $LOG_ROTATE_SCRIPT >/dev/null 2>&1" >> "$ct_tmp" 2> /dev/null; then
        yellow "⚠ 更新 crontab 临时文件失败，未改动 crontab；日志轮转未更新"
        rm -f "$ct_tmp"
        return 1
    fi
    if crontab "$ct_tmp" > /dev/null 2>&1; then
        debug_print green "✅ 已开启日志轮转（每小时检查：argo.log > $((LOG_ROTATE_ARGO_KB / 1024))MB、其它日志 > $((LOG_ROTATE_SIZE_KB / 1024))MB 时轮转）"
        if ! cron_running; then
            yellow "⚠ crontab 已写入，但 cron 守护进程没在运行；重启后请检查 cron 是否自启"
        fi
        rm -f "$ct_tmp"
        return 0
    else
        yellow "⚠ 写入 crontab 失败，日志轮转未生效（可手动执行 ${LOG_ROTATE_SCRIPT}）"
        rm -f "$ct_tmp"
        return 1
    fi
}

# ================== 服务看门狗 ==================
# 起因：128MB 机器上 OOM 杀掉进程是可以接受的，但「杀了之后自己回不来」不行。
# systemd 的 Restart=always 在两种情况下会放弃：
#   1) 撞到默认的 StartLimitBurst=5 / StartLimitIntervalSec=10s（短时间内反复重启）；
#   2) 单元因为别的原因进入 failed，之后没有任何东西再去动它。
# 另外沙箱 nginx 完全不在 systemd 里，被杀了就永远躺那儿，只有用户重跑脚本才会起来。
#
# 所以这里放一个极轻量的看门狗（cron 每 2 分钟，纯 POSIX sh，busybox ash 也能跑）：
#   - systemd 用 systemctl，Alpine/OpenRC 用 rc-service（注意 OpenRC 下 sb 叫 sing-box）
#   - 只处理「异常退出」：systemd 的 failed、openrc 的 crashed、nginx 的 pid 文件还在但进程没了
#   - 用户主动 systemctl stop / rc-service stop / 菜单里停 nginx 的，一律不动
#   - 顺带 StartLimitIntervalSec=0 已经写进 sb/argo 的 unit，正常情况下 systemd 自己会无限重试，
#     看门狗只是最后一道保险
gen_watchdog_script() {
    mkdir -p "$LOGS_DIR" 2> /dev/null || return 1
    local _wd_ha=""
    _wd_ha="$(argo_ha_flag)"
    local _t="${WATCHDOG_SCRIPT}.tmp.$$"
    cat > "$_t" << EOF || { rm -f "$_t" 2> /dev/null; return 1; }
#!/bin/sh
# 由 $SB_SCRIPT_NAME 自动生成：服务看门狗（cron 每 2 分钟一次），请勿手改
# watchdog-ver: $VERSION
LOG="$LOGS_DIR/watchdog.log"
NGINX_DIR="$SB_NGINX_DIR"
NGINX_BIN="$SB_NGINX_BIN"
NGINX_PID="$SB_NGINX_PID"

# 看门狗自己的日志超过 128KB 直接清空（它只记「什么时候拉起了谁」）
if [ -f "\$LOG" ]; then
    _sz=\$(wc -c < "\$LOG" 2>/dev/null || echo 0)
    if [ "\${_sz:-0}" -gt 131072 ]; then
        cp -p "\$LOG" "\$LOG.1" 2>/dev/null || true
        : > "\$LOG" 2>/dev/null || true
    fi
fi

say() { echo "\$(date '+%F %T') \$*" >> "\$LOG" 2>/dev/null; }

# 定位临时隧道进程：优先 pid 文件（新安装会写 logs/argo.pid），没有就按 /proc 精确查找。
# 不能用 pgrep -f "cloudflared tunnel --url"：管理员任意一条命令行里含这串（例如
# ssh root@host 'pkill -f "cloudflared tunnel --url"'）都会被误匹配，误判「隧道在跑」；
# 也不依赖 busybox/GNU 语义不一致的 pgrep -x。
_argo_pid() {
    _p=""
    _bin="$SINGBOX_FOLDER_PATH/cloudflared"
    _bin_real=\$(readlink -f "\$_bin" 2>/dev/null || printf '%s' "\$_bin")
    [ -n "\$_bin_real" ] || _bin_real="\$_bin"
    _exe=""
    if [ -s "$LOGS_DIR/argo.pid" ]; then
        _p=\$(tr -dc '0-9' < "$LOGS_DIR/argo.pid" 2>/dev/null)
    fi
    if [ -n "\$_p" ]; then
        if ! kill -0 "\$_p" 2>/dev/null || [ ! -r "/proc/\$_p/cmdline" ] \\
            || [ "\$(cat "/proc/\$_p/comm" 2>/dev/null)" != "cloudflared" ]; then
            _p=""
        else
            _exe=\$(readlink "/proc/\$_p/exe" 2>/dev/null)
            case "\$_exe" in
                "\$_bin" | "\$_bin (deleted)" | "\$_bin_real" | "\$_bin_real (deleted)") : ;;
                *) _p="" ;;
            esac
        fi
    fi
    if [ -n "\$_p" ]; then
        _c=\$(tr '\0' ' ' < "/proc/\$_p/cmdline" 2>/dev/null)
        case "\$_c" in
            *"tunnel --url"*) : ;;
            *) _p="" ;;
        esac
    fi
    if [ -z "\$_p" ]; then
        for _q in /proc/[0-9]*; do
            _q=\${_q#/proc/}
            [ "\$(cat "/proc/\$_q/comm" 2>/dev/null)" = "cloudflared" ] || continue
            [ -r "/proc/\$_q/cmdline" ] || continue
            _exe=\$(readlink "/proc/\$_q/exe" 2>/dev/null)
            case "\$_exe" in
                "\$_bin" | "\$_bin (deleted)" | "\$_bin_real" | "\$_bin_real (deleted)") : ;;
                *) continue ;;
            esac
            _c=\$(tr '\0' ' ' < "/proc/\$_q/cmdline" 2>/dev/null)
            case "\$_c" in
                *"tunnel --url"*) _p="\$_q"; break ;;
            esac
        done
        [ -n "\$_p" ] && printf '%s\n' "\$_p" > "$LOGS_DIR/argo.pid" 2>/dev/null
    fi
    printf '%s' "\$_p"
}

# 查找本项目沙箱 nginx master pid（只认 exe 精确路径，防 pid 复用误判）
_ngx_master_pid() {
    for _ngp in /proc/[0-9]*; do
        _ngp=\${_ngp#/proc/}
        [ -n "\$_ngp" ] || continue
        _nge=\$(readlink "/proc/\$_ngp/exe" 2>/dev/null) || continue
        case "\$_nge" in
            "\$NGINX_BIN" | "\$NGINX_BIN (deleted)") ;;
            *) continue ;;
        esac
        _ngc=\$(tr '\0' ' ' < "/proc/\$_ngp/cmdline" 2>/dev/null)
        case "\$_ngc" in
            *"master process"*) printf '%s' "\$_ngp"; return 0 ;;
        esac
    done
    return 1
}

# systemd：只有 failed 才动手。inactive 是「手动停的」，不碰
ensure_systemd() {
    _u="\$1"
    systemctl is-enabled --quiet "\$_u" 2>/dev/null || return 0
    [ "\$(systemctl is-failed "\$_u" 2>/dev/null)" = "failed" ] || return 0
    systemctl reset-failed "\$_u" >/dev/null 2>&1
    systemctl start "\$_u" >/dev/null 2>&1
    say "systemd: \$_u 处于 failed，已 reset-failed 并重新启动"
}

# openrc（Alpine）：crashed 才动手；sb-nginx 没有 crashed 状态，改用「pid 残留但进程不在」判异常退出。
#   注意服务名和 systemd 不一样：sb 在 openrc 下叫 sing-box（/etc/init.d/sing-box）
#   「是否开机自启」用 runlevel 里的软链判断，等价于 systemd 的 is-enabled
ensure_openrc() {
    _u="\$1"
    [ -e "/etc/runlevels/default/\$_u" ] || return 0
    _st="\$(rc-service "\$_u" status 2>&1)"
    case "\$_st" in
        *crashed*) : ;;
        *)
            # 手动 stop 会删 pid 文件；异常退出（OOM/kill）会留下失效 pid 文件
            if [ "\$_u" = "${SB_NGINX_SVC}" ]; then
                _npid=""
                [ -s "\$NGINX_PID" ] && _npid="\$(cat "\$NGINX_PID" 2>/dev/null | tr -d ' \r\n')"
                _nalive=0
                if [ -n "\$_npid" ] && kill -0 "\$_npid" 2>/dev/null; then
                    # pid 可能被系统复用给别的进程：必须核对 exe 是沙箱 nginx 才算活着
                    _nexe="\$(readlink "/proc/\$_npid/exe" 2>/dev/null)"
                    case "\$_nexe" in
                        "\$NGINX_BIN" | "\$NGINX_BIN (deleted)") _nalive=1 ;;
                    esac
                fi
                if [ "\$_nalive" = "0" ]; then
                    # 只是 pid 文件缺失/失效、但本项目 master 仍在：写回真实 pid，避免重复启动
                    _nm="\$(_ngx_master_pid)"
                    if [ -n "\$_nm" ]; then
                        printf '%s\n' "\$_nm" > "\$NGINX_PID" 2>/dev/null
                    elif [ -s "\$NGINX_PID" ]; then
                        # pid 文件残留但进程已不在（OOM/SIGKILL 等异常退出）→ 拉起
                        rm -f "\$NGINX_PID" 2>/dev/null
                        rc-service "\$_u" start >/dev/null 2>&1
                        say "openrc: \$_u 异常退出（pid 残留），已重新启动"
                    fi
                fi
            fi
            return 0
            ;;
    esac
    rc-service "\$_u" start >/dev/null 2>&1
    say "openrc: \$_u 处于 crashed，已重新启动"
}

if [ -d /run/systemd/system ] && command -v systemctl >/dev/null 2>&1; then
    ensure_systemd sb
    ensure_systemd argo
    # sb-nginx 是 Restart=always + StartLimitBurst=5/300s：5 次起不来会停在 failed，
    # 而它一旦 failed 就再没人管（脚本其它地方只在「手动点菜单」时才 reset-failed）
    ensure_systemd ${SB_NGINX_SVC}
elif command -v rc-service >/dev/null 2>&1; then
    # Alpine/openrc：sb 的服务名是 sing-box
    ensure_openrc sing-box
    ensure_openrc argo
    ensure_openrc ${SB_NGINX_SVC}
fi

# 沙箱 nginx：若已交由 systemd/openrc 托管，重启交给服务管理器，看门狗不插手
#   （两边都拉会撞端口，第二个 bind 失败，只是脏日志）
_ngx_managed=0
[ -f "/etc/systemd/system/$SB_NGINX_SVC.service" ] && _ngx_managed=1
[ -f "/etc/init.d/$SB_NGINX_SVC" ] && _ngx_managed=1

# 未托管时（老安装 / 无 systemd 环境）：靠 pid 文件判断
#   有 pid 文件但进程没了 = 被 OOM 杀了，重启
#   没有 pid 文件 = 先按 exe 认领一遍再下结论：openrc 的 supervise-daemon 起失败退出时
#     会把共享的 pid 文件删掉，而真正在服务的进程还活着；认领到就写回 pid，别让状态永久错位。
if [ "\$_ngx_managed" = "0" ] && [ -x "\$NGINX_BIN" ]; then
    if [ ! -f "\$NGINX_PID" ]; then
        _m=""
        for _q in /proc/[0-9]*; do
            _q=\${_q#/proc/}
            [ -n "\$_q" ] || continue
            _e=\$(readlink "/proc/\$_q/exe" 2>/dev/null) || continue
            case "\$_e" in "\$NGINX_BIN"*) ;; *) continue ;; esac
            _c=\$(tr '\0' ' ' < "/proc/\$_q/cmdline" 2>/dev/null)
            case "\$_c" in *"master process"*) _m=\$_q; break ;; esac
        done
        if [ -n "\$_m" ]; then
            printf '%s\n' "\$_m" > "\$NGINX_PID" 2>/dev/null && chmod 600 "\$NGINX_PID" 2>/dev/null
            say "nginx: pid 文件丢失但进程在跑（pid=\${_m}），已写回 pid 文件"
        fi
    else
        _pid=\$(cat "\$NGINX_PID" 2>/dev/null | tr -d ' \r\n')
        _alive=0
        if [ -n "\$_pid" ] && kill -0 "\$_pid" 2>/dev/null; then
            _alive=1
            # pid 可能被系统复用给别的进程：只认 exe 为本脚本沙箱 nginx 的进程
            # （不能只看 comm=nginx：复用给系统/宝塔 nginx 时会误判「沙箱 nginx 还活着」）
            _pex=\$(readlink "/proc/\$_pid/exe" 2>/dev/null)
            if [ -n "\$_pex" ]; then
                case "\$_pex" in
                    "\$NGINX_BIN" | "\$NGINX_BIN (deleted)") ;;
                    *) _alive=0 ;;
                esac
            elif [ -r "/proc/\$_pid/comm" ] && ! grep -qi nginx "/proc/\$_pid/comm" 2>/dev/null; then
                _alive=0
            fi
        fi
        if [ "\$_alive" = "0" ]; then
            # pid 文件里的 pid 可能已被系统复用；先找是否已有本项目 master 在跑，
            # 有就写回真实 pid，避免每 2 分钟重复拉起第二个 nginx 抢端口
            _m="\$(_ngx_master_pid)"
            if [ -n "\$_m" ]; then
                printf '%s\n' "\$_m" > "\$NGINX_PID" 2>/dev/null && chmod 600 "\$NGINX_PID" 2>/dev/null
                say "nginx: pid 文件失效但进程仍在（pid=\${_m}），已写回 pid 文件"
            else
                rm -f "\$NGINX_PID" 2>/dev/null
                "\$NGINX_BIN" -p "\$NGINX_DIR/" -c conf/nginx.conf >/dev/null 2>&1
                say "nginx: pid 文件存在但进程已消失，已重新启动"
            fi
        fi
    fi
fi

# ---------- 临时 argo 隧道：自启 + 域名跟随 ----------
# 临时隧道（trycloudflare）每次启动都会换一个域名，旧域名永久失效，重启后
# 光把进程拉起来没用，jh.txt 里的 argo 节点已经指向死域名了，必须重新生成
# 节点并重新上报。固定隧道由 argo.service 托管、域名不变，这里完全不碰。
#
# 3.2.79 修掉三处叠加缺陷（老实现换域名后永远不跟随）：
#   1) 取域名用 head -1 → 拿到 argo.log 里最老的那条（日志只追加、10MB 才轮转），
#      必须 tail -n1；老实现还会把 argo_domain 写回更老的死域名；
#   2) 等域名用「整个日志文件里有没有域名」判断 → 历史域名第一次就命中、while 空转 0 秒
#      就去取域名，必须只认本次拉起之后新增的字节（offset）；
#   3) 域名打印出来 ≠ 隧道已注册完成，直接切换会有一小段全站 5xx，切换前先探活。
#      探活只判「有没有 HTTP 响应」（000 才算失败）：关闭订阅时 /sub/<uuid> 是 404、
#      nginx 抖动是 502，用 200 卡死后会永久不切换，比原缺陷更难查。
# 另外：抢锁目录 5 分钟自动老化（sb-cmd sub 被 kill 时 rmdir 不执行会永久卡死）；
# 进程探测走 pid 文件 + /proc（原来的 pgrep -f 会被管理员命令行误匹配，导致漏拉隧道）。
if [ -s "$SINGBOX_FOLDER_PATH/argoport" ] \
    && { [ -s "$SINGBOX_FOLDER_PATH/argo" ] || [ -s "$SINGBOX_FOLDER_PATH/vlvm" ]; } \
    && [ ! -s "$SINGBOX_FOLDER_PATH/tunnel.yml" ] \
    && [ ! -s "$SINGBOX_FOLDER_PATH/sbargotoken" ]; then
    _adom=\$(cat "$SINGBOX_FOLDER_PATH/argo_domain" 2>/dev/null | tr -d '\r\n')
    case "\$_adom" in
        "" | *.trycloudflare.com) _atmp=1 ;;
        *) _atmp=0 ;;
    esac
    if [ "\$_atmp" = "1" ]; then
        # 进程存在时从日志开头取最新域名（等价整份日志）；拉起新进程时只认启动后的增量
        _aoff=0
        _apid=\$(_argo_pid)
        if [ -z "\$_apid" ]; then
            _aport=\$(cat "$SINGBOX_FOLDER_PATH/argoport" 2>/dev/null | tr -d '\r\n')
            [ -n "\$_aport" ] || _aport=8001
            # 记录拉起前的日志长度：等待时只看 offset 之后的增量，否则历史域名会让循环立刻 break
            _aoff=0
            [ -s "$LOGS_DIR/argo.log" ] && _aoff=\$(wc -c < "$LOGS_DIR/argo.log" 2>/dev/null)
            case "\$_aoff" in '' | *[!0-9]*) _aoff=0 ;; esac
            nohup "$SINGBOX_FOLDER_PATH/cloudflared" tunnel --url "http://localhost:\$_aport" \
                --edge-ip-version auto${_wd_ha} --no-autoupdate >> "$LOGS_DIR/argo.log" 2>&1 &
            printf '%s\n' "\$!" > "$LOGS_DIR/argo.pid" 2>/dev/null
            rm -f "$LOGS_DIR/.argo-probe.fail" 2>/dev/null
            say "argo: 临时隧道未运行，已拉起（localhost:\${_aport}）"
            _ai=0
            while [ "\$_ai" -lt 30 ]; do
                sleep 2
                # 轮转截断后起点归零，否则 tail -c +N 读空文件永远等不到
                _asz=\$(wc -c < "$LOGS_DIR/argo.log" 2>/dev/null || echo 0)
                case "\$_asz" in '' | *[!0-9]*) _asz=0 ;; esac
                [ "\$_aoff" -gt "\$_asz" ] && _aoff=0
                tail -c +\$((_aoff + 1)) "$LOGS_DIR/argo.log" 2>/dev/null \
                    | grep -aoE 'https://[a-z0-9-]+\.trycloudflare\.com' \
                    | grep -av '^https://api\.trycloudflare\.com$' | grep -q . && break
                _ai=\$((_ai + 1))
            done
        fi
        _asz=\$(wc -c < "$LOGS_DIR/argo.log" 2>/dev/null || echo 0)
        case "\$_asz" in '' | *[!0-9]*) _asz=0 ;; esac
        [ "\$_aoff" -gt "\$_asz" ] && _aoff=0
        _anew=\$(tail -c +\$((_aoff + 1)) "$LOGS_DIR/argo.log" 2>/dev/null | grep -aoE 'https://[a-z0-9-]+\.trycloudflare\.com' | grep -av '^https://api\.trycloudflare\.com$' | tail -n1 | sed 's#https://##')
        _su=\$(cat "$SINGBOX_FOLDER_PATH/uuid" 2>/dev/null | tr -d '\r\n')
        if [ -n "\$_anew" ] && [ "\$_anew" != "\$_adom" ]; then
            # 切换前探活：拿不到任何 HTTP 响应（000/空）才算失败
            _probe=0
            _code=""
            if command -v curl >/dev/null 2>&1; then
                _probe=1
                _code=\$(curl -s -o /dev/null -m 12 -w '%{http_code}' "https://\$_anew/sub/\$_su" 2>/dev/null)
            elif command -v wget >/dev/null 2>&1; then
                _probe=1
                _code=\$(wget -qS -O /dev/null --timeout=12 "https://\$_anew/sub/\$_su" 2>&1 | awk '/HTTP\//{c=\$2} END{print c}')
            fi
            _ok=1
            if [ "\$_probe" = "1" ]; then
                case "\$_code" in
                    "" | 0 | 000 | 0* | *[!0-9]* | 530) _ok=0 ;;
                esac
            fi
            if [ "\$_ok" = "1" ]; then
                # 陈旧锁老化：sb-cmd sub 被 kill/超时会让 rmdir 不执行，锁残留后永远「跳过」
                if [ -d "$LOGS_DIR/.argo-regen.lock" ]; then
                    find "$LOGS_DIR/.argo-regen.lock" -maxdepth 0 -mmin +5 -exec rmdir {} \; 2>/dev/null
                fi
                if mkdir "$LOGS_DIR/.argo-regen.lock" 2>/dev/null; then
                    _old_adom="\$_adom"
                    printf '%s\n' "\$_anew" > "$SINGBOX_FOLDER_PATH/argo_domain"
                    chmod 600 "$SINGBOX_FOLDER_PATH/argo_domain" 2>/dev/null
                    if [ ! -x "$SINGBOX_FOLDER_PATH/sb-cmd" ]; then
                        say "argo: 找不到 sb-cmd，无法重新生成节点（保留旧域名，下轮重试）"
                        if [ -n "\$_old_adom" ]; then printf '%s\n' "\$_old_adom" > "$SINGBOX_FOLDER_PATH/argo_domain"; else rm -f "$SINGBOX_FOLDER_PATH/argo_domain" 2>/dev/null; fi
                    elif bash "$SINGBOX_FOLDER_PATH/sb-cmd" sub > "$LOGS_DIR/argo-regen.log" 2>&1; then
                        say "argo: 域名变化 \${_old_adom:-<空>} -> \${_anew}，jh.txt 已重新生成"
                        rm -f "$LOGS_DIR/.argo-probe.fail" 2>/dev/null
                        bash "$SINGBOX_FOLDER_PATH/sb-cmd" report >> "$LOGS_DIR/argo-regen.log" 2>&1 \
                            && say "argo: 已重新上报" \
                            || say "argo: 上报失败，见 logs/argo-regen.log"
                    else
                        say "argo: 域名变化后重新生成失败，已回滚 argo_domain（见 logs/argo-regen.log）"
                        if [ -n "\$_old_adom" ]; then printf '%s\n' "\$_old_adom" > "$SINGBOX_FOLDER_PATH/argo_domain"; else rm -f "$SINGBOX_FOLDER_PATH/argo_domain" 2>/dev/null; fi
                    fi
                    rmdir "$LOGS_DIR/.argo-regen.lock" 2>/dev/null
                else
                    say "argo: 域名换成了 \${_anew}，另一条看门狗正在处理，跳过"
                fi
            else
                say "argo: 日志最新域名 \${_anew} 探活失败(http=\${_code:-none})，本轮不切换（下轮重试）"
            fi
        else
            # 进程在跑、域名也对得上：再确认隧道真的通——CF 侧可能已回收域名或连接静默断开，
            # 这时进程还在、argo.log 不增长，上面的跟随逻辑永远不会触发。
            # 连续 3 轮探活失败才重启，避免 CF 抖动导致域名无限漂移。
            if [ -n "\$_adom" ] && [ -n "\$_su" ]; then
                _probe=0
                _code=""
                if command -v curl >/dev/null 2>&1; then
                    _probe=1
                    _code=\$(curl -s -o /dev/null -m 10 -w '%{http_code}' "https://\$_adom/sub/\$_su" 2>/dev/null)
                elif command -v wget >/dev/null 2>&1; then
                    _probe=1
                    _code=\$(wget -qS -O /dev/null --timeout=10 "https://\$_adom/sub/\$_su" 2>&1 | awk '/HTTP\//{c=\$2} END{print c}')
                fi
                if [ "\$_probe" = "1" ]; then
                    _pf="$LOGS_DIR/.argo-probe.fail"
                    case "\$_code" in
                        "" | 0 | 000 | 0* | *[!0-9]* | 530)
                            _n=\$(cat "\$_pf" 2>/dev/null)
                            case "\$_n" in '' | *[!0-9]*) _n=0 ;; esac
                            _n=\$((_n + 1))
                            printf '%s\n' "\$_n" > "\$_pf" 2>/dev/null
                            if [ "\$_n" -ge 3 ]; then
                                say "argo: 现有域名 \$_adom 连续 \${_n} 轮探活失败(http=\${_code:-none})，重启临时隧道"
                                _apid=\$(_argo_pid)
                                [ -n "\$_apid" ] && kill "\$_apid" 2>/dev/null
                                rm -f "$LOGS_DIR/argo.pid" "\$_pf" 2>/dev/null
                            fi
                            ;;
                        *) rm -f "\$_pf" 2>/dev/null ;;
                    esac
                fi
            fi
        fi
    fi
fi

# ---------- 固定 argo 隧道（无 systemd/openrc 托管时）：进程消失就补拉 ----------
# 有 argo.service / /etc/init.d/argo 时交给服务管理器；只有 nohup 模式才需要看门狗兜底。
if [ -s "$SINGBOX_FOLDER_PATH/argoport" ] \
    && { [ -s "$SINGBOX_FOLDER_PATH/tunnel.yml" ] || [ -s "$SINGBOX_FOLDER_PATH/sbargotoken" ]; } \
    && [ ! -f /etc/systemd/system/argo.service ] && [ ! -f /etc/init.d/argo ] \
    && { [ -s "$SINGBOX_FOLDER_PATH/argo" ] || [ -s "$SINGBOX_FOLDER_PATH/vlvm" ]; }; then
    _fbin="$SINGBOX_FOLDER_PATH/cloudflared"
    _fpid=""
    if [ -x "\$_fbin" ]; then
        for _q in /proc/[0-9]*; do
            _q=\${_q#/proc/}
            [ "\$(cat "/proc/\$_q/comm" 2>/dev/null)" = "cloudflared" ] || continue
            _exe=\$(readlink "/proc/\$_q/exe" 2>/dev/null)
            case "\$_exe" in
                "\$_fbin" | "\$_fbin (deleted)") : ;;
                *) continue ;;
            esac
            _c=\$(tr '\0' ' ' < "/proc/\$_q/cmdline" 2>/dev/null)
            case "\$_c" in
                *"tunnel --url"*) continue ;;
                *"tunnel"*) _fpid="\$_q"; break ;;
            esac
        done
        if [ -z "\$_fpid" ]; then
            if [ -s "$SINGBOX_FOLDER_PATH/tunnel.yml" ]; then
                nohup "\$_fbin" tunnel --no-autoupdate --edge-ip-version auto${_wd_ha} \
                    --config "$SINGBOX_FOLDER_PATH/tunnel.yml" run >> "$LOGS_DIR/argo.log" 2>&1 &
                printf '%s\n' "\$!" > "$LOGS_DIR/argo.pid" 2>/dev/null
                say "argo: 固定隧道(JSON)未运行，已拉起"
            else
                _ftok=\$(cat "$SINGBOX_FOLDER_PATH/sbargotoken" 2>/dev/null | tr -d '\r\n')
                if [ -n "\$_ftok" ]; then
                    nohup "\$_fbin" tunnel --no-autoupdate --edge-ip-version auto${_wd_ha} \
                        run --token "\$_ftok" >> "$LOGS_DIR/argo.log" 2>&1 &
                    printf '%s\n' "\$!" > "$LOGS_DIR/argo.pid" 2>/dev/null
                    say "argo: 固定隧道(Token)未运行，已拉起"
                fi
            fi
        fi
    fi
fi

exit 0
EOF
    chmod 700 "$_t" 2> /dev/null || true
    if ! mv -f "$_t" "$WATCHDOG_SCRIPT" 2> /dev/null; then
        rm -f "$_t" 2> /dev/null
        return 1
    fi
    return 0
}

install_service_watchdog() {
    gen_watchdog_script || {
        yellow "⚠ 生成看门狗脚本失败，保留原有脚本，看门狗未更新"
        return 1
    }

    if ! command -v crontab > /dev/null 2>&1; then
        yellow "⚠ 未检测到 crontab，已生成看门狗脚本 ${WATCHDOG_SCRIPT}，需自行安排定时执行"
        return 0
    fi
    local ct_tmp
    if ! ct_tmp="$(_sb_mktemp_file crontab)"; then
        yellow "⚠ 无法创建安全的临时文件，为避免覆盖已有定时任务未改动 crontab；看门狗未更新"
        return 1
    fi
    if ! crontab_dump_to "$ct_tmp" 2> /dev/null; then
        yellow "⚠ 读取现有 crontab 失败，为避免覆盖已有定时任务未改动 crontab；看门狗未更新（可手动执行 ${WATCHDOG_SCRIPT}）"
        rm -f "$ct_tmp"
        return 1
    fi
    if ! sed -i '/singbox-watchdog/d' "$ct_tmp" 2> /dev/null \
        || ! echo "*/2 * * * * $WATCHDOG_SCRIPT >/dev/null 2>&1" >> "$ct_tmp" 2> /dev/null; then
        yellow "⚠ 更新 crontab 临时文件失败，未改动 crontab；看门狗未更新"
        rm -f "$ct_tmp"
        return 1
    fi
    if crontab "$ct_tmp" > /dev/null 2>&1; then
        debug_print green "✅ 已开启服务看门狗（每 2 分钟检查 sb / argo / 沙箱 nginx）"
        if ! cron_running; then
            yellow "⚠ 看门狗已写入 crontab，但 cron 守护进程没在运行；重启后请检查 cron 是否自启"
        fi
        rm -f "$ct_tmp"
        return 0
    else
        yellow "⚠ 写入 crontab 失败，看门狗未生效（可手动执行 ${WATCHDOG_SCRIPT}）"
        rm -f "$ct_tmp"
        return 1
    fi
}

# 版本号比较：$1 是否比 $2 新（按 主.次.修订 数值比较；同一天多次发版也能正确判断）
_ver_gt() {
    awk -v a="$1" -v b="$2" '
        function n(s, t, k) {
            sub(/\(.*/, "", s)
            k = split(s, t, ".")
            return ((t[1] + 0) * 1000000) + ((t[2] + 0) * 1000) + (t[3] + 0)
        }
        BEGIN { exit !(n(a) > n(b)) }
    '
}

# 看门狗版本自愈：gen_watchdog_script 只在安装/覆盖安装时执行，所以「脚本升级了、
# watchdog 还是当年那版」是常态（3.2.19 生成的那版只有 66 行，压根没有 argo 跟随）。
# 这里在每次运行 sb 时比对 watchdog 里的版本标记，不一致就重新生成，让修复真正落地。
maybe_refresh_watchdog() {
    [ -f "$WATCHDOG_SCRIPT" ] || return 0
    local _have
    _have="$(grep -m1 '^# watchdog-ver: ' "$WATCHDOG_SCRIPT" 2>/dev/null | sed 's/^# watchdog-ver: //')"
    [ "$_have" = "$VERSION" ] && return 0
    # 已装的看门狗比本脚本新（旧版脚本被 CDN 缓存、或先用新版后又跑旧版）时不要降级，
    # 否则会把刚装上的 argo 跟随逻辑刷回旧版本
    if [ -n "$_have" ] && _ver_gt "$_have" "$VERSION"; then
        return 0
    fi
    if gen_watchdog_script; then
        chmod 700 "$WATCHDOG_SCRIPT" 2>/dev/null
        echo "$(date '+%F %T') 看门狗已刷新到 ${VERSION}（旧：${_have:-无版本标记}）" >> "$LOGS_DIR/watchdog.log" 2>/dev/null
    fi
    return 0
}

# 已装机的轮转脚本是安装当时按当时的阈值硬编码生成的：老装机不重跑 rep
# 就永远停在旧阈值（10MB）。这里每次执行脚本时比对 rotate-ver，不一致就重新生成，
# 同样带防降级（已装的比本脚本新就不动，避免 CDN 缓存的旧脚本把新阈值刷回去）。
maybe_refresh_log_rotate() {
    [ -f "$LOG_ROTATE_SCRIPT" ] || return 0
    local _have
    _have="$(grep -m1 '^# rotate-ver: ' "$LOG_ROTATE_SCRIPT" 2> /dev/null | sed 's/^# rotate-ver: //')"
    [ "$_have" = "$VERSION" ] && return 0
    if [ -n "$_have" ] && _ver_gt "$_have" "$VERSION"; then
        return 0
    fi
    if gen_log_rotate_script; then
        echo "$(date '+%F %T') 日志轮转脚本已刷新到 ${VERSION}（旧：${_have:-无版本标记}）" >> "$LOGS_DIR/watchdog.log" 2> /dev/null
    fi
    return 0
}

#  Generate Sing-box configuration file

#  Generate Sing-box configuration file
sbbout() {
    if [ -e "$SINGBOX_FOLDER_PATH/sb.json" ]; then
    local sbj="$SINGBOX_FOLDER_PATH/sb.json"
    local tmpj="$SINGBOX_FOLDER_PATH/.sb.tmp.$$"
    mkdir -p "$LOGS_DIR" 2> /dev/null

        # 读取 .warp_config：文件存在表示 WARP 已启用，内容为 true/false 表示 YouTube 是否走 WARP
        # .warp_custom 存在表示用户通过分流菜单自行使用 wireguard-out：保留这些规则，不再按旧逻辑清理/重建
        local warp_enabled=false need_youtube=false warp_custom=false
        if [ -s "$SINGBOX_FOLDER_PATH/.warp_config" ]; then
            warp_enabled=true
            need_youtube=$(cat "$SINGBOX_FOLDER_PATH/.warp_config")
        fi
        if [ -s "$SINGBOX_FOLDER_PATH/.warp_custom" ]; then
            warp_custom=true
        fi

        # ✅ 只补 direct/block，保留已有的自定义出站：
        #    旧版是 `.outbounds = [direct, block]` 整体覆盖，改个协议/订阅开关就会把
        #    用户手写的链式/中转出站静默清空 → 流量改走 direct，可能直接连回自己的域名。
        # ❗ 不再挂 `{action:"sniff"}`：sing-box 的 sniff 默认超时 300ms（官方文档
        #    rule_action#timeout），纯直连节点没有域名规则时，每条连接都要白等 300ms，
        #    日志里表现为 inbound→outbound 固定 350~430ms。resolve 保留，用于按 sbyx
        #    决定 IPv4/IPv6 解析策略。
        if ! ( umask 077; sbj_jq_write "$tmpj" --arg sbyx "$sbyx" --argjson warp "$warp_enabled" --argjson need_youtube "$need_youtube" --argjson warp_custom "$warp_custom" '
            .outbounds = ([{type: "direct", tag: "direct"}, {type: "block", tag: "block"}]
                          + [(.outbounds // [])[] | select(.tag != "direct" and .tag != "block")])
            | .route.final = (if ((.route.final // "") | length) > 0 then .route.final else "direct" end)
            | .route.rules = (
                [(.route.rules // [])[] | select((.action // "") != "sniff" and (.action // "") != "resolve"
                    and ( $warp_custom
                          or (.outbound // "") != "wireguard-out"
                          or ((.rule_set // []) | length) == 0
                          or ([ (.rule_set // [])[]? | select(. != "netflix" and . != "openai" and . != "youtube") ] | length) > 0 ))]
                + (if ($warp and ($warp_custom | not) and (((.outbounds // []) + (.endpoints // [])) | map(.tag) | index("wireguard-out"))) then
                      (if $need_youtube
                       then [{rule_set: ["netflix", "openai", "youtube"], outbound: "wireguard-out"}]
                       else [{rule_set: ["netflix", "openai"], outbound: "wireguard-out"}]
                       end)
                   else []
                   end)
                + [{action: "resolve", strategy: $sbyx}]
              )
        ' "$sbj" ) || ! sbj_save "$tmpj"; then
            red "❌ sb.json 更新失败，已保留原配置并中止启动"
            rm -f "$tmpj" 2> /dev/null || true
            return 1
        fi
        rm -f "$tmpj" 2> /dev/null || true
        # sb.json 内含全部协议口令，收紧权限（jq 写 tmp+mv 会重建文件，需重新 chmod）
        chmod 600 "$sbj" 2>/dev/null || true

        # 预创建 singbox.log，确保 sing-box 启动时文件已存在。
        # ⚠️ 已存在时不再清空：重启前的日志正是排查「为什么停」的唯一现场，
        #    只把它留一份 singbox.log.prev
        log_keep_prev "$LOGS_DIR/singbox.log"
        touch "$LOGS_DIR/singbox.log" 2> /dev/null

        if has_systemd && [ "$EUID" -eq 0 ]; then
            debug_log "【调试】sbbout：使用 systemd 管理/启动 sb 服务"
            # 小内存机器（<1G，LXC 小鸡常见）给 Go 运行时软上限 + cgroup 硬上限。
            # 旧版只有 openrc 分支写了 GOMEMLIMIT，systemd 分支完全没限制：堆一路涨到
            # 整机 OOM，内核随机挑进程杀（通常是 sing-box 或 cloudflared），
            # 表现出来就是 nginx 侧一片 "recv() failed (104)" + 客户端反复重连。
            # 用 MemTotal 百分比而不是写死，2G/4G 的机器不会被误伤。
            gen_sb_unit_systemd > /etc/systemd/system/sb.service
            systemctl daemon-reload
            systemctl enable sb > /dev/null 2>&1
            systemctl is-enabled sb > /dev/null 2>&1 \
                || yellow "⚠ systemctl enable sb 失败，重启后 sing-box 可能不会自动启动"
            # ⚠️ 必须用 restart 而不是 start：覆盖安装时 sb 服务已在运行，
            #    `systemctl start` 对处于 active 的单元是空操作，新写入的 sb.json 不会生效，
            #    旧进程会继续占着旧端口，而 nginx/订阅已按新端口生成 → 节点全 502
            if ! systemctl restart sb; then
                red "❌ sing-box 服务启动失败（systemd），请查看：journalctl -u sb -n 50 --no-pager"
                return 1
            fi
            echo ""
            debug_print green "✅ sb 服务已启动,并开启开机自启服务（systemd）"
        elif command -v rc-service > /dev/null 2>&1 && [ "$EUID" -eq 0 ]; then
            debug_log "【调试】sbbout：使用 openrc 管理/启动 sb 服务"
            # ❗ openrc 的 command_background 只负责“后台启动”，进程崩溃/被 OOM 杀掉后不会自动拉起
            #    （systemd 分支有 Restart=always，openrc 分支以前没有对应能力，所以一停就永久停）。
            #    优先改用 supervise-daemon 托管：进程退出即按 respawn_* 自动重启，并把 stdout/stderr
            #    落盘到 supervise-singbox.log，方便下次出问题时看到 Go 的 panic 栈。
            #    老版本 openrc 没有 supervise-daemon 时回退到原来的 command_background 行为。
            gen_sb_unit_openrc > /etc/init.d/sing-box
            chmod +x /etc/init.d/sing-box
            # 同上：openrc 对已启动的服务执行 start 也是空操作，覆盖安装必须 restart
            if [ "${DEBUG_FLAG:-0}" = "1" ]; then
                rc-update add sing-box default
                rc-service sing-box restart || {
                    red "❌ sing-box 服务启动失败（openrc），请查看：$LOGS_DIR/singbox.log"
                    return 1
                }
            else
                rc-update add sing-box default > /dev/null 2>&1
                if ! rc-service sing-box restart > /dev/null 2>&1; then
                    red "❌ sing-box 服务启动失败（openrc），请查看：$LOGS_DIR/singbox.log"
                    return 1
                fi
            fi
            if [ ! -e /etc/runlevels/default/sing-box ]; then
                yellow "⚠ rc-update add sing-box 失败，重启后 sing-box 可能不会自动启动"
            fi
            echo ""
            debug_print green "✅ sb 服务已启动,并开启开机自启服务（openrc）"
        else
            debug_log "【调试】sbbout：使用 nohup 模式运行 sb 服务"
            # 无 init 系统时没有 restart 语义：先停旧进程再拉起，否则新配置同样不生效，
            # 且旧进程会占着端口让新进程起不来
            _sb_kill_bin sing-box "$SINGBOX_FOLDER_PATH/sing-box"
            # 无 init 时没有 append: 机制，stdout/stderr（Go 的 panic 栈）过去直接丢进 /dev/null，
            # 而这类容器恰恰是最容易崩的。改为追加到 singbox.log（sing-box 自身的 log.output 也写这里）
            log_keep_prev "$LOGS_DIR/singbox.log"
            nohup "$SINGBOX_FOLDER_PATH/sing-box" run -c "$SINGBOX_FOLDER_PATH/sb.json" >> "$LOGS_DIR/singbox.log" 2>&1 &
            echo ""
            debug_print green "✅  sb 服务已启动, 使用 nohup 模式运行"
        fi

        # 启动后轮询并用 /proc/<pid>/exe 精确确认进程真的在跑（不能只看历史日志非空就报成功）
        local _sb_up=0 _sbi=0
        while [ "$_sbi" -lt 10 ]; do
            sleep 1
            if [ -n "$(_sb_bin_pids sing-box "$SINGBOX_FOLDER_PATH/sing-box")" ]; then
                _sb_up=1
                break
            fi
            _sbi=$((_sbi + 1))
        done
        if [ "$_sb_up" = "1" ]; then
            if [ -s "$LOGS_DIR/singbox.log" ]; then
                debug_print green "✓ singbox.log 已生成"
            else
                # 进程在跑、日志暂时为空是正常现象（openrc/supervise 有缓冲，sing-box 也常在
                # 首个连接后才写第一行）。这种情况不能报警，否则用户会以为装坏了。
                debug_print green "✓ sing-box 已在运行（日志暂无内容，属正常）"
            fi
        else
            # 只有确认进程不在，才说启动失败，并给出确定性更强的排查入口
            red "❌ sing-box 未在运行，启动失败"
            yellow "可用 sb log_stop 查看停止原因"
            return 1
        fi
    fi
}

# ================== Nginx 订阅服务 ==================
# Nginx 配置文件路径（沙箱 conf.d，绝不写 /etc/nginx）
nginx_conf_path() {
    echo "$SB_NGINX_SUB_CONF"
}

# 生效的 Nginx 订阅端口
# 规则：显式传入（含显式传默认值 8080）→ 用传入值；否则沿用落盘 nginx_port；都没有才用默认值。
# （否则任何菜单里触发的 nginx 重生成都会把订阅端口悄悄改回 8080；显式 nginx_pt=8080
#   也会被落盘旧端口盖掉）
_eff_nginx_pt() {
    local _f=""
    _f="$(cat "$SINGBOX_FOLDER_PATH/nginx_port" 2> /dev/null | tr -d '\r\n')"
    if [ -n "${_SB_ENV_NGINX_PT:-}" ]; then
        printf '%s' "${nginx_pt:-$NGINX_DEFAULT_PORT}"
    elif [ -n "$_f" ]; then
        printf '%s' "$_f"
    else
        printf '%s' "${nginx_pt:-$NGINX_DEFAULT_PORT}"
    fi
}

# 生效的 Argo 本地回源端口（规则同 _eff_nginx_pt，默认 8001）
_eff_argo_pt() {
    local _f=""
    _f="$(cat "$SINGBOX_FOLDER_PATH/argoport" 2> /dev/null | tr -d '\r\n')"
    if [ -n "${_SB_ENV_ARGO_PT:-}" ]; then
        printf '%s' "${argo_pt:-$ARGO_DEFAULT_PORT}"
    elif [ -n "$_f" ]; then
        printf '%s' "$_f"
    else
        printf '%s' "${argo_pt:-$ARGO_DEFAULT_PORT}"
    fi
}

# ================== 系统/宝塔 Nginx 遗留监听自愈 ==================
# 历史背景：2.0.x 老版本会 apt/yum/apk 装系统 nginx，把订阅站点写进
# /etc/nginx/{conf.d,http.d}/singbox.conf 并 systemctl enable。
# 升级到沙箱版后脚本会删掉那些配置文件 —— 但运行中的系统 nginx 内存里仍持有旧
# server 块，31007/8001 的监听不会自己消失，沙箱 nginx 依旧 bind 失败。
# 更坑的是旧配置里的订阅 location 还在生效，用户会看到「订阅 200」的假成功，
# 一旦重启机器（nginx enabled 自启并重新读配置）立刻变 404。

# 定位系统/宝塔 Nginx 二进制（沙箱 Nginx 不在候选里，绝不误认）
_system_nginx_bin() {
    local f
    for f in /usr/sbin/nginx /usr/local/sbin/nginx /usr/local/nginx/sbin/nginx /www/server/nginx/sbin/nginx; do
        [ -x "$f" ] && {
            printf '%s' "$f"
            return 0
        }
    done
    return 1
}

_system_nginx_running() {
    local _pids="" _pid _exe
    if command -v pgrep > /dev/null 2>&1; then
        _pids="$(pgrep -f 'nginx: master process' 2>/dev/null)"
    else
        _pids="$(ps -A 2>/dev/null | awk '/nginx: master process/ {print $1}')"
    fi
    [ -n "$_pids" ] || return 1
    if [ -d /proc ]; then
        for _pid in $_pids; do
            _exe="$(readlink "/proc/$_pid/exe" 2>/dev/null)"
            # 排除本脚本自己的沙箱 nginx（它的进程标题同样是 "nginx: master process"）
            case "$_exe" in
                "$SB_NGINX_BIN" | "$SB_NGINX_BIN (deleted)") continue ;;
            esac
            return 0
        done
        return 1
    fi
    return 0
}

# 平滑 reload 系统/宝塔 Nginx，让「删掉遗留配置」真正生效（端口才会释放）。
# 安全前提：进程在跑 + nginx -t 通过。reload 不断现有连接、不改用户站点配置。
# 返回 0 = 已发起 reload；1 = 条件不满足（不动它，交回调用方报诊断）。
_reload_system_nginx_if_safe() {
    local bin
    bin="$(_system_nginx_bin)" || return 1
    _system_nginx_running || return 1
    # -t 不过就绝不 reload：宁可不修端口，也不能把用户站点搞挂
    if ! "$bin" -t > /dev/null 2>&1; then
        yellow "  ⚠ 系统 Nginx 配置校验未通过，跳过 reload（您的站点未受影响）"
        return 1
    fi
    if command -v systemctl > /dev/null 2>&1 && systemctl is-active nginx > /dev/null 2>&1; then
        systemctl reload nginx > /dev/null 2>&1 && return 0
    fi
    if command -v rc-service > /dev/null 2>&1; then
        rc-service nginx reload > /dev/null 2>&1 && return 0
    fi
    "$bin" -s reload > /dev/null 2>&1 && return 0
    return 1
}

# 清理旧版误写到系统 nginx 的遗留配置（只删本脚本的文件，不动宝塔/系统其余配置）
cleanup_legacy_system_nginx_conf() {
    local f _removed=0
    for f in /etc/nginx/conf.d/singbox.conf /etc/nginx/http.d/singbox.conf; do
        if [ -f "$f" ]; then
            if rm -f "$f" 2> /dev/null; then
                green "  ✓ 已清理旧版遗留配置：$f"
                _removed=1
            fi
        fi
    done
    # 只删文件不够：运行中的系统 nginx 仍持有旧 server 块，端口继续被它占着。
    # 这里补一次平滑 reload，让删除真正落地（旧版遗留的 31007/8001 监听随之释放）。
    if [ "$_removed" = "1" ]; then
        if _reload_system_nginx_if_safe; then
            green "  ✓ 已平滑重载系统 Nginx，旧版遗留监听已释放"
        fi
    fi
}

setup_nginx_subscribe() {
    local port argo_port
    port="$(_eff_nginx_pt)"
    argo_port="$(_eff_argo_pt)"

    # ✅端口相同会导致 nginx listen 冲突（先校验再落盘，否则冲突时脏端口被持久化）
    if _ports_equal "$port" "$argo_port"; then
        red "❌ nginx_pt($port) 和 argo_pt($argo_port) 不能相同，否则 Nginx 监听冲突"
        return 1
    fi

    local webroot="/var/www/singbox"
    mkdir -p "$webroot"
    chmod 755 /var /var/www /var/www/singbox 2> /dev/null

    # 沙箱目录 + 主配置 + 清理旧版系统 nginx 遗留
    write_sb_nginx_conf || {
        red "❌ 写入沙箱 Nginx 主配置失败"
        return 1
    }
    cleanup_legacy_system_nginx_conf

    local vm_port vl_port tr_port uuid
    local cdn_vm_port cdn_vl_port cdn_tr_port
    uuid="$(cat "$SINGBOX_FOLDER_PATH/uuid" 2> /dev/null)"
    vm_port="$(cat "$SINGBOX_FOLDER_PATH/port_vm_ws" 2> /dev/null)"
    if [ -s "$SINGBOX_FOLDER_PATH/port_vl_ws" ]; then
        vl_port="$(cat "$SINGBOX_FOLDER_PATH/port_vl_ws" 2> /dev/null)"
    else
        # 兼容旧版本 vmess 端口文件
        vl_port="$(cat "$SINGBOX_FOLDER_PATH/port_vm_ws" 2> /dev/null)"
    fi
    tr_port="$(cat "$SINGBOX_FOLDER_PATH/port_tr" 2> /dev/null)"
    # WS-CDN 回源独立端口（若该协议走了 ws_cdn，需反代 /{uuid}-{p}-cdn）
    # 落盘文件名为协议全名（port_vmess_ws_cdn / port_vless_ws_cdn / port_trojan_ws_cdn，与 ws_cdn inbound 生成一致）
    cdn_vm_port="$(cat "$SINGBOX_FOLDER_PATH/port_vmess_ws_cdn" 2> /dev/null)"
    cdn_vl_port="$(cat "$SINGBOX_FOLDER_PATH/port_vless_ws_cdn" 2> /dev/null)"
    cdn_tr_port="$(cat "$SINGBOX_FOLDER_PATH/port_trojan_ws_cdn" 2> /dev/null)"

    local conf _conf_new
    conf="$(nginx_conf_path)"
    _conf_new="${conf}.new.$$"
    mkdir -p "$(dirname "$conf")" > /dev/null 2>&1
    # 部分流程直接调 setup（如改订阅开关），兜底确保二进制存在
    [ -x "$SB_NGINX_BIN" ] || install_nginx_pkg || return 1

    # ✅ IPv6 双栈监听（与 ippz 语义对齐）：
    #    ippz=4 → 强制 IPv4，不监听 [::]；
    #    ippz=6 → 强制 IPv6；ippz 留空 → 自动双栈（v4/v6 兼容）。
    #    只要不是 ippz=4 且服务器有全局 IPv6，就额外 listen [::]，
    #    否则 IPv6-only VPS（无公网 IPv4）上 CDN 回源（ws_cdn）/订阅端口对外不可达 → Connection refused 全不通
    local has_v6=false
    if [ "${ipzz:-${ippz:-}}" != "4" ] && { [ "$v6_ok" = true ] || ip -6 addr show scope global 2>/dev/null | grep -q inet6; }; then
        has_v6=true
    fi

    # 配置失败时恢复旧配置，避免把坏配置留在线上、或提前把新端口写进 nginx_port
    local _conf_bak="" _had_conf=0
    if [ -f "$conf" ]; then
        _conf_bak="${conf}.bak.$$"
        if cp -p "$conf" "$_conf_bak" 2> /dev/null; then
            _had_conf=1
        else
            _conf_bak=""
            red "❌ 备份现有 Nginx 配置失败，已中止（避免覆盖可用配置）"
            return 1
        fi
    fi

    cat > "$_conf_new" << EOF
server {
    listen ${port};
    listen 127.0.0.1:${argo_port};
EOF

    if $has_v6; then
        cat >> "$_conf_new" << EOF
    listen [::]:${port};

EOF
    fi

    cat >> "$_conf_new" << EOF
    server_name _;
EOF

    # ✅ 订阅仅在 subscribe=true 才开放
    if is_true "$(get_subscribe_flag)" && [ -n "$uuid" ]; then
        cat >> "$_conf_new" << EOF

    # 订阅输出（base64）
    location ^~ /sub/${uuid} {
        default_type text/plain;
        alias /var/www/singbox/sub.txt;
        add_header Cache-Control "no-store";
    }
EOF
        # 确保订阅文件存在（只在开启订阅时需要）
        [ -f "$webroot/sub.txt" ] || : > "$webroot/sub.txt"
    fi

    # WS 长连接公共参数：
    # nginx 默认 proxy_read_timeout / proxy_send_timeout 都是 60s，且隧道模式下
    # 只有「上游读/写」会挂定时器（nginx 源码 ngx_http_upstream_process_upgraded），
    # 也就是 sing-box 60 秒没吐数据就会被 nginx 断开 → 客户端表现为「用着用着就掉线」。
    # VMess/VLESS/Trojan over WS 本身不发心跳，所以必须显式拉长，否则必踩 60s。
    local _ws_extra="        proxy_buffering off;
        proxy_socket_keepalive on;
        proxy_read_timeout 3600s;
        proxy_send_timeout 3600s;
        access_log off;"

    cat >> "$_conf_new" << EOF

    # --------- ws 反代（固定 Argo 同域名下可代理节点） ---------
EOF

    if [ -n "$vm_port" ] && [ -n "$uuid" ] && argo_proto_enabled vmess; then
        cat >> "$_conf_new" << EOF
    location /${uuid}-vm {
        proxy_pass http://127.0.0.1:${vm_port};
        proxy_http_version 1.1;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_set_header Host \$host;
${_ws_extra}
    }

EOF
    fi

    if [ -n "$vl_port" ] && [ -n "$uuid" ] && argo_proto_enabled vless; then
        cat >> "$_conf_new" << EOF
    location /${uuid}-vl {
        proxy_pass http://127.0.0.1:${vl_port};
        proxy_http_version 1.1;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_set_header Host \$host;
${_ws_extra}
    }

EOF
    fi

    if [ -n "$tr_port" ] && [ -n "$uuid" ] && argo_proto_enabled trojan; then
        cat >> "$_conf_new" << EOF
    location /${uuid}-tr {
        proxy_pass http://127.0.0.1:${tr_port};
        proxy_http_version 1.1;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_set_header Host \$host;
${_ws_extra}
    }

EOF
    fi

    # ---------- WS-CDN 回源：独立反代路径（与 Argo 的 /{uuid}-vm/-vl/-tr 区分） ----------
    if [ -n "$cdn_vm_port" ] && [ -n "$uuid" ] && ws_cdn_proto_enabled vmess; then
        cat >> "$_conf_new" << EOF
    location /${uuid}-vm-cdn {
        proxy_pass http://127.0.0.1:${cdn_vm_port};
        proxy_http_version 1.1;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_set_header Host \$host;
${_ws_extra}
    }

EOF
    fi
    if [ -n "$cdn_vl_port" ] && [ -n "$uuid" ] && ws_cdn_proto_enabled vless; then
        cat >> "$_conf_new" << EOF
    location /${uuid}-vl-cdn {
        proxy_pass http://127.0.0.1:${cdn_vl_port};
        proxy_http_version 1.1;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_set_header Host \$host;
${_ws_extra}
    }

EOF
    fi
    if [ -n "$cdn_tr_port" ] && [ -n "$uuid" ] && ws_cdn_proto_enabled trojan; then
        cat >> "$_conf_new" << EOF
    location /${uuid}-tr-cdn {
        proxy_pass http://127.0.0.1:${cdn_tr_port};
        proxy_http_version 1.1;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_set_header Host \$host;
${_ws_extra}
    }

EOF
    fi

    cat >> "$_conf_new" << EOF
    location / {
        return 404;
    }
}
EOF

    if ! mv -f "$_conf_new" "$conf" 2> /dev/null; then
        rm -f "$_conf_new" 2> /dev/null
        [ -n "$_conf_bak" ] && rm -f "$_conf_bak" 2> /dev/null || true
        red "❌ 替换 Nginx 配置失败：$conf"
        return 1
    fi

    if ! sb_nginx_test; then
        red "❌ Nginx 配置检查失败，请运行以下命令查看原因："
        yellow "  $SB_NGINX_BIN -p $SB_NGINX_DIR/ -c conf/nginx.conf -t"
        "$SB_NGINX_BIN" -p "$SB_NGINX_DIR/" -c conf/nginx.conf -t 2>&1 | sed 's/^/  /' || true
        if [ "$_had_conf" = "1" ] && [ -n "$_conf_bak" ]; then
            mv -f "$_conf_bak" "$conf" 2> /dev/null || true
        elif [ "$_had_conf" != "1" ]; then
            rm -f "$conf" 2> /dev/null || true
        fi
        rm -f "$_conf_new" 2> /dev/null || true
        return 1
    fi
    # 端口文件与 nginx 配置必须一起生效：端口文件写入失败时恢复旧配置并返回错误，
    # 否则新配置已经监听新端口、nginx_port 却仍记录旧端口，后续重启/订阅地址全对不上
    if ! sb_write_atomic "$SINGBOX_FOLDER_PATH/nginx_port" "$port"; then
        red "❌ 写入 Nginx 端口文件失败：$SINGBOX_FOLDER_PATH/nginx_port"
        if [ "$_had_conf" = "1" ] && [ -n "$_conf_bak" ]; then
            mv -f "$_conf_bak" "$conf" 2> /dev/null || true
        elif [ "$_had_conf" != "1" ]; then
            rm -f "$conf" 2> /dev/null || true
        fi
        rm -f "$_conf_new" 2> /dev/null || true
        return 1
    fi
    [ -n "$_conf_bak" ] && rm -f "$_conf_bak" 2> /dev/null || true

}

# 启动沙箱 Nginx（按 pid 文件操作，绝不碰系统/宝塔 nginx 进程或服务单元）
# ================== 端口占用诊断（只读，绝不动外部进程） ==================
# 端口 → 监听进程 pid（可能多个：nginx 的 master 与 worker 会同列，一行一个）。
# ss -tlnp 优先；无 ss（busybox 精简版）时走 /proc/net/tcp 的 LISTEN inode 兜底。
# 只在安装/启动沙箱 Nginx 时调用，频率极低。
_listener_pids_of_port() {
    local port="${1:-}" line inode="" _hex _d _fd _hit=""
    case "$port" in '' | *[!0-9]*) return 1 ;; esac

    if command -v ss > /dev/null 2>&1; then
        # ⚠️ 必须带 -p：`ss -tln` 不输出 users:(...) 段，拿不到 pid 就会静默退化到
        #    /proc 兜底（能出结果但每次全扫 /proc/*/fd，进程多的机器上明显变慢）
        line="$(ss -tlnp 2> /dev/null | awk -v p=":${port}\$" '$4 ~ p {print; exit}')"
        if [ -n "$line" ]; then
            _hit="$(printf '%s' "$line" | grep -o 'pid=[0-9][0-9]*' | cut -d= -f2 | sort -u)"
            if [ -n "$_hit" ]; then
                printf '%s\n' "$_hit"
                return 0
            fi
        fi
    fi

    # /proc/net/tcp{,6}：LISTEN=0A，第 2 列 local_address（ADDR:PORT 十六进制），第 10 列 inode
    _hex="$(printf '%04X' "$port" 2> /dev/null)" || return 1
    [ -n "$_hex" ] || return 1
    inode="$(awk -v h="$_hex" 'FNR > 1 && $4 == "0A" { split($2, a, ":"); if (toupper(a[2]) == h) { print $10; exit } }' \
        /proc/net/tcp /proc/net/tcp6 2> /dev/null | head -n1)"
    [ -n "$inode" ] || return 1

    # worker 继承 master 的 listen fd，所以可能命中多个 pid，全部输出
    for _d in /proc/[0-9]*; do
        for _fd in "$_d"/fd/*; do
            [ -L "$_fd" ] || continue
            case "$(readlink "$_fd" 2> /dev/null)" in
                "socket:[${inode}]")
                    printf '%s\n' "${_d#/proc/}"
                    _hit=1
                    break
                    ;;
            esac
        done
    done
    [ -n "$_hit" ]
}

# 进程的父 pid。/proc/<pid>/stat 的 comm 字段可能含空格和括号，
# 所以从最后一个 ") " 之后切，再取第 2 列（state 之后的 ppid）。
_pid_ppid() {
    local pid="${1:-}" _rest
    case "$pid" in '' | *[!0-9]*) return 1 ;; esac
    [ -r "/proc/$pid/stat" ] || return 1
    _rest="$(sed 's/.*) //' "/proc/$pid/stat" 2> /dev/null)" || return 1
    [ -n "$_rest" ] || return 1
    printf '%s' "$_rest" | awk '{print $2}'
}

# 安装/启动沙箱 Nginx 前的端口占用预检：明确区分「沙箱 Nginx」与「系统/宝塔 Nginx」。
# 本脚本绝不停用/禁用外部 Nginx —— 只把病因和可选解法摆到用户面前。
# 背景：2.0.x 老版本会 apt/yum/apk 装系统 nginx 并 systemctl enable，
#       升级到沙箱版后系统 nginx 仍开机自启、继续占着 80/8080，沙箱 nginx 必然 bind 失败。
nginx_port_owner_diagnose() {
    local _p _pid _pids _comm _cmdline _sbpid="" _ports="" _seen=" " _own _hit=0
    # argo_pt 与 nginx_pt 相同时只诊断一次，避免同一端口刷两遍
    for _p in "$(_eff_nginx_pt)" "$(_eff_argo_pt)"; do
        [ -n "$_p" ] || continue
        case "$_seen" in *" $_p "*) continue ;; esac
        _seen="${_seen}${_p} "
        _ports="${_ports}${_p} "
    done

    [ -s "$SB_NGINX_PID" ] && _sbpid="$(cat "$SB_NGINX_PID" 2> /dev/null | tr -d ' \r\n')"

    for _p in $_ports; do
        _pids="$(_listener_pids_of_port "$_p" 2> /dev/null | tr '\n' ' ')"
        [ -n "${_pids// /}" ] || continue

        # 归属判定（任一成立即认为端口是自己的）：
        #   1) 命中沙箱 master 本人；
        #   2) 命中它的子进程 —— nginx worker 的 ppid 就是 master pid，
        #      而 worker 的 cmdline 只有 "nginx: worker process"，不含安装路径；
        #   3) cmdline 里带沙箱 prefix（历史 pid、被 wrapper 拉起等兜底）。
        _own=""
        for _pid in $_pids; do
            if [ -n "$_sbpid" ] && [ "$_pid" = "$_sbpid" ]; then
                _own=1
                break
            fi
            if [ -n "$_sbpid" ] && [ "$(_pid_ppid "$_pid")" = "$_sbpid" ]; then
                _own=1
                break
            fi
            if [ -r "/proc/$_pid/cmdline" ]; then
                _cmdline="$(tr '\000' ' ' < "/proc/$_pid/cmdline" 2> /dev/null)"
                case "$_cmdline" in
                    *"$SB_NGINX_DIR"*)
                        _own=1
                        break
                        ;;
                esac
            fi
        done
        [ -n "$_own" ] && continue

        # 确实有外人占着：挑一个代表 pid 报错
        _pid="$(printf '%s' "$_pids" | awk '{print $1}')"
        _comm=""
        [ -r "/proc/$_pid/comm" ] && _comm="$(tr -d '\000' < "/proc/$_pid/comm" 2> /dev/null)"

        # 自愈优先：占用者若是系统/宝塔 Nginx，多半是「旧版遗留配置被删掉但没 reload」，
        # 端口还挂在它内存里的旧 server 块上。先平滑 reload 一次；端口真释放了就静默放行，
        # 沙箱 Nginx 照常启动，用户什么都不用做。
        case "$_comm" in
            *nginx*)
                if _reload_system_nginx_if_safe; then
                    sleep 1
                    if [ -z "$(_listener_pids_of_port "$_p" 2> /dev/null | tr -d ' \n')" ]; then
                        green "✅ 已平滑重载系统 Nginx，端口 ${_p} 已释放"
                        continue
                    fi
                fi
                ;;
        esac

        _hit=1
        red "❌ 端口 ${_p} 已被占用：pid=${_pid} comm=${_comm:-unknown}"
        case "$_comm" in
            *nginx*)
                yellow "   占用者是【系统 / 宝塔 Nginx】，不是本脚本的沙箱 Nginx。"
                yellow "   本脚本的 Nginx 完全独立（${SB_NGINX_DIR}），不会去停外部 Nginx，"
                yellow "   所以两者抢同一端口时，沙箱 Nginx 必然起不来，订阅/Argo/CDN 入口全是 404。"
                yellow ""
                yellow "   ── 三选一 ──"
                yellow "   1) 停掉系统 Nginx 并取消开机自启（仅当本机没有别的站点依赖它）:"
                yellow "        systemctl disable --now nginx                    # systemd 发行版"
                yellow "        rc-update del nginx && rc-service nginx stop     # Alpine / OpenRC"
                yellow "   2) 让本脚本换端口重装（推荐，两套 Nginx 互不影响）:"
                yellow "        nginx_pt=18080 bash <(curl -Ls 安装地址) rep"
                yellow "   3) 保留现有安装只改端口:  菜单 → 修改端口 → 订阅 Nginx 端口"
                ;;
            *)
                yellow "   占用者不是 Nginx，与「以前装过系统 Nginx」无关；需要释放该进程或换端口。"
                yellow "   查看占用:  ss -tlnp | grep :${_p}      或      lsof -i :${_p}"
                yellow "   换端口重装:  nginx_pt=18080 bash <(curl -Ls 安装地址) rep"
                ;;
        esac
        echo ""
    done
    return 0
}

start_nginx_service() {
    debug_log "【调试】start_nginx_service：启动沙箱 Nginx"
    [ -x "$SB_NGINX_BIN" ] || {
        red "❌ 沙箱 Nginx 未安装"
        return 1
    }
    [ -f "$SB_NGINX_CONF" ] || write_sb_nginx_conf || {
        red "❌ 写入沙箱 Nginx 主配置失败"
        return 1
    }
    # 补建服务托管（幂等）：菜单里直接「启动 nginx」时也要落到 systemd 上
    install_nginx_unit 2> /dev/null || true

    if sb_nginx_running; then
        debug_print green "✅ 沙箱 Nginx 已在运行"
        return 0
    fi
    # pid 文件说「没在跑」，但进程可能还活着（孤儿 master 占着端口）→ 先清掉
    sb_nginx_kill_orphan
    rm -f "$SB_NGINX_PID" 2> /dev/null

    # 启动前先查端口占用：把「系统/宝塔 Nginx 抢端口」这件事直接说清楚，
    # 而不是等 bind 失败后只丢一句 error.log 让用户自己猜。
    nginx_port_owner_diagnose || true

    if ! _sb_nginx_start_raw; then
        red "❌ 沙箱 Nginx 启动失败（详见 $SB_NGINX_DIR/logs/error.log）"
        # 定位 bind 失败端口：常见于外部（宝塔/系统）nginx 已占用 nginx_pt/argo_pt
        # 本脚本绝不操作外部 nginx，只能提示用户释放端口或改用其他端口
        {
            local _eaddr
            _eaddr="$(grep -oE 'bind\(\) to [^ ]+ failed \(98: Address (already )?in use\)' "$SB_NGINX_DIR/logs/error.log" 2> /dev/null | head -n1)"
            if [ -n "$_eaddr" ]; then
                local _eport
                _eport="$(printf '%s' "$_eaddr" | sed -n 's/.*:\([0-9][0-9]*\) failed.*/\1/p')"
                yellow "  👉 端口被占用：${_eaddr}"
                yellow "     可能被您的宝塔/系统 Nginx 或其他程序占用，本脚本不会动它们。"
                yellow "     ── 手动释放该端口（在服务器上依次执行）──"
                if command -v ss > /dev/null 2>&1 && [ -n "$_eport" ]; then
                    yellow "     1) 查看占用者:  ss -tlnp | grep :${_eport}   （记下其中的 pid=xxx）"
                    yellow "     2) 确认后结束进程: kill <pid>   （若占用者是 nginx，请自查是不是您依赖的站点服务再停）"
                else
                    yellow "     1) 查看占用者:  lsof -i :${_eport:-端口}   （记下其中的 PID）"
                    yellow "     2) 确认后结束进程: kill <PID>"
                fi
                yellow "     或改用其他端口重装，例如: nginx_pt=18080 bash <(curl -Ls 安装地址) rep"
            fi
        } 2> /dev/null
        return 1
    fi
    sleep 1
    if sb_nginx_running; then
        echo ""
        debug_print green "✅ 沙箱 Nginx 服务已启动"
        return 0
    fi
    red "❌ 沙箱 Nginx 启动后立即退出（详见 $SB_NGINX_DIR/logs/error.log）"
    return 1
}

nginx_start() {
    start_nginx_service
}

# 清理「不受 pid 文件管理」的沙箱 Nginx 残留（孤儿 master）
#   触发场景：旧版卸载只按 pid 文件停进程，而 pid 文件在更早的清理里已被删，
#             于是 master 变成孤儿继续占着 nginx_pt / argo_pt；下次安装要 bind 同一端口
#             → 启动即失败，且状态判断也看不见它（没有 pid 文件）。
#   判定只看 exe 真实路径是否等于本项目 prefix 下的 nginx：
#     系统 / 宝塔 nginx 的 exe 是 /usr/sbin/nginx 等，绝不会被误杀。
sb_nginx_kill_orphan() {
    local pid exe hit="" _managed=""
    [ -s "$SB_NGINX_PID" ] && _managed="$(cat "$SB_NGINX_PID" 2> /dev/null | tr -d ' \r\n')"
    for pid in /proc/[0-9]*; do
        pid="${pid#/proc/}"
        [ -n "$pid" ] || continue
        exe="$(readlink "/proc/${pid}/exe" 2> /dev/null)" || continue
        case "$exe" in
            "$SB_NGINX_BIN" | "$SB_NGINX_BIN (deleted)") ;;
            *) continue ;;
        esac
        # 受管实例（pid 文件正指向它）及其 worker 交给 nginx_stop/服务管理器处理，这里不动
        if [ -n "$_managed" ] \
            && { [ "$pid" = "$_managed" ] || [ "$(_pid_ppid "$pid" 2> /dev/null)" = "$_managed" ]; }; then
            continue
        fi
        hit="${hit} ${pid}"
    done
    [ -n "${hit// /}" ] || return 0
    # 自家的孤儿 nginx 属正常清理对象，只在调试日志里留痕；
    # 卸载/重装时把内部步骤打成黄字会让用户以为出了问题。
    debug_log "  ↳ 发现不受 pid 文件管理的沙箱 Nginx 残留（pid:${hit}），静默清理"
    for pid in $hit; do
        kill -15 "$pid" 2> /dev/null || true
    done
    sleep 1
    for pid in $hit; do
        kill -0 "$pid" 2> /dev/null && kill -9 "$pid" 2> /dev/null || true
    done
    return 0
}

nginx_stop() {
    debug_log "【调试】nginx_stop：停止沙箱 Nginx"
    # 已托管时必须走服务管理器：直接对 master 发信号会被 systemd 的 Restart=always 立刻拉回来
    local _raw_rc=0
    _sb_nginx_stop_raw || _raw_rc=$?
    if [ "$_raw_rc" -eq 0 ]; then
        sleep 1
        rm -f "$SB_NGINX_PID" 2> /dev/null
        debug_log "【调试】nginx_stop：沙箱 Nginx 服务已停止（${SB_NGINX_SVC}）"
        return 0
    fi
    if [ "$_raw_rc" -eq 2 ]; then
        return 1
    fi
    local pid
    if [ -s "$SB_NGINX_PID" ]; then
        pid="$(cat "$SB_NGINX_PID" 2> /dev/null | tr -d ' \r\n')"
        # 只对「确实是 nginx」的 pid 动手；pid 被复用（重启后很常见）时直接清掉 pid 文件
        if [ -n "$pid" ] && kill -0 "$pid" 2> /dev/null && ! _pid_is_sb_nginx "$pid"; then
            yellow "  ↳ 沙箱 Nginx 的 pid 文件已失效（${pid} 已被其他进程占用），忽略"
            pid=""
        fi
        if [ -n "$pid" ] && kill -0 "$pid" 2> /dev/null; then
            if [ -x "$SB_NGINX_BIN" ] && [ -f "$SB_NGINX_CONF" ]; then
                "$SB_NGINX_BIN" -p "$SB_NGINX_DIR/" -c conf/nginx.conf -s quit > /dev/null 2>&1 || true
                # quit 优雅退出等待
                local _w=0
                while kill -0 "$pid" 2> /dev/null && [ "$_w" -lt 5 ]; do
                    sleep 1
                    _w=$((_w + 1))
                done
            fi
            # 仍未退出则只对该 pid 发 TERM（绝不按名 pkill）
            if kill -0 "$pid" 2> /dev/null; then
                kill -TERM "$pid" 2> /dev/null || true
                sleep 1
            fi
            # 最后兜底：仍存活才 KILL 该 pid
            if kill -0 "$pid" 2> /dev/null; then
                kill -KILL "$pid" 2> /dev/null || true
            fi
        fi
    fi
    rm -f "$SB_NGINX_PID" 2> /dev/null
    # 最后再兜一遍：pid 文件可能早就对不上真实进程（服务管理器删过/换过），
    # 只要还有本项目的 master 活着就说明没停干净，直接收掉，避免「说已停止其实还在跑」。
    _sb_nginx_reap_stray
    debug_log "【调试】nginx_stop：沙箱 Nginx 服务已停止"
    return 0
}

# 沙箱 nginx 是否正在监听指定端口（只认本脚本沙箱二进制，排除系统/宝塔 nginx）
_sb_nginx_listening_on() {
    local _port="${1:-}" _pid _exe
    case "$_port" in '' | *[!0-9]*) return 1 ;; esac
    for _pid in $(_listener_pids_of_port "$_port" 2> /dev/null); do
        _exe="$(readlink "/proc/$_pid/exe" 2> /dev/null)"
        case "$_exe" in
            "$SB_NGINX_BIN" | "$SB_NGINX_BIN (deleted)") return 0 ;;
        esac
    done
    return 1
}

# 重启沙箱 Nginx（配置热 reload 优先，失败则 stop+start）
nginx_restart() {
    debug_log "【调试】nginx_restart：重启沙箱 Nginx"
    if sb_nginx_running && [ -x "$SB_NGINX_BIN" ] && [ -f "$SB_NGINX_CONF" ]; then
        if "$SB_NGINX_BIN" -p "$SB_NGINX_DIR/" -c conf/nginx.conf -t > /dev/null 2>&1 \
            && "$SB_NGINX_BIN" -p "$SB_NGINX_DIR/" -c conf/nginx.conf -s reload > /dev/null 2>&1; then
            # reload 只是发 SIGHUP：新监听端口 bind 失败时 nginx 会继续用旧配置但命令仍返回 0，
            # 必须确认新端口确实由沙箱 nginx 监听，否则退回 stop+start（那里会给出占用诊断）
            local _np _ap _ok=0 _wait=0
            _np="$(_eff_nginx_pt)"
            _ap="$(_eff_argo_pt)"
            if printf '%s' "$_np" | grep -qE '^[0-9]+$' && printf '%s' "$_ap" | grep -qE '^[0-9]+$'; then
                while [ "$_wait" -lt 4 ]; do
                    if _sb_nginx_listening_on "$_np" && _sb_nginx_listening_on "$_ap"; then
                        _ok=1
                        break
                    fi
                    sleep 1
                    _wait=$((_wait + 1))
                done
            fi
            if [ "$_ok" = "1" ]; then
                echo
                green "✅ 沙箱 Nginx 服务已重载"
                return 0
            fi
            yellow "⚠️ Nginx 重载后新监听端口未生效（可能端口被占用），改为完整重启"
        fi
    fi
    nginx_stop || return 1
    nginx_start
}

# 检查沙箱 Nginx 状态
nginx_status() {
    if sb_nginx_running; then
        echo "Nginx：$(green "运行中（沙箱）")"
    elif [ -x "$SB_NGINX_BIN" ]; then
        echo "Nginx：$(red "已停止（沙箱）")"
    else
        echo "Nginx：$(yellow "未安装（沙箱）")"
    fi
}

# 确保 cloudflared 如果需要
ensure_cloudflared_if_needed() {
    # ✅ 仅当启用任一 argo=vmess/trojan/vless（支持多选）时才需要 cloudflared
    debug_log "【调试】ensure_cloudflared_if_needed：检查是否需要 cloudflared"
    if ! need_argo; then
        debug_log "【调试】ensure_cloudflared_if_needed：未启用 Argo（或未启用 vmess/trojan/vless），跳过 cloudflared 下载/安装"
        purple "ℹ️ 未启用 Argo（或未启用 vmess/trojan/vless），跳过 cloudflared 下载/安装"
        return 0
    fi
    debug_log "【调试】ensure_cloudflared_if_needed：需要 cloudflared，开始下载/安装"
    ensure_cloudflared || return 1
    return 0
}

# 确保 cloudflared
ensure_cloudflared() {
    debug_log "【调试】ensure_cloudflared：开始下载/安装 cloudflared"

    # 已存在 → 版本比对
    if [ -x "$SINGBOX_FOLDER_PATH/cloudflared" ]; then
        local local_ver latest_ver
        local_ver=$("$SINGBOX_FOLDER_PATH/cloudflared" --version 2>/dev/null | grep -oE '[0-9]{4}\.[0-9]+\.[0-9]+' | head -1)
        latest_ver=$(curl -sI --max-time 10 "https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-$cpu" 2>/dev/null | grep -i 'location:' | grep -oE '[0-9]{4}\.[0-9]+\.[0-9]+')
        if [ -n "$local_ver" ] && [ -n "$latest_ver" ] && [ "$local_ver" = "$latest_ver" ]; then
            green "✅ Cloudflared 已安装最新版 (v${local_ver})，跳过下载"
            printf '%s' "$local_ver" > "$CF_VER_FILE" 2> /dev/null || true
            return 0
        fi
        if [ -n "$latest_ver" ]; then
            yellow "Cloudflared 版本不匹配 (当前: ${local_ver:-unknown}，最新: ${latest_ver})，开始下载新版…"
        elif [ -n "$local_ver" ]; then
            yellow "Cloudflared 版本检查失败（网络问题），保留现有版本"
            return 0
        else
            yellow "现有 cloudflared 无法运行且版本检查失败，尝试重新下载…"
        fi
    fi

    debug_log "【调试】ensure_cloudflared：检查 cloudflared 是否已存在"
    yellow "下载 Cloudflared Argo 内核中…"
    local url out

    # 下面为备用链接，里面的版本为2026.11.0，当有latest问题在切回我的仓库去
    # url="https://github.com/jyucoeng/singbox-tools/releases/download/cloudflared/cloudflared-linux-$cpu";

    url="https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-$cpu"
    out="$SINGBOX_FOLDER_PATH/cloudflared"

    debug_log "【调试】ensure_cloudflared：下载 cloudflared 二进制文件，保存路径 $out"

    # ⚠️ 先下到临时文件，校验通过再 mv 覆盖：
    #    直接 -o "$out" 会就地截断正在运行的二进制（升级场景），
    #    而且 curl 没有 -f，404/502 的 HTML 错误页也会被当成「下载成功」写进去。
    local _cf_tmp="$out.new.$$"
    rm -f "$_cf_tmp" 2> /dev/null

    check_disk_space 80 || return 1

    # 直链 → cloudflare/cloudflared 的 API asset → 本仓库 cloudflared 固定版本资产（2026.11.0）
    if ! dl_github_release "cloudflare/cloudflared" "latest" "cloudflared-linux-$cpu" "$_cf_tmp"; then
        yellow "  官方直链与 API 均不可用，回落到本仓库固定版本资产…"
        dl_github_release "jyucoeng/singbox-tools" "cloudflared" "cloudflared-linux-$cpu" "$_cf_tmp" \
            || debug_log "【调试】ensure_cloudflared：三级回落全部失败"
    fi

    debug_log "【调试】ensure_cloudflared：检查 cloudflared 二进制文件是否下载成功"
    if [ ! -s "$_cf_tmp" ]; then
        debug_log "【调试】ensure_cloudflared：下载失败：文件为空"
        rm -f "$_cf_tmp" 2> /dev/null
        red "❌ 下载失败：文件为空（已保留原二进制）"
        return 1
    fi
    # 简单有效性校验：错误页/空壳不会是 ELF 可执行文件
    if command -v file > /dev/null 2>&1; then
        case "$(file -b "$_cf_tmp" 2> /dev/null)" in
            *ELF* | *executable* | *"Mach-O"*) : ;;
            *)
                rm -f "$_cf_tmp" 2> /dev/null
                red "❌ 下载内容不是可执行文件（可能是错误页），已保留原二进制"
                return 1
                ;;
        esac
    fi
    chmod +x "$_cf_tmp" 2> /dev/null
    out="$_cf_tmp"

    # 可选校验和（供应链加固）：设置 CLOUDFLARED_SHA256=<SHA256> 时强制校验下载文件
    if [ -n "${CLOUDFLARED_SHA256:-}" ]; then
        local _computed
        _computed="$(file_sha256 "$out")"
        if [ -z "$_computed" ] || [ "$_computed" != "$CLOUDFLARED_SHA256" ]; then
            red "❌ cloudflared SHA256 校验失败（期望 ${CLOUDFLARED_SHA256}，实际 ${_computed:-无法计算}）"
            rm -f "$out" 2> /dev/null
            return 1
        fi
        green "✅ cloudflared SHA256 校验通过"
    fi

    # 完整性校验（运行时）：确保不是 HTML 错误页 / 截断文件，且版本可解析
    if head -c 256 "$out" | grep -qiE '<!DOCTYPE|<html|404: Not Found' 2> /dev/null; then
        red "❌ 下载内容异常（疑似 HTML 错误页）：$out"
        rm -f "$out" 2> /dev/null
        return 1
    fi

    debug_log "【调试】ensure_cloudflared：设置 cloudflared 二进制文件权限"
    chmod +x "$out" || return 1

    # 校验二进制能运行且版本格式正确（cloudflared version 2026.11.0）
    if ! "$out" --version 2> /dev/null | grep -qE '[0-9]{4}\.[0-9]+\.[0-9]+'; then
        red "❌ cloudflared 二进制校验失败（无法运行或版本异常），可能下载损坏"
        rm -f "$out" 2> /dev/null
        return 1
    fi

    debug_log "【调试】ensure_cloudflared：cloudflared 二进制文件权限设置成功"
    # 先记录新版本号，但等二进制原子替换成功后再落盘版本缓存
    # （替换失败时保留旧二进制，缓存也必须仍是旧版本，避免菜单误显示新版本）
    local _cfv=""
    _cfv="$( "$out" --version 2> /dev/null | grep -oE '[0-9]{4}\.[0-9]+\.[0-9]+' | head -1 )"

    # 全部校验通过后才原子替换正式路径（此时才动线上二进制）
    mv -f "$out" "$SINGBOX_FOLDER_PATH/cloudflared" || { rm -f "$out" 2> /dev/null; red "❌ 安装 cloudflared 失败（无法覆盖 $SINGBOX_FOLDER_PATH/cloudflared）"; return 1; }
    chmod +x "$SINGBOX_FOLDER_PATH/cloudflared" 2> /dev/null || true
    [ -n "$_cfv" ] && printf '%s' "$_cfv" > "$CF_VER_FILE" 2> /dev/null || true
    return 0
}

# 生成 --ha-connections 参数（含前导空格）；非法值返回空串，交给 cloudflared 用默认值，
# 避免写出「启动即失败」的 unit / 命令行。
argo_ha_flag() {
    local n="${ARGO_HA_CONNECTIONS:-}"
    case "$n" in
        '' | *[!0-9]*) printf '' ;;
        *)
            if [ "$n" -ge 1 ] && [ "$n" -le 8 ]; then
                printf ' --ha-connections %s' "$n"
            else
                printf ''
            fi
            ;;
    esac
}

# 安装 Argo 服务（systemd）
install_argo_service_systemd() {
    local mode="$1" # json|token
    local token="$2"

    # 检查 systemd 是否存在
    if ! command -v systemctl > /dev/null 2>&1; then
        red "系统未检测到 systemd，跳过 systemd 服务安装！"
        return 1
    fi

    # 防注入：token 模式必须通过格式校验才能写进 systemd ExecStart
    if [ "$mode" != "json" ] && ! is_valid_argo_token "$token"; then
        red "❌ Argo token 格式非法，已中止写入 systemd 服务（防注入）"
        return 1
    fi

    # cloudflared 也是 Go 程序，同样是内存大户（Argo 隧道 + 默认 4 条 QUIC 边缘连接）。
    # 小内存机器上和 sb 一样给软/硬上限（GOMEMLIMIT / GOGC / GOMAXPROCS / MemoryMax）：
    #   - 边缘连接数不再跟着内存分支走，统一由顶部常量 ARGO_HA_CONNECTIONS 控制；
    #   - 连接数只影响边缘冗余，不影响能不能连上（断了会自动重连）。
    # 这里刻意不设 OOMScoreAdjust：
    #   - 它只在「整机 / 容器级 OOM」时参与挑受害者；argo 撞到自己 MemoryMax 时是
    #     cgroup 内部 OOM，组里只有它一个进程，设不设都是它自己死；
    #   - 真正决定 argo 会不会被杀的，是下面的 GOMEMLIMIT 和 MemoryMax；
    #   - 想恢复「整机吃紧先牺牲 argo」的话，在下面字符串里追加一行
    #     OOMScoreAdjust=500 即可（一行的事，随时可加）。
    local _argo_mem_conf="" _argo_ha="" _mem_kb=""
    _argo_ha="$(argo_ha_flag)"
    _mem_kb=$(awk '/^MemTotal:/{print $2}' /proc/meminfo 2>/dev/null)
    if [ -n "$_mem_kb" ] && [ "$_mem_kb" -lt 1048576 ]; then
        _argo_mem_conf="Environment=GOMEMLIMIT=$(( _mem_kb * 25 / 100 / 1024 ))MiB
Environment=GOGC=40
Environment=GOMAXPROCS=1"
        if has_memory_cgroup; then
            _argo_mem_conf="${_argo_mem_conf}
MemoryHigh=$(( _mem_kb * 30 / 100 / 1024 ))M
MemoryMax=$(( _mem_kb * 40 / 100 / 1024 ))M"
        fi
    fi

    if [ "$mode" = "json" ]; then
        debug_log "【调试】使用 json 模式安装 argo 服务(systemd)"

        ( umask 077; cat > /etc/systemd/system/argo.service << EOF
[Unit]
Description=argo service
After=network.target
# 同 sb.service：OOM 后无限重试，不撞启动频率限制
StartLimitIntervalSec=0

[Service]
Type=simple
NoNewPrivileges=yes
${_argo_mem_conf}
LimitNOFILE=65535
ExecStart=$SINGBOX_FOLDER_PATH/cloudflared tunnel --no-autoupdate --edge-ip-version auto${_argo_ha} --config $SINGBOX_FOLDER_PATH/tunnel.yml run
# 与 sb.service 同口径：固定隧道过去没有任何落盘，菜单[10]-2 与 stop_reason 全是空的
StandardOutput=append:$LOGS_DIR/argo.log
StandardError=append:$LOGS_DIR/argo.log
Restart=always
RestartSec=5s

[Install]
WantedBy=multi-user.target
EOF
        )
    else
        debug_log "【调试】使用 token 模式安装 argo 服务(systemd)"

        ( umask 077; cat > /etc/systemd/system/argo.service << EOF
[Unit]
Description=argo service
After=network.target
# 同 sb.service：OOM 后无限重试，不撞启动频率限制
StartLimitIntervalSec=0

[Service]
Type=simple
NoNewPrivileges=yes
${_argo_mem_conf}
LimitNOFILE=65535
ExecStart=$SINGBOX_FOLDER_PATH/cloudflared tunnel --no-autoupdate --edge-ip-version auto${_argo_ha} run --token "${token}"
StandardOutput=append:$LOGS_DIR/argo.log
StandardError=append:$LOGS_DIR/argo.log
Restart=always
RestartSec=5s

[Install]
WantedBy=multi-user.target
EOF
        )
    fi

    # token 模式的服务文件内含 cloudflared token（旧版默认 644 世界可读，任何本地用户可窃取）
    chmod 600 /etc/systemd/system/argo.service 2>/dev/null || true

    systemctl daemon-reload
    systemctl enable argo > /dev/null 2>&1
    systemctl is-enabled argo > /dev/null 2>&1 \
        || yellow "⚠ systemctl enable argo 失败，重启后 Argo 隧道可能不会自动拉起"
    # 覆盖安装必须 restart：start 对已 active 的单元是空操作，
    # 换了 tunnel token / tunnel.yml 后旧进程会继续按旧配置跑（与 sb.service 同理）
    if ! systemctl restart argo; then
        red "❌ Argo 服务启动失败（systemd），请查看：journalctl -u argo -n 50 --no-pager"
        return 1
    fi
    echo ""
    debug_print green "✅ Argo 服务已启动并成功设置开机自启动（systemd）"
    return 0
}

# 安装 Argo 服务（openrc）
install_argo_service_openrc() {
    local mode="$1" # json|token
    local token="$2"

    # 检查 openrc 是否存在
    if ! command -v rc-service > /dev/null 2>&1; then
        red "系统未检测到 openrc，跳过 openrc 服务安装！"
        return 1
    fi

    # 防注入：token 会写进 /etc/init.d/argo，由 openrc 当作 shell 脚本执行，必须校验格式
    if [ "$mode" != "json" ] && ! is_valid_argo_token "$token"; then
        red "❌ Argo token 格式非法，已中止写入 openrc 服务（防注入）"
        return 1
    fi

    local command_path="$SINGBOX_FOLDER_PATH/cloudflared"
    local args="" _argo_ha=""
    # 边缘连接数与 systemd 分支同源：统一由顶部常量 ARGO_HA_CONNECTIONS 控制
    _argo_ha="$(argo_ha_flag)"

    if [ "$mode" = "json" ]; then
        debug_log "【调试】使用 json 模式安装 argo 服务(openrc)"
        args="tunnel --no-autoupdate --edge-ip-version auto${_argo_ha} --config $SINGBOX_FOLDER_PATH/tunnel.yml run"
    else
        debug_log "【调试】使用 token 模式安装 argo 服务(openrc)"
        # OpenRC 会 eval command_args：token 必须用单引号包裹（校验器已拒绝单引号/空白/控制字符），
        # 否则 token 里的 ; | & < > 等会被 shell 当语法执行（root 命令注入）
        args="tunnel --no-autoupdate --edge-ip-version auto${_argo_ha} run --token '${token}'"
    fi

    # 与 sb 服务同理：用 supervise-daemon 托管，cloudflared 掉线/被杀后自动重启
    local _argo_sup_conf
    if command -v supervise-daemon > /dev/null 2>&1; then
        _argo_sup_conf='supervisor="supervise-daemon"
respawn_delay=5
respawn_max=0
respawn_period=60
output_log="'"$LOGS_DIR"'/argo.log"
error_log="'"$LOGS_DIR"'/argo.log"'
    else
        _argo_sup_conf='command_background=yes'
    fi
    ( umask 077; cat > /etc/init.d/argo << EOF
#!/sbin/openrc-run
description="argo service"
command="${command_path}"
command_args="${args}"
pidfile="/run/argo.pid"
${_argo_sup_conf}
# 小内存机器：给 cloudflared 的 Go 运行时软上限（与 systemd 分支口径一致）
_mem_kb=\$(awk '/^MemTotal:/{print \$2}' /proc/meminfo 2>/dev/null)
[ -z "\$GOMEMLIMIT" ] && [ -n "\$_mem_kb" ] && [ "\$_mem_kb" -lt 1048576 ] && export GOMEMLIMIT=\$(( _mem_kb * 25 / 100 / 1024 ))MiB
[ -z "\$GOMAXPROCS" ] && [ -n "\$_mem_kb" ] && [ "\$_mem_kb" -lt 1048576 ] && export GOMAXPROCS=1
depend() { need net; }
EOF
    )

    # token 模式的服务文件内含 cloudflared token，收紧权限再赋可执行（700）
    chmod 600 /etc/init.d/argo 2>/dev/null || true
    chmod +x /etc/init.d/argo
    if [ "${DEBUG_FLAG:-0}" = "1" ]; then
        rc-update add argo default
        rc-service argo restart || {
            red "❌ Argo 服务启动失败（openrc），请查看：$LOGS_DIR/argo.log"
            return 1
        }
    else
        rc-update add argo default > /dev/null 2>&1
        if ! rc-service argo restart > /dev/null 2>&1; then
            red "❌ Argo 服务启动失败（openrc），请查看：$LOGS_DIR/argo.log"
            return 1
        fi
    fi
    [ -e /etc/runlevels/default/argo ] \
        || yellow "⚠ rc-update add argo 失败，重启后 Argo 隧道可能不会自动拉起"
    debug_print green "✅ Argo 服务已成功安装并启动（openrc）"
    return 0
}

# 定位临时 Argo 隧道进程（cloudflared tunnel --url）：优先 logs/argo.pid，失效时按 /proc 扫描。
# 只认 comm=cloudflared 且命令行含 "tunnel --url" 的进程，避免把固定隧道或管理员命令行误认成临时隧道。
_argo_pid() {
    local _p="" _q _c _bin="$SINGBOX_FOLDER_PATH/cloudflared" _bin_real="" _exe=""
    _bin_real="$(readlink -f "$_bin" 2> /dev/null || printf '%s' "$_bin")"
    [ -n "$_bin_real" ] || _bin_real="$_bin"
    if [ -s "$LOGS_DIR/argo.pid" ]; then
        _p="$(tr -dc '0-9' < "$LOGS_DIR/argo.pid" 2> /dev/null)"
    fi
    if [ -n "$_p" ]; then
        if ! kill -0 "$_p" 2> /dev/null || [ ! -r "/proc/$_p/cmdline" ] \
            || [ "$(cat "/proc/$_p/comm" 2> /dev/null)" != "cloudflared" ]; then
            _p=""
        else
            _exe="$(readlink "/proc/$_p/exe" 2> /dev/null)"
            case "$_exe" in
                "$_bin" | "$_bin (deleted)" | "$_bin_real" | "$_bin_real (deleted)") : ;;
                *) _p="" ;;
            esac
        fi
    fi
    if [ -n "$_p" ]; then
        _c="$(tr '\0' ' ' < "/proc/$_p/cmdline" 2> /dev/null)"
        case "$_c" in
            *"tunnel --url"*) : ;;
            *) _p="" ;;
        esac
    fi
    if [ -z "$_p" ]; then
        for _q in /proc/[0-9]*; do
            _q="${_q#/proc/}"
            [ "$(cat "/proc/$_q/comm" 2> /dev/null)" = "cloudflared" ] || continue
            [ -r "/proc/$_q/cmdline" ] || continue
            _exe="$(readlink "/proc/$_q/exe" 2> /dev/null)"
            case "$_exe" in
                "$_bin" | "$_bin (deleted)" | "$_bin_real" | "$_bin_real (deleted)") : ;;
                *) continue ;;
            esac
            _c="$(tr '\0' ' ' < "/proc/$_q/cmdline" 2> /dev/null)"
            case "$_c" in
                *"tunnel --url"*) _p="$_q"; break ;;
            esac
        done
    fi
    printf '%s' "$_p"
}

# 固定 Argo 隧道进程是否存活：必须匹配当前固定模式（JSON 的 --config .../tunnel.yml
# 或 Token 的 --token），不能只看「有 cloudflared 进程」—— 临时隧道进程或正在退出的旧进程
# 会让固定隧道启动失败的检查误判为成功。
_fixed_argo_running() {
    local _p _c _bin="$SINGBOX_FOLDER_PATH/cloudflared" _mode=""
    if [ -s "$SINGBOX_FOLDER_PATH/tunnel.yml" ]; then
        _mode="json"
    elif [ -s "$SINGBOX_FOLDER_PATH/sbargotoken" ]; then
        _mode="token"
    else
        return 1
    fi
    for _p in $(_sb_bin_pids cloudflared "$_bin" 2> /dev/null); do
        [ -r "/proc/$_p/cmdline" ] || continue
        _c="$(tr '\0' ' ' < "/proc/$_p/cmdline" 2> /dev/null)"
        case "$_c" in *"tunnel --url"*) continue ;; esac
        if [ "$_mode" = "json" ]; then
            case "$_c" in
                *"--config $SINGBOX_FOLDER_PATH/tunnel.yml"*) return 0 ;;
            esac
        else
            case "$_c" in
                *"run --token"* | *"tunnel"*"--token"*) return 0 ;;
            esac
        fi
    done
    return 1
}

# 无守护进程启动 Argo
start_argo_no_daemon() {
    local mode="$1"
    local token="$2"
    local port="$3"
    local _argo_ha="" _mem_kb="" _argo_bg=""
    mkdir -p "$LOGS_DIR" 2> /dev/null
    # 三种隧道模式共用 argo.log，启动前只保留一份上一轮日志（cloudflared 静默退出最常见）
    log_keep_prev "$LOGS_DIR/argo.log"

    # 与 systemd/openrc 分支同口径：连接数由常量统一控制，小内存只压 Go 堆上限
    _argo_ha="$(argo_ha_flag)"
    _mem_kb=$(awk '/^MemTotal:/{print $2}' /proc/meminfo 2>/dev/null)
    if [ -n "$_mem_kb" ] && [ "$_mem_kb" -lt 1048576 ]; then
        [ -z "${GOMEMLIMIT:-}" ] && export GOMEMLIMIT="$(( _mem_kb * 25 / 100 / 1024 ))MiB"
        [ -z "${GOMAXPROCS:-}" ] && export GOMAXPROCS=1
    fi

    # 记录启动前 argo.log 的字节数：wait_and_check_argo 只认这之后新增的域名，
    # 否则日志里上一次隧道的死域名会被立刻当成"本次已生成"（3.2.79 及更早的 bug）
    ARGO_LOG_OFF="$(wc -c < "$LOGS_DIR/argo.log" 2> /dev/null || echo 0)"

    if [ "$mode" = "json" ]; then
        debug_log "【调试】使用 json 模式，nohup 启动 argo"
        nohup "$SINGBOX_FOLDER_PATH/cloudflared" tunnel \
            --no-autoupdate \
            --edge-ip-version auto${_argo_ha} \
            --config "$SINGBOX_FOLDER_PATH/tunnel.yml" run \
            >> "$LOGS_DIR/argo.log" 2>&1 &
        _argo_bg=$!
    elif [ -n "$token" ]; then
        debug_log "【调试】使用 token 模式，nohup 启动 argo"
        nohup "$SINGBOX_FOLDER_PATH/cloudflared" tunnel \
            --no-autoupdate \
            --edge-ip-version auto${_argo_ha} run \
            --token "$token" \
            >> "$LOGS_DIR/argo.log" 2>&1 &
        _argo_bg=$!
    else
        debug_log "【调试】使用 URL 模式，nohup 启动 argo"
        nohup "$SINGBOX_FOLDER_PATH/cloudflared" tunnel \
            --url "http://localhost:${port}" \
            --edge-ip-version auto${_argo_ha} \
            --no-autoupdate \
            >> "$LOGS_DIR/argo.log" 2>&1 &
        _argo_bg=$!
    fi
    if [ -n "$_argo_bg" ]; then
        printf '%s\n' "$_argo_bg" > "$LOGS_DIR/argo.pid" 2> /dev/null
        chmod 600 "$LOGS_DIR/argo.pid" 2> /dev/null || true
    fi
}

# 等待并检查 Argo
wait_and_check_argo() {
    local argo_tunnel_type="${1:-临时}" # 第一个参数：隧道类型（固定/临时）
    local argo_log="$LOGS_DIR/argo.log"
    local ym_log="$SINGBOX_FOLDER_PATH/argo_domain"
    local argodomain=""
    local i=0
    local max_wait=30

    # ✅ 没启用 argo：直接跳过
    if ! need_argo; then
        purple "ℹ️ 未启用 Argo，跳过 Argo 域名检查"
        return 0
    fi

    # ✅ 规范化隧道类型
    case "$argo_tunnel_type" in
        固定 | fixed | FIXED) argo_tunnel_type="固定" ;;
        临时 | temp | temporary | "") argo_tunnel_type="临时" ;;
        *)
            yellow "❗ 未知隧道类型：${argo_tunnel_type}，按【临时】处理" >&2
            argo_tunnel_type="临时"
            ;;
    esac

    # ✅ 固定 Argo：域名只允许来自 ARGO_DOMAIN 或 argo_domain
    if [ "$argo_tunnel_type" = "固定" ]; then
        if [ -n "${ARGO_DOMAIN}" ]; then
            argodomain="${ARGO_DOMAIN}"
        elif [ -s "$ym_log" ]; then
            argodomain="$(tail -n1 "$ym_log" 2> /dev/null | tr -d '\r\n')"
        fi

        # 校验：必须是通过 is_valid_domain 的合法域名（防注入）
        if [ -n "$argodomain" ] && is_valid_domain "$argodomain"; then
            if ! sb_write_atomic "$ym_log" "$argodomain" 600; then
                red "❌ 写入固定 Argo 域名文件失败：$ym_log" >&2
                return 1
            fi
            export ARGO_DOMAIN="$argodomain"
            # 固定隧道也要确认 cloudflared 进程确实存活（Type=simple restart 返回 0
            # 不代表进程没有立刻因 token/配置错误退出）
            local _fi=0
            while [ "$_fi" -lt 5 ]; do
                _fixed_argo_running && break
                sleep 1
                _fi=$((_fi + 1))
            done
            if ! _fixed_argo_running; then
                red "❌ 固定 Argo 隧道进程未运行（或仍在跑旧/临时隧道），请查看：$LOGS_DIR/argo.log"
                return 1
            fi
            purple "✅ 固定 Argo 域名：$ARGO_DOMAIN"
            return 0
        fi

        red "❌ 固定 Argo 模式未获取到域名，请设置 ARGO_DOMAIN 或写入 $ym_log"
        return 1
    fi

    # ✅ 临时 Argo：只认「本次启动之后」新增的日志；等不到就重启隧道重试，不一次就放弃
    # 老逻辑用 tail -n1 读整份 argo.log（只追加、几乎不轮转），新隧道的域名要 5~12 秒后才打印，
    # 于是第一回取到的必然是上一轮的死域名并立刻 return → 节点/订阅全写成旧域名。
    # 3.2.83：cloudflared 偶发启动失败 / 连不上 CF 边缘时默认重试 ARGO_WAIT_TRIES（5）次；
    # 并且不再「退回日志最后一条」——临时隧道场景下那条必然是上一轮已经失效的死域名。
    local _off="" _cand="" _csz="" _att=1 _tries="${ARGO_WAIT_TRIES:-5}" _apid="" _aport=""
    case "$_tries" in '' | *[!0-9]*) _tries=5 ;; esac
    [ "$_tries" -lt 1 ] && _tries=1
    while [ "$_att" -le "$_tries" ]; do
        _off="${ARGO_LOG_OFF:-}"
        [ -z "$_off" ] && [ -s "$argo_log" ] && _off="$(wc -c < "$argo_log" 2> /dev/null || echo 0)"
        [ -z "$_off" ] && _off=0
        if [ "$_att" -eq 1 ]; then
            yellow "⏳ 正在等待临时 Argo 域名生成（trycloudflare.com）..."
        else
            yellow "🔄 第 ${_att}/${_tries} 次尝试：等待临时 Argo 域名生成（每轮最多 ${max_wait}s）..."
        fi
        i=0
        while [ "$i" -lt "$max_wait" ]; do
            sleep 1
            i=$((i + 1))
            _cand=""
            if [ -s "$argo_log" ]; then
                # 日志轮转是 copy-truncate（同一个 inode 被清空）：当前大小小于起点 = 刚轮转过，
                # 起点必须归零，否则 tail -c +N 在空文件上永远没输出，白等满一整轮
                _csz="$(wc -c < "$argo_log" 2> /dev/null || echo 0)"
                case "$_csz" in '' | *[!0-9]*) _csz=0 ;; esac
                [ "$_off" -gt "$_csz" ] && _off=0
                # 只看增量：历史域名不会再被误判成「本次已生成」
                _cand="$(tail -c +$((_off + 1)) "$argo_log" 2> /dev/null \
                    | grep -aoE '[a-zA-Z0-9.-]+\.trycloudflare\.com' | grep -av '^api\.trycloudflare\.com$' | tail -n1)"
            fi
            if [ -n "$_cand" ]; then
                if ! sb_write_atomic "$ym_log" "$_cand" 600; then
                    red "❌ 写入临时 Argo 域名文件失败：$ym_log" >&2
                    return 1
                fi
                export ARGO_DOMAIN="$_cand"
                ARGO_LOG_OFF=""
                green "✅ 临时 Argo 域名：$ARGO_DOMAIN"
                return 0
            fi
        done
        _att=$((_att + 1))
        [ "$_att" -gt "$_tries" ] && break
        # 本轮没等到：只杀「我们自己的」临时隧道再重拉（_argo_pid 只认 tunnel --url，碰不到固定隧道）
        _apid="$(_argo_pid)"
        if [ -n "$_apid" ]; then
            kill "$_apid" 2> /dev/null || true
            yellow "⚠ 本轮未拿到域名，已结束临时隧道进程 ${_apid}，重拉后再试"
        else
            yellow "⚠ 本轮未拿到域名，未发现运行中的临时隧道，直接重拉"
        fi
        rm -f "$LOGS_DIR/argo.pid" 2> /dev/null || true
        sleep 2
        _aport="$(_eff_argo_pt)"
        [ -z "$_aport" ] && _aport="$ARGO_DEFAULT_PORT"
        start_argo_no_daemon "temp" "" "$_aport"
    done

    ARGO_LOG_OFF=""
    red "❌ 连续 ${_tries} 次未能获取临时 Argo 域名（cloudflared 未启动成功或连不上 Cloudflare，日志：${argo_log}）"
    return 1
}

# _legacy 后安装收尾
post_install_finalize_legacy() {
    # 用“最多等待 10 秒 + 检测到就立刻继续”替代固定 sleep；按 /proc/<pid>/exe 精确识别本脚本进程
    local _up=0 i
    for i in 1 2 3 4 5 6 7 8 9 10; do
        if [ -n "$(_sb_bin_pids sing-box "$SINGBOX_FOLDER_PATH/sing-box")" ] \
            || [ -n "$(_sb_bin_pids cloudflared "$SINGBOX_FOLDER_PATH/cloudflared")" ]; then
            _up=1
            break
        fi
        sleep 1
    done
    echo

    # 只要本脚本的 sing-box 或 cloudflared 进程存在，认为安装启动成功
    if [ "$_up" = "1" ] \
        || [ -n "$(_sb_bin_pids sing-box "$SINGBOX_FOLDER_PATH/sing-box")" ] \
        || [ -n "$(_sb_bin_pids cloudflared "$SINGBOX_FOLDER_PATH/cloudflared")" ]; then
        white "✅ 安装完成：已检测到 sing-box/cloudflared 正在运行"
        # ❗ legacy 收尾：这里只做检测与提示，不做快捷方式/下载主脚本/写 PATH/建软链
        return 0
    fi

    red "❌ 未检测到 sing-box/cloudflared 运行，安装可能未成功"
    return 1
}

# 确保 Nginx 如果需要
ensure_nginx_if_needed() {
    # ✅ 需要 Nginx 的条件：
    # 1) 订阅开启 subscribe=true
    # 2) 启用 argo（vmess/trojan/vless）
    # 3) 启用 ws+tls+cdn 直连（ws_cdn 非空）：客户端经 CDN → nginx 反代
    local need_nginx=false

    if is_true "$(get_subscribe_flag)"; then
        need_nginx=true
    fi

    if need_argo; then
        need_nginx=true
    fi

    # 注意：ws_cdn 可能只落盘在文件里（菜单改完、环境变量没传），这里要用 ws_cdn_val 兜底读文件
    if [ -n "$(ws_cdn_val ws_cdn)" ]; then
        need_nginx=true
    fi

    # ✅ 不需要 nginx：既不安装，也不启动；若旧配置的沙箱 nginx 还在跑则停掉，
    #    同时清理旧订阅文件/配置并取消开机自启，避免旧的 /sub/<uuid> 入口在重启后重新暴露
    if ! $need_nginx; then
        # 旧版（2.0.x）可能还在系统 nginx 里留有 singbox.conf：即使本次不需要 Nginx，
        # 也要清掉并平滑 reload，否则旧 /sub 入口和端口占用会一直残留
        cleanup_legacy_system_nginx_conf
        if [ -x "$SB_NGINX_BIN" ] && sb_nginx_running; then
            yellow "ℹ️ subscribe 未开启且未启用 Argo 和 ws_cdn，停止沙箱 Nginx（旧订阅入口不再可用）"
            if ! nginx_stop > /dev/null 2>&1; then
                red "❌ 需要停用沙箱 Nginx，但停止失败（旧订阅入口可能仍可用），请检查 $SB_NGINX_DIR/logs/error.log"
                return 1
            fi
        else
            purple "ℹ️ subscribe 未开启且未启用 Argo 和 ws_cdn，跳过 Nginx 安装/配置/启动"
        fi
        if ! rm -f "$SB_NGINX_SUB_CONF" "$SB_NGINX_PID" /var/www/singbox/sub.txt 2> /dev/null; then
            red "❌ 清理旧订阅配置/文件失败：$SB_NGINX_SUB_CONF 或 /var/www/singbox/sub.txt"
            return 1
        fi
        if _sb_nginx_unit_exists; then
            if has_systemd; then
                systemctl disable "$SB_NGINX_SVC" > /dev/null 2>&1 || true
            elif command -v rc-update > /dev/null 2>&1; then
                rc-update del "$SB_NGINX_SVC" default > /dev/null 2>&1 || true
            fi
        fi
        return 0
    fi

    # ✅ 需要 nginx：安装沙箱二进制（同版本已存在会跳过下载）
    install_nginx_pkg || {
        red "❌ 沙箱 Nginx 安装失败"
        return 1
    }

    # ✅ 需要 nginx：生成配置（你原来的逻辑）
    setup_nginx_subscribe || return 1

    # ✅ 建服务托管 unit（配置已就位）：随开机自启 + 被杀自动拉起
    install_nginx_unit 2> /dev/null || true

    # ✅ 只有订阅开启时准备 sub.txt；已存在的订阅文件保留到重新生成时
    #    原子替换，避免后续节点生成失败时把原本可用的订阅清空
    if is_true "$(get_subscribe_flag)"; then
        [ -e /var/www/singbox/sub.txt ] || : > /var/www/singbox/sub.txt
    fi

    # ✅ 启动 / 重载 nginx
    #    setup_nginx_subscribe 刚整份重写了 conf.d；若 nginx 已在运行，只调 start_nginx_service
    #    会因「已在运行」直接 return 0（配置不生效）→ 必须走 restart 重载。
    #    同时把失败码透传给调用方（ins 里是 `ensure_nginx_if_needed || exit 1`），
    #    否则启动失败被吞掉，最后仍然打印「安装完成」，用户拿到 404 的订阅地址。
    if sb_nginx_running; then
        nginx_restart || return 1
    else
        start_nginx_service || return 1
    fi
    return 0
}

# 2) 工具函数：去掉所有外层 []（支持 [[v6]] 这种奇葩情况），并去空白/换行
strip_ip_brackets_all() {
    local s="${1:-}"
    s="$(printf '%s' "$s" | tr -d ' \t\r\n')"
    # 反复剥离最外层 []
    while [ -n "$s" ] && [ "${s#\[}" != "$s" ] && [ "${s%\]}" != "$s" ]; do
        s="${s#[}"
        s="${s%]}"
        s="$(printf '%s' "$s" | tr -d ' \t\r\n')"
    done
    printf '%s' "$s"
}

#工具函数：判断 IP 合法（宽松 IPv6：含冒号）
is_valid_ip_simple() {
    local ip
    ip="$(strip_ip_brackets_all "${1:-}")"

    [ -n "$ip" ] || return 1

    # IPv4
    if echo "$ip" | grep -qE '^([0-9]{1,3}\.){3}[0-9]{1,3}$'; then
        return 0
    fi

    # IPv6：包含冒号就是 IPv6（宽松判断，脚本内部用足够安全）
    if echo "$ip" | grep -q ':'; then
        return 0
    fi

    return 1
}

# 严格校验（菜单手动输入用）：IPv4 每段 0-255；IPv6 合法十六进制分组/:: 压缩
_is_valid_ipv4_strict() {
    local ip="${1:-}" o1 o2 o3 o4 o
    printf '%s' "$ip" | grep -qE '^([0-9]{1,3}\.){3}[0-9]{1,3}$' || return 1
    IFS='.' read -r o1 o2 o3 o4 <<< "$ip"
    for o in "$o1" "$o2" "$o3" "$o4"; do
        case "$o" in '' | *[!0-9]*) return 1 ;; esac
        [ "${#o}" -le 3 ] || return 1
        [ "$((10#$o))" -le 255 ] || return 1
    done
    return 0
}

_is_valid_ipv6_strict() {
    local ip="${1:-}"
    # "::" 是未指定地址，不能当作服务器/CDN 主机使用
    [ "$ip" = "::" ] && return 1
    printf '%s' "$ip" | grep -q ':' || return 1
    printf '%s' "$ip" | grep -qE '^[0-9a-fA-F:]+$' || return 1
    printf '%s' "$ip" | awk '
        {
            ip=$0
            if (ip ~ /:::/) exit 1
            n=split(ip, a, "::")
            if (n > 2) exit 1
            total=0
            for (i=1; i<=n; i++) {
                if (a[i] == "") continue
                m=split(a[i], b, ":")
                for (j=1; j<=m; j++) {
                    if (length(b[j]) < 1 || length(b[j]) > 4 || b[j] ~ /[^0-9a-fA-F]/) exit 1
                }
                total += m
            }
            if (n == 2) { if (total > 7) exit 1 } else { if (total != 8) exit 1 }
            exit 0
        }'
}

is_valid_ip_strict() {
    local s
    s="$(strip_ip_brackets_all "${1:-}")"
    [ -n "$s" ] || return 1
    case "$s" in
        *:*) _is_valid_ipv6_strict "$s" ;;
        *) _is_valid_ipv4_strict "$s" ;;
    esac
}

# CDN 优选地址：合法域名或 IPv4/IPv6（IPv6 可带 []）
is_valid_host_or_ip() {
    local _h="${1:-}"
    [ -n "$_h" ] || return 1
    case "$_h" in *[[:space:]]*) return 1 ;; esac
    _h="$(strip_ip_brackets_all "$_h")"
    [ -n "$_h" ] || return 1
    is_valid_domain "$_h" || is_valid_ip_strict "$_h"
}

# 4) 工具函数：输出写入 server_ip 的最终形式（IPv6 自动加 []）
format_ip_for_log() {
    local ip
    ip="$(strip_ip_brackets_all "${1:-}")"
    [ -n "$ip" ] || return 1
    if echo "$ip" | grep -q ':'; then
        printf '[%s]' "$ip"
    else
        printf '%s' "$ip"
    fi
}

# =========================
# 地址可用性判断：节点链接里只能放「公网可入站」的地址
#   反面教材：IPv6-only 机器 + WARP 提供 IPv4，出口是 104.28.x.x（Cloudflare）——
#   拿它当节点地址，客户端连到的是 CDN 边缘节点，永远连不回来。
#   CGNAT(100.64/10)、私有段同理。这里全是纯本地计算，不联网。
# =========================
# IPv4 是否落在某个 CIDR 里（纯 awk 整数运算，busybox awk 也能跑）
_ipv4_in_cidr() {
    local _ip="${1:-}" _cidr="${2:-}"
    [ -n "$_ip" ] && [ -n "$_cidr" ] || return 1
    awk -v ip="$_ip" -v cidr="$_cidr" 'BEGIN {
        n = split(cidr, a, "/"); if (n != 2) exit 1
        base = a[1]; pref = a[2] + 0
        if (pref < 0 || pref > 32) exit 1
        ni = split(ip, i, "."); nb = split(base, b, ".")
        if (ni != 4 || nb != 4) exit 1
        ipn = 0; basen = 0
        for (k = 1; k <= 4; k++) { ipn = ipn * 256 + i[k]; basen = basen * 256 + b[k] }
        if (pref == 0) exit 0
        sh = 2 ^ (32 - pref)
        if (int(ipn / sh) == int(basen / sh)) exit 0
        exit 1
    }' 2> /dev/null
}

# IPv4 是否是「公网可入站」地址：排除私有段 / CGNAT / 保留段 / 已知 CDN 段（WARP 出口多为 Cloudflare）
_ipv4_is_public() {
    local _ip="${1:-}" _c
    printf '%s' "$_ip" | grep -qE '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$' || return 1
    for _c in \
        0.0.0.0/8 10.0.0.0/8 100.64.0.0/10 127.0.0.0/8 169.254.0.0/16 \
        172.16.0.0/12 192.0.0.0/24 192.0.2.0/24 192.88.99.0/24 192.168.0.0/16 \
        198.18.0.0/15 198.51.100.0/24 203.0.113.0/24 224.0.0.0/4 240.0.0.0/4 \
        103.21.244.0/22 103.22.200.0/22 103.31.4.0/22 104.16.0.0/13 104.24.0.0/14 \
        104.28.0.0/14 108.162.192.0/18 131.0.72.0/22 141.101.64.0/18 162.158.0.0/15 \
        172.64.0.0/13 172.68.0.0/16 173.245.48.0/20 188.114.96.0/20 \
        190.93.240.0/20 197.234.240.0/22 198.41.128.0/17 \
        151.101.0.0/16 199.232.0.0/16; do
        _ipv4_in_cidr "$_ip" "$_c" && return 1
    done
    return 0
}

# IPv6 是否是「公网可入站」地址：排除回环 / 链路本地 / ULA / 站点本地 / 组播 / 文档段
_ipv6_is_global() {
    local _ip="${1:-}" _l
    printf '%s' "$_ip" | grep -q ':' || return 1
    _l="$(printf '%s' "$_ip" | tr 'A-Z' 'a-z')"
    case "$_l" in
        # 未指定/回环/IPv4 映射等 ::/96 段都不是可入站的公网服务器地址
        ::*) return 1 ;;
        fe8* | fe9* | fea* | feb*) return 1 ;;
        fc* | fd*) return 1 ;;
        fec* | fed* | fee* | fef*) return 1 ;;
        ff*) return 1 ;;
        2001:db8*) return 1 ;;
    esac
    return 0
}

# 写入服务器 IP（IPv6 自动加 []，根据ipzz参数来决定写入哪一个ip，当有out_ip时，优先写入out_ip）
write_server_ip() {
    # 1) 读取偏好：优先用传参，其次 ipzz，再其次 ippz（兼容你现在脚本变量名）
    local ipzz_local="${1:-${ipzz:-${ippz:-}}}"

    debug_log "【调试】pick_server_ip_for_install：ipzz_local=$ipzz_local"

    # 5) 拿到本机 v4 / v6（复制 ipchange 的“check + 拆分”核心逻辑，不调用 ipchange）
    local v4v6_result v4_local v6_local
    v4v6_result="$(check_ip_connectivity "$v46url")"
    debug_log "【调试】check_ip_connectivity：v4v6_result=$v4v6_result"

    # 兼容输出里有换行/多空格：压成一行再拆
    IFS='|' read -r v4_local v6_local << EOF
$(printf '%s' "$v4v6_result" | tr -d '\r\n')
EOF
    v4_local="${v4_local:-}"
    v6_local="${v6_local:-}"

    debug_log "【调试】pick_server_ip_for_install：v4_local=${v4_local}，v6_local=${v6_local}"

    # 6) 根据 ipzz/ippz 选择 prefer_ip -> server_ip（先不加括号，统一用“裸 IP”比较）
    local prefer_ip server_ip
    case "$ipzz_local" in
        4) prefer_ip="$v4_local" ;;
        6) prefer_ip="$v6_local" ;;
        *)
            # 自动模式优先 IPv4，但 v4 必须是真的合法 IP；不能只因非空就采用（可能是代理/门户错误页）
            if is_valid_ip_strict "$(strip_ip_brackets_all "$v4_local")"; then
                prefer_ip="$v4_local"
            else
                prefer_ip="${v6_local:-$v4_local}"
            fi
            ;;
    esac

    debug_log "【调试】pick_server_ip_for_install：prefer_ip=$prefer_ip"

    # 去掉乱七八糟的中括号
    server_ip="$(strip_ip_brackets_all "$prefer_ip")"

    debug_log "【调试】pick_server_ip_for_install：去除乱七八糟的中括号后,server_ip=$server_ip"

    # 7) 若 prefer_ip 为空/不合法：兜底抓公网（2 秒超时，wget 重试 2 次）
    #    必须尊重显式 IP 偏好：ippz=4 只抓 IPv4、ippz=6 只抓 IPv6；自动模式才先 v4 再 v6。
    #    旧实现无条件先 curl -s4 再 curl -s6，导致显式 ippz=4/6 在其地址族不可用时仍写入另一族地址。
    if [ -z "$server_ip" ] || ! is_valid_ip_strict "$server_ip"; then
        debug_log "【调试】pick_server_ip_for_install：prefer_ip 为空或不合法，开始兜底抓公网"
        local serip_raw=""
        case "$ipzz_local" in
            4)
                serip_raw="$(
                    (curl -s4m2 -k "$v46url" 2> /dev/null) || (wget -4 -qO- --timeout=2 --tries=2 "$v46url" 2> /dev/null)
                )"
                debug_log "【调试】pick_server_ip_for_install：ippz=4，仅兜底抓公网 IPv4，serip_raw=$serip_raw"
                ;;
            6)
                serip_raw="$(
                    (curl -s6m2 -k "$v46url" 2> /dev/null) || (wget -6 -qO- --timeout=2 --tries=2 "$v46url" 2> /dev/null)
                )"
                debug_log "【调试】pick_server_ip_for_install：ippz=6，仅兜底抓公网 IPv6，serip_raw=$serip_raw"
                ;;
            *)
                serip_raw="$(
                    (curl -s4m2 -k "$v46url" 2> /dev/null) || (wget -4 -qO- --timeout=2 --tries=2 "$v46url" 2> /dev/null)
                )"
                debug_log "【调试】pick_server_ip_for_install：自动模式先兜底抓公网 IPv4，serip_raw=$serip_raw"
                # v4 返回非空但非法（错误页/HTML/代理提示）时也必须回退 IPv6，不能只看是否为空
                if [ -z "$serip_raw" ] || ! is_valid_ip_strict "$(strip_ip_brackets_all "$serip_raw")"; then
                    serip_raw="$(
                        (curl -s6m2 -k "$v46url" 2> /dev/null) || (wget -6 -qO- --timeout=2 --tries=2 "$v46url" 2> /dev/null)
                    )"
                    debug_log "【调试】pick_server_ip_for_install：IPv4 为空或非法，抓公网 IPv6 结束，serip_raw=$serip_raw"
                fi
                ;;
        esac
        server_ip="$(strip_ip_brackets_all "$serip_raw")"
        debug_log "【调试】pick_server_ip_for_install：最终抓取的公网IP,server_ip=$server_ip"
    fi

    # 7-1) 出口 IPv4 若是三大 CDN（Cloudflare / Fastly / Akamai）的地址，说明 v4 出口被
    #      WARP / 云厂商 NAT 之类代理了：拿它当节点地址，客户端连到的是 CDN 边缘节点而不是
    #      本机，节点必然不通。此时若有可用 v6 就改用 v6。
    #      - 显式 ippz=4：尊重用户选择，保留 v4，只告警
    #      - 自动：v4 命中 CDN 且有 v6 → 改用 v6；无 v6 → 保留 v4 并告警
    #      - 查询失败（ip-api 不可达）时用本地保留/CGNAT/CDN 地址段判断兜底
    local _cdn_vendor="" _v4_issue=""
    if [ -n "$server_ip" ] && _is_valid_ipv4_strict "$server_ip"; then
        _cdn_vendor="$(_ip_cdn_vendor "$server_ip")" || _cdn_vendor=""
        _v4_issue="${_cdn_vendor:+${_cdn_vendor}（CDN 厂商）}"
        # ip-api 不可达/限流时不能绕过 CDN/WARP 段判断：本地 CIDR 直接再筛一遍
        if [ -z "$_v4_issue" ] && ! _ipv4_is_public "$server_ip"; then
            _v4_issue="保留/私有或 CDN 地址段"
        fi
        if [ -n "$_v4_issue" ]; then
            debug_log "【调试】pick_server_ip_for_install：出口 IPv4 ${server_ip} 被判定为 ${_v4_issue}"
            if [ "$ipzz_local" = "4" ]; then
                yellow "⚠️ 出口 IPv4 ${server_ip} 属于 ${_v4_issue}，但已指定 ippz=4，仍按 IPv4 写入"
                debug_log "【调试】pick_server_ip_for_install：ippz=4 显式指定，保留 IPv4 ${server_ip}"
            elif [ -n "$v6_local" ] \
                && _is_valid_ipv6_strict "$(strip_ip_brackets_all "$v6_local")" \
                && _ipv6_is_global "$(strip_ip_brackets_all "$v6_local")"; then
                yellow "⚠️ 出口 IPv4 ${server_ip} 属于 ${_v4_issue}，已改用 IPv6 ${v6_local}"
                debug_log "【调试】pick_server_ip_for_install：v4 属于 ${_v4_issue}，改用 v6=${v6_local}"
                server_ip="$(strip_ip_brackets_all "$v6_local")"
            else
                yellow "⚠️ 出口 IPv4 ${server_ip} 属于 ${_v4_issue}，但本机没有可用 IPv6，仍沿用 IPv4"
                debug_log "【调试】pick_server_ip_for_install：v4 属于 ${_v4_issue} 且无可用 v6，保留 IPv4 ${server_ip}"
            fi
        else
            white "  ▸ 出口 IPv4 ${server_ip} 未命中三大 CDN（Cloudflare/Fastly/Akamai），按原逻辑使用"
            debug_log "【调试】pick_server_ip_for_install：出口 IPv4 ${server_ip} 不属于三大 CDN，按原逻辑使用"
        fi
    else
        debug_log "【调试】pick_server_ip_for_install：server_ip='${server_ip}' 非 IPv4，跳过 CDN 归属判断"
    fi

    debug_log "【调试】pick_server_ip_for_install：开始对比out_ip与server_ip，out_ip=${out_ip}，server_ip=${server_ip}"

    # 8) 处理 out_ip：去括号后再比较；若 out_ip 合法且与 server_ip 不同，则 out_ip 覆盖server_ip的值（原逻辑不变）
    local out_norm
    out_norm="$(strip_ip_brackets_all "${out_ip:-}")"
    if is_valid_ip_strict "$out_norm"; then
        debug_log "【调试】pick_server_ip_for_install：out_ip经过处理格式后，out_norm=$out_norm"
        if [ -z "$server_ip" ] || ! is_valid_ip_strict "$server_ip" || [ "$out_norm" != "$(strip_ip_brackets_all "$server_ip")" ]; then
            debug_log "【调试】pick_server_ip_for_install：out_ip合法且与server_ip不同，out_norm=${out_norm}，server_ip=${server_ip}"
            server_ip="$out_norm"
            # out_ip 是用户显式指定的，直接采用；但若是 CDN 地址要提示（否则节点连的是边缘节点）
            _cdn_vendor="$(_ip_cdn_vendor "$out_norm")" || _cdn_vendor=""
            if [ -n "$_cdn_vendor" ]; then
                yellow "⚠️ out_ip ${out_norm} 属于 ${_cdn_vendor}（CDN 厂商）：客户端会连到 CDN 边缘节点，请确认这是你要的地址"
                debug_log "【调试】pick_server_ip_for_install：out_ip ${out_norm} 属于 ${_cdn_vendor}"
            fi
        fi
    fi

    # 8-1) 处理 direct_host：直连协议对外域名（专用掩盖IP，不影响 out_ip / server_ip 逻辑）
    #      - direct_host 有值且为合法域名 → 写入 direct_host 文件（直连链接 host 换域名）
    #      - 未设置/为空/非法             → 不改变已落盘的 direct_host 文件（覆盖重装不丢掩码）
    if is_valid_domain "${direct_host:-}"; then
        mkdir -p "$SINGBOX_FOLDER_PATH" 2> /dev/null || return 1
        if ! sb_write_atomic "$SINGBOX_FOLDER_PATH/direct_host" "$direct_host"; then
            red "❌ 写入直连对外域名文件失败：$SINGBOX_FOLDER_PATH/direct_host"
            return 1
        fi
        debug_log "【调试】pick_server_ip_for_install：direct_host=${direct_host}，已写入 direct_host 文件，server_ip 保持 ${server_ip}"
    else
        debug_log "【调试】pick_server_ip_for_install：direct_host 为空或非法（'${direct_host:-空}'），保留已落盘 direct_host 掩码"
    fi

    debug_log "【调试】pick_server_ip_for_install：最终选择的服务器IP，server_ip=$server_ip"

    # 9) 网络 / out_ip 都拿不到合法 IP 时，复用已有 server_ip 文件（无网络兜底）
    if [ -z "$server_ip" ] || ! is_valid_ip_strict "$server_ip"; then
        if [ -s "$SINGBOX_FOLDER_PATH/server_ip" ]; then
            local file_ip
            file_ip="$(cat "$SINGBOX_FOLDER_PATH/server_ip" 2>/dev/null || true)"
            file_ip="$(strip_ip_brackets_all "$file_ip")"
            if is_valid_ip_strict "$file_ip"; then
                yellow "⚠️ 网络获取 IP 失败，复用已有 server_ip 文件：${file_ip}"
                server_ip="$file_ip"
            fi
        fi
    fi

    # 无法得到严格合法的 IP 时中止写入，不能让空值/错误页覆盖旧 server_ip 后继续生成空 host 节点
    server_ip="$(strip_ip_brackets_all "$server_ip")"
    if [ -z "$server_ip" ] || ! is_valid_ip_strict "$server_ip"; then
        red "❌ 无法获取有效的服务器 IP，未写入 $SINGBOX_FOLDER_PATH/server_ip"
        return 1
    fi

    # 10) 最终写入：IPv6 加 []，写入 $SINGBOX_FOLDER_PATH/server_ip
    mkdir -p "$SINGBOX_FOLDER_PATH" 2> /dev/null || return 1

    local ip_final
    ip_final="$(format_ip_for_log "$server_ip" 2> /dev/null)" || {
        red "❌ 格式化服务器 IP 失败：${server_ip}"
        return 1
    }
    debug_log "【调试】pick_server_ip_for_install：最终写入的IP文件形式，ip_final=$ip_final"
    if ! sb_write_atomic "$SINGBOX_FOLDER_PATH/server_ip" "$ip_final"; then
        red "❌ 写入 server_ip 文件失败：$SINGBOX_FOLDER_PATH/server_ip"
        return 1
    fi

    debug_log "【调试】pick_server_ip_for_install：已写入 $SINGBOX_FOLDER_PATH/server_ip, ip_final=$ip_final"

    # 10-1) 记录本次检测到的 v4 / v6（各写一个文件，供打印"另一地址族"节点时取用）
    #       只存合法且族别正确的地址；拿不到就不写，避免留下过期值
    local _v4s _v6s
    _v4s="$(strip_ip_brackets_all "${v4_local:-}")"
    _v6s="$(strip_ip_brackets_all "${v6_local:-}")"
    #   注意：只写「公网可入站」的地址。WARP 出口（Cloudflare/CDN 段）、CGNAT、私有段一律不写，
    #   否则"另一地址族"节点会打出一条永远连不上的死链；旧文件也要清掉，避免覆盖安装后继续用它。
    if _is_valid_ipv4_strict "$_v4s" && _ipv4_is_public "$_v4s"; then
        sb_write_atomic "$SINGBOX_FOLDER_PATH/ip_v4" "$_v4s" || { red "❌ 写入 ip_v4 文件失败"; return 1; }
    else
        rm -f "$SINGBOX_FOLDER_PATH/ip_v4" 2> /dev/null
        debug_log "【调试】pick_server_ip_for_install：IPv4 ${_v4s:-空} 非公网可入站或检测失败（CGNAT/私有/CDN 段），已清除 ip_v4"
    fi
    if _is_valid_ipv6_strict "$_v6s" && _ipv6_is_global "$_v6s"; then
        sb_write_atomic "$SINGBOX_FOLDER_PATH/ip_v6" "$_v6s" || { red "❌ 写入 ip_v6 文件失败"; return 1; }
    else
        rm -f "$SINGBOX_FOLDER_PATH/ip_v6" 2> /dev/null
        debug_log "【调试】pick_server_ip_for_install：IPv6 ${_v6s:-空} 非公网地址或检测失败（回环/链路本地/ULA），已清除 ip_v6"
    fi

    return 0
}

# =========================
# 展示阶段：显示本机 v4/v6 + 地区，并在出口 IP 变更时提示
# =========================
show_local_ip_info_with_out_ip_hint() {
    local _old_suppress="$_SUPPRESS_LOG"
    _SUPPRESS_LOG=1
    # A) 获取本机 v4/v6
    local v4v6_result v4_local v6_local
    v4v6_result="$(check_ip_connectivity "${v46url:-https://icanhazip.com}")"
    IFS='|' read -r v4_local v6_local << EOF
$(printf '%s' "$v4v6_result" | tr -d '\r\n')
EOF
    v4_local="$(strip_ip_brackets_all "$v4_local")"
    v6_local="$(strip_ip_brackets_all "$v6_local")"

    # B) 读取地区（本地 IP→地区 缓存，未命中才查网络并写回）
    local v4dq="" v6dq=""
    v4dq="$(geo_get_ip "$v4_local")"
    v6dq="$(geo_get_ip "$v6_local")"
    [ -z "$v4dq" ] && v4dq="未知"
    [ -z "$v6dq" ] && v6dq="未知"

    # C) 决定 current_server_ip： server_ip
    local current_server_ip=""
    local out_norm
    out_norm="$(strip_ip_brackets_all "${out_ip:-}")"

    if [ -s "$SINGBOX_FOLDER_PATH/server_ip" ]; then
        current_server_ip="$(strip_ip_brackets_all "$(cat "$SINGBOX_FOLDER_PATH/server_ip" 2> /dev/null)")"
    fi

    # D) 输出本地 IP 地址
    green "=========当前服务器本地IP情况========="
    # 该函数在 list/cip 等维护命令里也会被调用，直写日志需受 INSTALL_LOGGING 控制，
    # 避免污染"仅保留最近一次安装"的日志内容
    [ "${INSTALL_LOGGING:-0}" = "1" ] && printf '%s\n' "=========当前服务器本地IP情况=========" >> "$INSTALL_LOG" 2>/dev/null

    # 输出 IPv4 地址
    if [ -n "$v4_local" ]; then
        echo "$(white "IPV4地址：")$(yellow "${v4_local}")$(white "(服务器地区：")$(green "${v4dq}")$(white ")")"
        [ "${INSTALL_LOGGING:-0}" = "1" ] && printf '%s\n' "IPV4地址：${v4_local}(服务器地区：${v4dq})" >> "$INSTALL_LOG" 2>/dev/null
    else
        echo "$(white "IPV4地址：")$(yellow "无IPV4")"
        [ "${INSTALL_LOGGING:-0}" = "1" ] && printf '%s\n' "IPV4地址：无IPV4" >> "$INSTALL_LOG" 2>/dev/null
    fi

    # 输出 IPv6 地址
    if [ -n "$v6_local" ]; then
        echo "$(white "IPV6地址：")$(purple "${v6_local}")$(white "(服务器地区：")$(green "${v6dq}")$(white ")")"
        [ "${INSTALL_LOGGING:-0}" = "1" ] && printf '%s\n' "IPV6地址：${v6_local}(服务器地区：${v6dq})" >> "$INSTALL_LOG" 2>/dev/null
    else
        echo "$(white "IPV6地址：")$(purple "无IPV6")"
        [ "${INSTALL_LOGGING:-0}" = "1" ] && printf '%s\n' "IPV6地址：无IPV6" >> "$INSTALL_LOG" 2>/dev/null
    fi

    echo
    [ "${INSTALL_LOGGING:-0}" = "1" ] && printf '%s\n' "" >> "$INSTALL_LOG" 2>/dev/null

    # E) 打印"当前使用的IP"：
    if [ -n "$v4_local" ] && [ "$v4_local" = "$current_server_ip" ]; then
        echo "$(green "✅ 当前使用的IP：")$(yellow "${v4_local}")$(white " (IPv4)")"
        [ "${INSTALL_LOGGING:-0}" = "1" ] && printf '%s\n' "✅ 当前使用的IP：${v4_local} (IPv4)" >> "$INSTALL_LOG" 2>/dev/null
    fi
    if [ -n "$v6_local" ] && [ "$v6_local" = "$current_server_ip" ]; then
        echo "$(green "✅ 当前使用的IP：")$(purple "${v6_local}")$(white " (IPv6)")"
        [ "${INSTALL_LOGGING:-0}" = "1" ] && printf '%s\n' "✅ 当前使用的IP：${v6_local} (IPv6)" >> "$INSTALL_LOG" 2>/dev/null
    fi

    # F) 如果出口 IP 发生变化，打印变更提示
    if [ -n "$current_server_ip" ] && is_valid_ip_strict "$current_server_ip"; then
        local local_expected=""

        if echo "$current_server_ip" | grep -q ':'; then
            local_expected="$v6_local"
        else
            local_expected="$v4_local"
        fi

        # 如果 current_server_ip 与本地的 IP 不匹配，提示出口 IP 已变更
        if [ -n "$local_expected" ] && [ "$current_server_ip" != "$local_expected" ]; then
            local show_ip
            show_ip="$(format_ip_for_log "$current_server_ip" 2> /dev/null || echo "$current_server_ip")"
            yellow " ❗ 👉  由于你设置了单独的出口ip,出口IP已变更为：$show_ip   👈"
        fi
    fi
    _SUPPRESS_LOG="$_old_suppress"
}

# 开机自启自检：把已安装的服务托管单元的 enabled 状态摊开，
# 免得用户重启后才发现某个服务没起来（历史坑：sb autostart 曾与 ins 建的是两套单元名）。
report_autostart_status() {
    local _svc _name _ok="" _bad=""
    if has_systemd; then
        for _svc in sb argo "$SB_NGINX_SVC"; do
            [ -f "/etc/systemd/system/${_svc}.service" ] || continue
            if systemctl is-enabled "$_svc" > /dev/null 2>&1; then
                _ok="$_ok $_svc"
            else
                _bad="$_bad $_svc"
            fi
        done
        [ -n "$_ok" ] && green "✅ 开机自启：${_ok# }"
        [ -n "$_bad" ] && yellow "⚠ 未开启开机自启：${_bad# }（重启后会掉，可用 sb autostart 或 systemctl enable 补上）"
        return 0
    fi
    if command -v rc-service > /dev/null 2>&1; then
        for _svc in sb argo "$SB_NGINX_SVC"; do
            case "$_svc" in sb) _name="sing-box" ;; *) _name="$_svc" ;; esac
            [ -f "/etc/init.d/$_name" ] || continue
            if [ -e "/etc/runlevels/default/$_name" ]; then
                _ok="$_ok $_name"
            else
                _bad="$_bad $_name"
            fi
        done
        [ -n "$_ok" ] && green "✅ 开机自启：${_ok# }"
        [ -n "$_bad" ] && yellow "⚠ 未开启开机自启：${_bad# }（重启后会掉，可用 rc-update add 补上）"
    fi
    return 0
}

ins() {
    debug_log "【调试】进入 ins() 安装流程"
    # 未显式传入的直连协议：沿用上次落盘的协议端口（与 SNI/订阅/Argo/WS-CDN 的保留语义一致）。
    # rep 会先 cleandel 清掉落盘端口文件；菜单重装也在装前清理；只有原地 `sb ins` 会命中这里，
    # 避免覆盖安装时把未在本次命令里重复声明的直连协议静默清空。
    if [ -z "${vlrt+x}" ] && [ -s "$SINGBOX_FOLDER_PATH/port_vlr" ]; then vlr=yes; fi
    if [ -z "${hypt+x}" ] && [ -s "$SINGBOX_FOLDER_PATH/port_hy2" ]; then hyp=yes; fi
    if [ -z "${tupt+x}" ] && [ -s "$SINGBOX_FOLDER_PATH/port_tu" ]; then tup=yes; fi
    if [ -z "${anypt+x}" ] && [ -s "$SINGBOX_FOLDER_PATH/port_any" ]; then anyp=yes; fi
    if [ -z "${socks5pt+x}" ] && [ -s "$SINGBOX_FOLDER_PATH/port_socks5" ]; then socksp=yes; fi
    debug_log "【调试】关键参数：argo=${argo:-<空>}，ws_cdn=${ws_cdn:-<空>}，vmag=${vmag:-<空>}，subscribe=$(get_subscribe_flag 2> /dev/null || echo ${subscribe:-false})，nginx_pt=${nginx_pt:-<空>}，argo_pt=${argo_pt:-<空>}"
    # 无交互/交互统一：按「交互式菜单安装」顺序打印安装参数日志（仅展示，不影响流程与下载顺序）
    local _a_n _w_n _a_sfx="" _w_sfx=""
    if [ -n "${argo:-}" ]; then
        _a_n="$(_csv_count "$argo")"
        if [ "$_a_n" -eq 1 ]; then _a_sfx="(单选，${_a_n}个)"; else _a_sfx="(已多选，${_a_n}个)"; fi
    fi
    if [ -n "${ws_cdn:-}" ]; then
        _w_n="$(_csv_count "$ws_cdn")"
        if [ "$_w_n" -eq 1 ]; then _w_sfx="(单选，${_w_n}个)"; else _w_sfx="(已多选，${_w_n}个)"; fi
    fi
    local _dlist="" _d_n _d_sfx=""
    [ -n "$vlr" ]  && _dlist="$_dlist,vless-reality"
    [ -n "$hyp" ]  && _dlist="$_dlist,hysteria2"
    [ -n "$tup" ]  && _dlist="$_dlist,tuic"
    [ -n "$anyp" ] && _dlist="$_dlist,anytls"
    _dlist="${_dlist#,}"
    [ -n "$_dlist" ] && { _d_n="$(_csv_count "$_dlist")"; if [ "$_d_n" -eq 1 ]; then _d_sfx="(单选，${_d_n}个)"; else _d_sfx="(已多选，${_d_n}个)"; fi; }
    # 用「生效值」而不是环境变量：覆盖安装时没传 subscribe，实际状态要读文件，
    # 否则横幅会显示「不开启」而实际订阅是开着的
    local _sub_txt="不开启" _sub_eff
    _sub_eff="$(get_subscribe_flag)"
    is_true "$_sub_eff" && _sub_txt="开启 (nginx_pt=$(_eff_nginx_pt))"
    # 出口 IP：优先 out_ip，否则现场检测 v4/v6（偏好逻辑与 write_server_ip 一致）
    local _ipres _ipv4 _ipv6 _exit_ip="" _exit_label="" _exit_region=""
    _ipres="$(check_ip_connectivity "$v46url" 2>/dev/null)"
    _ipv4="$(printf '%s' "${_ipres%%|*}" | tr -d '\r\n')"
    _ipv6="$(printf '%s' "${_ipres##*|}" | tr -d '\r\n')"
    case "${ipzz:-${ippz:-}}" in
        4) _exit_ip="$_ipv4" ;;
        6) _exit_ip="$_ipv6" ;;
        *) _exit_ip="${_ipv4:-$_ipv6}" ;;
    esac
    if [ -n "${out_ip:-}" ]; then
        _exit_ip="$out_ip"; _exit_label=" (out_ip)"
    elif [ -n "$_ipv4" ] && [ "$_exit_ip" = "$_ipv4" ]; then
        _exit_label=" (IPv4)"
    elif [ -n "$_ipv6" ] && [ "$_exit_ip" = "$_ipv6" ]; then
        _exit_label=" (IPv6)"
    fi
    # 国家/城市：geo_get_ip 返回如 "日本, 东京"，命中 geo 缓存则无网络开销（原逻辑不变）
    [ -n "$_exit_ip" ] && _exit_region="$(geo_get_ip "$_exit_ip")"
    [ -n "$_exit_region" ] && _exit_region=" ($_exit_region)"
    # 直连对外域名预告（direct_host：优先环境变量，否则已落盘文件；用 ip-api.com 查地区，支持域名）
    local _dh="" _dhr="" _dh_unknown=""
    _dh="${direct_host:-}"
    [ -z "$_dh" ] && [ -s "$SINGBOX_FOLDER_PATH/direct_host" ] && _dh="$(cat "$SINGBOX_FOLDER_PATH/direct_host" 2>/dev/null | tr -d '\r\n')"
    if [ -n "$_dh" ] && is_valid_domain "$_dh"; then
        _dhr="$(query_ip_region "$_dh" 2>/dev/null)"
        if [ -n "$_dhr" ]; then
            _dhr=" ($_dhr)"
        else
            _dhr=" （地区: 未知）"
            _dh_unknown=1
        fi
    fi
    # 无交互安装才打印「安装参数」日志（交互式已通过菜单逐项展示值，这里只展示接收到的环境变量，不影响流程）
    if [ "${_INTERACTIVE_MODE:-0}" != "1" ]; then
    green ""
    green "========= 安装参数 ========="
    # ---- 基础 ----
    green "  日志调试: ${DEBUG_FLAG:-0}"
    green "  IP偏好: ${ipzz:-${ippz:-自动}}"
    green "  出口 IP: ${_exit_ip:-自动检测}${_exit_label}${_exit_region}"
    green "  直连对外域名: ${_dh:-未设置}${_dhr}"
    if [ -n "$_dh_unknown" ]; then
        yellow "    ⚠️ 该域名查不到地区：可能是乱写的/未注册域名，或 DNS 记录未生效，请核实后再用（否则直连节点会连不上）"
    fi
    green "  UUID: ${uuid:-自动生成}"
    echo ""
    # ---- 直连块：协议 / Socks5 / 直连端口 / 伪装SNI ----
    green "  直连协议: ${_dlist:-<未选>} ${_d_sfx}"
    green "  Socks5: $([ -n "$socksp" ] && echo 安装 || echo 不安装)"
    green "  直连端口: VLESS-Reality=${vlrt:-随机} Hysteria2=${hypt:-随机} TUIC=${tupt:-随机} AnyTLS=${anypt:-随机}"
    green "  伪装SNI: Hysteria2=${hy_sni:-www.nazhumi.com} VLESS=${vl_sni:-www.nazhumi.com} VLESS端口=${vl_sni_pt:-443} TUIC=${tu_sni:-www.nazhumi.com} AnyTLS=${any_sni:-www.nazhumi.com}"
    echo ""
    # ---- Argo 块：Argo 协议 / Argo 隧道 / Argo CF 优选 ----
    if [ -n "$argo" ]; then
        green "  Argo 协议: ${argo} ${_a_sfx}"
    else
        green "  Argo 协议: 未启用（未传 argo）"
    fi
    if [ -n "$argo" ]; then
        if [ -n "${ARGO_DOMAIN:-}" ] && [ -n "${ARGO_AUTH:-}" ]; then
            green "  Argo 隧道: 固定 (域名=${ARGO_DOMAIN})"
        else
            green "  Argo 隧道: 临时"
        fi
        # Argo CF 优选：全协议都用共享域名/端口 → 只打共享；否则逐协议列细节
        local _argosh="${argo_cf_host:-saas.sin.fan}" _argosp="${argo_cf_pt:-443}" _all_shared=1 _agx _aghx _agpx
        for _agx in $(argo_proto_list | tr ',' ' '); do
            [ -n "$_agx" ] || continue
            _aghx="$(argo_eff_host "$_agx")"
            _agpx="$(argo_eff_pt "$_agx")"
            if [ "$_aghx" != "$_argosh" ] || [ "$_agpx" != "$_argosp" ]; then
                _all_shared=0
                break
            fi
        done
        if [ "$_all_shared" = "1" ]; then
            green "  Argo CF 优选: 域名=${_argosh} 端口=${_argosp}"
        else
            green "  Argo CF 优选:"
            for _agx in $(argo_proto_list | tr ',' ' '); do
                _aghx="$(argo_eff_host "$_agx")"; _agpx="$(argo_eff_pt "$_agx")"
                green "    ${_agx}的cf优选域名=${_aghx}:${_agpx}"
            done
        fi
    fi
    echo ""
    # ---- WS-CDN 块：WS-CDN 回源 / WS-CDN 域名 ----
    if [ -n "$ws_cdn" ]; then
        green "  WS-CDN 回源: ${ws_cdn} ${_w_sfx}"
    else
        green "  WS-CDN 回源: 未启用（未传 ws_cdn）"
    fi
    if [ -n "$ws_cdn" ]; then
        # WS-CDN：全协议都用共享域名/端口 → 只打共享；否则逐协议列细节（含回源SNI）
        local _wsh="${ws_cdn_cf_host:-saas.sin.fan}" _wsp="${ws_cdn_cf_pt:-443}" _wss="${ws_cdn_sni:-}" _all_shared=1 _wmx _wmhx _wmpx _wmsx
        for _wmx in $(printf '%s' "$ws_cdn" | tr ',' ' '); do
            [ -n "$_wmx" ] || continue
            _wmhx="$(ws_cdn_eff_host "$_wmx")"
            _wmpx="$(ws_cdn_eff_pt "$_wmx")"
            if [ "$_wmhx" != "$_wsh" ] || [ "$_wmpx" != "$_wsp" ]; then
                _all_shared=0
                break
            fi
        done
        if [ "$_all_shared" = "1" ]; then
            [ -n "$_wss" ] && _wss=" 回源SNI=${_wss}"
            green "  WS-CDN: 域名=${_wsh} 端口=${_wsp}${_wss}"
        else
            green "  WS-CDN:"
            for _wmx in $(printf '%s' "$ws_cdn" | tr ',' ' '); do
                _wmhx="$(ws_cdn_eff_host "$_wmx")"; _wmpx="$(ws_cdn_eff_pt "$_wmx")"; _wmsx="$(ws_cdn_eff_sni "$_wmx")"
                green "    ${_wmx}的cf优选域名=${_wmhx}:${_wmpx} (回源域名 sni=${_wmsx})"
            done
        fi
    fi
    echo ""
    # ---- 其余 ----
    green "  订阅: ${_sub_txt}"
    [ -n "$vlr" ] && green "  reality_private: ${reality_private:-自动生成}"
    green "  节点名称前缀: ${name:-跳过}"
    # ---- 上报（sub-merge）块：装完是否上报、报到哪、凭证有没有、报哪些协议 ----
    if [ -n "${SUBMERGE_BASE:-}${SUBMERGE_TOKEN:-}${REPORT_BASE:-}${REPORT_TOKEN:-}" ] \
        || [ -n "${REPORT_FLAG:-}" ] || [ -s "$SUBMERGE_CONF" ]; then
        submerge_install_summary
    fi
    green "============================"
    echo
    fi
    # =====================================================
    # 1. 安装并启动 sing-box
    # =====================================================
    if ! installsb; then
        red "❌ Sing-box 配置生成失败，已中止安装（详见上方提示）"
        return 1
    fi
    set_sbyx
    if ! sbbout; then
        red "❌ sing-box 服务启动失败，已中止安装（详见上方提示）"
        return 1
    fi
    if ! refresh_firewall_rules; then
        yellow "⚠️ 防火墙规则刷新失败（端口可能未放行；若 INPUT 默认 DROP 请手动检查 iptables/ip6tables）"
    fi

    # 日志轮转：sing-box / cloudflared 日志无上限，小硬盘机器跑久了会被写满
    install_log_rotate

    # 小内存机器（<256MB）瘦身：journald 限额 + 停 apt 每日更新定时器
    low_mem_tune

    # 服务看门狗：OOM/崩溃后把 sb、argo、沙箱 nginx 补拉起来（每 2 分钟）
    install_service_watchdog

    # 把ip写入server_ip
    if ! write_server_ip; then
        red "❌ 写入服务器 IP 失败，已中止安装（详见上方提示）"
        return 1
    fi

    # 2. Nginx（按需：subscribe=true 或启用 argo 才需要）
    # ⚠️ 这里原本是 `|| exit 1`。但上一行 sbbout 已经把 sing-box 起起来了：
    #    在 Nginx/订阅 这一步 exit 1，用户看到的是「安装失败」，实际节点是通的，
    #    只是订阅 404 —— 极难自查，还会把「系统 Nginx 占端口」误判成「脚本装不上」。
    #    改为记录失败 + 告警继续，收尾时统一说明（见 ins 末尾）。
    NGINX_SETUP_FAILED=0
    if ! ensure_nginx_if_needed; then
        NGINX_SETUP_FAILED=1
        echo ""
        yellow "⚠️ 订阅服务（沙箱 Nginx）未就绪，原因见上方诊断。"
        yellow "   sing-box 节点已启动，直连节点仍可正常使用；仅 订阅 / Argo / WS-CDN 入口不可用。"
        yellow "   修复后无需重装，在菜单里「更新订阅」即可重新生成。"
        echo ""
    fi
    debug_log "【调试】ensure_nginx_if_needed 已执行完成（如需 Nginx 则已确保安装/启动）"
    debug_log "【调试】即将判断是否进入 Argo 分支：need_argo=$(need_argo && echo yes || echo no)，vmag=${vmag:-<空>}"

    # =====================================================
    # 2. Argo 相关逻辑（仅在启用 argo + vmag 时）
    # =====================================================
    if need_argo && [ -n "$vmag" ]; then
        debug_log "【调试】已进入 Argo 启动分支（argo=${argo}，vmag=${vmag}）"
        echo
        echo "=========启用Cloudflared-argo内核========="
        yellow "Argo协议: ${argo}"

        # ✅ 3.1 仅在需要 argo 时才确保 cloudflared 存在
        ensure_cloudflared_if_needed || {
            red "❌ 已启用 Argo，但 cloudflared 准备失败，无法继续启用 Argo"
            return 1
        }
        debug_log "【调试】cloudflared 已准备就绪（已通过 ensure_cloudflared_if_needed 检查）"

        # 2.2 计算 Argo 本地端口
        # 与 setup_nginx_subscribe 用同一个解析规则，避免 nginx 反代端口与 argoport 文件不一致
        argoport="$(_eff_argo_pt)"
        debug_log "【调试】Argo 本地回源端口 argoport=${argoport}（显式 argo_pt > 落盘 argoport > 默认 ARGO_DEFAULT_PORT）"
        echo "$argoport" > "$SINGBOX_FOLDER_PATH/argoport"

        # 落盘 Argo 协议列表 + 每协议独立标记（旧 vlvm 兼容：仅保留单一主协议以便旧逻辑读取）
        argo_proto_list > "$SINGBOX_FOLDER_PATH/argo"
        local _ap
        for _ap in vmess vless trojan; do
            if argo_proto_enabled "$_ap"; then
                echo "on" > "$SINGBOX_FOLDER_PATH/argo_${_ap}_proto"
            else
                rm -f "$SINGBOX_FOLDER_PATH/argo_${_ap}_proto"
            fi
        done
        unset _ap
        if printf '%s' "$argo" | grep -q 'vmess'; then
            echo "Vmess" > "$SINGBOX_FOLDER_PATH/vlvm"
        elif printf '%s' "$argo" | grep -q 'vless'; then
            echo "Vless" > "$SINGBOX_FOLDER_PATH/vlvm"
        elif printf '%s' "$argo" | grep -q 'trojan'; then
            echo "Trojan" > "$SINGBOX_FOLDER_PATH/vlvm"
        else
            rm -f "$SINGBOX_FOLDER_PATH/vlvm"
        fi

        # 2.3 生成 Argo 凭据（JSON / token）
        # 仅用于“当前启动流程”，不用于重启判断
        # 原地 sb ins（没有先 cleandel）未显式传 agn/agk 时，沿用已落盘的固定隧道域名与凭据；
        # 否则会误判为“临时隧道”，把 tunnel.yml/tunnel.json/sbargotoken 与 argo 服务单元删掉。
        local _argo_domain_from_saved=0
        if [ -z "${ARGO_DOMAIN:-}" ] && [ -s "$SINGBOX_FOLDER_PATH/argo_domain" ]; then
            local _saved_argo_domain=""
            _saved_argo_domain="$(tr -d '\r\n' < "$SINGBOX_FOLDER_PATH/argo_domain" 2> /dev/null)"
            # 临时隧道也会把 trycloudflare 域名写进 argo_domain；它不是固定隧道域名，
            # 否则原地 sb ins 会被当成“固定域名缺凭据”而误中止
            case "$_saved_argo_domain" in
                *.trycloudflare.com | api.trycloudflare.com) _saved_argo_domain="" ;;
            esac
            if [ -n "$_saved_argo_domain" ]; then
                ARGO_DOMAIN="$_saved_argo_domain"
                _argo_domain_from_saved=1
            fi
        fi
        if [ -z "${ARGO_AUTH:-}" ]; then
            if [ -s "$SINGBOX_FOLDER_PATH/sbargotoken" ]; then
                ARGO_AUTH="$(tr -d '\r\n' < "$SINGBOX_FOLDER_PATH/sbargotoken" 2> /dev/null)"
            elif [ -s "$SINGBOX_FOLDER_PATH/tunnel.json" ]; then
                ARGO_AUTH="$(cat "$SINGBOX_FOLDER_PATH/tunnel.json" 2> /dev/null)"
            fi
        fi
        if [ "${_argo_domain_from_saved:-0}" = "1" ] && [ -z "${ARGO_AUTH:-}" ]; then
            red "❌ 检测到已落盘的 Argo 域名，但固定隧道凭据文件（tunnel.json / sbargotoken）缺失或为空"
            yellow "   已中止，避免误走临时隧道分支删掉原有 Argo 配置；请补齐凭据，或用 sb rep 重装"
            return 1
        fi
        if ! prepare_argo_credentials "$ARGO_AUTH" "$ARGO_DOMAIN" "$argoport"; then
            red "❌ Argo 凭据准备失败，已中止 Argo 配置（请检查 ARGO_DOMAIN / ARGO_AUTH）"
            return 1
        fi
        debug_log "【调试】prepare_argo_credentials 完成：ARGO_MODE=${ARGO_MODE:-<未设置>}，ARGO_DOMAIN=${ARGO_DOMAIN:-<空>}（固定隧道需域名+凭据）"

        # 2.4 启动 Argo（固定 / 临时）
        if [ -n "$ARGO_DOMAIN" ] && [ -n "$ARGO_AUTH" ]; then
            argo_tunnel_type="固定"
            debug_log "【调试】判定为固定 Argo 隧道（ARGO_DOMAIN + ARGO_AUTH 都存在）"

            # 切换固定隧道前结束仍在跑的临时隧道，避免与固定服务双进程并存
            local _old_argo_pid=""
            _old_argo_pid="$(_argo_pid)"
            if [ -n "$_old_argo_pid" ]; then
                kill "$_old_argo_pid" 2> /dev/null || true
            fi
            rm -f "$LOGS_DIR/argo.pid" 2> /dev/null || true

            if [ "${DEBUG_FLAG:-0}" = "1" ]; then
                _systemctl_path="$(command -v systemctl 2> /dev/null || true)"

                [ -n "$_systemctl_path" ] || _systemctl_path="无"
                _systemd_dir_status="$([ -d /run/systemd/system ] && echo 存在 || echo 不存在)"
                _pid1="$(ps -p 1 -o comm= 2> /dev/null | tr -d '[:space:]')"
                debug_log "【调试】systemd 判定：_has_systemd=$(has_systemd)systemctl=${_systemctl_path}，/run/systemd/system=${_systemd_dir_status}，PID1=${_pid1}"
            fi

            # systemd 判定
            if has_systemd && [ "$EUID" -eq 0 ]; then
                debug_log "【调试】启动方式：systemd 服务（install_argo_service_systemd），模式=${ARGO_MODE}"

                install_argo_service_systemd "$ARGO_MODE" "$ARGO_AUTH" || return 1

            elif command -v rc-service > /dev/null 2>&1 && [ "$EUID" -eq 0 ]; then

                debug_log "【调试】启动方式：openrc 服务（install_argo_service_openrc），模式=${ARGO_MODE}"
                install_argo_service_openrc "$ARGO_MODE" "$ARGO_AUTH" || return 1
            else
                # 无 systemd / openrc，直接后台启动：先收掉旧的 cloudflared 进程再拉新配置
                debug_log "【调试】启动方式：无 systemd/openrc，直接后台启动（start_argo_no_daemon，模式=${ARGO_MODE}）"
                _sb_kill_bin cloudflared "$SINGBOX_FOLDER_PATH/cloudflared"
                start_argo_no_daemon "$ARGO_MODE" "$ARGO_AUTH" "$argoport"
            fi

            # 与原版一致：固定 Argo 域名直接落盘（原子写入，失败要中止而不是留下缺文件）
            if ! sb_write_atomic "$SINGBOX_FOLDER_PATH/argo_domain" "$ARGO_DOMAIN" 600; then
                red "❌ 写入 Argo 域名文件失败：$SINGBOX_FOLDER_PATH/argo_domain"
                return 1
            fi
            # token 模式下才会有 sbargotoken
            if [ "$ARGO_MODE" = "token" ]; then
                if ! sb_write_atomic "$SINGBOX_FOLDER_PATH/sbargotoken" "$ARGO_AUTH" 600; then
                    red "❌ 写入 Argo token 文件失败：$SINGBOX_FOLDER_PATH/sbargotoken"
                    return 1
                fi
            fi
            # 旧模式的残留凭据等到新配置和模式文件都写成功后再清理：服务启动/写入失败时
            # 不先删掉原来还能用的凭据，避免两种凭据同时丢失
            if [ "$ARGO_MODE" = "json" ]; then
                rm -f "$SINGBOX_FOLDER_PATH/sbargotoken" 2> /dev/null || true
            else
                rm -f "$SINGBOX_FOLDER_PATH/tunnel.yml" "$SINGBOX_FOLDER_PATH/tunnel.json" 2> /dev/null || true
            fi
        else
            # 临时 Argo（trycloudflare）：清掉上一轮固定隧道残留，避免旧固定服务继续运行/开机自启，
            # 也避免残留 tunnel.yml/sbargotoken 让看门狗误判为固定隧道而不跟随临时域名
            if [ -f /etc/systemd/system/argo.service ] && command -v systemctl > /dev/null 2>&1; then
                systemctl disable --now argo > /dev/null 2>&1 || true
                rm -f /etc/systemd/system/argo.service 2> /dev/null || true
                systemctl daemon-reload > /dev/null 2>&1 || true
            fi
            if [ -f /etc/init.d/argo ] && command -v rc-service > /dev/null 2>&1; then
                rc-service argo stop > /dev/null 2>&1 || true
                rc-update del argo default > /dev/null 2>&1 || true
                rm -f /etc/init.d/argo 2> /dev/null || true
            fi
            rm -f "$SINGBOX_FOLDER_PATH/tunnel.yml" "$SINGBOX_FOLDER_PATH/tunnel.json" \
                "$SINGBOX_FOLDER_PATH/sbargotoken" "$SINGBOX_FOLDER_PATH/argo_domain" 2> /dev/null || true
            unset ARGO_DOMAIN ARGO_AUTH agn agk
            _sb_kill_bin cloudflared "$SINGBOX_FOLDER_PATH/cloudflared"
            rm -f "$LOGS_DIR/argo.pid" 2> /dev/null || true
            argo_tunnel_type="临时"
            debug_log "【调试】判定为临时 Argo 隧道（未提供 ARGO_DOMAIN/ARGO_AUTH，走 trycloudflare）"
            debug_log "【调试】启动方式：临时隧道，直接后台启动（start_argo_no_daemon temp），模式=${ARGO_MODE}"
            start_argo_no_daemon "temp" "" "$argoport"
        fi

        # 2.5 等待并检查 Argo 申请结果（原版 sleep + grep 逻辑）
        debug_log "【调试】开始等待并检查 Argo 申请结果：tunnel_type=${argo_tunnel_type}，日志文件：$LOGS_DIR/argo.log"
        if ! wait_and_check_argo "$argo_tunnel_type"; then
            red "❌ Argo 隧道未能就绪，Argo 节点不可用（请查看上方原因）"
            return 1
        fi
    fi

    # =====================================================
    # 3. 安装完成后的 legacy 收尾逻辑
    #    （进程检测）
    # =====================================================
    if ! post_install_finalize_legacy; then
        red "❌ 安装收尾检测失败：未检测到 sing-box/cloudflared 正在运行，安装未成功"
        return 1
    fi
    debug_log "【调试】post_install_finalize_legacy 已执行完成"

    # 创建 sb 快捷命令
    ensure_sb_shortcut
    debug_log "【调试】ensure_sb_shortcut 已执行完成（sb 快捷命令）"

    # 订阅/Argo 入口失败时的收尾说明（失败已不再中断安装，见上方 ensure_nginx_if_needed 处）
    if [ "${NGINX_SETUP_FAILED:-0}" = "1" ]; then
        echo ""
        red "⚠️ 本次安装：sing-box 已就绪，但订阅服务（沙箱 Nginx）未就绪。"
        yellow "   查看原因: $SB_NGINX_DIR/logs/error.log"
        yellow "   最常见原因: 系统/宝塔 Nginx 占用了 $(_eff_nginx_pt) 或 $(_eff_argo_pt) 端口"
        yellow "   修复: systemctl disable --now nginx"
        yellow "     或换端口重装: nginx_pt=18080 bash <(curl -Ls 安装地址) rep"
        echo ""
    fi

    # 开机自启自检（三个服务各自托管，装完就把状态摊开）
    report_autostart_status
}

# 落盘兼容辅助：env 值在此次运行优先写新值；否则保留已有文件；否则从旧名文件迁移；否则写默认/删文件(回退默认)
# 用法：fs_write_or_keep <目标文件> <env值> <旧名文件> <默认值>
fs_write_or_keep() {
    local _f="$1" _val="$2" _leg="${3:-}" _def="${4:-}" _tmp
    _tmp="${_f}.tmp.$$"
    if [ -n "$_val" ]; then
        if printf '%s\n' "$_val" > "$_tmp" 2> /dev/null && mv -f "$_tmp" "$_f" 2> /dev/null; then
            return 0
        fi
        rm -f "$_tmp" 2> /dev/null
        return 1
    fi
    [ -s "$_f" ] && return 0
    if [ -n "$_leg" ] && [ -s "$_leg" ]; then
        if cp -p "$_leg" "$_tmp" 2> /dev/null && mv -f "$_tmp" "$_f" 2> /dev/null; then
            return 0
        fi
        rm -f "$_tmp" 2> /dev/null
        return 1
    fi
    if [ -n "$_def" ]; then
        if printf '%s\n' "$_def" > "$_tmp" 2> /dev/null && mv -f "$_tmp" "$_f" 2> /dev/null; then
            return 0
        fi
        rm -f "$_tmp" 2> /dev/null
        return 1
    fi
    rm -f "$_f" 2> /dev/null || return 1
    return 0
}

# Write environment variables to files for persistence
write2SingboxFolders() {
    local _w2f_err=0
    mkdir -p "$SINGBOX_FOLDER_PATH" 2> /dev/null || return 1

    _w2f_put() {
        local _f="$1" _v="$2" _t="${1}.tmp.$$"
        if printf '%s\n' "$_v" > "$_t" 2> /dev/null && mv -f "$_t" "$_f" 2> /dev/null; then
            return 0
        fi
        rm -f "$_t" 2> /dev/null
        _w2f_err=1
        return 1
    }
    _w2f_keep() {
        fs_write_or_keep "$@" || _w2f_err=1
    }

    # SNI 落盘：显式传入（环境变量或菜单选择）才覆盖；否则保留已落盘值（ins 重跑不丢自定义 SNI）
    if [ -n "${_SB_ENV_HY_SNI:-}" ]; then
        _w2f_put "$SINGBOX_FOLDER_PATH/hy_sni" "$hy_sni"
    else
        _w2f_keep "$SINGBOX_FOLDER_PATH/hy_sni" "" "" "www.nazhumi.com"
    fi
    if [ -n "${_SB_ENV_VL_SNI:-}" ]; then
        _w2f_put "$SINGBOX_FOLDER_PATH/vl_sni" "$vl_sni"
    else
        _w2f_keep "$SINGBOX_FOLDER_PATH/vl_sni" "" "" "www.nazhumi.com"
    fi
    if [ -n "${_SB_ENV_TU_SNI:-}" ]; then
        _w2f_put "$SINGBOX_FOLDER_PATH/tu_sni" "$tu_sni"
    else
        _w2f_keep "$SINGBOX_FOLDER_PATH/tu_sni" "" "" "www.nazhumi.com"
    fi
    # any_sni：显式传入优先（之前文件存在时会忽略新传入值）；否则保留旧文件 / 写默认
    if [ -n "${_SB_ENV_ANY_SNI:-}" ]; then
        _w2f_put "$SINGBOX_FOLDER_PATH/any_sni" "$any_sni"
    else
        _w2f_keep "$SINGBOX_FOLDER_PATH/any_sni" "" "" "www.nazhumi.com"
    fi
    # Argo 共享参数落盘：新名 argo_cf_*；无 env 值则保留旧文件 / 从旧 cdn_* 迁移 / 默认
    _w2f_keep "$SINGBOX_FOLDER_PATH/argo_cf_host" "${argo_cf_host:-}" "$SINGBOX_FOLDER_PATH/cdn_host" "saas.sin.fan"
    _w2f_keep "$SINGBOX_FOLDER_PATH/argo_cf_pt"   "${argo_cf_pt:-}"   "$SINGBOX_FOLDER_PATH/cdn_pt"   "443"
    # cdn_host/cdn_pt 为兼容旧存档的别名：显式传了 argo_cf_* 才同步写入；
    # env 为空时必须保留旧文件/默认，不能用启动时填的默认值盖掉旧的自定义值
    _w2f_keep "$SINGBOX_FOLDER_PATH/cdn_host" "${argo_cf_host:-}" "" "saas.sin.fan"
    _w2f_keep "$SINGBOX_FOLDER_PATH/cdn_pt"   "${argo_cf_pt:-}"   "" "443"

    # ✅ Argo 每协议专属 CF 优选域名/端口落盘（argo_{p}_cf_host / argo_{p}_cf_pt；空值保留旧文件，回退共享 argo_cf_*）
    local _ap _ak _av
    for _ap in vmess vless trojan; do
        for _ak in cf_host cf_pt; do
            _av="argo_${_ap}_${_ak}"
            _w2f_keep "$SINGBOX_FOLDER_PATH/$_av" "${!_av:-}" "" ""
        done
    done
    unset _ap _ak _av

    # ✅ 只写新变量
    # 订阅端口：只在显式传入时覆盖，否则保留落盘值（没有才写默认值）
    if [ -n "${_SB_ENV_NGINX_PT:-}" ]; then
        _w2f_put "$SINGBOX_FOLDER_PATH/nginx_port" "$nginx_pt"
    elif [ ! -s "$SINGBOX_FOLDER_PATH/nginx_port" ]; then
        _w2f_put "$SINGBOX_FOLDER_PATH/nginx_port" "$NGINX_DEFAULT_PORT"
    fi

    if [ -n "${_SB_ENV_VL_SNI_PT:-}" ]; then
        _w2f_put "$SINGBOX_FOLDER_PATH/vl_sni_pt" "$vl_sni_pt"
    else
        _w2f_keep "$SINGBOX_FOLDER_PATH/vl_sni_pt" "" "" "443"
    fi

    # ✅ 订阅开关落盘：同样只在显式传入时覆盖，避免 `sb ins` 静默把订阅关掉
    if [ -n "${_SB_ENV_SUBSCRIBE:-}" ]; then
        _w2f_put "$SINGBOX_FOLDER_PATH/subscribe" "$subscribe"
    elif [ ! -s "$SINGBOX_FOLDER_PATH/subscribe" ]; then
        _w2f_put "$SINGBOX_FOLDER_PATH/subscribe" "false"
    fi

    # ✅ ws+ws+tls+cdn 直连参数落盘（开关 + 共享默认 + 每协议专属；env 空保留旧文件/从旧名迁移）
    # ws_cdn：只在显式传入时覆盖（菜单改动走 _set_ws_cdn_proto 直接写文件）
    if [ -n "${_SB_ENV_WS_CDN:-}" ] || [ -n "${_SB_HAS_WS_CDN:-}" ]; then
        if [ -n "$ws_cdn" ]; then
            _w2f_put "$SINGBOX_FOLDER_PATH/ws_cdn" "$ws_cdn"
        else
            rm -f "$SINGBOX_FOLDER_PATH/ws_cdn" 2> /dev/null || _w2f_err=1
        fi
    fi
    _w2f_keep "$SINGBOX_FOLDER_PATH/ws_cdn_cf_host" "${ws_cdn_cf_host:-}" "$SINGBOX_FOLDER_PATH/ws_cdn_host" ""
    _w2f_keep "$SINGBOX_FOLDER_PATH/ws_cdn_sni"     "${ws_cdn_sni:-}"     "$SINGBOX_FOLDER_PATH/ws_cdn_sni" ""
    _w2f_keep "$SINGBOX_FOLDER_PATH/ws_cdn_cf_pt"   "${ws_cdn_cf_pt:-}"   "$SINGBOX_FOLDER_PATH/ws_cdn_pt"   ""
    local _p _k _v _legacy
    for _p in vmess vless trojan; do
        for _k in cf_host sni cf_pt; do
            _v="ws_cdn_${_p}_${_k}"
            case "$_k" in
                cf_host) _legacy="${_p}_cdn_host" ;;
                sni)     _legacy="${_p}_cdn_sni" ;;
                cf_pt)   _legacy="${_p}_cdn_pt" ;;
            esac
            _w2f_keep "$SINGBOX_FOLDER_PATH/$_v" "${!_v:-}" "$SINGBOX_FOLDER_PATH/$_legacy" ""
        done
    done
    unset _p _k _v _legacy
    return "$_w2f_err"
}

# ================== 订阅：生成订阅内容 ==================

# 把 jh.txt 转成 base64 订阅（兼容 busybox / GNU）
# 未持有生成锁时先抢锁：避免另一个进程（如看门狗 sb-cmd sub）正在重建 jh.txt 时编码到半截内容
update_subscription_file() {
    if [ "${SUBGEN_LOCK_HELD:-0}" = "1" ]; then
        _update_subscription_file_body "$@"
        return $?
    fi
    if ! subgen_lock_acquire; then
        red "❌ 另一个进程正在生成节点/订阅（锁：$LOGS_DIR/.subgen.lock），请稍后重试" >&2
        return 1
    fi
    _update_subscription_file_body "$@"
    local _rc=$?
    subgen_lock_release
    return "$_rc"
}

_update_subscription_file_body() {
    # ✅ 打印 subscribe 的最终生效值（不同颜色）
    local subscribe_flag
    subscribe_flag="$(get_subscribe_flag)"

    if is_true "$subscribe_flag"; then
        green "📌  subscribe = true ✅（订阅已开启）"
    else
        purple "📌  subscribe = false ⛔（订阅未开启）"
        # 关闭订阅后清掉旧订阅文件，避免旧 /sub/<uuid> 链接仍能拉到节点凭据
        if rm -f /var/www/singbox/sub.txt 2> /dev/null; then
            return 0
        fi
        if : > /var/www/singbox/sub.txt 2> /dev/null; then
            return 0
        fi
        red "❌ 关闭订阅后清除旧订阅文件失败：/var/www/singbox/sub.txt" >&2
        return 1
    fi

    local out="/var/www/singbox/sub.txt"
    local tmp="${out}.tmp.$$" _raw="${out}.raw.$$"
    # ✅ 没有节点文件时不能保留旧 sub.txt：否则 nginx 仍会继续下发刚刚停用的节点
    if [ ! -s "$SINGBOX_FOLDER_PATH/jh.txt" ]; then
        if mkdir -p /var/www/singbox 2> /dev/null && : > "$tmp" 2> /dev/null && mv -f "$tmp" "$out" 2> /dev/null; then
            chmod 644 "$out" 2> /dev/null || true
            yellow "⚠️ 没有可用节点，已清空旧订阅文件：$out"
            return 0
        fi
        rm -f "$tmp" 2> /dev/null || true
        red "❌ 没有可用节点，且清空旧订阅文件失败：$out"
        return 1
    fi

    mkdir -p /var/www/singbox 2> /dev/null || {
        red "❌ 创建订阅目录失败：/var/www/singbox"
        return 1
    }

    # 优先用 openssl（更通用）；失败必须继续尝试 base64，不能直接返回失败
    if command -v openssl > /dev/null 2>&1; then
        if openssl base64 -A -in "$SINGBOX_FOLDER_PATH/jh.txt" > "$tmp" 2> /dev/null \
            && [ -s "$tmp" ] && mv -f "$tmp" "$out" 2> /dev/null; then
            chmod 644 "$out" 2> /dev/null || true
            purple "✅ sub.txt 生成成功：$out"
            return 0
        fi
        rm -f "$tmp" 2> /dev/null || true
    fi

    # ✅ fallback：base64（兼容 busybox 与 GNU）
    if command -v base64 > /dev/null 2>&1; then
        if base64 -w 0 "$SINGBOX_FOLDER_PATH/jh.txt" 2> /dev/null > "$tmp" \
            && [ -s "$tmp" ] && mv -f "$tmp" "$out" 2> /dev/null; then
            chmod 644 "$out" 2> /dev/null || true
            purple "✅  sub.txt 生成成功：$out"
            return 0
        fi
        rm -f "$tmp" 2> /dev/null || true

        # busybox base64 没有 -w 参数；先单独落盘并检查 base64 退出码，
        # 避免上游中途失败但管道末端 tr 仍返回 0 时把残缺订阅替换上线
        if base64 "$SINGBOX_FOLDER_PATH/jh.txt" > "$_raw" 2> /dev/null && [ -s "$_raw" ] \
            && tr -d '\n' < "$_raw" > "$tmp" 2> /dev/null && [ -s "$tmp" ] \
            && mv -f "$tmp" "$out" 2> /dev/null; then
            rm -f "$_raw" 2> /dev/null || true
            chmod 644 "$out" 2> /dev/null || true
            purple "✅  sub.txt 生成成功：$out"
            return 0
        fi
        rm -f "$_raw" "$tmp" 2> /dev/null || true
        red "❌ sub.txt 生成失败（base64）"
        return 1
    fi

    rm -f "$tmp" 2> /dev/null || true
    red "❌ sub.txt 生成失败：系统缺少 openssl/base64 或编码失败"
    return 1
}

# 输出订阅链接
# 域名优先级（自动判定，不接受 sub_domain 手动强制）：
#   固定 Argo > 共享 ws_cdn_cf_host > 任意 Argo(含临时 trycloudflare) > http://IP:nginx_port
# Argo 隧道实际可用性：cloudflared 已存在（PATH 或自定义目录 ${SINGBOX_FOLDER_PATH}）且 进程在运行
# （否则 AGN 域名只是"配置了 Argo"，隧道没连上，走它做订阅会 530）
argo_tunnel_alive() {
    local _bin="" _bin_real="" _pid _exe _cmd _mode="" _aport=""
    if [ -x "$SINGBOX_FOLDER_PATH/cloudflared" ]; then
        _bin="$SINGBOX_FOLDER_PATH/cloudflared"
    elif command -v cloudflared > /dev/null 2>&1; then
        _bin="$(command -v cloudflared 2> /dev/null)"
    else
        return 1
    fi
    [ -n "$_bin" ] || return 1
    # 必须与当前配置的隧道模式一致（固定 JSON / 固定 Token / 临时 URL），
    # 不能只看「有 cloudflared 进程」：旧模式的残留进程或别的 tunnel 都不能算当前隧道存活
    if [ -s "$SINGBOX_FOLDER_PATH/tunnel.yml" ]; then
        _mode="json"
    elif [ -s "$SINGBOX_FOLDER_PATH/sbargotoken" ]; then
        _mode="token"
    elif [ -s "$SINGBOX_FOLDER_PATH/argoport" ]; then
        _mode="temp"
    else
        return 1
    fi
    _bin_real="$(readlink -f "$_bin" 2> /dev/null)" || _bin_real=""
    [ -n "$_bin_real" ] || _bin_real="$_bin"
    if [ -d /proc ]; then
        for _pid in /proc/[0-9]*; do
            _exe="$(readlink "$_pid/exe" 2> /dev/null)" || continue
            case "$_exe" in
                "$_bin" | "$_bin (deleted)" | "$_bin_real" | "$_bin_real (deleted)") ;;
                *) continue ;;
            esac
            _cmd="$(tr '\0' ' ' < "$_pid/cmdline" 2> /dev/null)"
            case "$_mode" in
                json)
                    case "$_cmd" in
                        *tunnel*--config*"$SINGBOX_FOLDER_PATH/tunnel.yml"*) return 0 ;;
                    esac
                    ;;
                token)
                    case "$_cmd" in
                        *tunnel*--token*) return 0 ;;
                    esac
                    ;;
                temp)
                    _aport="$(tr -d '\r\n' < "$SINGBOX_FOLDER_PATH/argoport" 2> /dev/null)"
                    case "$_cmd" in
                        *tunnel*--url*"localhost:${_aport}"*) return 0 ;;
                    esac
                    ;;
            esac
        done
        return 1
    fi
    # 无 /proc 时无法核对隧道模式与命令行，宁可不认定存活，避免误用别的 cloudflared
    return 1
}

show_sub_url() {
    # ✅ 没开订阅直接不输出
    is_true "$(get_subscribe_flag)" || return 0

    local port
    port="$(_eff_nginx_pt)"

    local sub_uuid
    sub_uuid="$(cat "$SINGBOX_FOLDER_PATH/uuid" 2> /dev/null)"

    [ -z "$sub_uuid" ] && return 0

    # 计算 argodomain（由落盘配置决定；未落盘时从 argo.log 抓临时域名）
    local argodomain=""
    argodomain="$(tr -d '\r\n' < "$SINGBOX_FOLDER_PATH/argo_domain" 2> /dev/null)"
    if need_argo 2> /dev/null; then
        argodomain="$(argo_pick_domain)"
    fi

    # 订阅 CDN 域名：共享 ws_cdn_cf_host > vmess 专属 > vless 专属 > trojan 专属（固定顺序取第一个非空）
    local cdn_sub_host cdn_sub_pt
    cdn_sub_host="$(ws_cdn_sub_host)"
    cdn_sub_pt="$(ws_cdn_sub_port)"

    #  ✅ 按预定优先级自动判定订阅域名（不接受 sub_domain 环境变量强制赋值）
    # ✅ 固定 Argo 域名（仅当隧道实际可用时才优先；否则即使配了 agn/agk 也降级，避免 530）
    if [ -n "$argodomain" ] && ! printf '%s' "$argodomain" | grep -q 'trycloudflare\.com$' && argo_tunnel_alive; then
        echo "https://${argodomain}/sub/${sub_uuid}"
        return 0
    fi

    # ✅ 共享/协议专属 CDN 域名（CDN 回源订阅，https；走用户自己的 CDN/Origin Rule，不依赖 Argo 隧道）
    if [ -n "$cdn_sub_host" ]; then
        echo "https://${cdn_sub_host}:${cdn_sub_pt}/sub/${sub_uuid}"
        return 0
    fi

    # ✅ 任意 Argo（含临时 trycloudflare，隧道存活才用）
    if [ -n "$argodomain" ] && argo_tunnel_alive; then
        echo "https://${argodomain}/sub/${sub_uuid}"
        return 0
    fi

    # 普通 http：IP:PORT（兜底）
    local server_ip _si
    server_ip=$(tr -d '\r\n' < "$SINGBOX_FOLDER_PATH/server_ip" 2> /dev/null)

    if [ -z "$server_ip" ] || ! is_valid_ip_strict "$(strip_ip_brackets_all "$server_ip")"; then
        # 同时探测 IPv4/IPv6 并按 ippz 偏好选择，纯 IPv6 主机缺 server_ip 时也能恢复订阅地址
        local _si4 _si6 _si_res
        _si_res="$(check_ip_connectivity "${v46url:-https://icanhazip.com}" 2> /dev/null)"
        _si4="$(printf '%s' "${_si_res%%|*}" | tr -d ' \r\n')"
        _si6="$(printf '%s' "${_si_res##*|}" | tr -d ' \r\n')"
        case "${ipzz:-${ippz:-}}" in
            4) _si="$_si4" ;;
            6) _si="$_si6" ;;
            *)
                if is_valid_ip_strict "$_si4"; then
                    _si="$_si4"
                elif is_valid_ip_strict "$_si6"; then
                    _si="$_si6"
                else
                    _si=""
                fi
                ;;
        esac
        if [ -n "$_si" ] && is_valid_ip_strict "$_si"; then
            _si="$(update_server_ip "$_si" "$out_ip")"
            server_ip="$(add_ipv6_brackets "$_si")"
        fi
    fi
    if [ -z "$server_ip" ] || ! is_valid_ip_strict "$(strip_ip_brackets_all "$server_ip")"; then
        purple "⛔ 无法获取有效服务器地址（server_ip 缺失或检测失败）" >&2
        return 1
    fi

    # ❗ 安全提示：无 Argo/CDN 时订阅只能走明文 HTTP，会暴露订阅 URL（内含所有节点口令）
    #    只应在可信网络使用；如需公网安全订阅请启用固定/临时 Argo 或配置共享 ws_cdn_cf_host
    yellow "⚠️ 订阅走明文 HTTP，且订阅 URL 内含全部节点口令，请勿在不可信网络分享/抓包" >&2
    echo "http://${server_ip}:${port}/sub/${sub_uuid}"
}

# 打印订阅地址（与 `sb list` / 安装完成的输出同一格式），供切换隧道等流程收尾复用：
# 换隧道/换域名后订阅地址会变，用户下一步就是复制这一条，所以必须紧接着状态行打印出来。
print_sub_url_block() {
    yellow "📌 节点订阅地址："
    if ! is_true "$(get_subscribe_flag)"; then
        purple "⛔ 未开启订阅（需要的话到 [4][2] 订阅设置里开启）"
        return 0
    fi
    local _u _b
    _u="$(show_sub_url)"
    if [ -n "$_u" ]; then
        green "$_u"
        if [ -s /var/www/singbox/sub.txt ]; then
            _b="$(wc -c < /var/www/singbox/sub.txt 2> /dev/null | tr -d ' \t')"
            yellow "   订阅文件: /var/www/singbox/sub.txt（${_b} 字节）"
        fi
    else
        purple "⛔ 暂时算不出订阅地址（uuid 缺失或 nginx 尚未就绪）"
    fi
    return 0
}

ensure_and_print_reality_private_for_cip() {
    local want_print="${1:-0}"
    [ "$want_print" = "1" ] || return 0

    if [ -z "$reality_private" ] && [ -s "$SINGBOX_FOLDER_PATH/reality.key" ]; then
        reality_private="$(_to_urlsafe_base64 "$(awk '/PrivateKey/{print $NF; exit}' "$SINGBOX_FOLDER_PATH/reality.key" 2> /dev/null)")"
        reality_public="$(_to_urlsafe_base64 "$(awk '/PublicKey/{print $NF; exit}' "$SINGBOX_FOLDER_PATH/reality.key" 2> /dev/null)")"
    fi

    if [ -n "$reality_private" ]; then
        print_reality_keypair_hint 1
    fi
}

print_reality_key() {
    case "${1:-}" in
        key | rp | showkey)
            ensure_and_print_reality_private_for_cip 1
            ;;
    esac
}

append_jh() {
    # 只写纯文本到聚合文件，禁止任何颜色码污染订阅
    # ❗ 用 printf '%s\n' 而非 echo -e：防止节点名/域名里带 \n、\x.. 时被解释成转义注入订阅内容
    # ✅ 每个节点（协议）之间插一个空行，方便可视化（文件头 / 连续空行都不会出现）
    # _JH_TARGET 用于先写入临时文件、全部成功后再原子替换线上 jh.txt；写入失败记到 _JH_ERR
    local _f="${_JH_TARGET:-$SINGBOX_FOLDER_PATH/jh.txt}"
    if [ -s "$_f" ] && [ -n "$(tail -n1 "$_f" 2>/dev/null)" ]; then
        if ! printf '%s\n' "" >> "$_f" 2>/dev/null; then
            _JH_ERR=1
            return 1
        fi
    fi
    if ! printf '%s\n' "$1" >> "$_f" 2>/dev/null; then
        _JH_ERR=1
        return 1
    fi
    return 0
}

# 插到聚合文件最开头：用于"另一地址族"节点，让客户端列表里它排第一
#   与 append_jh 保持同样的空行规则（条目之间留一行，文件头/连续空行不会出现）
prepend_jh() {
    local _f="${_JH_TARGET:-$SINGBOX_FOLDER_PATH/jh.txt}" _tmp
    _tmp="${_f}.prepend.$$"
    if ( umask 077; {
        printf '%s\n' "$1"
        if [ -s "$_f" ] && [ -n "$(tail -n1 "$_f" 2> /dev/null)" ]; then
            printf '\n'
        fi
        if [ -s "$_f" ]; then
            cat "$_f"
        fi
    } > "$_tmp" 2> /dev/null ) && mv -f "$_tmp" "$_f" 2> /dev/null; then
        return 0
    fi
    rm -f "$_tmp" 2> /dev/null
    _JH_ERR=1
    return 1
}

# 节点名称片段统一做 URL 编码（防空格/#/?/& 等特殊字符破坏链接，同时防换行污染订阅）
node_frag() { url_encode_component "$1"; }

url_encode_component() {
    local s="${1:-}"

    if command -v jq > /dev/null 2>&1; then
        printf '%s' "$s" | jq -sRr @uri
        return
    fi

    printf '%s' "$s" | sed -e 's/%/%25/g' -e 's/@/%40/g' -e 's/#/%23/g' -e 's/:/%3A/g' -e 's/+/%2B/g' -e 's/ /%20/g'
}

url_decode_component() {
    local s="${1:-}"
    # 先把原有反斜杠转义，再把 %XX 转成 \xXX，由 printf %b 解码（兼容 GNU/BusyBox）
    s="$(printf '%s' "$s" | sed -e 's/\\/\\\\/g' -e 's/%\([0-9A-Fa-f][0-9A-Fa-f]\)/\\x\1/g')"
    printf '%b' "$s"
}

json_escape_string() {
    local s="${1:-}"

    if command -v jq > /dev/null 2>&1; then
        printf '%s' "$s" | jq -sRr @json
        return
    fi

    printf '"'
    printf '%s' "$s" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g'
    printf '"'
}

# 定义验证 IP 地址是否合法的函数
is_valid_ip() {
    local ip
    ip="$(strip_ip_brackets "${1:-}")"

    [ -n "$ip" ] || return 1

    # IPv4
    if echo "$ip" | grep -qE '^([0-9]{1,3}\.){3}[0-9]{1,3}$'; then
        return 0
    fi

    # IPv6（宽松判断：包含冒号即可，再配合你原来的正则）
    if echo "$ip" | grep -qE '^([a-fA-F0-9:]+:+)+[a-fA-F0-9]+$'; then
        return 0
    fi

    # 返回1 代表无效的ip
    return 1
}

# 根据 out_ip_local 更新 current_server_ip 的函数，确保返回的 IPv6 不包含中括号
update_server_ip() {
    local current_server_ip="$1"
    local out_ip_local="$2" # 修改变量名，避免与其他地方的 out_ip 混淆

    # 输出调试信息，显示传入的参数
    debug_log "[调试] 原始 current_server_ip: $current_server_ip"
    debug_log "[调试] 原始 out_ip_local: $out_ip_local"

    # 如果 current_server_ip 是 IPv6 地址（即包含中括号），去除中括号
    if echo "$current_server_ip" | grep -q '^\[' && echo "$current_server_ip" | grep -q '\]$'; then
        debug_log "[调试] 去掉 current_server_ip 中的中括号"
        current_server_ip=$(printf '%s' "$current_server_ip" | sed 's/^\[\(.*\)\]$/\1/') # 去掉中括号
        debug_log "[调试] 去掉中括号后的 current_server_ip: $current_server_ip"
    fi

    # 如果 out_ip_local 非空且包含中括号，则去除中括号
    if [ -n "$out_ip_local" ] && echo "$out_ip_local" | grep -q '^\[' && echo "$out_ip_local" | grep -q '\]$'; then
        debug_log "[调试] 去掉 out_ip_local 中的中括号"
        out_ip_local=$(printf '%s' "$out_ip_local" | sed 's/^\[\(.*\)\]$/\1/') # 去掉中括号
        debug_log "[调试] 去掉中括号后的 out_ip_local: $out_ip_local"
    fi

    # 检查 out_ip_local 是否有效；current 为空/非法时直接采用 out_ip，否则要求地址族一致
    if [ -n "$out_ip_local" ] && is_valid_ip_strict "$out_ip_local"; then
        if [ -z "$current_server_ip" ] || ! is_valid_ip "$current_server_ip"; then
            debug_log "[调试] current_server_ip 为空/非法，直接采用 out_ip_local"
            current_server_ip="$out_ip_local"
        elif [ "$current_server_ip" != "$out_ip_local" ]; then
            if echo "$current_server_ip" | grep -q ':' && echo "$out_ip_local" | grep -q ':'; then
                debug_log "[调试] current_server_ip 和 out_ip_local 都是 IPv6，进行更新"
                current_server_ip="$out_ip_local"
            elif ! echo "$current_server_ip" | grep -q ':' && ! echo "$out_ip_local" | grep -q ':'; then
                debug_log "[调试] current_server_ip 和 out_ip_local 都是 IPv4，进行更新"
                current_server_ip="$out_ip_local"
            else
                debug_log "[调试] current_server_ip 和 out_ip_local 类型不同（IPv4 和 IPv6），不进行更新"
            fi
        fi
    else
        debug_log "[调试] out_ip_local 为空或无效，不进行更新"
    fi

    # 输出最终的 server_ip 和 out_ip_local，方便对比
    debug_log "[调试] 最终的 server_ip: $current_server_ip"
    debug_log "[调试] 最终的 out_ip_local: $out_ip_local"

    # 返回更新后的 server_ip，确保不包含中括号
    echo "$current_server_ip"
}

# 给没有中括号的 IPv6 地址加上中括号的函数
add_ipv6_brackets() {
    local ipv6="$1"

    # 如果是 IPv6 地址且没有中括号，添加中括号
    if echo "$ipv6" | grep -q ':' && ! echo "$ipv6" | grep -q '[]]'; then
        echo "[$ipv6]" # 给 IPv6 地址加上中括号
    else
        echo "$ipv6" # 否则返回原始地址
    fi
}

# 去掉 IPv6 的中括号： [2001:db8::1] -> 2001:db8::1
strip_ip_brackets() {
    # todo 要去掉这个函数
    local ip="${1:-}"
    ip="${ip#[}" # 去掉开头的 [
    ip="${ip%]}" # 去掉结尾的 ]
    echo "$ip"
}

# 直连对外域名(direct_host)的 Cloudflare DNS 绑定提醒：A/AAAA 按 server_ip（真实对外 IP）类型自动算，并提醒关闭小黄云
# 有 direct_host 才打印；无则静默。server_ip 文件里的地址就是直连链接实际使用的地址，即"真正要绑的 IP"。
# 精确判断 sb.json 中是否存在指定 tag 的 inbound。
# 不能对整份 JSON 做 grep：用户名、口令等字段里出现 "hy2-sb" 等字样会被误判成已安装该协议，
# 随后生成缺少端口/凭据的残缺节点（甚至读取不存在的端口文件）。
sb_inbound_exists() {
    local _tag="${1:-}" _cfg="${2:-$SINGBOX_FOLDER_PATH/sb.json}"
    [ -n "$_tag" ] && [ -s "$_cfg" ] || return 1
    command -v jq > /dev/null 2>&1 || return 1
    jq -e --arg t "$_tag" 'any(.inbounds[]?; .tag == $t)' "$_cfg" > /dev/null 2>&1
}

# 返回本机已安装的直连协议（按 inbound tag 判断，逗号分隔，如 hysteria2,tuic,socks5；均无则返回空）
direct_installed_proto_list() {
    local _cfg="$SINGBOX_FOLDER_PATH/sb.json" _plist=""
    [ -s "$_cfg" ] || { printf '%s' ""; return 0; }
    sb_inbound_exists "hy2-sb"                  "$_cfg" && _plist="$_plist,hysteria2"
    sb_inbound_exists "tuic-sb"                 "$_cfg" && _plist="$_plist,tuic"
    sb_inbound_exists "vless-reality-vision-sb" "$_cfg" && _plist="$_plist,vless-reality"
    sb_inbound_exists "anytls-sb"               "$_cfg" && _plist="$_plist,anytls"
    sb_inbound_exists "socks5-sb"               "$_cfg" && _plist="$_plist,socks5"
    printf '%s' "${_plist#,}"
}

# 菜单里提示 direct_host 会影响哪些本机已装的直连协议
print_direct_proto_affected() {
    local _plist
    _plist="$(direct_installed_proto_list)"
    if [ -n "$_plist" ]; then
        yellow "  📌 将影响本机已安装的直连协议: ${_plist}"
    else
        yellow "  📌 当前未启用任何直连协议（本设置不影响任何节点）"
    fi
}

print_direct_host_dns_hint() {
    local _dh=""
    [ -s "$SINGBOX_FOLDER_PATH/direct_host" ] || return 0
    _dh="$(cat "$SINGBOX_FOLDER_PATH/direct_host" 2>/dev/null | tr -d '\r\n')"
    [ -n "$_dh" ] || return 0
    local _sip=""
    _sip="$(cat "$SINGBOX_FOLDER_PATH/server_ip" 2>/dev/null | tr -d '[]\r\n')"
    # 统计本机实际安装的直连协议（按 inbound tag 判断），提醒时只列真正受影响的已装协议
    local _plist
    _plist="$(direct_installed_proto_list)"
    if [ -n "$_plist" ]; then
        purple "  ⚠️ direct_host 对外域名「${_dh}」会影响本机已安装的直连协议（${_plist}）链接，请去 Cloudflare DNS 添加解析记录："
    else
        purple "  ⚠️ direct_host 对外域名「${_dh}」已设置，但当前未启用任何直连协议（此项可忽略），请去 Cloudflare DNS 添加解析记录："
    fi
    if [ -n "$_sip" ] && echo "$_sip" | grep -q ':'; then
        green "    AAAA 记录:  ${_dh} → ${_sip}"
    elif [ -n "$_sip" ]; then
        green "    A 记录:     ${_dh} → ${_sip}"
    else
        yellow "    （未读取到 server_ip，请把该域名绑定到你当前出口 IP）"
    fi
    yellow "    ⛔ 小黄云(Proxy)务必关闭（灰云/DNS only）；开着则 UDP 直连(hy2/tuic)会失败"
    yellow "    （Argo / CDN 回源(ws_cdn)协议有自己的 CDN 域名，不受 direct_host 影响）"
    echo ""
    echo ""
}

# show nodes
cip() {
    local _gen_rc=0
    echo
    geo_prefetch
    if ! is_installed_sb; then
        red "  ⚠️  尚未安装节点，请先安装节点"
        echo ""
        return
    fi
    # 显示 Singbox 状态（与主菜单顶部一致）
    menu_status_block
    echo

    # 显示本机 v4/v6 + 地区，并在出口 IP 变更时提示
    show_local_ip_info_with_out_ip_hint

    regenerate_links_and_sub "$1" || _gen_rc=$?

    echo
    yellow "📌 节点订阅地址："
    if ! is_true "$(get_subscribe_flag)"; then
        purple "⛔ 未开启订阅"
    else
        green "$(show_sub_url)"
    fi

    echo
    print_install_cmd_path

    echo
    yellow "聚合节点: cat $SINGBOX_FOLDER_PATH/jh.txt"
    yellow "========================================================="
    showmode
    return "$_gen_rc"

}

# =========================
# 另一地址族节点：v4 / v6 同时有效时，给"第一个打印出来的直连协议"再补一条同协议节点
#   - 只补一条（_ALT_DONE 标记，后续协议调用直接返回）
#   - 直连地址是域名（direct_host 掩码）时不补：地址是域名就不存在"另一族"
#   - 拿不到两族地址时不补
# =========================
alt_family_addr() {
    local _main="${1:-}" _ip4d _ip6d _pick
    [ -n "$(cat "$SINGBOX_FOLDER_PATH/direct_host" 2> /dev/null | tr -d '\r\n')" ] && return 0
    _ip4d="$(cat "$SINGBOX_FOLDER_PATH/ip_v4" 2> /dev/null | tr -d '\r\n')"
    _ip6d="$(cat "$SINGBOX_FOLDER_PATH/ip_v6" 2> /dev/null | tr -d '\r\n')"
    [ -n "$_ip4d" ] && [ -n "$_ip6d" ] || return 0
    case "$(strip_ip_brackets_all "$_main")" in
        *:*) _pick="$_ip4d" ;;
        *) _pick="$_ip6d" ;;
    esac
    # 打印前再筛一次（覆盖老安装留下的过期文件）：
    #   - IPv6 必须是公网地址，返回时加 []
    #   - IPv4 必须公网可入站（CGNAT/私有/Cloudflare 等 CDN 段直接放弃这条），IPv4 绝不加方括号
    if printf '%s' "$_pick" | grep -q ':'; then
        _is_valid_ipv6_strict "$_pick" || return 0
        _ipv6_is_global "$_pick" || return 0
        printf '[%s]' "$_pick"
    else
        _is_valid_ipv4_strict "$_pick" || return 0
        _ipv4_is_public "$_pick" || return 0
        printf '%s' "$_pick"
    fi
}

# $1=协议(hy2|tuic|vless|anytls) $2=端口 $3=sni
alt_family_emit() {
    local _proto="$1" _port="$2" _sni="$3" _addr_alt _tag _link _lname
    [ -n "${_ALT_DONE:-}" ] && return 0
    _addr_alt="$(alt_family_addr "$addr")"
    [ -n "$_addr_alt" ] || return 0
    _ALT_DONE=1
    case "$(strip_ip_brackets_all "$addr")" in
        *:*) _tag="IPv4" ;;
        *) _tag="IPv6" ;;
    esac
    case "$_proto" in
        hy2)
            _lname="Hysteria2"
            _link="hysteria2://$uuid@${_addr_alt}:${_port}/?sni=${_sni}&insecure=1${_hy2_pin}&alpn=h3&obfs=none#$(node_frag "${sxname}hy2-${_tag}")"
            ;;
        tuic)
            _lname="TUIC"
            _link="tuic://${uuid}:${uuid}@${_addr_alt}:${_port}?sni=${_sni}&congestion_control=bbr&security=tls&udp_relay_mode=native&alpn=h3&allow_insecure=1#$(node_frag "${sxname}tuic-${_tag}")"
            ;;
        vless)
            _lname="VLESS-Reality-Vision"
            _link="vless://${uuid}@${_addr_alt}:${_port}?encryption=none&flow=xtls-rprx-vision&security=reality&sni=${_sni}&fp=chrome&pbk=${public_key}&sid=${short_id}&type=tcp&headerType=none#$(node_frag "${sxname}vless-reality-${_tag}")"
            ;;
        anytls)
            _lname="AnyTLS"
            _link="anytls://${uuid}@${_addr_alt}:${_port}?security=tls&sni=${_sni}&fp=firefox&insecure=1&allowInsecure=1&type=tcp#$(node_frag "${sxname}anytls-${_tag}")"
            ;;
        *) return 0 ;;
    esac
    yellow "🎯【 ${_lname} - ${_tag} 】(直连协议，另一地址族)"
    green "$_link"
    # 这条要排在订阅最前面：客户端里一眼能看到"另一地址族"的备用入口
    prepend_jh "$_link"
    echo
}

# 节点 URI 中的 host 片段：裸 IPv6 必须加 []，否则 host:port 会被客户端错误解析
_uri_host() {
    local h="${1:-}"
    case "$h" in
        \[*\]) printf '%s' "$h" ;;
        *:*)   printf '[%s]' "$h" ;;
        *)     printf '%s' "$h" ;;
    esac
}

# 根据当前配置文件重新生成 jh.txt 并刷新订阅（SNI/端口/Argo 等变更后调用）
# 生成 jh.txt / sub.txt 的并发锁：watchdog 的 `sb-cmd sub` 与手工菜单可能同时触发，
# 两个进程各自 rm 一次再各追加一遍，就会出现节点条数翻倍 / 内容互相覆盖（3.2.82 修复）。
# 用 mkdir 原子抢锁；pid 已死或目录超过 3 分钟视为陈旧锁直接接管；等待上限 SUBGEN_LOCK_WAIT 秒。
# 读取进程启动时间（/proc/<pid>/stat 第 22 列）：用于区分「锁持有者仍在跑」和「pid 被复用」
_proc_start_of() {
    local _pid="${1:-}" _rest
    case "$_pid" in '' | *[!0-9]*) return 1 ;; esac
    [ -r "/proc/$_pid/stat" ] || return 1
    _rest="$(sed 's/.*) //' "/proc/$_pid/stat" 2> /dev/null)" || return 1
    [ -n "$_rest" ] || return 1
    printf '%s' "$_rest" | awk '{print $20}'
}

# 判定当前锁是否已陈旧（持有者退出 / pid 被复用 / 老锁且超 3 分钟无启动时间）
_subgen_lock_is_stale() {
    local lk="$1" _p="" _stored="" _actual=""
    _p="$(cat "$lk/pid" 2> /dev/null | tr -d ' \r\n')"
    # 持有者已经退出（被 kill / 超时结束）→ 陈旧
    if [ -n "$_p" ] && ! kill -0 "$_p" 2> /dev/null; then
        return 0
    fi
    if [ -n "$_p" ]; then
        _stored="$(cat "$lk/start" 2> /dev/null | tr -d ' \r\n')"
        _actual="$(_proc_start_of "$_p" 2> /dev/null || true)"
        # 启动时间对不上 = pid 已被系统复用给其它进程 → 旧锁已失效
        if [ -n "$_stored" ] && [ -n "$_actual" ] && [ "$_stored" != "$_actual" ]; then
            return 0
        fi
    fi
    # 只在拿不到启动时间（老锁/无 /proc）且目录超过 3 分钟时才按陈旧锁处理；
    # 持有者 pid 仍存活且启动时间匹配时绝不抢占，避免两个进程同时改 jh.txt
    if [ -z "$_stored" ] && [ -n "$(find "$lk" -maxdepth 0 -mmin +3 2> /dev/null)" ]; then
        return 0
    fi
    return 1
}

subgen_lock_acquire() {
    local lk="$LOGS_DIR/.subgen.lock" _max="${SUBGEN_LOCK_WAIT:-30}" _i=0 _brk=""
    case "$_max" in '' | *[!0-9]*) _max=30 ;; esac
    [ "$_max" -lt 0 ] && _max=0
    mkdir -p "$LOGS_DIR" 2> /dev/null
    # 用 -le：SUBGEN_LOCK_WAIT=0 也应至少尝试一次抢锁，而不是直接判定失败
    while [ "$_i" -le "$_max" ]; do
        if mkdir "$lk" 2> /dev/null; then
            # 必须先把持有者 pid 落盘再宣告拿到锁：pid 写失败就撤销本次抢锁重试，
            # 否则 release 看到空 pid 或其它等待者会误判持有者身份
            if ! printf '%s\n' "$$" > "$lk/pid" 2> /dev/null; then
                rm -rf "$lk" 2> /dev/null || true
                sleep 1
                _i=$((_i + 1))
                continue
            fi
            _proc_start_of "$$" > "$lk/start" 2> /dev/null || true
            SUBGEN_LOCK_HELD=1
            return 0
        fi
        if _subgen_lock_is_stale "$lk"; then
            # 接管陈旧锁必须串行化：用 .break 守卫 + 持守卫后重新校验，
            # 避免两个等待者同时判断陈旧、A 刚建好新锁又被 B 的旧结论删掉
            _brk="${lk}.break"
            if mkdir "$_brk" 2> /dev/null; then
                if _subgen_lock_is_stale "$lk"; then
                    # 删除失败时也必须走 sleep+计数，避免快速自旋绕过 SUBGEN_LOCK_WAIT 上限
                    if rm -rf "$lk" 2> /dev/null; then
                        rmdir "$_brk" 2> /dev/null || true
                        continue
                    fi
                fi
                rmdir "$_brk" 2> /dev/null || true
                sleep 1
                _i=$((_i + 1))
                continue
            fi
            # 守卫进程异常死亡时不能永久阻塞：超过 1 分钟清掉守卫
            if [ -n "$(find "$_brk" -maxdepth 0 -mmin +1 2> /dev/null)" ]; then
                rm -rf "$_brk" 2> /dev/null || true
            fi
            sleep 1
            _i=$((_i + 1))
            continue
        fi
        sleep 1
        _i=$((_i + 1))
    done
    return 1
}

subgen_lock_release() {
    if [ "${SUBGEN_LOCK_HELD:-0}" = "1" ]; then
        local _p=""
        _p="$(cat "$LOGS_DIR/.subgen.lock/pid" 2> /dev/null | tr -d ' \r\n')"
        # 只释放明确写着本进程 pid 的锁：若锁已被接管，或新持有者刚 mkdir 完但还没写完 pid
        # （此时 pid 文件为空），都不能删掉对方的锁目录
        if [ -n "$_p" ] && [ "$_p" = "$$" ]; then
            rm -rf "$LOGS_DIR/.subgen.lock" 2> /dev/null || true
        fi
        SUBGEN_LOCK_HELD=0
    fi
}

# 对外入口：拿不到锁说明另一个进程正在做同样的生成 → 跳过（不再重复 rm+追加）
regenerate_links_and_sub() {
    if ! subgen_lock_acquire; then
        yellow "⚠ 另一个进程正在生成节点/订阅（锁：$LOGS_DIR/.subgen.lock，pid $(cat "$LOGS_DIR/.subgen.lock/pid" 2> /dev/null)），本次跳过"
        return 1
    fi
    _regen_links_body "$@"
    _rls_rc=$?
    subgen_lock_release
    return "$_rls_rc"
}

# 读取协议端口的权威值：优先 sb.json 里的 listen_port，缺失时回退落盘端口文件；
# 空值/非法值返回 1（调用方中止生成并保留旧 jh.txt，不能写出残缺链接）
_regen_proto_port() {
    local _tag="$1" _pfile="$2" _p=""
    _p="$(jq -r --arg t "$_tag" '.inbounds[]? | select(.tag == $t) | .listen_port // empty' \
        "$SINGBOX_FOLDER_PATH/sb.json" 2> /dev/null | head -n1)"
    if [ -z "$_p" ] && [ -s "$SINGBOX_FOLDER_PATH/$_pfile" ]; then
        _p="$(tr -d '\r\n' < "$SINGBOX_FOLDER_PATH/$_pfile" 2> /dev/null)"
    fi
    case "$_p" in '' | *[!0-9]*) return 1 ;; esac
    [ "${#_p}" -le 5 ] || return 1
    _p=$((10#$_p))
    [ "$_p" -ge 1 ] && [ "$_p" -le 65535 ] || return 1
    printf '%s' "$_p"
}

_regen_links_body() {
    local _cip_arg="${1:-}"
    local uuid server_ip sxname port_hy2 hy_sni SHA256_hy2 port_tu tu_sni password
    local port_vlr public_key short_id vl_sni port_any any_sni
    local _ALT_DONE=""
    local argodomain sbtk
    local _ap _ah _apt _argo_link _argo_printed
    local hy2_link tuic_link vless_link anytls_link
    local _ws_cdn_printed _ws_link _ws_h _ws_s _ws_p
    local port_socks5 socks5_username socks5_password socks5_user_enc socks5_pass_enc socks5_link
    # 块头一次性打印：节点按「直连 / Argo / ws_cdn 回源 / Socks5」分块显示
    local -A _BH=()
    _hdr() { # $1=块key  $2=标题（同 key 只打印一次）
        [ -n "${_BH[$1]+x}" ] && return 0
        _BH[$1]=1
        yellow "---------------------------------------------------------"
        yellow "$2"
        yellow "---------------------------------------------------------"
        echo
    }

    uuid=$(cat "$SINGBOX_FOLDER_PATH/uuid")
    server_ip=$(cat "$SINGBOX_FOLDER_PATH/server_ip" 2> /dev/null)
    # 直连协议对外域名（direct_host 落盘的文件）→ 有掩码时直连链接地址用域名，无则用真实 server_ip
    # 说明：direct_host 只影响直连协议，Argo/回源协议的链接用各自 CDN 域名，不受影响
    local addr _dh=""
    _dh="$(cat "$SINGBOX_FOLDER_PATH/direct_host" 2> /dev/null | tr -d '\r\n' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"
    addr="${_dh:-$server_ip}"
    # 清洗 name（去掉 CR/LF，防跨行注入订阅）
    sxname=$(cat "$SINGBOX_FOLDER_PATH/name" 2> /dev/null | tr -d '\r\n')

    # 先校验关键字段再删除旧 jh.txt：uuid/server_ip 损坏时保留旧节点列表，避免把订阅清空或写入空凭据
    if [ -z "$uuid" ] || ! _uuid_is_valid "$uuid"; then
        red "❌ uuid 文件缺失或非法，已中止生成节点/订阅（保留原 jh.txt）" >&2
        return 1
    fi
    if [ -n "$_dh" ]; then
        if ! is_valid_domain "$_dh"; then
            red "❌ direct_host 文件内容非法（${_dh}），已中止生成节点/订阅（保留原 jh.txt）" >&2
            return 1
        fi
    elif [ -z "$server_ip" ] || ! is_valid_ip_strict "$(strip_ip_brackets_all "$server_ip")"; then
        red "❌ server_ip 缺失或非法（${server_ip:-空}），已中止生成节点/订阅（保留原 jh.txt）" >&2
        return 1
    fi
    # sb.json 缺失/损坏或缺少 jq 时，下面 sb_inbound_exists 会全部返回假 → 不能先清空旧 jh.txt，
    # 否则会把可用节点和订阅一起清空还报成功
    if [ ! -s "$SINGBOX_FOLDER_PATH/sb.json" ] \
        || ! command -v jq > /dev/null 2>&1 \
        || ! jq empty "$SINGBOX_FOLDER_PATH/sb.json" > /dev/null 2>&1; then
        red "❌ sb.json 缺失、损坏或缺少 jq，已中止生成节点/订阅（保留原 jh.txt）" >&2
        return 1
    fi
    # 新节点列表先写临时文件，全部生成成功后再替换 jh.txt；中途失败保留旧节点/订阅
    local _gen_jh="${SINGBOX_FOLDER_PATH}/.jh.new.$$"
    rm -f "$_gen_jh" 2> /dev/null || {
        red "❌ 清理临时节点文件失败：${_gen_jh}" >&2
        return 1
    }
    # 从创建起就 umask 077（临时文件含全部节点口令，不能先按默认 umask 短暂可读）
    if ! ( umask 077; : > "$_gen_jh" ) 2> /dev/null; then
        red "❌ 创建临时节点文件失败：${_gen_jh}" >&2
        return 1
    fi
    _JH_TARGET="$_gen_jh"
    _JH_ERR=0

    echo "*********************************************************"
    purple "Singbox脚本输出节点配置如下："
    echo
    # Hysteria2 protocol (hy2)
    if sb_inbound_exists "hy2-sb"; then
        _hdr d "直连协议信息"
        if ! port_hy2="$(_regen_proto_port "hy2-sb" port_hy2)"; then
            rm -f "$_gen_jh" 2> /dev/null
            _JH_TARGET=""
            red "❌ Hysteria2 端口缺失或非法，已中止生成节点/订阅（保留原 jh.txt）" >&2
            return 1
        fi
        hy_sni=$(cat "$SINGBOX_FOLDER_PATH/hy_sni")
        SHA256_hy2=""
        if [ -s "$SINGBOX_FOLDER_PATH/cert.pem" ] \
            && openssl x509 -in "$SINGBOX_FOLDER_PATH/cert.pem" -noout > /dev/null 2>&1; then
            SHA256_hy2=$(openssl x509 -in "$SINGBOX_FOLDER_PATH/cert.pem" -outform DER 2>/dev/null | sha256sum | awk '{print $1}')
        fi
        # 证书缺失/解析失败时 sha256sum 会给出「空输入」的固定哈希（e3b0c442…），客户端按它校验必然连不上，
        # 这种情况宁可不带 pinSHA256
        case "$SHA256_hy2" in
            "" | e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855) SHA256_hy2="" ;;
        esac
        _hy2_pin=""
        [ -n "$SHA256_hy2" ] && _hy2_pin="&pinSHA256=${SHA256_hy2}"
        hy2_link="hysteria2://$uuid@$addr:$port_hy2/?sni=${hy_sni}&insecure=1${_hy2_pin}&alpn=h3&obfs=none#$(node_frag "${sxname}hy2")"
        yellow "🎯【 Hysteria2 】(直连协议)"
        green "$hy2_link"
        append_jh "$hy2_link"
        echo
        alt_family_emit hy2 "$port_hy2" "$hy_sni"
    fi

    # TUIC protocol (tuic or tupt)
    if sb_inbound_exists "tuic-sb"; then
        if ! port_tu="$(_regen_proto_port "tuic-sb" port_tu)"; then
            rm -f "$_gen_jh" 2> /dev/null
            _JH_TARGET=""
            red "❌ TUIC 端口缺失或非法，已中止生成节点/订阅（保留原 jh.txt）" >&2
            return 1
        fi
        tu_sni=$(cat "$SINGBOX_FOLDER_PATH/tu_sni")
        password=$uuid

        tuic_link="tuic://${uuid}:${password}@${addr}:${port_tu}?sni=${tu_sni}&congestion_control=bbr&security=tls&udp_relay_mode=native&alpn=h3&allow_insecure=1#$(node_frag "${sxname}tuic")"
        yellow "🎯【 TUIC 】(直连协议)"
        green "$tuic_link"
        append_jh "$tuic_link"
        echo
        alt_family_emit tuic "$port_tu" "$tu_sni"
    fi
    # VLESS-Reality-Vision protocol (vless-reality-vision)
    if sb_inbound_exists "vless-reality-vision-sb"; then
        if ! port_vlr="$(_regen_proto_port "vless-reality-vision-sb" port_vlr)"; then
            rm -f "$_gen_jh" 2> /dev/null
            _JH_TARGET=""
            red "❌ VLESS-Reality 端口缺失或非法，已中止生成节点/订阅（保留原 jh.txt）" >&2
            return 1
        fi
        public_key="$(_to_urlsafe_base64 "$(sed -n '2p' "$SINGBOX_FOLDER_PATH/reality.key" | awk '{print $2}')")"
        short_id=$(cat "$SINGBOX_FOLDER_PATH/short_id")
        vl_sni=$(cat "$SINGBOX_FOLDER_PATH/vl_sni")

        debug_log "【调试】regenerate_links_and_sub函数中的short_id,值为:$short_id"

        vless_link="vless://${uuid}@${addr}:${port_vlr}?encryption=none&flow=xtls-rprx-vision&security=reality&sni=${vl_sni}&fp=chrome&pbk=${public_key}&sid=${short_id}&type=tcp&headerType=none#$(node_frag "${sxname}vless-reality")"
        yellow "🎯【 VLESS-Reality-Vision 】(直连协议)"
        green "$vless_link"
        append_jh "$vless_link"
        echo
        alt_family_emit vless "$port_vlr" "$vl_sni"

        # 查看节点时提示用户保存私钥（方便下次保持节点一致）,一般这里的$1值为"key"
        print_reality_key "$_cip_arg"
    fi
    # AnyTLS protocol output
    if sb_inbound_exists "anytls-sb"; then
        if ! port_any="$(_regen_proto_port "anytls-sb" port_any)"; then
            rm -f "$_gen_jh" 2> /dev/null
            _JH_TARGET=""
            red "❌ AnyTLS 端口缺失或非法，已中止生成节点/订阅（保留原 jh.txt）" >&2
            return 1
        fi
        any_sni=$(cat "$SINGBOX_FOLDER_PATH/any_sni")

        anytls_link="anytls://${uuid}@${addr}:${port_any}?security=tls&sni=${any_sni}&fp=firefox&insecure=1&allowInsecure=1&type=tcp#$(node_frag "${sxname}anytls")"
        yellow "🔐【 AnyTLS 】(直连协议)"
        green "$anytls_link"
        append_jh "$anytls_link"
        echo
        alt_family_emit anytls "$port_any" "$any_sni"
    fi

    # 直连块（hy2/tuic/vless-reality/anytls）结束：若设置了 direct_host（对外域名），提醒 Cloudflare DNS 绑定 + 关小黄云（仅直连协议受影响，显示一次）
    print_direct_host_dns_hint

    argodomain=""
    if need_argo; then
        argodomain="$(argo_pick_domain)"
    fi

    if [ -n "$argodomain" ] && need_argo; then
        uuid=$(cat "$SINGBOX_FOLDER_PATH/uuid")
        sbtk=$(cat "$SINGBOX_FOLDER_PATH/sbargotoken" 2> /dev/null)
        yellow "---------------------------------------------------------"
        yellow "Argo隧道信息 (走 Argo 回源端口: $(cat $SINGBOX_FOLDER_PATH/argoport 2> /dev/null))"
        yellow "---------------------------------------------------------"
        yellow "Argo域名: ${argodomain}"
        #输出 argo token
        if [ -n "${sbtk}" ]; then
            yellow "Argo固定隧道token:"
            green "${sbtk}"
        fi

        # Argo 多协议节点：逐协议遍历，各自取专属 host/pt（回退共享 argo_cf_host/argo_cf_pt）
        _argo_printed=false
        for _ap in vmess vless trojan; do
            argo_proto_enabled "$_ap" || continue
            case "$_ap" in
                vmess)  sb_inbound_exists 'vmess-sb'  || continue ;;
                vless)  sb_inbound_exists 'vless-ws-sb' || continue ;;
                trojan) sb_inbound_exists 'trojan-ws-sb' || continue ;;
            esac
            _ah="$(argo_eff_host "$_ap")"
            [ -n "$_ah" ] || continue
            _apt="$(argo_eff_pt "$_ap")"
            case "$_ap" in
                vmess)
                    _argo_link="vmess://$(printf '%s' "{\"v\":\"2\",\"ps\":$(json_escape_string "${sxname}vmess-ws-tls-argo"),\"add\":$(json_escape_string "${_ah}"),\"port\":\"${_apt}\",\"id\":\"$uuid\",\"aid\":\"0\",\"net\":\"ws\",\"host\":$(json_escape_string "${argodomain}"),\"path\":\"/${uuid}-vm\",\"tls\":\"tls\",\"sni\":$(json_escape_string "${argodomain}")}" | base64 | tr -d '\n\r')"
                    ;;
                trojan)
                    _argo_link="trojan://${uuid}@$(_uri_host "$_ah"):${_apt}?security=tls&type=ws&host=${argodomain}&path=%2F${uuid}-tr&sni=${argodomain}&fp=chrome#$(node_frag "${sxname}trojan-ws-tls-argo")"
                    ;;
                vless)
                    _argo_link="vless://${uuid}@$(_uri_host "$_ah"):${_apt}?encryption=none&security=tls&type=ws&host=${argodomain}&path=%2F${uuid}-vl&sni=${argodomain}&fp=chrome#$(node_frag "${sxname}vless-ws-tls-argo")"
                    ;;
            esac
            green ""
            yellow "🎯 ${_apt}端口 ${_ap}-Argo TLS 节点 (优选IP可替换):"
            green "$_argo_link"
            append_jh "$_argo_link"
            _argo_printed=true
        done
        # Argo 段整体结束后补一个空行，避免最后一条节点链接和后面的日志粘在一起
        [ "$_argo_printed" = "true" ] && echo
        unset _argo_link _ah _apt _argo_printed
    fi

    # ---------- Vmess/Vless/Trojan WS 走 CDN 回源（经 CDN 反代到 nginx，不使用 Argo） ----------
    # 每个协议可用不同回源域名（Cloudflare origin rule 多个回源域名同 A 记录）；
    # 与 Argo 节点共用同一本地 ws 端口/nginx 反代，仅客户端握手域名不同，可并存输出
    _ws_cdn_printed=false
    for _p in vmess vless trojan; do
        ws_cdn_proto_enabled "$_p" || continue
        case "$_p" in
            vmess)  sb_inbound_exists 'vmess-ws-cdn-sb'  || continue ;;
            vless)  sb_inbound_exists 'vless-ws-cdn-sb' || continue ;;
            trojan) sb_inbound_exists 'trojan-ws-cdn-sb' || continue ;;
        esac
        _ws_h="$(ws_cdn_eff_host "$_p")"
        [ -n "$_ws_h" ] || continue
        _ws_s="$(ws_cdn_eff_sni "$_p")"
        _ws_p="$(ws_cdn_eff_pt "$_p")"
        # SNI 缺失提示：host 是优选 IP 或未配置任何 sni 时，wss 无法做 TLS 校验，明确提示用户
        if [ -z "$_ws_s" ]; then
            yellow "⚠️ ${_p}-WS-CDN：连接地址(${_ws_h})是 IP/域名但未提供真实回源域名 SNI，客户端将无法校验 TLS。"
            yellow "   请设置 ws_cdn_${_p}_sni（或共享 ws_cdn_sni）为真实回源域名，或在菜单「node → SNI/CDN 设置」中修改。"
        fi
        case "$_p" in
            vless)
                # add/host 连接地址用 _ws_h（CF 优选域名/优选IP），host 头与 SNI 用真实回源域名 _ws_s
                _ws_link="vless://${uuid}@$(_uri_host "$_ws_h"):${_ws_p}?encryption=none&security=tls&type=ws&host=${_ws_s}&path=%2F${uuid}-vl-cdn&sni=${_ws_s}&fp=chrome#$(node_frag "${sxname}vless-ws-cdn")"
                ;;
            vmess)
                # add 连接地址用 _ws_h（优选域名/优选IP），host 头与 SNI 用真实回源域名 _ws_s
                _ws_link="vmess://$(printf '%s' "{\"v\":\"2\",\"ps\":$(json_escape_string "${sxname}vmess-ws-cdn"),\"add\":$(json_escape_string "${_ws_h}"),\"port\":\"${_ws_p}\",\"id\":\"$uuid\",\"aid\":\"0\",\"net\":\"ws\",\"host\":$(json_escape_string "${_ws_s}"),\"path\":\"/${uuid}-vm-cdn\",\"tls\":\"tls\",\"sni\":$(json_escape_string "${_ws_s}")}" | base64 | tr -d '\n\r')"
                ;;
            trojan)
                # add/host 连接地址用 _ws_h，host 头与 SNI 用真实回源域名 _ws_s
                _ws_link="trojan://${uuid}@$(_uri_host "$_ws_h"):${_ws_p}?security=tls&type=ws&host=${_ws_s}&path=%2F${uuid}-tr-cdn&sni=${_ws_s}&fp=chrome#$(node_frag "${sxname}trojan-ws-cdn")"
                ;;
        esac
        if [ "$_ws_cdn_printed" = "false" ]; then
            yellow "---------------------------------------------------------"
            yellow "WS-CDN 回源协议信息"
            yellow "---------------------------------------------------------"
            echo
            _ws_cdn_printed=true
        fi
        yellow "🎯【 ${_p}-WS-CDN 回源 】(经 CDN 回源到服务器 nginx_pt=$(_eff_nginx_pt))"
        green "$_ws_link"
        append_jh "$_ws_link"
        echo
    done
    unset _ws_link _ws_h _ws_s _ws_p _ws_cdn_printed

    # Socks5 protocol output
    if sb_inbound_exists "socks5-sb"; then
        port_socks5=$(jq -r '.inbounds[] | select(.tag == "socks5-sb") | .listen_port' "$SINGBOX_FOLDER_PATH/sb.json")
        socks5_username=$(jq -r '.inbounds[] | select(.tag == "socks5-sb") | .users[0].username' "$SINGBOX_FOLDER_PATH/sb.json")
        socks5_password=$(jq -r '.inbounds[] | select(.tag == "socks5-sb") | .users[0].password' "$SINGBOX_FOLDER_PATH/sb.json")

        socks5_user_enc=$(url_encode_component "$socks5_username")
        socks5_pass_enc=$(url_encode_component "$socks5_password")
        socks5_link="socks5://${socks5_user_enc}:${socks5_pass_enc}@${addr}:${port_socks5}#$(node_frag "${sxname}socks5")"
        yellow "🧦【 Socks5 】(此协议请不要直接在客户端里直连使用)"
        green "$socks5_link"
        local _wl_flag_val=""
        [ -s "$SINGBOX_FOLDER_PATH/socks5_wl_flag" ] && _wl_flag_val=$(cat "$SINGBOX_FOLDER_PATH/socks5_wl_flag" | tr -d '\r\n')
        if is_true "$_wl_flag_val"; then
            local _wl_ips_val=""
            [ -s "$SINGBOX_FOLDER_PATH/socks5_ips" ] && _wl_ips_val=$(cat "$SINGBOX_FOLDER_PATH/socks5_ips" | tr -d '\r\n')
            if [ -n "$_wl_ips_val" ]; then
                yellow "   ↳ 入站白名单已开启(防火墙规则)，仅允许: ${_wl_ips_val}"
            else
                yellow "   ↳ 入站白名单已开启（IP列表为空，等同于关闭）"
            fi
        else
            yellow "   ↳ 入站白名单未开启，所有IP均可访问"
        fi
        append_jh "$socks5_link"
        echo
    fi

    if [ "${_JH_ERR:-0}" = "1" ]; then
        rm -f "$_gen_jh" 2> /dev/null
        _JH_TARGET=""
        red "❌ 写入新节点列表失败，已保留原 jh.txt/订阅" >&2
        return 1
    fi
    if [ ! -s "$_gen_jh" ] \
        && ! jq -e '((.inbounds // []) | length) == 0' "$SINGBOX_FOLDER_PATH/sb.json" > /dev/null 2>&1; then
        rm -f "$_gen_jh" 2> /dev/null
        _JH_TARGET=""
        red "❌ sb.json 中有 inbound 但未生成任何节点，已保留原 jh.txt/订阅" >&2
        return 1
    fi
    if [ ! -e "$_gen_jh" ]; then
        : > "$_gen_jh" 2> /dev/null || {
            _JH_TARGET=""
            red "❌ 创建临时节点文件失败：${_gen_jh}" >&2
            return 1
        }
    fi
    chmod 600 "$_gen_jh" 2> /dev/null || true
    local _old_jh_bak="" _had_old_jh=0
    if [ -s "$SINGBOX_FOLDER_PATH/jh.txt" ]; then
        _old_jh_bak="${SINGBOX_FOLDER_PATH}/.jh.old.$$"
        if ! cp -p "$SINGBOX_FOLDER_PATH/jh.txt" "$_old_jh_bak" 2> /dev/null; then
            rm -f "$_gen_jh" 2> /dev/null
            _JH_TARGET=""
            red "❌ 备份原 jh.txt 失败，已中止生成（保留原节点/订阅）" >&2
            return 1
        fi
        _had_old_jh=1
    fi
    if ! mv -f "$_gen_jh" "$SINGBOX_FOLDER_PATH/jh.txt" 2> /dev/null; then
        rm -f "$_gen_jh" "$_old_jh_bak" 2> /dev/null
        _JH_TARGET=""
        red "❌ 替换 jh.txt 失败，已保留原节点/订阅" >&2
        return 1
    fi
    _JH_TARGET=""
    chmod 600 "$SINGBOX_FOLDER_PATH/jh.txt" 2> /dev/null || true

    local _sub_rc=0
    update_subscription_file || _sub_rc=$?
    if [ "$_sub_rc" -ne 0 ]; then
        # 订阅文件没有更新成功：恢复旧 jh.txt，避免节点列表与旧 sub.txt 不一致
        if [ "$_had_old_jh" = "1" ]; then
            if mv -f "$_old_jh_bak" "$SINGBOX_FOLDER_PATH/jh.txt" 2> /dev/null; then
                chmod 600 "$SINGBOX_FOLDER_PATH/jh.txt" 2> /dev/null || true
            else
                # 恢复失败时保留备份，绝不删除最后一份可用节点列表
                red "❌ 恢复原 jh.txt 失败，旧节点列表备份保留在：${_old_jh_bak}" >&2
            fi
        else
            rm -f "$SINGBOX_FOLDER_PATH/jh.txt" 2> /dev/null || true
        fi
        return "$_sub_rc"
    fi
    [ "$_had_old_jh" = "1" ] && rm -f "$_old_jh_bak" 2> /dev/null || true

    # 自动上报（默认关闭）：只有 REPORT_FLAG=1 才把节点推到 sub-merge
    # 节点文件为空时不要触发上报（submerge_report 会尝试重新生成并抢同一把生成锁，空等 30s）
    if [ -s "$SINGBOX_FOLDER_PATH/jh.txt" ]; then
        submerge_auto_report || true
    fi
    return 0
}

# SNI/端口等配置修改后统一调用：先刷新订阅，最后重启 sing-box 使新配置生效
# 返回非零表示节点/订阅生成或服务重启任一步失败
refresh_sb_and_sub() {
    local _rc=0
    regenerate_links_and_sub || _rc=$?
    sbrestart || _rc=$?
    return "$_rc"
}

# 卸载沙箱 Nginx：mode=del 仅停进程保留二进制；mode=delall 删除整个沙箱目录。
# 绝不 pkill 按名进程、绝不 stop/disable 系统或宝塔的 nginx 服务。
cleanup_nginx() {
    local mode="${1:-del}" _stop_rc=0

    # 先移除服务托管，再停进程（否则 systemd 会把刚停的 nginx 又拉起来）
    remove_nginx_unit

    # 停沙箱进程（按 pid 文件）；失败不能让卸载继续报成功
    nginx_stop || _stop_rc=$?
    # pid 文件丢了 / 手动拉起过的孤儿：按 exe 路径兜底清掉，否则下次安装抢不到端口
    sb_nginx_kill_orphan

    # 清理沙箱配置/日志
    rm -f "$SB_NGINX_SUB_CONF" "$SB_NGINX_PID" 2> /dev/null

    # 清理旧版误写到系统 nginx 的遗留配置（只删本脚本文件）
    cleanup_legacy_system_nginx_conf

    if [ "$_stop_rc" -ne 0 ]; then
        red "❌ 沙箱 Nginx 停止失败（详见上方提示）"
        return 1
    fi

    if [ "$mode" = "delall" ]; then
        rm -rf "$SB_NGINX_DIR" 2> /dev/null
        green "  ✓ 沙箱 Nginx 已清理（二进制与配置均已删除）"
    else
        green "  ✓ 沙箱 Nginx 已停止（二进制保留在 ${SB_NGINX_DIR}）"
    fi
}

# Remove singbox folder
cleandel() {
    local mode="${1:-del}"  # del（保留二进制）/ delall（全部删除）
    local _fail=0
    cd /root 2> /dev/null || cd "$HOME" 2> /dev/null || exit 1

    debug_print yellow "开始卸载sing-box/cloudflared流程..."

    # 定义要清理的文件夹列表（兼容旧路径和新路径）
    local folders_to_clean=(
        "$SINGBOX_FOLDER_PATH"
        "$OLD_SINGBOX_FOLDER"
    )

    # 杀死进程（兼容两个路径）
    white "  ▸ 终止进程..."
    pkill -15 -f "$SINGBOX_FOLDER_PATH/sing-box" 2> /dev/null
    pkill -15 -f "$SINGBOX_FOLDER_PATH/cloudflared" 2> /dev/null
    pkill -15 -f "$OLD_SINGBOX_FOLDER/sing-box" 2> /dev/null
    pkill -15 -f "$OLD_SINGBOX_FOLDER/cloudflared" 2> /dev/null
    # 沙箱 nginx 也要杀：只按 pid 文件停的方式在 pid 文件丢失时会留下孤儿（占 nginx_pt/argo_pt）
    sb_nginx_kill_orphan
    green "  ✓ 进程已终止"

    # 处理 crontab，兼容 Debian 和 Alpine
    white "  ▸ 清理定时任务..."
    # 用安全的私有临时文件避免 /tmp 固定/可预测路径被本地用户 symlink 劫持
    local ct_tmp=""
    if ! ct_tmp="$(_sb_mktemp_file crontab)"; then
        ct_tmp=""
        yellow "  ⚠ 无法创建安全的临时文件，跳过定时任务清理"
        _fail=1
    fi
    if ! command -v crontab > /dev/null 2>&1; then
        yellow "  ⚠ 未找到 crontab，跳过定时任务清理"
        [ -n "$ct_tmp" ] && rm -f "$ct_tmp" 2> /dev/null
    elif [ -z "$ct_tmp" ]; then
        : # 上面已提示并记 _fail
    elif ! crontab_dump_to "$ct_tmp" 2> /dev/null; then
        yellow "  ⚠ 读取现有 crontab 失败，跳过定时任务清理（避免清空其它用户任务）"
        rm -f "$ct_tmp" 2> /dev/null
        _fail=1
    else
        # 只删本脚本自己写的任务；原来的 /.*singbox.*/d 会把用户任何含 singbox 的
        # 无关定时任务一起删掉
        if ! sed -i '/singbox-log-rotate/d' "$ct_tmp" 2> /dev/null \
            || ! sed -i '/singbox-watchdog/d' "$ct_tmp" 2> /dev/null \
            || ! sed -i "\|$OLD_SINGBOX_FOLDER/|d" "$ct_tmp" 2> /dev/null; then
            yellow "  ⚠ 清理定时任务失败，原定时任务未改动"
            _fail=1
        elif ! crontab "$ct_tmp" > /dev/null 2>&1; then
            yellow "  ⚠ 写入清理后的 crontab 失败，原定时任务未改动"
            _fail=1
        fi
    fi
    rm -f "$ct_tmp"

    # 删除本脚本创建的旧快捷入口（只在确认是自家软链接时删除，用户自己安装的同名命令不动）
    for _legacy_link in "$HOME/.local/bin/agsb" "$HOME/bin/agsb" \
        /usr/local/bin/agsb /usr/bin/agsb; do
        _sb_remove_own_link "$_legacy_link" "$HOME/bin/agsb"
    done
    unset _legacy_link

    if has_systemd; then
        white "  ▸ 停止系统服务..."
        for svc in sb argo singbox-service agsb-singbox; do
            timeout 5 systemctl stop "$svc" > /dev/null 2>&1 || true
            systemctl disable "$svc" > /dev/null 2>&1
        done
        rm -f /etc/systemd/system/{sb.service,argo.service,singbox-service.service,agsb-singbox.service}
        systemctl daemon-reload > /dev/null 2>&1
        green "  ✓ 系统服务已停止并清理"
    elif command -v rc-service > /dev/null 2>&1; then
        white "  ▸ 停止 OpenRC 服务..."
        for svc in sing-box argo singbox agsb-singbox; do
            # 只处理真实存在的服务；stop/删开机自启都套 timeout，避免疑似卡死等待
            if [ -x "/etc/init.d/$svc" ]; then
                timeout 5 rc-service "$svc" stop > /dev/null 2>&1 || true
                timeout 5 rc-update del "$svc" default > /dev/null 2>&1 || true
            fi
        done
        rm -f /etc/init.d/{sing-box,argo,singbox,agsb-singbox}
        green "  ✓ OpenRC 服务已停止并清理"
    fi

    # 清理订阅输出文件（含全部节点凭据），否则卸载后仍留在 /var/www 可被读取/复用
    rm -f /var/www/singbox/sub.txt 2> /dev/null || _fail=1
    if [ "$mode" = "delall" ]; then
        rmdir /var/www/singbox 2> /dev/null || true
    fi

    # 清理 nginx（mode 透传：del 保留沙箱二进制，delall 全删）
    white "  ▸ 清理 Nginx..."
    cleanup_nginx "$mode" || _fail=1

    # 清理本脚本添加的 iptables/ip6tables 规则
    white "  ▸ 清理防火墙规则..."
    flush_singbox_iptables_rules
    if _save_iptables_rules; then
        green "  ✓ 防火墙规则已清理"
    else
        yellow "  ⚠ 防火墙规则已从运行时清理，但持久化保存失败（重启后可能恢复旧规则）"
        _fail=1
    fi

    # 清理文件夹
    white "  ▸ 清理配置文件..."
    for folder in "${folders_to_clean[@]}"; do
        if [ -d "$folder" ]; then
            if [ "$mode" = "delall" ]; then
                debug_print yellow "正在删除（全部）：$folder"
                if rm -rf "$folder" 2> /dev/null; then
                    green "✅ 已删除：$folder"
                else
                    red "❌ 删除失败：$folder"
                    _fail=1
                fi
            else
                debug_print yellow "正在清理配置（保留 sing-box/cloudflared/沙箱 nginx 二进制）：$folder"
                # 一并清理隐藏配置文件/临时文件（如 .geo* / .sb.tmp* / .warp_*），否则卸载后仍残留凭据或脏数据
                for item in "$folder"/* "$folder"/.[!.]* "$folder"/..?*; do
                    [ -e "$item" ] || [ -L "$item" ] || continue
                    case "$(basename "$item")" in
                        sing-box|cloudflared|logs|nginx) continue ;;
                        # 上报地址/凭证/排除偏好属于长期配置（token 只能去 sub-merge
                        # 后台重新拿），重装后还要用；要彻底清干净用 delall
                        submerge.conf) continue ;;
                        *) rm -rf "$item" 2>/dev/null || _fail=1 ;;
                    esac
                done
                green "✅ 已清理配置：${folder}（二进制已保留）"
            fi
        fi
    done

    white "  ▸ 清理快捷命令..."
    cleanup_sb_shortcut
    cleanup_singbox_shortcut

    if [ "$_fail" = "0" ]; then
        green "✅ 卸载完成"
        return 0
    fi
    red "❌ 卸载过程中有清理项失败（见上方提示）"
    return 1
}

# 旧版日志迁移：doraemon 根目录下的散落日志移动到 logs/ 目录（同分区 mv，systemd 打开的句柄不受影响）
migrate_logs_dir() {
    [ -d "$SINGBOX_FOLDER_PATH" ] || return 0
    mkdir -p "$LOGS_DIR" 2> /dev/null || return 0
    local f
    # 清单要把所有落在根目录的历史日志都带上：老版本只有前四个，升级后
    # stop_reason.log / watchdog.log / supervise-*.log / argo-regen.log 会留在
    # $SINGBOX_FOLDER_PATH 下，菜单和轮转都只管 $LOGS_DIR，等于永久失联
    for f in singbox.log argo.log install.log deps_failed.log \
        stop_reason.log watchdog.log argo-regen.log \
        supervise-singbox.log supervise-argo.log \
        singbox.log.1 argo.log.1; do
        if [ -s "$SINGBOX_FOLDER_PATH/$f" ] && [ ! -s "$LOGS_DIR/$f" ]; then
            mv -f "$SINGBOX_FOLDER_PATH/$f" "$LOGS_DIR/$f" 2> /dev/null
        fi
    done
}

# Restart sing-box
sbrestart() {
    # ⚠️ 重启前先校验配置：写坏的 sb.json 会让服务起不来，而 systemd 的 Restart=always /
    #    openrc 的 respawn_max=0 会把它拉成崩溃循环（CPU 打满、节点全断，日志刷屏）。
    #    校验不过就不重启 —— 保留当前正在跑的进程，至少服务不中断。
    #    确有特殊情况可用 SB_SKIP_CHECK=1 跳过。
    local _sbj="$SINGBOX_FOLDER_PATH/sb.json" _missing=""
    if [ "${SB_SKIP_CHECK:-0}" != "1" ]; then
        # sb.json 缺失/为空时绝不能跳过校验继续重启：Restart=always 会把空配置拉成崩溃循环
        if [ ! -s "$_sbj" ]; then
            red "❌ sb.json 缺失或为空，已阻止重启（避免服务起不来 / 崩溃循环）"
            red "   确认无误后可用 SB_SKIP_CHECK=1 强制重启"
            return 1
        fi
        # 1) schema 校验
        if [ -x "$SINGBOX_FOLDER_PATH/sing-box" ] && ! "$SINGBOX_FOLDER_PATH/sing-box" check -c "$_sbj" > /dev/null 2>&1; then
            red "❌ sb.json 校验未通过，已阻止重启（避免服务起不来 / 崩溃循环）"
            red "   排查：$SINGBOX_FOLDER_PATH/sing-box check -c $_sbj"
            red "   确认无误后可用 SB_SKIP_CHECK=1 强制重启"
            return 1
        fi
        # 2) 引用完整性校验：sing-box check 只验 schema，不验引用
        #    （route.final 指向不存在的出站时 check 返回 0，运行时才 FATAL
        #      "default outbound not found" —— 然后被 supervise 拉成崩溃循环）
        if command -v jq > /dev/null 2>&1; then
            _missing="$(jq -r '
                (((.outbounds // []) + (.endpoints // [])) | map(.tag)) as $tags
                | [
                    (.route.final // empty | select(. as $f | ($tags | index($f)) == null) | "route.final=" + .),
                    ((.route.rules // [])[] | select(.outbound != null) | .outbound
                     | select(. as $o | ($tags | index($o)) == null) | "rule.outbound=" + .)
                  ] | unique | join(", ")
            ' "$_sbj" 2> /dev/null)"
            if [ -n "$_missing" ]; then
                red "❌ sb.json 存在悬空出站引用：${_missing}"
                red "   已阻止重启（sing-box check 发现不了这类问题，运行时会直接 FATAL）"
                red "   确认无误后可用 SB_SKIP_CHECK=1 强制重启"
                return 1
            fi
        fi
    fi

    if has_systemd; then
        # systemd 管理：直接 restart，不要手动 pkill
        # 手动 pkill 会导致进程脱离 cgroup 管理，systemd stop 时找不到进程 → 状态标记 failed → start 被拒绝
        systemctl restart sb || { red "❌ sing-box 重启失败（systemd），请查看：journalctl -u sb -n 50 --no-pager"; return 1; }
        # Type=simple 的 restart 在进程刚拉起时就返回 0，必须确认进程没有立刻退出（如端口被占）
        local _w=0
        while [ "$_w" -lt 5 ]; do
            [ -n "$(_sb_bin_pids sing-box "$SINGBOX_FOLDER_PATH/sing-box")" ] && return 0
            sleep 1
            _w=$((_w + 1))
        done
        red "❌ sing-box 服务已执行重启但未检测到进程（可能启动后立即退出），请查看：journalctl -u sb -n 50 --no-pager"
        return 1
    elif command -v rc-service > /dev/null 2>&1; then
        rc-service sing-box restart || { red "❌ sing-box 重启失败（openrc），请查看：$LOGS_DIR/singbox.log"; return 1; }
        local _w=0
        while [ "$_w" -lt 5 ]; do
            [ -n "$(_sb_bin_pids sing-box "$SINGBOX_FOLDER_PATH/sing-box")" ] && return 0
            sleep 1
            _w=$((_w + 1))
        done
        red "❌ sing-box 服务已执行重启但未检测到进程（可能启动后立即退出），请查看：$LOGS_DIR/singbox.log"
        return 1
    else
        _sb_kill_bin sing-box "$SINGBOX_FOLDER_PATH/sing-box"
        log_keep_prev "$LOGS_DIR/singbox.log"
        nohup "$SINGBOX_FOLDER_PATH/sing-box" run -c "$_sbj" >> "$LOGS_DIR/singbox.log" 2>&1 &
        local _w=0
        while [ "$_w" -lt 3 ]; do
            sleep 1
            [ -n "$(_sb_bin_pids sing-box "$SINGBOX_FOLDER_PATH/sing-box")" ] && return 0
            _w=$((_w + 1))
        done
        red "❌ sing-box 重启失败（nohup），请查看：$LOGS_DIR/singbox.log"
        return 1
    fi
    return 0
}

# Restart argo
# 重建 argo 服务单元。
# token 模式下 token 是写死在 unit / init.d 的 ExecStart 里的，改完凭据只 argorestart
# 等于没改（重启还是拿旧 token）；token→JSON 时 unit 还指向已删除的 tunnel.yml。
rebuild_argo_service() {
    local _auth="${1:-${ARGO_AUTH:-}}"
    local _mode="${ARGO_MODE:-none}"
    [ "$_mode" = "none" ] && return 0
    if has_systemd; then
        install_argo_service_systemd "$_mode" "$_auth"
    elif command -v rc-service > /dev/null 2>&1; then
        install_argo_service_openrc "$_mode" "$_auth"
    else
        return 0
    fi
}

# 停掉正在运行的 Argo 隧道进程/服务（保留凭据文件，便于之后重新启用）
_sb_stop_argo_runtime() {
    if [ -f /etc/systemd/system/argo.service ] && command -v systemctl > /dev/null 2>&1; then
        systemctl stop argo > /dev/null 2>&1 || true
    fi
    if [ -f /etc/init.d/argo ] && command -v rc-service > /dev/null 2>&1; then
        rc-service argo stop > /dev/null 2>&1 || true
    fi
    _sb_kill_bin cloudflared "$SINGBOX_FOLDER_PATH/cloudflared"
    rm -f "$LOGS_DIR/argo.pid" 2> /dev/null || true
}

argorestart() {
    # 未启用任何 Argo 协议时不能重启 cloudflared：否则关闭 Argo 协议后，
    # `sb res` / 菜单“重启服务”仍会把残留的 argo.service 重新拉起来。
    # 顺手把仍在跑的旧隧道停掉，避免后台遗留无用的 cloudflared。
    if ! need_argo; then
        _sb_stop_argo_runtime
        return 0
    fi
    # ===============================
    # systemd 管理：直接 restart，不要手动 pkill（同 sbrestart 原理）
    # ⚠️ 只有 argo.service 存在时才走 systemctl；临时隧道 / 未启用 Argo 时没有该 unit，
    #    否则 restart 直接报 Unit not found，临时隧道根本不会被重启。
    # ===============================
    local _i=0
    if has_systemd && [ -f /etc/systemd/system/argo.service ]; then
        if ! systemctl restart argo; then
            red "❌ Argo 服务重启失败（systemd），请查看：journalctl -u argo -n 50 --no-pager"
            return 1
        fi
        while [ "$_i" -lt 5 ]; do
            _fixed_argo_running && return 0
            sleep 1
            _i=$((_i + 1))
        done
        red "❌ Argo 服务已执行重启但未检测到对应模式的 cloudflared 进程，请查看：journalctl -u argo -n 50 --no-pager"
        return 1
    fi

    # ===============================
    # openrc 管理（同上：没有 /etc/init.d/argo 时不能 rc-service restart）
    # ===============================
    if command -v rc-service > /dev/null 2>&1 && [ -f /etc/init.d/argo ]; then
        if ! rc-service argo restart; then
            red "❌ Argo 服务重启失败（openrc），请查看：$LOGS_DIR/argo.log"
            return 1
        fi
        _i=0
        while [ "$_i" -lt 5 ]; do
            _fixed_argo_running && return 0
            sleep 1
            _i=$((_i + 1))
        done
        red "❌ Argo 服务已执行重启但未检测到对应模式的 cloudflared 进程，请查看：$LOGS_DIR/argo.log"
        return 1
    fi

    # ===============================
    # 无服务托管（临时隧道 / nohup 启动）
    # 判断顺序非常重要！
    # ===============================
    # 先确认还有可用的 Argo 配置再杀进程：否则配置缺失时会把正在跑的隧道停掉、
    # 却什么也拉不起来，还返回成功。
    if [ ! -s "$SINGBOX_FOLDER_PATH/tunnel.yml" ] \
        && [ ! -s "$SINGBOX_FOLDER_PATH/sbargotoken" ] \
        && [ ! -s "$SINGBOX_FOLDER_PATH/argoport" ]; then
        if need_argo; then
            red "❌ 已启用 Argo 但缺少配置文件（tunnel.yml / sbargotoken / argoport），无法重启"
            return 1
        fi
        return 0
    fi
    if [ ! -x "$SINGBOX_FOLDER_PATH/cloudflared" ]; then
        red "❌ 未找到可执行的 cloudflared 二进制：$SINGBOX_FOLDER_PATH/cloudflared"
        return 1
    fi
    # 临时隧道的 argoport 必须在杀旧进程前校验：端口文件损坏时不能先把还能用的隧道停掉
    local _aport=""
    if [ ! -s "$SINGBOX_FOLDER_PATH/tunnel.yml" ] && [ ! -s "$SINGBOX_FOLDER_PATH/sbargotoken" ]; then
        _aport="$(tr -d '\r\n' < "$SINGBOX_FOLDER_PATH/argoport" 2> /dev/null)"
        case "$_aport" in
            '' | *[!0-9]*) red "❌ Argo 本地端口文件内容非法：${_aport:-空}"; return 1 ;;
        esac
        if [ "$_aport" -lt 1 ] || [ "$_aport" -gt 65535 ]; then
            red "❌ Argo 本地端口非法：${_aport}（需 1-65535）"
            return 1
        fi
    fi
    _sb_kill_bin cloudflared "$SINGBOX_FOLDER_PATH/cloudflared"
    mkdir -p "$LOGS_DIR" 2> /dev/null
    log_keep_prev "$LOGS_DIR/argo.log"
    touch "$LOGS_DIR/argo.log" 2> /dev/null

    # 边缘连接数与其他安装路径同源，统一由顶部常量 ARGO_HA_CONNECTIONS 控制
    local _argo_ha=""
    _argo_ha="$(argo_ha_flag)"
    local _apid="" _argo_temp=0

    # 1️⃣ JSON 固定隧道（最高优先级）
    if [ -s "$SINGBOX_FOLDER_PATH/tunnel.yml" ]; then
        nohup "$SINGBOX_FOLDER_PATH/cloudflared" tunnel \
            --no-autoupdate \
            --edge-ip-version auto${_argo_ha} \
            --config "$SINGBOX_FOLDER_PATH/tunnel.yml" run \
            >> "$LOGS_DIR/argo.log" 2>&1 &
        _apid=$!
        printf '%s\n' "$_apid" > "$LOGS_DIR/argo.pid" 2> /dev/null
    # 2️⃣ token 固定隧道
    elif [ -s "$SINGBOX_FOLDER_PATH/sbargotoken" ]; then
        nohup "$SINGBOX_FOLDER_PATH/cloudflared" tunnel \
            --no-autoupdate \
            --edge-ip-version auto${_argo_ha} run \
            --token "$(cat "$SINGBOX_FOLDER_PATH/sbargotoken")" \
            >> "$LOGS_DIR/argo.log" 2>&1 &
        _apid=$!
        printf '%s\n' "$_apid" > "$LOGS_DIR/argo.pid" 2> /dev/null
    # 3️⃣ 临时 Argo（trycloudflare，_aport 已在杀进程前校验）
    else
        _argo_temp=1
        ARGO_LOG_OFF="$(wc -c < "$LOGS_DIR/argo.log" 2> /dev/null || echo 0)"
        nohup "$SINGBOX_FOLDER_PATH/cloudflared" tunnel \
            --url "http://localhost:${_aport}" \
            --edge-ip-version auto${_argo_ha} \
            --no-autoupdate \
            >> "$LOGS_DIR/argo.log" 2>&1 &
        _apid=$!
        printf '%s\n' "$_apid" > "$LOGS_DIR/argo.pid" 2> /dev/null
    fi
    sleep 1
    if [ -z "$_apid" ] || ! kill -0 "$_apid" 2> /dev/null; then
        rm -f "$LOGS_DIR/argo.pid" 2> /dev/null
        red "❌ cloudflared 启动后立即退出，请查看：$LOGS_DIR/argo.log"
        return 1
    fi
    # 临时隧道每次启动都会换 trycloudflare 域名：必须等新域名并重建节点/订阅，
    # 否则调用方（sb res / 服务菜单重启）会报成功，但节点仍指向已经失效的旧域名
    if [ "$_argo_temp" = "1" ]; then
        if ! wait_and_check_argo "临时"; then
            red "❌ 临时 Argo 隧道未能获取新域名，节点/订阅仍为旧域名，请查看：$LOGS_DIR/argo.log"
            return 1
        fi
        if ! regenerate_links_and_sub > /dev/null 2>&1; then
            red "❌ 临时 Argo 域名已更新（${ARGO_DOMAIN:-未知}），但节点/订阅重新生成失败，请稍后执行 sb sub"
            return 1
        fi
    fi
    return 0
}

# ================== 脚本安装日志（仅保留最近一次安装） ==================
# 原理：终端输出完全不经过管道/重定向（apt/wget 等子进程照常识别终端，保持原生实时刷新），
# 由颜色打印函数和 echo 在输出时把纯文本同步追加写入安装日志。

INSTALL_LOGGING=0 # 安装日志记录开关（run_install_logged 安装期间置 1）

# 追加一行纯文本到安装日志（未开启时静默跳过）
# （_log_write 已在顶部颜色函数之前定义）
_SUPPRESS_LOG=0 # 临时抑制日志写入（menu_status_block 等场景）

# 接管内建 echo：终端照常显示，安装期间同时写入日志
# 只在 stdout 为终端时写入日志，避免 echo "$var" > file 产生脏记录
echo() {
    case "$1" in
        -n | -e | -E | -ne | -en)
            command echo "$@"
            ;;
        *)
            command echo "$@"
            [ -t 1 ] && _log_write "$*"
            ;;
    esac
    return 0 # __sbEcho__: 非 TTY（后台/nohup）时上面 `[ -t 1 ] && ...` 会整体返回 1，
    # __sbEcho__: 导致整个安装流程以退出码 1 收尾。这里强制归 0，保证退出码语义正确。
}

# 清空旧日志并写入头部
# ================== 安装命令记录 / 查看（「安装命令路径」/ sb cmd） ==================
# 单引号安全包裹：值里出现 ' 时拆成 '\'' ，保证记录下来的命令可以直接复制执行
_shq() {
    printf "'%s'" "$(printf '%s' "${1:-}" | sed "s/'/'\\\\''/g")"
}

# 向「生效值」区追加一行（去重：环境变量区已出现过的名字跳过）
_SB_EFF_SEEN=" "
_SB_EFF_BODY=""
_sb_eff_add() {
    local _kn="$1" _vv="${2:-}" _ln=""
    [ -n "$_vv" ] || return 0
    case "$_SB_EFF_SEEN" in *" $_kn "*) return 0 ;; esac
    _SB_EFF_SEEN="$_SB_EFF_SEEN$_kn "
    printf -v _ln '%s=%s \\\n' "$_kn" "$(_shq "$_vv")"
    _SB_EFF_BODY="${_SB_EFF_BODY}${_ln}"
    _SB_EFF_N=$(( ${_SB_EFF_N:-0} + 1 ))
}

# 状态文件：记住「原始环境变量参数 + 执行方式」，菜单改参后刷新记录时沿用（否则环境变量区会丢）
_SB_ST_MODE=""
_SB_ST_RAWARGS=""
_SB_ST_PAIRS=()
_SB_CMD_OUT=""

# 读取状态文件 → _SB_ST_MODE / _SB_ST_RAWARGS / _SB_ST_PAIRS
_sb_cmd_state_load() {
    local _f="$SINGBOX_FOLDER_PATH/install_cmd.state" _line=""
    _SB_ST_MODE=""
    _SB_ST_RAWARGS=""
    _SB_ST_PAIRS=()
    [ -s "$_f" ] || return 0
    while IFS= read -r _line || [ -n "$_line" ]; do
        case "$_line" in
            '__MODE__ '*) _SB_ST_MODE="${_line#__MODE__ }" ;;
            '__RAWARGS__ '*) _SB_ST_RAWARGS="${_line#__RAWARGS__ }" ;;
            '' | '#'*) : ;;
            *=*) _SB_ST_PAIRS[${#_SB_ST_PAIRS[@]}]="$_line" ;;
        esac
    done < "$_f"
    return 0
}

# 写状态文件：第 1 行执行方式、第 2 行原始参数、其后为「k=v」原始值
_sb_cmd_state_save() {
    local _f="$SINGBOX_FOLDER_PATH/install_cmd.state" _tmp="$SINGBOX_FOLDER_PATH/install_cmd.state.tmp.$$" _p=""
    [ -n "${SINGBOX_FOLDER_PATH:-}" ] || return 0
    mkdir -p "$SINGBOX_FOLDER_PATH" 2> /dev/null || return 0
    if ! ( umask 077; {
        printf '__MODE__ %s\n' "${1:-ins}"
        printf '__RAWARGS__ %s\n' "${2:-}"
        shift 2
        for _p in "$@"; do printf '%s\n' "$_p"; done
    } > "$_tmp" 2> /dev/null ); then
        rm -f "$_tmp" 2> /dev/null
        return 0
    fi
    chmod 600 "$_tmp" 2> /dev/null || true
    if ! mv -f "$_tmp" "$_f" 2> /dev/null; then
        rm -f "$_tmp" 2> /dev/null
        return 0
    fi
    chmod 600 "$_f" 2> /dev/null || true
    return 0
}

# SNI / VLESS 伪装端口的生效值：本次显式传入（环境变量或菜单选择）> 已落盘文件 > 当前值
_sb_sni_eff() {
    local _k="$1" _ev="${2:-}" _flag=""
    case "$_k" in
        hy_sni) _flag="${_SB_ENV_HY_SNI:-}" ;;
        vl_sni) _flag="${_SB_ENV_VL_SNI:-}" ;;
        vl_sni_pt) _flag="${_SB_ENV_VL_SNI_PT:-}" ;;
        tu_sni) _flag="${_SB_ENV_TU_SNI:-}" ;;
        any_sni) _flag="${_SB_ENV_ANY_SNI:-}" ;;
    esac
    if [ -n "$_flag" ]; then
        printf '%s' "$_ev"
        return 0
    fi
    if [ -s "$SINGBOX_FOLDER_PATH/$_k" ]; then
        tr -d '\r\n' < "$SINGBOX_FOLDER_PATH/$_k" 2> /dev/null
        return 0
    fi
    printf '%s' "$_ev"
    return 0
}

# 环境变量（本次显式传入）优先，否则读落盘文件；都没有返回空
_sb_env_or_file() {
    local _v="${1:-}" _f="${2:-}"
    if [ -n "$_v" ]; then
        printf '%s' "$_v"
        return 0
    fi
    if [ -n "$_f" ] && [ -s "$_f" ]; then
        tr -d '\r\n' < "$_f" 2> /dev/null
    fi
    return 0
}

# 读 submerge.conf 里的一个键（不 source，兼容带引号/空格的旧值）
_sb_submerge_conf_get() {
    local _k="$1" _line _key _val="" _found=0
    [ -s "${SUBMERGE_CONF:-}" ] || return 0
    while IFS= read -r _line || [ -n "$_line" ]; do
        _line="${_line%$'\r'}"
        case "$_line" in '' | '#'*) continue ;; esac
        case "$_line" in *=*) ;; *) continue ;; esac
        _key="${_line%%=*}"
        [ "$_key" = "$_k" ] || continue
        _val="$(_submerge_clean_val "${_line#*=}")"
        _found=1
    done < "$SUBMERGE_CONF"
    [ "$_found" = "1" ] && printf '%s' "$_val"
    return 0
}

# 取某个参数「当前生效值」（用于判断菜单改参后旧的环境变量值是否已过期）
# 覆盖 record_install_cmd 里生效值区跟踪的全部名字；认不出的名字返回 1 → 保持原样
# 环境变量为空时必须回落到已装配置（否则新进程里跑一次菜单就会把安装命令记录里的值清掉）
_sb_eff_val_for() {
    case "$1" in
        uuid) _sb_env_or_file "${uuid:-}" "$SINGBOX_FOLDER_PATH/uuid" ;;
        argo) argo_proto_list 2> /dev/null ;;
        ws_cdn) ws_cdn_val ws_cdn 2> /dev/null ;;
        nginx_pt) _eff_nginx_pt 2> /dev/null || printf '%s' "${nginx_pt:-}" ;;
        argo_pt) _eff_argo_pt 2> /dev/null || printf '%s' "${argo_pt:-}" ;;
        vlrt) _sb_env_or_file "${vlrt:-}" "$SINGBOX_FOLDER_PATH/port_vlr" ;;
        hypt) _sb_env_or_file "${hypt:-}" "$SINGBOX_FOLDER_PATH/port_hy2" ;;
        tupt) _sb_env_or_file "${tupt:-}" "$SINGBOX_FOLDER_PATH/port_tu" ;;
        anypt) _sb_env_or_file "${anypt:-}" "$SINGBOX_FOLDER_PATH/port_any" ;;
        socks5pt) _sb_env_or_file "${socks5pt:-}" "$SINGBOX_FOLDER_PATH/port_socks5" ;;
        socks5_username) _sb_env_or_file "${socks5_username:-}" "$SINGBOX_FOLDER_PATH/socks5_user" ;;
        socks5_password) _sb_env_or_file "${socks5_password:-}" "$SINGBOX_FOLDER_PATH/socks5_pass" ;;
        socks5_wl_flag) _sb_env_or_file "${socks5_wl_flag:-}" "$SINGBOX_FOLDER_PATH/socks5_wl_flag" ;;
        socks5_ips) _sb_env_or_file "${socks5_ips:-}" "$SINGBOX_FOLDER_PATH/socks5_ips" ;;
        ippz)
            if [ -n "${ippz:-}" ]; then
                printf '%s' "$ippz"
            elif [ "${_SB_MENU_COLLECTED:-0}" != "1" ]; then
                return 1 # 非菜单场景且无环境变量：保留已记录值，不当作被清空
            fi
            ;;
        out_ip)
            if [ -n "${out_ip:-}" ]; then
                printf '%s' "$out_ip"
            elif [ "${_SB_MENU_COLLECTED:-0}" != "1" ]; then
                return 1 # 同上：out_ip 没有落盘文件，菜单没参与时保留旧记录
            fi
            ;;
        DEBUG_FLAG)
            if [ -n "${_SB_HAS_DEBUG_FLAG:-}" ] || [ "${_SB_MENU_COLLECTED:-0}" = "1" ]; then
                printf '%s' "${DEBUG_FLAG:-0}"
            else
                return 1 # 非菜单场景且启动时未显式传入：保留已记录值
            fi
            ;;
        direct_host) _sb_env_or_file "${direct_host:-}" "$SINGBOX_FOLDER_PATH/direct_host" ;;
        hy_sni | vl_sni | vl_sni_pt | tu_sni | any_sni) _sb_sni_eff "$1" "${!1:-}" ;;
        argo_cf_host | argo_cf_pt) ws_cdn_val "$1" 2> /dev/null ;;
        cdn_host) ws_cdn_val argo_cf_host 2> /dev/null ;;
        cdn_pt) ws_cdn_val argo_cf_pt 2> /dev/null ;;
        argo_vmess_cf_host | argo_vmess_cf_pt | argo_vless_cf_host | argo_vless_cf_pt | argo_trojan_cf_host | argo_trojan_cf_pt)
            ws_cdn_val "$1" 2> /dev/null ;;
        agn)
            local _ag_dom=""
            if [ -n "${ARGO_DOMAIN:-}" ]; then
                _ag_dom="$ARGO_DOMAIN"
            elif [ -n "${agn:-}" ]; then
                _ag_dom="$agn"
            elif [ -s "$SINGBOX_FOLDER_PATH/argo_domain" ]; then
                _ag_dom="$(tr -d '\r\n' < "$SINGBOX_FOLDER_PATH/argo_domain" 2> /dev/null)"
            fi
            # 临时隧道的 trycloudflare 域名每次启动都会变，不能当成固定隧道参数记进安装命令
            case "$_ag_dom" in
                *.trycloudflare.com | api.trycloudflare.com | "") : ;;
                *) printf '%s' "$_ag_dom" ;;
            esac
            ;;
        agk)
            if [ -n "${ARGO_AUTH:-}" ]; then
                printf '%s' "$ARGO_AUTH"
            elif [ -n "${agk:-}" ]; then
                printf '%s' "$agk"
            elif [ -s "$SINGBOX_FOLDER_PATH/sbargotoken" ]; then
                tr -d '\r\n' < "$SINGBOX_FOLDER_PATH/sbargotoken" 2> /dev/null
            elif [ -s "$SINGBOX_FOLDER_PATH/tunnel.json" ]; then
                tr -d '\r\n' < "$SINGBOX_FOLDER_PATH/tunnel.json" 2> /dev/null
            fi
            ;;
        reality_private) _sb_reality_priv 2> /dev/null ;;
        name)
            if [ -n "${name:-}" ]; then
                printf '%s' "$name"
            elif [ -s "$SINGBOX_FOLDER_PATH/name" ]; then
                tr -d '\r\n' < "$SINGBOX_FOLDER_PATH/name" 2> /dev/null | sed 's/-$//'
            fi
            ;;
        subscribe) get_subscribe_flag 2> /dev/null ;;
        REPORT_FLAG) submerge_auto_flag 2> /dev/null ;;
        REPORT_BASE)
            if [ -n "${REPORT_BASE:-}" ]; then printf '%s' "$REPORT_BASE"; else _sb_submerge_conf_get SUBMERGE_BASE; fi
            ;;
        REPORT_MACHINE)
            if [ -n "${REPORT_MACHINE:-}" ]; then printf '%s' "$REPORT_MACHINE"; else _sb_submerge_conf_get SUBMERGE_MACHINE; fi
            ;;
        REPORT_TOKEN)
            if [ -n "${REPORT_TOKEN:-}" ]; then printf '%s' "$REPORT_TOKEN"; else _sb_submerge_conf_get SUBMERGE_TOKEN; fi
            ;;
        REPORT_EXCLUDE)
            if [ -n "${REPORT_EXCLUDE:-}" ]; then printf '%s' "$REPORT_EXCLUDE"; else _sb_submerge_conf_get SUBMERGE_EXCLUDE; fi
            ;;
        ws_cdn_cf_host | ws_cdn_cf_pt | ws_cdn_sni | ws_cdn_vmess_* | ws_cdn_vless_* | ws_cdn_trojan_*)
            ws_cdn_val "$1" 2> /dev/null ;;
        *) return 1 ;;
    esac
}

# reality_private 的真实生效值（重装必须带上，否则会重新生成 keypair → 节点全变）
# 取值顺序：环境变量 → reality.key → sb.json 里 vless-reality-vision-sb 的 tls.reality.private_key
_sb_reality_priv() {
    local _v="${reality_private:-}" _kf="$SINGBOX_FOLDER_PATH/reality.key" _sj="$SINGBOX_FOLDER_PATH/sb.json"
    if [ -n "$_v" ]; then
        printf '%s' "$_v"
        return 0
    fi
    if [ -s "$_kf" ]; then
        _v="$(awk -F': ' '/PrivateKey/{print $2; exit}' "$_kf" 2> /dev/null | tr -d '\r\n')"
    fi
    if [ -z "$_v" ] && [ -s "$_sj" ] && command -v jq > /dev/null 2>&1; then
        _v="$(jq -r '[.inbounds[]? | select(.tag=="vless-reality-vision-sb") | .tls.reality.private_key // empty] | first // empty' "$_sj" 2> /dev/null | tr -d '\r\n')"
    fi
    [ -n "$_v" ] || return 0
    # 与 init_reality_keypair 一致：标准 base64 → URL-safe
    if command -v _to_urlsafe_base64 > /dev/null 2>&1; then
        _to_urlsafe_base64 "$_v" 2> /dev/null
    else
        printf '%s' "$_v"
    fi
    return 0
}

# 把本次安装用的「命令 + 参数」原样落盘（重装时覆盖）
# 用法：record_install_cmd <ins|rep|空>；空 = 沿用上次的执行方式（菜单改参刷新时用）
record_install_cmd() {
    local _mode="${1:-}" _out="${_SB_CMD_OUT:-}" _f=""
    local _pair _k _v _now _rp _ln _body="" _cnt=0 _n=0 _rawargs="" _wp=""
    local -a _pairs=()

    [ -n "${SINGBOX_FOLDER_PATH:-}" ] || return 0
    mkdir -p "$SINGBOX_FOLDER_PATH" 2> /dev/null || return 0
    [ -n "$_out" ] || _out="$SINGBOX_FOLDER_PATH/install_cmd.txt"

    _sb_cmd_state_load
    local _is_refresh=0
    [ -n "$_mode" ] || { _is_refresh=1; _mode="${_SB_ST_MODE:-ins}"; }
    _rawargs="${_SB_RAW_ARGS:-}"
    if [ -z "$_rawargs" ] && [ "$_is_refresh" = "1" ]; then _rawargs="${_SB_ST_RAWARGS:-}"; fi

    # 环境变量参数：本次真的传了就用本次的；只有「菜单改参刷新」才沿用上次记录
    # （显式 sb ins/rep 未带环境变量时，本次实际用的是默认值，不能把旧记录里的值当成本次参数）
    if [ "${#_SB_RAW_PAIRS[@]}" -gt 0 ]; then
        _pairs=( ${_SB_RAW_PAIRS[@]+"${_SB_RAW_PAIRS[@]}"} )
    elif [ "$_is_refresh" = "1" ] && [ "${#_SB_ST_PAIRS[@]}" -gt 0 ]; then
        _pairs=( ${_SB_ST_PAIRS[@]+"${_SB_ST_PAIRS[@]}"} )
    fi

    # 菜单里改过的参数：旧的环境变量值已过期，丢掉这条（含被清空的值），让生效值区输出新值
    local -a _kept=()
    for _pair in ${_pairs[@]+"${_pairs[@]}"}; do
        _k="${_pair%%=*}"
        _v="${_pair#*=}"
        if _now="$(_sb_eff_val_for "$_k" 2> /dev/null)"; then
            [ "$_now" = "$_v" ] || continue
        fi
        _kept[${#_kept[@]}]="$_pair"
    done
    _pairs=( ${_kept[@]+"${_kept[@]}"} )

    _SB_EFF_SEEN=" "
    _SB_EFF_BODY=""
    _SB_EFF_N=0

    # 1) 环境变量区：用户显式传了什么就记什么（值原样 quote 后落盘）
    for _pair in ${_pairs[@]+"${_pairs[@]}"}; do
        _k="${_pair%%=*}"
        _v="${_pair#*=}"
        printf -v _ln '%s=%s \\\n' "$_k" "$(_shq "$_v")"
        _body="${_body}${_ln}"
        _SB_EFF_SEEN="$_SB_EFF_SEEN$_k "
        _cnt=$((_cnt + 1))
    done

    # 2) 生效值区：菜单安装没有环境变量，用当前实际生效的配置补齐
    _sb_eff_add uuid "$(_sb_eff_val_for uuid)"
    _sb_eff_add argo "$(_sb_eff_val_for argo)"
    _sb_eff_add ws_cdn "$(_sb_eff_val_for ws_cdn)"
    _sb_eff_add nginx_pt "$(_sb_eff_val_for nginx_pt)"
    _sb_eff_add argo_pt "$(_sb_eff_val_for argo_pt)"
    local _eff_ippz="" _eff_out_ip="" _eff_debug=""
    _eff_ippz="$(_sb_eff_val_for ippz 2> /dev/null)"
    _eff_out_ip="$(_sb_eff_val_for out_ip 2> /dev/null)"
    _eff_debug="$(_sb_eff_val_for DEBUG_FLAG 2> /dev/null)"
    _sb_eff_add ippz "$_eff_ippz"
    _sb_eff_add out_ip "$_eff_out_ip"
    _sb_eff_add DEBUG_FLAG "$_eff_debug"
    _sb_eff_add direct_host "$(_sb_eff_val_for direct_host)"
    _sb_eff_add vlrt "$(_sb_eff_val_for vlrt)"
    _sb_eff_add hypt "$(_sb_eff_val_for hypt)"
    _sb_eff_add tupt "$(_sb_eff_val_for tupt)"
    _sb_eff_add anypt "$(_sb_eff_val_for anypt)"
    _sb_eff_add socks5pt "$(_sb_eff_val_for socks5pt)"
    _sb_eff_add socks5_username "$(_sb_eff_val_for socks5_username)"
    _sb_eff_add socks5_password "$(_sb_eff_val_for socks5_password)"
    _sb_eff_add socks5_wl_flag "$(_sb_eff_val_for socks5_wl_flag)"
    _sb_eff_add socks5_ips "$(_sb_eff_val_for socks5_ips)"
    _sb_eff_add hy_sni "$(_sb_eff_val_for hy_sni)"
    _sb_eff_add vl_sni "$(_sb_eff_val_for vl_sni)"
    _sb_eff_add vl_sni_pt "$(_sb_eff_val_for vl_sni_pt)"
    _sb_eff_add tu_sni "$(_sb_eff_val_for tu_sni)"
    _sb_eff_add any_sni "$(_sb_eff_val_for any_sni)"
    _sb_eff_add argo_cf_host "$(_sb_eff_val_for argo_cf_host)"
    _sb_eff_add argo_cf_pt "$(_sb_eff_val_for argo_cf_pt)"
    for _wp in vmess vless trojan; do
        _sb_eff_add "argo_${_wp}_cf_host" "$(_sb_eff_val_for "argo_${_wp}_cf_host")"
        _sb_eff_add "argo_${_wp}_cf_pt" "$(_sb_eff_val_for "argo_${_wp}_cf_pt")"
    done
    _sb_eff_add agn "$(_sb_eff_val_for agn)"
    _sb_eff_add agk "$(_sb_eff_val_for agk)"
    _SB_WARN_REALITY=0
    _rp="$(_sb_reality_priv 2> /dev/null)"
    if [ -n "$_rp" ]; then
        _sb_eff_add reality_private "$_rp"
    elif _reality_installed 2> /dev/null; then
        # reality 开着却取不到私钥：不能静默漏记，重装会换 keypair 导致节点全变
        _SB_WARN_REALITY=1
    fi
    _sb_eff_add name "$(_sb_eff_val_for name)"
    _sb_eff_add subscribe "$(_sb_eff_val_for subscribe)"
    _sb_eff_add REPORT_FLAG "$(_sb_eff_val_for REPORT_FLAG)"
    _sb_eff_add REPORT_BASE "$(_sb_eff_val_for REPORT_BASE)"
    _sb_eff_add REPORT_MACHINE "$(_sb_eff_val_for REPORT_MACHINE)"
    _sb_eff_add REPORT_TOKEN "$(_sb_eff_val_for REPORT_TOKEN)"
    _sb_eff_add REPORT_EXCLUDE "$(_sb_eff_val_for REPORT_EXCLUDE)"
    # ws+ws+tls+cdn 专属参数（菜单里单独改的，也必须跟着记录）
    _sb_eff_add ws_cdn_cf_host "$(_sb_eff_val_for ws_cdn_cf_host)"
    _sb_eff_add ws_cdn_cf_pt "$(_sb_eff_val_for ws_cdn_cf_pt)"
    _sb_eff_add ws_cdn_sni "$(_sb_eff_val_for ws_cdn_sni)"
    for _wp in vmess vless trojan; do
        _sb_eff_add "ws_cdn_${_wp}_cf_host" "$(_sb_eff_val_for "ws_cdn_${_wp}_cf_host")"
        _sb_eff_add "ws_cdn_${_wp}_cf_pt" "$(_sb_eff_val_for "ws_cdn_${_wp}_cf_pt")"
        _sb_eff_add "ws_cdn_${_wp}_sni" "$(_sb_eff_val_for "ws_cdn_${_wp}_sni")"
    done
    _n="${_SB_EFF_N:-0}"

    local _otmp="${_out}.tmp.$$"
    if ! ( umask 077; {
        printf '%s\n' "# ============================================================"
        printf '%s\n' "# Sing-box 安装命令记录（脚本自动生成；安装时写入，菜单改参后自动刷新）"
        printf '%s\n' "# 记录时间 : $(date '+%Y-%m-%d %H:%M:%S')"
        printf '%s\n' "# 脚本版本 : ${VERSION:-未知}"
        printf '%s\n' "# 执行方式 : ${_mode}"
        printf '%s\n' "# 工作脚本 : ${SB_SCRIPT_NAME:-sb.sh}（\$0=${0}）"
        printf '%s\n' "# 首次参数 : ${_rawargs:-（无，菜单安装）}（仅作历史；当前值见下方参数行）"
        printf '%s\n' "# 参数统计 : 环境变量 ${_cnt} 个，生效值补充 ${_n} 个"
        [ "${_SB_WARN_REALITY:-0}" = "1" ] && printf '%s\n' "# ⚠️ reality_private 未取到（reality 已启用）：重装会重新生成 keypair，节点会变；请先备份 ${SINGBOX_FOLDER_PATH}/reality.key"
        printf '%s\n' "# ============================================================"
        printf '%s\n' "# 参数 = 安装时显式传入的环境变量 + 当前实际生效的配置（菜单选择/落盘值）"
        printf '%s\n' "# 复制下面整段（含末尾 bash 行）即可按同样参数重装（含口令/私钥，注意保密）："
        [ -n "$_body" ] && printf '%s' "$_body"
        [ -n "$_SB_EFF_BODY" ] && printf '%s' "$_SB_EFF_BODY"
        printf 'bash <(curl -Ls %s) %s\n' "${SCRIPT_URL:-}" "$_mode"
    } > "$_otmp" 2> /dev/null ); then
        rm -f "$_otmp" 2> /dev/null
        return 1
    fi
    chmod 600 "$_otmp" 2> /dev/null || true
    if ! mv -f "$_otmp" "$_out" 2> /dev/null; then
        rm -f "$_otmp" 2> /dev/null
        return 1
    fi

    # ippz / out_ip / DEBUG_FLAG 没有落盘文件：把本次生效值写进状态文件的参数行，
    # 否则新进程菜单刷新时 _sb_eff_val_for 取不到值，会把它们从安装命令记录里丢掉
    _sb_state_add_pair() {
        local _ak="$1" _av="$2" _ap
        [ -n "$_av" ] || return 0
        for _ap in ${_pairs[@]+"${_pairs[@]}"}; do
            [ "${_ap%%=*}" = "$_ak" ] && return 0
        done
        _pairs+=("$_ak=$_av")
    }
    _sb_state_add_pair ippz "$_eff_ippz"
    _sb_state_add_pair out_ip "$_eff_out_ip"
    _sb_state_add_pair DEBUG_FLAG "$_eff_debug"

    # 3) 记状态，供后续「菜单改参 → 刷新记录」时复用环境变量区与执行方式
    _sb_cmd_state_save "$_mode" "$_rawargs" ${_pairs[@]+"${_pairs[@]}"}
    return 0
}

# 刷新记录：只在「已装过」时动作；值没变就不动文件（避免时间戳/菜单空转抖动）
refresh_install_cmd() {
    local _f="$SINGBOX_FOLDER_PATH/install_cmd.txt" _t=""
    [ -n "${SINGBOX_FOLDER_PATH:-}" ] || return 0
    { [ -s "$_f" ] || [ -s "$SINGBOX_FOLDER_PATH/sb.json" ]; } || return 0
    _t="$SINGBOX_FOLDER_PATH/.install_cmd.new.$$"
    _SB_CMD_OUT="$_t" record_install_cmd "" 2> /dev/null || { _SB_CMD_OUT=""; rm -f "$_t"; return 0; }
    _SB_CMD_OUT=""
    [ -s "$_t" ] || { rm -f "$_t"; return 0; }
    # 记录时间行不参与比较
    if ( umask 077; sed '/^# 记录时间/d' "$_t" > "$_t.a" 2> /dev/null ) \
       && ( umask 077; sed '/^# 记录时间/d' "$_f" > "$_t.b" 2> /dev/null ) \
       && cmp -s "$_t.a" "$_t.b" 2> /dev/null; then
        rm -f "$_t" "$_t.a" "$_t.b"
        return 0
    fi
    rm -f "$_t.a" "$_t.b"
    if mv -f "$_t" "$_f" 2> /dev/null; then
        chmod 600 "$_f" 2> /dev/null || true
    else
        rm -f "$_t"
    fi
    return 0
}

# 菜单「安装命令路径」：默认只报路径（命令里含口令/私钥，不往屏幕上倒）；要看全文用 sb cmd full
show_install_cmd() {
    local _f="$SINGBOX_FOLDER_PATH/install_cmd.txt" _arg="${1:-}" _mode="path"
    local _mode_line="" _stat=""
    case "$_arg" in full | all | -a | --full | -v | --verbose) _mode="full" ;; esac
    if [ ! -s "$_f" ]; then
        yellow "暂无安装命令记录：$_f"
        yellow "   执行 ins / rep 或菜单安装时会自动记录，装过一次后这里就有内容"
        return 0
    fi
    if [ "$_mode" = "full" ]; then
        green "=== 本机最近一次安装使用的命令 / 参数 ==="
        cat "$_f"
        echo ""
        yellow "   文件：${_f}（安装时写入，菜单改参后自动刷新；内含口令与私钥，勿外传）"
        return 0
    fi
    _mode_line="$(sed -n 's/^# 执行方式 : //p' "$_f" 2> /dev/null | head -n1)"
    _stat="$(sed -n 's/^# 参数统计 : //p' "$_f" 2> /dev/null | head -n1)"
    green "=== 安装命令记录 ==="
    yellow "   路径：$_f"
    [ -n "$_mode_line" ] && yellow "   执行方式：$_mode_line"
    [ -n "$_stat" ] && yellow "   参数：$_stat"
    yellow "   查看全文：cat $_f    或    sb cmd full"
    return 0
}

# 节点信息 / 各处输出里附带的「安装命令记录」路径行
print_install_cmd_path() {
    local _f="$SINGBOX_FOLDER_PATH/install_cmd.txt"
    if [ -s "$_f" ]; then
        # 输出可复制的命令：复制到别处执行即可查看安装命令内容
        yellow "📄 安装命令路径: cat $_f"
    else
        yellow "📄 安装命令路径: 暂无记录（执行 ins / rep 后生成：${_f}）"
    fi
    return 0
}

# 主菜单 [15] 子菜单：安装命令路径 / 安装详细命令
menu_install_cmd() {
    local _ch="" _f="$SINGBOX_FOLDER_PATH/install_cmd.txt"
    while :; do
        clear 2> /dev/null || true
        echo ""
        purple "========================================================="
        purple "  📄 安装命令记录"
        purple "========================================================="
        if [ -s "$_f" ]; then
            green  "  路径：$_f"
            yellow "  执行方式：$(sed -n 's/^# 执行方式 : //p' "$_f" 2> /dev/null | head -n1)"
            yellow "  参数统计：$(sed -n 's/^# 参数统计 : //p' "$_f" 2> /dev/null | head -n1)"
        else
            yellow "  暂无记录：装过一次（ins / rep / 菜单安装）后自动生成"
        fi
        echo ""
        green "    [1] 安装命令路径（只看文件位置与参数条数）"
        green "    [2] 安装详细命令（打印全文，含口令与私钥）"
        echo ""
        purple "    [0] 返回主菜单"
        echo ""
        reading "  请输入选项: " _ch
        case "$_ch" in
            0|q|Q) return 0 ;;
            1) show_install_cmd; menu_pause ;;
            2) show_install_cmd full; menu_pause ;;
            *) red "  无效选项：$_ch" ;;
        esac
    done
}

install_log_begin() {
    mkdir -p "$LOGS_DIR" 2> /dev/null
    # 安装日志内含 UUID / reality 私钥 / socks5 口令等敏感信息，收紧权限防其他用户读取
    chmod 700 "$LOGS_DIR" 2>/dev/null || true
    : > "$INSTALL_LOG" 2> /dev/null
    chmod 600 "$INSTALL_LOG" 2>/dev/null || true
    {
        echo "==================================================="
        echo " Sing-box 脚本安装日志（每次安装覆盖重写）"
        echo " 模式    : $1"
        echo " 版本    : $VERSION"
        echo " 开始时间: $(date '+%Y-%m-%d %H:%M:%S')"
        echo "==================================================="
    } >> "$INSTALL_LOG" 2> /dev/null
}

# 收尾：终端打印结束标记并写入日志
install_log_end() {
    local _rc="$1"
    INSTALL_LOGGING=0
    yellow "===== 安装流程结束（退出码 ${_rc}） $(date '+%Y-%m-%d %H:%M:%S') ====="
    {
        echo ""
        echo "===== 安装流程结束（退出码 ${_rc}） $(date '+%Y-%m-%d %H:%M:%S') ====="
        echo ""
    } >> "$INSTALL_LOG" 2> /dev/null
}

# 包装器：run_install_logged <模式说明> <安装函数名>...
# 直接执行安装函数（无管道无子壳），失败时沿用原行为退出整个脚本
run_install_logged() {
    local _label="$1"; shift
    local _rc
    INSTALL_LOGGING=0
    install_log_begin "$_label"
    INSTALL_LOGGING=1
    "$@"
    _rc=$?
    if [ "$_rc" -ne 0 ]; then
        install_log_end "$_rc"
        exit "$_rc"
    fi
    green "📜 本次安装日志已保存：$INSTALL_LOG （菜单[10]-4 可查看）"
    install_log_end 0
}

install_step() {
    # 记录本次安装的命令与参数（菜单「安装命令路径」/ sb cmd 可回看 / 复现）
    record_install_cmd "${_SB_INSTALL_CMD:-ins}"

    echo "VPS系统：$op"
    echo "CPU架构：$cpu"
    echo "Singbox脚本开始安装/更新…………" && sleep 1

    # 获取操作系统名称
    os_name=$(awk -F= '/^NAME/{print $2}' /etc/os-release)

    debug_log "【调试】开始安装各种乱七八糟的依赖"
    # 依赖装不上（缺 jq/openssl/iptables 等）后面全是连锁失败，必须中止而不是继续装完再报成功
    install_deps || {
        red "❌ 依赖安装失败，已中止安装（缺少 jq/openssl/iptables 等关键命令）"
        return 1
    }

    debug_log "【调试】安装各种乱七八糟的依赖完成"

    # 系统优化：交给 vps-tune（Alpine → tune-alpine.sh；Debian/Ubuntu → tune-debian.sh）
    # 只跑不改 sshd 的安全子集；失败只告警不阻断安装。OS_TUNE_ON_INSTALL=0 可关闭。
    if is_tunable_os && is_true "${OS_TUNE_ON_INSTALL:-1}"; then
        os_tune run || yellow "⚠️ 系统优化未完成，继续安装（稍后可手动 sb opt）"
    fi

    # ⚠️ SELinux 处理：仅在 SELinux 处于 Enforcing 时才临时禁用它，并明确提示用户（不写入配置文件）
    if command -v getenforce > /dev/null 2>&1 && [ "$(getenforce 2>/dev/null)" = "Enforcing" ]; then
        yellow "⚠️ 检测到 SELinux 为 Enforcing，为兼容 sing-box 端口绑定，本脚本将临时执行 setenforce 0"
        yellow "   （仅本次生效，重启后恢复；如不希望关闭请先自行处理 SELinux 策略）"
        setenforce 0 > /dev/null 2>&1 || red "⚠️ setenforce 0 执行失败，请手动处理 SELinux，否则端口可能被拦截"
    fi
    flush_singbox_iptables_rules

    _save_iptables_rules
    debug_print echo "覆盖安装：已清除旧防火墙规则并保存当前状态"
    if ! ins; then
        red "❌ 安装流程失败（详见上方提示）"
        return 1
    fi
    green "Singbox脚本安装完成！即将打印节点信息……"
    # 显示节点信息 这里的key是一个定值，为了打印私钥
    if ! cip "key"; then
        red "❌ 节点信息/订阅生成失败，安装未完整完成（详见上方提示）"
        return 1
    fi
    # 安装收尾：部分端口/uuid 在 ins 内部才确定，用最终生效值再刷一次记录
    refresh_install_cmd
}

# ================== 端口冲突检测（subscribe=true 或 need_argo 才检查 nginx_pt/argo_pt） ==================
check_port_conflicts_or_exit() {
    local _authoritative="${1:-}"
    _is_port_int() {
        [[ "$1" =~ ^[0-9]+$ ]] && [ "$1" -ge 1 ] && [ "$1" -le 65535 ]
    }

    # ✅ 在函数内部计算"有效端口"（不修改全局变量）
    #  ❗ argo_pt 默认 8001；nginx_pt 默认 8080
    #  ❗ :- 不会发生"把 argo_pt 默认值写进去"的副作用；只有 := 才会。
    local argo_eff nginx_eff
    local need_nginx=false
    local subscribe_val
    if [ "$_authoritative" = "authoritative" ]; then
        # 覆盖安装/菜单安装：旧落盘配置马上会被清掉，本次计算只能信当前传入/菜单值
        argo_eff="${argo_pt:-8001}"
        nginx_eff="${nginx_pt:-8080}"
        subscribe_val="${subscribe:-false}"
        if is_true "$subscribe_val" || [ -n "${argo:-}" ] || [ -n "${ws_cdn:-}" ]; then
            need_nginx=true
        fi
    else
        # 普通安装：按本次安装后真正会生效的端口判断（落盘的 nginx_port / argoport；
        # 显式传入的 nginx_pt 会被 write2SingboxFolders 覆盖落盘，含显式传 8080 的情况）
        argo_eff="$(_eff_argo_pt)"
        case "$argo_eff" in
            '' | *[!0-9]*) argo_eff="${argo_pt:-$ARGO_DEFAULT_PORT}" ;;
            *)
                # 非法 argoport 文件会在 installsb 清理后回落到默认/环境值
                if [ "$argo_eff" -lt 1 ] || [ "$argo_eff" -gt 65535 ]; then
                    argo_eff="${argo_pt:-$ARGO_DEFAULT_PORT}"
                fi
                ;;
        esac
        if [ -n "${_SB_ENV_NGINX_PT:-}" ]; then
            nginx_eff="$nginx_pt"
        elif [ -s "$SINGBOX_FOLDER_PATH/nginx_port" ]; then
            nginx_eff="$(tr -d '\r\n' < "$SINGBOX_FOLDER_PATH/nginx_port" 2> /dev/null)"
        else
            nginx_eff="${nginx_pt:-$NGINX_DEFAULT_PORT}"
        fi
        subscribe_val="$(get_subscribe_flag)"
        if is_true "$subscribe_val" || need_argo || [ -n "$(ws_cdn_val ws_cdn)" ]; then
            need_nginx=true
        fi
    fi

    # ✅ 规则：需要 Nginx 时 argo_pt 和 nginx_pt 不能同时为 8001（按有效端口判断）
    if $need_nginx && [[ "$argo_eff" == "8001" && "$nginx_eff" == "8001" ]]; then
        echo
        red "❌ 端口冲突：argo_pt 和 nginx_pt 不能同时等于 8001"
        yellow "原因：由于 8001 作为 argo_pt 的内部默认值（nginx_pt 默认 8080），因此不要把 nginx_pt 也设成 8001"
        yellow "当前值：argo_pt=${argo_eff} | nginx_pt=${nginx_eff}"
        echo
        exit 1
    fi

    # 固定检查协议端口；subscribe=true 时才额外检查 nginx_pt
    # 注：vmpt/vlpt/trpt 已彻底废弃（不再读取），不参与端口冲突检查
    local vars="vlrt hypt tupt anypt socks5pt ws_cdn_vmess ws_cdn_vless ws_cdn_trojan"
    if $need_nginx; then
        vars="$vars argo_pt nginx_pt"
    fi

    # 显式传入的 nginx_pt / argo_pt 即使本次不需要 Nginx 也会被 write2SingboxFolders 落盘，
    # 非法值必须在这里拦截，不能等下次启用订阅/Argo 时才爆
    if [ -n "${_SB_ENV_NGINX_PT:-}" ] && ! _is_port_int "$nginx_pt"; then
        echo
        red "❌ 端口参数非法：nginx_pt=${nginx_pt}（必须是 1-65535 的整数）"
        exit 1
    fi
    if [ -n "${_SB_ENV_ARGO_PT:-}" ] && ! _is_port_int "$argo_pt"; then
        echo
        red "❌ 端口参数非法：argo_pt=${argo_pt}（必须是 1-65535 的整数）"
        exit 1
    fi

    # WS-CDN 某协议未启用时，残留的 port_*_ws_cdn 文件不代表端口仍被占用，不参与冲突检查
    local _ws_cdn_list=""
    _ws_cdn_list="$(_normalize_ws_cdn "$(ws_cdn_val ws_cdn)")"

    declare -A used # port -> "name=value, name=value..."
    local has_conflict=0

    local k v _pf _fv _wsp
    for k in $vars; do
        case "$k" in
            ws_cdn_vmess | ws_cdn_vless | ws_cdn_trojan)
                _wsp="${k#ws_cdn_}"
                case ",$_ws_cdn_list," in
                    *",$_wsp,"*) ;;
                    *) continue ;;
                esac
                ;;
        esac
        if [[ "$k" == "nginx_pt" ]]; then
            v="$nginx_eff" # 用有效默认值参与检查，但不改 nginx_pt 本身
        elif [[ "$k" == "argo_pt" ]]; then
            v="$argo_eff" # 同上：普通安装使用落盘 argoport 的生效值
        elif [[ "$k" == "socks5pt" ]]; then
            v="$port_socks5" # socks5pt= 且 PORT=xxx 时，用实际端口参与检查
        else
            v="${!k}" # 动态取值：协议端口
        fi

        # 普通安装（sb ins）未显式指定协议端口时会沿用落盘端口文件，
        # 冲突检查也要按该生效端口参与，避免新端口撞到保留的旧协议上。
        # rep/菜单安装会先清掉落盘配置，只看本次传入值，不能读旧文件。
        if [ "$_authoritative" != "authoritative" ] && [ -z "${v:-}" ] \
            && [ "$k" != "nginx_pt" ] && [ "$k" != "argo_pt" ]; then
            case "$k" in
                vlrt)  _pf=port_vlr ;;
                hypt)  _pf=port_hy2 ;;
                tupt)  _pf=port_tu ;;
                anypt) _pf=port_any ;;
                socks5pt) _pf=port_socks5 ;;
                ws_cdn_vmess)  _pf=port_vmess_ws_cdn ;;
                ws_cdn_vless)  _pf=port_vless_ws_cdn ;;
                ws_cdn_trojan) _pf=port_trojan_ws_cdn ;;
                *)     _pf="" ;;
            esac
            if [ -n "$_pf" ] && [ -s "$SINGBOX_FOLDER_PATH/$_pf" ]; then
                _fv="$(tr -d '\r\n' < "$SINGBOX_FOLDER_PATH/$_pf" 2> /dev/null)"
                if printf '%s' "$_fv" | grep -qE '^[0-9]+$' \
                    && [ "$_fv" -ge 1 ] && [ "$_fv" -le 65535 ]; then
                    v="$_fv"
                fi
            fi
        fi

        # 不为空才检查
        [ -z "${v:-}" ] && continue

        if ! _is_port_int "$v"; then
            echo
            red "❌ 端口参数非法：${k}=${v}（必须是 1-65535 的整数）"
            exit 1
        fi
        # 归一化十进制（08080 → 8080），否则同端口不同前导零会被当成两个键而漏报冲突
        v=$((10#$v))

        if [ -n "${used[$v]:-}" ]; then
            has_conflict=1
            used["$v"]+=", ${k}=${v}"
        else
            used["$v"]="${k}=${v}"
        fi
    done

    if [ "$has_conflict" -eq 1 ]; then
        echo
        # 将变量名列表转换为 CSV 格式，也就是变量之间用逗号分隔
        local vars_csv="${vars// /, }"
        red "❌ 检测到端口重复（${vars_csv}），已中断退出："
        local p
        for p in "${!used[@]}"; do
            [[ "${used[$p]}" == *","* ]] && yellow " - 端口 ${p} 冲突变量：${used[$p]}"
        done
        echo
        exit 1
    fi

    # ⚠️ 系统已监听端口检测（非阻断，仅提示）：只检查端口是否被【别的】进程占用
    #     本脚本栈自带的 sing-box/cloudflared/nginx 监听不算冲突（rep 覆盖安装前旧实例还在，马上会被清理）
    #     ❗ 只依赖 ss -p 显示的进程名容易在 Alpine 误报：
    #       - Debian/systemd：sing-box 直接运行，ss -p 显示 comm=sing-box，能命中白名单；
    #       - Alpine/OpenRC：sing-box 经 start-stop-daemon --background 后台化，ss 显示的 comm
    #         可能是 sh/nohup/singbox 或为空，白名单匹配不上 → 自家旧实例被误报。
    #       所以这里做多通道判定，任一命中即认为端口属于本脚本栈：
    #       1) ss -p 输出的进程名命中 sing-box/cloudflared/nginx；
    #       2) ss 输出的 pid 属于本脚本栈进程（按完整命令行匹配，兼容包装进程）；
    #       3) /proc/$pid/comm 或 /proc/$pid/cmdline 能识别为本脚本栈（该 pid 是 sh/nohup/singbox 等包装）；
    #       4) 端口已存在于旧 sb.json 的 inbound，且本机正在运行本脚本栈 → 覆盖安装前的旧实例占用。
    if command -v ss > /dev/null 2>&1; then
        # 本脚本栈 PID（pgrep -f 匹配完整命令行，兼容 OpenRC/shell 包装后的进程）
        local own_pids
        own_pids="$( { pgrep -f "$SINGBOX_FOLDER_PATH/sing-box" 2>/dev/null
                       pgrep -f "$OLD_SINGBOX_FOLDER/sing-box" 2>/dev/null
                       pgrep -f "$SINGBOX_FOLDER_PATH/cloudflared" 2>/dev/null
                       pgrep -f "$OLD_SINGBOX_FOLDER/cloudflared" 2>/dev/null
                       # 只认沙箱 nginx 的 pid（不按名匹配，避免把宝塔/系统 nginx 算作本脚本栈）
                       if [ -s "$SB_NGINX_PID" ]; then cat "$SB_NGINX_PID" 2>/dev/null; fi; } | sort -u )"

        # 本机是否正在运行本脚本栈（用于判断“无属主监听”是否为旧实例）
        local stack_running=false
        [ -n "$own_pids" ] && stack_running=true

        # 旧 sb.json 中已经配置的监听端口（rep 覆盖安装前旧实例正占用这些端口）
        local old_json_ports
        old_json_ports="$([ -s "$SINGBOX_FOLDER_PATH/sb.json" ] \
            && grep -oE '"listen_port"[[:space:]]*:[[:space:]]*[0-9]+' "$SINGBOX_FOLDER_PATH/sb.json" 2>/dev/null \
            | grep -oE '[0-9]+' \
            | sort -u )"

        # 判定一条 ss 记录属于：OWN（本脚本栈）/ FOREIGN（别的进程）/ UNKNOWN（无法识别）
        _p_listener_kind() {
            local line="$1" pid="" comm="" cmdline="" _exe_path="" sbn_pid=""
            [ -z "$line" ] && { echo UNKNOWN; return; }
            # 从 ss 行提取 pid（iproute2 格式 users:(("name",pid=N,fd=M))）
            pid="$(printf '%s' "$line" | sed -n 's/.*pid=\([0-9]*\).*/\1/p' | head -n1)"
            # 沙箱 nginx：按 pid 文件归属判定（nginx 按 comm 会误命中宝塔/系统 nginx）
            if [ -n "$pid" ] && [ -s "$SB_NGINX_PID" ]; then
                sbn_pid="$(cat "$SB_NGINX_PID" 2> /dev/null | tr -d ' \r\n')"
                if [ -n "$sbn_pid" ] && [ "$pid" = "$sbn_pid" ]; then
                    echo OWN; return
                fi
            fi
            [ -z "$pid" ] && { echo UNKNOWN; return; }
            # 通道1：pid 属于本脚本栈（own_pids 按完整安装路径匹配，兼容 OpenRC/shell 包装进程）
            if printf '%s\n' "$own_pids" | grep -qx "$pid"; then
                echo OWN; return
            fi
            # 通道2：exe 真实路径位于本脚本安装目录（兼容旧路径 /root/agsb）；
            # 别的 sing-box / cloudflared（如 /usr/bin/sing-box）不能仅凭进程名算作本栈
            _exe_path="$(readlink "/proc/$pid/exe" 2> /dev/null)"
            case "$_exe_path" in
                "$SINGBOX_FOLDER_PATH/"* | "$OLD_SINGBOX_FOLDER/"*)
                    echo OWN; return ;;
            esac
            # 通道3：包装进程（sh/nohup/supervise-daemon 等）的 cmdline 指向本脚本目录下的二进制
            if [ -r "/proc/$pid/cmdline" ]; then
                cmdline="$(tr '\000' ' ' < "/proc/$pid/cmdline" 2> /dev/null)"
                case "$cmdline" in
                    *"$SINGBOX_FOLDER_PATH/sing-box"* | *"$SINGBOX_FOLDER_PATH/cloudflared"* \
                    | *"$OLD_SINGBOX_FOLDER/sing-box"* | *"$OLD_SINGBOX_FOLDER/cloudflared"* \
                    | *"$SB_NGINX_BIN"*)
                        echo OWN; return ;;
                esac
            fi
            echo FOREIGN
        }

        local p_check _tcp _udp _all_lines _kind _foreign _unknown
        for p_check in "${!used[@]}"; do
            _tcp="$(ss -ltnp 2>/dev/null | grep -E "[:.]${p_check}[[:space:]]")"
            _udp="$(ss -ulnp 2>/dev/null | grep -E "[:.]${p_check}[[:space:]]")"
            [ -z "$_tcp" ] && [ -z "$_udp" ] && continue

            _all_lines="$(printf '%s\n%s' "${_tcp:-}" "${_udp:-}")"
            _foreign=false; _unknown=false
            while IFS= read -r _kind; do
                [ -z "$_kind" ] && continue
                case "$(_p_listener_kind "$_kind")" in
                    FOREIGN) _foreign=true; break ;;
                    UNKNOWN) _unknown=true ;;
                    *) ;;
                esac
            done <<< "$_all_lines"

            if $_foreign; then
                yellow "⚠️ 端口 ${p_check}（${used[$p_check]}）当前已被其他进程监听，安装后可能无法绑定"
                # 给出占用者 pid 与 kill 提示（仅提示用户自行执行，本脚本绝不代杀外部进程）
                {
                    local _fpid _fcomm
                    local _fpids _k
                    _fpids="$(printf '%s\n' "$_all_lines" | grep -o 'pid=[0-9][0-9]*' | cut -d= -f2)"
                    _fpid="$(printf '%s\n' "$_fpids" | head -n1)"
                    # nginx 的 worker 常与 master 同列且排在前面；提示 kill 时必须给 master（ppid=1）
                    for _k in $_fpids; do
                        if [ "$(_pid_ppid "$_k" 2> /dev/null)" = "1" ]; then
                            _fpid="$_k"
                            break
                        fi
                    done
                    _fcomm="$(printf '%s\n' "$_all_lines" | grep -o 'users:(("[^"]*"' | head -n1 | sed 's/^.*((//; s/"//g')"
                    if [ -n "$_fpid" ]; then
                        yellow "     占用者进程: ${_fcomm:-未知} (pid=${_fpid})"
                        yellow "     确认非必要服务后，可手动释放端口: kill ${_fpid}"
                    fi
                } 2> /dev/null
            elif $_unknown; then
                # 无属主信息（ss 无法解析进程）：
                # 命中“旧 sb.json 端口 + 本栈在跑” → 判定为旧实例占用，rep 清理后即释放，不提示
                if $stack_running && printf '%s\n' "$old_json_ports" | grep -qx "$p_check"; then
                    debug_log "【调试】端口 ${p_check} 判定为本栈旧实例占用（命中旧 sb.json），不提示"
                else
                    yellow "⚠️ 端口 ${p_check}（${used[$p_check]}）当前已被其他进程监听，安装后可能无法绑定"
                fi
            fi
            # 全部 OWN：本栈自身监听 → 不提示
        done
    fi
}
# ================== 端口冲突检测 END ================

# ================== 交互式菜单模式 ==================
# 与命令行非交互模式共存：带参数走原逻辑，无参数或 menu 命令进入交互菜单

reading() {
    # stdin 到 EOF（如 sb </dev/null、管道输入耗尽）时退出，避免菜单死循环刷「无效选项」
    if ! read -r -p "$(yellow "$1")" "$2"; then
        echo >&2
        exit 0
    fi
}

# 静默输入（用于 token / 密码 / 私钥，防终端回显与 shoulder-surfing）
reading_secret() {
    if ! read -r -s -p "$(yellow "$1")" "$2"; then
        echo >&2
        exit 0
    fi
    echo >&2
}

is_installed_sb() {
    pgrep -f "$SINGBOX_FOLDER_PATH/sing-box" > /dev/null 2>&1 \
        || [ -x "$SINGBOX_FOLDER_PATH/sing-box" ] \
        || [ -s "$SINGBOX_FOLDER_PATH/sb.json" ]
}

menu_pause() {
    # 菜单里刚改过参数的话，顺手把安装命令记录刷新成最新值（值没变则不动文件）
    refresh_install_cmd
    reading "按回车返回菜单..." _
}

# 交互安装取消时恢复环境：menu_collect_install 会直接 export 一堆参数，
# 若取消后不还原，menu_pause/refresh_install_cmd 会把未安装的随机参数写进 install_cmd.txt
_SB_MENU_SNAP_VARS="DEBUG_FLAG ippz out_ip direct_host uuid hy_sni vl_sni vl_sni_pt tu_sni any_sni socks5_username socks5_password socks5_wl_flag socks5_ips name reality_private reality_public ARGO_DOMAIN ARGO_AUTH agn agk argo argo_cf_host argo_cf_pt cdn_host cdn_pt argo_vmess_cf_host argo_vmess_cf_pt argo_vless_cf_host argo_vless_cf_pt argo_trojan_cf_host argo_trojan_cf_pt ws_cdn ws_cdn_cf_host ws_cdn_sni ws_cdn_cf_pt ws_cdn_vmess_cf_host ws_cdn_vmess_sni ws_cdn_vmess_cf_pt ws_cdn_vless_cf_host ws_cdn_vless_sni ws_cdn_vless_cf_pt ws_cdn_trojan_cf_host ws_cdn_trojan_sni ws_cdn_trojan_cf_pt vlrt hypt tupt anypt socks5pt port_vm_ws port_vl_ws port_tr port_hy2 port_vlr port_tu port_any port_socks5 trp vmag hyp vmp vlp vlr tup anyp socksp ws_vmp ws_vlp ws_trp subscribe nginx_pt argo_pt _SB_ENV_HY_SNI _SB_ENV_VL_SNI _SB_ENV_VL_SNI_PT _SB_ENV_TU_SNI _SB_ENV_ANY_SNI _SB_ENV_NGINX_PT _SB_ENV_ARGO_PT _SB_ENV_SUBSCRIBE _SB_ENV_WS_CDN _SB_HAS_WS_CDN _SB_MENU_COLLECTED"
_SB_MENU_ENV_SNAP=()
_SB_MENU_ENV_SNAP_SET=()
_SB_MENU_ENV_SNAP_EXP=()
_sb_menu_env_snapshot() {
    local _k _q _flags
    _SB_MENU_ENV_SNAP=()
    _SB_MENU_ENV_SNAP_SET=()
    _SB_MENU_ENV_SNAP_EXP=()
    for _k in $_SB_MENU_SNAP_VARS; do
        if declare -p "$_k" > /dev/null 2>&1; then
            printf -v _q '%q' "${!_k}"
            _flags="$(declare -p "$_k" 2> /dev/null)"
            _flags="${_flags#declare }"
            _flags="${_flags%% *}"
            case "$_flags" in *x*) _flags=1 ;; *) _flags=0 ;; esac
            _SB_MENU_ENV_SNAP[${#_SB_MENU_ENV_SNAP[@]}]="$_k=$_q"
            _SB_MENU_ENV_SNAP_SET[${#_SB_MENU_ENV_SNAP_SET[@]}]="1"
            _SB_MENU_ENV_SNAP_EXP[${#_SB_MENU_ENV_SNAP_EXP[@]}]="$_flags"
        else
            _SB_MENU_ENV_SNAP[${#_SB_MENU_ENV_SNAP[@]}]="$_k"
            _SB_MENU_ENV_SNAP_SET[${#_SB_MENU_ENV_SNAP_SET[@]}]="0"
            _SB_MENU_ENV_SNAP_EXP[${#_SB_MENU_ENV_SNAP_EXP[@]}]="0"
        fi
    done
    return 0
}
_sb_menu_env_restore() {
    local _i _rec _k
    for ((_i = 0; _i < ${#_SB_MENU_ENV_SNAP[@]}; _i++)); do
        _rec="${_SB_MENU_ENV_SNAP[$_i]}"
        _k="${_rec%%=*}"
        if [ "${_SB_MENU_ENV_SNAP_SET[$_i]}" = "0" ]; then
            unset "$_k" 2> /dev/null || true
            continue
        fi
        eval "$_rec" 2> /dev/null || true
        if [ "${_SB_MENU_ENV_SNAP_EXP[$_i]}" = "1" ]; then
            export "$_k" 2> /dev/null || true
        else
            export -n "$_k" 2> /dev/null || true
        fi
    done
    _SB_MENU_ENV_SNAP=()
    _SB_MENU_ENV_SNAP_SET=()
    _SB_MENU_ENV_SNAP_EXP=()
    return 0
}

# 捕获服务停止原因并写入日志
# 参数：服务名（sb/argo）+ 可选 "quiet" 静默模式（不打印提示）
capture_stop_reason() {
    local svc="${1:-sb}" quiet="${2:-}" stop_log="$LOGS_DIR/stop_reason.log"
    mkdir -p "$LOGS_DIR" 2>/dev/null

    local ts reason unit_state oom_info log_err disk_warn _unit _app_log
    ts=$(date '+%Y-%m-%d %H:%M:%S')

    # 服务单元名（openrc 下 sb 叫 sing-box，nginx 叫 sb-nginx）
    case "$svc" in
        sb) _unit="sb"; [ -e /etc/init.d/sing-box ] && ! has_systemd && _unit="sing-box" ;;
        argo) _unit="argo" ;;
        nginx) _unit="$SB_NGINX_SVC" ;;
        *) _unit="$svc" ;;
    esac

    # 1) unit 状态硬指标：退出码 / 信号 / 重启次数 / 停止时间——「为什么停」最直接的证据
    unit_state=""
    if command -v systemctl > /dev/null 2>&1 && [ -d /run/systemd/system ]; then
        unit_state=$(systemctl show "$_unit" --no-pager 2>/dev/null \
            -p ActiveState -p SubState -p Result -p ExecMainStatus -p ExecMainCode \
            -p NRestarts -p ExecMainExitTimestamp -p InactiveEnterTimestamp \
            | grep -vE '^[A-Za-z]+=$')
    fi

    # 2) journal：不再限制「10 分钟前」——半夜挂掉、第二天才开菜单也要看得到
    reason=""
    if command -v journalctl > /dev/null 2>&1; then
        reason=$(journalctl -u "$_unit" --no-pager -n 60 2>/dev/null)
    fi

    # 3) OOM killer
    oom_info=""
    if command -v dmesg > /dev/null 2>&1; then
        oom_info=$(dmesg 2>/dev/null | grep -iE "oom|killed process|out of memory" | tail -5)
    fi

    # 4) 应用日志里真正的错误行。关键词收窄：原来的裸 "fail" 会命中 sing-box 每条
    #    正常的 connection failed 警告，tail -10 全被噪音占满，真错误反而挤掉。
    log_err=""
    _app_log="$LOGS_DIR/singbox.log"
    [ "$svc" = "argo" ] && _app_log="$LOGS_DIR/argo.log"
    [ "$svc" = "nginx" ] && _app_log="$SB_NGINX_LOGS_DIR/error.log"
    if [ -s "$_app_log" ]; then
        log_err=$(grep -aiE 'fatal|panic|segfault|segmentation|out of memory|too many open files|no space left on device|address already in use|\[emerg\]|\[alert\]|\bERR\b|\bERROR\b|"level":"?(error|fatal)' "$_app_log" 2>/dev/null | tail -15)
    fi

    # 5) 磁盘写满会连锁弄死 nginx/cloudflared（日志一天 20M），顺手记一笔
    disk_warn=""
    disk_warn=$(df -P / 2>/dev/null | awk 'NR==2 {gsub("%","",$5); if ($5+0 >= 85) print "根分区已用 "$5"%（可用 "$4"KB）→ 日志/缓存写满会拖垮服务"}')

    # 5 分钟内已记录过则跳过（避免每次刷新菜单重复写入）
    local _dedup="$LOGS_DIR/.stop_reason_${svc}_ts"
    if [ -f "$_dedup" ]; then
        local _last _now _diff
        _last=$(cat "$_dedup" 2>/dev/null)
        _now=$(date +%s)
        _diff=$((_now - _last))
        [ "$_diff" -lt 300 ] && return 0
    fi
    if [ -n "$reason" ] || [ -n "$oom_info" ] || [ -n "$log_err" ] || [ -n "$unit_state" ] || [ -n "$disk_warn" ]; then
        if {
            echo "========================================"
            echo "检测时间: $ts | 服务: $svc (unit: $_unit)"
            if [ -n "$unit_state" ]; then
                echo "--- systemctl show $_unit ---"
                echo "$unit_state"
            fi
            [ -n "$disk_warn" ] && echo "--- 磁盘 ---" && echo "$disk_warn"
            [ -n "$oom_info" ] && echo "--- OOM Killer ---" && echo "$oom_info"
            [ -n "$reason" ]   && echo "--- journalctl -u $_unit ---" && echo "$reason"
            [ -n "$log_err" ]  && echo "--- 应用日志 ---" && echo "$log_err"
            echo ""
        } >> "$stop_log" 2>/dev/null; then
            # 只有真正写入后才记去重时间，否则空刷新会把后面真实的崩溃记录吞掉
            date +%s > "$_dedup" 2>/dev/null
            [ "$quiet" != "quiet" ] && yellow "⚠️ 已记录 $svc 停止原因 → $stop_log"
        else
            [ "$quiet" != "quiet" ] && yellow "⚠️ 记录 $svc 停止原因失败（无法写入 $stop_log）"
        fi
    fi
}

# 主菜单状态：sing-box / cloudflared / Argo / nginx（状态 + 具体版本）
# 绿●运行中 / 红■已停止 / 黄○未安装 / 紫○未启用
menu_status_block() {
    local _old_suppress="$_SUPPRESS_LOG"
    _SUPPRESS_LOG=1
    local sub_flag argo_needed st_sb st_cf st_nginx v_sb v_cf v_nginx
    sub_flag="$(get_subscribe_flag)"
    argo_needed=false
    need_argo && argo_needed=true

    # 内存辅助：VmRSS(KB) → MB；pid 不存在返回空
    _mem_mb() {
        local p="$1" _rss
        [ -n "$p" ] || return 0
        _rss="$(awk '/VmRSS/{print $2}' "/proc/$p/status" 2>/dev/null)"
        [ -n "$_rss" ] && echo "$(( (_rss + 1023) / 1024 ))M"
    }
    # 内存求和：给定 pid 列表（含子进程）的 VmRSS 总和
    _mem_sum() {
        local _p _sum=0 _rss
        for _p in "$@"; do
            _rss="$(awk '/VmRSS/{print $2}' "/proc/$_p/status" 2>/dev/null)"
            [ -n "$_rss" ] && _sum=$((_sum + _rss))
        done
        [ "$_sum" -gt 0 ] && echo "$(( ( _sum + 1023) / 1024 ))M"
    }

    # 并发收集三个二进制版本（sing-box / cloudflared / nginx），避免串行查询拖慢菜单
    # TTY 下提示写在同一行，状态就绪后立即擦除；非 TTY（重定向/日志）保留普通换行提示
    if [ -t 1 ]; then
        printf -- '\r\033[2K\033[33m  ↳ 获取服务状态中...\033[0m'
    else
        yellow "  ↳ 获取服务状态中..."
    fi
    local _tmpd _f _p1 _p2 _p3 _cfb _mpid
    # ⚠️ mktemp 失败时绝不能回退到安装目录：函数末尾会 rm -rf "$_tmpd"，
    #    一旦回退就等于把整个 sing-box 安装目录删掉（sb.json / 密钥 / 二进制全没了）
    _tmpd="$(mktemp -d 2> /dev/null)" || _tmpd=""
    if [ -z "$_tmpd" ] || [ ! -d "$_tmpd" ]; then
        yellow "  ↳ 无法创建临时目录（/tmp 不可写？），已跳过状态采集"
        _SUPPRESS_LOG="$_old_suppress"
        return 0
    fi
    {
        if [ -x "$SINGBOX_FOLDER_PATH/sing-box" ]; then
            # 优先读安装时落盘的版本缓存，避免对运行中的 sing-box 反复探测
            if [ -s "$SB_VER_FILE" ]; then
                cat "$SB_VER_FILE" > "$_tmpd/sbv"
            else
                timeout 3 "$SINGBOX_FOLDER_PATH/sing-box" version 2>/dev/null | head -1 | sed -n 's/.*\([0-9]\+\.[0-9]\+\.[0-9]\+\).*/\1/p' > "$_tmpd/sbv"
            fi
            # 只认本脚本安装目录下的 sing-box（comm + /proc/pid/exe 精确匹配），
            # 不能按 comm 全局扫描：系统里另一个 sing-box 会被误显示为本栈运行中并计入内存
            _sb_pids="$(_sb_bin_pids sing-box "$SINGBOX_FOLDER_PATH/sing-box" 2> /dev/null)"
            if [ -n "$_sb_pids" ]; then
                printf '%s\n' "$_sb_pids" | head -1 > "$_tmpd/sbp"
                rss_kb_by_pids $_sb_pids > "$_tmpd/sbm"
            fi
        fi
    } & _p1=$!
    {
        if [ -x "$SINGBOX_FOLDER_PATH/cloudflared" ] || command -v cloudflared >/dev/null 2>&1; then
            _cfb="$SINGBOX_FOLDER_PATH/cloudflared"
            [ -x "$_cfb" ] || _cfb="$(command -v cloudflared 2>/dev/null)"
            if [ -s "$CF_VER_FILE" ]; then
                cat "$CF_VER_FILE" > "$_tmpd/cfv"
            else
                timeout 3 "$_cfb" version 2>/dev/null | sed -n 's/.*version \([0-9]\{4\}\.[0-9]\+\.[0-9]\+\).*/\1/p' > "$_tmpd/cfv" || true
            fi
            _cf_pids="$(_sb_bin_pids cloudflared "$_cfb" 2> /dev/null)"
            if [ -n "$_cf_pids" ]; then
                printf '%s\n' "$_cf_pids" | head -1 > "$_tmpd/cfp"
                rss_kb_by_pids $_cf_pids > "$_tmpd/cfm"
            fi
        fi
    } & _p2=$!
    {
        if [ -x "$SB_NGINX_BIN" ]; then
            if [ -s "$NG_VER_FILE" ]; then
                cat "$NG_VER_FILE" > "$_tmpd/ngv"
            else
                timeout 3 "$SB_NGINX_BIN" -v 2>&1 | sed -n 's/.*nginx\/\([0-9.]*\).*/\1/p' > "$_tmpd/ngv"
            fi
            if [ -s "$SB_NGINX_PID" ]; then
                _mpid="$(cat "$SB_NGINX_PID" 2> /dev/null | tr -d ' \r\n')"
                # 沙箱 nginx 内存 = master + 所有 worker（只按 pid 文件归属，绝不按名匹配）
                if [ -n "$_mpid" ]; then
                    printf '%s\n' "$_mpid" > "$_tmpd/ngp"
                    { awk '/VmRSS/{print $2}' "/proc/$_mpid/status" 2>/dev/null; } > "$_tmpd/ngm"
                fi
            fi
        fi
    } & _p3=$!
    # ⚠️ 必须只等上面三个版本查询子进程：bash 裸 wait 会等"当前 shell 所有后台子进程"，
    # 而 ins/rep 流程里 cloudflared 隧道是同一 shell 的 nohup 后台子进程（永不退出）。
    # 所以用"轮询 + 总超时"而非裸 wait：每个探测内部已带 timeout 3，
    # 这里最大再等 6 秒即放行，任何探测挂死都不会卡死菜单/状态显示。
    local _w=0
    while [ "$_w" -lt 6 ]; do
        if ! kill -0 "$_p1" 2>/dev/null && ! kill -0 "$_p2" 2>/dev/null && ! kill -0 "$_p3" 2>/dev/null; then
            break
        fi
        sleep 1
        _w=$((_w + 1))
    done
    # 兜底：仍有子进程存活则显式终止探测进程，避免后续 wait 再次阻塞（它们内部已带 timeout，这里是保险）
    kill -0 "$_p1" 2>/dev/null && kill "$_p1" 2>/dev/null
    kill -0 "$_p2" 2>/dev/null && kill "$_p2" 2>/dev/null
    kill -0 "$_p3" 2>/dev/null && kill "$_p3" 2>/dev/null
    wait "$_p1" "$_p2" "$_p3" 2>/dev/null || true
    # 状态已就绪，擦除上面的"正在检查..."提示行（仅 TTY）
    [ -t 1 ] && printf -- '\r\033[2K'
    v_sb="$(cat "$_tmpd/sbv" 2>/dev/null | tr -d ' \r\n')"; [ -n "$v_sb" ] && v_sb="V$v_sb"
    v_cf="$(cat "$_tmpd/cfv" 2>/dev/null | tr -d ' \r\n')"; [ -n "$v_cf" ] && v_cf="V$v_cf"
    v_nginx="$(cat "$_tmpd/ngv" 2>/dev/null | tr -d ' \r\n')"; [ -n "$v_nginx" ] && v_nginx="V$v_nginx"

    # 内存统计（KB→MB，向上取整；未运行则空）
    local m_sb m_cf m_nginx _rss_kb
    _rss_kb="$(cat "$_tmpd/sbm" 2>/dev/null | tr -d ' \r\n')"
    [ -n "$_rss_kb" ] && m_sb="$(( (_rss_kb + 1023) / 1024 ))M"
    _rss_kb="$(cat "$_tmpd/cfm" 2>/dev/null | tr -d ' \r\n')"
    [ -n "$_rss_kb" ] && m_cf="$(( (_rss_kb + 1023) / 1024 ))M"
    # 沙箱 nginx：master + 直接子进程（worker）VmRSS 求和
    {
        local _ngm
        _ngm="$(cat "$_tmpd/ngm" 2>/dev/null | tr -d ' \r\n')"
        if [ -n "$_ngm" ]; then
            local _wk _sum="$(( (_ngm + 1023) / 1024 ))"
            for _wk in $(pgrep -P "$(cat "$_tmpd/ngp" 2>/dev/null)" 2>/dev/null); do
                _rss="$(awk '/VmRSS/{print $2}' "/proc/$_wk/status" 2>/dev/null)"
                [ -n "$_rss" ] && _sum=$((_sum + ((_rss + 1023) / 1024)))
            done
            [ "$_sum" -gt 0 ] && m_nginx="${_sum}M"
        fi
    } 2>/dev/null

    # 运行判定用的 pid 快照（临时目录马上要删，先记下来）
    local _sb_alive="" _cf_alive=""
    [ -s "$_tmpd/sbp" ] && _sb_alive=1
    [ -s "$_tmpd/cfp" ] && _cf_alive=1

    # 只删自己建的临时目录；任何情况下都不碰安装目录（防 mktemp 异常导致误删）
    case "$_tmpd" in
        "" | "$SINGBOX_FOLDER_PATH" | "$SINGBOX_FOLDER_PATH"/*) : ;;
        *) rm -rf "$_tmpd" 2> /dev/null || true ;;
    esac

    # sing-box 运行判定
    if [ -n "$_sb_alive" ]; then
        st_sb="$(green "● 运行中")"
    elif [ -n "$v_sb" ]; then
        st_sb="$(red "■ 已停止")"
        capture_stop_reason sb quiet 2>/dev/null
    else
        st_sb="$(yellow "○ 未安装")"
    fi

    # cloudflared 运行判定
    local cf_running=false
    if [ -x "$SINGBOX_FOLDER_PATH/cloudflared" ] || command -v cloudflared > /dev/null 2>&1; then
        if [ -n "$_cf_alive" ]; then
            st_cf="$(green "● 运行中")"; cf_running=true
        else
            st_cf="$(red "■ 已停止")"
            capture_stop_reason argo quiet 2>/dev/null
        fi
    else
        st_cf="$(yellow "○ 未安装")"
    fi

    # nginx 运行判定（沙箱 pid 文件，绝不按名 pgrep 以免误报宝塔/系统 nginx）
    if sb_nginx_running; then
        st_nginx="$(green "● 运行中")"
    elif [ -x "$SB_NGINX_BIN" ]; then
        st_nginx="$(red "■ 已停止")"
        capture_stop_reason nginx quiet 2> /dev/null
    else
        st_nginx="$(yellow "○ 未安装")"
    fi
    # 订阅细分：订阅开启/未开启 + 端口
    local sub_desc nginx_port
    if is_true "$sub_flag"; then
        sub_desc="✅ $(green "订阅已开启")"
    else
        sub_desc="⛔ $(purple "订阅未开启")"
    fi
    nginx_port="$(_eff_nginx_pt 2> /dev/null)"
    [ -n "$nginx_port" ] || nginx_port="${nginx_pt:-$NGINX_DEFAULT_PORT}"
    _SUPPRESS_LOG="$_old_suppress"

    green "  Sing-box    : $st_sb   $v_sb${m_sb:+  (内存: $m_sb)}"
    green "  Cloudflared : $st_cf   $v_cf${m_cf:+  (内存: $m_cf)}"
    # Argo 状态行（色值与 Nginx 一致：紫○未启用 / 黄○未安装 / 绿●运行中 / 红■已停止，均带端口）
    local argo_port
    argo_port="$(_eff_argo_pt 2> /dev/null)"
    [ -n "$argo_port" ] || argo_port="${argo_pt:-$ARGO_DEFAULT_PORT}"
    if ! $argo_needed; then
        local st_argo_off="$(purple "○ 未启用")"
        green "  Argo        : ${st_argo_off}（当前场景无需 Argo，端口：${argo_port}）"
    elif [ -x "$SINGBOX_FOLDER_PATH/cloudflared" ] || command -v cloudflared > /dev/null 2>&1; then
        if $cf_running; then
            green "  Argo        : ${st_cf}（端口：${argo_port}）"
        else
            green "  Argo        : ${st_cf}（已启用 Argo，端口：${argo_port}）"
        fi
    else
        local st_argo_miss="$(yellow "○ 未安装")"
        green "  Argo        : ${st_argo_miss}（已启用 Argo，端口：${argo_port}）"
    fi
    if ! $argo_needed && ! is_true "$sub_flag" && [ -z "$(ws_cdn_val ws_cdn)" ]; then
        green "  Nginx       : $(purple "○ 未启用（订阅未开启，无需）")"
    elif [ ! -x "$SB_NGINX_BIN" ]; then
        green "  Nginx       : ${st_nginx}（${sub_desc}，端口：${nginx_port}）"
    elif sb_nginx_running; then
        green "  Nginx       : ${st_nginx}${v_nginx:+ $v_nginx}（${sub_desc}，端口：${nginx_port}）${m_nginx:+（内存: ${m_nginx}）}"
    else
        green "  Nginx       : ${st_nginx}（${sub_desc}，端口：${nginx_port}）${m_nginx:+（内存: ${m_nginx}）}"
    fi
}

# 根据 *pt 环境变量重新推导协议开关与端口变量（交互模式设置环境变量后调用）
menu_reload_proto_flags() {
    trp=; vmag=; hyp=; vmp=; vlp=; vlr=; tup=; anyp=; socksp=; ws_vmp=; ws_vlp=; ws_trp=
    [ -n "${hypt+x}" ] && hyp=yes
    [ -n "${vlrt+x}" ] && vlr=yes
    [ -n "${tupt+x}" ] && tup=yes
    [ -n "${anypt+x}" ] && anyp=yes
    [ -n "${socks5pt+x}" ] && socksp=yes
    # vmess/trojan/vless 由 argo 驱动（可多选，逗号分隔；任一命中即 vmag）
    argo="$(_normalize_argo "${argo:-}")"
    if [ -n "$argo" ]; then
        [[ ",$argo," == *",vmess,"* ]]  && vmp=yes
        [[ ",$argo," == *",vless,"* ]]  && vlp=yes
        [[ ",$argo," == *",trojan,"* ]] && trp=yes
        vmag=yes
    fi
    # ws+tls+cdn 回源：独立 CDN inbound 标记（不复用 Argo inbound；不置 vmag）
    # ⚠️ 独立判断而非 case：case 第一个匹配即停，多协议组合会漏掉后面的
    ws_cdn="$(_normalize_ws_cdn "${ws_cdn:-}")"
    if [ -n "$ws_cdn" ]; then
        [[ ",$ws_cdn," == *",vmess,"* ]]  && ws_vmp=yes
        [[ ",$ws_cdn," == *",vless,"* ]]  && ws_vlp=yes
        [[ ",$ws_cdn," == *",trojan,"* ]] && ws_trp=yes
    fi
    export trp hyp vmp vlp vlr tup anyp socksp vmag ws_cdn ws_vmp ws_vlp ws_trp
    # 重新绑定端口变量（与文件顶部一致）
    # 注：vmpt/vlpt/trpt 已彻底废弃（不再读取），端口由脚本随机/复用落盘文件
    export port_vm_ws='' port_vl_ws='' port_tr='' port_hy2=${hypt:-''} \
           port_vlr=${vlrt:-''} port_tu=${tupt:-''} port_any=${anypt:-''} \
           port_socks5=${socks5pt:-''}
    # 交互模式端口确定后重新登记，让后续随机端口避开已选定的端口
    sb_take_known_ports
}

# 读取端口；空则返回空（表示随机生成）
# 用法：menu_ask_port <协议名> <默认值，空=随机> [结果变量名]
# ⚠️ 推荐传结果变量名：若用 $(menu_ask_port ...) 子壳调用，里面 rand_port/sb_take_port
#    的端口登记不会回写父进程，连续多次随机可能分配到重复端口。
menu_ask_port() {
    local _proto="$1" _def="$2" _outvar="${3:-}" _in="" _rp=""
    while true; do
        reading "  请输入 ${_proto} 监听端口 (回车=${_def:-随机}): " _in
        if [ -z "$_in" ]; then
            if [ -n "$_def" ]; then
                _rp="$_def"
                green "  ↳ ${_proto} 端口: ${_rp} (默认)" >&2
            else
                rand_port _rp
                green "  ↳ ${_proto} 端口: ${_rp} (随机)" >&2
            fi
            break
        fi
        if [[ "$_in" =~ ^[0-9]+$ ]] && _is_choice_int_in_range "$_in" 1 65535; then
            _rp="$((10#$_in))"
            green "  ↳ ${_proto} 端口: ${_rp}" >&2
            break
        fi
        red "  ❌ 端口无效 (1-65535)，请重新输入" >&2
    done
    echo "" >&2
    sb_take_port "$_rp"
    if [ -n "$_outvar" ]; then
        printf -v "$_outvar" '%s' "$_rp"
    else
        printf '%s\n' "$_rp"
    fi
    return 0
}

# 交互收集安装参数并设置环境变量
# 查询 out_ip 的地区（优先本地 .geo_out 缓存，未命中才查 ip-api.com 并写回缓存）
query_ip_region() {
    local _ip _json _region _rn _ci
    _ip="$(strip_ip_brackets_all "${1:-}")"
    [ -n "$_ip" ] || return 1
    _region="$(awk -F= -v ip="$_ip" '$1==ip{print $2}' "$GEO_OUT_FILE" 2>/dev/null | tail -n1)"
    [ -n "$_region" ] && { echo "$_region"; return 0; }
    # 优先 https；免费版 ip-api 可能仅支持 http，失败时回退
    _json="$(curl -s -m5 "https://ip-api.com/json/${_ip}?fields=status,country,regionName,city" 2>/dev/null)"
    case "$_json" in
        *'"status":"success"'*) : ;;
        *) _json="$(curl -s -m5 "http://ip-api.com/json/${_ip}?fields=status,country,regionName,city" 2>/dev/null)" ;;
    esac
    case "$_json" in
        *'"status":"success"'*)
            _region="$(printf '%s' "$_json" | sed -nE 's/.*"country":"([^"]*)".*/\1/p')"
            [ -z "$_region" ] && return 1
            _rn="$(printf '%s' "$_json" | sed -nE 's/.*"regionName":"([^"]*)".*/\1/p')"
            _ci="$(printf '%s' "$_json" | sed -nE 's/.*"city":"([^"]*)".*/\1/p')"
            [ -n "$_rn" ] && [ "$_rn" != "$_region" ] && _region="$_region $_rn"
            [ -n "$_ci" ] && [ "$_ci" != "$_rn" ] && _region="$_region $_ci"
            geo_set_out "$_ip" "$_region"
            echo "$_region"
            return 0
            ;;
    esac
    return 1
}

menu_collect_install() {
    local _ans _ch _sel _has_all _has_vmess _has_trojan
    export _INTERACTIVE_MODE=1  # 标记：走交互式菜单安装（供 ins() 区分，无交互时「安装参数」日志才打印）
    _SB_MENU_COLLECTED=0

    # 清掉上一次运行残留的协议勾选与菜单输入：这些变量是 export 的，同一次会话里取消安装/
    # 重进菜单时，上一轮的 ippz / out_ip / SNI / 账号密码 / 名称等会带着，导致回显与实际不一致
    unset vlrt hypt tupt anypt socks5pt \
        ippz out_ip direct_host uuid \
        hy_sni vl_sni vl_sni_pt tu_sni any_sni \
        socks5_username socks5_password socks5_wl_flag socks5_ips \
        name reality_private reality_public ARGO_DOMAIN ARGO_AUTH agn agk \
        argo_cf_host argo_cf_pt cdn_host cdn_pt \
        argo_vmess_cf_host argo_vmess_cf_pt argo_vless_cf_host argo_vless_cf_pt \
        argo_trojan_cf_host argo_trojan_cf_pt \
        ws_cdn_cf_host ws_cdn_sni ws_cdn_cf_pt \
        ws_cdn_vmess_cf_host ws_cdn_vmess_sni ws_cdn_vmess_cf_pt \
        ws_cdn_vless_cf_host ws_cdn_vless_sni ws_cdn_vless_cf_pt \
        ws_cdn_trojan_cf_host ws_cdn_trojan_sni ws_cdn_trojan_cf_pt 2> /dev/null
    # 菜单本次重新询问 subscribe / ws_cdn / nginx_pt：先清掉启动环境里的「显式指定」标记，
    # 后面按用户本次选择重新置位，否则 write2SingboxFolders 会保留旧文件而忽略菜单选择
    unset _SB_ENV_NGINX_PT _SB_ENV_ARGO_PT _SB_ENV_SUBSCRIBE _SB_ENV_WS_CDN _SB_HAS_WS_CDN \
        _SB_ENV_HY_SNI _SB_ENV_VL_SNI _SB_ENV_VL_SNI_PT _SB_ENV_TU_SNI _SB_ENV_ANY_SNI 2> /dev/null

    echo ""
    purple "===== 日志调试 ====="
    yellow "  仅用于安装时日志调试，默认关闭"
    reading "是否开启日志调试? [y/N]: " _ans
    if [ "$_ans" = "y" ] || [ "$_ans" = "Y" ]; then
        export DEBUG_FLAG="1"
        green "  ↳ 日志调试: 开启"
    else
        export DEBUG_FLAG="0"
        green "  ↳ 日志调试: 关闭 (默认)"
    fi

    purple "===== 基础设置 ====="
    reading "IP偏好 [4=仅IPv4 / 6=仅IPv6 / 回车=自动]: " _ans
    if [ "$_ans" = "4" ] || [ "$_ans" = "6" ]; then
        export ippz="$_ans"
        green "  ↳ IP偏好: 仅IPv${_ans}"
    else
        green "  ↳ IP偏好: 自动 (默认)"
    fi

    # 服务器 IP 确认：检测并回显（地区为全局预取缓存），若与预期不符可输入 out_ip
    echo ""
    purple "===== 服务器 IP 确认 ====="
    local _ipres _ipv4 _ipv6 _use_ip _use_label _v4dq _v6dq
    _ipres="$(check_ip_connectivity "${v46url:-https://icanhazip.com}")"
    _ipv4="$(printf '%s' "${_ipres%%|*}" | tr -d '\r\n')"
    _ipv6="$(printf '%s' "${_ipres##*|}" | tr -d '\r\n')"
    _v4dq="$(geo_get_ip "$_ipv4")"
    _v6dq="$(geo_get_ip "$_ipv6")"
    [ -z "$_v4dq" ] && _v4dq="未知"
    [ -z "$_v6dq" ] && _v6dq="未知"
    if [ "$ippz" = "6" ]; then
        green "  ↳ 检测到 IPv4: ${_ipv4:-无} (${_v4dq}) / IPv6: ${_ipv6:-无} (${_v6dq})"
        _use_ip="$_ipv6"; _use_label="ipv6"
    elif [ "$ippz" = "4" ]; then
        green "  ↳ 检测到 IPv4: ${_ipv4:-无} (${_v4dq}) / IPv6: ${_ipv6:-无} (${_v6dq})"
        _use_ip="$_ipv4"; _use_label="ipv4"
    else
        green "  ↳ 检测到 IPv4: ${_ipv4:-无} (${_v4dq}) / IPv6: ${_ipv6:-无} (${_v6dq})"
        if [ -n "$_ipv4" ]; then
            _use_ip="$_ipv4"; _use_label="ipv4"
        elif [ -n "$_ipv6" ]; then
            _use_ip="$_ipv6"; _use_label="ipv6"
        else
            _use_ip=""; _use_label=""
        fi
    fi
    if [ -n "$_use_ip" ]; then
        green "  ↳ 你将使用 ${_use_label}(${_use_ip}) 作为出口 IP"
        _ip_prompt="  请留空回车直接使用当前出口 IP (${_use_ip})；如需特殊 IP 作为出口，请输入 IP: "
    else
        yellow "  ↳ 未检测到可用出口 IP"
        _ip_prompt="  请手动输入出口 IP (回车=稍后自动检测): "
    fi
    while true; do
        reading "$_ip_prompt" _ans
        _ans="$(printf '%s' "$_ans" | tr -d ' \t\r\n')"
        if [ -z "$_ans" ]; then
            green "  ↳ 使用检测到的 IP: ${_use_ip}"
            break
        fi
        if ! is_valid_ip_strict "$_ans"; then
            red "  ❌ 出口 IP 格式非法（只接受合法 IPv4 / IPv6），请重新输入"
            continue
        fi
        export out_ip="$_ans"
        local _odq
        _odq="$(query_ip_region "$_ans" 2>/dev/null)"
        green "  ↳ 使用自定义 IP (out_ip): ${_ans} (${_odq:-未知})"
        break
    done

    # 直连协议对外域名 (direct_host)：专门掩盖IP 用，与 out_ip 互不干扰，可留空
    reading "  直连协议对外域名 direct_host（掩盖IP用，如 node.example.com；回车=留空）: " _ans
    if [ -n "$_ans" ]; then
        if is_valid_domain "$_ans"; then
            export direct_host="$_ans"
            local _dhq _va1 _va6 _dhq2
            # ip-api.com 支持直接传域名：服务端解析后返回地区
            _dhq="$(query_ip_region "$_ans" 2>/dev/null)"
            if [ -n "$_dhq" ]; then _dhq2=" (${_dhq})"; else _dhq2=" （地区: 未知）"; fi
            green "  ↳ 使用对外域名 (direct_host): ${_ans}${_dhq2} → 直连协议(hy2/tuic/vless/anytls/socks5)链接将用域名替换服务器 IP"
            if [ -z "$_dhq" ]; then
                yellow "    ⚠️ 该域名查不到地区：可能是乱写的/未注册域名，或 DNS 记录未生效，请核实后再继续（否则直连节点会连不上）"
            fi
            # 计算该域名应绑的 IP（真正要绑的地址）：out_ip 优先（真实出口），否则用检测到的 IP
            # IPv4 → A 记录，IPv6 → AAAA 记录（按 IP 类型自动算）；两类都有则两条都提示；DNS 记录里不带 []
            _va1=""; _va6=""
            if printf '%s' "${out_ip:-}" | tr -d '[]' | grep -qE '^([0-9]{1,3}\.){3}[0-9]{1,3}$'; then
                _va1="$(printf '%s' "$out_ip" | tr -d '[]')"
            elif [ -n "$_ipv4" ]; then
                _va1="$(printf '%s' "$_ipv4" | tr -d '[]')"
            fi
            if printf '%s' "${out_ip:-}" | tr -d '[]' | grep -q ':'; then
                _va6="$(printf '%s' "$out_ip" | tr -d '[]')"
            elif [ -n "$_ipv6" ]; then
                _va6="$(printf '%s' "$_ipv6" | tr -d '[]')"
            fi
            echo ""
            purple "  ⚠️ 记得去 Cloudflare DNS 给该域名添加解析记录（否则直连节点连不上）："
            if [ -n "$_va1" ]; then green "    A 记录:     ${_ans} → ${_va1}"; fi
            if [ -n "$_va6" ]; then green "    AAAA 记录:  ${_ans} → ${_va6}"; fi
            if [ -z "$_va1" ] && [ -z "$_va6" ]; then
                yellow "    （暂未检测到可绑定的出口 IP，请绑定到你当前出口 IP）"
            fi
            yellow "    ⛔ 小黄云(Proxy)务必关闭（灰云/DNS only）；开着则 UDP 直连(hy2/tuic)会失败"
            echo ""
        else
            yellow "  ↳ 输入无效，对外域名未设置（仅接受合法域名）"
        fi
    else
        yellow "  ↳ 对外域名 (direct_host): 未设置（直连链接将使用真实 IP）"
    fi

    while true; do
        reading "UUID (回车自动生成): " _ans
        if [ -z "$_ans" ]; then
            local _g
            _g="$(gen_uuid)"
            export uuid="$_g"
            green "  ↳ UUID: ${_g} (自动生成)"
            break
        fi
        if _uuid_is_valid "$_ans"; then
            export uuid="$_ans"
            green "  ↳ UUID: ${_ans}"
            break
        fi
        red "  ❌ UUID 非法（需为标准 UUID 或 32 位十六进制），请重新输入"
    done

    echo ""
    purple "===== 选择要安装的直连协议 (可多选，空格或逗号分隔) ====="
    green "  b) VLESS-Reality-Vision"
    green "  c) Hysteria2"
    green "  d) TUIC"
    green "  e) AnyTLS"
    local _ch_bad=""
    while true; do
        reading "输入选项 (回车默认=全部直连协议 b c d e): " _ch
        _ch="$(printf '%s' "$_ch" | tr ',' ' ' | tr '[:upper:]' '[:lower:]')"
        # 全空/纯空白 = 默认全选；只接受 b/c/d/e，避免隐藏字母（如 h）绕过下面的 Socks5 询问
        [ -z "${_ch//[[:space:]]/}" ] && { _ch="b c d e"; break; }
        _ch_bad=""
        for _sel in $_ch; do
            case "$_sel" in
                b|c|d|e) : ;;
                *) _ch_bad="$_ch_bad $_sel" ;;
            esac
        done
        if [ -n "$_ch_bad" ]; then
            red "  ❌ 无效选项:${_ch_bad}（只能填 b/c/d/e，如 'b c' 或直接回车全选）"
            continue
        fi
        break
    done
    # 去重：重复输入只算一次（如 b,b,c → b c），影响后续回显/启用标记/端口设置
    local _ch_uniq=""
    for _sel in $_ch; do
        case " $_ch_uniq " in
            *" $_sel "*) : ;;
            *) _ch_uniq="$_ch_uniq $_sel" ;;
        esac
    done
    _ch="${_ch_uniq# }"
    local _names=""
    for _sel in $_ch; do
        case "$_sel" in
            b) _names="$_names,VLESS" ;;
            c) _names="$_names,Hysteria2" ;;
            d) _names="$_names,TUIC" ;;
            e) _names="$_names,AnyTLS" ;;
        esac
    done
    _direct_n=0
    for _w in $_ch; do _direct_n=$((_direct_n+1)); done
    if [ "$_direct_n" -eq 1 ]; then _direct_sfx="单选，${_direct_n}个"; else _direct_sfx="已多选，${_direct_n}个"; fi
    green "  ↳ 直连协议: ${_ch} (${_names#,}，${_direct_sfx})"

    # Argo 隧道协议：多选或选零
    echo ""
    purple "===== 选择走 Argo Tunnel 隧道的协议 (可多选，回车=不选) ====="
    green "  f) Vmess-WS-TLS"
    green "  g) Trojan-WS-TLS"
    green "  v) Vless-WS-TLS"
    reading "输入要走 Argo 的协议 (可多选，用字母 f/g/v，回车=不选): " _ans
    _ans="$(printf '%s' "$_ans" | tr ',' ' ' | tr '[:upper:]' '[:lower:]')"
    _argo_list=""
    if [ -z "${_ans//[[:space:]]/}" ]; then
        _argo_list=""
    else
        for _ag in $_ans; do
            case "$_ag" in
                # 每次加入前去重：已选过的协议不再追加（如 f,f,v 只算一次）
                f) case ",$_argo_list," in *,vmess,*) : ;; *) _argo_list="$_argo_list,vmess" ;; esac ;;
                g) case ",$_argo_list," in *,trojan,*) : ;; *) _argo_list="$_argo_list,trojan" ;; esac ;;
                v) case ",$_argo_list," in *,vless,*) : ;; *) _argo_list="$_argo_list,vless" ;; esac ;;
                *) yellow "  ⚠️ 忽略未知选项: $_ag" ;;
            esac
        done
        _argo_list="${_argo_list#,}"
    fi
    if [ -n "$_argo_list" ]; then
        export argo="$_argo_list"
        _argo_n="$(_csv_count "$_argo_list")"
        if [ "$_argo_n" -eq 1 ]; then _argo_sfx="单选，${_argo_n}个"; else _argo_sfx="已多选，${_argo_n}个"; fi
        green "  ↳ Argo 协议: ${_argo_list} (${_argo_sfx})"
    else
        export argo=""
        green "  ↳ Argo 协议: 不选 (默认)"
    fi
    unset _ag _argo_list

    # Vmess/Vless/Trojan WS 走 CDN 回源（经 CDN 反代到 nginx，不使用 Argo）
    echo ""
    purple "===== Vmess/Vless/Trojan WS 走 CDN 回源 (ws_cdn, 可选) ====="
    yellow "  经你自己的 CDN/反代转发到服务器 nginx（回源端口 = 服务器 nginx_pt）"
    yellow "  可与 Argo 并存；支持每个协议用不同回源域名（Cloudflare origin rule 多个回源域名同 A 记录）"
    green "  i) Vmess-WS-CDN"
    green "  j) Vless-WS-CDN"
    green "  k) Trojan-WS-CDN"
    # 循环校验：只能填 i/j/k（可空格/逗号分隔多选），回车=不启用；非法输入则重新询问
    _ws_sel=""
    while true; do
        reading "输入要启用 CDN 回源的协议 (可多选，用字母 i/j/k，空格/逗号分隔，回车=不启用): " _ws_sel
        _ws_sel="$(printf '%s' "$_ws_sel" | tr ',' ' ' | tr '[:upper:]' '[:lower:]')"
        # 回车/全空格 = 不启用
        [ -z "${_ws_sel//[[:space:]]/}" ] && { _ws_sel=""; break; }
        # 校验每个 token 必须合法
        _ws_bad=""
        for _ws_p in $_ws_sel; do
            case "$_ws_p" in
                i|j|k) : ;;
                *) _ws_bad="$_ws_bad $_ws_p" ;;
            esac
        done
        if [ -n "$_ws_bad" ]; then
            red "  ❌ 无效选项:${_ws_bad}（只能填 i/j/k，如 'i k' 或 'k'）"
            continue
        fi
        break
    done
    if [ -n "$_ws_sel" ]; then
        _ws_list=""
        for _ws_p in $_ws_sel; do
            case "$_ws_p" in
                # 每次加入前去重：已选过的协议不再追加（如 j,j,k 只算一次）
                i) case ",$_ws_list," in *,vmess,*) : ;; *) _ws_list="$_ws_list,vmess" ;; esac ;;
                j) case ",$_ws_list," in *,vless,*) : ;; *) _ws_list="$_ws_list,vless" ;; esac ;;
                k) case ",$_ws_list," in *,trojan,*) : ;; *) _ws_list="$_ws_list,trojan" ;; esac ;;
            esac
        done
        _ws_list="${_ws_list#,}"
        if [ -n "$_ws_list" ]; then
            export ws_cdn="$_ws_list"
            _ws_n="$(_csv_count "$_ws_list")"
            if [ "$_ws_n" -eq 1 ]; then _ws_sfx="单选，${_ws_n}个"; else _ws_sfx="已多选，${_ws_n}个"; fi
            green "  ↳ WS-CDN 回源 启用: ${_ws_list}（${_ws_sfx}，回源端口 = nginx_pt，稍后订阅步骤可设置，默认 8080）"
            # 各协议的专属 CF 优选域名/SNI 在下方「Argo 隧道配置」之后、开启订阅之前另行填写
        fi
    else
        export ws_cdn=""
        green "  ↳ WS-CDN 回源: 不启用 (默认)"
    fi
    # 菜单选择也算「显式指定」：让 write2SingboxFolders 把本次开关落盘（空值=移除旧配置）
    _SB_ENV_WS_CDN=1

    # Socks5 协议：可要可不要
    echo ""
    purple "===== Socks5 协议 (可要可不要) ====="
    reading "是否安装 Socks5? [y/N] (回车默认=不要): " _ans
    case "$_ans" in
        y|Y)
            _ch="$_ch h"; green "  ↳ Socks5: 安装"
            reading "  Socks5 用户名 (回车=自动生成): " _ans
            if [ -n "$_ans" ]; then
                if printf '%s' "$_ans" | grep -qE '[[:space:]]'; then
                    yellow "  ⚠️ 用户名不能含空格，已改为自动生成"
                else
                    export socks5_username="$_ans"
                    green "  ↳ Socks5 用户名: ${_ans}"
                fi
            else
                green "  ↳ Socks5 用户名: 自动生成"
            fi
            reading_secret "  Socks5 密码 (回车=自动生成): " _ans
            if [ -n "$_ans" ]; then
                if printf '%s' "$_ans" | grep -qE '[[:space:]]'; then
                    yellow "  ⚠️ 密码不能含空格，已改为自动生成"
                else
                    export socks5_password="$_ans"
                    green "  ↳ Socks5 密码: 已设置（不回显）"
                fi
            else
                green "  ↳ Socks5 密码: 自动生成"
            fi
            reading "  Socks5 IP白名单? [y/N] (回车=不开启，所有IP均可访问): " _ans
            case "$_ans" in
                y|Y)
                    yellow "  多个 IP 用逗号分隔，支持 CIDR，如：1.2.3.4,5.6.7.0/24"
                    while true; do
                        reading "  允许访问 Socks5 的 IP: " _ans
                        _ans="$(printf '%s' "$_ans" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
                        if [ -z "$_ans" ]; then
                            yellow "  ↳ 未填写 IP，白名单不开启（所有IP均可访问）"
                            break
                        fi
                        local _wl_bad
                        _wl_bad="$(_socks5_invalid_ip_list "$_ans")"
                        if [ -n "$_wl_bad" ]; then
                            red "  ❌ 白名单 IP 格式非法：${_wl_bad}（支持 IPv4/IPv6 与 CIDR），请重新输入"
                            continue
                        fi
                        export socks5_wl_flag=true
                        export socks5_ips="$_ans"
                        green "  ↳ Socks5 白名单: 开启 (${socks5_ips})"
                        break
                    done
                    ;;
                *) green "  ↳ Socks5 白名单: 不开启（所有IP均可访问）" ;;
            esac
            ;;
        *) : ; green "  ↳ Socks5: 不安装 (默认)" ;;
    esac

    # 标记选中的协议（空值=随机端口，先只做启用标记）
    for _sel in $_ch; do
        case "$_sel" in
            b) export vlrt="" ;;
            c) export hypt="" ;;
            d) export tupt="" ;;
            e) export anypt="" ;;
            h) export socks5pt="" ;;
            *) yellow "  跳过未知选项: $_sel" ;;
        esac
    done

    menu_reload_proto_flags

    # 端口设置：全部随机 或 逐个定制
    echo ""
    purple "===== 直连协议端口设置 ====="
    green "  （仅 hy2/vless-Reality/tuic/anytls/socks5 直连协议；Argo 本地回源端口自动随机，CDN 端口在对应块设置）"
    green "  1) 全部随机生成"
    green "  2) 逐个自定义端口 (推荐)"
    reading "输入选择 (回车默认=2): " _ans
    if [ -z "$_ans" ] || [ "$_ans" = "2" ]; then
        green "  ↳ 端口: 逐个自定义 (默认)"
        # Argo 三协议本地回源端口不接受外部指定，一律随机；仅直连协议才询问端口
        [ -n "$vmag" ] && green "  ↳ Argo (vmess/trojan/vless) 本地回源端口：自动随机（不接受外部指定）"
        for _sel in vlr hyp tup anyp soc; do
            case "$_sel" in
                vlr)  [ -n "$vlr" ]  && { menu_ask_port "VLESS-Reality" "" vlrt; export vlrt; } ;;
                hyp)  [ -n "$hyp" ]  && { menu_ask_port "Hysteria2" "" hypt; export hypt; } ;;
                tup)  [ -n "$tup" ]  && { menu_ask_port "TUIC" "" tupt; export tupt; } ;;
                anyp) [ -n "$anyp" ] && { menu_ask_port "AnyTLS" "" anypt; export anypt; } ;;
                soc)  [ -n "$socksp" ] && { menu_ask_port "Socks5" "" socks5pt; export socks5pt; } ;;
            esac
        done
        [ -n "$vmag" ] && { menu_ask_port "Argo" 8001 argo_pt; export argo_pt; _SB_ENV_ARGO_PT=1; }
    else
        green "  ↳ 端口: 全部随机生成"
        # Argo 三协议本地回源端口不接受外部指定，一律随机；仅直连协议走随机
        [ -n "$vmag" ] && green "  ↳ Argo (vmess/trojan/vless) 本地回源端口：自动随机（不接受外部指定）"
        [ -n "$vlr" ] && { rand_port vlrt; export vlrt; green "  ↳ VLESS-Reality 端口: ${vlrt} (随机)"; }
        [ -n "$hyp" ] && { rand_port hypt; export hypt; green "  ↳ Hysteria2 端口: ${hypt} (随机)"; }
        [ -n "$tup" ] && { rand_port tupt; export tupt; green "  ↳ TUIC 端口: ${tupt} (随机)"; }
        [ -n "$anyp" ] && { rand_port anypt; export anypt; green "  ↳ AnyTLS 端口: ${anypt} (随机)"; }
        [ -n "$socksp" ] && { rand_port socks5pt; export socks5pt; green "  ↳ Socks5 端口: ${socks5pt} (随机)"; }
        [ -n "$vmag" ] && { rand_port argo_pt; export argo_pt; _SB_ENV_ARGO_PT=1; green "  ↳ Argo 端口: ${argo_pt} (随机)"; }
    fi

    menu_reload_proto_flags

    # SNI 值设定：直连协议伪装 SNI 的设置（Argo 优选域名/端口在专属的「Argo 隧道 · CF 优选域名/端口设置」中设置）
    echo ""
    purple "===== 直连协议伪装SNI 设置 ====="
    green "  1) 全部使用默认值(偷懒就用默认)"
    green "     默认值：Hysteria2 伪装域名=www.nazhumi.com, VLESS 伪装域名=www.nazhumi.com,"
    green "             VLESS 伪装端口=443, TUIC 伪装域名=www.nazhumi.com, AnyTLS 伪装域名=www.nazhumi.com"
    green "  2) 逐个展开单独设置（可自定义，推荐）"
    reading "输入选择 (回车默认=1): " _ans
    if [ "$_ans" = "2" ]; then
        green "  ↳ SNI: 逐个设置"
        while true; do
            reading "  Hysteria2 伪装域名 (默认=www.nazhumi.com): " _ans
            [ -z "$_ans" ] && break
            is_valid_domain "$_ans" && { export hy_sni="$_ans"; break; }
            red "  ❌ 伪装域名必须是合法域名（不能含空格/非法字符），请重新输入"
        done
        green "  ↳ Hysteria2 伪装域名: ${hy_sni:-www.nazhumi.com}"
        while true; do
            reading "  VLESS 伪装域名 (默认=www.nazhumi.com): " _ans
            [ -z "$_ans" ] && break
            is_valid_domain "$_ans" && { export vl_sni="$_ans"; break; }
            red "  ❌ 伪装域名必须是合法域名（不能含空格/非法字符），请重新输入"
        done
        green "  ↳ VLESS 伪装域名: ${vl_sni:-www.nazhumi.com}"
        while true; do
            reading "  VLESS 伪装端口 (默认=443): " _ans
            if [ -z "$_ans" ]; then
                export vl_sni_pt="443"
                break
            fi
            if _is_choice_int_in_range "$_ans" 1 65535; then
                export vl_sni_pt="$((10#$_ans))"
                break
            fi
            red "  ❌ 端口无效 (1-65535)，请重新输入（回车=443）"
        done
        green "  ↳ VLESS 伪装端口: ${vl_sni_pt:-443}"
        while true; do
            reading "  TUIC 伪装域名 (默认=www.nazhumi.com): " _ans
            [ -z "$_ans" ] && break
            is_valid_domain "$_ans" && { export tu_sni="$_ans"; break; }
            red "  ❌ 伪装域名必须是合法域名（不能含空格/非法字符），请重新输入"
        done
        green "  ↳ TUIC 伪装域名: ${tu_sni:-www.nazhumi.com}"
        while true; do
            reading "  AnyTLS 伪装域名 (默认=www.nazhumi.com): " _ans
            [ -z "$_ans" ] && break
            is_valid_domain "$_ans" && { export any_sni="$_ans"; break; }
            red "  ❌ 伪装域名必须是合法域名（不能含空格/非法字符），请重新输入"
        done
        green "  ↳ AnyTLS 伪装域名: ${any_sni:-www.nazhumi.com}"
    else
        green "  ↳ SNI: 全部使用默认值"
        green "  ↳ Hysteria2 伪装域名=${hy_sni:-www.nazhumi.com}, VLESS 伪装域名=${vl_sni:-www.nazhumi.com},"
        green "  ↳ VLESS 伪装端口=${vl_sni_pt:-443}, TUIC 伪装域名=${tu_sni:-www.nazhumi.com},"
        green "  ↳ AnyTLS 伪装域名=${any_sni:-www.nazhumi.com}"
    fi
    # 菜单本次选择视为显式值：写回落盘（也避免回显与落盘不一致）
    export hy_sni="${hy_sni:-www.nazhumi.com}"
    export vl_sni="${vl_sni:-www.nazhumi.com}"
    export vl_sni_pt="${vl_sni_pt:-443}"
    export tu_sni="${tu_sni:-www.nazhumi.com}"
    export any_sni="${any_sni:-www.nazhumi.com}"
    _SB_ENV_HY_SNI="$hy_sni"
    _SB_ENV_VL_SNI="$vl_sni"
    _SB_ENV_VL_SNI_PT="$vl_sni_pt"
    _SB_ENV_TU_SNI="$tu_sni"
    _SB_ENV_ANY_SNI="$any_sni"

    # Argo 隧道配置（argo 已在“选择 Argo 隧道协议”处设置，这里直接使用）
    if [ -n "$argo" ]; then
        echo ""
        purple "===== Argo 隧道配置 ====="
        purple "选择 Argo 隧道类型:"
        green "  1) 临时隧道 (trycloudflare 免费域名)"
        green "  2) 固定隧道 (需要自己的域名 + Token/JSON)"
        reading "输入编号 (回车默认=2): " _ans
        if [ "$_ans" = "1" ]; then
            green "  ↳ Argo 隧道: 临时隧道"
            # 选临时隧道就丢掉可能来自环境变量/上一次会话的固定隧道凭据
            unset ARGO_DOMAIN ARGO_AUTH agn agk
        else
            green "  ↳ Argo 隧道: 固定隧道 (默认)"
            while true; do
                reading "  请输入 Argo 域名（必填，如 cdn.example.com）: " _ans
                if is_valid_domain "$_ans"; then
                    export ARGO_DOMAIN="$_ans"
                    break
                fi
                red "  ❌ 域名非法或为空（只能含字母/数字/'-'/'.'），请重新输入"
            done
            green "  ↳ Argo 域名: ${ARGO_DOMAIN}"
            while true; do
                reading_secret "  请输入 Argo Token 或粘贴 JSON 凭据（必填，粘贴后回车）: " _ans
                if [ -n "$_ans" ]; then
                    export ARGO_AUTH="$_ans"
                    break
                fi
                red "  ❌ Token/JSON 不能为空，请重新输入"
            done
            green "  ↳ Argo Token/JSON: 已设置"
        fi

        # Argo 多协议：CF 优选域名/端口填写（统一设置或分开设置；与 ws_cdn 一致）
        echo ""
        purple "===== Argo 隧道 · CF 优选域名/端口设置 ====="
        green "  CDN 域名填写方式：1) 统一（所有已选 Argo 协议共用同一个 CF 优选域名/端口）  2) 分开（各协议独立填写）"
        reading "  选择 (回车=1 统一): " _argo_mode2
        if [ "$_argo_mode2" = "2" ]; then
            green "     提示：各协议专属 CF 优选域名/端口如相同，只需填第一个，后面回车=沿用上一个。"
            local _prev_ah="" _prev_ap=""
            for _agp in $(argo_proto_list | tr ',' ' '); do
                [ -n "$_agp" ] || continue
                while true; do
                    if [ -n "$_prev_ah" ]; then
                        reading "  ${_agp}-Argo 专属 CF 优选域名/IP (回车=沿用 ${_prev_ah}): " _agah
                    else
                        reading "  ${_agp}-Argo 专属 CF 优选域名/IP (回车=默认 saas.sin.fan): " _agah
                    fi
                    [ -z "$_agah" ] && break
                    _agah="$(strip_ip_brackets_all "$_agah")"
                    is_valid_host_or_ip "$_agah" && break
                    red "  ❌ 必须是合法域名或 IPv4/IPv6，请重新输入（回车=沿用/默认）"
                done
                if [ -n "$_agah" ]; then
                    printf -v "argo_${_agp}_cf_host" '%s' "$_agah"
                elif [ -n "$_prev_ah" ]; then
                    printf -v "argo_${_agp}_cf_host" '%s' "$_prev_ah"
                fi
                # 记住上一个生效值（含默认 saas.sin.fan）：下一个协议提示"回车=沿用 …"
                _prev_ah="${_agah:-${_prev_ah:-saas.sin.fan}}"
                if [ -n "$_prev_ap" ]; then
                    reading "  ${_agp}-Argo 专属 CF 优选端口 (回车=沿用 ${_prev_ap}；仅限 ${HTTPS_CDN_PORTS_TEXT}): " _agap
                else
                    reading "  ${_agp}-Argo 专属 CF 优选端口 (回车=443；仅限 ${HTTPS_CDN_PORTS_TEXT}): " _agap
                fi
                if [ -z "$_agap" ] && [ -n "$_prev_ap" ]; then
                    _agap="$_prev_ap"
                fi
                if [ -n "$_agap" ]; then
                    if is_https_cdn_port "$_agap"; then
                        printf -v "argo_${_agp}_cf_pt" '%s' "$_agap"; _prev_ap="$_agap"
                    else
                        red "  ❌ 仅限 HTTPS 系端口 (${HTTPS_CDN_PORTS_TEXT})，忽略 ${_agap}"
                        _agap=""
                    fi
                fi
                # 记住上一个生效值（含默认 443）：下一个协议提示"回车=沿用 …"
                _prev_ap="${_agap:-${_prev_ap:-443}}"
                # 回显：展示本协议最终生效的 CF 优选域名/端口（含默认/沿用值）
                green "  ↳ ${_agp}-Argo CF 优选域名: ${_agah:-${_prev_ah:-saas.sin.fan}}"
                green "  ↳ ${_agp}-Argo CF 优选端口: ${_prev_ap:-443}"
            done
        else
            _ah_sh=""
            while true; do
                reading "  Argo 共享 CF 优选域名 argo_cf_host (回车=默认 saas.sin.fan): " _ah_sh
                [ -z "$_ah_sh" ] && break
                _ah_sh="$(strip_ip_brackets_all "$_ah_sh")"
                if is_valid_host_or_ip "$_ah_sh"; then
                    export argo_cf_host="$_ah_sh"
                    break
                fi
                red "  ❌ 必须是合法域名或 IPv4/IPv6，请重新输入（回车=默认 saas.sin.fan）"
            done
            green "  ↳ Argo 共享 CF 优选域名: ${argo_cf_host:-saas.sin.fan}"
            _ap_sh=""
            while true; do
                reading "  Argo 共享 CF 优选端口 argo_cf_pt (回车=443): " _ap_sh
                if [ -z "$_ap_sh" ]; then
                    export argo_cf_pt="443"
                    break
                fi
                if is_https_cdn_port "$_ap_sh"; then
                    export argo_cf_pt="$_ap_sh"
                    break
                fi
                red "  ❌ 仅限 HTTPS 系端口 (${HTTPS_CDN_PORTS_TEXT})，请重新输入（回车=443）"
            done
            green "  ↳ Argo 共享 CF 优选端口: ${argo_cf_pt:-443}"
        fi
        unset _prev_ah _prev_ap _agah _agap _ah_sh _ap_sh
    fi

    # WS-CDN 回源：填写域名（统一设置或分开设置）
    if [ -n "$ws_cdn" ]; then
        echo ""
        purple "===== WS-CDN 回源 · 域名设置 ====="
        green "  CDN 域名填写方式：1) 统一（所有选中协议共用同一个 CF 优选域名/回源域名）  2) 分开（各协议独立填写）"
        reading "  选择 (回车=1 统一): " _ws_mode
        if [ "$_ws_mode" = "2" ]; then
            # ---- 分开设置：逐协议填写专属 CF 优选域名/端口/SNI（相同回车沿用上一个） ----
            green "     提示：三个协议的专属 CF 优选域名/端口/SNI 若相同，只需填第一个，后面回车=沿用上一个。"
            local _prev_host="" _prev_sni="" _prev_port=""
            for _ws_p in $(printf '%s' "$ws_cdn" | tr ',' ' '); do
                local _wn
                case "$_ws_p" in
                    vmess)  _wn="Vmess" ;;
                    vless)  _wn="Vless" ;;
                    trojan) _wn="Trojan" ;;
                esac
                echo ""
                green "  ── ${_wn}-WS-CDN ──"
                green "     默认值：CDN 优选域名=saas.sin.fan, CDN 端口=443(仅限 HTTPS 系端口 ${HTTPS_CDN_PORTS_TEXT})"
                while true; do
                    if [ -n "$_prev_host" ]; then
                        reading "  ${_wn}-WS-CDN 专属 CF 优选域名/IP (回车=沿用 ${_prev_host}): " _wh
                    else
                        reading "  ${_wn}-WS-CDN 专属 CF 优选域名/IP (回车=用默认 saas.sin.fan): " _wh
                    fi
                    [ -z "$_wh" ] && break
                    _wh="$(strip_ip_brackets_all "$_wh")"
                    is_valid_host_or_ip "$_wh" && break
                    red "  ❌ 必须是合法域名或 IPv4/IPv6，请重新输入（回车=沿用/默认）"
                done
                if [ -n "$_wh" ]; then
                    printf -v "ws_cdn_${_ws_p}_cf_host" '%s' "$_wh"
                elif [ -n "$_prev_host" ]; then
                    printf -v "ws_cdn_${_ws_p}_cf_host" '%s' "$_prev_host"
                fi
                # 记住上一个生效值（含默认 saas.sin.fan）：下一个协议提示"回车=沿用 …"
                _prev_host="${_wh:-${_prev_host:-saas.sin.fan}}"
                _wspt=""
                while true; do
                    if [ -n "$_prev_port" ]; then
                        reading "  ${_wn}-WS-CDN 专属 CDN 端口 (回车=沿用 ${_prev_port}；仅限 ${HTTPS_CDN_PORTS_TEXT}): " _wspt
                    else
                        reading "  ${_wn}-WS-CDN 专属 CDN 端口 (回车=443；仅限 ${HTTPS_CDN_PORTS_TEXT}): " _wspt
                    fi
                    if [ -z "$_wspt" ]; then
                        _wspt="${_prev_port:-443}"
                        break
                    fi
                    if is_https_cdn_port "$_wspt"; then
                        break
                    fi
                    red "  ❌ 仅限 HTTPS 系端口 (${HTTPS_CDN_PORTS_TEXT})，请重新输入（回车=443 或沿用上一协议）"
                done
                printf -v "ws_cdn_${_ws_p}_cf_pt" '%s' "$_wspt"
                _prev_port="$_wspt"
                _wsn=""
                while true; do
                    if [ -n "$_prev_sni" ]; then
                        reading "  ${_wn}-WS-CDN 专属回源域名 SNI (回车=沿用 ${_prev_sni}；或输入): " _wsn
                    else
                        reading "  ${_wn}-WS-CDN 专属回源域名 SNI (必填，真实域名，如 ${_ws_p}.example.com): " _wsn
                    fi
                    if [ -z "$_wsn" ] && [ -n "$_prev_sni" ]; then
                        _wsn="$_prev_sni"
                        break
                    fi
                    if [ -z "$_wsn" ]; then
                        red "  ❌ SNI 必填，不能留空"
                        continue
                    fi
                    if ! is_valid_domain "$_wsn"; then
                        red "  ❌ SNI 非法：不能是 IP，需为真实回源域名（如 ${_ws_p}.example.com）"
                        continue
                    fi
                    break
                done
                printf -v "ws_cdn_${_ws_p}_sni" '%s' "$_wsn"
                _prev_sni="$_wsn"
                # 回显：本协议最终生效值（含默认/沿用）
                green "  ↳ ${_wn}-WS-CDN CF 优选域名: ${_wh:-${_prev_host:-saas.sin.fan}}"
                green "  ↳ ${_wn}-WS-CDN CDN 端口: ${_wspt:-443}"
                green "  ↳ ${_wn}-WS-CDN SNI: ${_wsn}"
            done
        else
            # ---- 统一设置：只填一次共享参数 ----
            green "     默认值：CDN 优选域名=saas.sin.fan, CDN 端口=443(仅限 HTTPS 系端口 ${HTTPS_CDN_PORTS_TEXT})"
            while true; do
                reading "  共享 CF 优选域名 ws_cdn_cf_host (回车=默认 saas.sin.fan): " _uch
                [ -z "$_uch" ] && break
                _uch="$(strip_ip_brackets_all "$_uch")"
                if is_valid_host_or_ip "$_uch"; then
                    export ws_cdn_cf_host="$_uch"
                    break
                fi
                red "  ❌ 必须是合法域名或 IPv4/IPv6，请重新输入（回车=默认 saas.sin.fan）"
            done
            green "  ↳ WS-CDN 共享 CF 优选域名: ${ws_cdn_cf_host:-saas.sin.fan}"
            local _usn=""
            while true; do
                reading "  共享回源域名 SNI ws_cdn_sni（真实域名，必填）: " _usn
                if [ -z "$_usn" ]; then red "  ❌ SNI 必填，不能留空"; continue; fi
                if ! is_valid_domain "$_usn"; then red "  ❌ SNI 非法：不能是 IP，需为真实回源域名"; continue; fi
                break
            done
            export ws_cdn_sni="$_usn"
            green "  ↳ WS-CDN 共享 SNI: ${ws_cdn_sni}"
            _ucp=""
            while true; do
                reading "  共享 CDN 端口 ws_cdn_cf_pt (回车=443): " _ucp
                if [ -z "$_ucp" ]; then
                    export ws_cdn_cf_pt="443"
                    break
                fi
                if is_https_cdn_port "$_ucp"; then
                    export ws_cdn_cf_pt="$_ucp"
                    break
                fi
                red "  ❌ 仅限 HTTPS 系端口 (${HTTPS_CDN_PORTS_TEXT})，请重新输入（回车=443）"
            done
            green "  ↳ WS-CDN 共享 CDN 端口: ${ws_cdn_cf_pt:-443}"
        fi
    fi
    # 订阅
    echo ""
    reading "是否开启节点订阅 [y/N]: " _ans
    _SB_ENV_SUBSCRIBE=1
    if [ "$_ans" = "y" ] || [ "$_ans" = "Y" ]; then
        export subscribe=true
        green "  ↳ 订阅: 开启"
        menu_ask_port "订阅 (Nginx)" "$NGINX_DEFAULT_PORT" nginx_pt
        export nginx_pt
        _SB_ENV_NGINX_PT=1
        green "  ↳ 订阅端口: ${nginx_pt}"
        # 订阅地址域名：由脚本按预定规则自动计算（固定 Argo → WS-CDN 回源域名 → 临时 Argo → http://IP）；
        # 不在此询问用户，安装完成后基于自动判定的域名回显订阅地址

    else
        export subscribe="false"
        green "  ↳ 订阅: 不开启 (默认)"
    fi

    # 订阅没开、但启用了 Argo / WS-CDN 回源时，回源同样要经过 nginx：
    # 不能再静默用 8080（否则装完发现 nginx 监听在 8080，还得去开一次订阅才能改）
    if [ "${subscribe:-}" != "true" ] && { [ -n "$ws_cdn" ] || need_argo; }; then
        echo ""
        purple "===== 回源 Nginx 端口 ====="
        yellow "  未开启订阅，但 Argo / WS-CDN 回源仍需 nginx 反代"
        menu_ask_port "回源 Nginx" "$NGINX_DEFAULT_PORT" nginx_pt
        export nginx_pt
        _SB_ENV_NGINX_PT=1
        green "  ↳ Nginx 回源端口: ${nginx_pt}"
    fi

    # VLESS 才询问 reality_private
    if [ -n "$vlr" ]; then
        echo ""
        reading_secret "reality_private (回车=自动生成): " _ans
        if [ -n "$_ans" ]; then
            export reality_private="$_ans"
            green "  ↳ reality_private: 已输入（不回显，可用 sb list key 查看）"
        else
            local _rp
            _rp="$(gen_reality_private)"
            if [ -n "$_rp" ]; then
                export reality_private="$_rp"
                green "  ↳ reality_private: ${_rp} (自动生成)"
            else
                green "  ↳ reality_private: 自动生成 (默认)"
            fi
        fi
    fi

    # 节点名称前缀（最后询问）
    echo ""
    reading "节点名称前缀 (回车跳过): " _ans
    if [ -n "$_ans" ]; then
        export name="$_ans"
        green "  ↳ 节点名称前缀: ${_ans}"
    else
        green "  ↳ 节点名称前缀: 跳过 (默认)"
    fi
    # 标记菜单已完整收集本轮参数（取消安装时清回 0，避免误清空已有安装命令记录）
    _SB_MENU_COLLECTED=1
}

menu_show_selection() {
    local _ws_list
    _ws_list="${ws_cdn:-}"
    green "  ========== 将安装的协议 =========="
    [ -n "$vlr" ]    && green "    - VLESS-Reality-Vision"
    [ -n "$hyp" ]    && green "    - Hysteria2"
    [ -n "$tup" ]    && green "    - TUIC"
    [ -n "$anyp" ]   && green "    - AnyTLS"
    [ -n "$socksp" ] && green "    - Socks5"
    # Argo 场景（vmp/vlp/trp 由 argo 置位）与 WS-CDN 场景分开标注，各自单独一行，更直观
    [ -n "$vmp" ] && green "    - Vmess-WS-TLS (Argo)"
    [ -n "$vlp" ] && green "    - Vless-WS-TLS (Argo)"
    [ -n "$trp" ] && green "    - Trojan-WS-TLS (Argo)"
    # WS-CDN 回源协议逐个单独列出（可与 Argo 并存，两个都启用时各占一行）
    if [ -n "$_ws_list" ]; then
        case ",$_ws_list," in
            *,vmess,*) green "    - Vmess-WS-CDN (回源)" ;;
        esac
        case ",$_ws_list," in
            *,vless,*) green "    - Vless-WS-CDN (回源)" ;;
        esac
        case ",$_ws_list," in
            *,trojan,*) green "    - Trojan-WS-CDN (回源)" ;;
        esac
    fi
    echo ""
}

interactive_install() {
    local _ans
    # 已安装（进程在跑 / 有二进制 / 有配置）时禁止重复安装
    if pgrep -f "$SINGBOX_FOLDER_PATH/sing-box" > /dev/null 2>&1 \
       || [ -x "$SINGBOX_FOLDER_PATH/sing-box" ] \
       || [ -s "$SINGBOX_FOLDER_PATH/sb.json" ]; then
        red "⚠️ 已检测到 Sing-box 已安装，不能重复安装！"
        yellow "如需重新部署请使用一级菜单中的「覆盖式安装/重置」"
        sleep 2
        return
    fi
    _sb_menu_env_snapshot
    while true; do
        clear
        green "========== [1] 交互式安装 Sing-box =========="
        menu_collect_install
        if ! any_proto_enabled; then
            red "❌ 未选择任何协议，请重新选择。"
            sleep 2
            continue
        fi
        menu_show_selection
        reading "设置完毕，即将生成配置并部署服务，确认继续? [Y/n]: " _ans
        if [ -z "$_ans" ] || [ "$_ans" = "y" ] || [ "$_ans" = "Y" ]; then
            break
        else
            red "已取消安装。"
            _SB_MENU_COLLECTED=0
            _sb_menu_env_restore
            sleep 1
            return
        fi
    done

    check_port_conflicts_or_exit authoritative
    _SB_INSTALL_CMD="ins"
    _install_menu_flow() {
        install_step || return 1
        green "✅ 安装完成！"
        sleep 2
    }
    run_install_logged "菜单[1] 交互式安装" _install_menu_flow
}

interactive_reinstall() {
    local _ans
    _sb_menu_env_snapshot
    while true; do
        clear
        green "========== [2] 覆盖式安装 (重置) =========="
        yellow "将清理现有配置后重新安装，需要至少启用一个协议。"
        menu_collect_install
        if ! any_proto_enabled; then
            red "❌ 未选择任何协议，请重新选择。"
            sleep 2
            continue
        fi
        menu_show_selection
        reading "设置完毕，即将生成配置并部署服务，确认继续? [Y/n]: " _ans
        if [ -z "$_ans" ] || [ "$_ans" = "y" ] || [ "$_ans" = "Y" ]; then
            break
        else
            red "已取消。"
            _SB_MENU_COLLECTED=0
            _sb_menu_env_restore
            sleep 1
            return
        fi
    done

    check_port_conflicts_or_exit authoritative
    _SB_INSTALL_CMD="rep"
    _reinstall_menu_flow() {
        cleandel || return 1
        install_step || return 1
        green "✅ 覆盖式安装完成！"
        sleep 2
    }
    run_install_logged "菜单[2] 覆盖式安装(重置)（含卸载清理）" _reinstall_menu_flow
}

# ========== 服务管理（重启/更新内核/Nginx/状态） ==========
interactive_nginx_menu() {
    local _ch
    while true; do
        clear
        green "========= [3][3] Nginx 管理 ========="
        nginx_status
        echo ""
        green "  1) 启动 Nginx"
        green "  2) 停止 Nginx"
        green "  3) 重启 Nginx"
        purple "  0) 返回上级菜单"
        reading "请输入选择: " _ch
        case "$_ch" in
            0) return ;;
            1) if nginx_start; then green "✅ Nginx 已启动"; else red "❌ Nginx 启动失败（详见上方提示/日志）"; fi; menu_pause ;;
            2) if nginx_stop; then green "✅ Nginx 已停止"; else red "❌ Nginx 停止失败（详见上方提示/日志）"; fi; menu_pause ;;
            3) if nginx_restart; then green "✅ Nginx 已重启"; else red "❌ Nginx 重启失败（详见上方提示/日志）"; fi; menu_pause ;;
            *) yellow "无效选项"; sleep 1 ;;
        esac
    done
}

interactive_service_menu() {
    local _ch
    while true; do
        clear
        green "========= [3] 服务管理 ========="
        echo ""
        green "  1) 重启服务 (sing-box + Argo)"
        green "  2) 更新内核 (ups)"
        green "  3) Nginx 管理"
        purple "  0) 返回主菜单"
        reading "请输入选择: " _ch
        case "$_ch" in
            0) return ;;
            1) if sbrestart && argorestart; then green "✅ 重启完成"; else red "❌ 重启失败（详见上方提示/日志）"; fi; sleep 2; menu_pause ;;
            2) if update_singbox && sbrestart; then green "✅ 内核更新完成"; else red "❌ 内核更新失败（详见上方提示/日志）"; fi; menu_pause ;;
            3) interactive_nginx_menu ;;
            *) yellow "无效选项"; sleep 1 ;;
        esac
    done
}

interactive_sub_menu() {
    local _ch
    while true; do
        clear
        green "========= [9] 订阅管理 ========="
        update_subscription_file
        echo ""
        if is_true "$(get_subscribe_flag)"; then
            green "📌 节点订阅地址: $(show_sub_url)"
        else
            yellow "订阅未开启。"
        fi
        echo ""
        green "  1) 重新生成订阅文件"
        purple "  0) 返回主菜单"
        reading "请输入选择: " _ch
        case "$_ch" in
            0) return ;;
            1) regenerate_links_and_sub; menu_pause ;;
            *) yellow "无效选项"; sleep 1 ;;
        esac
    done
}

# ================== 节点配置修改（node） ==================

# 读取端口文件值（存在则输出，否则空）
read_port_file() { [ -s "$SINGBOX_FOLDER_PATH/$1" ] && cat "$SINGBOX_FOLDER_PATH/$1"; }

# 校验 1-65535 端口（menu_ask_port 等共用）
_is_choice_int_in_range() {
    local _v="${1:-}" _lo="${2:-1}" _hi="${3:-1}"
    case "$_v" in '' | *[!0-9]*) return 1 ;; esac
    [ "${#_v}" -le 5 ] || return 1
    _v=$((10#$_v))
    [ "$_v" -ge "$_lo" ] && [ "$_v" -le "$_hi" ]
}

is_valid_port() {
    local p="${1:-}"
    [[ "$p" =~ ^[0-9]{1,5}$ ]] || return 1
    p=$((10#$p))
    [ "$p" -ge 1 ] && [ "$p" -le 65535 ]
}

# 端口是否被 sing-box 入站或 Argo 本地回源占用（供订阅端口/菜单改端口前查重）
_sb_port_used_by_protocol() {
    local _p="$1" _f _v
    case "$_p" in '' | *[!0-9]*) return 1 ;; esac
    _p=$((10#$_p))
    for _f in "$SINGBOX_FOLDER_PATH"/port_* "$SINGBOX_FOLDER_PATH/argoport"; do
        [ -s "$_f" ] || continue
        case "$_f" in
            */port_vmess_ws_cdn)  ws_cdn_proto_enabled vmess  || continue ;;
            */port_vless_ws_cdn)  ws_cdn_proto_enabled vless  || continue ;;
            */port_trojan_ws_cdn) ws_cdn_proto_enabled trojan || continue ;;
        esac
        _v="$(tr -d '\r\n' < "$_f" 2> /dev/null)"
        _ports_equal "$_v" "$_p" && return 0
    done
    if [ -s "$SINGBOX_FOLDER_PATH/sb.json" ] && command -v jq > /dev/null 2>&1; then
        jq -e --arg p "$_p" 'any(.inbounds[]?; (.listen_port // 0) == ($p | tonumber))' \
            "$SINGBOX_FOLDER_PATH/sb.json" > /dev/null 2>&1 && return 0
    fi
    return 1
}

# 询问新端口：留空回车 = 随机（结果写入全局 NEW_PORT，避免 prompt 污染 stdout）
ask_new_port() {
    local _proto="$1" _in
    reading "请输入新的 ${_proto} 端口 (留空回车=随机): " _in
    if [ -z "$_in" ]; then
        rand_port _in
        green "  ↳ ${_proto} 端口: ${_in} (随机)"
    elif is_valid_port "$_in"; then
        _in=$((10#$_in))
        green "  ↳ ${_proto} 端口: ${_in}"
    else
        red "❌ 端口无效 (1-65535)"; return 1
    fi
    NEW_PORT="$_in"
}

# 更新 sb.json 中指定 tag 的 inbound 监听端口
update_inbound_port() {
    local _tag="$1" _port="$2" _tmp="$SINGBOX_FOLDER_PATH/.sb.tmp.$$"
    # 必须确认存在匹配 tag 的 inbound：jq 对空选择仍返回 0，会把“没改到”误报成成功
    if ! sbj_jq_write "$_tmp" --arg tag "$_tag" --argjson p "$_port" '
        if any(.inbounds[]?; .tag == $tag) then
            (.inbounds[]? | select(.tag == $tag)) .listen_port = $p
        else
            error("inbound tag not found: " + $tag)
        end
    ' "$SINGBOX_FOLDER_PATH/sb.json" 2> /dev/null \
        || ! sbj_save "$_tmp"; then
        rm -f "$_tmp" 2> /dev/null
        return 1
    fi
    return 0
}

# 刷新 nginx 配置并重启（trojan/vmess/argo 端口变更时需要）
regen_nginx_and_restart() {
    # 端口以落盘文件为准，避免菜单操作把订阅端口/Argo 端口改回默认值
    export nginx_pt="$(_eff_nginx_pt)"
    export argo_pt="$(_eff_argo_pt)"
    # 按当前真实需求（订阅 / Argo / CDN 回源）统一处理：需要则重配并重载，
    # 不再需要则停止沙箱 Nginx、清理旧订阅入口并取消自启（不能只 setup+restart 让它空跑）
    ensure_nginx_if_needed
}

# 端口修改子菜单
edit_ports_menu() {
    local _sel _port _is_port _desc _tag _need_nginx _need_argo _conflict _chk_file _chk_val _old_port=""
    while true; do
        clear
        green "========= [4][1] 节点配置修改 → 端口修改 ========="
        echo ""
        green "  1) Trojan-WS (Argo) 端口"
        yellow "       当前: $(read_port_file port_tr)"
        green "  2) Vmess-WS (Argo) 端口"
        yellow "       当前: $(read_port_file port_vm_ws)"
        green "  3) Vless-WS (Argo) 端口"
        yellow "       当前: $(read_port_file port_vl_ws)"
        green "  4) VLESS-Reality 端口"
        yellow "       当前: $(read_port_file port_vlr)"
        green "  5) Hysteria2 端口"
        yellow "       当前: $(read_port_file port_hy2)"
        green "  6) TUIC 端口"
        yellow "       当前: $(read_port_file port_tu)"
        green "  7) AnyTLS 端口"
        yellow "       当前: $(read_port_file port_any)"
        green "  8) Argo 端口"
        yellow "       当前: $(read_port_file argoport)"
        green "  9) Socks5 端口"
        yellow "       当前: $(read_port_file port_socks5)"
        purple "  0) 返回上级菜单"
        echo ""
        yellow "注：仅显示已安装的协议，未安装的协议修改会被忽略。"
        reading "请输入选择: " _sel
        case "$_sel" in
            0) return ;;
            1|2|3|4|5|6|7|8|9) ;;
            *) yellow "无效选项"; menu_pause; continue ;;
        esac
        # 每轮重置标记（用空串而非 0：下面用 [ -n ] 判断，赋 0 会被当成"已设置"）
        _need_nginx=""
        _need_argo=""
        case "$_sel" in
            1) _desc="Trojan-WS (Argo)"; _file=port_tr; _tag=trojan-ws-sb; _need_nginx=1 ;;
            2) _desc="Vmess-WS (Argo)"; _file=port_vm_ws; _tag=vmess-sb; _need_nginx=1 ;;
            3) _desc="Vless-WS (Argo)"; _file=port_vl_ws; _tag=vless-ws-sb; _need_nginx=1 ;;
            4) _desc="VLESS-Reality"; _file=port_vlr; _tag=vless-reality-vision-sb ;;
            5) _desc="Hysteria2"; _file=port_hy2; _tag=hy2-sb ;;
            6) _desc="TUIC"; _file=port_tu; _tag=tuic-sb ;;
            7) _desc="AnyTLS"; _file=port_any; _tag=anytls-sb ;;
            8) _desc="Argo"; _file=argoport; _tag=""; _need_argo=1 ;;
            9) _desc="Socks5"; _file=port_socks5; _tag=socks5-sb ;;
        esac

        if [ ! -s "$SINGBOX_FOLDER_PATH/$_file" ]; then
            red "❌ 未安装 ${_desc} 协议，无法修改。"; menu_pause; continue
        fi
        NEW_PORT=""
        ask_new_port "$_desc" || { menu_pause; continue; }
        _port="$NEW_PORT"
        # 端口冲突校验：不要等写进文件/重启后才发现端口撞上 nginx / Argo / 其它协议
        _conflict=""
        for _chk_file in port_tr port_vm_ws port_vl_ws port_vlr port_hy2 port_tu port_any port_socks5 \
            port_vmess_ws_cdn port_vless_ws_cdn port_trojan_ws_cdn argoport; do
            [ "$_chk_file" = "$_file" ] && continue
            [ -s "$SINGBOX_FOLDER_PATH/$_chk_file" ] || continue
            case "$_chk_file" in
                port_vmess_ws_cdn)  ws_cdn_proto_enabled vmess  || continue ;;
                port_vless_ws_cdn)  ws_cdn_proto_enabled vless  || continue ;;
                port_trojan_ws_cdn) ws_cdn_proto_enabled trojan || continue ;;
            esac
            _chk_val="$(tr -d '\r\n' < "$SINGBOX_FOLDER_PATH/$_chk_file" 2> /dev/null)"
            [ -n "$_chk_val" ] && _ports_equal "$_chk_val" "$_port" && { _conflict="$_chk_file"; break; }
        done
        if [ -z "$_conflict" ] && [ "$_sel" != "8" ]; then
            if [ -x "$SB_NGINX_BIN" ] || [ -s "$SINGBOX_FOLDER_PATH/nginx_port" ] || [ -s "$SINGBOX_FOLDER_PATH/subscribe" ]; then
                _chk_val="$(_eff_nginx_pt)"
                _ports_equal "$_chk_val" "$_port" && _conflict="订阅/Nginx 端口"
            fi
            if [ -z "$_conflict" ] && [ -x "$SB_NGINX_BIN" ]; then
                _chk_val="$(_eff_argo_pt)"
                _ports_equal "$_chk_val" "$_port" && _conflict="Argo 端口"
            fi
        elif [ -z "$_conflict" ] && [ "$_sel" = "8" ]; then
            if [ -x "$SB_NGINX_BIN" ] || [ -s "$SINGBOX_FOLDER_PATH/nginx_port" ] || [ -s "$SINGBOX_FOLDER_PATH/subscribe" ]; then
                _chk_val="$(_eff_nginx_pt)"
                _ports_equal "$_chk_val" "$_port" && _conflict="订阅/Nginx 端口"
            fi
        fi
        if [ -n "$_conflict" ]; then
            red "❌ 端口 ${_port} 与 ${_conflict} 重复，未修改"
            menu_pause
            continue
        fi
        _old_port="$(read_port_file "$_file")"
        if [ -n "$_need_argo" ]; then
            # Argo 端口：更新 tunnel.yml 回源端口 + nginx 监听 + 重启 cloudflared
            local _bak="" _old_argo_env="${argo_pt:-}"
            _bak=""
            if [ -s "$SINGBOX_FOLDER_PATH/tunnel.yml" ]; then
                _bak="${SINGBOX_FOLDER_PATH}/tunnel.yml.bak.$$"
                if ! cp -p "$SINGBOX_FOLDER_PATH/tunnel.yml" "$_bak" 2> /dev/null; then
                    red "❌ 备份 tunnel.yml 失败，Argo 端口未修改"
                    menu_pause; continue
                fi
                if ! sed -i "s|http://localhost:[0-9]*|http://localhost:${_port}|g" "$SINGBOX_FOLDER_PATH/tunnel.yml" 2> /dev/null \
                    || ! grep -q "http://localhost:${_port}" "$SINGBOX_FOLDER_PATH/tunnel.yml" 2> /dev/null; then
                    mv -f "$_bak" "$SINGBOX_FOLDER_PATH/tunnel.yml" 2> /dev/null || true
                    red "❌ 更新 tunnel.yml 回源端口失败，Argo 端口未修改"
                    menu_pause; continue
                fi
            elif [ -s "$SINGBOX_FOLDER_PATH/sbargotoken" ]; then
                yellow "⚠️ 当前为 Token 固定隧道：还需到 Cloudflare 控制台把 Public Hostname 的回源端口改为 ${_port}，否则 Argo 节点仍会 502"
            fi
            if ! sb_write_atomic "$SINGBOX_FOLDER_PATH/argoport" "$_port"; then
                [ -n "$_bak" ] && mv -f "$_bak" "$SINGBOX_FOLDER_PATH/tunnel.yml" 2> /dev/null || true
                red "❌ 写入 argoport 文件失败，Argo 端口未修改"
                menu_pause; continue
            fi
            export argo_pt="$_port"
            if ! regen_nginx_and_restart; then
                local _rb_fail=0
                if [ -n "$_old_port" ]; then
                    sb_write_atomic "$SINGBOX_FOLDER_PATH/argoport" "$_old_port" > /dev/null 2>&1 || _rb_fail=1
                else
                    rm -f "$SINGBOX_FOLDER_PATH/argoport" 2> /dev/null || _rb_fail=1
                fi
                export argo_pt="${_old_argo_env:-$_old_port}"
                if [ -n "$_bak" ]; then
                    mv -f "$_bak" "$SINGBOX_FOLDER_PATH/tunnel.yml" 2> /dev/null || _rb_fail=1
                fi
                regen_nginx_and_restart > /dev/null 2>&1 || _rb_fail=1
                if [ "$_rb_fail" = "0" ]; then
                    red "❌ Nginx 配置更新/重启失败，已回滚 Argo 端口修改"
                else
                    red "❌ Nginx 配置更新/重启失败，且回滚 Argo 端口/tunnel.yml/Nginx 配置部分失败，请手动检查 argoport、tunnel.yml 与 Nginx 配置"
                fi
                menu_pause; continue
            fi
            if ! argorestart; then
                [ -n "$_bak" ] && rm -f "$_bak" 2> /dev/null || true
                red "❌ Argo 服务重启失败；端口已写入但 Argo 隧道未更新，请检查上方提示/日志"
                menu_pause; continue
            fi
            [ -n "$_bak" ] && rm -f "$_bak" 2> /dev/null || true
            green "✅ Argo 端口修改操作已完成！新端口: ${_port}"
            menu_pause
            continue
        fi

        if ! update_inbound_port "$_tag" "$_port"; then
            rm -f "$SINGBOX_FOLDER_PATH/.sb.tmp.$$" 2> /dev/null
            red "❌ 写入 sb.json 失败，${_desc} 端口未修改"
            menu_pause
            continue
        fi
        if ! sb_write_atomic "$SINGBOX_FOLDER_PATH/$_file" "$_port"; then
            local _rb_fail=0
            update_inbound_port "$_tag" "$_old_port" > /dev/null 2>&1 || _rb_fail=1
            rm -f "$SINGBOX_FOLDER_PATH/.sb.tmp.$$" 2> /dev/null
            if [ "$_rb_fail" = "0" ]; then
                red "❌ 写入端口文件失败，已回滚 sb.json 中的端口"
            else
                red "❌ 写入端口文件失败，且回滚 sb.json 中的端口失败，请手动检查 sb.json 与 $_file"
            fi
            menu_pause
            continue
        fi
        # 同步会话内环境变量：install_cmd 记录与本次后续操作都按新端口走
        case "$_sel" in
            4) export vlrt="$_port" ;;
            5) export hypt="$_port" ;;
            6) export tupt="$_port" ;;
            7) export anypt="$_port" ;;
            9) export socks5pt="$_port" ;;
        esac
        if [ -n "$_need_nginx" ]; then
            if ! regen_nginx_and_restart; then
                local _rb_fail=0
                update_inbound_port "$_tag" "$_old_port" > /dev/null 2>&1 || _rb_fail=1
                rm -f "$SINGBOX_FOLDER_PATH/.sb.tmp.$$" 2> /dev/null
                sb_write_atomic "$SINGBOX_FOLDER_PATH/$_file" "$_old_port" > /dev/null 2>&1 || _rb_fail=1
                case "$_sel" in
                    4) export vlrt="$_old_port" ;;
                    5) export hypt="$_old_port" ;;
                    6) export tupt="$_old_port" ;;
                    7) export anypt="$_old_port" ;;
                    9) export socks5pt="$_old_port" ;;
                esac
                regen_nginx_and_restart > /dev/null 2>&1 || _rb_fail=1
                if [ "$_rb_fail" = "0" ]; then
                    red "❌ Nginx 配置更新/重启失败，已回滚 ${_desc} 端口修改"
                else
                    red "❌ Nginx 配置更新/重启失败，且回滚 ${_desc} 端口/Nginx 配置部分失败，请手动检查 sb.json 与 $_file"
                fi
                menu_pause
                continue
            fi
        fi
        # 监听端口已变更，刷新防火墙放行新端口、回收旧端口
        local _fw_ok=1
        refresh_firewall_rules || _fw_ok=0
        if ! refresh_sb_and_sub; then
            red "❌ ${_desc} 端口配置已更新，但节点/订阅刷新或 sing-box 重启失败，请检查上方提示/日志"
            menu_pause
            continue
        fi
        if [ "$_fw_ok" != "1" ]; then
            red "❌ ${_desc} 端口已更新，但防火墙规则刷新失败（新端口可能未放行），请检查上方提示/日志"
            menu_pause
            continue
        fi
        green "✅ ${_desc} 端口修改操作已完成！新端口: ${_port}"
        menu_pause
    done
}

# 开启节点订阅（原本只能在安装时选择，装完后没有入口）
# 流程：询问 Nginx 端口 → 写 subscribe 落盘 → 安装/配置并启动沙箱 Nginx → 刷新防火墙 → 生成订阅文件
_enable_subscription() {
    local _np _ap _old_np _old_sub _was_running=0
    menu_ask_port "订阅 (Nginx)" "$NGINX_DEFAULT_PORT" _np
    [ -n "$_np" ] || return 1
    # nginx_pt 与 argo_pt 不能相同，否则监听冲突（用生效值：argoport 文件可能还不存在）
    _ap="$(_eff_argo_pt)"
    if [ -n "$_ap" ] && _ports_equal "$_np" "$_ap"; then
        red "❌ 订阅端口不能与 Argo 端口 (${_ap}) 相同，请重新选择"
        return 1
    fi
    if _sb_port_used_by_protocol "$_np"; then
        red "❌ 订阅端口 ${_np} 已被 sing-box 入站或 Argo 回源占用，请更换端口"
        return 1
    fi
    _old_np="$(read_port_file nginx_port)"
    _old_sub="$(get_subscribe_flag)"
    if sb_nginx_running; then _was_running=1; fi
    export nginx_pt="$_np"
    export subscribe="true"
    if ! sb_write_atomic "$SINGBOX_FOLDER_PATH/nginx_port" "$_np" || ! sb_write_atomic "$SINGBOX_FOLDER_PATH/subscribe" "true"; then
        if [ -n "$_old_np" ]; then
            sb_write_atomic "$SINGBOX_FOLDER_PATH/nginx_port" "$_old_np" > /dev/null 2>&1 || true
            export nginx_pt="$_old_np"
        else
            rm -f "$SINGBOX_FOLDER_PATH/nginx_port" 2> /dev/null
            export nginx_pt="$NGINX_DEFAULT_PORT"
        fi
        sb_write_atomic "$SINGBOX_FOLDER_PATH/subscribe" "${_old_sub:-false}" > /dev/null 2>&1 || true
        export subscribe="${_old_sub:-false}"
        red "❌ 开启订阅失败：写入 subscribe / nginx_port 配置失败"
        return 1
    fi
    # 需要时安装沙箱 Nginx、生成配置并启动（subscribe=true 分支会准备 sub.txt）
    if ! ensure_nginx_if_needed; then
        local _rb_fail=0
        sb_write_atomic "$SINGBOX_FOLDER_PATH/subscribe" "${_old_sub:-false}" > /dev/null 2>&1 || _rb_fail=1
        export subscribe="${_old_sub:-false}"
        if [ -n "$_old_np" ]; then
            sb_write_atomic "$SINGBOX_FOLDER_PATH/nginx_port" "$_old_np" > /dev/null 2>&1 || _rb_fail=1
            export nginx_pt="$_old_np"
        else
            rm -f "$SINGBOX_FOLDER_PATH/nginx_port" 2> /dev/null || _rb_fail=1
            export nginx_pt="$NGINX_DEFAULT_PORT"
        fi
        # 重新生成配置，清掉可能已写入的订阅 location
        if [ -x "$SB_NGINX_BIN" ] && ! setup_nginx_subscribe > /dev/null 2>&1; then
            _rb_fail=1
        fi
        # 开启失败时 nginx_restart 可能已把原本在跑的 Nginx 停掉：按原配置恢复启动
        if [ "$_was_running" = "1" ] && [ -x "$SB_NGINX_BIN" ]; then
            if ! nginx_restart > /dev/null 2>&1; then
                _rb_fail=1
                yellow "⚠️ 回滚后 Nginx 未能恢复启动，请稍后重试或查看 $SB_NGINX_DIR/logs/error.log"
            fi
        fi
        if [ "$_rb_fail" = "0" ]; then
            red "❌ 开启订阅失败：Nginx 安装/配置失败，已回滚为未开启"
        else
            red "❌ 开启订阅失败：Nginx 安装/配置失败，且回滚配置部分失败，请手动检查 subscribe/nginx_port 与 Nginx 配置"
        fi
        return 1
    fi
    if ! refresh_firewall_rules; then
        red "❌ 订阅已开启，但防火墙规则刷新失败（订阅端口可能未放行），请检查上方提示/日志"
        return 1
    fi
    # ensure_nginx_if_needed 已按新配置重启/启动 Nginx；这里生成节点与订阅文件
    if ! regenerate_links_and_sub > /dev/null 2>&1; then
        red "❌ 订阅已开启，但节点/订阅生成失败（可能另一进程正在生成或锁未释放），请稍后执行 sb sub 刷新"
        return 1
    fi
    green "✅ 节点订阅已开启（端口 ${_np}）"
    green "  订阅地址: $(show_sub_url)"
    return 0
}

# 订阅设置子菜单（修改订阅端口 / 开启订阅 / 取消订阅）
edit_subscription_menu() {
    local _sel _np _sub_on _old_np _old_nginx_pt
    while true; do
        clear
        green "========= [4][2] 节点配置修改 → 订阅设置 ========="
        echo ""
        _sub_on=false
        is_true "$(get_subscribe_flag)" && _sub_on=true
        if [ "$_sub_on" = "true" ]; then
            green "  📌 订阅状态: 已开启"
            yellow "  订阅端口: $(read_port_file nginx_port)"
            green "  订阅地址: $(show_sub_url)"
        else
            yellow "  📌 订阅状态: 未开启"
        fi
        echo ""
        if [ "$_sub_on" = "true" ]; then
            green "  1) 修改订阅端口 (Nginx)"
            red   "  2) 取消节点订阅"
        else
            green "  1) 开启节点订阅 (选择 Nginx 端口)"
        fi
        purple "  0) 返回上级菜单"
        reading "请输入选择: " _sel
        case "$_sel" in
            0) return ;;
            1)
                if [ "$_sub_on" = "true" ]; then
                    NEW_PORT=""
                    ask_new_port "订阅 (Nginx)" || { menu_pause; continue; }
                    _np="$NEW_PORT"
                    if _ports_equal "$_np" "$(_eff_argo_pt)" || _sb_port_used_by_protocol "$_np"; then
                        red "❌ 订阅端口 ${_np} 已被 Argo 或 sing-box 入站占用，未修改"
                        menu_pause
                        continue
                    fi
                    _old_np="$(read_port_file nginx_port)"
                    _old_nginx_pt="${nginx_pt:-}"
                    export nginx_pt="$_np"
                    export subscribe="$(get_subscribe_flag)"
                    if ! sb_write_atomic "$SINGBOX_FOLDER_PATH/nginx_port" "$_np"; then
                        red "❌ 写入订阅端口文件失败，订阅端口未修改"
                        export nginx_pt="${_old_nginx_pt:-${_old_np:-$NGINX_DEFAULT_PORT}}"
                        menu_pause
                        continue
                    fi
                    # 配置生成失败（如与 Argo 端口冲突）必须回滚端口并提示，不能静默报成功
                    if ! setup_nginx_subscribe; then
                        local _rb_fail=0
                        if [ -n "$_old_np" ]; then
                            sb_write_atomic "$SINGBOX_FOLDER_PATH/nginx_port" "$_old_np" > /dev/null 2>&1 || _rb_fail=1
                            export nginx_pt="$_old_np"
                        else
                            rm -f "$SINGBOX_FOLDER_PATH/nginx_port" 2> /dev/null || _rb_fail=1
                            export nginx_pt="${_old_nginx_pt:-$NGINX_DEFAULT_PORT}"
                        fi
                        # 重写回原端口的 nginx 配置，避免 conf 残留失败那次的新端口
                        if [ -x "$SB_NGINX_BIN" ] && ! setup_nginx_subscribe > /dev/null 2>&1; then
                            _rb_fail=1
                        fi
                        if [ "$_rb_fail" = "0" ]; then
                            red "❌ 订阅端口修改失败，已恢复原端口: ${_old_np:-未设置}"
                        else
                            red "❌ 订阅端口修改失败，且恢复原端口/Nginx 配置部分失败，请手动检查 nginx_port 与 Nginx 配置"
                        fi
                        menu_pause
                        continue
                    fi
                    if ! nginx_restart; then
                        local _rb_fail=0
                        if [ -n "$_old_np" ]; then
                            sb_write_atomic "$SINGBOX_FOLDER_PATH/nginx_port" "$_old_np" > /dev/null 2>&1 || _rb_fail=1
                            export nginx_pt="$_old_np"
                        else
                            rm -f "$SINGBOX_FOLDER_PATH/nginx_port" 2> /dev/null || _rb_fail=1
                            export nginx_pt="${_old_nginx_pt:-$NGINX_DEFAULT_PORT}"
                        fi
                        if [ -x "$SB_NGINX_BIN" ] && ! setup_nginx_subscribe > /dev/null 2>&1; then
                            _rb_fail=1
                        fi
                        nginx_restart > /dev/null 2>&1 || _rb_fail=1
                        if [ "$_rb_fail" = "0" ]; then
                            red "❌ Nginx 重启失败，已恢复原订阅端口: ${_old_np:-未设置}"
                        else
                            red "❌ Nginx 重启失败，且恢复原订阅端口/Nginx 配置部分失败，请手动检查 nginx_port 与 Nginx 配置"
                        fi
                        menu_pause
                        continue
                    fi
                    if ! refresh_firewall_rules; then
                        red "❌ 订阅端口已切换，但防火墙规则刷新失败（新端口可能未放行），请检查上方提示/日志"
                        menu_pause
                        continue
                    fi
                    if ! update_subscription_file; then
                        red "❌ 订阅端口已切换到 ${_np}，但 sub.txt 重新生成失败，请稍后执行 sb sub 刷新"
                        green "  新订阅地址: $(show_sub_url)"
                    else
                        green "✅ 订阅端口修改操作已完成！新端口: ${_np}"
                        green "  新订阅地址: $(show_sub_url)"
                    fi
                else
                    _enable_subscription || { menu_pause; continue; }
                fi
                menu_pause
                ;;
            2)
                if [ "$_sub_on" != "true" ]; then
                    yellow "无效选项"; menu_pause; continue
                fi
                sb_write_atomic "$SINGBOX_FOLDER_PATH/subscribe" "false" || {
                    red "❌ 写入订阅开关失败，请检查磁盘空间/权限"
                    menu_pause; continue
                }
                export subscribe="false"
                # 不再开启订阅时，若也未启用 Argo / ws_cdn，必须由 ensure_nginx_if_needed 统一停掉
                # 沙箱 Nginx、清理旧订阅入口并取消托管自启（不能再 setup+nginx_restart 让它空跑）
                if ! ensure_nginx_if_needed > /dev/null 2>&1; then
                    red "❌ 取消订阅失败：Nginx 配置更新/停止失败，已恢复订阅开关"
                    sb_write_atomic "$SINGBOX_FOLDER_PATH/subscribe" "true" > /dev/null 2>&1 || true
                    export subscribe="true"
                    if ensure_nginx_if_needed > /dev/null 2>&1; then
                        :
                    else
                        red "❌ 仍无法恢复 Nginx，请检查 $SB_NGINX_DIR/logs/error.log"
                    fi
                    refresh_firewall_rules || yellow "⚠️ 回滚后防火墙规则刷新失败，请手动检查 iptables/ip6tables"
                    menu_pause
                    continue
                fi
                # 取消订阅后若也未启用 Argo，回收 nginx 端口的放行规则
                if ! refresh_firewall_rules; then
                    red "❌ 订阅已关闭，但防火墙规则刷新失败，请检查上方提示/日志"
                    menu_pause
                    continue
                fi
                # 关闭订阅后清掉旧 sub.txt，避免旧订阅链接仍可读取节点凭据
                if ! update_subscription_file > /dev/null 2>&1; then
                    red "❌ 订阅已关闭，但清除旧订阅文件失败，请检查 /var/www/singbox/sub.txt 权限"
                    menu_pause
                    continue
                fi
                green "✅ 取消节点订阅操作已完成！订阅已关闭。"
                menu_pause
                ;;
            *) yellow "无效选项"; menu_pause ;;
        esac
    done
}

# 修改「每协议专属」的 CDN 参数（落盘文件名 = 变量名，ws_cdn_val 会优先读环境变量再读文件）
# 参数：$1=键名（如 ws_cdn_vmess_sni）  $2=host|sni|port  $3=中文名（用于提示）
# 回车=取消；输入 - =删除该文件，回退到共享值
_edit_proto_param() {
    local _k="$1" _kind="$2" _tip="$3" _v="" _cur="" _legacy=""
    _cur="$(ws_cdn_val "$_k")"
    yellow "  当前 ${_tip}: ${_cur:-（未设置，回退共享值）}"
    case "$_kind" in
        port) reading "  请输入新的 ${_tip} (仅限 ${HTTPS_CDN_PORTS_TEXT}；回车=取消，- =清除): " _v ;;
        sni)  reading "  请输入新的 ${_tip} (真实域名，不能是 IP；回车=取消，- =清除): " _v ;;
        *)    reading "  请输入新的 ${_tip} (域名或 IP；回车=取消，- =清除): " _v ;;
    esac
    [ -z "$_v" ] && { yellow "已取消"; return 0; }
    case "$_k" in
        ws_cdn_cf_host)       _legacy=ws_cdn_host ;;
        ws_cdn_cf_pt)         _legacy=ws_cdn_pt ;;
        ws_cdn_vmess_cf_host) _legacy=vmess_cdn_host ;;
        ws_cdn_vmess_sni)     _legacy=vmess_cdn_sni ;;
        ws_cdn_vmess_cf_pt)   _legacy=vmess_cdn_pt ;;
        ws_cdn_vless_cf_host) _legacy=vless_cdn_host ;;
        ws_cdn_vless_sni)     _legacy=vless_cdn_sni ;;
        ws_cdn_vless_cf_pt)   _legacy=vless_cdn_pt ;;
        ws_cdn_trojan_cf_host) _legacy=trojan_cdn_host ;;
        ws_cdn_trojan_sni)     _legacy=trojan_cdn_sni ;;
        ws_cdn_trojan_cf_pt)   _legacy=trojan_cdn_pt ;;
        argo_cf_host)         _legacy=cdn_host ;;
        argo_cf_pt)           _legacy=cdn_pt ;;
    esac
    # 修改/清除前快照当前文件与环境变量：refresh 失败时回滚，避免界面报失败但旧参数已被删改
    local _old_new="" _had_new=0 _old_legacy="" _had_legacy=0 _had_env=0 _old_env=""
    if [ -e "$SINGBOX_FOLDER_PATH/$_k" ]; then
        _old_new="$(cat "$SINGBOX_FOLDER_PATH/$_k" 2> /dev/null)"
        _had_new=1
    fi
    if [ -n "$_legacy" ] && [ -e "$SINGBOX_FOLDER_PATH/$_legacy" ]; then
        _old_legacy="$(cat "$SINGBOX_FOLDER_PATH/$_legacy" 2> /dev/null)"
        _had_legacy=1
    fi
    if eval "[ -n \"\${${_k}+x}\" ]"; then
        _had_env=1
        _old_env="${!_k}"
    fi
    _edit_proto_param_rollback() {
        local _rb_fail=0
        if [ "$_had_new" = "1" ]; then
            sb_write_atomic "$SINGBOX_FOLDER_PATH/$_k" "$_old_new" > /dev/null 2>&1 || _rb_fail=1
        else
            rm -f "$SINGBOX_FOLDER_PATH/$_k" 2> /dev/null || _rb_fail=1
        fi
        if [ -n "$_legacy" ]; then
            if [ "$_had_legacy" = "1" ]; then
                sb_write_atomic "$SINGBOX_FOLDER_PATH/$_legacy" "$_old_legacy" > /dev/null 2>&1 || _rb_fail=1
            else
                rm -f "$SINGBOX_FOLDER_PATH/$_legacy" 2> /dev/null || _rb_fail=1
            fi
        fi
        if [ "$_had_env" = "1" ]; then
            export "$_k=$_old_env" || _rb_fail=1
        else
            unset "$_k" 2> /dev/null || true
        fi
        return "$_rb_fail"
    }
    # 回滚配置文件/环境变量后，还要把节点/订阅与服务恢复到旧配置对应状态
    _edit_proto_param_rollback_live() {
        local _rb_fail=0
        _edit_proto_param_rollback || _rb_fail=1
        refresh_sb_and_sub > /dev/null 2>&1 || _rb_fail=1
        return "$_rb_fail"
    }
    if [ "$_v" = "-" ]; then
        # 同时删除该键的旧名别名文件：ws_cdn_val 读不到新文件时会回退旧名，
        # 不清掉旧名的话界面显示“已清除”但实际仍在使用旧值
        if ! rm -f "$SINGBOX_FOLDER_PATH/$_k" 2> /dev/null; then
            red "❌ 清除 ${_tip} 文件失败：$SINGBOX_FOLDER_PATH/$_k"; return 1
        fi
        if [ -n "$_legacy" ] && ! rm -f "$SINGBOX_FOLDER_PATH/$_legacy" 2> /dev/null; then
            if _edit_proto_param_rollback; then
                red "❌ 清除 ${_tip} 旧文件名失败，已恢复原配置"
            else
                red "❌ 清除 ${_tip} 旧文件名失败，且恢复原配置失败，请手动检查 $_k 与 $_legacy"
            fi
            return 1
        fi
        # 同步清掉同名环境变量（ws_cdn_val 环境变量优先，否则本次会话仍读旧值）
        unset "$_k" 2> /dev/null
        if ! refresh_sb_and_sub; then
            if _edit_proto_param_rollback_live; then
                red "❌ 已清除 ${_tip}，但节点/订阅刷新或服务重启失败，已恢复原配置，请检查上方提示/日志"
            else
                red "❌ 已清除 ${_tip}，但节点/订阅刷新或服务重启失败，且回滚/重新生成部分失败，请检查上方提示/日志"
            fi
            return 1
        fi
        green "✅ 已清除 ${_tip}，该协议回退到共享值"
        return 0
    fi
    case "$_kind" in
        port)
            if ! is_https_cdn_port "$_v"; then
                red "❌ CDN 端口仅限 HTTPS 系端口 (${HTTPS_CDN_PORTS_TEXT})"; return 1
            fi ;;
        sni)
            if ! is_valid_domain "$_v"; then
                red "❌ SNI 必须是真实域名（不能是 IP 或含非法字符）"; return 1
            fi ;;
        *)
            if printf '%s' "$_v" | grep -qE '[[:space:]]'; then
                red "❌ 不能包含空格/制表符"; return 1
            fi
            _v="$(strip_ip_brackets_all "$_v")"
            if ! is_valid_host_or_ip "$_v"; then
                red "❌ 必须是合法域名或 IP（IPv4/IPv6），不能含非法字符"; return 1
            fi ;;
    esac
    if ! sb_write_atomic "$SINGBOX_FOLDER_PATH/$_k" "$_v"; then
        red "❌ 写入 ${_tip} 失败：$SINGBOX_FOLDER_PATH/$_k"; return 1
    fi
    export "$_k=$_v"
    if ! refresh_sb_and_sub; then
        if _edit_proto_param_rollback_live; then
            red "❌ ${_tip} 已写入，但节点/订阅刷新或服务重启失败，已恢复原配置，请检查上方提示/日志"
        else
            red "❌ ${_tip} 已写入，但节点/订阅刷新或服务重启失败，且回滚/重新生成部分失败，请检查上方提示/日志"
        fi
        return 1
    fi
    green "✅ ${_tip} 已修改为: ${_v}"
    return 0
}

# SNI / CDN 修改子菜单
edit_snis_menu() {
    local _sel _val
    while true; do
        clear
        green "========= [4][3] 节点配置修改 → SNI / CDN 设置 ========="
        echo ""
        green "  1) Argo CF 优选域名 (argo_cf_host)"
        yellow "       当前: $(cat "$SINGBOX_FOLDER_PATH/argo_cf_host" 2>/dev/null)"
        green "  2) Argo CF 优选端口 (argo_cf_pt, 仅限 HTTPS 系端口 ${HTTPS_CDN_PORTS_TEXT})"
        yellow "       当前: $(read_port_file argo_cf_pt)"
        green "  3) Hysteria2 伪装域名"
        yellow "       当前: $(cat "$SINGBOX_FOLDER_PATH/hy_sni" 2>/dev/null)"
        green "  4) VLESS 伪装域名"
        yellow "       当前: $(cat "$SINGBOX_FOLDER_PATH/vl_sni" 2>/dev/null)"
        green "  5) VLESS 伪装端口"
        yellow "       当前: $(read_port_file vl_sni_pt)"
        green "  6) TUIC 伪装域名"
        yellow "       当前: $(cat "$SINGBOX_FOLDER_PATH/tu_sni" 2>/dev/null)"
        green "  7) AnyTLS 伪装域名"
        yellow "       当前: $(cat "$SINGBOX_FOLDER_PATH/any_sni" 2>/dev/null)"
        green "  ── WS-CDN 回源参数 ──"
        green "  8)  WS-CDN 共享域名 (连接入口/CDN 优选)"
        yellow "       当前: $(cat "$SINGBOX_FOLDER_PATH/ws_cdn_cf_host" 2>/dev/null)"
        green "  9)  WS-CDN 共享 SNI (真实回源域名)"
        yellow "       当前: $(cat "$SINGBOX_FOLDER_PATH/ws_cdn_sni" 2>/dev/null)"
        green " 10)  WS-CDN 共享端口 (仅限 HTTPS 系 ${HTTPS_CDN_PORTS_TEXT})"
        yellow "       当前: $(read_port_file ws_cdn_cf_pt)"
        green " 11)  Vmess 专属优选域名"
        yellow "       当前: $(cat "$SINGBOX_FOLDER_PATH/ws_cdn_vmess_cf_host" 2>/dev/null)"
        green " 12)  Vless 专属优选域名"
        yellow "       当前: $(cat "$SINGBOX_FOLDER_PATH/ws_cdn_vless_cf_host" 2>/dev/null)"
        green " 13)  Trojan 专属优选域名"
        yellow "       当前: $(cat "$SINGBOX_FOLDER_PATH/ws_cdn_trojan_cf_host" 2>/dev/null)"
        green "  ── WS-CDN 每协议专属 SNI / 端口 ──"
        green " 14)  Vmess 专属回源 SNI"
        yellow "       当前: $(cat "$SINGBOX_FOLDER_PATH/ws_cdn_vmess_sni" 2>/dev/null)"
        green " 15)  Vless 专属回源 SNI"
        yellow "       当前: $(cat "$SINGBOX_FOLDER_PATH/ws_cdn_vless_sni" 2>/dev/null)"
        green " 16)  Trojan 专属回源 SNI"
        yellow "       当前: $(cat "$SINGBOX_FOLDER_PATH/ws_cdn_trojan_sni" 2>/dev/null)"
        green " 17)  Vmess 专属 CDN 端口"
        yellow "       当前: $(read_port_file ws_cdn_vmess_cf_pt)"
        green " 18)  Vless 专属 CDN 端口"
        yellow "       当前: $(read_port_file ws_cdn_vless_cf_pt)"
        green " 19)  Trojan 专属 CDN 端口"
        yellow "       当前: $(read_port_file ws_cdn_trojan_cf_pt)"
        green "  ── Argo 每协议专属优选域名 / 端口 ──"
        green " 20)  Vmess-Argo 专属优选域名"
        yellow "       当前: $(cat "$SINGBOX_FOLDER_PATH/argo_vmess_cf_host" 2>/dev/null)"
        green " 21)  Vless-Argo 专属优选域名"
        yellow "       当前: $(cat "$SINGBOX_FOLDER_PATH/argo_vless_cf_host" 2>/dev/null)"
        green " 22)  Trojan-Argo 专属优选域名"
        yellow "       当前: $(cat "$SINGBOX_FOLDER_PATH/argo_trojan_cf_host" 2>/dev/null)"
        green " 23)  Vmess-Argo 专属优选端口"
        yellow "       当前: $(read_port_file argo_vmess_cf_pt)"
        green " 24)  Vless-Argo 专属优选端口"
        yellow "       当前: $(read_port_file argo_vless_cf_pt)"
        green " 25)  Trojan-Argo 专属优选端口"
        yellow "       当前: $(read_port_file argo_trojan_cf_pt)"
        purple "  0) 返回上级菜单"
        yellow "  注：每协议专属值留空即回退到共享值；输入 - 可清除已设置的专属值。"
        reading "请输入选择: " _sel
        case "$_sel" in
            0) return ;;
            1)
                reading "请输入新的 Argo CF 优选域名 (留空=取消): " _val
                [ -z "$_val" ] && { yellow "已取消"; menu_pause; continue; }
                if printf '%s' "$_val" | grep -qE '[[:space:]]'; then
                    red "❌ 不能包含空格/制表符"; menu_pause; continue
                fi
                _val="$(strip_ip_brackets_all "$_val")"
                if ! is_valid_host_or_ip "$_val"; then
                    red "❌ 必须是合法域名或 IP（IPv4/IPv6）"; menu_pause; continue
                fi
                local _old1="" _had1=0 _oldcdn="" _hadcdn=0
                [ -s "$SINGBOX_FOLDER_PATH/argo_cf_host" ] && { _old1="$(cat "$SINGBOX_FOLDER_PATH/argo_cf_host" 2>/dev/null | tr -d '\r\n')"; _had1=1; }
                [ -s "$SINGBOX_FOLDER_PATH/cdn_host" ] && { _oldcdn="$(cat "$SINGBOX_FOLDER_PATH/cdn_host" 2>/dev/null | tr -d '\r\n')"; _hadcdn=1; }
                if ! sb_write_atomic "$SINGBOX_FOLDER_PATH/argo_cf_host" "$_val" \
                    || ! sb_write_atomic "$SINGBOX_FOLDER_PATH/cdn_host" "$_val"; then
                    if [ "$_had1" = "1" ]; then sb_write_atomic "$SINGBOX_FOLDER_PATH/argo_cf_host" "$_old1" >/dev/null 2>&1 || true; else rm -f "$SINGBOX_FOLDER_PATH/argo_cf_host" 2>/dev/null; fi
                    if [ "$_hadcdn" = "1" ]; then sb_write_atomic "$SINGBOX_FOLDER_PATH/cdn_host" "$_oldcdn" >/dev/null 2>&1 || true; else rm -f "$SINGBOX_FOLDER_PATH/cdn_host" 2>/dev/null; fi
                    red "❌ 写入 Argo CF 优选域名文件失败，修改已回滚"
                    menu_pause; continue
                fi
                export argo_cf_host="$_val" cdn_host="$_val"
                if ! refresh_sb_and_sub; then
                    red "❌ Argo CF 优选域名已写入，但节点/订阅刷新或服务重启失败，请检查上方提示/日志"
                    menu_pause; continue
                fi
                green "✅ Argo CF 优选域名修改操作已完成！新值: ${_val}"
                menu_pause
                ;;
            2)
                reading "请输入新的 Argo CF 优选端口 (${HTTPS_CDN_PORTS_TEXT}, 留空=取消): " _val
                [ -z "$_val" ] && { yellow "已取消"; menu_pause; continue; }
                if ! is_https_cdn_port "$_val"; then
                    red "❌ CDN 端口仅限 HTTPS 系端口 (${HTTPS_CDN_PORTS_TEXT})"; menu_pause; continue
                fi
                local _oldp="" _hadp=0 _oldcdn_p="" _hadcdn_p=0
                [ -s "$SINGBOX_FOLDER_PATH/argo_cf_pt" ] && { _oldp="$(cat "$SINGBOX_FOLDER_PATH/argo_cf_pt" 2>/dev/null | tr -d '\r\n')"; _hadp=1; }
                [ -s "$SINGBOX_FOLDER_PATH/cdn_pt" ] && { _oldcdn_p="$(cat "$SINGBOX_FOLDER_PATH/cdn_pt" 2>/dev/null | tr -d '\r\n')"; _hadcdn_p=1; }
                if ! sb_write_atomic "$SINGBOX_FOLDER_PATH/argo_cf_pt" "$_val" \
                    || ! sb_write_atomic "$SINGBOX_FOLDER_PATH/cdn_pt" "$_val"; then
                    if [ "$_hadp" = "1" ]; then sb_write_atomic "$SINGBOX_FOLDER_PATH/argo_cf_pt" "$_oldp" >/dev/null 2>&1 || true; else rm -f "$SINGBOX_FOLDER_PATH/argo_cf_pt" 2>/dev/null; fi
                    if [ "$_hadcdn_p" = "1" ]; then sb_write_atomic "$SINGBOX_FOLDER_PATH/cdn_pt" "$_oldcdn_p" >/dev/null 2>&1 || true; else rm -f "$SINGBOX_FOLDER_PATH/cdn_pt" 2>/dev/null; fi
                    red "❌ 写入 Argo CF 优选端口文件失败，修改已回滚"
                    menu_pause; continue
                fi
                export argo_cf_pt="$_val" cdn_pt="$_val"
                if ! refresh_sb_and_sub; then
                    red "❌ Argo CF 优选端口已写入，但节点/订阅刷新或服务重启失败，请检查上方提示/日志"
                    menu_pause; continue
                fi
                green "✅ Argo CF 优选端口修改操作已完成！新值: ${_val}"
                menu_pause
                ;;
            3)
                reading "请输入新的 Hysteria2 伪装域名 (留空=取消): " _val
                [ -z "$_val" ] && { yellow "已取消"; menu_pause; continue; }
                if ! is_valid_domain "$_val"; then
                    red "❌ 伪装域名必须是合法域名"; menu_pause; continue
                fi
                if ! sb_write_atomic "$SINGBOX_FOLDER_PATH/hy_sni" "$_val"; then
                    red "❌ 写入 Hysteria2 伪装域名文件失败"; menu_pause; continue
                fi
                export hy_sni="$_val"
                if ! refresh_sb_and_sub; then
                    red "❌ Hysteria2 伪装域名已写入，但节点/订阅刷新或服务重启失败，请检查上方提示/日志"
                    menu_pause; continue
                fi
                green "✅ Hysteria2 伪装域名修改操作已完成！新值: ${_val}"
                menu_pause
                ;;
            4)
                reading "请输入新的 VLESS 伪装域名 (留空=取消): " _val
                [ -z "$_val" ] && { yellow "已取消"; menu_pause; continue; }
                if ! is_valid_domain "$_val"; then
                    red "❌ 伪装域名必须是合法域名"; menu_pause; continue
                fi
                # 先把 vl_sni 文件写入（失败则不动 sb.json），再改 sb.json；sb.json 失败时回滚文件
                local _old_sni="" _had_sni=0
                [ -s "$SINGBOX_FOLDER_PATH/vl_sni" ] && { _old_sni="$(tr -d '\r\n' < "$SINGBOX_FOLDER_PATH/vl_sni" 2> /dev/null)"; _had_sni=1; }
                if ! sb_write_atomic "$SINGBOX_FOLDER_PATH/vl_sni" "$_val"; then
                    red "❌ 写入 vl_sni 文件失败，VLESS 伪装域名未修改"; menu_pause; continue
                fi
                if [ -s "$SINGBOX_FOLDER_PATH/sb.json" ]; then
                    if ! sbj_jq_write "$SINGBOX_FOLDER_PATH/.sb.tmp.$$" --arg v "$_val" 'if any(.inbounds[]?; .tag == "vless-reality-vision-sb") then ((.inbounds[] | select(.tag == "vless-reality-vision-sb")) .tls.server_name = $v | (.inbounds[] | select(.tag == "vless-reality-vision-sb")) .tls.reality.handshake.server = $v) else error("inbound not found: vless-reality-vision-sb") end' \
                        "$SINGBOX_FOLDER_PATH/sb.json" \
                        || ! sbj_save "$SINGBOX_FOLDER_PATH/.sb.tmp.$$"; then
                        rm -f "$SINGBOX_FOLDER_PATH/.sb.tmp.$$" 2> /dev/null
                        if [ "$_had_sni" = "1" ]; then sb_write_atomic "$SINGBOX_FOLDER_PATH/vl_sni" "$_old_sni" > /dev/null 2>&1 || true; else rm -f "$SINGBOX_FOLDER_PATH/vl_sni" 2> /dev/null || true; fi
                        red "❌ 写入 sb.json 失败，VLESS 伪装域名未修改"
                        menu_pause; continue
                    fi
                fi
                export vl_sni="$_val"
                if ! refresh_sb_and_sub; then
                    red "❌ VLESS 伪装域名已写入，但节点/订阅刷新或服务重启失败，请检查上方提示/日志"
                    menu_pause; continue
                fi
                green "✅ VLESS 伪装域名修改操作已完成！新值: ${_val}"
                menu_pause
                ;;
            5)
                reading "  请输入新的 VLESS 伪装端口 (1-65535，留空=取消): " _val
                [ -z "$_val" ] && { yellow "已取消"; menu_pause; continue; }
                if ! is_valid_port "$_val"; then
                    red "❌ VLESS 伪装端口无效 (1-65535)"; menu_pause; continue
                fi
                _val=$((10#$_val))
                # 先把 vl_sni_pt 文件写入（失败则不动 sb.json），再改 sb.json；sb.json 失败时回滚文件
                local _old_sni_pt="" _had_sni_pt=0
                [ -s "$SINGBOX_FOLDER_PATH/vl_sni_pt" ] && { _old_sni_pt="$(tr -d '\r\n' < "$SINGBOX_FOLDER_PATH/vl_sni_pt" 2> /dev/null)"; _had_sni_pt=1; }
                if ! sb_write_atomic "$SINGBOX_FOLDER_PATH/vl_sni_pt" "$_val"; then
                    red "❌ 写入 vl_sni_pt 文件失败，VLESS 伪装端口未修改"; menu_pause; continue
                fi
                if [ -s "$SINGBOX_FOLDER_PATH/sb.json" ]; then
                    if ! sbj_jq_write "$SINGBOX_FOLDER_PATH/.sb.tmp.$$" --argjson p "$_val" 'if any(.inbounds[]?; .tag == "vless-reality-vision-sb") then (.inbounds[] | select(.tag == "vless-reality-vision-sb")) .tls.reality.handshake.server_port = $p else error("inbound not found: vless-reality-vision-sb") end' \
                        "$SINGBOX_FOLDER_PATH/sb.json" \
                        || ! sbj_save "$SINGBOX_FOLDER_PATH/.sb.tmp.$$"; then
                        rm -f "$SINGBOX_FOLDER_PATH/.sb.tmp.$$" 2> /dev/null
                        if [ "$_had_sni_pt" = "1" ]; then sb_write_atomic "$SINGBOX_FOLDER_PATH/vl_sni_pt" "$_old_sni_pt" > /dev/null 2>&1 || true; else rm -f "$SINGBOX_FOLDER_PATH/vl_sni_pt" 2> /dev/null || true; fi
                        red "❌ 写入 sb.json 失败，VLESS 伪装端口未修改"
                        menu_pause; continue
                    fi
                fi
                export vl_sni_pt="$_val"
                if ! refresh_sb_and_sub; then
                    red "❌ VLESS 伪装端口已写入，但节点/订阅刷新或服务重启失败，请检查上方提示/日志"
                    menu_pause; continue
                fi
                green "✅ VLESS 伪装端口修改操作已完成！新值: ${_val}"
                menu_pause
                ;;
            6)
                reading "请输入新的 TUIC 伪装域名 (留空=取消): " _val
                [ -z "$_val" ] && { yellow "已取消"; menu_pause; continue; }
                if ! is_valid_domain "$_val"; then
                    red "❌ 伪装域名必须是合法域名"; menu_pause; continue
                fi
                if ! sb_write_atomic "$SINGBOX_FOLDER_PATH/tu_sni" "$_val"; then
                    red "❌ 写入 TUIC 伪装域名文件失败"; menu_pause; continue
                fi
                export tu_sni="$_val"
                if ! refresh_sb_and_sub; then
                    red "❌ TUIC 伪装域名已写入，但节点/订阅刷新或服务重启失败，请检查上方提示/日志"
                    menu_pause; continue
                fi
                green "✅ TUIC 伪装域名修改操作已完成！新值: ${_val}"
                menu_pause
                ;;
            7)
                reading "请输入新的 AnyTLS 伪装域名 (留空=取消): " _val
                [ -z "$_val" ] && { yellow "已取消"; menu_pause; continue; }
                if ! is_valid_domain "$_val"; then
                    red "❌ 伪装域名必须是合法域名"; menu_pause; continue
                fi
                # 先写 any_sni 文件（失败则不动 sb.json），再改 sb.json；sb.json 失败时回滚文件
                local _old_any="" _had_any=0
                [ -s "$SINGBOX_FOLDER_PATH/any_sni" ] && { _old_any="$(tr -d '\r\n' < "$SINGBOX_FOLDER_PATH/any_sni" 2> /dev/null)"; _had_any=1; }
                if ! sb_write_atomic "$SINGBOX_FOLDER_PATH/any_sni" "$_val"; then
                    red "❌ 写入 any_sni 文件失败，AnyTLS 伪装域名未修改"; menu_pause; continue
                fi
                if [ -s "$SINGBOX_FOLDER_PATH/sb.json" ]; then
                    if ! sbj_jq_write "$SINGBOX_FOLDER_PATH/.sb.tmp.$$" --arg v "$_val" 'if any(.inbounds[]?; .tag == "anytls-sb") then (.inbounds[] | select(.tag == "anytls-sb")) .tls.server_name = $v else error("inbound not found: anytls-sb") end' \
                        "$SINGBOX_FOLDER_PATH/sb.json" \
                        || ! sbj_save "$SINGBOX_FOLDER_PATH/.sb.tmp.$$"; then
                        rm -f "$SINGBOX_FOLDER_PATH/.sb.tmp.$$" 2> /dev/null
                        if [ "$_had_any" = "1" ]; then sb_write_atomic "$SINGBOX_FOLDER_PATH/any_sni" "$_old_any" > /dev/null 2>&1 || true; else rm -f "$SINGBOX_FOLDER_PATH/any_sni" 2> /dev/null || true; fi
                        red "❌ 写入 sb.json 失败，AnyTLS 伪装域名未修改"
                        menu_pause; continue
                    fi
                fi
                export any_sni="$_val"
                if ! refresh_sb_and_sub; then
                    red "❌ AnyTLS 伪装域名已写入，但节点/订阅刷新或服务重启失败，请检查上方提示/日志"
                    menu_pause; continue
                fi
                green "✅ AnyTLS 伪装域名修改操作已完成！新值: ${_val}"
                menu_pause
                ;;
            8)
                reading "请输入新的 WS-CDN 共享域名（CDN 连接入口，留空=取消）: " _val
                [ -z "$_val" ] && { yellow "已取消"; menu_pause; continue; }
                if printf '%s' "$_val" | grep -qE '[[:space:]]'; then
                    red "❌ 不能包含空格/制表符"; menu_pause; continue
                fi
                _val="$(strip_ip_brackets_all "$_val")"
                if ! is_valid_host_or_ip "$_val"; then
                    red "❌ 必须是合法域名或 IP（IPv4/IPv6）"; menu_pause; continue
                fi
                if ! sb_write_atomic "$SINGBOX_FOLDER_PATH/ws_cdn_cf_host" "$_val"; then
                    red "❌ 写入 ws_cdn_cf_host 文件失败"; menu_pause; continue
                fi
                export ws_cdn_cf_host="$_val"
                if ! refresh_sb_and_sub; then
                    red "❌ WS-CDN 共享域名已写入，但节点/订阅刷新或服务重启失败，请检查上方提示/日志"
                    menu_pause; continue
                fi
                green "✅ WS-CDN 共享域名修改操作已完成！新值: ${_val}"
                menu_pause
                ;;
            9)
                reading "请输入新的 WS-CDN 共享 SNI（真实回源域名，Host/SNI 用，留空=取消）: " _val
                [ -z "$_val" ] && { yellow "已取消"; menu_pause; continue; }
                if ! is_valid_domain "$_val"; then
                    red "❌ SNI 必须是真实域名（不能是 IP）"; menu_pause; continue
                fi
                if ! sb_write_atomic "$SINGBOX_FOLDER_PATH/ws_cdn_sni" "$_val"; then
                    red "❌ 写入 ws_cdn_sni 文件失败"; menu_pause; continue
                fi
                export ws_cdn_sni="$_val"
                if ! refresh_sb_and_sub; then
                    red "❌ WS-CDN 共享 SNI 已写入，但节点/订阅刷新或服务重启失败，请检查上方提示/日志"
                    menu_pause; continue
                fi
                green "✅ WS-CDN 共享 SNI 修改操作已完成！新值: ${_val}"
                menu_pause
                ;;
            10)
                reading "请输入新的 WS-CDN 共享端口 (${HTTPS_CDN_PORTS_TEXT}, 留空=取消): " _val
                [ -z "$_val" ] && { yellow "已取消"; menu_pause; continue; }
                if ! is_https_cdn_port "$_val"; then
                    red "❌ 仅限 HTTPS 系端口 (${HTTPS_CDN_PORTS_TEXT})"; menu_pause; continue
                fi
                if ! sb_write_atomic "$SINGBOX_FOLDER_PATH/ws_cdn_cf_pt" "$_val"; then
                    red "❌ 写入 ws_cdn_cf_pt 文件失败"; menu_pause; continue
                fi
                export ws_cdn_cf_pt="$_val"
                if ! refresh_sb_and_sub; then
                    red "❌ WS-CDN 共享端口已写入，但节点/订阅刷新或服务重启失败，请检查上方提示/日志"
                    menu_pause; continue
                fi
                green "✅ WS-CDN 共享端口修改操作已完成！新值: ${_val}"
                menu_pause
                ;;
            11|12|13)
                case "$_sel" in
                    11) _edit_proto_param ws_cdn_vmess_cf_host host "Vmess 专属优选域名" ;;
                    12) _edit_proto_param ws_cdn_vless_cf_host host "Vless 专属优选域名" ;;
                    13) _edit_proto_param ws_cdn_trojan_cf_host host "Trojan 专属优选域名" ;;
                esac
                menu_pause
                ;;
            14|15|16|17|18|19|20|21|22|23|24|25)
                local _vk="" _vkind="" _vtip=""
                case "$_sel" in
                    14) _vk="ws_cdn_vmess_sni";   _vkind=sni;  _vtip="Vmess 专属回源 SNI" ;;
                    15) _vk="ws_cdn_vless_sni";   _vkind=sni;  _vtip="Vless 专属回源 SNI" ;;
                    16) _vk="ws_cdn_trojan_sni";  _vkind=sni;  _vtip="Trojan 专属回源 SNI" ;;
                    17) _vk="ws_cdn_vmess_cf_pt"; _vkind=port; _vtip="Vmess 专属 CDN 端口" ;;
                    18) _vk="ws_cdn_vless_cf_pt"; _vkind=port; _vtip="Vless 专属 CDN 端口" ;;
                    19) _vk="ws_cdn_trojan_cf_pt"; _vkind=port; _vtip="Trojan 专属 CDN 端口" ;;
                    20) _vk="argo_vmess_cf_host"; _vkind=host; _vtip="Vmess-Argo 专属优选域名" ;;
                    21) _vk="argo_vless_cf_host"; _vkind=host; _vtip="Vless-Argo 专属优选域名" ;;
                    22) _vk="argo_trojan_cf_host"; _vkind=host; _vtip="Trojan-Argo 专属优选域名" ;;
                    23) _vk="argo_vmess_cf_pt";   _vkind=port; _vtip="Vmess-Argo 专属优选端口" ;;
                    24) _vk="argo_vless_cf_pt";   _vkind=port; _vtip="Vless-Argo 专属优选端口" ;;
                    25) _vk="argo_trojan_cf_pt";  _vkind=port; _vtip="Trojan-Argo 专属优选端口" ;;
                esac
                _edit_proto_param "$_vk" "$_vkind" "$_vtip"
                menu_pause
                ;;
            *) yellow "无效选项"; menu_pause ;;
        esac
    done
}

# Argo 隧道修改子菜单（切换固定/临时、取消、切换协议）
edit_argo_menu() {
    local _sel _vlvm _argodomain _mode _tmp _d _a _tpid _aport _abak _need_bak _bak_ok
    while true; do
        clear
        green "========= [4][4] 节点配置修改 → Argo 隧道修改 ========="
        echo ""
        _vlvm=$(argo_proto_list 2>/dev/null)
        _argodomain=$(cat "$SINGBOX_FOLDER_PATH/argo_domain" 2>/dev/null)
        # 先按凭据文件判断固定隧道（临时隧道也会把 trycloudflare 域名写进 argo_domain）
        if [ -s "$SINGBOX_FOLDER_PATH/tunnel.yml" ]; then
            _mode="固定隧道 (JSON)"
        elif [ -s "$SINGBOX_FOLDER_PATH/sbargotoken" ]; then
            _mode="固定隧道 (Token)"
        elif [ -s "$SINGBOX_FOLDER_PATH/argoport" ]; then
            case "$_argodomain" in
                *.trycloudflare.com | "") _mode="临时隧道 (trycloudflare)" ;;
                *) _mode="固定隧道" ;;
            esac
        elif [ -n "$_argodomain" ]; then
            _mode="固定隧道"
        else
            _mode="未启用"
        fi
        green "  Argo 状态: ${_mode}"
        green "  Argo 使用协议: ${_vlvm:--}"
        [ -n "$_argodomain" ] && green "  Argo 域名: ${_argodomain}"
        [ -s "$SINGBOX_FOLDER_PATH/argoport" ] && yellow "  Argo 本地端口: $(cat "$SINGBOX_FOLDER_PATH/argoport")"
        echo ""
        green "  1) 切换固定 Argo 隧道"
        green "  2) 切换临时 Argo 隧道"
        red   "  3) 取消使用 Argo 隧道"
        purple "  0) 返回上级菜单"
        reading "请输入选择: " _sel
        case "$_sel" in
            0) return ;;
            1)
                if [ -z "$_vlvm" ]; then
                    red "❌ 当前未启用任何 Argo 协议，请先在 [4][5] 选择协议，再配置隧道"
                    menu_pause
                    continue
                fi
                reading "请输入 Argo 域名: " _d
                [ -z "$_d" ] && { red "❌ 域名不能为空"; menu_pause; continue; }
                if ! is_valid_domain "$_d"; then
                    red "❌ 域名非法（只能含字母/数字/'-'/'.'）：${_d}"; menu_pause; continue
                fi
                reading_secret "请输入 Argo Token 或粘贴 JSON 凭据: " _a
                [ -z "$_a" ] && { red "❌ Token/JSON 不能为空"; menu_pause; continue; }
                # 先备份现有凭据：prepare 失败时能回滚，避免「旧的删了、新的没写进去」直接失联
                # 备份不完整时必须中止，不能先删掉还能用的旧凭据
                _abak=""
                _need_bak=0
                for _f in tunnel.yml tunnel.json sbargotoken argo_domain; do
                    [ -e "$SINGBOX_FOLDER_PATH/$_f" ] && _need_bak=1
                done
                if [ "$_need_bak" = "1" ]; then
                    _abak="$(mktemp -d 2> /dev/null)" || _abak=""
                    if [ -z "$_abak" ]; then
                        red "❌ 无法创建临时备份目录，已取消修改（原凭据未动）"
                        menu_pause; continue
                    fi
                    _bak_ok=1
                    for _f in tunnel.yml tunnel.json sbargotoken argo_domain; do
                        if [ -e "$SINGBOX_FOLDER_PATH/$_f" ]; then
                            cp -p "$SINGBOX_FOLDER_PATH/$_f" "$_abak/$_f" 2> /dev/null || { _bak_ok=0; break; }
                        fi
                    done
                    if [ "$_bak_ok" != "1" ]; then
                        rm -rf "$_abak"
                        _abak=""
                        red "❌ 备份旧 Argo 凭据失败，已取消修改（原凭据未动）"
                        menu_pause; continue
                    fi
                fi
                rm -f "$SINGBOX_FOLDER_PATH/tunnel.yml" "$SINGBOX_FOLDER_PATH/tunnel.json" "$SINGBOX_FOLDER_PATH/sbargotoken"
                if ! prepare_argo_credentials "$_a" "$_d" "$(_eff_argo_pt)"; then
                    rm -f "$SINGBOX_FOLDER_PATH/tunnel.yml" "$SINGBOX_FOLDER_PATH/tunnel.json" "$SINGBOX_FOLDER_PATH/sbargotoken" "$SINGBOX_FOLDER_PATH/argo_domain"
                    local _rb_fail=0
                    if [ -n "$_abak" ]; then
                        for _f in tunnel.yml tunnel.json sbargotoken argo_domain; do
                            if [ -e "$_abak/$_f" ]; then
                                cp -p "$_abak/$_f" "$SINGBOX_FOLDER_PATH/$_f" 2> /dev/null || _rb_fail=1
                            fi
                        done
                    fi
                    if [ "$_rb_fail" = "0" ]; then
                        [ -n "$_abak" ] && rm -rf "$_abak"
                        red "❌ Argo 凭据校验失败，已回滚到原来的凭据"
                    else
                        red "❌ Argo 凭据校验失败，且回滚旧凭据部分失败；备份保留在：${_abak:-无}"
                        [ -n "$_abak" ] && yellow "   请手动从该目录恢复 tunnel.yml / tunnel.json / sbargotoken / argo_domain"
                    fi
                    menu_pause; continue
                fi
                if ! sb_write_atomic "$SINGBOX_FOLDER_PATH/argo_domain" "$_d" 600 \
                    || { [ "$ARGO_MODE" = "token" ] && ! sb_write_atomic "$SINGBOX_FOLDER_PATH/sbargotoken" "$_a" 600; }; then
                    rm -f "$SINGBOX_FOLDER_PATH/tunnel.yml" "$SINGBOX_FOLDER_PATH/tunnel.json" "$SINGBOX_FOLDER_PATH/sbargotoken" "$SINGBOX_FOLDER_PATH/argo_domain"
                    local _rb_fail=0
                    if [ -n "$_abak" ]; then
                        for _f in tunnel.yml tunnel.json sbargotoken argo_domain; do
                            if [ -e "$_abak/$_f" ]; then
                                cp -p "$_abak/$_f" "$SINGBOX_FOLDER_PATH/$_f" 2> /dev/null || _rb_fail=1
                            fi
                        done
                    fi
                    if [ "$_rb_fail" = "0" ]; then
                        [ -n "$_abak" ] && rm -rf "$_abak"
                        red "❌ 写入 Argo 域名/凭据文件失败，已回滚到原来的凭据"
                    else
                        red "❌ 写入 Argo 域名/凭据文件失败，且回滚旧凭据部分失败；备份保留在：${_abak:-无}"
                        [ -n "$_abak" ] && yellow "   请手动从该目录恢复 tunnel.yml / tunnel.json / sbargotoken / argo_domain"
                    fi
                    menu_pause; continue
                fi
                # 固定隧道同样需要 argoport（菜单显示 / 统一端口解析），缺失时按生效端口补上。
                # 备份必须保留到这一步成功之后：argoport 写失败时还要靠它回滚刚写入的凭据
                _aport="$(_eff_argo_pt)"
                if ! sb_write_atomic "$SINGBOX_FOLDER_PATH/argoport" "$_aport"; then
                    local _rb_fail=0
                    if [ -n "$_abak" ]; then
                        for _f in tunnel.yml tunnel.json sbargotoken argo_domain; do
                            if [ -e "$_abak/$_f" ]; then
                                cp -p "$_abak/$_f" "$SINGBOX_FOLDER_PATH/$_f" 2> /dev/null || _rb_fail=1
                            else
                                rm -f "$SINGBOX_FOLDER_PATH/$_f" 2> /dev/null || _rb_fail=1
                            fi
                        done
                    else
                        rm -f "$SINGBOX_FOLDER_PATH/tunnel.yml" "$SINGBOX_FOLDER_PATH/tunnel.json" \
                            "$SINGBOX_FOLDER_PATH/sbargotoken" "$SINGBOX_FOLDER_PATH/argo_domain" 2> /dev/null || _rb_fail=1
                    fi
                    if [ "$_rb_fail" = "0" ]; then
                        [ -n "$_abak" ] && rm -rf "$_abak"
                        red "❌ 写入 argoport 文件失败，Argo 端口未记录（已回滚新凭据）"
                    else
                        red "❌ 写入 argoport 文件失败，Argo 端口未记录，且回滚新凭据部分失败；备份保留在：${_abak:-无}"
                    fi
                    menu_pause; continue
                fi
                export ARGO_AUTH="$_a" ARGO_DOMAIN="$_d"
                # 临时隧道是 nohup 起的，不受 argo.service 管理；切固定前先结束旧临时隧道，避免双进程
                _tpid="$(_argo_pid)"
                if [ -n "$_tpid" ]; then
                    kill "$_tpid" 2> /dev/null || true
                fi
                rm -f "$LOGS_DIR/argo.pid" 2> /dev/null || true
                # 关键：token 写在服务单元的 ExecStart 里，必须重建单元，否则重启还是用旧 token
                if ! rebuild_argo_service "$_a"; then
                    red "❌ Argo 服务单元重建失败：凭据已写入但服务未更新，请检查 systemd/openrc"
                    [ -n "$_abak" ] && yellow "   原凭据备份保留在：${_abak}"
                    menu_pause; continue
                fi
                if ! argorestart; then
                    red "❌ Argo 服务重启失败，请检查服务状态"
                    [ -n "$_abak" ] && yellow "   原凭据备份保留在：${_abak}"
                    menu_pause; continue
                fi
                [ -n "$_abak" ] && rm -rf "$_abak"
                if ! ensure_nginx_if_needed > /dev/null 2>&1; then
                    yellow "⚠️ 沙箱 Nginx 未就绪，Argo 回源可能不可用（详见 nginx 错误日志）"
                fi
                local _fw_ok=1
                refresh_firewall_rules || _fw_ok=0
                if ! refresh_sb_and_sub; then
                    red "❌ Argo 隧道已切换，但节点/订阅刷新或服务重启失败，请检查上方提示/日志"
                    menu_pause; continue
                fi
                if [ "$_fw_ok" != "1" ]; then
                    red "❌ Argo 隧道已切换，但防火墙规则刷新失败（端口可能未放行），请检查上方提示/日志"
                    menu_pause; continue
                fi
                green "✅ 切换固定 Argo 隧道操作已完成！"
                echo ""
                print_sub_url_block
                menu_pause
                ;;
            2)
                if [ -z "$_vlvm" ]; then
                    red "❌ 当前未启用任何 Argo 协议，请先在 [4][5] 选择协议，再配置隧道"
                    menu_pause
                    continue
                fi
                # 临时隧道必须落盘 argoport：看门狗/重启都靠它判断与回源。
                # 先备份旧固定隧道凭据/服务单元，失败时能恢复；备份不完整则不动原配置。
                local _tbak="" _t_need_bak=0 _t_bak_sys=0 _t_bak_openrc=0 _t_had_argoport=0 _t_old_argoport=""
                for _f in tunnel.yml tunnel.json sbargotoken argo_domain; do
                    [ -e "$SINGBOX_FOLDER_PATH/$_f" ] && _t_need_bak=1
                done
                [ -f /etc/systemd/system/argo.service ] && { _t_bak_sys=1; _t_need_bak=1; }
                [ -f /etc/init.d/argo ] && { _t_bak_openrc=1; _t_need_bak=1; }
                if [ "$_t_need_bak" = "1" ]; then
                    _tbak="$(mktemp -d 2> /dev/null)" || _tbak=""
                    if [ -z "$_tbak" ]; then
                        red "❌ 无法创建临时备份目录，已取消修改（原 Argo 配置未动）"
                        menu_pause; continue
                    fi
                    _bak_ok=1
                    for _f in tunnel.yml tunnel.json sbargotoken argo_domain; do
                        if [ -e "$SINGBOX_FOLDER_PATH/$_f" ]; then
                            cp -p "$SINGBOX_FOLDER_PATH/$_f" "$_tbak/$_f" 2> /dev/null || { _bak_ok=0; break; }
                        fi
                    done
                    if [ "$_bak_ok" = "1" ] && [ "$_t_bak_sys" = "1" ]; then
                        cp -p /etc/systemd/system/argo.service "$_tbak/argo.service" 2> /dev/null || _bak_ok=0
                    fi
                    if [ "$_bak_ok" = "1" ] && [ "$_t_bak_openrc" = "1" ]; then
                        cp -p /etc/init.d/argo "$_tbak/argo.init" 2> /dev/null || _bak_ok=0
                    fi
                    if [ "$_bak_ok" != "1" ]; then
                        rm -rf "$_tbak"
                        _tbak=""
                        red "❌ 备份旧 Argo 配置失败，已取消修改（原配置未动）"
                        menu_pause; continue
                    fi
                fi
                _aport="$(_eff_argo_pt)"
                [ -n "$_aport" ] || _aport="$ARGO_DEFAULT_PORT"
                if [ -s "$SINGBOX_FOLDER_PATH/argoport" ]; then
                    _t_had_argoport=1
                    _t_old_argoport="$(tr -d '\r\n' < "$SINGBOX_FOLDER_PATH/argoport" 2> /dev/null)"
                fi
                if ! sb_write_atomic "$SINGBOX_FOLDER_PATH/argoport" "$_aport"; then
                    [ -n "$_tbak" ] && rm -rf "$_tbak"
                    red "❌ 写入 argoport 文件失败，临时 Argo 端口未记录（原 Argo 配置未改动）"
                    menu_pause; continue
                fi
                rm -f "$SINGBOX_FOLDER_PATH/tunnel.yml" "$SINGBOX_FOLDER_PATH/tunnel.json" "$SINGBOX_FOLDER_PATH/sbargotoken" "$SINGBOX_FOLDER_PATH/argo_domain"
                unset ARGO_DOMAIN ARGO_AUTH agn agk
                # 固定隧道是服务托管的：不停服务的话 Restart=always 会把旧的固定隧道拉回来
                if [ -f /etc/systemd/system/argo.service ] && command -v systemctl > /dev/null 2>&1; then
                    systemctl stop argo > /dev/null 2>&1
                    systemctl disable argo > /dev/null 2>&1
                    rm -f /etc/systemd/system/argo.service
                    systemctl daemon-reload
                fi
                if [ -f /etc/init.d/argo ] && command -v rc-service > /dev/null 2>&1; then
                    rc-service argo stop > /dev/null 2>&1
                    rc-update del argo default > /dev/null 2>&1
                    rm -f /etc/init.d/argo
                fi
                _sb_kill_bin cloudflared "$SINGBOX_FOLDER_PATH/cloudflared"
                start_argo_no_daemon "temp" "" "$_aport"
                if ! wait_and_check_argo "临时"; then
                    # 拉起临时隧道失败：结束残留临时进程并恢复原固定隧道与端口/服务配置
                    _tpid="$(_argo_pid)"
                    if [ -n "$_tpid" ]; then kill -9 "$_tpid" 2> /dev/null || true; fi
                    rm -f "$LOGS_DIR/argo.pid" 2> /dev/null || true
                    local _t_rb_fail=0
                    if [ "$_t_had_argoport" = "1" ]; then
                        sb_write_atomic "$SINGBOX_FOLDER_PATH/argoport" "$_t_old_argoport" > /dev/null 2>&1 || _t_rb_fail=1
                    else
                        rm -f "$SINGBOX_FOLDER_PATH/argoport" 2> /dev/null || _t_rb_fail=1
                    fi
                    if [ -n "$_tbak" ]; then
                        for _f in tunnel.yml tunnel.json sbargotoken argo_domain; do
                            if [ -e "$_tbak/$_f" ]; then
                                cp -p "$_tbak/$_f" "$SINGBOX_FOLDER_PATH/$_f" 2> /dev/null || _t_rb_fail=1
                            else
                                rm -f "$SINGBOX_FOLDER_PATH/$_f" 2> /dev/null || _t_rb_fail=1
                            fi
                        done
                        if [ "$_t_bak_sys" = "1" ] && [ -e "$_tbak/argo.service" ]; then
                            cp -p "$_tbak/argo.service" /etc/systemd/system/argo.service 2> /dev/null || _t_rb_fail=1
                            if command -v systemctl > /dev/null 2>&1; then
                                systemctl daemon-reload > /dev/null 2>&1 || true
                                systemctl enable argo > /dev/null 2>&1 || true
                                systemctl restart argo > /dev/null 2>&1 || true
                            fi
                        fi
                        if [ "$_t_bak_openrc" = "1" ] && [ -e "$_tbak/argo.init" ]; then
                            cp -p "$_tbak/argo.init" /etc/init.d/argo 2> /dev/null || _t_rb_fail=1
                            chmod +x /etc/init.d/argo 2> /dev/null || true
                            if command -v rc-service > /dev/null 2>&1; then
                                rc-update add argo default > /dev/null 2>&1 || true
                                rc-service argo restart > /dev/null 2>&1 || true
                            fi
                        fi
                        if [ -s "$SINGBOX_FOLDER_PATH/sbargotoken" ]; then
                            export ARGO_AUTH="$(tr -d '\r\n' < "$SINGBOX_FOLDER_PATH/sbargotoken" 2> /dev/null)"
                            export ARGO_MODE="token"
                        elif [ -s "$SINGBOX_FOLDER_PATH/tunnel.yml" ]; then
                            export ARGO_MODE="json"
                        fi
                        if [ -s "$SINGBOX_FOLDER_PATH/argo_domain" ]; then
                            export ARGO_DOMAIN="$(tr -d '\r\n' < "$SINGBOX_FOLDER_PATH/argo_domain" 2> /dev/null)"
                        fi
                        if [ "$_t_rb_fail" = "0" ]; then
                            rm -rf "$_tbak"
                            red "❌ 临时 Argo 隧道未能就绪，已恢复原固定隧道配置并尝试重启服务"
                        else
                            red "❌ 临时 Argo 隧道未能就绪，恢复原固定隧道配置部分失败；备份保留在：${_tbak}"
                            yellow "   请手动从该目录恢复 tunnel.yml / tunnel.json / sbargotoken / argo_domain 及服务单元"
                        fi
                    else
                        if [ "$_t_rb_fail" = "0" ]; then
                            red "❌ 临时 Argo 隧道未能就绪，已恢复原 Argo 端口配置"
                        else
                            red "❌ 临时 Argo 隧道未能就绪，且恢复原 Argo 端口配置失败"
                        fi
                    fi
                    menu_pause
                    continue
                fi
                [ -n "$_tbak" ] && rm -rf "$_tbak"
                if ! ensure_nginx_if_needed > /dev/null 2>&1; then
                    yellow "⚠️ 沙箱 Nginx 未就绪，Argo 回源可能不可用（详见 nginx 错误日志）"
                fi
                local _fw_ok=1
                refresh_firewall_rules || _fw_ok=0
                if ! refresh_sb_and_sub; then
                    red "❌ 临时 Argo 隧道已启动，但节点/订阅刷新或服务重启失败，请检查上方提示/日志"
                    menu_pause; continue
                fi
                if [ "$_fw_ok" != "1" ]; then
                    red "❌ 临时 Argo 隧道已启动，但防火墙规则刷新失败（端口可能未放行），请检查上方提示/日志"
                    menu_pause; continue
                fi
                green "✅ 切换临时 Argo 隧道操作已完成！"
                echo ""
                print_sub_url_block
                menu_pause
                ;;
            3)
                # 1) 先停服务托管：否则 Restart=always / supervise-daemon 5 秒后又拉起来
                if [ -f /etc/systemd/system/argo.service ] && command -v systemctl > /dev/null 2>&1; then
                    systemctl stop argo > /dev/null 2>&1
                    systemctl disable argo > /dev/null 2>&1
                    rm -f /etc/systemd/system/argo.service
                    systemctl daemon-reload
                fi
                if [ -f /etc/init.d/argo ] && command -v rc-service > /dev/null 2>&1; then
                    rc-service argo stop > /dev/null 2>&1
                    rc-update del argo default > /dev/null 2>&1
                    rm -f /etc/init.d/argo
                fi
                # 2) 临时隧道是 nohup 起的，直接结束进程
                _sb_kill_bin cloudflared "$SINGBOX_FOLDER_PATH/cloudflared"
                # 3) 清理凭据 + 协议清单：argo/vlvm 不清掉的话 need_argo() 仍为真，
                #    nginx 会继续按「有 argo」生成配置，节点也还会输出 argo 域名
                #    argoport 也必须删掉：否则看门狗看到 argoport 仍在，会把临时隧道重新拉起来
                rm -f "$SINGBOX_FOLDER_PATH/tunnel.yml" "$SINGBOX_FOLDER_PATH/tunnel.json" \
                    "$SINGBOX_FOLDER_PATH/sbargotoken" "$SINGBOX_FOLDER_PATH/argo_domain" \
                    "$SINGBOX_FOLDER_PATH/argo" "$SINGBOX_FOLDER_PATH/vlvm" \
                    "$SINGBOX_FOLDER_PATH/argoport" "$LOGS_DIR/argo.pid" "$LOGS_DIR/argo.log"
                rm -f "$SINGBOX_FOLDER_PATH"/argo_*_cf_host "$SINGBOX_FOLDER_PATH"/argo_*_cf_pt \
                    "$SINGBOX_FOLDER_PATH"/argo_*_proto 2> /dev/null
                unset argo ARGO_DOMAIN ARGO_AUTH agn agk
                # argoport 已删，_eff_argo_pt 回落到默认端口：按当前真实需求（订阅/其它 Argo/CDN 回源）
                # 重配 Nginx；若都不再需要则由 ensure_nginx_if_needed 停服、清理旧订阅入口并取消托管自启
                local _ngx_ok=1 _fw_ok=1
                ensure_nginx_if_needed > /dev/null 2>&1 || _ngx_ok=0
                refresh_firewall_rules || _fw_ok=0
                if ! refresh_sb_and_sub; then
                    red "❌ Argo 隧道已取消，但节点/订阅刷新或服务重启失败，请检查上方提示/日志"
                    menu_pause; continue
                fi
                if [ "$_ngx_ok" != "1" ]; then
                    red "❌ Argo 隧道已取消，但沙箱 Nginx 配置更新/停用失败（旧入口可能仍可用），请检查 $SB_NGINX_DIR/logs/error.log"
                    menu_pause; continue
                fi
                if [ "$_fw_ok" != "1" ]; then
                    red "❌ Argo 隧道已取消，但防火墙规则刷新失败（端口可能未放行），请检查上方提示/日志"
                    menu_pause; continue
                fi
                green "✅ 取消使用 Argo 隧道操作已完成（服务已停用，协议清单已清理）！"
                echo ""
                print_sub_url_block
                menu_pause
                ;;
            *) yellow "无效选项"; menu_pause ;;
        esac
    done
}

# Argo 协议开关变化后：按当前 need_argo/订阅/ws_cdn 重配或停用 Nginx、刷新防火墙，
# 再重建节点并重启 sing-box（只刷新节点会漏掉 nginx 未启动/旧端口未放行/不再需要时未停服）
_refresh_argo_proto_change() {
    local _ngx_ok=1 _fw_ok=1 _sub_ok=1
    # 打开/关闭协议后要让隧道进程状态同步：全部关闭时停掉旧隧道并取消开机自启，
    # 重新启用而隧道未运行时再恢复/拉起（否则旧隧道继续暴露，或重新启用后隧道不回来）
    if ! need_argo; then
        _sb_stop_argo_runtime
        if [ -f /etc/systemd/system/argo.service ] && command -v systemctl > /dev/null 2>&1; then
            systemctl disable argo > /dev/null 2>&1 || true
        fi
        if [ -f /etc/init.d/argo ] && command -v rc-update > /dev/null 2>&1; then
            rc-update del argo default > /dev/null 2>&1 || true
        fi
    elif { [ -s "$SINGBOX_FOLDER_PATH/tunnel.yml" ] || [ -s "$SINGBOX_FOLDER_PATH/sbargotoken" ] || [ -s "$SINGBOX_FOLDER_PATH/argoport" ]; } \
        && ! _fixed_argo_running && [ -z "$(_argo_pid)" ]; then
        if [ -f /etc/systemd/system/argo.service ] && command -v systemctl > /dev/null 2>&1; then
            systemctl enable argo > /dev/null 2>&1 || true
        fi
        if [ -f /etc/init.d/argo ] && command -v rc-update > /dev/null 2>&1; then
            rc-update add argo default > /dev/null 2>&1 || true
        fi
        argorestart || true
    fi
    ensure_nginx_if_needed > /dev/null 2>&1 || _ngx_ok=0
    refresh_firewall_rules || _fw_ok=0
    refresh_sb_and_sub || _sub_ok=0
    if [ "$_ngx_ok" != "1" ]; then
        red "❌ 沙箱 Nginx 准备/停用失败（Argo 回源入口可能不可用），请检查 $SB_NGINX_DIR/logs/error.log"
    fi
    if [ "$_fw_ok" != "1" ]; then
        red "❌ 防火墙规则刷新失败（端口可能未放行），请检查上方提示/日志"
    fi
    if [ "$_sub_ok" != "1" ]; then
        red "❌ Argo 协议已更新，但节点/订阅刷新或服务重启失败，请检查上方提示/日志"
    fi
    [ "$_ngx_ok" = "1" ] && [ "$_fw_ok" = "1" ] && [ "$_sub_ok" = "1" ]
}

# 切换 Argo 使用协议（Vmess-WS-TLS / Trojan-WS-TLS / Vless-WS-TLS，多选可任意组合）
edit_argo_protocol_menu() {
    local _tmp
    while true; do
        clear
        green "========= [4][5] 节点配置修改 → 切换 Argo 使用协议（可多选） ========="
        echo ""
        _vlvm_show="$(argo_proto_list)"
        green "  当前走 Argo 的协议: ${_vlvm_show:-未设置}"
        echo ""
        green "  1) Vmess-WS-TLS (Argo)   [$(argo_proto_enabled vmess && echo 已启用 || echo 未启用)]"
        green "  2) Trojan-WS-TLS (Argo)  [$(argo_proto_enabled trojan && echo 已启用 || echo 未启用)]"
        green "  3) Vless-WS-TLS (Argo)   [$(argo_proto_enabled vless && echo 已启用 || echo 未启用)]"
        purple "  0) 返回上级菜单"
        reading "输入编号切换启用/停用（可每次一个，多选可多次进入）: " _tmp
        case "$_tmp" in
            0) return ;;
            1)
                if ! sb_inbound_exists "vmess-sb"; then
                    red "❌ 未安装 Vmess-WS 协议，无法启用。"; menu_pause; continue
                fi
                if argo_proto_enabled vmess; then
                    if ! _set_argo_proto vmess off; then
                        red "❌ 写入 Argo 协议列表失败，Vmess-WS-TLS 未移除"
                        menu_pause; continue
                    fi
                    green "✅ 已从 Argo 移除 Vmess-WS-TLS"
                else
                    if ! _set_argo_proto vmess on; then
                        red "❌ 写入 Argo 协议列表失败，Vmess-WS-TLS 未加入"
                        menu_pause; continue
                    fi
                    green "✅ 已加入 Argo：Vmess-WS-TLS"
                    if [ ! -s "$SINGBOX_FOLDER_PATH/tunnel.yml" ] && [ ! -s "$SINGBOX_FOLDER_PATH/sbargotoken" ] && [ ! -s "$SINGBOX_FOLDER_PATH/argoport" ]; then
                        yellow "⚠️ 尚未配置 Argo 隧道，请到 [4][4] 选择固定/临时隧道并填写凭据"
                    fi
                fi
                if ! _refresh_argo_proto_change; then
                    menu_pause; continue
                fi
                menu_pause
                ;;
            2)
                if ! sb_inbound_exists "trojan-ws-sb"; then
                    red "❌ 未安装 Trojan-WS 协议，无法启用。"; menu_pause; continue
                fi
                if argo_proto_enabled trojan; then
                    if ! _set_argo_proto trojan off; then
                        red "❌ 写入 Argo 协议列表失败，Trojan-WS-TLS 未移除"
                        menu_pause; continue
                    fi
                    green "✅ 已从 Argo 移除 Trojan-WS-TLS"
                else
                    if ! _set_argo_proto trojan on; then
                        red "❌ 写入 Argo 协议列表失败，Trojan-WS-TLS 未加入"
                        menu_pause; continue
                    fi
                    green "✅ 已加入 Argo：Trojan-WS-TLS"
                    if [ ! -s "$SINGBOX_FOLDER_PATH/tunnel.yml" ] && [ ! -s "$SINGBOX_FOLDER_PATH/sbargotoken" ] && [ ! -s "$SINGBOX_FOLDER_PATH/argoport" ]; then
                        yellow "⚠️ 尚未配置 Argo 隧道，请到 [4][4] 选择固定/临时隧道并填写凭据"
                    fi
                fi
                if ! _refresh_argo_proto_change; then
                    menu_pause; continue
                fi
                menu_pause
                ;;
            3)
                if ! sb_inbound_exists "vless-ws-sb"; then
                    red "❌ 未安装 Vless-WS 协议，无法启用。"; menu_pause; continue
                fi
                if argo_proto_enabled vless; then
                    if ! _set_argo_proto vless off; then
                        red "❌ 写入 Argo 协议列表失败，Vless-WS-TLS 未移除"
                        menu_pause; continue
                    fi
                    green "✅ 已从 Argo 移除 Vless-WS-TLS"
                else
                    if ! _set_argo_proto vless on; then
                        red "❌ 写入 Argo 协议列表失败，Vless-WS-TLS 未加入"
                        menu_pause; continue
                    fi
                    green "✅ 已加入 Argo：Vless-WS-TLS"
                    if [ ! -s "$SINGBOX_FOLDER_PATH/tunnel.yml" ] && [ ! -s "$SINGBOX_FOLDER_PATH/sbargotoken" ] && [ ! -s "$SINGBOX_FOLDER_PATH/argoport" ]; then
                        yellow "⚠️ 尚未配置 Argo 隧道，请到 [4][4] 选择固定/临时隧道并填写凭据"
                    fi
                fi
                if ! _refresh_argo_proto_change; then
                    menu_pause; continue
                fi
                menu_pause
                ;;
            *) yellow "无效选项"; menu_pause ;;
        esac
    done
}

# 修改 Argo 某一协议启用状态并落盘 argo 列表/每协议标记（_set_argo_proto <proto> <on|off>）
_set_argo_proto() {
    local p="$1" act="$2" new=""
    # 与 argo_proto_list / need_argo 一致：环境变量优先于落盘文件
    new="$(argo_proto_list)"
    if [ "$act" = "on" ]; then
        case ",$new," in
            *",$p,"*) : ;;
            *) new="$new,$p" ;;
        esac
    else
        local kept=""
        for _sp in vmess vless trojan; do
            [ "$_sp" = "$p" ] && continue
            case ",$new," in *",$_sp,"*) kept="$kept,$_sp" ;; esac
        done
        new="${kept#,}"
    fi
    new="$(printf '%s' "$new" | tr ',' '\n' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//' | sed '/^$/d' | sort -u | paste -sd, -)"
    new="${new#,}"

    # 多文件写入前先备份现有值：中途任一步失败都恢复原协议列表/标记/vlvm/环境变量，
    # 避免界面报「写入失败，未加入/未移除」但实际已有文件被改掉
    local _rb_dir="" _old_argo_env="${argo:-}" _had_argo_env=0
    [ -n "${argo+x}" ] && _had_argo_env=1
    _rb_dir="$(mktemp -d 2> /dev/null)" || _rb_dir=""
    if [ -z "$_rb_dir" ] || [ ! -d "$_rb_dir" ]; then
        red "❌ 无法创建 Argo 协议配置备份目录，本次未修改"
        return 1
    fi
    local _bf _bak_ok=1
    for _bf in argo vlvm argo_vmess_proto argo_vless_proto argo_trojan_proto; do
        if [ -e "$SINGBOX_FOLDER_PATH/$_bf" ]; then
            cp -p "$SINGBOX_FOLDER_PATH/$_bf" "$_rb_dir/$_bf" 2> /dev/null || { _bak_ok=0; break; }
        fi
    done
    if [ "$_bak_ok" != "1" ]; then
        rm -rf "$_rb_dir" 2> /dev/null
        red "❌ 备份原 Argo 协议配置失败，本次未修改"
        return 1
    fi
    _set_argo_proto_rollback() {
        local _rf _rb_fail=0
        for _rf in argo vlvm argo_vmess_proto argo_vless_proto argo_trojan_proto; do
            if [ -e "$_rb_dir/$_rf" ]; then
                cp -p "$_rb_dir/$_rf" "$SINGBOX_FOLDER_PATH/$_rf" 2> /dev/null || _rb_fail=1
            else
                rm -f "$SINGBOX_FOLDER_PATH/$_rf" 2> /dev/null || _rb_fail=1
            fi
        done
        if [ "$_had_argo_env" = "1" ]; then
            export argo="$_old_argo_env"
        else
            unset argo
        fi
        return "$_rb_fail"
    }
    _set_argo_proto_fail() {
        if _set_argo_proto_rollback; then
            rm -rf "$_rb_dir" 2> /dev/null
            red "$1，已恢复原 Argo 协议配置"
        else
            red "$1，且回滚原配置失败；备份保留在：${_rb_dir}"
        fi
        return 1
    }

    if [ -n "$new" ]; then
        if ! sb_write_atomic "$SINGBOX_FOLDER_PATH/argo" "$new"; then
            _set_argo_proto_fail "❌ 写入 Argo 协议列表失败：$SINGBOX_FOLDER_PATH/argo"
            return 1
        fi
        # 同步到环境变量：argo_proto_list / need_argo 都是「环境变量优先」，
        # 不同步的话本次会话里改完不生效（要重开脚本才行）
        export argo="$new"
    else
        if ! rm -f "$SINGBOX_FOLDER_PATH/argo" 2> /dev/null; then
            _set_argo_proto_fail "❌ 清除 Argo 协议列表失败：$SINGBOX_FOLDER_PATH/argo"
            return 1
        fi
        # 关掉最后一个协议时也要清掉环境变量，否则 need_argo 仍命中旧值、节点继续输出 Argo
        unset argo
    fi
    for _pp in vmess vless trojan; do
        if printf '%s' "$new" | grep -qw "$_pp"; then
            if ! sb_write_atomic "$SINGBOX_FOLDER_PATH/argo_${_pp}_proto" "on"; then
                _set_argo_proto_fail "❌ 写入协议标记文件失败：$SINGBOX_FOLDER_PATH/argo_${_pp}_proto"
                return 1
            fi
        else
            if ! rm -f "$SINGBOX_FOLDER_PATH/argo_${_pp}_proto" 2> /dev/null; then
                _set_argo_proto_fail "❌ 清除协议标记文件失败：$SINGBOX_FOLDER_PATH/argo_${_pp}_proto"
                return 1
            fi
        fi
    done
    # 同步旧 vlvm（兼容旧逻辑：保留任一协议，首字母大写；不用 GNU sed 的 \U，兼容 busybox）
    if [ -n "$new" ]; then
        local _first_vlvm="" _first_vlvm_cap=""
        _first_vlvm="$(printf '%s' "$new" | tr ',' '\n' | head -n1)"
        _first_vlvm_cap="$(printf '%s' "${_first_vlvm:0:1}" | tr '[:lower:]' '[:upper:]')${_first_vlvm:1}"
        if ! sb_write_atomic "$SINGBOX_FOLDER_PATH/vlvm" "$_first_vlvm_cap"; then
            _set_argo_proto_fail "❌ 写入 vlvm 文件失败：$SINGBOX_FOLDER_PATH/vlvm"
            return 1
        fi
    else
        if ! rm -f "$SINGBOX_FOLDER_PATH/vlvm" 2> /dev/null; then
            _set_argo_proto_fail "❌ 清除 vlvm 文件失败：$SINGBOX_FOLDER_PATH/vlvm"
            return 1
        fi
    fi
    rm -rf "$_rb_dir" 2> /dev/null || true
    unset _sp _pp
    return 0
}

# ================== WS-CDN 回源协议开关 ==================
# 该协议是否已启用 CDN 回源（以 sb.json 里的独立 inbound 为准，避免文件与配置不一致）
_ws_cdn_proto_enabled() {
    local t=""
    case "$1" in
        vmess)  t="vmess-ws-cdn-sb" ;;
        vless)  t="vless-ws-cdn-sb" ;;
        trojan) t="trojan-ws-cdn-sb" ;;
        *) return 1 ;;
    esac
    [ -s "$SINGBOX_FOLDER_PATH/sb.json" ] || return 1
    jq -e --arg t "$t" 'any(.inbounds[]?; .tag==$t)' "$SINGBOX_FOLDER_PATH/sb.json" > /dev/null 2>&1
}

# 修改 WS-CDN 回源协议启用状态（_set_ws_cdn_proto <vmess|vless|trojan> <on|off>）
# 与 Argo 不同：CDN 回源是独立 inbound（*-ws-cdn-sb）+ 独立端口文件 + 独立 nginx location，
# 所以开启要补 inbound/端口文件，关闭要删掉它们，再按端口文件重生成 nginx 配置。
_set_ws_cdn_proto() {
    local p="$1" act="$2" new="" tag="" portf="" _uuid="" _port="" tmpj="" kept="" _sp="" _on=0
    local _old_ws="" _had_portf=0 _old_port="" _inbound_added=0
    case "$p" in
        vmess)  tag="vmess-ws-cdn-sb";  portf="port_vmess_ws_cdn" ;;
        vless)  tag="vless-ws-cdn-sb";  portf="port_vless_ws_cdn" ;;
        trojan) tag="trojan-ws-cdn-sb"; portf="port_trojan_ws_cdn" ;;
        *) red "❌ 未知协议: ${p}"; return 1 ;;
    esac
    _uuid="$(cat "$SINGBOX_FOLDER_PATH/uuid" 2> /dev/null | tr -d '\r\n')"
    [ -n "$_uuid" ] || { red "❌ 读取 uuid 失败"; return 1; }

    # 1) 更新 ws_cdn 列表文件（逗号分隔、去重、去空项）
    # 优先沿用当前生效值（环境变量优先于落盘文件），避免菜单切换时丢掉另一来源里的协议
    new="$(ws_cdn_val ws_cdn 2> /dev/null)"
    if [ "$act" = "on" ]; then
        case ",$new," in *",$p,"*) : ;; *) new="$new,$p" ;; esac
    else
        for _sp in vmess vless trojan; do
            [ "$_sp" = "$p" ] && continue
            case ",$new," in *",$_sp,"*) kept="$kept,$_sp" ;; esac
        done
        new="${kept#,}"
    fi
    new="$(printf '%s' "$new" | tr ',' '\n' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//' | sed '/^$/d' | sort -u | paste -sd, -)"
    new="${new#,}"
    _old_ws="$(ws_cdn_val ws_cdn 2> /dev/null)"
    if [ -s "$SINGBOX_FOLDER_PATH/$portf" ]; then
        _had_portf=1
        _old_port="$(tr -d '\r\n' < "$SINGBOX_FOLDER_PATH/$portf" 2> /dev/null)"
    fi

    # 2) 增删 CDN inbound（幂等：已存在就不再追加，避免 sing-box 因重复 tag 起不来）
    tmpj="$SINGBOX_FOLDER_PATH/.sb.tmp.$$"
    if [ "$act" = "on" ]; then
        if _ws_cdn_proto_enabled "$p"; then
            _on=1
        fi
        if [ "$_on" = "1" ] && [ "$_had_portf" = "0" ]; then
            # inbound 已在但端口文件丢失：从 sb.json 回填，保证 nginx 能生成对应 location
            _port="$(jq -r --arg t "$tag" '.inbounds[]? | select(.tag==$t) | .listen_port // empty' "$SINGBOX_FOLDER_PATH/sb.json" 2> /dev/null | head -n1)"
            if [ -n "$_port" ]; then
                sb_write_atomic "$SINGBOX_FOLDER_PATH/$portf" "$_port" || {
                    red "❌ 写入 CDN 回源端口文件失败：$SINGBOX_FOLDER_PATH/$portf"
                    return 1
                }
            fi
        fi
        if [ "$_on" -eq 0 ]; then
            _port="$(cat "$SINGBOX_FOLDER_PATH/$portf" 2> /dev/null | tr -d '\r\n')"
            [ -n "$_port" ] || rand_port _port
            if ! sb_write_atomic "$SINGBOX_FOLDER_PATH/$portf" "$_port"; then
                red "❌ 写入 CDN 回源端口文件失败：$SINGBOX_FOLDER_PATH/$portf"
                return 1
            fi
            case "$p" in
                vmess)
                    sbj_jq_write "$tmpj" --arg port "$_port" --arg uuid "$_uuid" '
                        .inbounds += [{type:"vmess", tag:"vmess-ws-cdn-sb", listen:"::",
                          listen_port:($port|tonumber), users:[{uuid:$uuid, alterId:0}],
                          transport:{type:"ws", path:"/\($uuid)-vm-cdn"}}]' "$SINGBOX_FOLDER_PATH/sb.json" ;;
                vless)
                    sbj_jq_write "$tmpj" --arg port "$_port" --arg uuid "$_uuid" '
                        .inbounds += [{type:"vless", tag:"vless-ws-cdn-sb", listen:"::",
                          listen_port:($port|tonumber), users:[{uuid:$uuid}],
                          transport:{type:"ws", path:"/\($uuid)-vl-cdn"}}]' "$SINGBOX_FOLDER_PATH/sb.json" ;;
                trojan)
                    sbj_jq_write "$tmpj" --arg port "$_port" --arg uuid "$_uuid" '
                        .inbounds += [{type:"trojan", tag:"trojan-ws-cdn-sb", listen:"::",
                          listen_port:($port|tonumber), users:[{password:$uuid}],
                          transport:{type:"ws", path:"/\($uuid)-tr-cdn"}}]' "$SINGBOX_FOLDER_PATH/sb.json" ;;
            esac
            if ! sbj_save "$tmpj"; then
                rm -f "$tmpj" 2> /dev/null
                if [ "$_had_portf" = "1" ]; then
                    sb_write_atomic "$SINGBOX_FOLDER_PATH/$portf" "$_old_port" > /dev/null 2>&1 || true
                else
                    rm -f "$SINGBOX_FOLDER_PATH/$portf" 2> /dev/null || true
                fi
                red "❌ 写入 sb.json 失败"
                return 1
            fi
            _inbound_added=1
            yellow "  ↳ ${p}-WS-CDN 回源端口(本地, 随机)：${_port}"
        fi
    fi

    # 3) 回源必须经 nginx：开启时先让 nginx 就绪，失败则回滚本次改动；
    #    关闭时同步移除 nginx location 并重载，失败要明确报错而不是静默成功
    export ws_cdn="$new"
    if [ "$act" = "on" ]; then
        if ! ensure_nginx_if_needed > /dev/null 2>&1; then
            local _rb_fail=0
            if [ "$_inbound_added" = "1" ]; then
                if sbj_jq_write "$tmpj" --arg t "$tag" 'del(.inbounds[] | select(.tag==$t))' "$SINGBOX_FOLDER_PATH/sb.json" 2> /dev/null \
                    && sbj_save "$tmpj" > /dev/null 2>&1; then
                    _inbound_added=0
                else
                    _rb_fail=1
                fi
                rm -f "$tmpj" 2> /dev/null || true
            fi
            if [ "$_had_portf" = "1" ]; then
                sb_write_atomic "$SINGBOX_FOLDER_PATH/$portf" "$_old_port" > /dev/null 2>&1 || _rb_fail=1
            else
                rm -f "$SINGBOX_FOLDER_PATH/$portf" 2> /dev/null || _rb_fail=1
            fi
            export ws_cdn="$_old_ws"
            # 回滚本次配置后，Nginx 也要回到旧开关对应的状态：需要则重配重载，不需要则停服清理
            ensure_nginx_if_needed > /dev/null 2>&1 || true
            if [ "$_rb_fail" = "0" ]; then
                red "❌ Nginx 准备失败，CDN 回源未开启（已回滚本次配置改动）"
            else
                red "❌ Nginx 准备失败，CDN 回源未开启（回滚未完全成功，请检查 sb.json 中是否残留 ${tag} inbound 及 ${portf}）"
            fi
            return 1
        fi
        if [ -n "$new" ]; then
            if ! sb_write_atomic "$SINGBOX_FOLDER_PATH/ws_cdn" "$new"; then
                # 回滚：删掉本次新增的 inbound / 端口文件，并把 nginx 配置恢复成旧列表
                local _rb_fail=0
                if [ "$_inbound_added" = "1" ]; then
                    if sbj_jq_write "$tmpj" --arg t "$tag" 'del(.inbounds[] | select(.tag==$t))' "$SINGBOX_FOLDER_PATH/sb.json" 2> /dev/null \
                        && sbj_save "$tmpj" > /dev/null 2>&1; then
                        _inbound_added=0
                    else
                        _rb_fail=1
                    fi
                    rm -f "$tmpj" 2> /dev/null || true
                fi
                if [ "$_had_portf" = "1" ]; then
                    sb_write_atomic "$SINGBOX_FOLDER_PATH/$portf" "$_old_port" > /dev/null 2>&1 || _rb_fail=1
                else
                    rm -f "$SINGBOX_FOLDER_PATH/$portf" 2> /dev/null || _rb_fail=1
                fi
                export ws_cdn="$_old_ws"
                ensure_nginx_if_needed > /dev/null 2>&1 || true
                if [ "$_rb_fail" = "0" ]; then
                    red "❌ 写入 ws_cdn 文件失败，CDN 回源未开启（已回滚本次配置改动）"
                else
                    red "❌ 写入 ws_cdn 文件失败，CDN 回源未开启（回滚未完全成功，请检查 sb.json 中是否残留 ${tag} inbound 及 ${portf}）"
                fi
                return 1
            fi
        else
            rm -f "$SINGBOX_FOLDER_PATH/ws_cdn" 2> /dev/null || { red "❌ 清除 ws_cdn 文件失败"; export ws_cdn="$_old_ws"; return 1; }
        fi
    else
        # 关闭时先更新 ws_cdn 开关文件：失败则核心配置完全未动，直接返回即可
        if [ -n "$new" ]; then
            if ! sb_write_atomic "$SINGBOX_FOLDER_PATH/ws_cdn" "$new"; then
                red "❌ 写入 ws_cdn 文件失败"
                export ws_cdn="$_old_ws"
                return 1
            fi
        else
            if ! rm -f "$SINGBOX_FOLDER_PATH/ws_cdn" 2> /dev/null; then
                red "❌ 清除 ws_cdn 文件失败"
                export ws_cdn="$_old_ws"
                return 1
            fi
        fi
        # 再删 inbound / 端口文件：删 inbound 失败时回滚 ws_cdn 文件，避免「列表已关但 inbound 仍在」
        if _ws_cdn_proto_enabled "$p"; then
            if ! sbj_jq_write "$tmpj" --arg t "$tag" 'del(.inbounds[] | select(.tag==$t))' "$SINGBOX_FOLDER_PATH/sb.json" 2> /dev/null \
                || ! sbj_save "$tmpj"; then
                rm -f "$tmpj" 2> /dev/null || true
                local _ws_rb_fail=0
                if [ -n "$_old_ws" ]; then
                    sb_write_atomic "$SINGBOX_FOLDER_PATH/ws_cdn" "$_old_ws" > /dev/null 2>&1 || _ws_rb_fail=1
                else
                    rm -f "$SINGBOX_FOLDER_PATH/ws_cdn" 2> /dev/null || _ws_rb_fail=1
                fi
                export ws_cdn="$_old_ws"
                if [ "$_ws_rb_fail" = "0" ]; then
                    red "❌ 写入 sb.json 失败，CDN 回源未关闭（已回滚 ws_cdn 列表）"
                else
                    red "❌ 写入 sb.json 失败，CDN 回源未关闭（回滚 ws_cdn 列表失败：$SINGBOX_FOLDER_PATH/ws_cdn）"
                fi
                return 1
            fi
        fi
        rm -f "$SINGBOX_FOLDER_PATH/$portf" 2> /dev/null || true
        # 按当前需求重配 nginx：仍需（订阅/Argo/其它 ws_cdn）则重载去掉该 location；
        # 不再需要则由 ensure_nginx_if_needed 统一停服、清理旧订阅入口并取消托管自启
        if [ -x "$SB_NGINX_BIN" ] || _sb_nginx_unit_exists; then
            if ! ensure_nginx_if_needed > /dev/null 2>&1; then
                red "❌ 关闭后 Nginx 配置更新失败，请检查 $SB_NGINX_DIR/logs/error.log"
                return 1
            fi
        fi
    fi
    if ! refresh_firewall_rules; then
        red "❌ 防火墙规则刷新失败（端口可能未放行），请检查上方提示/日志"
        return 1
    fi
    return 0
}

edit_ws_cdn_proto_menu() {
    local _tmp="" _ws_show="" _p="" _h="" _pt="" _npt="" _sni=""
    while true; do
        clear
        green "========= [4][9] 节点配置修改 → WS-CDN 回源协议（可多选） ========="
        echo ""
        _ws_show="$(ws_cdn_val ws_cdn)"
        green "  当前走 CDN 回源的协议: ${_ws_show:-未启用}"
        echo ""
        green "  1) Vmess-WS-CDN   [$(_ws_cdn_proto_enabled vmess && echo 已启用 || echo 未启用)]"
        green "  2) Vless-WS-CDN   [$(_ws_cdn_proto_enabled vless && echo 已启用 || echo 未启用)]"
        green "  3) Trojan-WS-CDN  [$(_ws_cdn_proto_enabled trojan && echo 已启用 || echo 未启用)]"
        echo ""
        yellow "  回源域名 / SNI / CDN 端口在 [4][3] SNI / CDN 设置里改"
        purple "  0) 返回上级菜单"
        reading "输入编号切换启用/停用（每次一个，多选可多次进入）: " _tmp
        case "$_tmp" in
            0) return ;;
            1) _p=vmess ;;
            2) _p=vless ;;
            3) _p=trojan ;;
            *) yellow "无效选项"; sleep 1; continue ;;
        esac
        _npt="$(_eff_nginx_pt)"
        if _ws_cdn_proto_enabled "$_p"; then
            if _set_ws_cdn_proto "$_p" off; then
                green "✅ 已关闭 ${_p} 的 CDN 回源（对应节点已失效）"
            fi
            # 即使 nginx 重载失败也已改掉核心配置，仍按最新配置刷新节点/订阅
            if ! refresh_sb_and_sub; then
                red "❌ CDN 回源配置已更新，但节点/订阅刷新或服务重启失败，请检查上方提示/日志"
            else
                green "  节点链接与订阅已重新生成"
            fi
        else
            local _set_rc=0
            _set_ws_cdn_proto "$_p" on || _set_rc=$?
            if [ "$_set_rc" = "0" ]; then
                green "✅ 已开启 ${_p} 的 CDN 回源"
                _h="$(ws_cdn_val "ws_cdn_${_p}_cf_host")"
                [ -n "$_h" ] || _h="$(ws_cdn_val ws_cdn_cf_host)"
                [ -n "$_h" ] || _h="saas.sin.fan"
                _pt="$(ws_cdn_val "ws_cdn_${_p}_cf_pt")"
                [ -n "$_pt" ] || _pt="$(ws_cdn_val ws_cdn_cf_pt)"
                [ -n "$_pt" ] || _pt="443"
                # 生效 SNI 走 ws_cdn_eff_sni：专属 > 共享 > Argo 域名 > 回源地址（仅域名）
                _explicit_sni="$(ws_cdn_val "ws_cdn_${_p}_sni")"
                [ -n "$_explicit_sni" ] || _explicit_sni="$(ws_cdn_val ws_cdn_sni)"
                _sni="$(ws_cdn_eff_sni "$_p")"
                if [ -z "$_sni" ]; then
                    yellow "  ⚠️ 没配回源域名 SNI、也没有可用的 Argo 隧道域名，TLS 无法校验"
                    yellow "     请先到 [4][3] SNI / CDN 设置里配置回源域名（或专属 ws_cdn_${_p}_sni）"
                elif [ -z "$_explicit_sni" ]; then
                    purple "  未配置回源 SNI，按兜底使用节点 host/SNI：${_sni}"
                fi
                purple "  回源地址: ${_h}:${_pt} → 本机 nginx:${_npt}"
                yellow "  ⚠️ 记得在 Cloudflare 给 ${_h} 配置回源规则指向本机 ${_npt} 端口（或用同一 A 记录 + 回源端口）"
            fi
            # 即使 _set 在核心配置生效后的收尾步骤（如刷新防火墙）失败，也要按最新配置刷新节点/订阅，避免残留旧链接
            if ! refresh_sb_and_sub; then
                red "❌ CDN 回源配置已更新，但节点/订阅刷新或服务重启失败，请检查上方提示/日志"
            elif [ "$_set_rc" = "0" ]; then
                green "  节点链接与订阅已重新生成"
            fi
        fi
        menu_pause
    done
}

# ================== Socks5 IP白名单管理 ==================
# 重建白名单：先清除旧的 iptables 规则，再重新插入（复用统一刷新函数）
_rebuild_socks5_whitelist_rules() {
    refresh_firewall_rules
}

edit_socks5_whitelist_menu() {
    local _ch _wl_bad
    while true; do
        clear
        green "========= Socks5 IP白名单管理 ========="
        echo ""

        # 显示当前状态
        local _wl_flag=""
        local _wl_ips=""
        [ -s "$SINGBOX_FOLDER_PATH/socks5_wl_flag" ] && _wl_flag=$(cat "$SINGBOX_FOLDER_PATH/socks5_wl_flag" | tr -d '\r\n')
        [ -s "$SINGBOX_FOLDER_PATH/socks5_ips" ] && _wl_ips="$(_socks5_norm_ips "$(cat "$SINGBOX_FOLDER_PATH/socks5_ips" 2>/dev/null)")"

        if is_true "$_wl_flag"; then
            green "  当前状态：✅ 已开启"
            if [ -n "$_wl_ips" ]; then
                green "  白名单IP：${_wl_ips}"
            else
                yellow "  白名单IP：（空，等同于关闭）"
            fi
        else
            yellow "  当前状态：❌ 未开启（所有IP均可访问）"
        fi
        echo ""
        green "  1) 开启白名单"
        green "  2) 关闭白名单"
        green "  3) 修改白名单IP列表"
        green "  4) 查看当前白名单IP"
        purple "  0) 返回上级菜单"
        reading "请输入选择: " _ch
        case "$_ch" in
            0) return ;;
            1)
                if [ -s "$SINGBOX_FOLDER_PATH/socks5_ips" ] && [ -n "$_wl_ips" ]; then
                    _wl_bad="$(_socks5_invalid_ip_list "$_wl_ips")"
                    if [ -n "$_wl_bad" ]; then
                        red "❌ 当前白名单 IP 列表含非法项：${_wl_bad}，未开启白名单"
                        yellow "   请先在「3) 修改白名单IP列表」中修正"
                        menu_pause
                        continue
                    fi
                    if ! sb_write_atomic "$SINGBOX_FOLDER_PATH/socks5_wl_flag" "true"; then
                        red "❌ 写入白名单开关文件失败，白名单未开启"
                        menu_pause; continue
                    fi
                    export socks5_wl_flag="true"
                    if _rebuild_socks5_whitelist_rules; then
                        if ! sbrestart; then
                            red "❌ 白名单已生效，但 sing-box 重启失败，请检查上方提示/日志"
                            menu_pause; continue
                        fi
                        green "✅ Socks5 IP白名单已开启"
                    else
                        sb_write_atomic "$SINGBOX_FOLDER_PATH/socks5_wl_flag" "false" > /dev/null 2>&1 || true
                        export socks5_wl_flag="false"
                        _rebuild_socks5_whitelist_rules > /dev/null 2>&1 || true
                        red "❌ Socks5 IP白名单规则写入失败（可能缺少 iptables 或权限不足），已保持关闭"
                    fi
                else
                    if ! sb_write_atomic "$SINGBOX_FOLDER_PATH/socks5_wl_flag" "true"; then
                        red "❌ 写入白名单开关文件失败，白名单未开启"
                        menu_pause; continue
                    fi
                    export socks5_wl_flag="true"
                    _rebuild_socks5_whitelist_rules || true
                    yellow "⚠️ 白名单已开启，但IP列表为空，请先设置白名单IP"
                    green "   设置后才会生效"
                fi
                menu_pause
                ;;
            2)
                if ! sb_write_atomic "$SINGBOX_FOLDER_PATH/socks5_wl_flag" "false"; then
                    red "❌ 写入白名单开关文件失败，白名单未关闭"
                    menu_pause; continue
                fi
                export socks5_wl_flag="false"
                if ! _rebuild_socks5_whitelist_rules; then
                    red "❌ Socks5 白名单已关闭，但防火墙规则刷新失败，请检查上方提示/日志"
                    menu_pause; continue
                fi
                if ! sbrestart; then
                    red "❌ 白名单已关闭，但 sing-box 重启失败，请检查上方提示/日志"
                    menu_pause; continue
                fi
                green "✅ Socks5 IP白名单已关闭（所有IP均可访问）"
                menu_pause
                ;;
            3)
                echo ""
                yellow "请输入允许访问Socks5的IP地址（支持IP和CIDR）"
                yellow "多个IP用逗号分隔，如：1.2.3.4,5.6.7.0/24,10.0.0.1"
                yellow "留空则清除所有白名单IP"
                local _input=""
                reading "白名单IP: " _input
                # 先归一化：纯空白输入应视为「清空」，不能落盘成空列表却把白名单开关置为 true
                _input="$(_socks5_norm_ips "$_input")"
                # 修改两个文件前先快照，第二步写入失败时回滚，避免「IP 文件已变、开关文件仍是旧值」
                local _old_ips="" _had_ips=0 _old_wl_flag="" _had_wl_flag=0
                if [ -s "$SINGBOX_FOLDER_PATH/socks5_ips" ]; then
                    _old_ips="$(cat "$SINGBOX_FOLDER_PATH/socks5_ips" 2> /dev/null)"
                    _had_ips=1
                fi
                if [ -s "$SINGBOX_FOLDER_PATH/socks5_wl_flag" ]; then
                    _old_wl_flag="$(cat "$SINGBOX_FOLDER_PATH/socks5_wl_flag" 2> /dev/null | tr -d '\r\n')"
                    _had_wl_flag=1
                fi
                if [ -n "$_input" ]; then
                    _wl_bad="$(_socks5_invalid_ip_list "$_input")"
                    if [ -n "$_wl_bad" ]; then
                        red "❌ 白名单 IP 格式非法：${_wl_bad}（支持 IPv4/IPv6 与 CIDR），未保存"
                        menu_pause
                        continue
                    fi
                    if ! sb_write_atomic "$SINGBOX_FOLDER_PATH/socks5_ips" "$_input" \
                        || ! sb_write_atomic "$SINGBOX_FOLDER_PATH/socks5_wl_flag" "true"; then
                        if [ "$_had_ips" = "1" ]; then
                            sb_write_atomic "$SINGBOX_FOLDER_PATH/socks5_ips" "$_old_ips" > /dev/null 2>&1 || true
                        else
                            rm -f "$SINGBOX_FOLDER_PATH/socks5_ips" 2> /dev/null || true
                        fi
                        if [ "$_had_wl_flag" = "1" ]; then
                            sb_write_atomic "$SINGBOX_FOLDER_PATH/socks5_wl_flag" "$_old_wl_flag" > /dev/null 2>&1 || true
                        else
                            rm -f "$SINGBOX_FOLDER_PATH/socks5_wl_flag" 2> /dev/null || true
                        fi
                        red "❌ 写入白名单文件失败，白名单配置未更新"
                        menu_pause; continue
                    fi
                    export socks5_ips="$_input" socks5_wl_flag="true"
                    green "✅ 白名单IP已更新：${_input}"
                    # 自动开启白名单
                    if _rebuild_socks5_whitelist_rules; then
                        if ! sbrestart; then
                            red "❌ 白名单已生效，但 sing-box 重启失败，请检查上方提示/日志"
                            menu_pause; continue
                        fi
                        green "✅ Socks5 IP白名单已生效"
                    else
                        sb_write_atomic "$SINGBOX_FOLDER_PATH/socks5_wl_flag" "false" > /dev/null 2>&1 || true
                        export socks5_wl_flag="false"
                        _rebuild_socks5_whitelist_rules > /dev/null 2>&1 || true
                        red "❌ 白名单规则写入失败（可能缺少 iptables 或权限不足），已关闭白名单开关"
                    fi
                else
                    if ! rm -f "$SINGBOX_FOLDER_PATH/socks5_ips" 2> /dev/null \
                        || ! sb_write_atomic "$SINGBOX_FOLDER_PATH/socks5_wl_flag" "false"; then
                        if [ "$_had_ips" = "1" ]; then
                            sb_write_atomic "$SINGBOX_FOLDER_PATH/socks5_ips" "$_old_ips" > /dev/null 2>&1 || true
                        else
                            rm -f "$SINGBOX_FOLDER_PATH/socks5_ips" 2> /dev/null || true
                        fi
                        if [ "$_had_wl_flag" = "1" ]; then
                            sb_write_atomic "$SINGBOX_FOLDER_PATH/socks5_wl_flag" "$_old_wl_flag" > /dev/null 2>&1 || true
                        else
                            rm -f "$SINGBOX_FOLDER_PATH/socks5_wl_flag" 2> /dev/null || true
                        fi
                        red "❌ 清空白名单文件失败，白名单配置未更新"
                        menu_pause; continue
                    fi
                    export socks5_ips="" socks5_wl_flag="false"
                    if ! _rebuild_socks5_whitelist_rules; then
                        red "❌ 白名单已关闭，但防火墙规则刷新失败，请检查上方提示/日志"
                        menu_pause; continue
                    fi
                    if ! sbrestart; then
                        red "❌ 白名单已关闭，但 sing-box 重启失败，请检查上方提示/日志"
                        menu_pause; continue
                    fi
                    yellow "白名单IP已清空，白名单已关闭"
                fi
                menu_pause
                ;;
            4)
                echo ""
                if [ -s "$SINGBOX_FOLDER_PATH/socks5_ips" ] && [ -n "$_wl_ips" ]; then
                    green "当前白名单IP列表："
                    printf '%s\n' "$_wl_ips" | tr ',' '\n' | while read -r _ip; do
                        [ -n "$_ip" ] && green "  - $_ip"
                    done
                else
                    yellow "白名单IP列表为空"
                fi
                menu_pause
                ;;
            *) yellow "无效选项"; sleep 1 ;;
        esac
    done
}

# 域名反查真实 IP（多系统兼容：alpine/debian/ubuntu）
# 策略：getent 系列（glibc ahosts=双栈 / busybox hosts）+ dig + host + nslookup 叠加去重，
#       仍无结果时用 DoH（curl+jq 必装）兜底，覆盖 AAAA-only 且本地工具解析不到的 IPv6 场景。
# 防卡顿：整体由 resolve_domain_ips 外包 timeout；dig 限 +time=2 +tries=1，DoH 限 -m3。
_resolve_domain_ips_impl() {
    local d="$1" f=""
    [ -n "$d" ] || return 1
    # 不能使用 /tmp/.sb_resolve.$$ 这类可预测文件名：root 进程会跟随本地用户预置的同名符号链接，
    # 把任意文件截断/覆盖（`> "$f"`）。优先 mktemp 私有临时文件，失败再退到 root 安装目录。
    f="$(mktemp "${TMPDIR:-/tmp}/.sb_resolve.XXXXXX" 2>/dev/null)" || f=""
    if [ -z "$f" ]; then
        f="$(mktemp "$SINGBOX_FOLDER_PATH/.sb_resolve.XXXXXX" 2>/dev/null)" || f=""
    fi
    [ -n "$f" ] || return 1
    # 陷阱里立刻展开路径：函数返回后局部变量 f 已失效，单引号 trap 会变成 rm -f ""
    trap "rm -f $(printf '%q' "$f")" EXIT
    trap "exit 143" HUP INT TERM
    : > "$f" 2> /dev/null || { rm -f "$f" 2> /dev/null; return 1; }
    # 1) getent：glibc(Debian/Ubuntu) 有 ahosts/ahostsv6；busybox(Alpine) 只有 hosts
    if command -v getent >/dev/null 2>&1; then
        getent ahosts   "$d" 2>/dev/null | awk '{print $1}' >> "$f"
        getent hosts    "$d" 2>/dev/null | awk '{print $1}' >> "$f"
        getent ahostsv6 "$d" 2>/dev/null | awk '{print $1}' >> "$f"
    fi
    # 2) dig（bind-utils/dnsutils 若装了；显式限时，防止默认 5s 超时拖慢菜单）
    if command -v dig >/dev/null 2>&1; then
        { dig +short +time=2 +tries=1 "$d" A 2>/dev/null; dig +short +time=2 +tries=1 "$d" AAAA 2>/dev/null; } >> "$f"
    fi
    # 3) host（若装了）
    if command -v host >/dev/null 2>&1; then
        host "$d" 2>/dev/null | awk '/has address|has IPv6 address/{print $NF}' >> "$f"
    fi
    # 4) nslookup：兼容 glibc("Address:") 与 busybox("Address 1:") 两种输出；过滤本地解析器行(带 # 端口)
    if command -v nslookup >/dev/null 2>&1; then
        nslookup "$d" 2>/dev/null | awk '/^Address( 1)?:/{line=$0; sub(/^Address( 1)?: */, "", line); print line}' \
            | grep -v '#' >> "$f"
    fi
    local out
    # 过滤空行，并丢掉「本地解析器地址」（busybox nslookup 会把 `10.10.0.1:53` 这类
    # DNS 服务器地址一起打出来，看起来像解析结果）：IPv4:port / [IPv6]:port 一律丢弃
    _uniq_resolved_ips() {
        grep -v '^[[:space:]]*$' "$1" \
            | sed 's/^[[:space:]]*//' \
            | grep -vE '^[0-9]{1,3}(\.[0-9]{1,3}){3}:[0-9]+$' \
            | grep -vE '^\[[0-9a-fA-F:]+\]:[0-9]+$' \
            | grep -E '^([0-9]{1,3}\.){3}[0-9]{1,3}$|^[0-9a-fA-F:]*:[0-9a-fA-F:]*$' \
            | sort -u
    }
    out="$(_uniq_resolved_ips "$f")"
    # 5) 本地解析仍空 → DoH（cloudflare 公共 DNS，curl+jq 为脚本必装依赖；-m3 限时）
    if [ -z "$out" ] && command -v curl >/dev/null 2>&1 && command -v jq >/dev/null 2>&1; then
        local q
        for q in A AAAA; do
            curl -s -m3 "https://cloudflare-dns.com/dns-query?name=${d}&type=${q}" \
                -H 'accept: application/dns-json' 2>/dev/null \
                | jq -r '(.Answer[]? | select(.type == 1 or .type == 28) | .data)' >> "$f"
        done
        out="$(_uniq_resolved_ips "$f")"
    fi
    rm -f "$f" 2>/dev/null || true
    printf '%s' "$out" | tr '\n' ' '
    return 0
}

# 递归结束指定 pid 的所有后代进程（不含该 pid 自身），避免 shell 函数被超时终止后
# 还留下 getent/host/nslookup/curl 等子进程继续挂着。
_sb_kill_descendants_of() {
    local _root="${1:-}" _p
    case "$_root" in '' | *[!0-9]*) return 0 ;; esac
    for _p in /proc/[0-9]*; do
        _p="${_p#/proc/}"
        [ "$_p" = "$_root" ] && continue
        [ "$(_pid_ppid "$_p" 2>/dev/null)" = "$_root" ] || continue
        _sb_kill_descendants_of "$_p"
        kill -9 "$_p" 2> /dev/null || true
    done
}

# 限时执行 shell 函数（timeout 是外部命令，无法执行 shell 函数：execvp 找不到同名程序，
# 必然以 127 失败且 stderr 被丢弃，导致功能静默失效）。这里用「后台执行 + 看门狗 kill」实现，
# stdout 原样返回，超时则返回子进程被杀的状态码。
_sb_run_with_timeout() {
    local _secs="${1:-8}"; shift
    local _out _pid _wd _rc=0
    _out="$(mktemp 2> /dev/null)" || _out=""
    if [ -z "$_out" ]; then
        "$@" 2> /dev/null
        return $?
    fi
    "$@" > "$_out" 2> /dev/null &
    _pid=$!
    (
        sleep "$_secs"
        _sb_kill_descendants_of "$_pid"
        kill -TERM "$_pid" 2> /dev/null || true
        sleep 0.2
        kill -9 "$_pid" 2> /dev/null || true
    ) > /dev/null 2>&1 &
    _wd=$!
    wait "$_pid" 2> /dev/null
    _rc=$?
    # 看门狗子 shell 可能还在 sleep：先清掉它的子进程再结束，避免每次调用都留下一枚孤儿 sleep
    _sb_kill_descendants_of "$_wd" 2> /dev/null || true
    kill -9 "$_wd" 2> /dev/null || true
    cat "$_out" 2> /dev/null
    rm -f "$_out" 2> /dev/null
    return "$_rc"
}

# 对外反查入口：整体限时兜底（默认 8s，可用 DIRECT_HOST_RESOLVE_TIMEOUT 覆盖），保证不卡菜单
resolve_domain_ips() {
    local d="$1" out=""
    [ -n "$d" ] || return 1
    out="$(_sb_run_with_timeout "${DIRECT_HOST_RESOLVE_TIMEOUT:-8}" _resolve_domain_ips_impl "$d" 2> /dev/null)"
    printf '%s' "$out" | sed 's/ $//'
    return 0
}

# 地区查询的菜单安全包装：整体 6s 超时，避免 ip-api 的 https→http 双查询慢时卡菜单
safe_query_region() {
    local v="$1"
    [ -n "$v" ] || return 0
    _sb_run_with_timeout 6 query_ip_region "$v" 2> /dev/null
}

# 反查并比对：域名当前解析到哪些 IP，是否已指向服务器真实 IP（server_ip 文件）
print_domain_resolve_and_check() {
    local _d="$1" _ips="" _sip="" _norm=""
    [ -n "$_d" ] || return 0
    _ips="$(resolve_domain_ips "$_d")"
    if [ -n "$_ips" ]; then
        green "  📌 该域名当前解析到: ${_ips}"
    else
        yellow "  📌 该域名当前反查不到 IP（DNS 未生效 / 解析超时 / 无解析工具）"
        return 0
    fi
    [ -s "$SINGBOX_FOLDER_PATH/server_ip" ] || return 0
    _sip="$(cat "$SINGBOX_FOLDER_PATH/server_ip" 2>/dev/null | tr -d '[]\r\n')"
    [ -n "$_sip" ] || return 0
    _norm=" $(printf '%s' "$_ips" | tr ' ' '\n' | tr -d '[]' | tr '\n' ' ') "
    case "$_norm" in
        *" $_sip "*) green "  ✓ 已解析到服务器 IP（${_sip}），DNS 配置正确" ;;
        *) yellow "  ⚠️ 未解析到服务器 IP（${_sip}）！请把 DNS 的 A/AAAA 记录指向该 IP" ;;
    esac
}

# 直连协议对外域名（掩盖IP）设置子菜单
# 安装/覆盖安装时 direct_host 环境变量会写这个文件；这里提供可视化查看/修改/清除
edit_mask_host_menu() {
    local _sel _in _cur_dh _cur_rg
    while true; do
        clear
        green "========= [4][6] 节点配置修改 → 直连对外域名 (掩盖IP) ========="
        echo ""
        yellow "  直连协议 (hy2/tuic/vless-reality/anytls/socks5) 链接默认使用真实服务器 IP。"
        yellow "  设置对外域名后，这些链接将用域名替换 IP；Argo/回源协议有自己的 CDN 域名，不受影响。"
        yellow "  要求：域名须能解析到本机（如 DNS A/AAAA 记录），端口沿用本地监听端口。"
        yellow "  想改「真实服务器 IP」本身 → 用 [4][10] 服务器地址"
        echo ""
        if [ -s "$SINGBOX_FOLDER_PATH/direct_host" ]; then
            _cur_dh="$(cat "$SINGBOX_FOLDER_PATH/direct_host" 2>/dev/null | tr -d '\r\n' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
            if [ -z "$_cur_dh" ]; then
                # 文件存在但内容为空/纯空白 → 视为未设置，不联网、不反查
                yellow "  📌 当前对外域名: 未设置（直连链接使用真实 IP，残留文件已忽略）"
            else
                _cur_rg="$(safe_query_region "$_cur_dh")"
                if [ -n "$_cur_rg" ]; then
                    green "  📌 当前对外域名: ${_cur_dh}（地区: ${_cur_rg}）"
                else
                    yellow "  📌 当前对外域名: ${_cur_dh}（⚠️ 未获取到地区：域名可能未在 DNS 生效，或本机无法访问地区服务 ip-api.com）"
                fi
                # 反查该域名当前真正解析到的 IP，并与服务器 IP 比对
                print_domain_resolve_and_check "$_cur_dh"
                print_direct_proto_affected
            fi
        else
            yellow "  📌 当前对外域名: 未设置（直连链接使用真实 IP）"
        fi
        echo ""
        green "  1) 设置/修改对外域名"
        red   "  2) 清除对外域名（直连链接恢复用真实 IP）"
        purple "  0) 返回上级菜单"
        reading "请输入选择: " _sel
        case "$_sel" in
            0) return ;;
            1)
                reading "  请输入对外域名 (留空回车=取消): " _in
                if [ -n "$_in" ] && is_valid_domain "$_in"; then
                    if ! sb_write_atomic "$SINGBOX_FOLDER_PATH/direct_host" "$_in"; then
                        red "❌ 写入 direct_host 文件失败，对外域名未修改"
                        menu_pause; continue
                    fi
                    export direct_host="$_in"
                    local _mgrg
                    _mgrg="$(safe_query_region "$_in")"
                    if [ -n "$_mgrg" ]; then
                        green "✅ 对外域名已设置: ${_in}（地区: ${_mgrg}），直连链接将用域名替换 IP"
                    else
                        yellow "✅ 对外域名已设置: ${_in}（⚠️ 未获取到地区，请确认已在 Cloudflare DNS 添加该域名的 A/AAAA 记录且已生效；也可能本机无法访问地区服务 ip-api.com）"
                    fi
                    # 反查该域名当前解析到的 IP，并与服务器 IP 比对
                    print_domain_resolve_and_check "$_in"
                    print_direct_proto_affected
                    if ! refresh_sb_and_sub; then
                        red "❌ 对外域名已写入，但节点/订阅刷新或服务重启失败，请检查上方提示/日志"
                        menu_pause; continue
                    fi
                else
                    yellow "❗ 输入无效或已取消（需为合法域名，如 node.example.com）"
                fi
                menu_pause
                ;;
            2)
                if ! rm -f "$SINGBOX_FOLDER_PATH/direct_host" 2> /dev/null; then
                    red "❌ 清除 direct_host 文件失败：$SINGBOX_FOLDER_PATH/direct_host"
                    menu_pause; continue
                fi
                unset direct_host 2> /dev/null
                if ! refresh_sb_and_sub; then
                    red "❌ 对外域名已清除，但节点/订阅刷新或服务重启失败，请检查上方提示/日志"
                    menu_pause; continue
                fi
                green "✅ 已清除对外域名，直连链接恢复使用真实 IP。"
                menu_pause
                ;;
            *) yellow "无效选项"; sleep 1 ;;
        esac
    done
}

# ================== 身份信息修改（UUID / 节点名称前缀 / Socks5 账号密码 / Reality 密钥） ==================
# ⚠️ 改 UUID 会让所有已下发节点立即失效：用户凭据、ws 路径、nginx 反代 location、订阅地址
#    全部随之变化，因此必须二次确认（输入 yes 才执行）。Reality 密钥轮换同理。其余项风险低。
_uuid_is_valid() {
    local _u="${1:-}"
    # 拒绝嵌入 CR/LF：grep 多行输入时任意一行匹配就会通过，会放过 "<uuid>\njunk"
    case "$_u" in *$'\n'* | *$'\r'*) return 1 ;; esac
    printf '%s' "$_u" | grep -qiE '^([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}|[0-9a-f]{32})$'
}

# 当前是否装了 VLESS-Reality（以 sb.json 里的 inbound 为准）
_reality_installed() {
    [ -s "$SINGBOX_FOLDER_PATH/sb.json" ] || return 1
    jq -e '.inbounds[]? | select(.tag=="vless-reality-vision-sb")' "$SINGBOX_FOLDER_PATH/sb.json" > /dev/null 2>&1
}

# 轮换 Reality 密钥对
# 三处必须同步，漏一处客户端就连不上：
#   1) reality.key   —— 公钥（链接里的 pbk）从这里读
#   2) short_id 文件 —— 链接里的 sid；且 short_id 是由私钥 sha256 推导的（get_short_id 规则）
#   3) sb.json       —— tls.reality.private_key / .short_id
_rotate_reality_keypair() {
    local _kp="" _priv="" _pub="" _sid="" _tmpj="" _old_priv=""
    _reality_installed || { red "❌ 当前未安装 VLESS-Reality 协议，无需轮换"; return 1; }
    [ -x "$SINGBOX_FOLDER_PATH/sing-box" ] || { red "❌ 未找到 sing-box 二进制"; return 1; }

    # 1) 生成新 keypair
    _kp="$("$SINGBOX_FOLDER_PATH/sing-box" generate reality-keypair 2> /dev/null)"
    _priv="$(printf '%s\n' "$_kp" | awk '/PrivateKey/{print $NF; exit}')"
    _pub="$(printf '%s\n' "$_kp" | awk '/PublicKey/{print $NF; exit}')"
    if [ -z "$_priv" ] || [ -z "$_pub" ]; then
        red "❌ 生成 Reality 密钥对失败"
        return 1
    fi
    _priv="$(_to_urlsafe_base64 "$_priv")"
    _pub="$(_to_urlsafe_base64 "$_pub")"

    # 2) short_id 由私钥稳定推导（与 get_short_id 同一规则：sha256 前 8 位）
    if command -v sha256sum > /dev/null 2>&1; then
        _sid="$(printf '%s' "$_priv" | sha256sum | awk '{print $1}' | cut -c1-8)"
    elif command -v openssl > /dev/null 2>&1; then
        _sid="$(printf '%s' "$_priv" | openssl dgst -sha256 2> /dev/null | awk '{print $NF}' | cut -c1-8)"
    else
        _sid="$(head -c 4 /dev/urandom 2> /dev/null | od -An -tx1 | tr -d ' \n' | cut -c1-8)"
    fi
    _sid="$(printf '%s' "$_sid" | tr 'A-F' 'a-f')"
    printf '%s' "$_sid" | grep -qiE '^[0-9a-f]{8}$' || { red "❌ short_id 推导失败"; return 1; }

    # 3) 先改临时文件并校验，校验不过直接放弃（不动现网配置）
    _tmpj="$SINGBOX_FOLDER_PATH/.sb.tmp.$$"
    sbj_jq_write "$_tmpj" --arg k "$_priv" --arg s "$_sid" '
        (.inbounds[] | select(.tag=="vless-reality-vision-sb") | .tls.reality.private_key) = $k
      | (.inbounds[] | select(.tag=="vless-reality-vision-sb") | .tls.reality.short_id) = [$s]
    ' "$SINGBOX_FOLDER_PATH/sb.json" || { rm -f "$_tmpj"; red "❌ 写入临时配置失败"; return 1; }
    if ! "$SINGBOX_FOLDER_PATH/sing-box" check -c "$_tmpj" > /dev/null 2>&1; then
        rm -f "$_tmpj"
        red "❌ 新配置校验未通过，已放弃本次轮换（现网配置未改动）"
        return 1
    fi

    # 4) 备份旧密钥对（每次轮换覆盖），再用临时文件落盘新密钥，最后切换 sb.json：
    #    任一步失败都回滚，避免出现「sb.json 用新私钥、链接仍读旧公钥/short_id」的失联状态
    local _keyf="$SINGBOX_FOLDER_PATH/reality.key" _sidf="$SINGBOX_FOLDER_PATH/short_id"
    _old_priv="$(awk '/PrivateKey/{print $NF; exit}' "$_keyf" 2> /dev/null)"
    if [ -n "$_old_priv" ]; then
        if ! cp -p "$_keyf" "${_keyf}.bak" 2> /dev/null; then
            rm -f "$_tmpj"
            red "❌ 备份旧 reality.key 失败，已取消本次轮换（原密钥未改动）"
            return 1
        fi
    fi
    local _kbak="" _sbak="" _kbak_created=0 _sbak_created=0
    if [ -e "$_keyf" ]; then
        _kbak="${_keyf}.rbak.$$"
        cp -p "$_keyf" "$_kbak" 2> /dev/null || { rm -f "$_tmpj"; red "❌ 备份旧 reality.key 失败，已取消轮换"; return 1; }
        _kbak_created=1
    fi
    if [ -e "$_sidf" ]; then
        _sbak="${_sidf}.rbak.$$"
        cp -p "$_sidf" "$_sbak" 2> /dev/null || {
            rm -f "$_tmpj" "$_kbak" 2> /dev/null
            red "❌ 备份旧 short_id 失败，已取消轮换"
            return 1
        }
        _sbak_created=1
    fi
    _restore_old_keyfiles() {
        local _rb_fail=0
        if [ "$_kbak_created" = "1" ]; then
            mv -f "$_kbak" "$_keyf" 2> /dev/null || _rb_fail=1
        else
            rm -f "$_keyf" 2> /dev/null || _rb_fail=1
        fi
        if [ "$_sbak_created" = "1" ]; then
            mv -f "$_sbak" "$_sidf" 2> /dev/null || _rb_fail=1
        else
            rm -f "$_sidf" 2> /dev/null || _rb_fail=1
        fi
        return "$_rb_fail"
    }
    local _tk="${_keyf}.tmp.$$" _ts="${_sidf}.tmp.$$"
    if ! ( umask 077; printf "PrivateKey: %s\nPublicKey: %s\n" "$_priv" "$_pub" > "$_tk" 2> /dev/null ) \
        || ! chmod 600 "$_tk" 2> /dev/null \
        || ! printf '%s\n' "$_sid" > "$_ts" 2> /dev/null; then
        rm -f "$_tk" "$_ts" "$_tmpj" "$_kbak" "$_sbak" 2> /dev/null
        red "❌ 写入新 Reality 密钥临时文件失败，已取消本次轮换"
        return 1
    fi
    if ! mv -f "$_tk" "$_keyf" 2> /dev/null || ! mv -f "$_ts" "$_sidf" 2> /dev/null; then
        rm -f "$_tk" "$_ts" "$_tmpj" 2> /dev/null
        if _restore_old_keyfiles; then
            red "❌ 写入 reality.key / short_id 失败，已回滚到旧密钥"
        else
            red "❌ 写入 reality.key / short_id 失败，且回滚旧密钥部分失败；备份保留在：${_kbak:-无} / ${_sbak:-无}"
        fi
        return 1
    fi
    if ! sbj_save "$_tmpj"; then
        rm -f "$_tmpj" 2> /dev/null
        if _restore_old_keyfiles; then
            red "❌ 写入 sb.json 失败，已回滚 reality.key / short_id"
        else
            red "❌ 写入 sb.json 失败，且回滚旧密钥部分失败；备份保留在：${_kbak:-无} / ${_sbak:-无}"
        fi
        return 1
    fi
    rm -f "$_kbak" "$_sbak" 2> /dev/null || true

    export reality_private="$_priv"
    export reality_public="$_pub"
    green "  ↳ 新 public key (pbk): ${_pub}"
    green "  ↳ 新 short_id  (sid): ${_sid}"
    return 0
}

edit_identity_menu() {
    local _sel _val _old _ok
    while true; do
        clear
        green "========= [4][8] 节点配置修改 → 身份信息 ========="
        echo ""
        green "  1) 修改 UUID"
        yellow "       当前: $(cat "$SINGBOX_FOLDER_PATH/uuid" 2>/dev/null)"
        green "  2) 修改节点名称前缀"
        yellow "       当前: $(cat "$SINGBOX_FOLDER_PATH/name" 2>/dev/null | tr -d '\r\n')"
        if sb_inbound_exists "socks5-sb"; then
            green "  3) 修改 Socks5 用户名"
            yellow "       当前: $(jq -r '.inbounds[]? | select(.tag=="socks5-sb") | .users[0].username // empty' "$SINGBOX_FOLDER_PATH/sb.json" 2>/dev/null)"
            green "  4) 修改 Socks5 密码"
            yellow "       当前: $(jq -r '.inbounds[]? | select(.tag=="socks5-sb") | .users[0].password // empty' "$SINGBOX_FOLDER_PATH/sb.json" 2>/dev/null)"
        fi
        if _reality_installed; then
            green "  5) 重新生成 Reality 密钥对 (pbk/sid 会变)"
            yellow "       当前 public key: $(awk '/PublicKey/{print $NF; exit}' "$SINGBOX_FOLDER_PATH/reality.key" 2>/dev/null)"
        fi
        purple "  0) 返回上级菜单"
        reading "请输入选择: " _sel
        case "$_sel" in
            0) return ;;
            1)
                local _had_uuid=0
                if [ -s "$SINGBOX_FOLDER_PATH/uuid" ]; then
                    _had_uuid=1
                    _old="$(tr -d '\r\n' < "$SINGBOX_FOLDER_PATH/uuid" 2> /dev/null)"
                else
                    _old=""
                fi
                red   "  ⚠️ 修改 UUID 会让所有已下发的节点链接和订阅地址立即失效，客户端必须重新导入！"
                reading "  请输入新的 UUID (回车=取消): " _val
                [ -z "$_val" ] && { yellow "已取消"; menu_pause; continue; }
                if ! _uuid_is_valid "$_val"; then
                    red "❌ UUID 非法（需为标准 UUID 或 32 位十六进制）"; menu_pause; continue
                fi
                if [ "$_val" = "$_old" ]; then
                    yellow "新旧 UUID 相同，无需修改"; menu_pause; continue
                fi
                # sb.json 存在时必须能读取旧 UUID，否则无法同步改写 sb.json 内的凭据/路径
                if [ -s "$SINGBOX_FOLDER_PATH/sb.json" ] && ! _uuid_is_valid "$_old"; then
                    red "❌ uuid 文件缺失或内容非法，无法安全修改 UUID（sb.json 里仍是旧凭据）"
                    yellow "   请先执行 sb ins 修复 uuid 文件后再修改"
                    menu_pause; continue
                fi
                # uuid 文件与 sb.json 可能不一致（手动改坏/安装中途失败）：若配置里
                # 完全找不到旧 UUID，继续改只会改掉 uuid 文件而留下旧凭据，导致全部节点认证失败
                if [ -s "$SINGBOX_FOLDER_PATH/sb.json" ] \
                    && ! jq -e --arg old "$_old" '
                        ([.inbounds[]? | select((.tag // "") != "socks5-sb")] | length) == 0
                        or any(.inbounds[]? | select((.tag // "") != "socks5-sb");
                               (((.users // []) | map(. as $u | ($u | to_entries[]?.value)) | index($old)) != null)
                               or (((.transport.path? // "") | type) == "string"
                                   and ((.transport.path // "") | startswith("/" + $old + "-"))))
                    ' "$SINGBOX_FOLDER_PATH/sb.json" > /dev/null 2>&1; then
                    red "❌ uuid 文件与 sb.json 不一致（找不到旧 UUID ${_old} 的凭据/路径），已取消修改"
                    yellow "   请先检查或执行 sb ins 修复后再修改 UUID"
                    menu_pause; continue
                fi
                echo ""
                red    "  即将把 UUID 从 ${_old:-未设置} 改为 ${_val}"
                yellow "  影响：所有协议的用户凭据、ws 路径、nginx 反代 location、订阅地址都会变化"
                reading "  确认修改请输入 yes (其它任意输入=取消): " _ok
                if [ "$_ok" != "yes" ]; then
                    yellow "已取消，UUID 未改动"; menu_pause; continue
                fi
                # 先在临时配置上按字段精确替换（不做全局子串 sed，避免短 UUID 误伤其他内容）并校验
                _tmpj="$SINGBOX_FOLDER_PATH/.sb.tmp.$$"
                if [ -s "$SINGBOX_FOLDER_PATH/sb.json" ]; then
                    if ! sbj_jq_write "$_tmpj" --arg old "$_old" --arg new "$_val" '
                        .inbounds = [ .inbounds[]? |
                          if (.tag // "") == "socks5-sb" then .
                          else
                            (if ((.users // []) | type) == "array" then
                               .users |= map(with_entries(if (.value == $old) then .value = $new else . end))
                             else . end)
                            | if ((.transport.path? // "") | type) == "string"
                                and ((.transport.path // "") | startswith("/" + $old + "-")) then
                                .transport.path = ("/" + $new + ((.transport.path) | ltrimstr("/" + $old)))
                              else . end
                          end
                        ]
                    ' "$SINGBOX_FOLDER_PATH/sb.json"; then
                        rm -f "$_tmpj" 2> /dev/null
                        red "❌ 生成新配置失败，UUID 未修改"
                        menu_pause; continue
                    fi
                    if [ -x "$SINGBOX_FOLDER_PATH/sing-box" ] \
                        && ! "$SINGBOX_FOLDER_PATH/sing-box" check -c "$_tmpj" > /dev/null 2>&1; then
                        rm -f "$_tmpj" 2> /dev/null
                        red "❌ 新 UUID 未通过 sing-box 配置校验，已取消修改"
                        menu_pause; continue
                    fi
                fi
                local _sb_bak=""
                if [ -s "$SINGBOX_FOLDER_PATH/sb.json" ]; then
                    _sb_bak="${SINGBOX_FOLDER_PATH}/.sb.uuidbak.$$"
                    if ! cp -p "$SINGBOX_FOLDER_PATH/sb.json" "$_sb_bak" 2> /dev/null; then
                        rm -f "$_tmpj" 2> /dev/null
                        red "❌ 备份原 sb.json 失败，UUID 未修改"
                        menu_pause; continue
                    fi
                    if ! sbj_save "$_tmpj"; then
                        rm -f "$_tmpj" "$_sb_bak" 2> /dev/null
                        red "❌ 写入 sb.json 失败，UUID 未修改"
                        menu_pause; continue
                    fi
                fi
                if ! sb_write_atomic "$SINGBOX_FOLDER_PATH/uuid" "$_val" 600; then
                    local _rb_fail=0
                    if [ -n "$_sb_bak" ]; then
                        if mv -f "$_sb_bak" "$SINGBOX_FOLDER_PATH/sb.json" 2> /dev/null; then
                            chmod 600 "$SINGBOX_FOLDER_PATH/sb.json" 2> /dev/null || true
                        elif cp -p "$_sb_bak" "$SINGBOX_FOLDER_PATH/sb.json" 2> /dev/null; then
                            chmod 600 "$SINGBOX_FOLDER_PATH/sb.json" 2> /dev/null || true
                            rm -f "$_sb_bak" 2> /dev/null || true
                        else
                            _rb_fail=1
                        fi
                    fi
                    if [ "$_rb_fail" = "0" ]; then
                        red "❌ 写入 uuid 文件失败，UUID 未修改"
                    else
                        red "❌ 写入 uuid 文件失败，且恢复原 sb.json 失败；备份保留在：${_sb_bak}"
                    fi
                    menu_pause; continue
                fi
                export uuid="$_val"
                # 仅当当前安装确实需要 Nginx（订阅/Argo/WS-CDN）时才重建/重启沙箱 Nginx；
                # 纯直连安装改 UUID 时不再强行安装或要求 Nginx 可用
                local _need_ngx=0 _nf=0
                # 除了 ws_cdn 开关文件，还要看实际 WS-CDN inbound：文件丢失/中断恢复时不能漏配 nginx
                if is_true "$(get_subscribe_flag)" || need_argo || [ -n "$(ws_cdn_val ws_cdn)" ] \
                    || _ws_cdn_proto_enabled vmess || _ws_cdn_proto_enabled vless || _ws_cdn_proto_enabled trojan; then
                    _need_ngx=1
                fi
                if [ "$_need_ngx" = "1" ]; then
                    setup_nginx_subscribe > /dev/null 2>&1 || _nf=1
                    if [ "$_nf" = "0" ] && ! nginx_restart; then _nf=1; fi
                fi
                if [ "$_nf" = "0" ] && ! refresh_sb_and_sub; then _nf=1; fi
                if [ "$_nf" = "1" ]; then
                    local _rb_fail=0
                    if [ "$_had_uuid" = "1" ]; then
                        sb_write_atomic "$SINGBOX_FOLDER_PATH/uuid" "$_old" 600 > /dev/null 2>&1 || _rb_fail=1
                    else
                        rm -f "$SINGBOX_FOLDER_PATH/uuid" 2> /dev/null || _rb_fail=1
                    fi
                    export uuid="$_old"
                    if [ -n "$_sb_bak" ]; then
                        if mv -f "$_sb_bak" "$SINGBOX_FOLDER_PATH/sb.json" 2> /dev/null; then
                            chmod 600 "$SINGBOX_FOLDER_PATH/sb.json" 2> /dev/null || true
                        elif cp -p "$_sb_bak" "$SINGBOX_FOLDER_PATH/sb.json" 2> /dev/null; then
                            chmod 600 "$SINGBOX_FOLDER_PATH/sb.json" 2> /dev/null || true
                            rm -f "$_sb_bak" 2> /dev/null || true
                        else
                            _rb_fail=1
                        fi
                    fi
                    if [ "$_need_ngx" = "1" ] && [ -x "$SB_NGINX_BIN" ]; then
                        setup_nginx_subscribe > /dev/null 2>&1 || _rb_fail=1
                        nginx_restart > /dev/null 2>&1 || _rb_fail=1
                    fi
                    refresh_sb_and_sub > /dev/null 2>&1 || _rb_fail=1
                    if [ "$_rb_fail" = "0" ]; then
                        red "❌ UUID 修改后刷新失败，已回滚到原 UUID"
                    else
                        red "❌ UUID 修改后刷新失败，且回滚/恢复服务部分失败，请检查 uuid、sb.json 与 Nginx 配置"
                        [ -n "$_sb_bak" ] && [ -e "$_sb_bak" ] && yellow "   原 sb.json 备份保留在：${_sb_bak}"
                    fi
                    menu_pause; continue
                fi
                [ -n "$_sb_bak" ] && rm -f "$_sb_bak" 2> /dev/null || true
                green "✅ UUID 修改完成，节点链接与订阅已按新 UUID 重新生成"
                green "  新订阅地址: $(show_sub_url)"
                menu_pause
                ;;
            2)
                _old="$(cat "$SINGBOX_FOLDER_PATH/name" 2>/dev/null | tr -d '\r\n')"
                reading "  请输入新的节点名称前缀 (回车=清除前缀): " _val
                if [ -z "$_val" ]; then
                    if ! rm -f "$SINGBOX_FOLDER_PATH/name" 2> /dev/null; then
                        red "❌ 清除名称前缀文件失败：$SINGBOX_FOLDER_PATH/name"
                        menu_pause; continue
                    fi
                    unset name 2> /dev/null
                    green "  ↳ 已清除节点名称前缀（节点名恢复为 hy2-xxx 等默认形式）"
                else
                    # 落盘格式为「前缀-」，与安装时 set_sbyx 保持一致
                    _val="$(printf '%s' "$_val" | tr -d '\r\n')"
                    if ! sb_write_atomic "$SINGBOX_FOLDER_PATH/name" "${_val}-"; then
                        red "❌ 写入名称前缀文件失败：$SINGBOX_FOLDER_PATH/name"
                        menu_pause; continue
                    fi
                    export name="$_val"
                    green "  ↳ 节点名称前缀: ${_val}"
                fi
                if ! regenerate_links_and_sub > /dev/null 2>&1; then
                    red "❌ 节点名称已更新，但节点链接/订阅重新生成失败，请检查上方提示/日志"
                    menu_pause; continue
                fi
                green "✅ 节点名称已更新，节点链接与订阅已重新生成"
                menu_pause
                ;;
            3)
                if ! sb_inbound_exists "socks5-sb"; then
                    yellow "当前未安装 Socks5，无法修改"; menu_pause; continue
                fi
                reading "  请输入新的 Socks5 用户名 (回车=取消): " _val
                [ -z "$_val" ] && { yellow "已取消"; menu_pause; continue; }
                if printf '%s' "$_val" | grep -qE '[[:space:]]'; then
                    red "❌ 用户名不能包含空格/制表符"; menu_pause; continue
                fi
                local _old_u=""
                _old_u="$(jq -r '.inbounds[]? | select(.tag == "socks5-sb") | .users[0].username // empty' "$SINGBOX_FOLDER_PATH/sb.json" 2>/dev/null)"
                if ! sbj_jq_write "$SINGBOX_FOLDER_PATH/.sb.tmp.$$" --arg u "$_val" \
                    '(.inbounds[]? | select(.tag == "socks5-sb") | .users[0].username) = $u' \
                    "$SINGBOX_FOLDER_PATH/sb.json" \
                    || ! sbj_save "$SINGBOX_FOLDER_PATH/.sb.tmp.$$"; then
                    rm -f "$SINGBOX_FOLDER_PATH/.sb.tmp.$$" 2> /dev/null
                    red "❌ 写入 sb.json 失败，Socks5 用户名未修改"
                    menu_pause; continue
                fi
                if ! sb_write_atomic "$SINGBOX_FOLDER_PATH/socks5_user" "$_val" 600; then
                    if sbj_jq_write "$SINGBOX_FOLDER_PATH/.sb.tmp.$$" --arg u "$_old_u" \
                        '(.inbounds[]? | select(.tag == "socks5-sb") | .users[0].username) = $u' \
                        "$SINGBOX_FOLDER_PATH/sb.json" \
                        && sbj_save "$SINGBOX_FOLDER_PATH/.sb.tmp.$$" > /dev/null 2>&1; then
                        rm -f "$SINGBOX_FOLDER_PATH/.sb.tmp.$$" 2> /dev/null
                        red "❌ 写入 socks5_user 文件失败，已回滚 sb.json 中的用户名"
                    else
                        rm -f "$SINGBOX_FOLDER_PATH/.sb.tmp.$$" 2> /dev/null
                        red "❌ 写入 socks5_user 文件失败，且回滚 sb.json 中的用户名失败；请检查 sb.json 与 socks5_user 是否一致"
                    fi
                    menu_pause; continue
                fi
                export socks5_username="$_val"
                if ! refresh_sb_and_sub; then
                    red "❌ Socks5 用户名已修改，但节点/订阅刷新或服务重启失败，请检查上方提示/日志"
                    menu_pause; continue
                fi
                green "✅ Socks5 用户名已修改为: ${_val}"
                menu_pause
                ;;
            4)
                if ! sb_inbound_exists "socks5-sb"; then
                    yellow "当前未安装 Socks5，无法修改"; menu_pause; continue
                fi
                reading_secret "  请输入新的 Socks5 密码 (回车=取消): " _val
                [ -z "$_val" ] && { yellow "已取消"; menu_pause; continue; }
                if printf '%s' "$_val" | grep -qE '[[:space:]]'; then
                    red "❌ 密码不能包含空格/制表符"; menu_pause; continue
                fi
                local _old_p=""
                _old_p="$(jq -r '.inbounds[]? | select(.tag == "socks5-sb") | .users[0].password // empty' "$SINGBOX_FOLDER_PATH/sb.json" 2>/dev/null)"
                if ! sbj_jq_write "$SINGBOX_FOLDER_PATH/.sb.tmp.$$" --arg p "$_val" \
                    '(.inbounds[]? | select(.tag == "socks5-sb") | .users[0].password) = $p' \
                    "$SINGBOX_FOLDER_PATH/sb.json" \
                    || ! sbj_save "$SINGBOX_FOLDER_PATH/.sb.tmp.$$"; then
                    rm -f "$SINGBOX_FOLDER_PATH/.sb.tmp.$$" 2> /dev/null
                    red "❌ 写入 sb.json 失败，Socks5 密码未修改"
                    menu_pause; continue
                fi
                if ! sb_write_atomic "$SINGBOX_FOLDER_PATH/socks5_pass" "$_val" 600; then
                    if sbj_jq_write "$SINGBOX_FOLDER_PATH/.sb.tmp.$$" --arg p "$_old_p" \
                        '(.inbounds[]? | select(.tag == "socks5-sb") | .users[0].password) = $p' \
                        "$SINGBOX_FOLDER_PATH/sb.json" \
                        && sbj_save "$SINGBOX_FOLDER_PATH/.sb.tmp.$$" > /dev/null 2>&1; then
                        rm -f "$SINGBOX_FOLDER_PATH/.sb.tmp.$$" 2> /dev/null
                        red "❌ 写入 socks5_pass 文件失败，已回滚 sb.json 中的密码"
                    else
                        rm -f "$SINGBOX_FOLDER_PATH/.sb.tmp.$$" 2> /dev/null
                        red "❌ 写入 socks5_pass 文件失败，且回滚 sb.json 中的密码失败；请检查 sb.json 与 socks5_pass 是否一致"
                    fi
                    menu_pause; continue
                fi
                export socks5_password="$_val"
                if ! refresh_sb_and_sub; then
                    red "❌ Socks5 密码已修改，但节点/订阅刷新或服务重启失败，请检查上方提示/日志"
                    menu_pause; continue
                fi
                green "✅ Socks5 密码已修改"
                menu_pause
                ;;
            5)
                if ! _reality_installed; then
                    yellow "当前未安装 VLESS-Reality，无法轮换密钥"; menu_pause; continue
                fi
                _old="$(awk '/PublicKey/{print $NF; exit}' "$SINGBOX_FOLDER_PATH/reality.key" 2> /dev/null)"
                echo ""
                red    "  ⚠️ 重新生成 Reality 密钥对会让所有 Reality 节点立即失效，客户端必须重新导入！"
                yellow "  影响：服务端 private_key、short_id（由私钥推导）、链接里的 pbk/sid 全部变化"
                yellow "  当前 public key (pbk): ${_old:-未知}"
                yellow "  旧密钥会备份到 reality.key.bak（每次轮换覆盖）"
                reading "  确认重新生成请输入 yes (其它任意输入=取消): " _ok
                if [ "$_ok" != "yes" ]; then
                    yellow "已取消，密钥未改动"; menu_pause; continue
                fi
                if _rotate_reality_keypair; then
                    if ! refresh_sb_and_sub; then
                        red "❌ Reality 密钥已轮换，但节点/订阅刷新或服务重启失败，请检查上方提示/日志"
                        menu_pause; continue
                    fi
                    green "✅ Reality 密钥轮换完成，节点链接与订阅已重新生成"
                    yellow "  请到客户端删除旧节点并重新导入订阅（旧 pbk/sid 已失效）"
                fi
                menu_pause
                ;;
            *) yellow "无效选项"; menu_pause ;;
        esac
    done
}

# ================== 服务器地址（server_ip）修改 ==================
# 查 IP 是否属于三大 CDN（Cloudflare / Fastly / Akamai）
# 为什么要在意：这类 IP 出现在「本机出口 IPv4」上，通常说明 v4 出口被 WARP / 云厂商
# NAT 之类代理了，拿它当节点地址，客户端会连到 CDN 边缘节点而不是本机。
# 命中则打印厂商名（Cloudflare/Fastly/Akamai），未命中返回 1。
_ip_cdn_vendor() {
    local _ip="$1" _json="" _meta="" _asn="" _v=""
    [ -n "$_ip" ] || return 1
    # ip-api.com 免费接口：https 偶尔不通，回退 http（与 safe_query_region 一致）
    _json="$(curl -s -m5 "https://ip-api.com/json/${_ip}?fields=status,as,org,isp" 2> /dev/null)"
    case "$_json" in
        *'"status":"success"'*) ;;
        *) _json="$(curl -s -m5 "http://ip-api.com/json/${_ip}?fields=status,as,org,isp" 2> /dev/null)" ;;
    esac
    case "$_json" in
        *'"status":"success"'*) ;;
        *) return 1 ;;
    esac
    _meta="$(printf '%s' "$_json" | tr '[:upper:]' '[:lower:]')"
    # 先按 ASN 精确匹配（CDN 厂商常有多个 ASN），再按名称兜底
    _asn="$(printf '%s' "$_json" | sed -n 's/.*"as":"AS\([0-9]*\)[^"]*".*/\1/p')"
    case "$_asn" in
        13335|132892|202623|203898|394536) _v="Cloudflare" ;;
        54113) _v="Fastly" ;;
        20940|16625|21342|18717|32787) _v="Akamai" ;;
    esac
    if [ -z "$_v" ]; then
        case "$_meta" in
            *cloudflare*) _v="Cloudflare" ;;
            *fastly*) _v="Fastly" ;;
            *akamai*) _v="Akamai" ;;
        esac
    fi
    [ -n "$_v" ] || return 1
    printf '%s' "$_v"
    return 0
}

# 自动检测出口 IP
# 参数：4 = 仅 IPv4 / 6 = 仅 IPv6 / 空 = 自动（优先 IPv4，无 v4 再退回 v6）
# 语义与安装时的 ipzz/ippz 一致，不按「当前 server_ip 的地址族」猜。
# 自动模式下若 v4 属于三大 CDN，说明 v4 出口被代理，改用 v6（提示打到 stderr）。
_detect_server_ip() {
    # 注意用 ${1-...} 而不是 ${1:-...}：调用方显式传空串表示「自动」，
    # 不能被历史环境里的 ippz=4/6 悄悄覆盖成仅 IPv4/IPv6。
    local _pref="${1-${ipzz:-${ippz:-}}}"
    local _res="" _v4="" _v6="" _vendor=""
    _res="$(check_ip_connectivity "https://icanhazip.com" 2> /dev/null)"
    _v4="$(printf '%s' "$_res" | cut -d'|' -f1 | tr -d ' \r\n')"
    _v6="$(printf '%s' "$_res" | cut -d'|' -f2 | tr -d ' \r\n')"
    case "$_pref" in
        4)
            _is_valid_ipv4_strict "$_v4" || return 1
            _vendor="$(_ip_cdn_vendor "$_v4")" || _vendor=""
            [ -n "$_vendor" ] || _ipv4_is_public "$_v4" || _vendor="保留/私有或 CDN 地址段"
            if [ -n "$_vendor" ]; then
                yellow "  ⚠️ 出口 IPv4 ${_v4} 属于 ${_vendor}（CDN 厂商），用它当节点地址客户端会连到 CDN 边缘节点" >&2
            fi
            printf '%s' "$_v4"
            return 0
            ;;
        6)
            _is_valid_ipv6_strict "$_v6" && _ipv6_is_global "$_v6" && { printf '%s' "$_v6"; return 0; }
            return 1
            ;;
        *)
            if _is_valid_ipv4_strict "$_v4"; then
                # v4 是 CDN 的地址 → 说明 v4 出口被代理了，优先改用 v6
                _vendor="$(_ip_cdn_vendor "$_v4")" || _vendor=""
                [ -n "$_vendor" ] || _ipv4_is_public "$_v4" || _vendor="保留/私有或 CDN 地址段"
                if [ -n "$_vendor" ] && _is_valid_ipv6_strict "$_v6" && _ipv6_is_global "$_v6"; then
                    yellow "  ⚠️ 出口 IPv4 ${_v4} 属于 ${_vendor}（CDN 厂商），已改用 IPv6 ${_v6}" >&2
                    printf '%s' "$_v6"
                    return 0
                fi
                [ -n "$_vendor" ] && yellow "  ⚠️ 出口 IPv4 ${_v4} 属于 ${_vendor}（CDN 厂商），但本机没有可用 IPv6，仍沿用 IPv4" >&2
                printf '%s' "$_v4"
                return 0
            fi
            _is_valid_ipv6_strict "$_v6" && _ipv6_is_global "$_v6" && { printf '%s' "$_v6"; return 0; }
            return 1
            ;;
    esac
}

# 刷新「另一地址族」备用节点用的 ip_v4 / ip_v6 文件（与 write_server_ip 同口径：只记录公网可入站地址）
# 改了 server_ip 后必须同步刷新，否则旧文件会让 alt_family_addr 输出指向过期地址的死链
refresh_alt_family_ips() {
    local _res _v4 _v6 _fail=0
    _res="$(check_ip_connectivity "${v46url:-https://icanhazip.com}" 2> /dev/null)"
    _v4="$(strip_ip_brackets_all "$(printf '%s' "${_res%%|*}" | tr -d '\r\n')")"
    _v6="$(strip_ip_brackets_all "$(printf '%s' "${_res##*|}" | tr -d '\r\n')")"
    # 两个地址族都没拿到合法地址（探测失败/网络异常）：保留旧文件并返回失败，别把可用备用地址删掉
    if ! is_valid_ip_strict "$_v4" && ! is_valid_ip_strict "$_v6"; then
        return 1
    fi
    if _is_valid_ipv4_strict "$_v4" && _ipv4_is_public "$_v4"; then
        sb_write_atomic "$SINGBOX_FOLDER_PATH/ip_v4" "$_v4" || _fail=1
    else
        rm -f "$SINGBOX_FOLDER_PATH/ip_v4" 2> /dev/null || _fail=1
    fi
    if _is_valid_ipv6_strict "$_v6" && _ipv6_is_global "$_v6"; then
        sb_write_atomic "$SINGBOX_FOLDER_PATH/ip_v6" "$_v6" || _fail=1
    else
        rm -f "$SINGBOX_FOLDER_PATH/ip_v6" 2> /dev/null || _fail=1
    fi
    return "$_fail"
}

edit_server_ip_menu() {
    local _sel="" _in="" _cur="" _dh="" _new="" _fmt="" _pref="" _vendor=""
    while true; do
        clear
        green "========= [4][10] 节点配置修改 → 服务器地址 (server_ip) ========="
        echo ""
        _cur="$(cat "$SINGBOX_FOLDER_PATH/server_ip" 2> /dev/null | tr -d '\r\n')"
        _dh="$(cat "$SINGBOX_FOLDER_PATH/direct_host" 2> /dev/null | tr -d '\r\n')"
        green "  📌 当前 server_ip  : ${_cur:-未设置}"
        if [ -n "$_dh" ]; then
            green "  📌 当前 direct_host: ${_dh}（直连链接用域名，server_ip 仅作回退）"
        else
            yellow "  📌 当前 direct_host: 未设置（直连链接直接用 server_ip）"
        fi
        echo ""
        yellow "  server_ip = 直连协议链接里显示的地址；Argo / CDN 回源协议有自己的域名，不受影响"
        yellow "  想用域名代替 IP → 用 [4][6] 直连对外域名（掩盖 IP）"
        echo ""
        green "  1) 自动重新检测（可选 IPv4 / IPv6 / 自动）"
        green "  2) 手动指定 IP"
        purple "  0) 返回上级菜单"
        reading "请输入选择: " _sel
        case "$_sel" in
            0) return ;;
            1)
                # 地址族由用户当场指定（语义同安装时的 ippz），不按当前 server_ip 猜
                reading "  IP 偏好 [4=仅IPv4 / 6=仅IPv6 / 回车=自动(优先IPv4)]: " _pref
                case "$_pref" in
                    ""|4|6) : ;;
                    *) yellow "  无效偏好，按自动处理"; _pref="" ;;
                esac
                green "  ⏳ 正在检测出口 IP..."
                _new="$(_detect_server_ip "$_pref")" || _new=""
                if [ -n "$_new" ] && ! is_valid_ip_strict "$_new"; then _new=""; fi
                if [ -z "$_new" ]; then
                    case "$_pref" in
                        4) red "❌ 未检测到 IPv4 出口地址（网络异常，或本机没有公网 IPv4）" ;;
                        6) red "❌ 未检测到 IPv6 出口地址（网络异常，或本机没有公网 IPv6）" ;;
                        *) red "❌ 检测失败（网络异常，或无法访问 IP 回显服务 icanhazip.com）" ;;
                    esac
                    menu_pause
                    continue
                fi
                _fmt="$(format_ip_for_log "$_new")"
                if [ "$_fmt" = "$_cur" ]; then
                    yellow "检测结果与当前 server_ip 相同（${_fmt}），无需修改"
                    menu_pause
                    continue
                fi
                if ! sb_write_atomic "$SINGBOX_FOLDER_PATH/server_ip" "$_fmt"; then
                    red "❌ 写入 server_ip 文件失败，服务器地址未修改"
                    menu_pause
                    continue
                fi
                if ! refresh_alt_family_ips; then
                    yellow "  ⚠️ 刷新另一地址族 IP 文件（ip_v4/ip_v6）失败，备用节点可能仍用旧地址"
                fi
                if ! refresh_sb_and_sub; then
                    red "❌ server_ip 已写入为 ${_fmt}，但节点/订阅刷新或服务重启失败，请检查上方提示/日志"
                    menu_pause
                    continue
                fi
                green "✅ server_ip 已更新: ${_cur:-未设置} → ${_fmt}"
                green "   节点链接与订阅已按新地址重新生成"
                menu_pause
                ;;
            2)
                reading "  请输入新的服务器 IP（IPv4 / IPv6，回车=取消）: " _in
                [ -z "$_in" ] && { yellow "已取消"; menu_pause; continue; }
                if ! is_valid_ip_strict "$_in"; then
                    red "❌ IP 格式非法（只接受合法 IPv4 / IPv6；想用域名请走 [4][6]）"
                    menu_pause
                    continue
                fi
                _fmt="$(format_ip_for_log "$_in")"
                if [ "$_fmt" = "$_cur" ]; then
                    yellow "与当前 server_ip 相同，无需修改"
                    menu_pause
                    continue
                fi
                # 手动指定也提示一下：CDN 厂商的 IP 当节点地址连的是边缘节点
                _vendor="$(_ip_cdn_vendor "$(strip_ip_brackets_all "$_in")")" || _vendor=""
                if [ -n "$_vendor" ]; then
                    yellow "  ⚠️ ${_fmt} 属于 ${_vendor}（CDN 厂商）：客户端会连到 CDN 边缘节点，通常不是本机"
                fi
                if ! sb_write_atomic "$SINGBOX_FOLDER_PATH/server_ip" "$_fmt"; then
                    red "❌ 写入 server_ip 文件失败，服务器地址未修改"
                    menu_pause
                    continue
                fi
                if ! refresh_alt_family_ips; then
                    yellow "  ⚠️ 刷新另一地址族 IP 文件（ip_v4/ip_v6）失败，备用节点可能仍用旧地址"
                fi
                if ! refresh_sb_and_sub; then
                    red "❌ server_ip 已写入为 ${_fmt}，但节点/订阅刷新或服务重启失败，请检查上方提示/日志"
                    menu_pause
                    continue
                fi
                green "✅ server_ip 已更新: ${_cur:-未设置} → ${_fmt}"
                green "   节点链接与订阅已按新地址重新生成"
                menu_pause
                ;;
            *) yellow "无效选项"; sleep 1 ;;
        esac
    done
}

# 节点配置修改主菜单
node_config_menu() {
    local _ch
    while true; do
        clear
        green "========= [4] 节点配置修改 (node) ========="
        echo ""
        green "  1) 端口修改"
        green "  2) 订阅设置 (修改订阅端口 / 取消订阅)"
        green "  3) SNI / CDN 设置修改"
        green "  4) Argo 隧道修改"
        green "  5) 切换 Argo 使用协议 (Vmess-WS-TLS / Trojan-WS-TLS / Vless-WS-TLS)"
        green "  6) 直连对外域名 (掩盖IP)"
        if sb_inbound_exists "socks5-sb"; then
            local _wl_status="未开启"
            local _wl_menu_flag=""
            [ -s "$SINGBOX_FOLDER_PATH/socks5_wl_flag" ] && _wl_menu_flag=$(cat "$SINGBOX_FOLDER_PATH/socks5_wl_flag" | tr -d '\r\n')
            if is_true "$_wl_menu_flag"; then
                _wl_status="已开启"
            fi
            green "  7) Socks5 IP白名单管理 (当前：${_wl_status})"
        fi
        green "  8) 身份信息 (UUID / 名称前缀 / Socks5 账号 / Reality 密钥)"
        green "  9) WS-CDN 回源协议 (Vmess / Vless / Trojan 开关)"
        green "  10) 服务器地址 (server_ip)"
        purple "  0) 返回主菜单"
        reading "请输入选择: " _ch
        case "$_ch" in
            0) return ;;
            1) edit_ports_menu ;;
            2) edit_subscription_menu ;;
            3) edit_snis_menu ;;
            4) edit_argo_menu ;;
            5) edit_argo_protocol_menu ;;
            6) edit_mask_host_menu ;;
            7) edit_socks5_whitelist_menu ;;
            8) edit_identity_menu ;;
            9) edit_ws_cdn_proto_menu ;;
            10) edit_server_ip_menu ;;
            *) yellow "无效选项"; sleep 1 ;;
        esac
    done
}

# 显示日志文件尾部（剥离 ANSI 颜色码）；参数：文件路径 标题 空文件提示 [行数]
show_log_file() {
    local _log="$1" _title="$2" _hint="$3" _lines="${4:-100}" _e
    echo "$_lines" | grep -qE '^[0-9]+$' || _lines=100
    # 显示时剥离 ANSI 颜色码（兼容安装被中断后日志残留颜色码的情况）
    _e=$(printf '\033')
    echo ""
    green "=== $_title (最近 $_lines 行) ==="
    if [ -s "$_log" ]; then
        tail -n "$_lines" "$_log" | sed "s/$_e\[[0-9;?]*[A-Za-z]//g"
    else
        yellow "$_hint"
    fi
    echo ""
}

# ---- 日志菜单辅助：问行数再显示（统一入口，避免每项重复 5 行）----
_log_ask_and_show() { # 文件 标题 提示
    local _l=100
    reading "显示最近行数 (默认100): " _l
    show_log_file "$1" "$2" "$3" "$_l"
    menu_pause
}

# systemd journal（systemd 的启停/退出码/reload 记录只在 journal 里）
journal_log_menu() {
    local _ch _u _l
    while true; do
        clear
        green "========= [10][9] systemd journal ========="
        echo ""
        green "  1) sb              （sing-box）"
        green "  2) argo            （cloudflared）"
        green "  3) $SB_NGINX_SVC            （沙箱 nginx）"
        green "  4) 三个一起看"
        purple "  0) 返回"
        reading "请输入选择: " _ch
        case "$_ch" in
            0) return ;;
            1) _u="sb" ;;
            2) _u="argo" ;;
            3) _u="$SB_NGINX_SVC" ;;
            4) _u="" ;;
            *) yellow "无效选项"; sleep 1; continue ;;
        esac
        _l=100
        reading "显示最近行数 (默认100): " _l
        echo "$_l" | grep -qE '^[0-9]+$' || _l=100
        if ! command -v journalctl > /dev/null 2>&1; then
            yellow "本机没有 journalctl（openrc / 无 systemd 环境），请用上面的日志文件项"
            menu_pause
            continue
        fi
        echo ""
        if [ -n "$_u" ]; then
            green "=== journalctl -u $_u (最近 $_l 行) ==="
            journalctl -u "$_u" --no-pager -n "$_l" 2>/dev/null \
                || yellow "暂无记录：journalctl -u $_u"
        else
            for _u in sb argo "$SB_NGINX_SVC"; do
                green "=== journalctl -u $_u (最近 $_l 行) ==="
                journalctl -u "$_u" --no-pager -n "$_l" 2>/dev/null || yellow "暂无记录：$_u"
                echo ""
            done
        fi
        echo ""
        menu_pause
    done
}

# 上一轮日志：*.log.prev（脚本重启前保的现场）与轮转出来的 *.log.1
prev_log_menu() {
    local _i _f _ch _pick _l
    local _list="" _n=0
    while true; do
        _list=""
        _n=0
        clear
        green "========= [10][11] 上一轮日志 ========="
        echo ""
        for _f in "$LOGS_DIR"/*.prev "$LOGS_DIR"/*.log.1 "$SB_NGINX_LOGS_DIR"/*.log.1; do
            [ -f "$_f" ] || continue
            _n=$((_n + 1))
            _list="$_list$_n|$_f
"
            printf "  %2d) %-46s %s\n" "$_n" "$_f" "$(du -h "$_f" 2>/dev/null | awk '{print $1}')"
        done
        echo ""
        if [ "$_n" -eq 0 ]; then
            yellow "暂无上一轮日志（还没发生过重启/轮转，或已被清理）"
            menu_pause
            return
        fi
        purple "   0) 返回"
        reading "请输入选择: " _ch
        case "$_ch" in
            0) return ;;
            '' | *[!0-9]*) yellow "无效选项"; sleep 1; continue ;;
        esac
        if ! _is_choice_int_in_range "$_ch" 1 "$_n"; then
            yellow "无效选项"; sleep 1; continue
        fi
        _pick=$(printf '%s' "$_list" | awk -F'|' -v n=$((10#$_ch)) '$1==n {print $2}')
        [ -n "$_pick" ] || { yellow "读取失败"; sleep 1; continue; }
        _l=200
        reading "显示最近行数 (默认200): " _l
        show_log_file "$_pick" "上一轮日志：$(basename "$_pick")" "文件为空：$_pick" "$_l"
        menu_pause
    done
}

# 实时跟踪：查偶发掉线时挂着看
follow_log_menu() {
    local _ch _log
    while true; do
        clear
        green "========= [10][12] 实时跟踪 (tail -f) ========="
        echo ""
        yellow "  按 Ctrl-C 结束跟踪，回到本菜单"
        echo ""
        green "  1) Sing-box 运行日志"
        green "  2) Argo (cloudflared) 日志"
        green "  3) Nginx 错误日志"
        green "  4) Nginx 访问日志"
        green "  5) 看门狗日志"
        purple "  0) 返回"
        reading "请输入选择: " _ch
        case "$_ch" in
            0) return ;;
            1) _log="$LOGS_DIR/singbox.log" ;;
            2) _log="$LOGS_DIR/argo.log" ;;
            3) _log="$SB_NGINX_LOGS_DIR/error.log" ;;
            4) _log="$SB_NGINX_LOGS_DIR/access.log" ;;
            5) _log="$LOGS_DIR/watchdog.log" ;;
            *) yellow "无效选项"; sleep 1; continue ;;
        esac
        if [ ! -f "$_log" ]; then
            yellow "暂无该日志：$_log"
            menu_pause
            continue
        fi
        echo ""
        green "=== 跟踪 ${_log}（Ctrl-C 结束）==="
        # 子 shell 里捕获 INT（不能设成 SIG_IGN：忽略的信号会被 tail 继承，Ctrl-C 就永远停不掉）：
        # tail 按默认动作退出，脚本本身继续跑回菜单
        trap ':' INT
        tail -n 30 -f "$_log" 2>/dev/null
        trap - INT
        echo ""
        green "=== 已结束跟踪 ==="
        menu_pause
    done
}

# 诊断包输出前脱敏：UUID（订阅地址 / ws 路径里的凭据）与 32 位十六进制凭据统一替换
_diag_redact() {
    sed -E 's/[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}/<uuid>/g; s/[0-9a-fA-F]{32}/<uuid>/g'
}

# 一键诊断包：把排查「异常/停止」要看的东西收进一个文件，方便直接发出来
gen_diag_bundle() {
    local _ts _out _u _lf _pstat _oom
    _ts=$(date '+%Y%m%d-%H%M%S')
    if ! mkdir -p "$LOGS_DIR" 2>/dev/null; then
        red "❌ 无法创建日志目录：$LOGS_DIR"
        return 1
    fi
    _out="$LOGS_DIR/diag-$_ts.txt"
    if ! {
        echo "================= sb 诊断包 ================="
        echo "时间     : $(date '+%F %T %Z')"
        echo "脚本版本 : $VERSION ($SB_SCRIPT_NAME)"
        echo "主机     : $(uname -srm) / $(hostname 2>/dev/null)"
        echo "目录     : $SINGBOX_FOLDER_PATH"
        echo ""

        echo "--- 服务状态（退出码 / 重启次数 / 启停时间）---"
        if command -v systemctl > /dev/null 2>&1 && [ -d /run/systemd/system ]; then
            for _u in sb argo "$SB_NGINX_SVC"; do
                [ -f "/etc/systemd/system/${_u}.service" ] || continue
                echo "[$_u] is-active=$(systemctl is-active "$_u" 2>/dev/null) is-enabled=$(systemctl is-enabled "$_u" 2>/dev/null) is-failed=$(systemctl is-failed "$_u" 2>/dev/null)"
                systemctl show "$_u" --no-pager 2>/dev/null \
                    -p Result -p ExecMainStatus -p ExecMainCode -p NRestarts \
                    -p ActiveEnterTimestamp -p InactiveEnterTimestamp -p ExecMainExitTimestamp
            done
        elif command -v rc-service > /dev/null 2>&1; then
            for _u in sing-box argo "$SB_NGINX_SVC"; do
                [ -e "/etc/init.d/$_u" ] || continue
                echo "[$_u] $(rc-service "$_u" status 2>&1 | tr '\n' ' ')"
            done
        else
            echo "无 systemd / openrc（nohup 模式）"
        fi
        echo ""

        echo "--- 进程 ---"
        _pstat=""
        if command -v pgrep > /dev/null 2>&1; then
            # 不能用 pgrep -a：BusyBox（Alpine）的 pgrep 不支持 -a，会直接失败导致这里永远报「未发现」
            _pstat="$(pgrep -f "sing-box|cloudflared|nginx" 2>/dev/null | while IFS= read -r _pid; do
                [ -n "$_pid" ] || continue
                if [ -r "/proc/$_pid/cmdline" ]; then
                    printf '%s ' "$_pid"
                    tr '\0' ' ' < "/proc/$_pid/cmdline" 2>/dev/null
                    echo
                fi
            done | sed 's/--token[= ][^ ]*/--token ***/g' | _diag_redact)"
        fi
        if [ -z "$_pstat" ] && command -v ps > /dev/null 2>&1; then
            _pstat="$(ps -ef 2>/dev/null | grep -E 'sing-box|cloudflared|nginx' | grep -v '[g]rep' \
                | sed 's/--token[= ][^ ]*/--token ***/g' | _diag_redact)"
        fi
        if [ -n "$_pstat" ]; then
            printf '%s\n' "$_pstat"
        else
            echo "（未发现相关进程）"
        fi
        echo ""

        echo "--- 端口 ---"
        (ss -lntup 2>/dev/null || netstat -lntup 2>/dev/null) | grep -iE "sing-box|cloudflared|nginx" || echo "（未取到，可能无 ss/netstat）"
        echo ""

        echo "--- 资源 ---"
        free -m 2>/dev/null | head -3
        df -h / 2>/dev/null
        echo ""

        echo "--- OOM / 内核异常 ---"
        _oom="$(dmesg 2>/dev/null | grep -iE "oom|killed process|out of memory|segfault" | tail -20)"
        if [ -n "$_oom" ]; then
            printf '%s\n' "$_oom"
        else
            echo "（无记录 / 无权限读取 dmesg）"
        fi
        echo ""

        echo "--- 日志文件清单 ---"
        ls -lh "$LOGS_DIR" 2>/dev/null
        ls -lh "$SB_NGINX_LOGS_DIR" 2>/dev/null
        echo ""

        for _lf in singbox.log argo.log stop_reason.log watchdog.log argo-regen.log supervise-singbox.log supervise-argo.log; do
            echo "--- tail 60: logs/$_lf ---"
            if [ -s "$LOGS_DIR/$_lf" ]; then
                tail -n 60 "$LOGS_DIR/$_lf" | sed "s/$(printf '\033')\[[0-9;?]*[A-Za-z]//g" | _diag_redact
            else
                echo "（空 / 不存在）"
            fi
            echo ""
        done
        for _lf in error.log access.log; do
            echo "--- tail 40: nginx/logs/$_lf ---"
            if [ -s "$SB_NGINX_LOGS_DIR/$_lf" ]; then
                tail -n 40 "$SB_NGINX_LOGS_DIR/$_lf" | _diag_redact
            else
                echo "（空 / 不存在）"
            fi
            echo ""
        done

        if command -v journalctl > /dev/null 2>&1; then
            for _u in sb argo "$SB_NGINX_SVC"; do
                echo "--- journalctl -u $_u -n 60 ---"
                { journalctl -u "$_u" --no-pager -n 60 2>/dev/null || echo "（无记录）"; } \
                    | sed 's/--token[= ][^ ]*/--token ***/g' | _diag_redact
                echo ""
            done
        fi
        echo "================= 诊断包结束 ================="
    } > "$_out" 2>&1 || [ ! -s "$_out" ] || ! grep -q '^================= 诊断包结束' "$_out" 2> /dev/null; then
        red "❌ 诊断包写入失败或内容不完整：$_out"
        rm -f "$_out" 2>/dev/null
        return 1
    fi
    chmod 600 "$_out" 2>/dev/null || true
    echo ""
    green "✅ 诊断包已生成：$_out"
    echo "   大小：$(wc -c < "$_out" 2>/dev/null) 字节"
    yellow "   提示：内含节点端口/域名等信息（敏感信息已尽量打码），转发前请自行过目"
}

interactive_log_menu() {
    local _ch
    while true; do
        clear
        green "========= [10] 查看日志 ========="
        echo ""
        yellow "  【运行日志】"
        green "   1) Sing-box 运行日志          logs/singbox.log"
        green "   2) Argo (cloudflared) 日志    logs/argo.log"
        green "   3) Nginx 错误日志             nginx/logs/error.log"
        green "   4) Nginx 访问日志             nginx/logs/access.log"
        echo ""
        yellow "  【守护 / 排障日志】"
        green "   5) 服务停止原因日志           logs/stop_reason.log"
        green "   6) 看门狗日志（拉起记录）     logs/watchdog.log"
        green "   7) Argo 重生成/上报日志       logs/argo-regen.log"
        green "   8) 守护进程日志               logs/supervise-*.log"
        echo ""
        yellow "  【系统日志】"
        green "   9) systemd journal (sb/argo/sb-nginx)"
        echo ""
        yellow "  【其他】"
        green "  10) 脚本安装日志               logs/install.log（仅最近一次）"
        green "  11) 上一轮日志                 *.log.prev / *.log.1"
        green "  12) 实时跟踪                   tail -f"
        green "  13) 一键诊断包                 logs/diag-时间.txt"
        purple "   0) 返回主菜单"
        reading "请输入选择: " _ch
        case "$_ch" in
            0) return ;;
            1)
                _log_ask_and_show "$LOGS_DIR/singbox.log" "Sing-box 日志" "暂无日志：$LOGS_DIR/singbox.log"
                ;;
            2)
                _log_ask_and_show "$LOGS_DIR/argo.log" "Argo (cloudflared) 日志" "暂无日志：$LOGS_DIR/argo.log"
                ;;
            3)
                _log_ask_and_show "$SB_NGINX_LOGS_DIR/error.log" "Nginx 错误日志（沙箱）" "暂无日志：$SB_NGINX_LOGS_DIR/error.log"
                ;;
            4)
                _log_ask_and_show "$SB_NGINX_LOGS_DIR/access.log" "Nginx 访问日志（沙箱）" "暂无日志：$SB_NGINX_LOGS_DIR/access.log"
                ;;
            5)
                _log_ask_and_show "$LOGS_DIR/stop_reason.log" "服务停止原因日志" "暂无停止记录：服务运行正常时不会产生记录"
                ;;
            6)
                _log_ask_and_show "$LOGS_DIR/watchdog.log" "看门狗日志" "暂无记录：看门狗只在拉起服务/换 argo 域名时写日志"
                ;;
            7)
                _log_ask_and_show "$LOGS_DIR/argo-regen.log" "Argo 重生成/上报日志" "暂无记录：临时隧道换域名时才会有内容"
                ;;
            8)
                clear
                green "========= [10][8] 守护进程日志 ========="
                echo ""
                green "  1) supervise-singbox.log （openrc + supervise-daemon）"
                green "  2) supervise-argo.log"
                purple "  0) 返回"
                reading "请输入选择: " _ch
                case "$_ch" in
                    1) _log_ask_and_show "$LOGS_DIR/supervise-singbox.log" "sing-box 守护进程日志" "暂无：本机可能用 systemd 或 nohup 模式，没有这个文件" ;;
                    2) _log_ask_and_show "$LOGS_DIR/supervise-argo.log" "argo 守护进程日志" "暂无：本机可能用 systemd 或 nohup 模式，没有这个文件" ;;
                    *) : ;;
                esac
                ;;
            9) journal_log_menu ;;
            10)
                if [ -s "$LOGS_DIR/install.log" ]; then
                    green "=== 脚本安装日志（仅保留最近一次安装） ==="
                    cat "$LOGS_DIR/install.log"
                else
                    yellow "暂无安装日志：执行 ins/rep 或菜单安装后自动生成"
                fi
                menu_pause
                ;;
            11) prev_log_menu ;;
            12) follow_log_menu ;;
            13) gen_diag_bundle; menu_pause ;;
            *) yellow "无效选项"; sleep 1 ;;
        esac
    done
}

# ================== 分流管理 (rt) ==================
# 参照 lwsb.sh 的 WARP 分流管理实现，适配本脚本的单文件配置 (sb.json)
# 分流规则插入在 sniff 之后、resolve 之前，保留 sing-box 默认行为

# 分流服务 tag -> 远程规则集 URL
rt_rule_set_url() {
    local tag="$1"
    case "$tag" in
        openai)   echo "https://raw.githubusercontent.com/MetaCubeX/meta-rules-dat/sing/geo-lite/geosite/openai.srs" ;;
        claude)   echo "https://main.ssss.nyc.mn/claude.srs" ;;
        gemini)   echo "https://main.ssss.nyc.mn/gemini.srs" ;;
        google)   echo "https://raw.githubusercontent.com/MetaCubeX/meta-rules-dat/sing/geo-lite/geosite/google.srs" ;;
        tiktok)   echo "https://raw.githubusercontent.com/MetaCubeX/meta-rules-dat/sing/geo-lite/geosite/tiktok.srs" ;;
        twitter)  echo "https://raw.githubusercontent.com/MetaCubeX/meta-rules-dat/sing/geo-lite/geosite/twitter.srs" ;;
        youtube)  echo "https://raw.githubusercontent.com/MetaCubeX/meta-rules-dat/sing/geo-lite/geosite/youtube.srs" ;;
        netflix)  echo "https://raw.githubusercontent.com/MetaCubeX/meta-rules-dat/sing/geo-lite/geosite/netflix.srs" ;;
        telegram) echo "https://raw.githubusercontent.com/MetaCubeX/meta-rules-dat/sing/geo-lite/geosite/telegram.srs" ;;
    esac
}

# 标记用户已在分流菜单里使用 wireguard-out：下次安装 sbbout 不再按旧 WARP 解锁逻辑清理这些规则
rt_mark_custom_warp() {
    ( umask 077; : > "$SINGBOX_FOLDER_PATH/.warp_custom" ) 2> /dev/null
}

# 确保 wireguard-out (WARP) endpoint 存在（默认分流出口，参照 lwsb endpoints.json）
rt_ensure_wireguard() {
    local sbj="$SINGBOX_FOLDER_PATH/sb.json"
    if jq -e '.endpoints[]? | select(.tag == "wireguard-out")' "$sbj" > /dev/null 2>&1; then
        rt_mark_custom_warp || return 1
        return 0
    fi
    sbj_jq_write "$SINGBOX_FOLDER_PATH/.sb.tmp.$$" '.endpoints = (.endpoints // []) + [{
            type: "wireguard",
            tag: "wireguard-out",
            mtu: 1280,
            address: ["172.16.0.2/32", "2606:4700:110:8dfe:d141:69bb:6b80:925/128"],
            private_key: "YFYOAdbw1bKTHlNNi+aEjBM3BO7unuFC5rOkMRAz9XY=",
            peers: [{
                address: "engage.cloudflareclient.com",
                port: 2408,
                public_key: "bmXOC+F1FxEMF9dyiK2H5/1SUtzH0JuVo51h2wPfgyo=",
                allowed_ips: ["0.0.0.0/0", "::/0"],
                reserved: [78, 135, 76]
            }]
        }]' "$sbj" && sbj_save "$SINGBOX_FOLDER_PATH/.sb.tmp.$$" || return 1
    rt_mark_custom_warp
}

# 确保 route.rule_set 中已定义该 tag 的远程规则集
rt_ensure_rule_set() {
    local tag="$1" url
    url="$(rt_rule_set_url "$tag")"
    local sbj="$SINGBOX_FOLDER_PATH/sb.json"
    sbj_jq_write "$SINGBOX_FOLDER_PATH/.sb.tmp.$$" --arg tag "$tag" --arg url "$url" '
        .route.rule_set = (.route.rule_set // [])
        | if ([.route.rule_set[] | .tag] | index($tag)) == null then
            .route.rule_set += [{tag: $tag, type: "remote", format: "binary", url: $url, download_detour: "direct"}]
          else . end
    ' "$sbj" && sbj_save "$SINGBOX_FOLDER_PATH/.sb.tmp.$$"
}

# 清理 route.rule_set 中已无规则引用的定义
rt_remove_unused_rule_sets() {
    local sbj="$SINGBOX_FOLDER_PATH/sb.json"
    sbj_jq_write "$SINGBOX_FOLDER_PATH/.sb.tmp.$$" '(
        . as $doc
        | ((($doc.route.rules // []) + ($doc.dns.rules // []))
           | map(recurse(.rules[]?))
           | map(.rule_set[]?)
           | unique) as $used
        | $doc
        | .route.rule_set = [.route.rule_set[]? | select((.tag // "") as $t | ($used | index($t)) != null)]
    )' "$sbj" && sbj_save "$SINGBOX_FOLDER_PATH/.sb.tmp.$$"
}

# 读取现有 resolve 规则的 DNS 策略（无则用 prefer_ipv6）
rt_get_strategy() {
    jq -r '.route.rules[]? | select(.action == "resolve") | .strategy // empty' \
        "$SINGBOX_FOLDER_PATH/sb.json" | head -1
}

# 分流管理入口
rt_manage() {
    if ! is_installed_sb; then
        yellow "sing-box 尚未安装！请先安装节点。"; menu_pause; return
    fi
    local sbj="$SINGBOX_FOLDER_PATH/sb.json"
    local _ch _rules _outs
    while true; do
        clear
        green "========= [5] 分流管理 (rt) ========="
        echo ""
        green "当前已启用的分流规则集:"
        _rules=$(jq -r '.route.rules[]? | recurse(.rules[]?) | select(.rule_set != null) | .rule_set[]?' "$sbj" 2>/dev/null | sort -u)
        if [ -n "$_rules" ]; then
            echo "$_rules" | while read -r _tag; do
                green "  - $_tag"
            done
        else
            yellow "  无"
        fi
        echo ""
        green "已添加的 socks/http 代理出站:"
        _outs=$(jq -r '
            . as $doc
            | [.outbounds[]? | select(.type == "socks" or .type == "http")] as $os
            | [$os[] | (.tag as $t
                | ([$doc.route.rules[]? | select(.inbound != null and .outbound == $t) | .inbound[]?]) as $a
                | "  - \($t) [\(.type)]" + (if ($a | length) > 0 then " (附着: \($a | join(", ")))" else "" end))]
            | .[]
        ' "$sbj" 2>/dev/null)
        if [ -n "$_outs" ]; then
            echo "$_outs"
        else
            yellow "  无"
        fi
        echo ""
        yellow "  匹配优先级: 网站分流 > 协议附着代理 > 原IP直连（先命中分流，分流不中再走协议附着的代理）"
        echo ""
        green "  1) 设置分流服务 (未添加socks/http直接设置则使用WARP)"
        red   "  2) 删除分流服务"
        green "  3) 添加 Socks5/HTTP 出站"
        green "  4) 查看代理下附着了哪些协议"
        red   "  5) 删除 Socks5/HTTP 出站"
        green "  6) 查看各协议对应的代理出口"
        green "  7) 修改各协议使用的代理"
        purple "  0) 返回主菜单"
        reading "请输入选择: " _ch
        case "$_ch" in
            1) add_rule_menu ;;
            2) delete_rule_menu ;;
            3) add_socks5_proxy ;;
            4) view_proxy_protocols ;;
            5) delete_socks5_proxy ;;
            6) rt_proxy_map ;;
            7) edit_protocol_proxy ;;
            0) return ;;
            *) yellow "无效选项"; menu_pause ;;
        esac
    done
}

# 查看各协议对应的代理出口（无代理 = 原IP出站）
rt_proxy_map() {
    local sbj="$SINGBOX_FOLDER_PATH/sb.json" _p _out _cnt=0 _final="direct"
    local _order=(vmess-sb vless-ws-sb trojan-ws-sb vmess-ws-cdn-sb vless-ws-cdn-sb trojan-ws-cdn-sb vless-reality-vision-sb hy2-sb tuic-sb anytls-sb)
    clear
    green "========= [5][6] 分流管理 → 各协议对应的代理出口 ========="
    echo ""
    _final=$(jq -r '.route.final // "direct"' "$sbj" 2>/dev/null)
    [ -n "$_final" ] || _final="direct"
    for _p in "${_order[@]}"; do
        if ! jq -e --arg t "$_p" '.inbounds[]? | select(.tag == $t)' "$sbj" >/dev/null 2>&1; then
            continue
        fi
        _out=$(jq -r --arg p "$_p" '[.route.rules[]? | select(.inbound != null) | select(.inbound | index($p)) | .outbound // empty] | .[0] // empty' "$sbj" 2>/dev/null)
        # 没有显式 inbound 规则时回落到 route.final（全局代理开启时 final 不是 direct）
        [ -n "$_out" ] || _out="$_final"
        if [ -n "$_out" ] && [ "$_out" != "direct" ]; then
            green "  ${_p} -----> ${_out}"
        else
            yellow "  ${_p} -----> 原ip出站"
        fi
        _cnt=$((_cnt+1))
    done
    if [ "$_cnt" -eq 0 ]; then
        yellow "  未检测到已安装的协议入站"
    fi
    echo ""
    yellow "  提示: 网站分流 > 协议附着代理 > 原IP直连"
    echo ""
    menu_pause
}

# 查看每个 socks/http 代理下附着了哪些协议
view_proxy_protocols() {
    local sbj="$SINGBOX_FOLDER_PATH/sb.json" _tags _t _attached
    clear
    green "========= [5][4] 分流管理 → 查看代理下附着的协议 ========="
    echo ""
    _tags=$(jq -r '[.outbounds[]? | select(.type == "socks" or .type == "http") | .tag] | .[]' "$sbj" 2>/dev/null)
    if [ -z "$_tags" ]; then
        yellow "当前没有 socks/http 代理出站。"
        menu_pause; return
    fi
    while read -r _t; do
        [ -z "$_t" ] && continue
        _attached=$(jq -r --arg tag "$_t" '[.route.rules[]? | select(.inbound != null and .outbound == $tag) | .inbound[]?] | join(", ")' "$sbj" 2>/dev/null)
        if [ -n "$_attached" ]; then
            green "  $_t → $_attached"
        else
            yellow "  $_t → 未附着任何协议"
        fi
    done <<< "$_tags"
    echo ""
    yellow "  提示: 网站分流 > 协议附着代理 > 原IP直连"
    echo ""
    menu_pause
}

# 修改某协议使用的代理（选已添加的 socks/http 代理，0=直连原IP出口，回车=取消）
edit_protocol_proxy() {
    local sbj="$SINGBOX_FOLDER_PATH/sb.json"
    local _letters=(b c d e f g h i j k) _ptags=(vless-reality-vision-sb hy2-sb tuic-sb anytls-sb vmess-sb trojan-ws-sb vless-ws-sb vmess-ws-cdn-sb vless-ws-cdn-sb trojan-ws-cdn-sb)
    local _protos=() _n _p _tag _cur _plist _choice
    clear
    green "========= [5][7] 分流管理 → 修改各协议使用的代理 ========="
    echo ""
    for _n in "${!_letters[@]}"; do
        if jq -e --arg t "${_ptags[$_n]}" '.inbounds[]? | select(.tag == $t)' "$sbj" >/dev/null 2>&1; then
            _protos+=("${_letters[$_n]}:${_ptags[$_n]}")
        fi
    done
    if [ ${#_protos[@]} -eq 0 ]; then
        yellow "未检测到已安装的协议入站（tuic/hy2/vmess/vless 等）。"; menu_pause; return
    fi

    green "已安装协议:"
    for _n in "${!_protos[@]}"; do
        green "  ${_protos[$_n]%%:*}) ${_protos[$_n]#*:}"
    done
    echo ""
    yellow "  提示: 网站分流 > 协议附着代理 > 原IP直连"
    echo ""
    reading "输入要修改的协议编号: " _choice
    _choice=$(echo "$_choice" | tr '[:upper:]' '[:lower:]' | xargs)
    _tag=""
    for _entry in "${_protos[@]}"; do
        [ "${_entry%%:*}" = "$_choice" ] && { _tag="${_entry#*:}"; break; }
    done
    if [ -z "$_tag" ]; then
        red "无效的协议编号！"; menu_pause; return
    fi

    _cur=$(jq -r --arg p "$_tag" '[.route.rules[]? | select(.inbound != null) | select(.inbound | index($p)) | .outbound // empty] | .[0] // empty' "$sbj" 2>/dev/null)
    if [ -z "$_cur" ]; then
        # 没有显式 inbound 规则时回落到 route.final（与 rt_proxy_map 一致，避免全局代理被显示成直连）
        _cur=$(jq -r '.route.final // "direct"' "$sbj" 2>/dev/null)
        [ -n "$_cur" ] || _cur="direct"
    fi
    if [ -n "$_cur" ] && [ "$_cur" != "direct" ]; then
        green "$_tag 当前使用的代理: $_cur"
    else
        yellow "$_tag 当前未使用任何代理（直连原IP出口）"
    fi

    echo ""
    green "可选代理（已添加的 socks/http 出站）:"
    _plist=$(jq -r '[.outbounds[]? | select(.type == "socks" or .type == "http") | .tag] | to_entries | .[] | "  \(.key+1)) \(.value)"' "$sbj" 2>/dev/null)
    if [ -n "$_plist" ]; then
        echo "$_plist"
    else
        yellow "  无已添加的 socks/http 代理"
    fi
    echo ""
    yellow "选择要使用的代理编号（0=直连原IP出口，直接回车=取消）:"
    reading "请输入: " _choice
    [ -z "$_choice" ] && { yellow "已取消，未做任何修改。"; menu_pause; return; }

    if [ "$_choice" = "0" ]; then
        local _final="" _add_direct=0
        _final=$(jq -r '.route.final // "direct"' "$sbj" 2>/dev/null)
        [ -n "$_final" ] || _final="direct"
        [ "$_final" != "direct" ] && _add_direct=1
        # 直连：先把该协议从所有规则的 inbound 数组里摘掉，不能删整条规则
        #（一条规则常挂多个协议，删整条会把同规则的其它协议一起改成直连）。
        # 若 route.final 是全局代理，仅摘掉后会回落到全局代理而不是直连，
        # 这时在同一份 jq 里补 direct 出站与 inbound=[协议] -> direct 显式规则（单次落盘）。
        if ! sbj_jq_write "$SINGBOX_FOLDER_PATH/.sb.tmp.$$" --arg p "$_tag" --argjson add_direct "$_add_direct" '
            . as $doc
            | (if $add_direct == 1 and ([$doc.outbounds[]? | select(.tag == "direct")] | length) == 0
               then .outbounds = ([{"type": "direct", "tag": "direct"}] + ($doc.outbounds // []))
               else . end)
            | . as $d2
            | ($d2.route.rules // []) as $R
            | ($R | map(select(.action == "sniff"))) as $sniff
            | ($R | map(select(.action == "resolve"))) as $resolve
            | ($R | map(select(.action != "sniff" and .action != "resolve"))) as $splits
            | ($splits
               | map(if (.inbound != null) and ((.inbound | index($p)) != null) then .inbound -= [$p] else . end)
               | map(select((.inbound == null) or ((.inbound | length) > 0)))) as $cleaned
            | $d2
            | .route.rules = $sniff
              + (if $add_direct == 1 then ($cleaned + [{inbound: [$p], outbound: "direct"}]) else $cleaned end)
              + $resolve
        ' "$sbj" 2> /dev/null \
            || ! sbj_save "$SINGBOX_FOLDER_PATH/.sb.tmp.$$"; then
            rm -f "$SINGBOX_FOLDER_PATH/.sb.tmp.$$" 2> /dev/null
            red "❌ 写入 sb.json 失败，配置未更新，请检查磁盘空间或权限。"
            menu_pause; return
        fi
        rm -f "$SINGBOX_FOLDER_PATH/.sb.tmp.$$" 2> /dev/null
        if ! sbrestart; then
            red "❌ 配置已更新，但服务重启失败，请检查上方提示/日志"
            menu_pause; return
        fi
        green "✅ $_tag 已改为直连（原IP出口）"
        menu_pause; return
    fi

    # 选择某个代理：把该协议移动到目标代理的 inbound 规则
    # ⚠️ 必须挡掉 0：jq 的 .[-1] 会取到最后一条，等于静默删错对象
    if ! [[ "$_choice" =~ ^[0-9]+$ ]] || [ "$_choice" -lt 1 ]; then
        red "无效的代理编号（必须 ≥ 1）！"; menu_pause; return
    fi
    _p=$(jq -r --arg idx "$_choice" '[.outbounds[]? | select(.type == "socks" or .type == "http") | .tag] | .[($idx | tonumber) - 1] // empty' "$sbj" 2>/dev/null)
    if [ -z "$_p" ]; then
        red "无效的代理编号！"; menu_pause; return
    fi
    # 同理：先把该协议从所有规则里摘掉（而不是把含有它的整条规则丢掉），
    # 再挂到目标代理上，避免同规则里的其它协议被静默改成直连
    if sbj_jq_write "$SINGBOX_FOLDER_PATH/.sb.tmp.$$" --arg p "$_p" --arg proto "$_tag" '
        . as $doc
        | ($doc.route.rules // []) as $R
        | ($R | map(select(.action == "sniff"))) as $sniff
        | ($R | map(select(.action == "resolve"))) as $resolve
        | ($R | map(select(.action != "sniff" and .action != "resolve"))) as $splits
        | ($splits
           | map(if (.inbound != null) and ((.inbound | index($proto)) != null) then .inbound -= [$proto] else . end)
           | map(select((.inbound == null) or ((.inbound | length) > 0)))) as $cleaned
        | ($cleaned | map(select(.inbound != null and .outbound == $p))) as $target
        | $doc
        | .route.rules = $sniff
          + (if ($target | length) > 0 then
                ($cleaned | map(if (.inbound != null and .outbound == $p and ((.inbound | index($proto)) == null))
                                   then .inbound += [$proto] else . end))
             else
                ($cleaned + [{inbound: [$proto], outbound: $p}])
             end)
          + $resolve
    ' "$sbj" && sbj_save "$SINGBOX_FOLDER_PATH/.sb.tmp.$$"; then
        rm -f "$SINGBOX_FOLDER_PATH/.sb.tmp.$$" 2> /dev/null
        if ! sbrestart; then
            red "❌ 配置已更新，但服务重启失败，请检查上方提示/日志"
            menu_pause; return
        fi
        green "✅ $_tag 已改用代理: $_p"
    else
        rm -f "$SINGBOX_FOLDER_PATH/.sb.tmp.$$" 2> /dev/null
        red "❌ 写入 sb.json 失败，配置未更新，请检查磁盘空间或权限。"
    fi
    menu_pause
}

# 选择要分流的服务并设置出站
add_rule_menu() {
    local _add_choice rule_tag
    clear
    green "========= [5][1] 分流管理 → 设置分流服务 ========="
    echo ""
    green "  1)  OpenAI"
    green "  2)  Claude"
    green "  3)  Gemini"
    green "  4)  Google"
    green "  5)  Tiktok"
    green "  6)  Twitter"
    green "  7)  YouTube"
    green "  8)  Netflix"
    green "  9)  Telegram"
    echo ""
    green "  10) 设置全局代理出站 (所有流量走指定代理)"
    green "  11) 恢复服务器原IP出站 (所有流量走服务器ip)"
    purple "  0)  返回上级菜单"
    reading "请输入选择: " _add_choice
    case "$_add_choice" in
        1)  rule_tag="openai"   ;;
        2)  rule_tag="claude"   ;;
        3)  rule_tag="gemini"   ;;
        4)  rule_tag="google"   ;;
        5)  rule_tag="tiktok"   ;;
        6)  rule_tag="twitter"  ;;
        7)  rule_tag="youtube"  ;;
        8)  rule_tag="netflix"  ;;
        9)  rule_tag="telegram" ;;
        10) set_global_outbound; return ;;
        11) restore_direct_outbound; return ;;
        0)  return ;;
        *)  red "无效选项"; menu_pause; add_rule_menu; return ;;
    esac

    local sbj="$SINGBOX_FOLDER_PATH/sb.json"
    local tmpj="$SINGBOX_FOLDER_PATH/.sb.tmp.$$"

    if jq -e --arg tag "$rule_tag" \
        'any(.route.rules[]? | recurse(.rules[]?) | select(.rule_set != null) | .rule_set[]?; . == $tag)' \
        "$sbj" > /dev/null 2>&1; then
        yellow "规则集 '${rule_tag}' 已启用。"; menu_pause; return
    fi

    # 选择分流流量要走的出站（排除 direct/block；WARP 在 .endpoints 里，也要一起列出）
    local -a out_tags=()
    local _ot
    while IFS= read -r _ot; do
        [ -n "$_ot" ] && out_tags+=("$_ot")
    done < <(jq -r '[(.outbounds[]?), (.endpoints[]?)] | .[]? | select(.tag != "direct" and .tag != "block") | .tag' "$sbj" 2>/dev/null)
    local selected_out _out_choice
    if [ ${#out_tags[@]} -eq 0 ]; then
        selected_out="wireguard-out"
        if ! rt_ensure_wireguard; then
            red "❌ 写入 wireguard-out 出站失败，分流规则未添加"
            menu_pause; return
        fi
        yellow "未找到其他出站，将自动使用 wireguard-out (WARP)。"
    else
        echo ""
        green "请选择分流流量要走的出站:"
        for i in "${!out_tags[@]}"; do
            green "  $((i+1)). ${out_tags[$i]}"
        done
        reading "请输入编号: " _out_choice
        if ! _is_choice_int_in_range "$_out_choice" 1 "${#out_tags[@]}"; then
            red "无效选择"; menu_pause; return
        fi
        _out_choice=$((10#$_out_choice))
        selected_out="${out_tags[$((_out_choice-1))]}"
    fi
    if [ "$selected_out" = "wireguard-out" ]; then
        if ! rt_mark_custom_warp; then
            red "❌ 标记 WARP 分流规则失败，分流规则未添加"
            menu_pause; return
        fi
    fi

    # 注入 rule_set 定义（本脚本默认不预置，需按需添加）
    if ! rt_ensure_rule_set "$rule_tag"; then
        red "❌ 写入规则集定义失败，分流规则未添加"
        menu_pause; return
    fi

    if ! sbj_jq_write "$tmpj" --arg tag "$rule_tag" --arg out "$selected_out" '
        . as $doc
        | ($doc.route.rules // []) as $R
        | ($R | map(select(.action == "sniff"))) as $sniff
        | ($R | map(select(.action == "resolve"))) as $resolve
        | ($R | map(select(.action != "sniff" and .action != "resolve"))) as $splits
        | ($splits | map(select(.rule_set != null and .outbound == $out)) | length > 0) as $has_out
        | $doc
        | if $has_out then
            .route.rules = $sniff + ([$splits[] | if (.rule_set != null and .outbound == $out) then .rule_set += [$tag] else . end]
                | sort_by(if .rule_set != null then 0 elif .inbound != null then 1 else 2 end)) + $resolve
          else
            .route.rules = $sniff + ($splits + [{rule_set: [$tag], outbound: $out}]
                | sort_by(if .rule_set != null then 0 elif .inbound != null then 1 else 2 end)) + $resolve
          end
    ' "$sbj" || ! sbj_save "$tmpj"; then
        rm -f "$tmpj" 2> /dev/null || true
        red "❌ 写入 sb.json 失败，分流规则未添加"
        menu_pause; return
    fi
    rm -f "$tmpj" 2> /dev/null || true

    if ! sbrestart; then
        red "❌ 配置已更新，但服务重启失败，请查看上方提示/日志"
        menu_pause; return
    fi
    green "'${rule_tag}' 已分流至出站 '${selected_out}'"
    menu_pause
}

# 删除分流规则集
delete_rule_menu() {
     local _del_input _tag _count
     clear
     green "========= [5][2] 分流管理 → 删除分流服务 ========="
     echo ""
     green "当前已启用的分流规则集:"
    _count=$(jq -r '[.route.rules[]? | recurse(.rules[]?) | select(.rule_set != null) | .rule_set[]?] | length' "$SINGBOX_FOLDER_PATH/sb.json" 2>/dev/null)
    if [ "$_count" -eq 0 ] 2>/dev/null || [ -z "$_count" ]; then
        yellow "  无"
        menu_pause; return
    fi
    jq -r '[.route.rules[]? | recurse(.rules[]?) | select(.rule_set != null) | .rule_set[]?] | .[]' "$SINGBOX_FOLDER_PATH/sb.json" | nl -w2 -s'. '
    reading "输入要删除的规则名称或序号: " _del_input
    if [[ "$_del_input" =~ ^[0-9]+$ ]] && [ "$_del_input" -lt 1 ]; then
        red "无效的序号（必须 ≥ 1）"; menu_pause; return
    fi
    if [[ "$_del_input" =~ ^[0-9]+$ ]]; then
        _tag=$(jq -r --arg idx "$_del_input" '[.route.rules[]? | recurse(.rules[]?) | select(.rule_set != null) | .rule_set[]?] | .[(($idx | tonumber) - 1)]' "$SINGBOX_FOLDER_PATH/sb.json")
    else
        _tag="$_del_input"
    fi
    if [ -z "$_tag" ] || [ "$_tag" = "null" ]; then
        red "无效的选择"; menu_pause; return
    fi
    if ! jq -e --arg tag "$_tag" \
        'any(.route.rules[]? | recurse(.rules[]?) | select(.rule_set != null) | .rule_set[]?; . == $tag)' \
        "$SINGBOX_FOLDER_PATH/sb.json" > /dev/null 2>&1; then
        red "规则集 '${_tag}' 不存在或未在路由规则中使用"; menu_pause; return
    fi
    if ! sbj_jq_write "$SINGBOX_FOLDER_PATH/.sb.tmp.$$" --arg tag "$_tag" '
        def has_other_match:
            . as $r
            | ["inbound","ip_version","domain","domain_suffix","domain_keyword","domain_regex",
               "ip_cidr","ip_is_private","source_ip_cidr","source_ip_is_private",
               "port","port_range","source_port","source_port_range",
               "process_name","process_path","process_path_regex","package_name",
               "user","user_id","auth_user","protocol","network","clash_mode","client"]
            | any(.[]; . as $k | ($r[$k] != null));
        def strip_rs($t):
            if type != "object" then .
            else
                (if (.rules? | type) == "array" then .rules = [.rules[] | strip_rs($t)] else . end)
                | (if (.rule_set? | type) == "array" then .rule_set -= [$t] else . end)
                | if (.type // "") == "logical" then
                    (if ((.rules // []) | length) == 0 then empty else . end)
                  elif (.rule_set? | type) == "array" and (.rule_set | length) == 0 then
                    (if has_other_match then del(.rule_set) else empty end)
                  else . end
            end;
        . as $doc
        | ($doc.route.rules // []) as $R
        | ($R | map(select(.action == "sniff"))) as $sniff
        | ($R | map(select(.action == "resolve"))) as $resolve
        | ($R | map(select(.action != "sniff" and .action != "resolve"))) as $splits
        | $doc
        | .route.rules = $sniff + ([$splits[] | strip_rs($tag)]
            | sort_by(if .rule_set != null then 0 elif .inbound != null then 1 else 2 end)) + $resolve
    ' "$SINGBOX_FOLDER_PATH/sb.json" \
        || ! sbj_save "$SINGBOX_FOLDER_PATH/.sb.tmp.$$"; then
        rm -f "$SINGBOX_FOLDER_PATH/.sb.tmp.$$" 2> /dev/null
        red "❌ 写入 sb.json 失败，规则集 '${_tag}' 未禁用"
        menu_pause
        return
    fi
    rt_remove_unused_rule_sets
    if ! sbrestart; then
        red "❌ 配置已更新，但服务重启失败，请查看上方提示/日志"
        menu_pause
        return
    fi
    if jq -e --arg tag "$_tag" \
        'any(.dns.rules[]? | recurse(.rules[]?) | select(.rule_set != null) | .rule_set[]?; . == $tag)' \
        "$SINGBOX_FOLDER_PATH/sb.json" > /dev/null 2>&1; then
        yellow "规则集 '${_tag}' 已从路由规则移除（DNS 规则仍引用它，规则集定义保留）。"
    else
        green "规则集 '${_tag}' 已禁用。"
    fi
    menu_pause
}

# 添加 Socks5/HTTP 代理出站
add_socks5_proxy() {
     local _proxy_url _proto _outbound_type _after_proto _tag_from_url _user_pass _host_port
     local _user _password _decoded _server _port _check_proto _proxy_auth _proxy_host
     local _tag _force_add _test_result _proxy_url_esc
     clear
     green "========= [5][3] 分流管理 → 添加 Socks5/HTTP 出站 ========="
     echo ""
     reading_secret "请输入代理URL (支持socks://,socks5://,http:// 支持v2rayN导出的节点链接，含凭据不回显): " _proxy_url
    [ -z "$_proxy_url" ] && { red "输入为空！"; menu_pause; return; }

    if [[ "$_proxy_url" =~ ^([a-zA-Z0-9]+):// ]]; then
        _proto="${BASH_REMATCH[1]}"
    else
        red "URL格式错误"; menu_pause; return
    fi
    [[ ! "$_proto" =~ ^(socks5|socks|http)$ ]] && { red "不支持的协议"; menu_pause; return; }
    case "$_proto" in
        socks|socks5) _outbound_type="socks" ;;
        http)         _outbound_type="http" ;;
    esac

    _after_proto="${_proxy_url#*://}"
    if [[ "$_after_proto" == *"#"* ]]; then
        _tag_from_url="${_after_proto##*#}"; _after_proto="${_after_proto%%#*}"
    else
        _tag_from_url=""
    fi

    if [[ "$_after_proto" == *"@"* ]]; then
        _user_pass="${_after_proto%%@*}"; _host_port="${_after_proto##*@}"
    else
        _user_pass=""; _host_port="$_after_proto"
    fi

    _user=""; _password=""
    if [ -n "$_user_pass" ]; then
        if [[ "$_user_pass" == *":"* ]]; then
            _user="$(url_decode_component "${_user_pass%%:*}")"
            _password="$(url_decode_component "${_user_pass#*:}")"
        else
            # v2rayN 的 socks 链接可能是 base64 编码的账号信息；先 URL 解码再 base64 解码
            local _raw_up=""
            _raw_up="$(url_decode_component "$_user_pass")"
            _decoded="$(printf '%s' "$_raw_up" | base64 -d 2> /dev/null || true)"
            if [ -n "$_decoded" ] && [[ "$_decoded" == *":"* ]]; then
                _user="${_decoded%%:*}"
                _password="${_decoded#*:}"
            else
                _user="$(url_decode_component "$_user_pass")"
            fi
        fi
    fi

    # 兼容 URL 末尾斜杠/路径/查询：socks/http 出站只认 host:port，去掉多余部分（如 socks5://1.2.3.4:7928/ → 1.2.3.4:7928）
    _host_port="${_host_port%%/*}"
    _host_port="${_host_port%%\?*}"
    # IPv6 必须走方括号分支：直接按 ':' 切会把 [2001:db8::1]:1080 切成 "[2001"
    case "$_host_port" in
        \[*\]:*)
            _server="${_host_port%]:*}"
            _server="${_server#[}"
            _server="${_server%]}"
            _port="${_host_port##*]:}"
            ;;
        *:*:*)
            red "❌ IPv6 代理地址必须使用方括号，例如 [2001:db8::1]:1080"; menu_pause; return ;;
        *)
            _server="${_host_port%%:*}"
            _port="${_host_port##*:}"
            ;;
    esac
    if [ -z "$_server" ] || ! _is_choice_int_in_range "$_port" 1 65535; then
        red "格式错误：缺少 IP 或端口非法（需 1-65535，${_host_port}）"; menu_pause; return
    fi
    # 代理地址必须是合法域名/IP 或单标签主机名（如 localhost），不能把空格/非法字符写进 sb.json
    if ! is_valid_host_or_ip "$_server" \
        && ! printf '%s' "$_server" | grep -qE '^[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?$'; then
        red "❌ 代理地址非法：${_server}（需为合法域名/IP，如 1.2.3.4、proxy.example.com）"
        menu_pause; return
    fi
    _port=$((10#$_port))

    [[ "$_proto" == "socks" || "$_proto" == "socks5" ]] && _check_proto="socks5" || _check_proto="$_proto"

    _proxy_auth=""
    if [ -n "$_user" ] || [ -n "$_password" ]; then
        _proxy_auth="$(url_encode_component "$_user"):$(url_encode_component "$_password")@"
    fi

    # 一律用本机 curl 穿代理自测：--proxy 直接交给代理本身，账号密码只到达代理这一方，
    # 不把含凭据的代理 URL 发给任何第三方检测 API（旧版发给 check.socks5.cmliussss.net 会泄露凭据）
    # IPv6 代理地址在 URL 里必须带方括号，否则 curl 解析失败（[2001:db8::1]:1080）
    _proxy_host="$_server"
    case "$_server" in
        *:*) _proxy_host="[$_server]" ;;
    esac
    # 代理 URL 含凭据：通过 curl 配置文件（stdin）传入，不放进命令行参数（避免 ps / /proc/<pid>/cmdline 泄露）
    _proxy_url_esc="$(printf '%s' "${_check_proto}://${_proxy_auth}${_proxy_host}:${_port}" | sed 's/\\/\\\\/g; s/"/\\"/g')"
    _test_result=$(printf 'proxy = "%s"\n' "$_proxy_url_esc" | curl -s --max-time 8 -K - "https://api.ip.sb/ip" 2>/dev/null)
    if [ -z "$_test_result" ]; then
        yellow "警告：经代理访问外网失败（请确认代理在运行、账号密码正确）"
        reading "是否仍然添加此代理？(y/n): " _force_add
        [[ ! "$_force_add" =~ ^[yY]$ ]] && { yellow "已取消"; menu_pause; return; }
    else
        green "代理可用，出口IP: $_test_result"
    fi

    [ -n "$_tag_from_url" ] && _tag="$_tag_from_url" || _tag="${_outbound_type}-${_server}-${_port}"
    case "$_tag" in
        direct|block|wireguard-out|socks5-sb)
            red "标签 '$_tag' 为系统保留，请换一个名称"
            menu_pause; return ;;
    esac
    if jq -e --arg tag "$_tag" '[.outbounds[]?.tag, .inbounds[]?.tag, .endpoints[]?.tag, .route.rule_set[]?.tag] | index($tag)' "$SINGBOX_FOLDER_PATH/sb.json" >/dev/null 2>&1; then
        red "标签 '$_tag' 已存在"; menu_pause; return
    fi

    # 根据是否有账号密码，决定写入字段，避免空字符串导致 sing-box 报错
    # 注意 username / password 只要有一个非空就要写入，不能只写「两者都有」的情况（否则凭据被静默丢弃）
    local _save_ok=1
    if [ -n "$_user" ] || [ -n "$_password" ]; then
        sbj_jq_write "$SINGBOX_FOLDER_PATH/.sb.tmp.$$" --arg type "$_outbound_type" --arg tag "$_tag" --arg server "$_server" \
           --arg port "$_port" --arg user "$_user" --arg password "$_password" \
           '.outbounds = (.outbounds // []) + [
              ({type:$type, tag:$tag, server:$server, server_port:($port|tonumber)})
              + (if $user != "" then {username:$user} else {} end)
              + (if $password != "" then {"password":$password} else {} end)
            ]' \
           "$SINGBOX_FOLDER_PATH/sb.json" && sbj_save "$SINGBOX_FOLDER_PATH/.sb.tmp.$$" || _save_ok=0
    else
        sbj_jq_write "$SINGBOX_FOLDER_PATH/.sb.tmp.$$" --arg type "$_outbound_type" --arg tag "$_tag" --arg server "$_server" \
           --arg port "$_port" \
           '.outbounds = (.outbounds // []) + [{"type":$type,"tag":$tag,"server":$server,"server_port":($port|tonumber)}]' \
           "$SINGBOX_FOLDER_PATH/sb.json" && sbj_save "$SINGBOX_FOLDER_PATH/.sb.tmp.$$" || _save_ok=0
    fi
    if [ "$_save_ok" != "1" ]; then
        rm -f "$SINGBOX_FOLDER_PATH/.sb.tmp.$$" 2> /dev/null
        red "❌ 写入 sb.json 失败，代理出站未添加"
        menu_pause
        return
    fi

    if ! sbrestart; then
        red "❌ 代理出站已写入，但服务重启失败，请查看上方提示/日志"
        menu_pause
        return
    fi
    green "$_tag 代理出站已添加"
    reading "是否为此代理指定附着的协议？(y/n，直接回车=否): " _attach_now
    if [[ "$_attach_now" =~ ^[yY]$ ]]; then
        attach_socks5_proxy "$_tag" 3
    fi
    menu_pause
}

# 删除 Socks5/HTTP 代理出站
delete_socks5_proxy() {
     local _out_list _del_input _tag _del_type _used_inbound _used_rule _used_final _used_detour _del_confirm
     clear
     green "========= [5][5] 分流管理 → 删除 Socks5/HTTP 出站 ========="
     echo ""
     green "当前 socks/http 代理出站（可删除）:"
    _out_list=$(jq -r '[.outbounds[]? | select(.type == "socks" or .type == "http")] | to_entries | .[] | "\(.key+1). \(.value.tag) [\(.value.type)]"' "$SINGBOX_FOLDER_PATH/sb.json" 2>/dev/null)
    [ -z "$_out_list" ] && { yellow "没有可删除的 socks/http 代理出站。"; menu_pause; return; }
    echo "$_out_list"

    reading "输入要删除的代理编号或标签: " _del_input
    if [[ "$_del_input" =~ ^[0-9]+$ ]]; then
        # 必须挡掉 0：jq 的 .[-1] 会取到最后一条，输入 0 会静默删掉最后一个代理
        if [ "$_del_input" -lt 1 ]; then
            red "无效的编号（必须 ≥ 1）"; menu_pause; return
        fi
        _tag=$(jq -r --arg idx "$_del_input" '.outbounds | map(select(.type == "socks" or .type == "http")) | .[($idx | tonumber)-1].tag // empty' "$SINGBOX_FOLDER_PATH/sb.json")
        [ -z "$_tag" ] && { red "编号无效！"; menu_pause; return; }
    else
        _tag="$_del_input"
        _del_type=$(jq -r --arg tag "$_tag" '.outbounds[]? | select(.tag == $tag) | .type' "$SINGBOX_FOLDER_PATH/sb.json" 2>/dev/null)
        [ -z "$_del_type" ] && { red "标签 '$_tag' 不存在！"; menu_pause; return; }
        if [ "$_del_type" != "socks" ] && [ "$_del_type" != "http" ]; then
            red "'$_tag' 不是 socks/http 代理出站，不可删除！"
            menu_pause; return
        fi
    fi
    [ "$_tag" = "wireguard-out" ] && { red "wireguard-out 为系统内置，不可删除！"; menu_pause; return; }

    # 检查该代理是否正被协议/分流规则使用
    _used_inbound=$(jq -r --arg tag "$_tag" '
        [.route.rules[]? | select(.inbound != null and .outbound == $tag) | .inbound[]?] | join(", ")
    ' "$SINGBOX_FOLDER_PATH/sb.json" 2>/dev/null)
    _used_rule=$(jq -r --arg tag "$_tag" '
        [.route.rules[]?
         | select(.outbound == $tag and ((.inbound // []) | length) == 0)
         | if .rule_set != null then .rule_set[]?
           elif .domain != null then (.domain[]? | "domain:" + .)
           elif .domain_suffix != null then (.domain_suffix[]? | "domain_suffix:" + .)
           elif .domain_keyword != null then (.domain_keyword[]? | "domain_keyword:" + .)
           else "自定义规则" end
        ] | unique | join(", ")
    ' "$SINGBOX_FOLDER_PATH/sb.json" 2>/dev/null)
    # 全局出口（route.final）指向它时必须一并改回 direct，否则 final 悬空 → sing-box 直接拒绝启动
    _used_final=""
    if [ "$(jq -r '.route.final // ""' "$SINGBOX_FOLDER_PATH/sb.json" 2>/dev/null)" = "$_tag" ]; then
        _used_final="全局出口(route.final)"
    fi
    # 其他出站通过 detour 链到它：不处理会留下悬空 detour，导致重启校验失败
    _used_detour=$(jq -r --arg tag "$_tag" '[.outbounds[]? | select(.detour == $tag) | .tag] | join(", ")' "$SINGBOX_FOLDER_PATH/sb.json" 2>/dev/null)
    if [ -n "$_used_inbound" ] || [ -n "$_used_rule" ] || [ -n "$_used_final" ] || [ -n "$_used_detour" ]; then
        echo ""
        yellow "⚠️  该代理当前正在被以下对象使用："
        [ -n "$_used_inbound" ] && yellow "    附着协议: ${_used_inbound}"
        [ -n "$_used_rule" ] && yellow "    分流/自定义规则: ${_used_rule}"
        [ -n "$_used_final" ] && yellow "    ${_used_final}"
        [ -n "$_used_detour" ] && yellow "    链式出站(detour): ${_used_detour}"
        echo ""
        yellow "删除后将自动解除这些关联（相关协议/服务改走服务器原IP出站）。"
        reading "确认删除该被使用中的代理？(y/n，直接回车=否): " _del_confirm
        if ! [[ "$_del_confirm" =~ ^[yY]$ ]]; then
            green "已取消删除，未做任何修改。"; menu_pause; return
        fi
    fi

    # 原子完成：route.final 复位（若指向该出站）+ 删除出站 + 清理引用该出站的分流规则，
    # 任一步失败都不落盘，避免留下悬空引用或被部分修改的配置
    if ! sbj_jq_write "$SINGBOX_FOLDER_PATH/.sb.tmp.$$" --arg tag "$_tag" '
        . as $doc
        | ($doc.route.rules // []) as $R
        | ($R | map(select(.action == "sniff"))) as $sniff
        | ($R | map(select(.action == "resolve"))) as $resolve
        | ($R | map(select(.action != "sniff" and .action != "resolve"))) as $splits
        | $doc
        | (if ($doc.route.final // "") == $tag then .route.final = "direct" else . end)
        | .outbounds = [.outbounds[]? | select(.tag != $tag) | if .detour == $tag then del(.detour) else . end]
        | .route.rules = $sniff + ([$splits[] | select(.outbound != $tag)]
            | sort_by(if .rule_set != null then 0 elif .inbound != null then 1 else 2 end)) + $resolve
    ' "$SINGBOX_FOLDER_PATH/sb.json" \
        || ! sbj_save "$SINGBOX_FOLDER_PATH/.sb.tmp.$$"; then
        rm -f "$SINGBOX_FOLDER_PATH/.sb.tmp.$$" 2> /dev/null
        red "❌ 写入 sb.json 失败，代理出站未删除"
        menu_pause
        return
    fi
    rt_remove_unused_rule_sets
    if ! sbrestart; then
        red "❌ 配置已更新，但服务重启失败，请查看上方提示/日志"
        menu_pause
        return
    fi
    green "$_tag 代理出站已删除。"
    menu_pause
}

# 设置 socks/http 出站附着的协议（生成 inbound 路由规则，多选，0=清除全部关联，回车=取消）
# 编号与安装时一致且按字母升序：a=全选 b=VLESS c=Hysteria2 d=TUIC e=AnyTLS f=Vmess-WS g=Trojan-WS h=Vless-WS i=Vmess-CDN j=Vless-CDN k=Trojan-CDN
attach_socks5_proxy() {
     local sbj="$SINGBOX_FOLDER_PATH/sb.json"
     local _tag="$1" _parent="${2:-3}"
     local _letters=(b c d e f g h i j k) _ptags=(vless-reality-vision-sb hy2-sb tuic-sb anytls-sb vmess-sb trojan-ws-sb vless-ws-sb vmess-ws-cdn-sb vless-ws-cdn-sb trojan-ws-cdn-sb)
     local _protos=() _letters_all _attached _attach_input _selected=() _failed=() _n _p _conflict _inbs
     clear
     green "========= [5][${_parent}] 分流管理 → 附着协议到代理 ========="
     echo ""
     yellow "  提示: 网站分流 > 协议附着代理 > 原IP直连（分流优先，分流不中才走此处附着）"
     echo ""
     for _n in "${!_letters[@]}"; do
         if jq -e --arg t "${_ptags[$_n]}" '.inbounds[]? | select(.tag == $t)' "$sbj" >/dev/null 2>&1; then
             _protos+=("${_letters[$_n]}:${_ptags[$_n]}")
         fi
     done
     if [ ${#_protos[@]} -eq 0 ]; then
         yellow "未检测到已安装的协议入站（tuic/hy2/vmess/vless 等）。"; menu_pause; return
     fi

     echo ""
     _attached=$(jq -r --arg tag "$_tag" '.route.rules[]? | select(.inbound != null and .outbound == $tag) | .inbound[]?' "$sbj" 2>/dev/null)
     if [ -n "$_attached" ]; then
         green "$_tag 当前附着的协议:"
         echo "$_attached" | while read -r _p; do green "  - $_p"; done
     else
         yellow "$_tag 当前未附着任何协议"
     fi

     echo ""
     green "可附着的已安装协议:"
     for _n in "${!_protos[@]}"; do
         green "  ${_protos[$_n]%%:*}) ${_protos[$_n]#*:}"
     done
     echo ""
     yellow "输入要附着的协议编号（多选用空格分隔，a=全选，0=清除全部关联，直接回车=取消）:"
     reading "请输入: " _attach_input
     [ -z "$_attach_input" ] && { yellow "已取消，未做任何修改。"; menu_pause; return; }
     _attach_input=$(echo "$_attach_input" | tr ',' ' ' | tr '[:upper:]' '[:lower:]')
     if [ "$_attach_input" = "0" ]; then
         _inbs="[]"
     else
         _letters_all=""
         for _entry in "${_protos[@]}"; do _letters_all="$_letters_all ${_entry%%:*}"; done
         # 展开 a=全选：用「已安装协议字母」整体替换，丢掉 a 本身，避免把 a 当待附着项误报“跳过”
         for _n in $_attach_input; do
             [ "$_n" = "a" ] && { _attach_input="$_letters_all"; break; }
         done
         # 去重输入字母，防止同一协议被写两遍
         local _dedup="" _nn
         for _nn in $_attach_input; do
             case " $_dedup " in *" $_nn "*) : ;; *) _dedup="$_dedup $_nn" ;; esac
         done
         _attach_input="$_dedup"
         _failed=()
         for _n in $_attach_input; do
             _p=""
             for _entry in "${_protos[@]}"; do
                 [ "${_entry%%:*}" = "$_n" ] && { _p="${_entry#*:}"; break; }
             done
             if [ -z "$_p" ]; then
                 _failed+=("$_n")
                 continue
             fi
             _conflict=$(jq -r --arg p "$_p" --arg tag "$_tag" '
                 [.route.rules[]?
                  | select(((.inbound // []) | index($p)) != null)
                  | select(.outbound != $tag and .outbound != "direct")
                  | (.outbound // .action // "其他规则")]
                 | .[0] // empty' "$sbj" 2>/dev/null)
             if [ -n "$_conflict" ]; then
                 red "❌ ${_p} 附着失败：已被代理 '${_conflict}' 占用（一个协议只能附着到一个代理）"
                 _failed+=("$_p")
             else
                 _selected+=("$_p")
             fi
         done
         if [ ${#_selected[@]} -eq 0 ]; then
             red "❌ 附着失败，未做任何修改。"
             [ ${#_failed[@]} -gt 0 ] && yellow "  未附着: ${_failed[*]}"
             menu_pause; return
         fi
         _inbs=$(printf '%s\n' "${_selected[@]}" | jq -R . | jq -s .)
     fi

    # 移除该出站旧的 inbound 规则，并把本次附着的协议从其他 inbound 规则（含显式 direct）中摘除，再写入新规则
    if sbj_jq_write "$SINGBOX_FOLDER_PATH/.sb.tmp.$$" --arg tag "$_tag" --argjson inbs "$_inbs" '
        . as $doc
        | ($doc.route.rules // []) as $R
        | ($R | map(select(.action == "sniff"))) as $sniff
        | ($R | map(select(.action == "resolve"))) as $resolve
        | ($R | map(select(.action != "sniff" and .action != "resolve"
                           and ((.inbound // []) | length) > 0))) as $inb_rules
        | ($R | map(select(.action != "sniff" and .action != "resolve"
                           and ((.inbound // []) | length) == 0))) as $other
        | ($inb_rules
           | map(select(.outbound != $tag))
           | map(.inbound = [ .inbound[] | select(. as $x | ($inbs | index($x)) == null) ])
           | map(select((.inbound | length) > 0))) as $cleaned
        | $doc
        | if ($inbs | length) > 0 then
            .route.rules = $sniff + (($other + $cleaned + [{inbound: $inbs, outbound: $tag}])
                | sort_by(if .rule_set != null then 0 elif .inbound != null then 1 else 2 end)) + $resolve
          else
            .route.rules = $sniff + ($other + $cleaned) + $resolve
          end
    ' "$sbj" && sbj_save "$SINGBOX_FOLDER_PATH/.sb.tmp.$$"; then
        if ! sbrestart; then
            red "❌ 配置已更新，但服务重启失败，请查看上方提示/日志"
        else
            if [ "$_attach_input" = "0" ]; then
                green "✅ $_tag 关联已清除"
            else
                green "✅ $_tag 已附着到: ${_selected[*]}"
            fi
        fi
        if [ ${#_failed[@]} -gt 0 ]; then
            yellow "⚠️ 以下协议未附着（已跳过）: ${_failed[*]}"
        fi
    else
        rm -f "$SINGBOX_FOLDER_PATH/.sb.tmp.$$" 2> /dev/null
        red "❌ 写入 sb.json 失败，配置未更新，请检查磁盘空间或权限。"
    fi
}

# 选择一个 socks/http 出站，重新设置它附着的协议

# 设置全局代理出站（所有流量走指定 socks/http 代理）
set_global_outbound() {
    local sbj="$SINGBOX_FOLDER_PATH/sb.json"
    local -a proxy_tags=()
    local _pt
    while IFS= read -r _pt; do
        [ -n "$_pt" ] && proxy_tags+=("$_pt")
    done < <(jq -r '.outbounds[]? | select(.type == "socks" or .type == "http") | .tag' "$sbj" 2>/dev/null)
    local _out_choice _selected_out _strat

    if [ ${#proxy_tags[@]} -eq 0 ]; then
        yellow "当前没有可用的 socks5/http 代理出站。"
        yellow "请先返回 → 设置分流服务 → 添加 Socks5/HTTP 出站，再设置全局代理。"
        menu_pause; add_rule_menu; return
    fi

    echo ""
    green "请选择全局代理出站:"
    for i in "${!proxy_tags[@]}"; do
        green "  $((i+1)). ${proxy_tags[$i]}"
    done
    echo ""
    reading "请输入编号: " _out_choice
    if ! _is_choice_int_in_range "$_out_choice" 1 "${#proxy_tags[@]}"; then
        red "无效选择"; menu_pause; add_rule_menu; return
    fi
    _out_choice=$((10#$_out_choice))
    _selected_out="${proxy_tags[$((_out_choice-1))]}"

    # 清空分流规则并让 final 指向代理，实现"所有流量走代理"
    _strat="$(rt_get_strategy)"
    [ -z "$_strat" ] && _strat="prefer_ipv6"
    if ! sbj_jq_write "$SINGBOX_FOLDER_PATH/.sb.tmp.$$" --arg out "$_selected_out" --arg strat "$_strat" '
        .route.final = $out
        | .route.rules = [{action: "resolve", strategy: $strat}]
    ' "$sbj" || ! sbj_save "$SINGBOX_FOLDER_PATH/.sb.tmp.$$"; then
        rm -f "$SINGBOX_FOLDER_PATH/.sb.tmp.$$" 2> /dev/null
        red "❌ 写入 sb.json 失败，全局代理未设置"
        menu_pause; return
    fi
    # 分流规则已清空：顺带清掉不再被引用的远程 rule_set 定义（否则每次启动仍会下载/校验它们）
    rt_remove_unused_rule_sets || rm -f "$SINGBOX_FOLDER_PATH/.sb.tmp.$$" 2> /dev/null
    if ! sbrestart; then
        red "❌ 配置已更新，但服务重启失败，请查看上方提示/日志"
        menu_pause; return
    fi
    green "已设置全局代理出站：$_selected_out"
    yellow "所有流量将通过 $_selected_out 转发，如需恢复请选择「恢复服务器原IP出站」"
    menu_pause
}

# 恢复服务器原IP出站（final 回 direct，保留/复位默认 sniff+resolve 规则）
restore_direct_outbound() {
    local sbj="$SINGBOX_FOLDER_PATH/sb.json" _strat _sip
    yellow "正在恢复默认路由配置..."

    # 确保 direct 出站存在（不存在则插入到数组最前面）
    if ! jq -e '.outbounds[]? | select(.tag == "direct")' "$sbj" > /dev/null 2>&1; then
        if ! sbj_jq_write "$SINGBOX_FOLDER_PATH/.sb.tmp.$$" '.outbounds = [{"type": "direct", "tag": "direct"}] + .outbounds' \
            "$sbj" || ! sbj_save "$SINGBOX_FOLDER_PATH/.sb.tmp.$$"; then
            rm -f "$SINGBOX_FOLDER_PATH/.sb.tmp.$$" 2> /dev/null
            red "❌ 写入 sb.json 失败，未恢复默认路由"
            menu_pause; return
        fi
    fi

    _strat="$(rt_get_strategy)"
    [ -z "$_strat" ] && _strat="prefer_ipv6"
    if ! sbj_jq_write "$SINGBOX_FOLDER_PATH/.sb.tmp.$$" --arg strat "$_strat" '
        .route.final = "direct"
        | .route.rules = [{action: "resolve", strategy: $strat}]
    ' "$sbj" || ! sbj_save "$SINGBOX_FOLDER_PATH/.sb.tmp.$$"; then
        rm -f "$SINGBOX_FOLDER_PATH/.sb.tmp.$$" 2> /dev/null
        red "❌ 写入 sb.json 失败，未恢复默认路由"
        menu_pause; return
    fi
    # 分流规则已清空：清掉不再被引用的远程 rule_set 定义
    rt_remove_unused_rule_sets || rm -f "$SINGBOX_FOLDER_PATH/.sb.tmp.$$" 2> /dev/null
    if ! sbrestart; then
        red "❌ 配置已更新，但服务重启失败，请查看上方提示/日志"
        menu_pause; return
    fi
    _sip=$(cat "$SINGBOX_FOLDER_PATH/server_ip" 2> /dev/null)
    if [ -n "$_sip" ]; then
        green "已恢复服务器原IP出站（${_sip}），所有流量走 direct。"
    else
        green "已恢复服务器原IP出站，所有流量走 direct。"
    fi
    menu_pause
}

# ================== 上报到 sub-merge ==================
# 把本机 jh.txt（全部节点链接）整段 base64 后 POST 到 sub-merge，
# 服务端存成这台机器的「自动上报」层，立刻进合并订阅；本机手动层不受影响。
# 上报地址没有默认值：每个人的 sub-merge 域名不同，必须由使用方自己填
SUBMERGE_DEFAULT_BASE=""
SUBMERGE_CONF="$SINGBOX_FOLDER_PATH/submerge.conf"
SUBMERGE_STATE="$SINGBOX_FOLDER_PATH/submerge.state"

# 规范化上报地址（REPORT_BASE / SUBMERGE_BASE）
#   1) 去掉首尾空白与结尾所有斜杠
#   2) 没写协议 → 自动补 https://
#   3) 自己写了 http:// 就照原样用，不强行升级（自建反代 / 内网 http 环境要能跑）
# 原因：上报固定用 `curl -sS -m 20 -X POST`（不带 -L，因为 -L 会把 POST 降级成 GET）。
#      地址写成裸域名时 curl 按 http:// 发，服务端 301 跳 https 后脚本拿到 301 直接判失败，
#      所以「什么都没写」时必须补 https；但写全了协议的一律尊重用户选择。
submerge_norm_base() {
    local _b
    _b="$(printf '%s' "${1:-}" | tr -d '\r\n' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"
    [ -n "$_b" ] || return 0
    while [ "${_b%/}" != "$_b" ]; do _b="${_b%/}"; done
    case "$_b" in
        *://*) ;;
        *) _b="https://$_b" ;;
    esac
    printf '%s' "$_b"
}

# 解析配置文件里的值：去行尾注释（空白 + #）、去首尾空白、剥成对引号
# 兼容旧版 . source 时的写法（如 `SUBMERGE_BASE=https://x   # 必填`、`SUBMERGE_MACHINE="hk node"`）
_submerge_clean_val() {
    local _v="${1:-}"
    _v="${_v%%[[:space:]]#*}"
    _v="$(printf '%s' "$_v" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"
    case "$_v" in
        \'*\') _v="${_v#\'}"; _v="${_v%\'}" ;;
        \"*\") _v="${_v#\"}"; _v="${_v%\"}" ;;
    esac
    printf '%s' "$_v"
}

# 读取上报配置（地址 / 凭证 / 机器名 / 来源 / 自动开关），缺省给默认值
# 环境变量优先并自动落盘：REPORT_BASE / REPORT_TOKEN / REPORT_MACHINE / REPORT_SOURCE / REPORT_FLAG
submerge_load() {
    SUBMERGE_BASE=""
    SUBMERGE_TOKEN=""
    SUBMERGE_MACHINE=""
    SUBMERGE_SOURCE=""
    SUBMERGE_EXCLUDE=""
    SUBMERGE_AUTO=""
    # 逐行解析 key=value，绝不 source：机器名允许中文/空格，source 会把
    # `SUBMERGE_MACHINE=hk node` 当命令执行（丢值 + 以 root 跑任意 shell）
    if [ -s "$SUBMERGE_CONF" ]; then
        local _line _k _v
        while IFS= read -r _line || [ -n "$_line" ]; do
            _line="${_line%$'\r'}"
            case "$_line" in '' | '#'*) continue ;; esac
            case "$_line" in *=*) ;; *) continue ;; esac
            _k="${_line%%=*}"
            _v="$(_submerge_clean_val "${_line#*=}")"
            case "$_k" in
                SUBMERGE_BASE | SUBMERGE_TOKEN | SUBMERGE_MACHINE | SUBMERGE_SOURCE | SUBMERGE_EXCLUDE | SUBMERGE_AUTO)
                    printf -v "$_k" '%s' "$_v"
                    ;;
            esac
        done < "$SUBMERGE_CONF"
    fi
    # 老版本配置里可能存着裸域名，这里统一补协议（不立刻改写文件，等下次落盘覆盖）
    SUBMERGE_BASE="$(submerge_norm_base "${SUBMERGE_BASE:-}")"
    # 显式清除本机上报配置：REPORT_CLEAR=1
    #   与「传空字符串」区分开 —— REPORT_TOKEN="" 在 CI 里往往只是 secret 没配，
    #   语义不稳定，不能拿它表达「我要清掉」。清除后仍可带 REPORT_* 重新填。
    #   清完立刻把开关置 0：submerge_load 在一次安装里会被调很多次，
    #   如果开关一直亮着，刚写进去的新值下一轮就被自己清掉。
    if [ "${REPORT_CLEAR:-0}" = "1" ]; then
        SUBMERGE_BASE=""
        SUBMERGE_TOKEN=""
        SUBMERGE_MACHINE=""
        SUBMERGE_SOURCE=""
        # 排除项清空 = 不过滤（不填就是不拦截任何协议）
        SUBMERGE_EXCLUDE=""
        SUBMERGE_AUTO="0"
        : > "$SUBMERGE_CONF" 2> /dev/null || true
        submerge_conf_set SUBMERGE_EXCLUDE ""
        submerge_conf_set SUBMERGE_AUTO "0"
        yellow "  已清除本机上报配置（REPORT_CLEAR=1），回到未配置状态"
        REPORT_CLEAR=0
    fi
    # 环境变量给了值就覆盖并持久化（下次不带环境变量也还在）
    if [ -n "${REPORT_BASE:-}" ]; then
        _rb="$(submerge_norm_base "$REPORT_BASE")"
        SUBMERGE_BASE="$_rb"
        submerge_conf_set SUBMERGE_BASE "$_rb"
    fi
    if [ -n "${REPORT_TOKEN:-}" ]; then
        SUBMERGE_TOKEN="$REPORT_TOKEN"
        submerge_conf_set SUBMERGE_TOKEN "$REPORT_TOKEN"
    fi
    if [ -n "${REPORT_MACHINE:-}" ]; then
        # 只有非空白才落盘；空白视为「没传」，交给后面的 name 回落逻辑
        _rm="$(printf '%s' "$REPORT_MACHINE" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"
        if [ -n "$_rm" ]; then
            SUBMERGE_MACHINE="$_rm"
            submerge_conf_set SUBMERGE_MACHINE "$_rm"
        fi
    fi
    if [ -n "${REPORT_SOURCE:-}" ]; then
        SUBMERGE_SOURCE="$REPORT_SOURCE"
        submerge_conf_set SUBMERGE_SOURCE "$REPORT_SOURCE"
    fi
    if [ -n "${REPORT_EXCLUDE:-}" ]; then
        # 空格/换行也当分隔符（REPORT_EXCLUDE="vless vmess" 不能粘成 vlessvmess 后被当未知协议丢弃）
        _re="$(printf '%s' "$REPORT_EXCLUDE" | tr '[:space:]' ',' | sed 's/,,*/,/g; s/^,//; s/,$//')"
        if [ -n "$_re" ]; then
            SUBMERGE_EXCLUDE="$_re"
            submerge_conf_set SUBMERGE_EXCLUDE "$_re"
        fi
    fi
    if [ -n "${REPORT_FLAG:-}" ]; then
        SUBMERGE_AUTO="$REPORT_FLAG"
        submerge_conf_set SUBMERGE_AUTO "$REPORT_FLAG"
    fi
    [ -n "$SUBMERGE_AUTO" ] || SUBMERGE_AUTO="0"
    # 机器名取值优先级：REPORT_MACHINE（界面会下发的那个）> 配置文件里的 SUBMERGE_MACHINE
    #   > 全局配置里的 name（$SINGBOX_FOLDER_PATH/name，安装时填的节点名前缀，结尾带 -）
    #   > 主机名 > sb-node
    # 也就是说：只有 REPORT_MACHINE 没传或为空时，才回落到 name
    SUBMERGE_MACHINE="$(printf '%s' "$SUBMERGE_MACHINE" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"
    if [ -z "$SUBMERGE_MACHINE" ]; then
        SUBMERGE_MACHINE="$(cat "$SINGBOX_FOLDER_PATH/name" 2> /dev/null | tr -d '\r\n' | sed 's/-$//')"
        [ -n "$SUBMERGE_MACHINE" ] || SUBMERGE_MACHINE="$(hostname 2> /dev/null | tr -cd 'A-Za-z0-9._-' 2> /dev/null)"
        [ -n "$SUBMERGE_MACHINE" ] || SUBMERGE_MACHINE="sb-node"
    fi
    # 排除项「不填 = 不过滤」：没有任何配置时不注入任何默认协议，全部上报
    # 来源留空即只上 default 一个来源，URL 不带 ?source=（服务端本来就按 default 存）
    # 配过凭证就把「地址 + 自动开关」也固化下来，下次不用再带环境变量
    if [ -n "$SUBMERGE_TOKEN" ]; then
        grep -q '^SUBMERGE_BASE=' "$SUBMERGE_CONF" 2> /dev/null || submerge_conf_set SUBMERGE_BASE "$SUBMERGE_BASE"
        grep -q '^SUBMERGE_AUTO=' "$SUBMERGE_CONF" 2> /dev/null || submerge_conf_set SUBMERGE_AUTO "$SUBMERGE_AUTO"
    fi
}

# 自动上报开关：环境变量 REPORT_FLAG 优先，其次配置文件里的 SUBMERGE_AUTO
# 默认 0 = 不上报；只有 1/true/yes/on 才算开启
submerge_auto_flag() {
    local _f=""
    if [ -n "${REPORT_FLAG:-}" ]; then
        _f="$REPORT_FLAG"
    elif [ -n "${SUBMERGE_AUTO:-}" ]; then
        _f="$SUBMERGE_AUTO"
    elif [ -s "$SUBMERGE_CONF" ]; then
        _f="$(sed -n 's/^SUBMERGE_AUTO=//p' "$SUBMERGE_CONF" 2> /dev/null | tail -n1 | tr -d '\r')"
        _f="$(_submerge_clean_val "$_f")"
    else
        _f="0"
    fi
    # 兼容手写成对引号的配置值（与 submerge_load 同一口径）
    case "$_f" in
        \'*\') _f="${_f#\'}"; _f="${_f%\'}" ;;
        \"*\") _f="${_f#\"}"; _f="${_f%\"}" ;;
    esac
    printf '%s' "$_f"
}

submerge_auto_enabled() {
    local _f
    _f="$(submerge_auto_flag)"
    [ -n "$_f" ] || return 1
    is_true "$_f"
}

# 生成节点后自动上报（REPORT_FLAG=1 才动作；失败只提示，绝不影响节点生成）
submerge_auto_report() {
    # 已经在执行一次上报（例如 submerge_report 为补齐 jh.txt 触发了重新生成）时不再嵌套上报，
    # 避免同一次命令把同一份节点 POST 两遍
    [ "${SUBMERGE_IN_REPORT:-0}" = "1" ] && return 0
    submerge_auto_enabled || return 0
    submerge_load
    if [ -z "$SUBMERGE_BASE" ]; then
        yellow "⚠️ 已开启自动上报，但还没配置上报地址（每个人的 sub-merge 域名不同），本次跳过"
        yellow "   配置：sb report → 3) 修改上报配置，或 REPORT_BASE=<你的域名> 跑一次"
        return 0
    fi
    if [ -z "$SUBMERGE_TOKEN" ]; then
        yellow "⚠️ 已开启自动上报（REPORT_FLAG=1），但还没配置上报凭证，本次跳过"
        yellow "   配置：sb report → 3) 修改上报配置，或 REPORT_TOKEN=<凭证> 跑一次"
        return 0
    fi
    local _out _rc
    _out="$(submerge_report 2>&1)"
    _rc=$?
    if [ "$_rc" -eq 0 ]; then
        echo
        green "📤 已自动上报到 sub-merge（自动上报已开启）"
        printf '%s\n' "$_out" | grep -E '上报成功|内容与|上报时间' | sed 's/^[[:space:]]*/   /'
    else
        yellow "⚠️ 自动上报失败（REPORT_FLAG=1），节点已正常生成："
        printf '%s\n' "$_out" | tail -n 6 | sed 's/^/   /'
    fi
    return 0
}

# 写一条配置（不覆盖其它键）；失败返回 1 且不改动原文件
submerge_conf_set() {
    local _k="$1" _v="${2:-}" _tmp="$SUBMERGE_CONF.tmp.$$" _rc=0
    # 去掉 CR/LF，防止值里带换行时向配置文件注入额外行
    _v="$(printf '%s' "$_v" | tr -d '\r\n')"
    mkdir -p "$SINGBOX_FOLDER_PATH" 2> /dev/null || return 1
    if [ -f "$SUBMERGE_CONF" ]; then
        # umask 077 创建临时文件，避免在 chmod 之前泄露含 token 的内容
        ( umask 077; grep -v "^${_k}=" "$SUBMERGE_CONF" > "$_tmp" 2> /dev/null )
        _rc=$?
        # grep 退出码 2 = 读取失败，绝不能当成「无匹配」而覆盖掉其它配置
        if [ "$_rc" -gt 1 ]; then rm -f "$_tmp" 2> /dev/null; return 1; fi
    else
        ( umask 077; : > "$_tmp" ) || { rm -f "$_tmp" 2> /dev/null; return 1; }
    fi
    if ! printf '%s=%s\n' "$_k" "$_v" >> "$_tmp" 2> /dev/null; then
        rm -f "$_tmp" 2> /dev/null
        return 1
    fi
    chmod 600 "$_tmp" 2> /dev/null || true
    if ! mv -f "$_tmp" "$SUBMERGE_CONF" 2> /dev/null; then
        rm -f "$_tmp" 2> /dev/null
        return 1
    fi
    chmod 600 "$SUBMERGE_CONF" 2> /dev/null || true
    return 0
}

# 文件 → 单行 base64（openssl 优先，busybox/GNU base64 兜底）
# 可排除上报的协议：前 5 个是 scheme（粗粒度），后面是按脚本节点形态细分的类型
SUBMERGE_PROTOCOLS="vless vmess trojan hysteria2 tuic anytls socks5 vless-reality vless-argo vless-cdn vmess-argo vmess-cdn trojan-argo trojan-cdn"

# 规范化排除列表：小写、去空格、只留已知协议、去重，英文逗号拼接
submerge_exclude_list() {
    local _in _out _p
    _in="$(printf '%s' "${SUBMERGE_EXCLUDE:-}" | tr 'A-Z' 'a-z' | tr ',' ' ')"
    _out=""
    for _p in $_in; do
        case "$_p" in hy2 | hy | hysteria) _p="hysteria2" ;; esac
        case " $SUBMERGE_PROTOCOLS " in *" $_p "*) ;; *) continue ;; esac
        case ",$_out," in *",$_p,"*) continue ;; esac
        _out="${_out:+$_out,}$_p"
    done
    printf '%s' "$_out"
}

# 给人看的排除项文案
submerge_exclude_list_show() {
    local _ex
    _ex="$(submerge_exclude_list)"
    if [ -n "$_ex" ]; then
        printf '%s' "$_ex"
    else
        printf '%s' "（不过滤，全部上报）"
    fi
}

# 判断一条节点链接属于哪种形态（与 sb00.sh 生成时的命名/参数一致）
# 直连：vless-reality / hysteria2 / tuic / anytls / socks5
# Argo：vless-argo / vmess-argo / trojan-argo（path 里带 <uuid>-vl|-vm|-tr）
# CDN 回源：vless-cdn / vmess-cdn / trojan-cdn（path 里带 -vl-cdn|-vm-cdn|-tr-cdn）
submerge_kind_of() {
    local _l="$1" _scheme _json _path
    _scheme="$(printf '%s' "$_l" | sed -n 's#^\([A-Za-z0-9]*\)://.*#\1#p' | tr 'A-Z' 'a-z')"
    case "$_scheme" in
        hysteria2 | hy2) printf '%s' "hysteria2"; return 0 ;;
        tuic | anytls | socks5) printf '%s' "$_scheme"; return 0 ;;
        vless | vmess | trojan) ;;
        *) printf '%s' "$_scheme"; return 0 ;;
    esac
    if [ "$_scheme" = "vmess" ]; then
        # vmess 是 base64 JSON：只按解码 JSON 的 path 字段判断形态，避免 ps/host 里含 -vm 被误分类
        _json="$(printf '%s' "${_l%%#*}" | sed 's#^vmess://##' | tr -d ' \r\n' | base64 -d 2> /dev/null || true)"
        _path="$(printf '%s' "$_json" | jq -r '.path // empty' 2> /dev/null || true)"
        if [ -z "$_path" ]; then
            _path="$(printf '%s' "$_json" | sed -n 's/.*"path"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')"
        fi
        case "$_path" in
            *-vm-cdn*) printf '%s' "vmess-cdn"; return 0 ;;
            *-vm*) printf '%s' "vmess-argo"; return 0 ;;
        esac
        printf '%s' "vmess"; return 0
    fi
    case "$_l" in
        *security=reality*) printf '%s' "vless-reality"; return 0 ;;
    esac
    # 形态标记只认 path 参数：早先对整条 URL 做 *-tr* 匹配，
    # 用户把 SNI/host 填成 xxx-tr.example.com 时会被误判成 trojan-argo。
    _path="$(printf '%s' "${_l%%#*}" | sed -n 's/.*[?&]path=\([^&#]*\).*/\1/p')"
    if [ -z "$_path" ]; then
        printf '%s' "$_scheme"; return 0
    fi
    case "$_path" in
        *-vl-cdn* | *-tr-cdn*) printf '%s' "$_scheme-cdn"; return 0 ;;
        *-vl*) printf '%s' "vless-argo"; return 0 ;;
        *-tr*) printf '%s' "trojan-argo"; return 0 ;;
    esac
    printf '%s' "$_scheme"
}

# 命中排除列表？支持前缀：填 vless 等于 vless-reality / vless-argo / vless-cdn 全排除
submerge_kind_excluded() {
    local _k="$1" _t
    for _t in $(printf '%s' "$2" | tr ',' ' '); do
        [ -n "$_t" ] || continue
        [ "$_k" = "$_t" ] && return 0
        case "$_k" in "$_t"-*) return 0 ;; esac
    done
    return 1
}

# 当前会上报的协议形态（全集减去排除项，空格分隔）
submerge_kinds_to_report() {
    local _ex _k _out
    _ex="$(submerge_exclude_list)"
    _out=""
    for _k in $SUBMERGE_PROTOCOLS; do
        submerge_kind_excluded "$_k" "$_ex" && continue
        _out="${_out:+$_out }$_k"
    done
    printf '%s' "${_out:-（无，全被排除了）}"
}

# 统计节点文件里各形态的条数 → 「vless-argo×2 trojan-argo×1」，第 2 个参数是排除列表
submerge_kind_counts() {
    local _f="$1" _ex="$2" _line _k _all _kept _total
    [ -s "$_f" ] || return 1
    _all=""
    _kept=0
    _total=0
    while IFS= read -r _line || [ -n "$_line" ]; do
        [ -n "$_line" ] || continue
        _total=$((_total + 1))
        _k="$(submerge_kind_of "$_line")"
        _all="${_all}${_k}"$'
'
        submerge_kind_excluded "$_k" "$_ex" || _kept=$((_kept + 1))
    done < "$_f"
    [ -n "$_all" ] || return 1
    _all="$(printf '%s' "$_all" | sed '/^$/d' | sort | uniq -c | awk '{printf "%s%s×%s", (NR>1?" ":""), $2, $1}')"
    printf '%s（共 %s 条，排除后上报 %s 条）' "$_all" "$_total" "$_kept"
}

# 按排除列表过滤节点文件 → stdout（空行自动丢掉，方便客户端解析）
submerge_filter_nodes() {
    local _f="$1" _ex="$2" _line _kind
    [ -s "$_f" ] || return 1
    while IFS= read -r _line || [ -n "$_line" ]; do
        [ -n "$_line" ] || continue
        if [ -n "$_ex" ]; then
            _kind="$(submerge_kind_of "$_line")"
            submerge_kind_excluded "$_kind" "$_ex" && continue
        fi
        printf '%s\n' "$_line"
    done < "$_f"
}

submerge_b64_file() {
    local _f="$1" _out
    [ -s "$_f" ] || return 1
    if command -v openssl > /dev/null 2>&1; then
        _out="$(openssl base64 -A -in "$_f" 2> /dev/null)" && [ -n "$_out" ] && {
            printf '%s' "$_out"
            return 0
        }
    fi
    if command -v base64 > /dev/null 2>&1; then
        # 分别检查 base64 退出码：旧实现 base64 | tr 会把上游失败吞掉，可能上报残缺内容
        if _out="$(base64 -w 0 "$_f" 2> /dev/null)" && [ -n "$_out" ]; then
            printf '%s' "$_out"
            return 0
        fi
        if _out="$(base64 "$_f" 2> /dev/null)" && [ -n "$_out" ]; then
            _out="$(printf '%s' "$_out" | tr -d '\n')"
            [ -n "$_out" ] && {
                printf '%s' "$_out"
                return 0
            }
        fi
    fi
    return 1
}

# 机器名百分号编码（中文也能用）
submerge_urlencode() {
    printf '%s' "${1:-}" | od -An -tx1 -v 2> /dev/null | tr -d ' \n' | tr 'a-f' 'A-F' | sed 's/../%&/g'
}

# 完整上报地址（含 ?source=），状态页与提示共用
submerge_target_url() {
    local _u _b
    _b="${SUBMERGE_BASE:-$SUBMERGE_DEFAULT_BASE}"
    [ -n "$_b" ] || { printf '%s' "（未配置上报地址）"; return 0; }
    _b="${_b%/}"
    _u="${_b}/api/v1/report/$(submerge_urlencode "${SUBMERGE_MACHINE:-}")"
    if [ -n "${SUBMERGE_SOURCE:-}" ] && [ "$SUBMERGE_SOURCE" != "default" ]; then
        _u="${_u}?source=$(submerge_urlencode "$SUBMERGE_SOURCE")"
    fi
    printf '%s' "$_u"
}

# 上报状态落盘（/root/doraemon/submerge.state，600）；失败返回 1 且不改动原文件
submerge_state_set() {
    local _k="$1" _v="${2:-}" _tmp="$SUBMERGE_STATE.tmp.$$" _rc=0
    # 去掉 CR/LF，防止值里带换行时向状态文件注入额外行
    _v="$(printf '%s' "$_v" | tr -d '\r\n')"
    mkdir -p "$SINGBOX_FOLDER_PATH" 2> /dev/null || return 1
    if [ -f "$SUBMERGE_STATE" ]; then
        ( umask 077; grep -v "^${_k}=" "$SUBMERGE_STATE" > "$_tmp" 2> /dev/null )
        _rc=$?
        if [ "$_rc" -gt 1 ]; then rm -f "$_tmp" 2> /dev/null; return 1; fi
    else
        ( umask 077; : > "$_tmp" ) || { rm -f "$_tmp" 2> /dev/null; return 1; }
    fi
    if ! printf '%s=%s\n' "$_k" "$_v" >> "$_tmp" 2> /dev/null; then
        rm -f "$_tmp" 2> /dev/null
        return 1
    fi
    chmod 600 "$_tmp" 2> /dev/null || true
    if ! mv -f "$_tmp" "$SUBMERGE_STATE" 2> /dev/null; then
        rm -f "$_tmp" 2> /dev/null
        return 1
    fi
    chmod 600 "$SUBMERGE_STATE" 2> /dev/null || true
    return 0
}
submerge_state_get() {
    [ -s "$SUBMERGE_STATE" ] || return 0
    sed -n "s/^$1=//p" "$SUBMERGE_STATE" 2> /dev/null | tail -n1
}

# 统一取 UTC 时间戳：展示与落盘共用同一个值，保证「控制台时间」=「菜单里的最近上报」
submerge_now_utc() {
    date -u '+%Y-%m-%d %H:%M:%S' 2> /dev/null
}

# 记录一次上报结果：$1=ok|fail $2=HTTP码 $3=结果说明 $4=节点数 $5=时间(可省，默认取当前 UTC)
submerge_record() {
    local _now
    # 统一按 UTC 记录（服务器时区各不相同，展示时会标注 UTC）
    _now="${5:-$(submerge_now_utc)}"
    submerge_state_set LAST_TIME "$_now"
    submerge_state_set LAST_RESULT "${1:-fail}"
    submerge_state_set LAST_HTTP "${2:-}"
    submerge_state_set LAST_MSG "${3:-}"
    submerge_state_set LAST_NODES "${4:-}"
    submerge_state_set LAST_MACHINE "${SUBMERGE_MACHINE:-}"
    submerge_state_set LAST_SOURCE "${SUBMERGE_SOURCE:-}"
    submerge_state_set LAST_URL "$(submerge_target_url)"
    [ "${1:-}" = "ok" ] && submerge_state_set LAST_OK_TIME "$_now"
    return 0
}

# 从 JSON 里取字段：优先用 jq（正确处理空格与转义字符），无 jq 时退回 grep（兼容 BSD/GNU/busybox）
_submerge_jstr() {
    local _k="$1" _f="$2"
    if command -v jq > /dev/null 2>&1; then
        jq -r --arg k "$_k" 'if type == "object" then .[$k] else empty end | if type == "string" then . else empty end' "$_f" 2> /dev/null
        return 0
    fi
    grep -oE "\"$_k\":\"[^\"]*\"" "$_f" 2> /dev/null | head -n1 | sed 's/^[^:]*:"//; s/"$//'
}
_submerge_jnum() {
    local _k="$1" _f="$2"
    if command -v jq > /dev/null 2>&1; then
        jq -r --arg k "$_k" 'if type == "object" then .[$k] else empty end | select(type == "number") | tostring' "$_f" 2> /dev/null
        return 0
    fi
    grep -oE "\"$_k\":[0-9]+" "$_f" 2> /dev/null | head -n1 | sed 's/.*://'
}
_submerge_jbool() {
    local _k="$1" _f="$2"
    if command -v jq > /dev/null 2>&1; then
        jq -r --arg k "$_k" 'if type == "object" then .[$k] else empty end | select(type == "boolean") | tostring' "$_f" 2> /dev/null
        return 0
    fi
    grep -oE "\"$_k\":(true|false)" "$_f" 2> /dev/null | head -n1 | sed 's/.*://'
}

# 上报当前节点（jh.txt）
submerge_report() {
    submerge_load

    local _base _tok _mach _src _srcjf _b64 _body _payload _code _url _cnt _ex _srcfile _tmpf _now
    _base="${SUBMERGE_BASE%/}"
    _tok="$SUBMERGE_TOKEN"
    _mach="$SUBMERGE_MACHINE"
    _src="$SUBMERGE_SOURCE"
    # 本次上报的 UTC 时间戳：控制台输出与状态文件用同一个值
    _now="$(submerge_now_utc)"

    if [ -z "$_base" ]; then
        red "❌ 还没有配置上报地址（每个人的 sub-merge 域名不同，需要你填自己的）"
        yellow "   填法：sb report 菜单选 3 填写上报地址，或写进 $SUBMERGE_CONF"
        echo "   SUBMERGE_BASE=https://你的-sub-merge-域名"
        echo "   SUBMERGE_TOKEN=<上报凭证 REPORT_TOKEN>"
        submerge_record fail "" "未配置上报地址" "" "$_now"
        return 1
    fi

    if [ -z "$_tok" ]; then
        red "❌ 还没有配置上报凭证"
        submerge_record fail "" "未配置上报凭证" "" "$_now"
        yellow "   填法：sb report 菜单选 3 填写上报凭证，或写进 $SUBMERGE_CONF"
        echo "   SUBMERGE_BASE=${_base}"
        echo "   SUBMERGE_TOKEN=<上报凭证 REPORT_TOKEN>"
        echo "   SUBMERGE_MACHINE=<机器名，如 hk-1>"
        echo "   SUBMERGE_SOURCE=default"
        return 1
    fi

    # 节点文件不存在就先按当前配置重新生成一次
    if [ ! -s "$SINGBOX_FOLDER_PATH/jh.txt" ]; then
        yellow "未找到节点文件，正在按当前配置重新生成 jh.txt ..."
        local _in_report_prev="${SUBMERGE_IN_REPORT:-0}"
        SUBMERGE_IN_REPORT=1
        regenerate_links_and_sub > /dev/null 2>&1 || true
        SUBMERGE_IN_REPORT="$_in_report_prev"
    fi
    if [ ! -s "$SINGBOX_FOLDER_PATH/jh.txt" ]; then
        red "❌ 节点文件为空：$SINGBOX_FOLDER_PATH/jh.txt"
        submerge_record fail "" "节点文件为空" "" "$_now"
        yellow "   先装好节点（sb ins）或执行 sb sub 生成节点链接再上报"
        return 1
    fi

    # 按「不上报的协议」过滤后再编码
    _ex="$(submerge_exclude_list)"
    _srcfile="$SINGBOX_FOLDER_PATH/jh.txt"
    _tmpf=""
    if [ -n "$_ex" ]; then
        if ! _tmpf="$(_sb_mktemp_file submerge.nodes)"; then
            _tmpf=""
            red "❌ 无法创建安全的临时文件"
            submerge_record fail "" "无法创建临时文件" "" "$_now"
            return 1
        fi
        submerge_filter_nodes "$SINGBOX_FOLDER_PATH/jh.txt" "$_ex" > "$_tmpf" 2> /dev/null || true
        if [ ! -s "$_tmpf" ]; then
            rm -f "$_tmpf" 2> /dev/null
            red "❌ 排除协议（${_ex}）后没有可上报的节点"
            yellow "   要改排除项：sb report 菜单选 3，或改 $SUBMERGE_CONF 里的 SUBMERGE_EXCLUDE"
            submerge_record fail "" "排除协议后没有节点（${_ex}）" "" "$_now"
            return 1
        fi
        _srcfile="$_tmpf"
    fi

    _b64="$(submerge_b64_file "$_srcfile")"
    if [ -z "$_b64" ]; then
        [ -n "$_tmpf" ] && rm -f "$_tmpf" 2> /dev/null
        red "❌ base64 编码失败（缺 openssl / base64？）"
        submerge_record fail "" "base64 编码失败" "" "$_now"
        return 1
    fi

    _cnt="$(grep -c . "$_srcfile" 2> /dev/null)"
    [ -n "$_tmpf" ] && rm -f "$_tmpf" 2> /dev/null
    _url="${_base}/api/v1/report/$(submerge_urlencode "$_mach")"
    if [ -n "$_src" ] && [ "$_src" != "default" ]; then
        _url="${_url}?source=$(submerge_urlencode "$_src")"
    fi

    if ! _body="$(_sb_mktemp_file submerge.body)" || ! _payload="$(_sb_mktemp_file submerge.payload)"; then
        rm -f "$_body" "$_payload" 2> /dev/null
        red "❌ 无法创建上报临时文件"
        submerge_record fail "" "无法创建临时文件" "" "$_now"
        return 1
    fi
    if ! printf '%s' "$_b64" > "$_payload" 2> /dev/null; then
        rm -f "$_payload" "$_body" 2> /dev/null
        red "❌ 写入上报临时文件失败"
        submerge_record fail "" "写入上报临时文件失败" "" "$_now"
        return 1
    fi
    if [ -n "$_ex" ]; then
        green "📤 正在上报：机器=${_mach} 来源=${_src} 节点=${_cnt} 条（已排除 ${_ex}）"
    else
        green "📤 正在上报：机器=${_mach} 来源=${_src} 节点=${_cnt} 条"
    fi
    # 通过 @文件 传给 curl，避免大节点列表的 base64 超过 argv 长度上限（E2BIG）被误报为网络失败
    # Bearer token 走 curl 配置文件（stdin），不放进命令行参数，避免 ps / /proc/<pid>/cmdline 泄露
    local _tok_clean="" _auth_cfg=""
    _tok_clean="$(printf '%s' "$_tok" | tr -d '\r\n')"
    _auth_cfg="$(printf '%s' "$_tok_clean" | sed 's/\\/\\\\/g; s/"/\\"/g')"
    _code="$(printf 'header = "Authorization: Bearer %s"\n' "$_auth_cfg" \
        | curl -sS -m 20 -o "$_body" -w '%{http_code}' -K - -X POST "$_url" \
        -H "Content-Type: text/plain" \
        --data-binary "@${_payload}" 2> /dev/null)"
    rm -f "$_payload" 2> /dev/null || true

    if [ "$_code" = "200" ]; then
        local _changed _nodes _auto _manual _when
        _changed="$(_submerge_jbool changed "$_body")"
        _nodes="$(_submerge_jnum nodes "$_body")"
        _auto="$(_submerge_jnum auto_nodes "$_body")"
        _manual="$(_submerge_jnum manual_nodes "$_body")"
        _when="$(_submerge_jstr updated_at "$_body")"
        if [ "$_changed" = "true" ]; then
            green "✅ 上报成功：节点 ${_nodes} 条（自动 ${_auto} + 手动 ${_manual}）"
            purple "   上报时间：${_now}（UTC）"
            purple "   内容已更新，更新时间 ${_when}"
            submerge_record ok "$_code" "内容已更新，节点 ${_nodes} 条（自动 ${_auto} + 手动 ${_manual}）" "${_nodes:-$_cnt}" "$_now"
        elif [ "$_changed" = "false" ]; then
            green "✅ 上报成功，但内容与上次完全一致（服务端未重复写入）"
            purple "   上报时间：${_now}（UTC）"
            purple "   当前节点 ${_nodes} 条（自动 ${_auto} + 手动 ${_manual}），最近更新 ${_when}"
            submerge_record ok "$_code" "内容未变，节点 ${_nodes} 条（自动 ${_auto} + 手动 ${_manual}）" "${_nodes:-$_cnt}" "$_now"
        else
            green "✅ 上报成功"
            purple "   上报时间：${_now}（UTC）"
            sed -n '1,3p' "$_body" 2> /dev/null
            submerge_record ok "$_code" "上报成功" "${_cnt}" "$_now"
        fi
        rm -f "$_body" 2> /dev/null
        return 0
    fi

    local _err _msg _hint
    _err="$(_submerge_jstr error "$_body")"
    _msg="$(_submerge_jstr message "$_body")"
    _hint="$(_submerge_jstr hint "$_body")"
    if [ -z "$_err" ]; then _err="$(cat "$_body" 2> /dev/null | head -c 200)"; fi
    red "❌ 上报失败（HTTP ${_code}）：${_err}"
    purple "   上报时间：${_now}（UTC）"
    # 服务端的 message/hint 才是能动手的信息，只印 error 等于什么都没说
    if [ -n "$_msg" ] && [ "$_msg" != "$_err" ]; then red "   服务端说明：${_msg}"; fi
    if [ -n "$_hint" ]; then yellow "   处理建议：${_hint}"; fi
    submerge_record fail "$_code" "HTTP ${_code}：${_err}" "" "$_now"
    case "$_code" in
        401) yellow "   凭证不对：上报只认 REPORT_TOKEN，不能用主订阅 token" ;;
        400) yellow "   参数问题：检查机器名（首字符字母/数字，可含中文、空格、_ . -，≤64 字符）" ;;
        413) yellow "   内容太大：base64 后超过 512KB，先精简节点" ;;
        500) if [ -z "$_hint" ]; then yellow "   服务端内部错误：多半是 D1 还没建表，重跑一次上报即可（新版会自动补建），或登进 WebUI 的 /api/v1/admin/schema"; fi ;;
        000|"") yellow "   连不上服务端：检查网络/域名是否可解析" ;;
    esac
    rm -f "$_body" 2> /dev/null
    return 1
}

# 上传前预览：节点条数 + base64 长度 + 目标地址
submerge_preview() {
    submerge_load
    local _b64 _purl _ex _total _view _tmpf _n _l
    if [ ! -s "$SINGBOX_FOLDER_PATH/jh.txt" ]; then
        red "❌ 节点文件不存在：$SINGBOX_FOLDER_PATH/jh.txt（先 sb sub 生成）"
        return 1
    fi
    _ex="$(submerge_exclude_list)"
    _total="$(grep -c . "$SINGBOX_FOLDER_PATH/jh.txt" 2> /dev/null)"
    _view="$SINGBOX_FOLDER_PATH/jh.txt"
    _tmpf=""
    if [ -n "$_ex" ]; then
        if ! _tmpf="$(_sb_mktemp_file submerge.preview)"; then
            _tmpf=""
            red "❌ 无法创建安全的临时文件"
            return 1
        fi
        submerge_filter_nodes "$SINGBOX_FOLDER_PATH/jh.txt" "$_ex" > "$_tmpf" 2> /dev/null || true
        _view="$_tmpf"
    fi
    _b64="$(submerge_b64_file "$_view")"
    if [ -z "$_b64" ]; then
        [ -n "$_tmpf" ] && rm -f "$_tmpf" 2> /dev/null
        red "❌ base64 编码失败（缺 openssl / base64？或排除后没有可上报节点）"
        return 1
    fi
    echo "--------- 上报预览 ---------"
    green "  节点文件：$SINGBOX_FOLDER_PATH/jh.txt"
    purple "  节点条数：$(grep -c . "$_view" 2> /dev/null) 条$([ -n "$_ex" ] && printf '（原始 %s 条，已排除 %s）' "$_total" "$_ex")"
    purple "  base64 长度：${#_b64} 字节（上限 524288）"
    _purl="$(submerge_target_url)"
    purple "  上报 URL：${_purl}"
    purple "  不上报　：${_ex:-（不过滤，全部上报）}"
    echo ""
    # 原串完整打印：预览就是要核对真正要上报的内容，不截断、不限条数
    # 每条前面加序号、后面空一行，长链接之间不至于糊成一片
    _n=0
    while IFS= read -r _l || [ -n "$_l" ]; do
        [ -n "$_l" ] || continue
        _n=$((_n + 1))
        printf '  %d) %s\n\n' "$_n" "$_l"
    done < "$_view"
    [ -n "$_tmpf" ] && rm -f "$_tmpf" 2> /dev/null
    return 0
}

# 查看当前上报配置（凭证打码）
submerge_conf_show() {
    submerge_load
    local _mask _src_disp
    if [ -n "$SUBMERGE_TOKEN" ]; then
        if [ ${#SUBMERGE_TOKEN} -gt 12 ]; then
            _mask="$(printf '%s' "$SUBMERGE_TOKEN" | cut -c1-6)****$(printf '%s' "$SUBMERGE_TOKEN" | rev | cut -c1-4 | rev)"
        else
            _mask="****"
        fi
    else
        _mask="（未配置）"
    fi
    if [ -n "$SUBMERGE_BASE" ]; then
        green "  上报地址：${SUBMERGE_BASE%/}"
        purple "  上报 URL：$(submerge_target_url)"
    else
        yellow "  上报地址：（未配置——每个人的 sub-merge 域名不同，需要你填自己的）"
    fi
    green "  上报凭证：${_mask}"
    green "  机器名　：${SUBMERGE_MACHINE}"
    case "${SUBMERGE_SOURCE:-}" in
        "" | default) _src_disp="（默认）" ;;
        *) _src_disp="$SUBMERGE_SOURCE" ;;
    esac
    green "  来源　　：${_src_disp}"
    green "  不上报　：$(submerge_exclude_list_show)"
    green "  会上报　：$(submerge_kinds_to_report)"
    purple "  取值顺序：环境变量 REPORT_* > 配置文件 > 默认值（传参会写回配置文件）"
    purple "  清除配置：REPORT_CLEAR=1 重装一次，或 sb report → 3) 地址处填 - "
}

# 交互输入是否表示「取消返回」：q / quit / exit / b / back / 0
submerge_cancel_word() {
    case "${1:-}" in
        q | Q | quit | QUIT | exit | EXIT | b | B | back | BACK | 0) return 0 ;;
    esac
    return 1
}

# 清空上报配置/状态，并移除当前进程里的 REPORT_* 环境变量覆盖
# （否则下一次 submerge_load 会把环境变量重新写回配置文件，导致“清空”无效）
_submerge_clear_all() {
    if ! rm -f "$SUBMERGE_CONF" "$SUBMERGE_STATE" 2> /dev/null; then
        red "❌ 清除上报配置文件失败：$SUBMERGE_CONF / $SUBMERGE_STATE"
        return 1
    fi
    unset REPORT_BASE REPORT_TOKEN REPORT_MACHINE REPORT_SOURCE REPORT_FLAG REPORT_EXCLUDE REPORT_CLEAR 2> /dev/null || true
    SUBMERGE_BASE=""
    SUBMERGE_TOKEN=""
    SUBMERGE_MACHINE=""
    SUBMERGE_SOURCE=""
    SUBMERGE_EXCLUDE=""
    SUBMERGE_AUTO="0"
    return 0
}

# 交互式修改配置：二级菜单，逐项修改，改完回本级，0 返回上级菜单
submerge_configure() {
    local _ch _in _mask _src_disp _norm
    while true; do
        submerge_load
        if [ -n "$SUBMERGE_TOKEN" ]; then
            if [ ${#SUBMERGE_TOKEN} -gt 12 ]; then
                _mask="$(printf '%s' "$SUBMERGE_TOKEN" | cut -c1-6)****$(printf '%s' "$SUBMERGE_TOKEN" | rev | cut -c1-4 | rev)"
            else
                _mask="****"
            fi
        else
            _mask="（未配置）"
        fi
        case "${SUBMERGE_SOURCE:-}" in
            "" | default) _src_disp="（默认）" ;;
            *) _src_disp="$SUBMERGE_SOURCE" ;;
        esac
        clear
        green "========= 修改上报配置 ========="
        echo ""
        if [ -n "$SUBMERGE_BASE" ]; then
            green "  1) 上报地址　　：${SUBMERGE_BASE%/}"
        else
            yellow "  1) 上报地址　　：（未配置）"
        fi
        green "  2) 上报凭证　　：${_mask}"
        green "  3) 机器名　　　：${SUBMERGE_MACHINE}"
        green "  4) 来源　　　　：${_src_disp}"
        green "  5) 不上报的协议：$(submerge_exclude_list_show)"
        yellow "  6) 清空全部配置（含上报状态）"
        purple "  0) 返回上级菜单"
        echo ""
        reading "请输入选项: " _ch
        case "$_ch" in
            1)
                reading "  新的上报地址（回车保持；输入 - 清空全部配置）[${SUBMERGE_BASE:-未配置}]: " _in
                _in="$(printf '%s' "$_in" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"
                if [ "$_in" = "-" ]; then
                    if _submerge_clear_all; then
                        green "✅ 已清除上报配置与上报状态"
                    else
                        red "❌ 清除上报配置失败"
                    fi
                    menu_pause
                    continue
                fi
                if submerge_cancel_word "$_in"; then
                    purple "  已取消，未修改"
                    menu_pause
                    continue
                fi
                if [ -n "$_in" ]; then
                    _norm="$(submerge_norm_base "$_in")"
                    if [ -z "$_norm" ]; then
                        purple "  未修改"
                        menu_pause
                        continue
                    fi
                    SUBMERGE_BASE="$_norm"
                    if ! submerge_conf_set SUBMERGE_BASE "$SUBMERGE_BASE"; then
                        red "❌ 写入上报地址失败：$SUBMERGE_CONF"
                        menu_pause; continue
                    fi
                    unset REPORT_BASE 2> /dev/null || true
                    green "✅ 上报地址已更新：${SUBMERGE_BASE}"
                else
                    purple "  未修改"
                fi
                menu_pause
                ;;
            2)
                reading_secret "  新的上报凭证（回车保持；只认 sub-merge 的 REPORT_TOKEN，不是主订阅 token）: " _in
                _in="$(printf '%s' "$_in" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"
                if submerge_cancel_word "$_in"; then
                    purple "  已取消，未修改"
                    menu_pause
                    continue
                fi
                if [ -n "$_in" ]; then
                    if ! submerge_conf_set SUBMERGE_TOKEN "$_in"; then
                        red "❌ 写入上报凭证失败：$SUBMERGE_CONF"
                        menu_pause; continue
                    fi
                    SUBMERGE_TOKEN="$_in"
                    unset REPORT_TOKEN 2> /dev/null || true
                    green "✅ 上报凭证已更新"
                else
                    purple "  未修改"
                fi
                menu_pause
                ;;
            3)
                reading "  新的机器名（回车保持；首字符字母/数字，可含中文、空格、_ . -，≤64 字符）[${SUBMERGE_MACHINE}]: " _in
                if submerge_cancel_word "$_in"; then
                    purple "  已取消，未修改"
                    menu_pause
                    continue
                fi
                if [ -n "$_in" ]; then
                    if ! submerge_conf_set SUBMERGE_MACHINE "$_in"; then
                        red "❌ 写入机器名失败：$SUBMERGE_CONF"
                        menu_pause; continue
                    fi
                    SUBMERGE_MACHINE="$_in"
                    unset REPORT_MACHINE 2> /dev/null || true
                    green "✅ 机器名已更新：${_in}"
                else
                    purple "  未修改"
                fi
                menu_pause
                ;;
            4)
                reading "  新的来源（回车保持；输入 - 清空为默认，同一台机器分多份数据时才填，如 hk2）[${_src_disp}]: " _in
                _in="$(printf '%s' "$_in" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"
                if submerge_cancel_word "$_in"; then
                    purple "  已取消，未修改"
                    menu_pause
                    continue
                fi
                if [ "$_in" = "-" ]; then
                    if ! submerge_conf_set SUBMERGE_SOURCE ""; then
                        red "❌ 清除上报来源失败：$SUBMERGE_CONF"
                        menu_pause; continue
                    fi
                    SUBMERGE_SOURCE=""
                    unset REPORT_SOURCE 2> /dev/null || true
                    green "✅ 来源已恢复为默认"
                elif [ -n "$_in" ]; then
                    if ! submerge_conf_set SUBMERGE_SOURCE "$_in"; then
                        red "❌ 写入上报来源失败：$SUBMERGE_CONF"
                        menu_pause; continue
                    fi
                    SUBMERGE_SOURCE="$_in"
                    unset REPORT_SOURCE 2> /dev/null || true
                    green "✅ 来源已更新：${_in}"
                else
                    purple "  未修改"
                fi
                menu_pause
                ;;
            5)
                yellow "  不上报的协议：英文逗号分隔；输入 - 清空，回车保持"
                purple "    协议　：vless vmess trojan hysteria2 tuic anytls socks5（填协议名自动含它的细分形态）"
                purple "    细分　：vless-reality vless-argo vless-cdn vmess-argo vmess-cdn trojan-argo trojan-cdn"
                purple "    当前会上报：$(submerge_kinds_to_report)"
                reading "  不上报的协议 [$(submerge_exclude_list_show)]: " _in
                if submerge_cancel_word "$_in"; then
                    purple "  已取消，未修改"
                    menu_pause
                    continue
                fi
                if [ "$_in" = "-" ]; then
                    if ! submerge_conf_set SUBMERGE_EXCLUDE ""; then
                        red "❌ 清空排除协议失败：$SUBMERGE_CONF"
                        menu_pause; continue
                    fi
                    SUBMERGE_EXCLUDE=""
                    unset REPORT_EXCLUDE 2> /dev/null || true
                    green "✅ 已清空排除协议（改为全部上报）"
                elif [ -n "$_in" ]; then
                    local _old_ex="${SUBMERGE_EXCLUDE:-}" _raw_ex="" _new_ex=""
                    # 与 submerge_load 保持同一口径：空格/换行/逗号都可作为分隔符
                    _raw_ex="$(printf '%s' "$_in" | tr '[:space:]' ',' | sed 's/,,*/,/g; s/^,//; s/,$//')"
                    SUBMERGE_EXCLUDE="$_raw_ex"
                    _new_ex="$(submerge_exclude_list)"
                    if [ -z "$_new_ex" ]; then
                        SUBMERGE_EXCLUDE="$_old_ex"
                        red "❌ 未识别到任何支持的协议：${_in}"
                        yellow "   可用协议：${SUBMERGE_PROTOCOLS}"
                        menu_pause; continue
                    fi
                    if ! submerge_conf_set SUBMERGE_EXCLUDE "$_new_ex"; then
                        SUBMERGE_EXCLUDE="$_old_ex"
                        red "❌ 写入排除协议失败：$SUBMERGE_CONF"
                        menu_pause; continue
                    fi
                    SUBMERGE_EXCLUDE="$_new_ex"
                    unset REPORT_EXCLUDE 2> /dev/null || true
                    if [ "$_new_ex" != "$_raw_ex" ]; then
                        yellow "  ⚠️ 已忽略未识别项并规范大小写/别名，生效值：${_new_ex}"
                    fi
                    green "✅ 不上报的协议已更新：${SUBMERGE_EXCLUDE}"
                else
                    purple "  未修改"
                fi
                menu_pause
                ;;
            6)
                reading "  确认清空全部上报配置与上报状态？(y/N): " _in
                case "$_in" in
                    y | Y | yes | YES)
                        if _submerge_clear_all; then
                            green "✅ 已清除上报配置与上报状态"
                        else
                            red "❌ 清除上报配置失败"
                        fi
                        ;;
                    *) purple "  已取消" ;;
                esac
                menu_pause
                ;;
            0 | q | Q | b | B | back | BACK | exit | EXIT) return 0 ;;
            "") : ;;
            *)
                yellow "  无效选项：${_ch}"
                menu_pause
                ;;
        esac
    done
}

# 配置文件实际权限（3600 = rw-------），拿不到就报「未知」
submerge_conf_perm() {
    local _p
    _p="$(ls -l "$SUBMERGE_CONF" 2> /dev/null | awk '{print $1}')"
    [ -n "$_p" ] || { printf '%s' "未创建"; return 0; }
    case "$_p" in
        -rw-------) printf '%s' "600，仅 root 可读写" ;;
        *) printf '%s' "$_p" ;;
    esac
}

# 上报状态查询：开关 / 最近一次时间与结果 / 地址与凭证
submerge_status_show() {
    submerge_load
    local _flag _lt _lr _lmsg _lhttp _lnodes _lasturl _lok
    green "========= 上报状态 ========="
    _flag="$(submerge_auto_flag)"
    if submerge_auto_enabled; then
        green "  自动上报：已开启（${_flag}）"
    else
        yellow "  自动上报：已关闭（${_flag:-0}）—— 装完不会推送，手动上报不受影响"
    fi
    if [ -n "${REPORT_FLAG:-}" ]; then
        purple "    开关来源：环境变量 REPORT_FLAG=${REPORT_FLAG}（覆盖配置文件）"
    else
        purple "    开关来源：$SUBMERGE_CONF 里的 SUBMERGE_AUTO"
    fi

    _lt="$(submerge_state_get LAST_TIME)"
    _lr="$(submerge_state_get LAST_RESULT)"
    _lmsg="$(submerge_state_get LAST_MSG)"
    _lhttp="$(submerge_state_get LAST_HTTP)"
    _lnodes="$(submerge_state_get LAST_NODES)"
    _lasturl="$(submerge_state_get LAST_URL)"
    _lok="$(submerge_state_get LAST_OK_TIME)"

    echo ""
    if [ -n "$_lt" ]; then
        if [ "$_lr" = "ok" ]; then
            green "  最近一次：${_lt}（UTC）  成功${_lhttp:+ (HTTP $_lhttp)}"
        else
            red "  最近一次：${_lt}（UTC）  失败${_lhttp:+ (HTTP $_lhttp)}"
        fi
        purple "    结果：${_lmsg:-（无详细说明）}"
        [ -n "$_lnodes" ] && purple "    节点：${_lnodes} 条"
        [ -n "$_lasturl" ] && purple "    目标：${_lasturl}"
        [ -n "$_lok" ] && green "  最近成功：${_lok}（UTC）"
    else
        yellow "  还没有上报记录（手动 sb report 或开启自动上报后生成节点会记录下来）"
    fi
    purple "  状态文件：${SUBMERGE_STATE}（600）"
    purple "  配置文件：${SUBMERGE_CONF}（$(submerge_conf_perm)）"
}

interactive_submerge_menu() {
    local _ch _cred
    while true; do
        clear
        submerge_load
        [ -n "$SUBMERGE_TOKEN" ] && _cred="已配置" || _cred="未配置"
        green "========= 上报到 sub-merge ========="
        echo ""
        if submerge_auto_enabled; then
            green "  自动上报：已开启（生成节点后自动推送）"
        else
            purple "  自动上报：已关闭（默认，不推送）"
        fi
        if [ -n "$SUBMERGE_BASE" ]; then
            green "  服务端：${SUBMERGE_BASE%/}    凭证：${_cred}"
        else
            yellow "  服务端：未配置（选 3 填你自己的 sub-merge 域名）    凭证：${_cred}"
        fi
        green "  不上报：$(submerge_exclude_list_show)"
        purple "  会上报：$(submerge_kinds_to_report)"
        if [ -s "$SINGBOX_FOLDER_PATH/jh.txt" ]; then
            purple "  当前节点：$(submerge_kind_counts "$SINGBOX_FOLDER_PATH/jh.txt" "$(submerge_exclude_list)")"
        fi
        if [ -n "$(submerge_state_get LAST_TIME)" ]; then
            if [ "$(submerge_state_get LAST_RESULT)" = "ok" ]; then
                green "  最近上报：$(submerge_state_get LAST_TIME)（UTC） 成功"
            else
                red "  最近上报：$(submerge_state_get LAST_TIME)（UTC） 失败"
            fi
        else
            purple "  最近上报：暂无记录"
        fi
        echo ""
        purple "  1) 立即上报一次"
        if submerge_auto_enabled; then
            purple "  2) 关掉自动上报"
        else
            purple "  2) 打开自动上报"
        fi
        purple "  3) 修改配置（地址 / 凭证 / 机器名 / 来源 / 清除）"
        purple "  4) 查看详情（状态 / 配置 / 预览）"
        purple "  0) 返回"
        echo ""
        reading "  请输入选项: " _ch
        case "$_ch" in
            0|q|Q) return 0 ;;
            1) submerge_report; menu_pause ;;
            2)
                if submerge_auto_enabled; then
                    if ! submerge_conf_set SUBMERGE_AUTO 0; then
                        red "❌ 写入上报配置失败（$SUBMERGE_CONF），自动上报开关未修改"
                        menu_pause; continue
                    fi
                    SUBMERGE_AUTO="0"
                    if [ -n "${REPORT_FLAG:-}" ]; then
                        local _rf_old="$REPORT_FLAG"
                        unset REPORT_FLAG
                        yellow "  ⚠️ 当前 shell 仍导出 REPORT_FLAG=${_rf_old}，下次运行会覆盖配置；要永久关闭请在 shell 执行 unset REPORT_FLAG"
                    fi
                    green "✅ 已关掉自动上报（配置文件已改为关闭）"
                else
                    if ! submerge_conf_set SUBMERGE_AUTO 1; then
                        red "❌ 写入上报配置失败（$SUBMERGE_CONF），自动上报开关未修改"
                        menu_pause; continue
                    fi
                    SUBMERGE_AUTO="1"
                    if [ -n "${REPORT_FLAG:-}" ]; then
                        local _rf_old="$REPORT_FLAG"
                        unset REPORT_FLAG
                        yellow "  ⚠️ 当前 shell 仍导出 REPORT_FLAG=${_rf_old}，下次运行会覆盖配置；要永久生效请在 shell 执行 unset REPORT_FLAG"
                    fi
                    if [ -n "$SUBMERGE_BASE" ]; then
                        green "✅ 已打开自动上报（生成节点后推到 ${SUBMERGE_BASE%/}）"
                    else
                        green "✅ 已打开自动上报（还没填上报地址，选 3 补上之后才会真正推送）"
                    fi
                fi
                menu_pause ;;
            3) submerge_configure; menu_pause ;;
            4)
                submerge_status_show
                echo ""
                submerge_conf_show
                echo ""
                submerge_preview
                menu_pause ;;
            *) yellow "无效选项"; sleep 1 ;;
        esac
    done
}
# ================== 上报到 sub-merge END ==================

interactive_main() {
    local _ch
    geo_prefetch
    while true; do
        clear
        showmode
        menu_status_block
        echo ""
        yellow "  【安 装】"
        green "    [1] 安装节点"
        green "    [2] 覆盖式安装/重置 (rep)"
        echo ""
        yellow "  【管 理】"
        green "    [3] 服务管理"
        green "    [4] 节点配置修改 (node)"
        green "    [5] 分流管理 (rt)"
        green "    [6] sb 快捷命令 (sc)"
        echo ""
        yellow "  【查 看】"
        green "    [7] 查看节点信息 (list)"
        green "    [8] 查看运行状态"
        green "    [9] 订阅管理 (sub)"
        green "    [15] 安装命令 (install-cmd)"
        echo ""
        yellow "  【日 志】"
        green "    [10] 查看日志 (logs)"
        echo ""
        yellow "  【上 报】"
        green "    [13] 上报到 sub-merge (report)"
        if is_tunable_os; then
            echo ""
            yellow "  【系 统】"
            green "    [14] 系统优化 (opt)"
        fi
        echo ""
        red   "  【危险操作】"
        red   "    [11] 卸载 (del, 保留二进制)"
        red   "    [12] 卸载全部并清理 (delall)"
        echo ""
        purple "    [0] 退出"
        echo ""
        reading "  请输入选项: " _ch
        case "$_ch" in
            0|q|Q) echo "再见 👋"; exit 0 ;;
            1) interactive_install; menu_pause ;;
            2) interactive_reinstall; menu_pause ;;
            3) interactive_service_menu ;;
            4) node_config_menu ;;
            5) rt_manage ;;
            6) interactive_sb_shortcut_menu ;;
            7) cip; menu_pause ;;
            8) menu_status_block; show_local_ip_info_with_out_ip_hint; menu_pause ;;
            9) interactive_sub_menu ;;
            15) menu_install_cmd ;;
            13) interactive_submerge_menu ;;
            14) os_tune_menu ;;
            10) interactive_log_menu ;;
            11)
                yellow "  将删除：节点配置、uuid、reality 密钥、argo 凭证、上报状态记录"
                yellow "  将保留：sing-box / cloudflared / 沙箱 nginx 二进制、logs、上报配置（submerge.conf）"
                reading "确认卸载? (y/N): " _ch
                if [ "$_ch" = "y" ] || [ "$_ch" = "Y" ]; then
                    if cleandel; then
                        green "✅ 已卸载 (保留二进制)"
                    else
                        red "❌ 卸载未完全成功，请检查上方提示"
                    fi
                fi
                menu_pause ;;
            12)
                red "  将删除：整个 ${SINGBOX_FOLDER_PATH}（二进制、配置、日志、上报配置全部）"
                reading "确认卸载全部并清理? (y/N): " _ch
                if [ "$_ch" = "y" ] || [ "$_ch" = "Y" ]; then
                    if cleandel delall; then
                        green "✅ 已卸载全部并清理"
                        echo "再见 👋"
                        exit 0
                    else
                        red "❌ 卸载未完全成功，请检查上方提示"
                    fi
                fi
                menu_pause ;;
            *) yellow "无效选项"; sleep 1 ;;
        esac
    done
}
# ================== 交互式菜单模式 END ==================

main() {

    # 日志目录迁移（老版本散落在 doraemon 根目录的日志归拢到 logs/）
    migrate_logs_dir

    # 看门狗自愈：老装机升级脚本后 watchdog 仍是旧版（无 argo 跟随），比对版本标记后重生成
    maybe_refresh_watchdog
    # 轮转脚本同理：老装机的阈值是安装时硬编码的，比对 rotate-ver 后按当前默认值重生成
    maybe_refresh_log_rotate

    # 命令转小写，支持大小写不敏感
    local _cmd
    _cmd="$(printf '%s' "${1:-}" | tr '[:upper:]' '[:lower:]')"

    # 端口冲突检查仅在安装/覆盖安装时进行（维护命令如 del/list/sub 不受端口参数影响）
    if [ "$_cmd" = "rep" ]; then
        # 覆盖安装会先清掉旧配置，按本次传入的参数检查
        check_port_conflicts_or_exit authoritative
    elif [ "$_cmd" = "ins" ]; then
        check_port_conflicts_or_exit
    fi

    # 启动自定义端口
    if [ "$_cmd" = "autostart" ]; then
        enable_autostart
        exit
    fi

    # 启动自定义端口
    if [ "$_cmd" = "autostart_off" ]; then
        disable_autostart
        exit
    fi

    # 启动 nginx
    if [ "$_cmd" = "nginx_start" ]; then
        if nginx_start; then
            green "Nginx 已完成启动操作！"
            nginx_status
            exit 0
        else
            red "❌ Nginx 启动失败（详见上方提示/日志）"
            nginx_status
            exit 1
        fi
    fi

    # 停止 nginx
    if [ "$_cmd" = "nginx_stop" ]; then
        if nginx_stop; then
            green "Nginx 已完成停止操作！"
            nginx_status
            exit 0
        else
            red "❌ Nginx 停止失败（详见上方提示/日志）"
            nginx_status
            exit 1
        fi
    fi

    # 重启 nginx
    if [ "$_cmd" = "nginx_restart" ]; then
        if nginx_restart; then
            green "Nginx 已完成重启操作！"
            nginx_status
            exit 0
        else
            red "❌ Nginx 重启失败（详见上方提示/日志）"
            nginx_status
            exit 1
        fi
    fi

    # 查看 nginx 状态
    if [ "$_cmd" = "nginx_status" ]; then
        nginx_status
        exit
    fi

    # 查看日志菜单
    if [ "$_cmd" = "logs" ]; then
        interactive_log_menu
        exit
    fi

    # 查看 Sing-box 运行日志（可带行数：sb log_sb 50）
    if [ "$_cmd" = "log_sb" ]; then
        show_log_file "$LOGS_DIR/singbox.log" "Sing-box 日志" "暂无日志：$LOGS_DIR/singbox.log" "${2:-100}"
        exit
    fi

    # 查看 Argo 隧道日志（可带行数）
    if [ "$_cmd" = "log_argo" ]; then
        show_log_file "$LOGS_DIR/argo.log" "Argo (cloudflared) 日志" "暂无日志：$LOGS_DIR/argo.log" "${2:-100}"
        exit
    fi

    # 查看脚本安装日志（直接显示全文）
    if [ "$_cmd" = "log_ins" ]; then
        local _log="$LOGS_DIR/install.log"
        if [ -s "$_log" ]; then
            green "=== 脚本安装日志（仅保留最近一次安装） ==="
            cat "$_log"
        else
            yellow "暂无安装日志：执行 ins/rep 或菜单安装后自动生成"
        fi
        exit
    fi

    # 查看服务停止原因日志
    if [ "$_cmd" = "log_stop" ]; then
        show_log_file "$LOGS_DIR/stop_reason.log" "服务停止原因日志" "暂无停止记录：服务运行正常时不会产生记录" "${2:-100}"
        exit
    fi

    # 查看 Nginx 错误日志（sb log_nginx 200）
    if [ "$_cmd" = "log_nginx" ]; then
        show_log_file "$SB_NGINX_LOGS_DIR/error.log" "Nginx 错误日志（沙箱）" "暂无日志：$SB_NGINX_LOGS_DIR/error.log" "${2:-100}"
        exit
    fi

    # 查看 Nginx 访问日志
    if [ "$_cmd" = "log_nginx_acc" ]; then
        show_log_file "$SB_NGINX_LOGS_DIR/access.log" "Nginx 访问日志（沙箱）" "暂无日志：$SB_NGINX_LOGS_DIR/access.log" "${2:-50}"
        exit
    fi

    # 查看看门狗日志（谁在什么时候拉起过服务 / 换过 argo 域名）
    if [ "$_cmd" = "log_watchdog" ]; then
        show_log_file "$LOGS_DIR/watchdog.log" "看门狗日志" "暂无记录：看门狗只在拉起服务/换 argo 域名时写日志" "${2:-100}"
        exit
    fi

    # 查看 Argo 重生成/上报日志
    if [ "$_cmd" = "log_regen" ]; then
        show_log_file "$LOGS_DIR/argo-regen.log" "Argo 重生成/上报日志" "暂无记录：临时隧道换域名时才会有内容" "${2:-100}"
        exit
    fi

    # 查看 systemd journal（sb log_journal [sb|argo|nginx] [行数]）
    if [ "$_cmd" = "log_journal" ]; then
        local _junit="sb"
        case "${2:-sb}" in
            argo) _junit="argo" ;;
            nginx) _junit="$SB_NGINX_SVC" ;;
            sb | sing-box) _junit="sb" ;;
        esac
        if ! command -v journalctl > /dev/null 2>&1; then
            yellow "本机没有 journalctl（openrc / 无 systemd 环境），请用 sb logs 里的文件项"
            exit
        fi
        green "=== journalctl -u $_junit (最近 ${3:-100} 行) ==="
        journalctl -u "$_junit" --no-pager -n "${3:-100}" 2>/dev/null || yellow "暂无记录：journalctl -u $_junit"
        exit
    fi

    # 一键诊断包
    if [ "$_cmd" = "diag" ]; then
        gen_diag_bundle
        exit
    fi

    # 卸载服务
    if [ "$_cmd" = "delall" ]; then
        local _del_rc=0
        cleandel "delall" || _del_rc=$?
        if [ "$_del_rc" -eq 0 ]; then
            echo "卸载完成（全部删除）"
        else
            red "❌ 卸载未完全成功，请检查上方提示"
        fi
        showmode
        exit "$_del_rc"
    fi

    if [ "$_cmd" = "del" ]; then
        local _del_rc=0
        cleandel || _del_rc=$?
        if [ "$_del_rc" -eq 0 ]; then
            echo "卸载完成（二进制已保留）"
        else
            red "❌ 卸载未完全成功，请检查上方提示"
        fi
        showmode
        exit "$_del_rc"
    fi

    # 查看本机最近一次安装用的命令与参数（菜单[15] 等价）
    if [ "$_cmd" = "cmd" ] || [ "$_cmd" = "install_cmd" ] || [ "$_cmd" = "installcmd" ]; then
        show_install_cmd "${2:-}"
        exit
    fi

    # 查看可用的节点
    if [ "$_cmd" = "list" ]; then
        geo_prefetch
        cip "$2"
        exit
    fi
    # 更新sing-box内核
    if [ "$_cmd" = "ups" ]; then
        geo_prefetch
        # 不要先杀旧进程：update_singbox 下载/校验失败会直接退出，提前 pkill 会让服务一直停着。
        # 新二进制校验通过后再由 sbrestart 重启替换。
        update_singbox && sbrestart && echo "Sing-box内核更新完成" && sleep 2 && cip
        exit
    fi
    # 重启sing-box和cloudflared
    if [ "$_cmd" = "res" ]; then
        geo_prefetch
        if ! sbrestart || ! argorestart; then
            red "❌ 重启失败，请查看上方提示/日志"
            exit 1
        fi
        sleep 5 && echo "重启完成" && sleep 3 && cip
        exit
    fi

    # 生成/更新/查看订阅文件
    if [ "$_cmd" = "sub" ]; then
        # 重新生成 jh.txt 节点链接 + sub.txt 订阅（函数内部会打印 subscribe 状态 + 生成结果）
        local _sub_rc=0
        regenerate_links_and_sub || _sub_rc=$?

        echo -e "📌 节点订阅地址："
        if ! is_true "$(get_subscribe_flag)"; then
            purple "⛔ 未开启订阅"
        else
            u="$(show_sub_url)"
            green "$u"
            echo
        fi

        exit "$_sub_rc"
    fi

    # 覆盖式安装（全流程记录：geo预取 + 卸载清理 + 安装）
    if [ "$_cmd" = "rep" ]; then
        _SB_INSTALL_CMD="rep"
        _rep_flow_cli() {
            geo_prefetch
            green "开始覆盖式安装流程..."
            green "1、即将开始清理操作（保留二进制）..."
            cleandel || return 1
            green "1.1、清理操作完成..."
            sleep 2

            green "2、覆盖式安装开始..."
            install_step || return 1
            echo "覆盖式安装已完成... 再见👋"
        }
        run_install_logged "命令行 rep 覆盖式安装（含卸载清理）" _rep_flow_cli
        exit
    fi

    # 只在明确 ins 时才安装；无参数只显示菜单（全流程记录：geo预取 + 安装）
    if [ "$_cmd" = "ins" ]; then
        _SB_INSTALL_CMD="ins"
        _ins_flow_cli() {
            geo_prefetch
            yellow "开始安装流程..."
            install_step
        }
        run_install_logged "命令行 ins 安装" _ins_flow_cli
        exit
    fi

    # 无参数 或 menu 命令：进入交互式菜单
    if [ -z "$1" ] || [ "$_cmd" = "menu" ]; then
        interactive_main
        exit
    fi

    # 上报节点到 sub-merge（自动上报层）
    #   sb report           立即上报一次
    #   sb report status    查看上报状态（开关 / 最近一次时间与结果 / 地址 / 凭证）
    #   sb report on|off    开关自动上报
    #   sb rstatus          等价于 sb report status
    if [ "$_cmd" = "report" ] || [ "$_cmd" = "up" ]; then
        case "${2:-}" in
            status|st|state) submerge_status_show; exit 0 ;;
            on|enable|1)
                submerge_load
                if ! submerge_conf_set SUBMERGE_AUTO 1; then
                    red "❌ 写入上报配置失败：$SUBMERGE_CONF"
                    exit 1
                fi
                if [ -n "${REPORT_FLAG:-}" ]; then
                    yellow "⚠️ 当前 shell 仍导出 REPORT_FLAG=${REPORT_FLAG}，下次运行会覆盖此开关；如需永久生效请 unset REPORT_FLAG"
                fi
                unset REPORT_FLAG
                green "✅ 已开启自动上报"
                submerge_status_show
                exit 0 ;;
            off|disable|0)
                submerge_load
                if ! submerge_conf_set SUBMERGE_AUTO 0; then
                    red "❌ 写入上报配置失败：$SUBMERGE_CONF"
                    exit 1
                fi
                if [ -n "${REPORT_FLAG:-}" ]; then
                    yellow "⚠️ 当前 shell 仍导出 REPORT_FLAG=${REPORT_FLAG}，下次运行会覆盖此开关；如需永久生效请 unset REPORT_FLAG"
                fi
                unset REPORT_FLAG
                green "✅ 已关闭自动上报"
                submerge_status_show
                exit 0 ;;
            "") submerge_report; exit ;;
            *) red "未知参数：sb report ${2}"; yellow "   可用：sb report | sb report status | sb report on | sb report off"; exit 1 ;;
        esac
    fi
    if [ "$_cmd" = "rstatus" ] || [ "$_cmd" = "reportstatus" ]; then
        submerge_status_show
        exit 0
    fi

    # 分流管理
    if [ "$_cmd" = "rt" ] || [ "$_cmd" = "rule" ]; then
        rt_manage
        exit
    fi

    # 节点配置修改（端口/订阅/SNI/Argo）
    if [ "$_cmd" = "node" ] || [ "$_cmd" = "nc" ]; then
        node_config_menu
        exit
    fi

    # 创建/刷新 sb 快捷命令
    if [ "$_cmd" = "sc" ] || [ "$_cmd" = "shortcut" ]; then
        ensure_sb_shortcut
        exit
    fi

    # 清理 sb 快捷命令
    if [ "$_cmd" = "sc_off" ] || [ "$_cmd" = "shortcut_off" ]; then
        cleanup_sb_shortcut
        exit
    fi

    # 系统优化（调用 jyucoeng/vps-tune，按系统自动选后端）
    #   sb opt            立即执行（默认不改 sshd）
    #   sb opt upgrade    优化 + 升级系统包（apk / apt）
    #   sb opt menu       打开子菜单（等价主菜单 [14]）
    if [ "$_cmd" = "opt" ] || [ "$_cmd" = "optimize" ] || [ "$_cmd" = "alpine" ]; then
        case "${2:-}" in
            "" | run) os_tune run; exit $? ;;
            menu | ui) os_tune_menu; exit $? ;;
            dry | dry-run | dryrun) os_tune dry-run; exit $? ;;
            up | upgrade) os_tune run --upgrade; exit $? ;;
            ssh) os_tune run --ssh; exit $? ;;
            *)
                red "未知参数：sb opt ${2}"
                yellow "   可用：sb opt | sb opt upgrade | sb opt menu"
                exit 1
                ;;
        esac
    fi

    # 无效命令提示
    echo
    red "❌ 无效命令：$1"
    yellow "可用命令：menu / ins / rep / del / delall / list / cmd [full] / sub / report / report status / res / ups / rt / node / opt / sc / sc_off / autostart / autostart_off / nginx_start / nginx_stop / nginx_restart / nginx_status"
    showmode
    exit 1

}

main "$@"