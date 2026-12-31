#!/usr/bin/env bash
# ==============================================================================
# Fail2Ban 一站式工具（单文件整合版）
#   - 安装 / 初始配置：整合自 violetaini/fail2ban-installer（install.sh）
#   - 管理面板        ：整合自 Kequans/fail2ban-panel（f2b_panel_zh.sh v1.6，MIT）
#   - 卸载清理        ：整合并增强（停服务、卸载软件包、清面板补丁与残留文件，不备份）
#
# 用法：
#   bash f2b.sh                  交互菜单（安装 / 管理 / 卸载）
#   bash f2b.sh install [参数]   直接安装（参数同原安装脚本；已安装时跳过，加 --force 可强制重装）
#   bash f2b.sh manage           直接进入管理面板
#   bash f2b.sh uninstall [-y]   直接卸载（-y 跳过确认）
# ==============================================================================

set -uo pipefail

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
PLAIN='\033[0m'

info() { echo -e "${BLUE}[INFO]${PLAIN} $*"; }
ok()   { echo -e "${GREEN}[OK]${PLAIN} $*"; }
warn() { echo -e "${YELLOW}[WARN]${PLAIN} $*"; }
err()  { echo -e "${RED}[ERROR]${PLAIN} $*" >&2; }

usage() {
    cat << 'EOF'
用法:
  bash f2b.sh                  交互菜单（安装 / 管理 / 卸载）
  bash f2b.sh install [参数]   直接安装（参数同原安装脚本；已安装时跳过，加 --force 可强制重装）
       -p, --port <端口>        指定 SSH 端口（与当前不同会自动修改并防护）
       -b, --bantime <秒>       封禁时长，默认 2592000（30 天）
       -m, --maxretry <次数>    最大失败次数，默认 3
       -w, --whitelist <IP>     追加白名单（逗号或空格分隔）
       -y, --non-interactive    非交互安装（保持当前端口、默认参数）
       --force                  已安装时仍强制重装
  bash f2b.sh manage           直接进入管理面板
  bash f2b.sh uninstall [-y]   直接卸载（-y 跳过确认；直接清理，不做备份）
EOF
}

# 判断是否存在可用的控制终端（仅看设备文件存在不够，无终端时打开会失败）
has_tty() {
    ( : < /dev/tty ) 2>/dev/null
}

# 交互输入优先走终端，避免脚本自身来自标准输入（如 bash <(curl ...)）时冲突
ask() {
    local prompt=$1 ans=""
    if has_tty; then
        read -r -p "$prompt" ans < /dev/tty || ans=""
    else
        read -r -p "$prompt" ans || ans=""
    fi
    printf '%s' "$ans"
}

pause_menu() {
    ask "按回车返回主菜单..."
    echo
}

if [[ $EUID -ne 0 ]]; then
    err "请使用 root 权限运行此脚本！"
    exit 1
fi

WORKDIR=$(mktemp -d /tmp/f2b-onekey.XXXXXX) || { err "无法创建临时目录"; exit 1; }
cleanup() { rm -rf "$WORKDIR"; }
trap cleanup EXIT

write_payloads() {
    cat > "$WORKDIR/install.sh" <<'__F2B_EMBEDDED_INSTALL_SCRIPT__'
#!/usr/bin/env bash
# ==============================================================================
# Fail2Ban Modern One-Key Installer
# Repo       : https://github.com/violetaini/fail2ban-installer
# Author     : Custom maintained
# Description: 现代化一键安装与配置 Fail2Ban（先查端口、交互修改SSH端口、自动放行防火墙、免重启启动保护）
# ==============================================================================

set -euo pipefail

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
PLAIN='\033[0m'

info()  { echo -e "${BLUE}[INFO]${PLAIN} $*"; }
ok()    { echo -e "${GREEN}[OK]${PLAIN} $*"; }
warn()  { echo -e "${YELLOW}[WARN]${PLAIN} $*"; }
err()   { echo -e "${RED}[ERROR]${PLAIN} $*" >&2; }

# 默认安全参数
DEFAULT_BANTIME=2592000   # 封禁时长：30天 (秒)
DEFAULT_FINDTIME=600      # 统计周期：10分钟 (秒)
DEFAULT_MAXRETRY=3        # 最大失败次数：3次
CUSTOM_PORT=""
CUSTOM_WHITELIST=""
NON_INTERACTIVE=false

# 解析可选命令行参数
while [[ $# -gt 0 ]]; do
    case "$1" in
        -p|--port)
            CUSTOM_PORT="$2"
            shift 2
            ;;
        -b|--bantime)
            DEFAULT_BANTIME="$2"
            shift 2
            ;;
        -m|--maxretry)
            DEFAULT_MAXRETRY="$2"
            shift 2
            ;;
        -w|--whitelist)
            CUSTOM_WHITELIST="$2"
            shift 2
            ;;
        -y|--yes|--non-interactive)
            NON_INTERACTIVE=true
            shift 1
            ;;
        -h|--help)
            echo "用法: bash install.sh [选项]"
            echo "选项:"
            echo "  -p, --port <port>         指定 SSH 端口 (跳过交互询问，若与当前端口不同则自动修改)"
            echo "  -b, --bantime <seconds>   指定封禁时长，单位秒 (默认: 2592000，即 30 天)"
            echo "  -m, --maxretry <count>    指定最大尝试次数 (默认: 3)"
            echo "  -w, --whitelist <ips>     指定忽略 IP 白名单，逗号或空格分隔"
            echo "  -y, --non-interactive     非交互静默安装模式 (保持当前端口并使用默认参数)"
            echo "  -h, --help                显示此帮助信息"
            exit 0
            ;;
        *)
            err "未知参数: $1"
            exit 1
            ;;
    esac
done

# 1. 检查 root 权限
if [[ $EUID -ne 0 ]]; then
    err "请使用 root 权限运行此安装脚本！"
    exit 1
fi

echo -e "${CYAN}====================================================${PLAIN}"
echo -e "${CYAN}           Fail2Ban 现代化高兼容一键安装程序           ${PLAIN}"
echo -e "${CYAN}====================================================${PLAIN}"

