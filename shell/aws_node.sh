#!/usr/bin/env bash
# aws_node.sh — AWS EC2 预检与主机调优助手
#
# 这个脚本只处理主机层面的准备工作：发行版/架构检查、依赖安装、Docker
# 服务检查以及可回滚的 sysctl 配置。它不会调用 AWS API、修改安全组，也不会
# 自动暴露端口；节点端口仍需在 EC2 Security Group 中按需放行。

set -Eeuo pipefail
IFS=$'\n\t'
umask 077

readonly SCRIPT_NAME="$(basename "$0")"
readonly DEFAULT_SYSCTL_FILE="/etc/sysctl.d/99-v2ray-agent-aws.conf"

ACTION="check"
DRY_RUN=0
SKIP_DOCKER=0
NODE_PORT=""
NODE_PROTOCOL="tcp"
SYSCTL_FILE="${V2RAY_AGENT_AWS_SYSCTL_FILE:-${DEFAULT_SYSCTL_FILE}}"

OS_ID="unknown"
OS_VERSION_ID="unknown"
OS_NAME="unknown"
ARCH="unknown"
PKG_FAMILY="unknown"
PKG_UPDATE=()
PKG_INSTALL=()

color() {
    local code="$1"
    shift
    printf '\033[%sm%s\033[0m\n' "${code}" "$*"
}

info() { color 36 "$*"; }
ok() { color 32 "$*"; }
warn() { color 33 "$*"; }
die() {
    color 31 "${SCRIPT_NAME}: $*" >&2
    exit 1
}

usage() {
    cat <<'EOF'
aws_node.sh — AWS EC2 预检与主机调优助手

用法：
  bash shell/aws_node.sh [选项]

动作（默认 --check）：
  --check              只检查系统、架构、BBR、Docker 与部署提示
  --install-prereqs    安装 curl/jq/lsof/openssl/iproute2 等依赖
  --install-docker     使用发行版软件源安装并启动 Docker
  --tune               写入并应用独立的 AWS sysctl 调优文件
  --all                依次执行依赖安装、Docker 安装、sysctl 调优并复核

选项：
  --dry-run            只打印将执行的命令，不修改主机
  --skip-docker        检查时不要求 Docker 已安装/运行
  --node-port <端口>   仅用于输出 AWS Security Group 放行提示
  --node-protocol <tcp|udp|both>
  --sysctl-file <路径> 覆盖调优文件路径（必须是绝对路径）
  -h, --help           显示帮助

说明：
  本脚本不会修改 AWS Security Group，也不会打开系统防火墙端口。
  节点使用的端口应只对实际客户端 CIDR 放行；订阅/管理端口不要公开暴露。
EOF
}

run() {
    if [[ "${DRY_RUN}" == "1" ]]; then
        printf '+ '
        printf '%q ' "$@"
        printf '\n'
        return 0
    fi
    "$@"
}

require_root() {
    [[ "${DRY_RUN}" == "1" || "$(id -u)" == "0" ]] || die "此动作需要 root 权限，请使用 sudo 或 root 运行"
}