# 2. 自动检测当前本机 SSH 运行端口
detect_ssh_port() {
    local port=""
    
    # 策略 1: 从当前活动的 SSH 连接环境变量中读取 (最准确)
    if [[ -n "${SSH_CONNECTION:-}" ]]; then
        port=$(echo "$SSH_CONNECTION" | awk '{print $4}')
    fi

    # 策略 2: 通过套接字查看 sshd / ssh.socket 正在监听的端口
    if [[ -z "$port" ]] && command -v ss >/dev/null 2>&1; then
        port=$(ss -tlnp 2>/dev/null | grep -E 'sshd|ssh\.socket|systemd' | grep -oE ':[0-9]+' | tr -d ':' | head -n 1 || true)
    fi

    # 策略 3: 尝试通过 sshd -T 查看实际加载的 Port
    if [[ -z "$port" ]]; then
        local sshd_cmd=""
        if command -v sshd >/dev/null 2>&1; then
            sshd_cmd="sshd"
        elif [[ -x "/usr/sbin/sshd" ]]; then
            sshd_cmd="/usr/sbin/sshd"
        fi
        if [[ -n "$sshd_cmd" ]]; then
            port=$("$sshd_cmd" -T 2>/dev/null | grep -iE '^port ' | awk '{print $2}' | head -n 1 || true)
        fi
    fi

    # 策略 4: 从配置文件中查找未被注释的 Port 行
    if [[ -z "$port" ]]; then
        port=$(grep -rhE '^[ \t]*Port[ \t]+[0-9]+' /etc/ssh/sshd_config /etc/ssh/sshd_config.d/*.conf 2>/dev/null | awk '{print $2}' | tail -n 1 || true)
    fi

    # 兜底默认值
    if [[ -z "$port" ]]; then
        port="22"
    fi

    echo "$port"
}

# 修改本机 SSH 端口函数
change_ssh_port() {
    local target_port="$1"
    info "正在将系统 SSH 服务端口修改为: $target_port ..."

    local ssh_cfg="/etc/ssh/sshd_config"
    if [[ ! -f "$ssh_cfg" ]]; then
        err "未找到 $ssh_cfg 配置文件，无法自动修改系统 SSH 端口！"
        return 1
    fi

    # 1. 备份配置文件
    local backup_cfg="${ssh_cfg}.bak-$(date +%Y%m%d%H%M%S)"
    cp "$ssh_cfg" "$backup_cfg"
    info "已备份原 SSH 配置至: $backup_cfg"

    # 2. 修改配置文件的 Port
    if grep -qE '^[ \t]*Port[ \t]+[0-9]+' "$ssh_cfg"; then
        sed -i -E "s/^[ \t]*Port[ \t]+[0-9]+/Port $target_port/" "$ssh_cfg"
    elif grep -qE '^[ \t]*#?[ \t]*Port[ \t]+' "$ssh_cfg"; then
        sed -i -E "s/^[ \t]*#?[ \t]*Port[ \t]+[0-9]*/Port $target_port/" "$ssh_cfg"
    else
        echo "Port $target_port" >> "$ssh_cfg"
    fi

    # 3. 语法检测保险机制 (sshd -t)
    local sshd_bin=""
    if command -v sshd >/dev/null 2>&1; then
        sshd_bin="sshd"
    elif [[ -x "/usr/sbin/sshd" ]]; then
        sshd_bin="/usr/sbin/sshd"
    fi

    if [[ -n "$sshd_bin" ]]; then
        if ! "$sshd_bin" -t 2>/dev/null; then
            err "sshd 配置语法检查未通过！正在自动回滚配置文件..."
            cp "$backup_cfg" "$ssh_cfg"
            err "修改失败，已还原配置。建议您检查 $ssh_cfg 后手动修改。"
            exit 1
        fi
    fi

    # 4. 防火墙自动放行 (UFW / Firewalld)
    if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -qw "active"; then
        info "检测到 UFW 防火墙处于激活状态，正在放行新端口 $target_port/tcp ..."
        ufw allow "${target_port}/tcp" >/dev/null 2>&1 || true
    fi
    if command -v firewall-cmd >/dev/null 2>&1 && systemctl is-active firewalld >/dev/null 2>&1; then
        info "检测到 Firewalld 防火墙处于运行状态，正在放行新端口 $target_port/tcp ..."
        firewall-cmd --permanent --add-port="${target_port}/tcp" >/dev/null 2>&1 || true
        firewall-cmd --reload >/dev/null 2>&1 || true
    fi

    # 5. 重启 SSH 服务生效
    info "正在重启 SSH 服务以应用新端口..."
    local restarted=false
    if command -v systemctl >/dev/null 2>&1; then
        for svc in ssh sshd; do
            if systemctl is-active "$svc" >/dev/null 2>&1 || systemctl is-enabled "$svc" >/dev/null 2>&1; then
                if systemctl restart "$svc" 2>/dev/null; then
                    restarted=true
                    break
                fi
            fi
        done
        if [[ "$restarted" == "false" ]]; then
            systemctl restart ssh 2>/dev/null || systemctl restart sshd 2>/dev/null || true
            restarted=true
        fi
    elif command -v service >/dev/null 2>&1; then
        service ssh restart 2>/dev/null || service sshd restart 2>/dev/null || true
        restarted=true
    fi

    echo ""
    echo -e "${GREEN}================================================================${PLAIN}"
    ok "系统 SSH 端口已成功更改为: ${CYAN}${target_port}${PLAIN}"
    warn "【重要安全警告】当前登录会话不会断开！"
    warn "在关闭此终端前，请务必【新开一个窗口】测试能否通过新端口登录："
    warn "👉 ssh -p ${target_port} $(whoami)@<您的服务器IP>"
    echo -e "${GREEN}================================================================${PLAIN}"
    echo ""
}

CURRENT_PORT=$(detect_ssh_port)
SSH_PORT="$CURRENT_PORT"

# 3. 询问是否修改 SSH 端口与确认最终端口
if [[ -n "$CUSTOM_PORT" ]]; then
    if [[ "$CUSTOM_PORT" =~ ^[0-9]+$ ]] && [ "$CUSTOM_PORT" -ge 1 ] && [ "$CUSTOM_PORT" -le 65535 ]; then
        if [[ "$CUSTOM_PORT" != "$CURRENT_PORT" ]]; then
            info "检测到命令行指定了新端口: $CUSTOM_PORT (当前为: $CURRENT_PORT)，正在执行更改..."
            change_ssh_port "$CUSTOM_PORT"
            SSH_PORT="$CUSTOM_PORT"
        else
            info "命令行指定端口与当前运行端口一致 ($CUSTOM_PORT)，无需修改 SSH 配置。"
            SSH_PORT="$CUSTOM_PORT"
        fi
    else
        err "命令行指定的端口号无效: $CUSTOM_PORT (必须为 1-65535 的整数)"
        exit 1
    fi
elif [[ "$NON_INTERACTIVE" == "true" ]]; then
    info "非交互模式，保持当前 SSH 端口: $SSH_PORT"
else
    # 交互模式：先提示当前端口，并询问是否修改
    input_source="/dev/stdin"
    if [[ -r "/dev/tty" && -c "/dev/tty" ]]; then
        input_source="/dev/tty"
    fi

    echo ""
    echo -e "${CYAN}----------------------------------------------------${PLAIN}"
    echo -e "${CYAN}[*] 当前检测到本机 SSH 监听端口为: ${GREEN}${CURRENT_PORT}${PLAIN}"
    echo -e "${CYAN}----------------------------------------------------${PLAIN}"

    while true; do
        echo -en "是否需要修改本机 SSH 端口？[y/n] (直接回车默认不修改): "
        CHANGE_CHOICE=""
        read -r CHANGE_CHOICE < "$input_source" || CHANGE_CHOICE=""
        CHANGE_CHOICE=$(echo "${CHANGE_CHOICE:-n}" | tr '[:upper:]' '[:lower:]')

        if [[ "$CHANGE_CHOICE" == "y" || "$CHANGE_CHOICE" == "yes" ]]; then
            while true; do
                echo -en "请输入新的 SSH 端口号 [建议范围 1025-65534]: "
                NEW_PORT_INPUT=""
                read -r NEW_PORT_INPUT < "$input_source" || NEW_PORT_INPUT=""

                if [[ "$NEW_PORT_INPUT" =~ ^[0-9]+$ ]] && [ "$NEW_PORT_INPUT" -ge 1 ] && [ "$NEW_PORT_INPUT" -le 65535 ]; then
                    if [[ "$NEW_PORT_INPUT" == "$CURRENT_PORT" ]]; then
                        warn "输入的端口与当前端口相同 ($CURRENT_PORT)，无需修改。"
                        SSH_PORT="$CURRENT_PORT"
                        break
                    fi
                    change_ssh_port "$NEW_PORT_INPUT"
                    SSH_PORT="$NEW_PORT_INPUT"
                    break
                else
                    err "端口号无效！请输入 1 到 65535 之间的纯数字。"
                fi
            done
            break
        elif [[ "$CHANGE_CHOICE" == "n" || "$CHANGE_CHOICE" == "no" || -z "$CHANGE_CHOICE" ]]; then
            ok "保持原 SSH 端口不变: $SSH_PORT"
            break
        else
            err "输入错误，请仅输入 y 或 n！"
        fi
    done
    echo ""
fi

# 4. 检测系统发行版与包管理器
info "正在识别系统架构与包管理器..."
OS_TYPE=""
if [ -f /etc/os-release ]; then
    . /etc/os-release
    OS_TYPE=$ID
fi

case "$OS_TYPE" in
    debian|ubuntu)
        info "检测到 Debian/Ubuntu 系系统 ($PRETTY_NAME)"
        PKG_MGR="apt"
        ;;
    centos|rhel|rocky|almalinux|fedora)
        info "检测到 RHEL/CentOS 系系统 ($PRETTY_NAME)"
        if command -v dnf >/dev/null 2>&1; then
            PKG_MGR="dnf"
        else
            PKG_MGR="yum"
        fi
        ;;
    alpine)
        info "检测到 Alpine Linux"
        PKG_MGR="apk"
        ;;
    arch)
        info "检测到 Arch Linux"
        PKG_MGR="pacman"
        ;;
    *)
        warn "未精确识别发行版 ($OS_TYPE)，尝试常规 apt/dnf 检测..."
        if command -v apt >/dev/null 2>&1; then
            PKG_MGR="apt"
        elif command -v dnf >/dev/null 2>&1; then
            PKG_MGR="dnf"
        elif command -v yum >/dev/null 2>&1; then
            PKG_MGR="yum"
        else
            err "不支持的包管理器，请手动安装 fail2ban"
            exit 1
        fi
        ;;
esac

# 5. 安装 Fail2Ban 原生包与必要依赖
info "正在安装系统原生 fail2ban 依赖包..."
case "$PKG_MGR" in
    apt)
        export DEBIAN_FRONTEND=noninteractive
        apt update -y
        # 同时安装 python3-systemd 与 iptables 确保 Debian 12 / Ubuntu 24.04+ 下 systemd 后端无缝工作
        apt install -y fail2ban python3-systemd iptables
        ;;
    dnf|yum)
        $PKG_MGR install -y epel-release || true
        $PKG_MGR install -y fail2ban fail2ban-systemd iptables
        ;;
    apk)
        apk update
        apk add fail2ban iptables
        ;;
    pacman)
        pacman -Sy --noconfirm fail2ban iptables
        ;;
esac

ok "Fail2ban 核心程序包及依赖安装完成！"

# 6. 自动配置白名单（本机 + 当前登录客户端 IP）
CLIENT_IP=""
if [[ -n "${SSH_CLIENT:-}" ]]; then
    CLIENT_IP=$(echo "$SSH_CLIENT" | awk '{print $1}')
elif [[ -n "${SSH_CONNECTION:-}" ]]; then
    CLIENT_IP=$(echo "$SSH_CONNECTION" | awk '{print $1}')
fi

IGNORE_IPS="127.0.0.1/8 ::1"
if [[ -n "$CLIENT_IP" && "$CLIENT_IP" != "127.0.0.1" ]]; then
    IGNORE_IPS="$IGNORE_IPS $CLIENT_IP"
    info "已将您当前连接的客户端 IP ($CLIENT_IP) 加入白名单，防止误封！"
fi
if [[ -n "$CUSTOM_WHITELIST" ]]; then
    SANITIZED_WHITELIST=$(echo "$CUSTOM_WHITELIST" | tr ',' ' ')
    IGNORE_IPS="$IGNORE_IPS $SANITIZED_WHITELIST"
    info "已追加指定白名单: $SANITIZED_WHITELIST"
fi

# 7. 生成现代化的 /etc/fail2ban/jail.local
info "正在生成高兼容 jail.local 配置文件..."
mkdir -p /etc/fail2ban

# 备份旧配置
if [[ -f /etc/fail2ban/jail.local ]]; then
    cp /etc/fail2ban/jail.local "/etc/fail2ban/jail.local.bak-$(date +%Y%m%d%H%M%S)"
fi

# 智能检测后端日志模式（检查 systemd 与 python-systemd 支持）
BACKEND="systemd"
if command -v python3 >/dev/null 2>&1 && ! python3 -c 'import systemd' >/dev/null 2>&1; then
    BACKEND="auto"
elif ! command -v journalctl >/dev/null 2>&1; then
    BACKEND="auto"
fi

cat << EOF > /etc/fail2ban/jail.local
# ==============================================================================
# Fail2Ban Local Configuration
# Automatically generated by fail2ban-installer
# Date: $(date '+%Y-%m-%d %H:%M:%S')
# ==============================================================================

[DEFAULT]
# 白名单 IP 列表（不予封禁）
ignoreip = ${IGNORE_IPS}

# 封禁时长 (秒)
bantime = ${DEFAULT_BANTIME}

# 统计周期窗口 (秒)
findtime = ${DEFAULT_FINDTIME}

# 触发封禁的最大失败尝试次数
maxretry = ${DEFAULT_MAXRETRY}

# 日志检索后端
backend = ${BACKEND}

# 默认封禁动作（仅封禁 SSH 端口，其他端口不受影响）
banaction = iptables-multiport
banaction_allports = iptables-allports

[sshd]
enabled = true
port = ${SSH_PORT}
filter = sshd
maxretry = ${DEFAULT_MAXRETRY}
findtime = ${DEFAULT_FINDTIME}
bantime = ${DEFAULT_BANTIME}
EOF

ok "配置文件 /etc/fail2ban/jail.local 生成成功！"

# 8. 确保运行时目录存在
mkdir -p /run/fail2ban /var/run/fail2ban

# 9. 启用并立即启动服务（免重启）
info "正在重载 systemd 并启动 fail2ban 服务..."
if command -v systemctl >/dev/null 2>&1; then
    systemctl daemon-reload || true
    systemctl unmask fail2ban 2>/dev/null || true
    systemctl enable fail2ban
    systemctl restart fail2ban
elif command -v rc-service >/dev/null 2>&1; then
    rc-update add fail2ban default
    rc-service fail2ban restart
elif command -v service >/dev/null 2>&1; then
    service fail2ban restart
fi

sleep 1

# 10. 状态检验
info "正在验证 Fail2Ban 运行状态..."
if command -v fail2ban-client >/dev/null 2>&1; then
    if fail2ban-client status sshd >/dev/null 2>&1; then
        echo ""
        ok "============================================================"
        ok " Fail2Ban 安装并配置成功！服务已实时处于保护运行状态！"
        ok " - 保护端口: ${SSH_PORT}"
        ok " - 失败阈值: ${DEFAULT_MAXRETRY} 次"
        ok " - 封禁时长: ${DEFAULT_BANTIME} 秒"
        ok " - 统计周期: ${DEFAULT_FINDTIME} 秒"
        ok " - 排除白名单: ${IGNORE_IPS}"
        ok "============================================================"
        echo ""
        fail2ban-client status sshd
    else
        warn "Fail2ban 已启动，但 sshd jail 尚未就绪，输出全局状态："
        fail2ban-client status || true
    fi
else
    warn "未能检测到 fail2ban-client 命令，请检查服务日志。"
fi

echo ""
info "常用管理命令指引："
echo "  - 查看保护状态: fail2ban-client status sshd"
echo "  - 解封指定 IP : fail2ban-client set sshd unbanip <IP>"
echo "  - 手动封禁 IP : fail2ban-client set sshd banip <IP>"
echo "  - 查看实时日志: tail -f /var/log/fail2ban.log"

__F2B_EMBEDDED_INSTALL_SCRIPT__
    cat > "$WORKDIR/panel.sh" <<'__F2B_EMBEDDED_PANEL_SCRIPT__'
#!/bin/bash

# ==============================================================================
# Fail2ban Interactive Manager (F2B Panel) - Chinese Version
# Description: Linux Fail2ban 管理脚本 (中文版)
#              v1.6: 多端口、Jail 切换、配置校验及失败回滚。
#
# Author: Kequans & ISFZY
# License: MIT License
# ==============================================================================

# --- 全局变量 ---
RED="\033[31m"
GREEN="\033[32m"
YELLOW="\033[33m"
BLUE="\033[36m"
GRAY="\033[90m"
PLAIN="\033[0m"

PANEL_LANG="zh"
CONF_DIR="/etc/fail2ban"
JAIL_CONF="$CONF_DIR/jail.local"
PANEL_CONF="$CONF_DIR/jail.d/zz-f2b-panel.local"
LOG_FILE="/var/log/fail2ban.log"
TARGET_JAIL="sshd"

# --- 预检步骤 ---

check_install() {
    if ! command -v fail2ban-client >/dev/null 2>&1; then
        echo -e "${YELLOW}未检测到 Fail2ban 服务。${PLAIN}"
        read -r -p "是否立即安装 Fail2ban 和 Rsyslog？(y/n): " install_confirm
        if [[ "$install_confirm" == "y" ]]; then
            echo -e "${BLUE}正在安装 Fail2ban 和 Rsyslog...${PLAIN}"
            
            if command -v apt-get >/dev/null 2>&1; then
                apt-get update && apt-get install -y fail2ban rsyslog || return 1
            elif command -v yum >/dev/null 2>&1; then
                yum install -y fail2ban rsyslog || return 1
            else
                echo -e "${RED}未识别的包管理器，请手动安装 Fail2ban。${PLAIN}"
                exit 1
            fi

            if [ ! -f /var/log/auth.log ]; then touch /var/log/auth.log; fi
            systemctl enable rsyslog && systemctl start rsyslog || return 1
            
            if [ ! -f "$JAIL_CONF" ]; then
                echo -e "${BLUE}正在初始化默认配置 (jail.local)...${PLAIN}"
                cat > "$JAIL_CONF" << EOF
[${TARGET_JAIL}]
enabled = true
port = 22
filter = sshd
logpath = /var/log/auth.log
maxretry = 5
bantime = 600
findtime = 3600
backend = auto
banaction = iptables-multiport
ignoreip = 127.0.0.1/8
EOF
            fi
            
            fail2ban-client -t || return 1
            systemctl enable fail2ban && systemctl restart fail2ban || return 1
            echo -e "${GREEN}安装并启动完成！${PLAIN}"
            sleep 2
        else
            echo -e "${RED}已取消安装。${PLAIN}"
            exit 0
        fi
    fi

}

# --- 辅助函数 ---

# Configuration and validation helpers are identical in both standalone editions.
message() {
    if [[ "$PANEL_LANG" == zh ]]; then printf '%s\n' "$2"; else printf '%s\n' "$1"; fi
}

pause_panel() {
    local prompt
    prompt=$(message 'Press any key to continue...' '按任意键继续...')
    read -n 1 -s -r -p "$prompt" || true
}

# The setting belongs to fail2ban.conf's Definition, not a jail section.
ensure_ipv6_default() {
    local output path="$CONF_DIR/fail2ban.d/zz-f2b-panel.local" tmp
    if ! output=$(fail2ban-client -t 2>&1); then
        printf '%s\n' "$output"
        return 1
    fi
    if [[ "$output" != *"WARNING 'allowipv6' not defined in 'Definition'. Using default one: 'auto'"* ]]; then
        printf '%s\n' "$output"
        return 0
    fi
    # Retain the original diagnostics; later operations no longer repeat this warning.
    printf '%s\n' "$output"
    # Only respond to the reader's missing-setting warning, preserving explicit values.
    mkdir -p "${path%/*}" || return 1
    if [[ -e "$path" ]]; then
        printf '%s\n' "$output"
        message "Check $path: IPv6 default could not be set automatically." "请检查 ${path}：无法自动补全 IPv6 默认设置。"
        return 1
    fi
    tmp=$(mktemp "${path}.tmp.XXXXXX") || return 1
    printf '[Definition]\nallowipv6 = auto\n' > "$tmp"
    # Hard-link creation is atomic and refuses to overwrite a concurrent writer.
    if ! chmod 600 "$tmp" || ! ln "$tmp" "$path"; then
        rm -f "$tmp"
        return 1
    fi
    rm -f "$tmp"
    if output=$(fail2ban-client -t 2>&1) &&
        [[ "$output" != *"WARNING 'allowipv6' not defined in 'Definition'. Using default one: 'auto'"* ]]; then
        printf '%s\n' "$output"
        message 'Saved the existing IPv6 default (auto); missing-setting warning resolved.' \
            '已显式保存 IPv6 默认值 auto，缺失配置警告已修复。'
        return 0
    fi
    rm -f "$path"
    printf '%s\n' "$output"
    message 'IPv6 default validation failed; the new file was removed.' 'IPv6 默认配置校验失败，已移除新增文件。'
    return 1
}