validate_absolute_path() {
    local path="$1"
    [[ -n "${path}" && "${path}" == /* && "${path}" != *:* ]] || die "路径必须是绝对路径且不能包含冒号：${path}"
    [[ "${path}" != *"/../"* && "${path}" != */.. && "${path}" != */./* ]] || die "路径不能包含 . 或 .. 路径段：${path}"
}

validate_node_port() {
    [[ -z "${NODE_PORT}" || "${NODE_PORT}" =~ ^[0-9]+$ ]] || die "节点端口必须是数字：${NODE_PORT}"
    if [[ -n "${NODE_PORT}" && ("${NODE_PORT}" -lt 1 || "${NODE_PORT}" -gt 65535) ]]; then
        die "节点端口必须在 1-65535 范围内：${NODE_PORT}"
    fi
}

load_os() {
    if [[ -r /etc/os-release ]]; then
        # shellcheck disable=SC1091
        . /etc/os-release
        OS_ID="${ID:-unknown}"
        OS_VERSION_ID="${VERSION_ID:-unknown}"
        OS_NAME="${PRETTY_NAME:-${NAME:-${OS_ID}}}"
    else
        warn "找不到 /etc/os-release，无法准确识别发行版"
        return 0
    fi

    case "${OS_ID}" in
    ubuntu | debian)
        PKG_FAMILY="apt"
        PKG_UPDATE=(apt-get update)
        PKG_INSTALL=(apt-get install -y)
        ;;
    amzn | amazon)
        PKG_FAMILY="dnf"
        if command -v dnf >/dev/null 2>&1; then
            PKG_UPDATE=(dnf -y makecache)
            PKG_INSTALL=(dnf -y install)
        elif command -v yum >/dev/null 2>&1; then
            PKG_FAMILY="yum"
            PKG_UPDATE=(yum -y makecache)
            PKG_INSTALL=(yum -y install)
        fi
        ;;
    fedora | rhel | centos | rocky | almalinux)
        PKG_FAMILY="dnf"
        if command -v dnf >/dev/null 2>&1; then
            PKG_UPDATE=(dnf -y makecache)
            PKG_INSTALL=(dnf -y install)
        elif command -v yum >/dev/null 2>&1; then
            PKG_FAMILY="yum"
            PKG_UPDATE=(yum -y makecache)
            PKG_INSTALL=(yum -y install)
        fi
        ;;
    *)
        PKG_FAMILY="unknown"
        ;;
    esac
}

detect_arch() {
    case "$(uname -m 2>/dev/null || true)" in
    x86_64 | amd64) ARCH="x86_64" ;;
    aarch64 | arm64) ARCH="aarch64" ;;
    *) ARCH="$(uname -m 2>/dev/null || printf unknown)" ;;
    esac
}

ec2_hint() {
    local product="" vendor=""
    [[ -r /sys/devices/virtual/dmi/id/product_name ]] && product="$(< /sys/devices/virtual/dmi/id/product_name)"
    [[ -r /sys/devices/virtual/dmi/id/sys_vendor ]] && vendor="$(< /sys/devices/virtual/dmi/id/sys_vendor)"
    if printf '%s %s' "${vendor}" "${product}" | grep -Eiq 'amazon|ec2|nitro'; then
        printf 'detected'
    else
        printf 'not-confirmed'
    fi
}

bbr_state() {
    local available=""
    if [[ -r /proc/sys/net/ipv4/tcp_available_congestion_control ]]; then
        available="$(< /proc/sys/net/ipv4/tcp_available_congestion_control)"
    fi
    if grep -qw bbr <<<"${available}"; then
        printf 'available'
    else
        printf 'unavailable'
    fi
}

docker_state() {
    if ! command -v docker >/dev/null 2>&1; then
        printf 'missing'
    elif docker info >/dev/null 2>&1; then
        printf 'running'
    else
        printf 'installed-but-stopped'
    fi
}

print_security_group_hint() {
    [[ -z "${NODE_PORT}" ]] && return 0
    case "${NODE_PROTOCOL}" in
    tcp | udp)
        info "AWS Security Group：按需放行 ${NODE_PROTOCOL}/${NODE_PORT}，来源限制为你的客户端 CIDR"
        ;;
    both)
        info "AWS Security Group：按需同时放行 tcp/${NODE_PORT} 与 udp/${NODE_PORT}，来源限制为你的客户端 CIDR"
        ;;
    esac
    warn "不要把订阅端口、Docker API 或 SSH 端口对 0.0.0.0/0 开放；本脚本不会替你修改安全组。"
}

check() {
    load_os
    detect_arch
    validate_node_port

    info "系统：${OS_NAME} (${OS_ID}:${OS_VERSION_ID})"
    info "架构：${ARCH}"
    info "EC2 迹象：$(ec2_hint)"
    info "systemd：$(command -v systemctl >/dev/null 2>&1 && printf available || printf unavailable)"
    info "BBR：$(bbr_state)"

    if [[ "${SKIP_DOCKER}" == "1" ]]; then
        info "Docker：已跳过检查"
    else
        case "$(docker_state)" in
        running) ok "Docker：running" ;;
        installed-but-stopped) warn "Docker：已安装但未运行" ;;
        missing) warn "Docker：未安装" ;;
        esac
    fi

    if [[ "${PKG_FAMILY}" == "unknown" ]]; then
        warn "未识别到受支持的软件包管理器；支持 Ubuntu/Debian/Amazon Linux/RHEL 系列。"
    fi
    print_security_group_hint
}

install_prereqs() {
    require_root
    load_os
    [[ "${PKG_FAMILY}" != "unknown" && "${#PKG_INSTALL[@]}" -gt 0 ]] || die "无法为 ${OS_NAME} 选择软件包管理器"

    local packages=(ca-certificates curl jq lsof openssl iproute2)
    if [[ "${PKG_FAMILY}" == "apt" ]]; then
        run "${PKG_UPDATE[@]}"
    elif [[ "${PKG_FAMILY}" == "dnf" || "${PKG_FAMILY}" == "yum" ]]; then
        run "${PKG_UPDATE[@]}"
    fi
    run "${PKG_INSTALL[@]}" "${packages[@]}"
    ok "基础依赖安装完成"
}

install_docker() {
    require_root
    load_os
    if command -v docker >/dev/null 2>&1; then
        info "Docker 已存在，跳过安装"
    else
        [[ "${PKG_FAMILY}" != "unknown" && "${#PKG_INSTALL[@]}" -gt 0 ]] || die "无法为 ${OS_NAME} 选择 Docker 安装方式"
        if [[ "${PKG_FAMILY}" == "apt" ]]; then
            run "${PKG_UPDATE[@]}"
        fi
        if [[ "${PKG_FAMILY}" == "apt" ]]; then
            run "${PKG_INSTALL[@]}" docker.io
        else
            run "${PKG_INSTALL[@]}" docker
        fi
    fi

    if command -v systemctl >/dev/null 2>&1; then
        run systemctl enable --now docker
    elif [[ "${DRY_RUN}" == "1" ]]; then
        info "dry-run：将执行 systemctl enable --now docker"
    else
        die "找不到 systemctl，无法可靠地托管 Docker 服务"
    fi
    if [[ "${DRY_RUN}" == "0" ]] && ! docker info >/dev/null 2>&1; then
        die "Docker 安装后仍无法连接守护进程"
    fi
    ok "Docker 已就绪"
}

write_sysctl() {
    require_root
    validate_absolute_path "${SYSCTL_FILE}"
    [[ "${SYSCTL_FILE}" != "/" && "${SYSCTL_FILE}" != "/etc" ]] || die "拒绝使用危险的 sysctl 文件路径：${SYSCTL_FILE}"
    [[ ! -L "${SYSCTL_FILE}" ]] || die "拒绝覆盖符号链接形式的 sysctl 文件：${SYSCTL_FILE}"

    local bbr_line=""
    if [[ "$(bbr_state)" == "available" ]]; then
        bbr_line='net.ipv4.tcp_congestion_control=bbr'
    else
        warn "内核未提供 BBR，本次不写入 tcp_congestion_control=bbr"
    fi

    if [[ "${DRY_RUN}" == "1" ]]; then
        info "将写入 ${SYSCTL_FILE}："
        printf '%s\n' \
            '# Managed by drip7boi/dripvpn shell/aws_node.sh' \
            'net.core.default_qdisc=fq' \
            'net.core.somaxconn=4096' \
            'net.ipv4.tcp_syncookies=1' \
            'net.ipv4.ip_local_port_range=10240 65535' \
            "${bbr_line}"
        return 0
    fi

    install -d -m 0755 "$(dirname "${SYSCTL_FILE}")"
    {
        printf '%s\n' '# Managed by drip7boi/dripvpn shell/aws_node.sh'
        printf '%s\n' 'net.core.default_qdisc=fq'
        printf '%s\n' 'net.core.somaxconn=4096'
        printf '%s\n' 'net.ipv4.tcp_syncookies=1'
        printf '%s\n' 'net.ipv4.ip_local_port_range=10240 65535'
        [[ -z "${bbr_line}" ]] || printf '%s\n' "${bbr_line}"
    } >"${SYSCTL_FILE}"
    sysctl --system >/dev/null
    ok "sysctl 调优已应用：${SYSCTL_FILE}"
}

parse_args() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
        --check) ACTION="check"; shift ;;
        --install-prereqs) ACTION="install-prereqs"; shift ;;
        --install-docker) ACTION="install-docker"; shift ;;
        --tune) ACTION="tune"; shift ;;
        --all) ACTION="all"; shift ;;
        --dry-run) DRY_RUN=1; shift ;;
        --skip-docker) SKIP_DOCKER=1; shift ;;
        --node-port)
            [[ $# -ge 2 ]] || die "--node-port 需要一个值"
            NODE_PORT="$2"
            shift 2
            ;;
        --node-protocol)
            [[ $# -ge 2 ]] || die "--node-protocol 需要一个值"
            NODE_PROTOCOL="$2"
            [[ "${NODE_PROTOCOL}" == "tcp" || "${NODE_PROTOCOL}" == "udp" || "${NODE_PROTOCOL}" == "both" ]] || die "--node-protocol 必须是 tcp、udp 或 both"
            shift 2
            ;;
        --sysctl-file)
            [[ $# -ge 2 ]] || die "--sysctl-file 需要一个值"
            SYSCTL_FILE="$2"
            validate_absolute_path "${SYSCTL_FILE}"
            shift 2
            ;;
        -h | --help) usage; exit 0 ;;
        *) die "未知选项：$1（使用 --help 查看帮助）" ;;
        esac
    done
}

main() {
    parse_args "$@"
    case "${ACTION}" in
    check) check ;;
    install-prereqs) install_prereqs ;;
    install-docker) install_docker ;;
    tune) write_sysctl ;;
    all)
        install_prereqs
        install_docker
        write_sysctl
        check
        ;;
    *) die "内部错误：未知动作 ${ACTION}" ;;
    esac
}

main "$@"