# Follow Fail2ban file precedence. Preserve spaces in lists and continuation lines.
# Values containing interpolation are intentionally left for Fail2ban to resolve.
get_conf() {
    local key=$1 runtime file
    case "$key" in
        maxretry|bantime|findtime|ignoreip)
            if [[ "${CONFIG_ONLY:-false}" != true ]] && runtime=$(fail2ban-client get "$TARGET_JAIL" "$key" 2>/dev/null); then
                if [[ "$key" == ignoreip ]]; then
                    printf '%s\n' "$runtime" | sed -n 's/^[| `+-]* //p' | paste -sd ' ' -
                else
                    printf '%s\n' "$runtime"
                fi
                return
            fi ;;
    esac
    local files=()
    for file in "$CONF_DIR/jail.conf" "$CONF_DIR"/jail.d/*.conf \
        "$JAIL_CONF" "$CONF_DIR"/jail.d/*.local; do
        [[ -f "$file" ]] && files+=("$file")
    done
    ((${#files[@]})) || return 0
    awk -v jail="$TARGET_JAIL" -v key="$key" '
        function trim(s) { sub(/^[ \t]+/, "", s); sub(/[ \t\r]+$/, "", s); return s }
        FNR == 1 { section=""; last="" }
        /^[ \t]*[#;]/ { next }
        /^[ \t]*\[/ {
            section=$0; sub(/^[ \t]*\[/, "", section); sub(/\].*$/, "", section)
            last=""; next
        }
        /^[ \t]+[^=]+$/ {
            if (last == key) values[section]=values[section] " " trim($0)
            next
        }
        index($0, "=") {
            pos=index($0, "="); last=trim(substr($0, 1, pos-1))
            if (last == key) { values[section]=trim(substr($0,pos+1)); found[section]=1 }
        }
        END { if (found[jail]) print values[jail]; else if (found["DEFAULT"]) print values["DEFAULT"] }
    ' "${files[@]}"
}

# Only edit the panel-owned override; compare keys literally, including dots.
set_conf() {
    local key=$1 val=$2 tmp
    [[ "$TARGET_JAIL" =~ ^[a-zA-Z0-9_-]+$ && "$key" =~ ^[a-z.]+$ ]] || return 1
    [[ "$val" != *$'\n'* && "$val" != *$'\r'* && "$val" != *'\'* ]] || return 1
    mkdir -p "${PANEL_CONF%/*}" || return 1
    tmp=$(mktemp "${PANEL_CONF}.tmp.XXXXXX") || return 1
    [[ -f "$PANEL_CONF" ]] || : > "$PANEL_CONF"
    awk -v jail="$TARGET_JAIL" -v key="$key" -v value="$val" '
        /^[ \t]*\[/ {
            section=$0; sub(/^[ \t]*\[/, "", section); sub(/\].*$/, "", section)
            active=(section == jail)
            print
            if (active) { print key " = " value; found=1 }
            skip=0; next
        }
        active && index($0,"=") {
            name=substr($0,1,index($0,"=")-1); gsub(/^[ \t]+|[ \t]+$/, "", name)
            skip=(name == key); if (skip) next
        }
        skip && /^[ \t]+/ { next }
        { skip=0; print }
        END { if (!found) print "\n[" jail "]\n" key " = " value }
    ' "$PANEL_CONF" > "$tmp" && chmod 600 "$tmp" && mv "$tmp" "$PANEL_CONF"
    local result=$?
    [[ ! -e "$tmp" ]] || rm -f "$tmp"
    return "$result"
}

# Write and validate the complete group before a single reload.
write_conf_pairs() {
    local key val
    while (($#)); do
        key=$1; val=$2; shift 2
        set_conf "$key" "$val" || return 1
        [[ "$(CONFIG_ONLY=true get_conf "$key")" == "$val" ]] || return 1
    done
}

apply_conf() {
    local backup existed=false attempted=false was_active=false result=1
    (($# > 0 && $# % 2 == 0)) || return 1
    mkdir -p "${PANEL_CONF%/*}" || return 1
    # Serialize panel writers. A stale lock after SIGKILL must be removed manually.
    if ! mkdir "${PANEL_CONF}.lock" 2>/dev/null; then
        message 'Configuration is locked by another panel.' '配置已被其他面板锁定。'
        return 1
    fi
    backup=$(mktemp "${PANEL_CONF}.backup.XXXXXX") || {
        rmdir "${PANEL_CONF}.lock"; return 1;
    }
    if [[ -f "$PANEL_CONF" ]]; then
        existed=true
        cp -p "$PANEL_CONF" "$backup" || {
            rm -f "$backup"; rmdir "${PANEL_CONF}.lock"; return 1;
        }
    fi
    if write_conf_pairs "$@" && fail2ban-client -t; then
        if fail2ban-client status "$TARGET_JAIL" >/dev/null 2>&1; then was_active=true; fi
        attempted=true
        # Restart this jail's actions so changed ports reach the firewall rules.
        if fail2ban-client reload --restart "$TARGET_JAIL" &&
            fail2ban-client status "$TARGET_JAIL" >/dev/null 2>&1; then
            message 'Configuration applied.' '配置已生效。'
            result=0
        fi
    fi
    if ((result != 0)); then
        if [[ "$existed" == true ]]; then
            if ! cp -p "$backup" "$PANEL_CONF"; then
                message "Restore failed. Backup: $backup" "恢复失败，备份位置：$backup"
                rmdir "${PANEL_CONF}.lock"
                return 1
            fi
        else
            rm -f "$PANEL_CONF"
        fi
        message 'Change failed (check validation and later overrides); previous configuration restored.' '修改失败（请检查配置校验与后续覆盖文件），已恢复原配置。'
        if [[ "$attempted" == true && "$was_active" == false ]]; then
            # A failed new-jail activation may have partially started its actions.
            if fail2ban-client status "$TARGET_JAIL" >/dev/null 2>&1; then
                fail2ban-client stop "$TARGET_JAIL" || message 'Could not stop partially created jail.' '无法停止部分创建的 Jail。'
            fi
        elif [[ "$attempted" == true ]]; then
            fail2ban-client reload --restart "$TARGET_JAIL" ||
                message 'Recovery failed. Check systemctl status fail2ban.' '服务恢复失败，请检查 systemctl status fail2ban。'
        fi
    fi
    rm -f "$backup"
    rmdir "${PANEL_CONF}.lock"
    return "$result"
}

# Numeric ports and inclusive ranges; normalize leading zeros and duplicates.
normalize_ports() {
    local input=$1 item first last output='' seen=',' slots=0
    input=${input//[[:space:]]/}
    [[ -n "$input" && "$input" != ,* && "$input" != *, && "$input" != *,,* ]] || return 1
    local items=()
    IFS=',' read -r -a items <<< "$input"
    for item in "${items[@]}"; do
        [[ "$item" =~ ^[0-9]{1,5}(:[0-9]{1,5})?$ ]] || return 1
        first=$((10#${item%%:*}))
        last=$((10#${item##*:}))
        ((first >= 1 && last <= 65535 && first <= last)) || return 1
        item=$first
        [[ "$first" == "$last" ]] || item="$first:$last"
        [[ "$seen" != *",$item,"* ]] || continue
        seen+="$item,"
        output+="${output:+,}$item"
        ((slots += 1))
        [[ "$first" == "$last" ]] || ((slots += 1))
    done
    # iptables-multiport accepts 15 slots; a range consumes two slots.
    ((slots <= 15)) || return 1
    printf '%s\n' "$output"
}

manage_ports() {
    local input ports
    message "Jail: $TARGET_JAIL | Configured ports: $(get_conf port)" \
        "Jail：$TARGET_JAIL | 配置端口：$(get_conf port)"
    message 'Ports affect bans, not listening services. Use the matching service filter/logs.' \
        '端口决定封禁范围，不修改监听服务。其他服务需要对应的过滤器和日志。'
    message 'Replace ports, e.g. 22,2222,8000:8010 (empty cancels; at most 15 slots):' \
        '设置完整端口列表，例如 22,2222,8000:8010（留空取消；最多 15 槽位）：'
    read -r input || return
    [[ -n "$input" ]] || return
    if ! ports=$(normalize_ports "$input"); then
        message 'Invalid ports: use 1-65535; ranges consume two slots.' '端口无效：范围为 1-65535；每个区间占两个槽位。'
        pause_panel
        return 1
    fi
    message "Apply $ports to $TARGET_JAIL? (y/n)" "将 $ports 应用到 ${TARGET_JAIL}？(y/n)"
    read -r input || return
    [[ "$input" == y ]] || return
    apply_conf port "$ports"
    pause_panel
}

select_jail() {
    local status list input jail
    status=$(fail2ban-client status) || return 1
    list=$(printf '%s\n' "$status" | sed -n 's/.*Jail list:[[:space:]]*//p' | tr ',' ' ')
    message "Enabled jails: $list" "已启用的 Jail：$list"
    message 'Enter jail name (empty cancels):' '输入 Jail 名称（留空取消）：'
    read -r input || return
    [[ -n "$input" ]] || return
    for jail in $list; do
        if [[ "$input" == "$jail" && "$input" =~ ^[a-zA-Z0-9_-]+$ ]]; then
            TARGET_JAIL=$input
            return 0
        fi
    done
    message 'Select an enabled jail from the list.' '请选择列表中已启用的 Jail。'
    pause_panel
    return 1
}

# --- Service setup, whitelist removal, diagnostics and statistics ---
validate_log_path() {
    # Restrict to one literal readable file, avoiding glob and INI interpolation.
    [[ "$1" == /* && "$1" != *[[:space:]%\;\#\[\]\*\?\\]* && -f "$1" && -r "$1" ]]
}

filter_path() {
    [[ "$1" =~ ^[a-zA-Z0-9_-]+$ ]] || return 1
    [[ -f "$CONF_DIR/filter.d/$1.conf" ]] || return 1
    printf '%s/filter.d/%s.conf\n' "$CONF_DIR" "$1"
}

jail_exists() {
    local file
    fail2ban-client status "$1" >/dev/null 2>&1 && return 0
    for file in "$CONF_DIR/jail.conf" "$CONF_DIR"/jail.d/*.conf \
        "$JAIL_CONF" "$CONF_DIR"/jail.d/*.local; do
        [[ -f "$file" ]] || continue
        if awk -v jail="$1" '
            /^[ \t]*\[/ {
                section=$0; sub(/^[ \t]*\[/,"",section); sub(/\].*$/, "",section)
                if (section == jail) found=1
            }
            END { exit !found }
        ' "$file"; then return 0; fi
    done
    return 1
}

create_service_jail() {
    local jail=$1 filter=$2 ports=$3 backend=$4 log=$5 previous=$TARGET_JAIL result=0
    [[ "$jail" =~ ^panel-[a-zA-Z0-9_-]+$ ]] || return 1
    filter_path "$filter" >/dev/null || return 1
    ports=$(normalize_ports "$ports") || return 1
    jail_exists "$jail" && {
        message 'Jail already exists; select it to edit.' 'Jail 已存在，请切换到该 Jail 修改。'
        return 1
    }
    local settings=(enabled true filter "$filter" port "$ports" backend "$backend"
        maxretry 5 findtime 600 bantime 600)
    case "$backend" in
        auto) validate_log_path "$log" || return 1; settings+=(logpath "$log") ;;
        systemd) [[ "$filter" == sshd ]] || return 1 ;;
        *) return 1 ;;
    esac
    TARGET_JAIL=$jail
    apply_conf "${settings[@]}" || result=$?
    ((result == 0)) || TARGET_JAIL=$previous
    return "$result"
}

service_wizard() {
    local choice filter ports backend=auto log='' suffix confirm
    message 'Service: 1 SSH, 2 Nginx HTTP auth, 3 Apache auth (empty cancels)' \
        '服务：1 SSH，2 Nginx HTTP 认证，3 Apache 认证（留空取消）'
    read -r choice || return
    case "$choice" in
        1) filter=sshd ;;
        2) filter=nginx-http-auth ;;
        3) filter=apache-auth ;;
        *) return ;;
    esac
    filter_path "$filter" >/dev/null || {
        message "Missing installed filter: $filter" "缺少已安装过滤器：$filter"; pause_panel; return 1;
    }
    message "Jail name suffix (created as panel-<suffix>; e.g. $filter; empty cancels):" \
        "Jail 名称后缀（创建为 panel-<后缀>，例如 ${filter}；留空取消）："
    read -r suffix || return
    [[ -n "$suffix" ]] || return
    [[ "$suffix" =~ ^[a-zA-Z0-9_-]+$ ]] || { message 'Invalid name.' '名称无效。'; pause_panel; return 1; }
    message 'Enter listening ports, e.g. 22,2222 or 80,443 (empty cancels):' \
        '输入服务实际监听端口，例如 22,2222 或 80,443（留空取消）：'
    read -r ports || return
    [[ -n "$ports" ]] || return
    ports=$(normalize_ports "$ports") || { message 'Invalid ports.' '端口无效。'; pause_panel; return 1; }
    if [[ "$filter" == sshd ]]; then
        message 'Log source: 1 file, 2 systemd journal (empty cancels)' '日志来源：1 文件，2 systemd journal（留空取消）'
        read -r choice || return
        case "$choice" in 1) backend=auto ;; 2) backend=systemd ;; *) return ;; esac
    fi
    if [[ "$backend" == auto ]]; then
        message 'Enter one existing log file (absolute path, no spaces/globs; empty cancels):' \
            '输入一个已存在的日志文件（绝对路径，不含空格或通配符；留空取消）：'
        read -r log || return
        [[ -n "$log" ]] || return
        validate_log_path "$log" || { message 'Unreadable or invalid log path.' '日志路径无效或不可读。'; pause_panel; return 1; }
    fi
    message "Create panel-$suffix: filter=$filter ports=$ports backend=$backend log=$log" \
        "创建 panel-${suffix}：过滤器=$filter 端口=$ports 后端=$backend 日志=$log"
    message 'Retries=5, findtime=600s, bantime=600s; action and whitelist inherit existing defaults.' \
        '重试次数=5，监测窗口=600秒，封禁=600秒；封禁动作及白名单继承已有默认配置。'
    message 'Enable this jail now? Avoid duplicate monitoring of an existing jail. (y/n)' \
        '立即启用该 Jail？请避免与已有 Jail 重复监控同一服务。(y/n)'
    read -r confirm || return
    [[ "$confirm" == y ]] || return 0
    create_service_jail "panel-$suffix" "$filter" "$ports" "$backend" "$log"
    pause_panel
}

# Read the runtime whitelist so inherited entries survive a per-jail override.
runtime_whitelist() {
    local output
    output=$(fail2ban-client get "$TARGET_JAIL" ignoreip) || return 1
    printf '%s\n' "$output" | sed -n 's/^[| `+-]* //p' | paste -sd ' ' -
}

whitelist_without() {
    local list=$1 remove=$2 entry result='' found=false
    while IFS= read -r entry; do
        [[ -n "$entry" ]] || continue
        if [[ "$entry" == "$remove" ]]; then found=true; continue; fi
        result+="${result:+ }$entry"
    done < <(printf '%s\n' "$list" | tr ' \t' '\n')
    [[ "$found" == true ]] || return 1
    printf '%s\n' "$result"
}

view_whitelist() {
    echo -e "\n${BLUE}--- 当前白名单（${TARGET_JAIL}）---${PLAIN}"
    local list
    if list=$(fail2ban-client get "$TARGET_JAIL" ignoreip 2>/dev/null); then
        printf '%s\n' "$list" | sed -n 's/^[| `+-]* //p'
    else
        echo -e "${YELLOW}无法读取生效中的白名单。${PLAIN}"
    fi
    echo -e "----------------------------------------------"
    pause_panel
}

remove_whitelist() {
    local current entry updated confirm
    current=$(runtime_whitelist) || { message 'Cannot read active whitelist.' '无法读取生效中的白名单。'; pause_panel; return 1; }
    message "Whitelist ($TARGET_JAIL): $current" "白名单（${TARGET_JAIL}）：$current"
    message 'Enter the exact IP/CIDR/hostname to remove (empty cancels):' '输入要删除的完整 IP/CIDR/主机名（留空取消）：'
    read -r entry || return
    [[ -n "$entry" ]] || return
    updated=$(whitelist_without "$current" "$entry") || {
        message 'Exact entry not found.' '没有找到完全匹配的条目。'; pause_panel; return 1;
    }
    message "Remove $entry for this jail? It may become bannable, including your SSH address. (y/n)" \
        "从当前 Jail 删除 ${entry}？此地址将可能被封禁，包括当前 SSH 地址。(y/n)"
    read -r confirm || return
    [[ "$confirm" == y ]] || return 0
    apply_conf ignoreip "$updated"
    pause_panel
}

run_log_diagnostic() {
    local source=$1 filter=$2 path
    path=$(filter_path "$filter") || return 1
    command -v fail2ban-regex >/dev/null 2>&1 || {
        message 'fail2ban-regex is not installed.' '未安装 fail2ban-regex。'; return 1;
    }
    if [[ "$source" == systemd-journal ]]; then
        [[ "$filter" == sshd ]] || return 1
    else
        validate_log_path "$source" || return 1
    fi
    fail2ban-regex "$source" "$path"
}

log_diagnostic() {
    local filter source input
    filter=$(get_conf filter)
    source=$(get_conf logpath)
    [[ "$(get_conf backend)" != systemd ]] || source=systemd-journal
    message "Filter name [$filter] (Enter uses default; q cancels):" "过滤器名称 [$filter]（回车使用默认值；q 取消）："
    read -r input || return
    [[ "$input" != q ]] || return
    filter=${input:-$filter}
    filter_path "$filter" >/dev/null || { message 'Choose an installed filter name without options.' '请选择已安装的过滤器名称，不含附加参数。'; pause_panel; return 1; }
    message "Log file [$source] (Enter uses default; q cancels; SSH also accepts systemd-journal):" \
        "日志文件 [$source]（回车使用默认值；q 取消；SSH 可填 systemd-journal）："
    read -r input || return
    [[ "$input" != q ]] || return
    source=${input:-$source}
    message 'Read-only filter test. Check matched/missed counts; no bans are applied.' \
        '只读过滤器测试：请查看匹配与未匹配数量，不会执行封禁。'
    run_log_diagnostic "$source" "$filter" || message 'Diagnostic failed; check path, filter and journal support.' '诊断失败，请检查路径、过滤器和 journal 支持。'
    pause_panel
}

# Parse exact action tokens; retain IPv6 and exclude other jails / Restore Ban.
ban_events() {
    awk -v jail="$TARGET_JAIL" '
        { for (i=1; i<NF; i++) if ($i == "[" jail "]" && $(i+1) == "Ban" && i+2 <= NF)
            print $1, $(i+2) }
    ' "$LOG_FILE"
}

ban_statistics() {
    local events
    message "Live counters ($TARGET_JAIL):" "实时计数（${TARGET_JAIL}）："
    fail2ban-client status "$TARGET_JAIL" || message 'Jail status unavailable.' '无法读取 Jail 状态。'
    if [[ ! -f "$LOG_FILE" || ! -r "$LOG_FILE" ]]; then
        message "No readable file: $LOG_FILE. Journal/rotated logs are not counted." \
            "日志文件不可读：${LOG_FILE}。不统计 journal 或轮转日志。"
        pause_panel
        return 1
    fi
    events=$(ban_events) || return 1
    message "File statistics: $LOG_FILE (selected jail; excludes rotated logs and Restore Ban)" \
        "文件统计：${LOG_FILE}（仅当前 Jail；不含轮转日志及 Restore Ban）"
    message 'Ban events / distinct IPs:' '封禁事件数 / 独立 IP 数：'
    printf '%s\n' "$events" | awk 'NF==2 {total++; ips[$2]=1} END {for (ip in ips) n++; print total+0, n+0}'
    message 'Top 10 IPs (events, IP):' '前 10 个 IP（事件数、IP）：'
    printf '%s\n' "$events" | awk 'NF==2 {counts[$2]++} END {for(ip in counts) print counts[ip], ip}' | sort -k1,1nr -k2,2 | head -n 10
    message 'Daily events (date, count):' '每日事件（日期、数量）：'
    printf '%s\n' "$events" | awk 'NF==2 {counts[$1]++} END {for(day in counts) print day, counts[day]}' | sort
    pause_panel
}

get_status() {
    if fail2ban-client ping >/dev/null 2>&1; then
        if ! fail2ban-client status "$TARGET_JAIL" >/dev/null 2>&1; then
            message "Service active; jail $TARGET_JAIL is inactive." "服务运行中；Jail $TARGET_JAIL 未启用。"
            return
        fi
        local count
        count=$(fail2ban-client status "$TARGET_JAIL" 2>/dev/null | grep "Currently banned" | grep -o "[0-9]*")
        echo -e "${GREEN}运行中 (Active)${PLAIN} | 当前封禁数: ${RED}${count:-0}${PLAIN}"
    else
        echo -e "${RED}已停止 (Stopped)${PLAIN}"
    fi
}

fmt_unit() {
    local val=$1; local type=$2
    if [[ "$val" =~ ^[0-9]+$ ]]; then
        if [ "$type" == "time" ]; then echo "${val}秒"; 
        elif [ "$type" == "factor" ]; then echo "${val}倍"; 
        else echo "$val"; fi
    else
        echo "$val"
    fi
}

validate_time() { [[ "$1" =~ ^[0-9]+[smhdw]?$ ]]; }
validate_int() { [[ "$1" =~ ^[0-9]+$ && "$1" =~ [1-9] ]]; }
validate_factor() { [[ "$1" =~ ^[0-9]+(\.[0-9]+)?$ && "$1" =~ [1-9] ]]; }

# --- 功能模块 ---

change_param() {
    local name=$1 key=$2 type=$3 new_val
    local current
    current=$(get_conf "$key")
    echo -e "\n${BLUE}正在修改: ${name}${PLAIN}"
    echo -e "当前值: ${GREEN}$(fmt_unit "$current" "$type")${PLAIN}"
    if [ "$type" == "time" ]; then echo -e "${GRAY}(支持后缀: s=秒, m=分, h=小时, d=天)${PLAIN}"; fi
    
    while true; do
        read -r -p "请输入新值 (留空取消): " new_val || return
        if [ -z "$new_val" ]; then return; fi
        if [ "$type" == "time" ] && validate_time "$new_val"; then break; fi
        if [ "$type" == "int" ] && validate_int "$new_val"; then break; fi
        if [ "$type" == "factor" ] && validate_factor "$new_val"; then break; fi
        echo -e "${RED}格式错误，请重试。${PLAIN}"
    done
    
    apply_conf "$key" "$new_val"
    pause_panel
}

toggle_service() {
    echo -e "\n${BLUE}--- 服务开关 ---${PLAIN}"
    if fail2ban-client ping >/dev/null 2>&1; then
        read -r -p "是否停止并禁用 Fail2ban? (y/n): " confirm
        if [[ "$confirm" == "y" ]]; then 
            systemctl stop fail2ban; systemctl disable fail2ban
            echo -e "${RED}服务已停止。${PLAIN}"
        fi
    else
        read -r -p "是否启用并启动 Fail2ban? (y/n): " confirm
        if [[ "$confirm" == "y" ]]; then 
            echo -e "${BLUE}正在启动服务 (请稍候)...${PLAIN}"
            systemctl enable fail2ban
            systemctl start fail2ban
            
            # 循环检查启动状态
            local attempt
            for ((attempt=0; attempt<5; attempt++)); do
                if fail2ban-client ping >/dev/null 2>&1; then
                    echo -e "${GREEN}服务已启动。${PLAIN}"
                    read -n 1 -s -r -p "按任意键继续..."
                    return
                fi
                sleep 1
            done
            
            echo -e "${RED}启动失败或超时。${PLAIN}"
            echo -e "${YELLOW}请运行: systemctl status fail2ban 查看具体错误。${PLAIN}"
        fi
    fi
    read -n 1 -s -r -p "按任意键继续..."
}

unban_ip() {
    echo -e "\n${BLUE}--- 手动解封 IP ---${PLAIN}"
    local banned_list
    banned_list=$(fail2ban-client status "$TARGET_JAIL" 2>/dev/null | grep "Banned IP list" | sed 's/^[^:]*:[[:space:]]*//' | sed 's/^[ \t]*//')
    [ -z "$banned_list" ] && banned_list="无"

    echo -e "当前被封禁列表: ${RED}${banned_list}${PLAIN}"
    read -r -p "输入要解封的 IP (留空取消): " target_ip
    [ -z "$target_ip" ] && return
    
    fail2ban-client set "$TARGET_JAIL" unbanip "$target_ip"
    if [ $? -eq 0 ]; then echo -e "${GREEN}解封成功: $target_ip${PLAIN}"; else echo -e "${RED}操作失败。${PLAIN}"; fi
    read -n 1 -s -r -p "按任意键继续..."
}

add_whitelist() {
    echo -e "\n${BLUE}--- 白名单管理 ---${PLAIN}"
    local current_list
    current_list=$(get_conf "ignoreip")
    
    echo -e "当前白名单 ($TARGET_JAIL): ${YELLOW}${current_list:-继承全局或无}${PLAIN}"
    local current_ip
    current_ip=$(printf '%s\n' "$SSH_CLIENT" | awk '{print $1}')
    
    read -r -p "输入要放行的 IP (回车默认本机 ${current_ip}): " input_ip
    [ -z "$input_ip" ] && input_ip="$current_ip"
    [ -z "$input_ip" ] && echo -e "${RED}无法获取 IP。${PLAIN}" && return
    
    if echo "$current_list" | tr ' ' '\n' | grep -Fxq -- "$input_ip"; then
        echo -e "${YELLOW}该 IP 已在白名单中。${PLAIN}"
    else
        if [ -z "$current_list" ]; then
            apply_conf "ignoreip" "$input_ip"
        else
            apply_conf "ignoreip" "$current_list $input_ip"
        fi
        pause_panel
    fi
}

view_logs() {
    clear
    echo -e "${BLUE}=== 审计日志 (最近 20 条) ===${PLAIN}"
    if [ ! -f "$LOG_FILE" ]; then
        echo -e "${YELLOW}日志文件不存在: $LOG_FILE${PLAIN}"
    else
        grep -F "[$TARGET_JAIL]" "$LOG_FILE" | grep -E "(Ban|Unban)" 2>/dev/null | tail -n 20 | \
        awk '{
            gsub(/Unban/, "\033[32m&\033[0m");
            gsub(/Ban/, "\033[31m&\033[0m");
            if ($4 ~ /^\[.*\]:$/) { $4 = sprintf("%9s", $4) }
            print
        }'
    fi
    echo -e "----------------------------------------------"
    read -n 1 -s -r -p "按任意键返回..."
}

menu_exponential() {
    while true; do
        clear
        local inc
        inc=$(get_conf "bantime.increment")
        local fac
        fac=$(get_conf "bantime.factor")
        local max
        max=$(get_conf "bantime.maxtime")
        [ "$inc" == "true" ] && S_INC="${GREEN}开启${PLAIN}" || S_INC="${RED}关闭${PLAIN}"

        echo -e "${BLUE}=== 高级: 指数封禁设置 (针对 $TARGET_JAIL) ===${PLAIN}"
        echo -e "说明: 对重复犯错的 IP 封禁时间成倍增加。"
        echo -e "-------------------------------------------"
        echo -e "  1. 递增模式开关   [${S_INC}]"
        echo -e "  2. 增长系数       [${YELLOW}${fac:-未设置}${PLAIN}] $(fmt_unit "${fac}" "factor")"
        echo -e "  3. 封禁上限       [${YELLOW}${max:-未设置}${PLAIN}] $(fmt_unit "${max}" "time")"
        echo -e "-------------------------------------------"
        echo -e "  0. 返回"
        echo -e ""
        read -r -p "请选择 [0-3]: " sc || return
        case "$sc" in
            1) [ "$inc" == "true" ] && ns="false" || ns="true"; apply_conf "bantime.increment" "$ns"; pause_panel ;;
            2) change_param "增长系数 (倍数)" "bantime.factor" "factor" ;;
            3) change_param "封禁上限 (时间)" "bantime.maxtime" "time" ;;
            0) return ;;
        esac
    done
}

# --- Categorized navigation: jail -> policy -> addresses -> diagnostics -> service ---
menu_header() {
    clear
    message '=== Fail2ban Manager v1.6 ===' '=== Fail2ban 管理面板 v1.6 ==='
    message "Current jail: $TARGET_JAIL | Ports: $(get_conf port)" "当前 Jail：$TARGET_JAIL | 端口：$(get_conf port)"
    printf '%s
' '------------------------------------------------'
}

menu_category() {
    local category=$1 choice
    while true; do
        menu_header
        case "$category" in
            jails)
                message 'Jails and ports' '监控与端口'
                message '  1. Select enabled jail
  2. Configure ports
  3. Create service jail' \
                    '  1. 切换已启用 Jail
  2. 配置监控端口
  3. 新建服务监控' ;;
            policy)
                message 'Ban policy' '封禁策略'
                message "  1. Max retries [$(get_conf maxretry)]" "  1. 最大重试次数 [$(get_conf maxretry)]"
                message "  2. Initial ban time [$(get_conf bantime)]" "  2. 初始封禁时长 [$(get_conf bantime)]"
                message "  3. Find time [$(get_conf findtime)]" "  3. 监测时间窗口 [$(get_conf findtime)]"
                message '  4. Exponential bans' '  4. 指数封禁设置' ;;
            addresses)
                message 'IP and whitelist management' 'IP 与白名单'
                message '  1. Unban IP
  2. Add whitelist entry
  3. Remove whitelist entry
  4. View whitelist' \
                    '  1. 手动解封 IP
  2. 添加白名单
  3. 删除白名单
  4. 查看白名单' ;;
            diagnostics)
                message 'Logs and diagnostics' '日志与诊断'
                message '  1. Ban statistics
  2. Recent ban logs
  3. Test log matches' \
                    '  1. 封禁统计
  2. 最近封禁日志
  3. 日志匹配诊断' ;;
            service)
                message 'Service management (all jails)' '服务管理（影响所有 Jail）'
                printf '%s
' "$(get_status)"
                message '  1. Start/stop service
  2. Validate configuration / repair IPv6 default' \
                    '  1. 开启/停止服务
  2. 校验配置 / 修复 IPv6 默认设置' ;;
        esac
        message '  0. Back' '  0. 返回上一级'
        message 'Select:' '请选择：'
        read -r choice || return 0
        [[ "$choice" != 0 ]] || return 0
        case "$category:$choice" in
            jails:1) select_jail ;;
            jails:2) manage_ports ;;
            jails:3) service_wizard ;;
            policy:1) change_param "$(message 'Max retries' '最大重试次数')" maxretry int ;;
            policy:2) change_param "$(message 'Initial ban time' '初始封禁时长')" bantime time ;;
            policy:3) change_param "$(message 'Find time' '监测时间窗口')" findtime time ;;
            policy:4) menu_exponential ;;
            addresses:1) unban_ip ;;
            addresses:2) add_whitelist ;;
            addresses:3) remove_whitelist ;;
            addresses:4) view_whitelist ;;
            diagnostics:1) ban_statistics ;;
            diagnostics:2) view_logs ;;
            diagnostics:3) log_diagnostic ;;
            service:1) toggle_service ;;
            service:2) ensure_ipv6_default; pause_panel ;;
            *) message 'Invalid selection.' '无效选项。'; pause_panel ;;
        esac
    done
}

menu_main() {
    local choice
    check_install || return 1
    # 启动自检静默执行：通过时不打印、不等待；不通过时打印原因并提示，仍进入菜单
    local check_out
    if ! check_out=$(ensure_ipv6_default 2>&1); then
        printf '%s\n' "$check_out"
        message 'Configuration check failed; fix it before changing settings.' '配置自检未通过，请先修正后再修改参数。'
    fi
    while true; do
        menu_header
        printf '%s
' "$(get_status)"
        message '  1. Jails and ports
  2. Ban policy
  3. IP and whitelist
  4. Logs and diagnostics
  5. Service management
  0. Exit' \
            '  1. 监控与端口
  2. 封禁策略
  3. IP 与白名单
  4. 日志与诊断
  5. 服务管理
  0. 退出'
        message 'Select [0-5]:' '请选择 [0-5]：'
        read -r choice || return 0
        case "$choice" in
            1) menu_category jails ;;
            2) menu_category policy ;;
            3) menu_category addresses ;;
            4) menu_category diagnostics ;;
            5) menu_category service ;;
            0) return 0 ;;
            *) message 'Invalid selection.' '无效选项。'; pause_panel ;;
        esac
    done
}

# Sourcing exposes helpers for tests without requiring root or starting the UI.
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    if ((EUID != 0)); then
        message 'Run this script as root.' '请使用 root 用户运行此脚本。'
        exit 1
    fi
    menu_main
fi

__F2B_EMBEDDED_PANEL_SCRIPT__
    chmod 700 "$WORKDIR/install.sh" "$WORKDIR/panel.sh"
}
write_payloads

is_installed() {
    # 卸载后同一会话里 bash 可能仍缓存旧路径，先清缓存再检测
    hash -r 2>/dev/null || true
    command -v fail2ban-client >/dev/null 2>&1
}

service_running() {
    is_installed && fail2ban-client ping >/dev/null 2>&1
}

show_state() {
    if ! is_installed; then
        echo -e "状态：${YELLOW}未安装${PLAIN}"
        return
    fi
    if service_running; then
        local banned
        banned=$(fail2ban-client status sshd 2>/dev/null | awk -F: '/Currently banned/{gsub(/[^0-9]/,"",$2); print $2}')
        echo -e "状态：${GREEN}已安装 · 运行中${PLAIN}（SSH 当前封禁：${banned:-0}）"
    else
        echo -e "状态：${YELLOW}已安装 · 服务未运行${PLAIN}"
    fi
}

run_installer() {
    if has_tty; then
        bash "$WORKDIR/install.sh" "$@" < /dev/tty
    else
        bash "$WORKDIR/install.sh" "$@" < /dev/null
    fi
}

run_panel() {
    # 已废弃：面板功能改为直接并入首页菜单（见 main_menu）
    main_menu
}

# 检测当前 SSH 端口（优先读运行时生效配置，其次查配置文件）
detect_current_ssh_port() {
    local sshd_bin="" p=""
    if command -v sshd >/dev/null 2>&1; then
        sshd_bin="sshd"
    elif [[ -x /usr/sbin/sshd ]]; then
        sshd_bin="/usr/sbin/sshd"
    fi
    if [[ -n "$sshd_bin" ]]; then
        p=$("$sshd_bin" -T 2>/dev/null | awk '$1 == "port" {print $2; exit}')
    fi
    if [[ -z "$p" ]]; then
        p=$(grep -rhE '^[ \t]*Port[ \t]+[0-9]+' /etc/ssh/sshd_config /etc/ssh/sshd_config.d/*.conf 2>/dev/null | awk '{print $2}' | tail -n 1)
    fi
    echo "${p:-22}"
}

do_change_ssh_port() {
    local ssh_cfg="/etc/ssh/sshd_config"
    if [[ ! -f "$ssh_cfg" ]]; then
        err "未找到 $ssh_cfg，无法修改 SSH 端口。"
        pause_menu
        return 1
    fi
    local current_port new_port ans
    current_port=$(detect_current_ssh_port)
    echo "当前 SSH 端口：${current_port}"
    new_port=$(ask "请输入新的 SSH 端口号（留空取消）: ")
    [[ -n "$new_port" ]] || { info "已取消。"; return 0; }
    if ! [[ "$new_port" =~ ^[0-9]+$ ]] || (( new_port < 1 || new_port > 65535 )); then
        warn "端口号无效，请输入 1-65535 的纯数字。"
        pause_menu
        return 1
    fi
    if [[ "$new_port" == "$current_port" ]]; then
        info "新端口与当前端口相同（$current_port），无需修改。"
        pause_menu
        return 0
    fi
    if ss -tln 2>/dev/null | awk '{print $4}' | grep -Eq "[:.]${new_port}$"; then
        warn "端口 ${new_port} 已被本机某个程序占用。"
        ans=$(ask "仍要继续修改 SSH 端口吗？[y/n]: ")
        [[ "$ans" =~ ^[yY]$ ]] || { info "已取消。"; return 0; }
    fi

    # 1. 备份配置
    local backup_cfg="${ssh_cfg}.bak-$(date +%Y%m%d%H%M%S)"
    if ! cp "$ssh_cfg" "$backup_cfg"; then
        err "备份 SSH 配置失败，已中止。"
        pause_menu
        return 1
    fi
    info "已备份原 SSH 配置至: $backup_cfg"

    # 2. 修改 Port 行
    if grep -qE '^[ \t]*Port[ \t]+[0-9]+' "$ssh_cfg"; then
        sed -i -E "s/^[ \t]*Port[ \t]+[0-9]+/Port $new_port/" "$ssh_cfg"
    elif grep -qE '^[ \t]*#?[ \t]*Port[ \t]+[0-9]*' "$ssh_cfg"; then
        sed -i -E "0,/^[ \t]*#?[ \t]*Port[ \t]+[0-9]*/s//Port $new_port/" "$ssh_cfg"
    else
        echo "Port $new_port" >> "$ssh_cfg"
    fi

    # 3. 语法校验，失败自动回滚
    local sshd_bin=""
    if command -v sshd >/dev/null 2>&1; then
        sshd_bin="sshd"
    elif [[ -x /usr/sbin/sshd ]]; then
        sshd_bin="/usr/sbin/sshd"
    fi
    if [[ -n "$sshd_bin" ]] && ! "$sshd_bin" -t 2>/dev/null; then
        cp "$backup_cfg" "$ssh_cfg"
        err "SSH 配置语法检查未通过，已自动还原原配置。"
        pause_menu
        return 1
    fi

    # 4. 防火墙放行新端口
    if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -qw active; then
        ufw allow "${new_port}/tcp" >/dev/null 2>&1 || true
        info "已尝试在 UFW 放行 ${new_port}/tcp"
    fi
    if command -v firewall-cmd >/dev/null 2>&1 && systemctl is-active firewalld >/dev/null 2>&1; then
        firewall-cmd --permanent --add-port="${new_port}/tcp" >/dev/null 2>&1 || true
        firewall-cmd --reload >/dev/null 2>&1 || true
        info "已尝试在 Firewalld 放行 ${new_port}/tcp"
    fi

    # 5. 同步更新 Fail2Ban 的 SSH 端口配置并重载
    if is_installed; then
        local f changed=false
        for f in /etc/fail2ban/jail.local /etc/fail2ban/jail.d/*.local; do
            [[ -f "$f" ]] || continue
            if grep -qE '^[ \t]*port[ \t]*=' "$f"; then
                sed -i -E "s/^([ \t]*port[ \t]*=[ \t]*)[0-9]+/\1${new_port}/" "$f"
                changed=true
            fi
        done
        if [[ "$changed" == true ]]; then
            if fail2ban-client reload >/dev/null 2>&1 || systemctl restart fail2ban >/dev/null 2>&1; then
                info "已将 Fail2Ban 的保护端口同步更新为 ${new_port} 并重载。"
            else
                warn "Fail2Ban 端口配置已更新，但重载失败，请稍后手动重启或检查配置。"
            fi
        fi
    fi

    # 6. 重启 SSH 服务
    local restarted=false
    if command -v systemctl >/dev/null 2>&1; then
        for svc in ssh sshd; do
            if systemctl is-active "$svc" >/dev/null 2>&1 || systemctl is-enabled "$svc" >/dev/null 2>&1; then
                if systemctl restart "$svc" 2>/dev/null; then
                    restarted=true
                    break
                fi
            fi
        done
        if [[ "$restarted" == "false" ]]; then
            systemctl restart ssh 2>/dev/null || systemctl restart sshd 2>/dev/null || true
        fi
    elif command -v service >/dev/null 2>&1; then
        service ssh restart 2>/dev/null || service sshd restart 2>/dev/null || true
    fi

    echo
    ok "SSH 端口已修改为: ${new_port}"
    warn "【重要】当前登录会话不会断开；请勿关闭当前窗口，先新开一个窗口测试："
    warn "  ssh -p ${new_port} $(whoami)@<服务器IP>"
    warn "注意：云服务器还需在厂商控制台安全组放行 ${new_port}/tcp，否则新端口无法连接。"
    pause_menu
    return 0
}

do_install() {
    if is_installed; then
        info "已安装 Fail2Ban，直接使用现有配置，不会重新生成。"
        info "如需调整参数请用管理面板；如需重装，请先卸载再安装。"
        pause_menu
        return 0
    fi
    local ans
    ans=$(ask "即将安装并启用 Fail2Ban（默认 3 次 / 5 分钟 / 30 天，保持当前 SSH 端口）。确认安装？[y/n]（直接回车默认安装）: ")
    [[ "$ans" =~ ^([yY]|)$ ]] || { info "已取消安装。"; return 0; }
    run_installer "$@"
    local rc=$?
    echo
    if [[ $rc -eq 0 ]]; then
        ok "安装流程已完成。"
    else
        err "安装流程异常退出（返回码 $rc），请查看上面的输出。"
    fi
    if is_installed; then
        ok "安装已完成，再次运行脚本即可使用管理菜单。"
        exit 0
    fi
    return 0
}

do_uninstall() {
    local assume_yes=false
    if [[ "${1:-}" == "-y" || "${1:-}" == "--yes" ]]; then
        assume_yes=true
    fi

    if ! is_installed && [[ ! -d /etc/fail2ban ]] && [[ ! -f /var/log/fail2ban.log ]]; then
        ok "未发现 Fail2Ban，无需卸载。"
        return 0
    fi

    echo -e "${YELLOW}即将停止并卸载 Fail2Ban，同时清理：${PLAIN}"
    echo "  - 主配置（jail.local 等）"
    echo "  - 管理面板写入的覆盖配置（jail.d / fail2ban.d 下的面板补丁）"
    echo "  - 运行文件、封禁数据库与日志"
    echo -e "${YELLOW}注意：配置会被直接删除，不做备份。${PLAIN}"

    if [[ "$assume_yes" != true ]]; then
        local ans
        ans=$(ask "确认卸载？输入 y 继续: ")
        [[ "$ans" =~ ^[yY]$ ]] || { info "已取消。"; return 0; }
    fi

    # 1. 停止并禁用服务
    info "正在停止并禁用 Fail2Ban 服务..."
    if command -v systemctl >/dev/null 2>&1; then
        systemctl stop fail2ban 2>/dev/null || true
        systemctl disable fail2ban 2>/dev/null || true
    elif command -v rc-service >/dev/null 2>&1; then
        rc-service fail2ban stop 2>/dev/null || true
        rc-update del fail2ban default 2>/dev/null || true
    elif command -v service >/dev/null 2>&1; then
        service fail2ban stop 2>/dev/null || true
    fi

    # 2. 卸载程序包
    local os_id="" pkg_mgr=""
    if [[ -f /etc/os-release ]]; then
        # shellcheck disable=SC1091
        . /etc/os-release
        os_id="${ID:-}"
    fi
    case "$os_id" in
        debian|ubuntu) pkg_mgr="apt" ;;
        centos|rhel|rocky|almalinux|fedora)
            if command -v dnf >/dev/null 2>&1; then pkg_mgr="dnf"; else pkg_mgr="yum"; fi ;;
        alpine) pkg_mgr="apk" ;;
        arch) pkg_mgr="pacman" ;;
        *)
            if command -v apt-get >/dev/null 2>&1; then pkg_mgr="apt"
            elif command -v dnf >/dev/null 2>&1; then pkg_mgr="dnf"
            elif command -v yum >/dev/null 2>&1; then pkg_mgr="yum"
            elif command -v apk >/dev/null 2>&1; then pkg_mgr="apk"
            elif command -v pacman >/dev/null 2>&1; then pkg_mgr="pacman"
            fi ;;
    esac

    info "正在卸载 Fail2Ban 软件包..."
    case "$pkg_mgr" in
        apt)
            DEBIAN_FRONTEND=noninteractive apt-get purge -y fail2ban || true
            apt-get autoremove -y >/dev/null 2>&1 || true
            ;;
        dnf|yum) "$pkg_mgr" remove -y fail2ban || true ;;
        apk) apk del fail2ban || true ;;
        pacman) pacman -R --noconfirm fail2ban || true ;;
        *) warn "未识别包管理器，跳过软件包卸载，仅清理文件。" ;;
    esac

    # 3. 清理残留
    info "正在清理残留文件..."
    rm -rf /run/fail2ban /var/run/fail2ban /var/lib/fail2ban /etc/fail2ban
    rm -f /var/log/fail2ban.log /var/log/fail2ban.log.* 2>/dev/null || true

    # 4. 防火墙规则链残留提示（不自动改动防火墙）
    if command -v iptables >/dev/null 2>&1; then
        if iptables -S 2>/dev/null | grep -q 'f2b-'; then
            warn "防火墙里仍残留 fail2ban 规则链（服务停止时一般会自动清掉，重启后会消失）。"
        fi
    fi

    if is_installed; then
        warn "软件包似乎未完全卸载（仍能检测到 fail2ban-client），请手动检查。"
    else
        ok "Fail2Ban 已卸载并清理完成。"
    fi
    return 0
}

# 载入面板函数（source 方式，不启动面板自带菜单），把管理功能直接并入首页
set +u
# shellcheck disable=SC1090
source "$WORKDIR/panel.sh"

panel_checked=false
panel_check_once() {
    if is_installed && [[ "$panel_checked" == false ]]; then
        local check_out
        # 静默自检：通过不打印；不通过才打印原因与提示
        if ! check_out=$(ensure_ipv6_default 2>&1); then
            printf '%s\n' "$check_out"
            warn "配置自检未通过，请先修正后再修改参数。"
        fi
        panel_checked=true
    fi
}

main_menu() {
    local choice
    while true; do
        if ! is_installed; then
            panel_checked=false
        fi
        panel_check_once
        clear 2>/dev/null || true
        echo -e "${CYAN}====================================================${PLAIN}"
        echo -e "${CYAN}        Fail2Ban 一站式工具（安装 / 管理 / 卸载）      ${PLAIN}"
        echo -e "${CYAN}====================================================${PLAIN}"
        show_state
        echo "----------------------------------------------------"
        echo "  1. 安装 Fail2Ban"
        echo "  2. 监控与端口"
        echo "  3. 封禁策略"
        echo "  4. IP 与白名单"
        echo "  5. 日志与诊断"
        echo "  6. 服务管理"
        echo "  7. 修改 SSH 端口"
        echo "  8. 卸载 Fail2Ban"
        echo "  0. 退出"
        echo "----------------------------------------------------"
        choice=$(ask "请选择 [0-8]: ")
        echo
        case "$choice" in
            2|3|4|5|6)
                if ! is_installed; then
                    warn "尚未安装 Fail2Ban，请先选择 1 安装。"
                    pause_menu
                    continue
                fi
                case "$choice" in
                    2) menu_category jails ;;
                    3) menu_category policy ;;
                    4) menu_category addresses ;;
                    5) menu_category diagnostics ;;
                    6) menu_category service ;;
                esac
                ;;
            1) do_install ;;
            7) do_change_ssh_port ;;
            8) do_uninstall; exit 0 ;;
            0|q|Q) exit 0 ;;
            "") ;;
            *) warn "无效选项，请输入 0-8。"; pause_menu ;;
        esac
    done
}

# --- 直接命令模式 ---
case "${1:-}" in
    install|i)
        shift
        force_reinstall=false
        if [[ "${1:-}" == "--force" || "${1:-}" == "-f" ]]; then
            force_reinstall=true
            shift
        fi
        if is_installed && [[ "$force_reinstall" != true ]]; then
            ok "已安装 Fail2Ban，直接使用现有配置，不重新生成（如需强制重装请加 --force）。"
            exit 0
        fi
        if is_installed; then
            warn "强制重装：将重新生成主配置（面板改过的参数仍然优先）。"
        fi
        run_installer "$@"
        exit $?
        ;;
    manage|panel|p)
        if ! is_installed; then
            err "尚未安装 Fail2Ban，请先运行: bash $0 install"
            exit 1
        fi
        main_menu
        exit 0
        ;;
    uninstall|remove|u)
        shift
        do_uninstall "${1:-}"
        exit $?
        ;;
    -h|--help)
        usage
        exit 0
        ;;
    "")
        ;;
    *)
        err "未知参数: $1"
        usage
        exit 1
        ;;
esac

# --- 交互主菜单 ---
main_menu
