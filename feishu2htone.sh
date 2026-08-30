#!/usr/bin/env bash
# =============================================================================
# feishu2htone.sh — 飞书 Linux → 华通(HTone) 定制工具（下载 + 华通化 一体化）
#
# 参考项目：cnb.cool/yanzhiming/hotel/Lark2Htone（Feishu2htone.sh）
# 说明：
#   - 自动查询飞书官方下载接口的最新 Linux 版本（x64 / arm64 / mips64el，deb / rpm）
#   - 一键下载、安装、并完成华通(HTone)化定制：
#       1. manifest.json   —— channel / appIdName / isKA / userDataPath / oldDataDirectory / geo
#       2. lark_settings   —— 域名白名单新增 htone.feishu.cn、htone.feishu-pre.cn
#       3. 桌面快捷方式     —— 名称改为「华通 HTone」，图标指向华通图标
#       4. 应用图标         —— 可选：使用 Icon/ 目录中的华通图标资源（缺失则跳过）
#   - 每次 apply 前自动备份，支持 restore / cleanup / status
#
# 用法：
#   curl -fsSL <脚本URL> | sudo bash      最短一键安装（无参数默认执行 deploy）
#   sudo ./feishu2htone.sh deploy [过滤]    一键：自动检测本机架构/包管理器 → 下载对应版本 → 安装 → 华通化
#   sudo ./feishu2htone.sh deploy all       全部 6 个平台：下载 + 安装 + 华通化
#   ./feishu2htone.sh latest                查询各平台最新版本
#   ./feishu2htone.sh download [过滤]       下载指定平台安装包（增量跳过）
#   sudo ./feishu2htone.sh install <pkg...> 安装本地安装包
#   sudo ./feishu2htone.sh apply            华通化定制已安装客户端
#   sudo ./feishu2htone.sh update           检查并更新飞书版本（升级后自动重新华通化）
#   ./feishu2htone.sh status                查看当前配置状态
#   sudo ./feishu2htone.sh backup / restore / cleanup
# =============================================================================

set -euo pipefail

# -----------------------------------------------------------------------------
# 配置区（可按需修改）
# -----------------------------------------------------------------------------
API_BASE="https://www.feishu.cn/api/package_info"   # 飞书官方下载接口
REPO_URL="https://cnb.cool/yanzhiming/hotel/Lark2Htone.git"  # 官方仓库（网络模式获取图标）
BACKUP_DIR="/var/backups/feishu2htone"              # 备份目录（root 下）
MAX_BACKUPS=10                                      # 最多保留备份份数

# 网络模式（curl ... | sudo bash -s -- 等远程管道执行）下 BASH_SOURCE 不可用，
# 使用稳定默认目录，并尝试从官方仓库自动获取图标资源
SCRIPT_SRC="${BASH_SOURCE[0]:-}"
if [[ -z "$SCRIPT_SRC" || ! -f "$SCRIPT_SRC" ]]; then
  NETWORK_MODE=1
  BASE_DIR="${HOME:-/root}/.feishu2htone"
  PACKAGE_DIR="$BASE_DIR/packages"                  # 安装包下载目录
  ICON_DIR="$BASE_DIR/Icon"                         # 华通图标资源目录
  # 从官方仓库克隆图标资源（失败则跳过图标定制，不影响核心功能）
  if command -v git >/dev/null 2>&1; then
    REPO_DIR="$BASE_DIR/repo"
    if [[ ! -d "$REPO_DIR/Icon" ]]; then
      # 部分克隆 + 稀疏检出（非 cone 模式）：仅拉取 Icon/ 目录，不下载仓库其他内容
      (git clone --depth 1 --filter=blob:none --sparse "$REPO_URL" "$REPO_DIR" >/dev/null 2>&1 \
        && git -C "$REPO_DIR" sparse-checkout set --no-cone 'Icon/' >/dev/null 2>&1) || rm -rf "$REPO_DIR"
    fi
    [[ -d "$REPO_DIR/Icon" ]] && ICON_DIR="$REPO_DIR/Icon"
  fi
else
  PACKAGE_DIR="$(cd "$(dirname "$SCRIPT_SRC")" && pwd)/packages"   # 安装包下载目录
  ICON_DIR="$(cd "$(dirname "$SCRIPT_SRC")" && pwd)/Icon"          # 华通图标资源目录
fi
mkdir -p "$PACKAGE_DIR" 2>/dev/null || true

INSTALL_DIR="/opt/bytedance/feishu"                 # 飞书 Linux 默认安装目录
DESKTOP_FILE="/usr/share/applications/bytedance-feishu.desktop"
FLATPAK_FEISHU="$HOME/.local/share/flatpak/app/com.bytedance.Feishu/x86_64/stable/active/files"

# 华通(HTone) 定制参数
HTONE_CHANNEL="htone"
HTONE_APP_ID_NAME="Feishu-htone"
HTONE_USER_DATA_PATH="LarkShell-ka-htone"
HTONE_OLD_DATA_DIR="Lark-ka-htone"
HTONE_GEO="cn"
HTONE_DOMAINS=("htone.feishu.cn" "htone.feishu-pre.cn")   # 域名白名单新增项
BRAND_NAME="HTone"
BRAND_NAME_ZH="华通"

# 平台定义：API枚举ID:显示名:架构:包格式
PLATFORMS=(
  "10:Linux-x64-deb:x86_64:deb"
  "11:Linux-x64-rpm:x86_64:rpm"
  "12:Linux-arm64-deb:arm64:deb"
  "13:Linux-arm64-rpm:arm64:rpm"
  "14:Linux-mips64el-deb:mips64el:deb"
  "15:Linux-mips64el-rpm:mips64el:rpm"
)

# -----------------------------------------------------------------------------
# 公共工具函数
# -----------------------------------------------------------------------------

log()  { printf '\033[1;32m[HTone]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[警告]\033[0m %s\n' "$*"; }
err()  { printf '\033[1;31m[错误]\033[0m %s\n' "$*" >&2; }
die()  { err "$*"; exit 1; }

need_root() {
  [[ $EUID -eq 0 ]] || die "需要 root 权限，请使用 sudo 执行：sudo $0 $*"
}

have_cmd() { command -v "$1" >/dev/null 2>&1; }

# JSON 取值：python3 优先，jq 兜底
json_get() {
  # 用法: json_get <json字符串> <python表达式或jq路径>
  local json="$1" expr="$2"
  if have_cmd python3; then
    python3 -c "import sys,json; d=json.load(sys.stdin); print($expr)" <<<"$json"
  elif have_cmd jq; then
    jq -r "$expr" <<<"$json"
  else
    die "缺少 python3 或 jq，请先安装其中一个（例如：apt install -y python3）"
  fi
}

# 调用飞书官方下载接口，返回 JSON
feishu_api() {
  local platform="$1"
  curl -fsSL --max-time 30 "$API_BASE?platform=$platform" \
    -H "User-Agent: Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 Chrome/120.0 Safari/537.36" \
    -H "Referer: https://www.feishu.cn/download" \
    || die "请求飞书下载接口失败（platform=$platform），请检查网络"
}

# 从接口 JSON 提取下载链接（带签名的 CDN 直链）
api_download_link() {
  json_get "$1" 'd["data"]["download_link"]'
}

api_version() {
  json_get "$1" 'd["data"]["version_number"].split("@V")[-1]'
}

api_hash() {
  json_get "$1" 'd["data"]["hash"]'
}

api_file_name() {
  local link="$1"
  basename "${link%%\?*}"
}

# 从签名直链推导稳定直链（无签名、不过期，可长期引用；飞书对象存储公开可读）
stable_url() {
  local link="$1" path
  path=$(printf '%s' "$link" | sed -n 's|^https\?://[^/]*/\(ee-appcenter/[^?]*\).*|\1|p')
  [[ -n "$path" ]] && echo "https://sf3-cn.feishucdn.com/obj/$path"
}

# 带进度显示 / 停滞检测 / 断点续传 / 备用源 的下载
# 用法: download_url <输出文件> <主地址> [备用地址]
# 说明:
#   --progress-bar   终端下显示进度条，避免长时间无反馈误以为卡死
#   --speed-time/limit  传输速度低于 1KB/s 持续 60s 判定为停滞，主动中断
#   --connect-timeout   连接建立超时 15s，避免黑洞连接无限等待
#   -C -                 断点续传：中断后保留 .part，重试/重跑时从断点继续
download_url() {
  local out="$1" url="$2" fallback="${3:-}"
  local flags=(--progress-bar -fSL --connect-timeout 15 --max-time 3600 \
    --speed-time 60 --speed-limit 1024 --retry 3 --retry-delay 3)
  if curl "${flags[@]}" -C - -o "$out" "$url"; then
    return 0
  fi
  if [[ -n "$fallback" ]]; then
    warn "签名直链下载中断，改用稳定直链重试（支持断点续传）..."
    curl "${flags[@]}" -C - -o "$out" "$fallback"
  fi
}

# 平台过滤：多个条件取交集（AND），例如 "x64 deb" 仅匹配 x86_64 的 deb 包
resolve_platforms() {
  local filters=("$@")
  [[ ${#filters[@]} -eq 0 ]] && filters=("all")
  local ids=() id name arch fmt item match f
  for item in "${PLATFORMS[@]}"; do
    IFS=: read -r id name arch fmt <<<"$item"
    match=1
    for f in "${filters[@]}"; do
      # 别名归一化：x64 / amd64 → x86_64
      [[ "$f" == "x64" || "$f" == "amd64" ]] && f="x86_64"
      case "$f" in
        all|"$id"|"$name"|"$arch"|"$fmt") : ;;
        *) match=0; break ;;
      esac
    done
    [[ "$match" == "1" ]] && ids+=("$id")
  done
  if ((${#ids[@]} == 0)); then
    die "没有匹配的平台过滤条件：${filters[*]}（可用：all / x64 / arm64 / mips64el / deb / rpm，多个条件取交集）"
  fi
  printf '%s\n' "${ids[@]}" | sort -n
}

# 打印平台信息行
print_platform_line() {
  local id="$1" name="$2" arch="$3" fmt="$4" version="$5" hash="$6"
  printf '  %-4s %-22s %-9s %-4s  最新版本: %-12s md5: %s\n' \
    "ID=$id" "$name" "$arch" "$fmt" "$version" "$hash"
}

# -----------------------------------------------------------------------------
# 系统环境自动检测：detect_arch（CPU 架构）/ detect_fmt（包管理器格式）
# -----------------------------------------------------------------------------
DISTRO_NAME=""

# 检测 CPU 架构 → 对应飞书平台架构名（x86_64 / arm64 / mips64el）
detect_arch() {
  local m
  m=$(uname -m)
  case "$m" in
    x86_64|amd64)            echo "x86_64" ;;
    aarch64|arm64|armv8*)    echo "arm64" ;;
    mips64el|mips64)         echo "mips64el" ;;
    *)
      die "暂不支持自动检测架构：$m（支持 x86_64 / arm64 / mips64el）"
      ;;
  esac
}

# 检测包管理器 → deb 或 rpm
# 优先根据 /etc/os-release 的发行版 ID / ID_LIKE 判断（更权威），
# 仅在无法识别发行版时才按包管理器存在性兜底。
# 修复：Fedora 等 RPM 系发行版若安装了 dpkg/apt 等工具（如用于解包 .deb），
#       旧逻辑按"命令存在"判断会误判为 deb
detect_fmt() {
  local ids=""
  if [[ -f /etc/os-release ]]; then
    DISTRO_NAME=$(sed -n 's/^ID=//p' /etc/os-release | tr -d '"')
    ids=$(sed -n 's/^ID=//p;s/^ID_LIKE=//p' /etc/os-release | tr -d '"' | tr '\n' ' ')
  fi
  case " $ids " in
    *fedora*|*rhel*|*centos*|*rocky*|*almalinux*|*opensuse*|*suse*|*mageia*|*amzn*|*nobara*|*ol*|*photon*)
      echo "rpm"; return ;;
    *debian*|*ubuntu*|*linuxmint*|*pop*|*elementary*|*kali*|*raspbian*|*deepin*|*uos*|*kylin*|*devuan*)
      echo "deb"; return ;;
  esac
  if have_cmd apt-get || have_cmd dpkg; then
    echo "deb"
  elif have_cmd dnf || have_cmd yum || have_cmd rpm; then
    echo "rpm"
  else
    die "无法识别包管理器（需要 apt/dpkg 或 dnf/yum/rpm）"
  fi
}

# 版本比较：ver_gt <a> <b>，a 大于 b 时输出 1，否则输出 0
ver_gt() {
  python3 -c '
import sys
def key(v):
    return [int(x) for x in v.replace("-", ".").split(".") if x.isdigit()]
print(1 if key(sys.argv[1]) > key(sys.argv[2]) else 0)
' "$1" "$2"
}

# 读取已安装飞书版本：优先 manifest.json，其次 dpkg / rpm
get_installed_version() {
  local ver=""
  if [[ -f "$INSTALL_DIR/manifest.json" ]]; then
    ver=$(python3 -c 'import json,sys
print(json.load(open(sys.argv[1], encoding="utf-8")).get("appVersion", ""))' \
      "$INSTALL_DIR/manifest.json" 2>/dev/null || true)
  fi
  if [[ -z "$ver" ]] && have_cmd dpkg; then
    ver=$(dpkg -s bytedance-feishu-stable 2>/dev/null | sed -n 's/^Version: //p' | cut -d- -f1)
  fi
  if [[ -z "$ver" ]] && have_cmd rpm; then
    ver=$(rpm -q --qf '%{VERSION}' bytedance-feishu-stable 2>/dev/null || true)
  fi
  printf '%s' "$ver"
}

# 判断已安装客户端是否已完成华通化（manifest 关键字段）
is_htone_customized() {
  [[ -f "$INSTALL_DIR/manifest.json" ]] || return 1
  python3 -c 'import json,sys
d = json.load(open(sys.argv[1], encoding="utf-8"))
print(1 if d.get("appIdName") == "Feishu-htone" and d.get("channel") == "htone" else 0)' \
    "$INSTALL_DIR/manifest.json" 2>/dev/null | grep -q 1
}

# -----------------------------------------------------------------------------
# 命令：latest —— 查询各平台最新版本
# -----------------------------------------------------------------------------
cmd_latest() {
  log "查询飞书官方最新 Linux 版本（全部架构）..."
  echo "  平台ID        名称                   架构      格式  版本信息"
  local id name arch fmt item json version hash link
  for item in "${PLATFORMS[@]}"; do
    IFS=: read -r id name arch fmt <<<"$item"
    json=$(feishu_api "$id")
    version=$(api_version "$json")
    hash=$(api_hash "$json")
    print_platform_line "$id" "$name" "$arch" "$fmt" "$version" "$hash"
  done
  echo
  log "提示：mips64el 架构官方更新较慢；下载链接约 1 小时过期，请在查询后尽快下载"
}

# -----------------------------------------------------------------------------
# 命令：download —— 下载指定平台安装包（增量跳过 + md5 校验）
# -----------------------------------------------------------------------------
cmd_download() {
  local filters=("$@")
  [[ -d "$PACKAGE_DIR" ]] || mkdir -p "$PACKAGE_DIR"
  local ids=() id name arch fmt item json version hash link file local_path
  mapfile -t ids < <(resolve_platforms "${filters[@]}")

  log "开始下载 ${#ids[@]} 个平台的安装包 → $PACKAGE_DIR"
  for id in "${ids[@]}"; do
    IFS=: read -r _ name arch fmt <<<"$(printf '%s\n' "${PLATFORMS[@]}" | grep "^$id:")"
    json=$(feishu_api "$id")
    version=$(api_version "$json")
    link=$(api_download_link "$json")
    hash=$(api_hash "$json")
    file=$(api_file_name "$link")
    local_path="$PACKAGE_DIR/$file"

    if [[ -f "$local_path" ]]; then
      # 增量跳过：同版本文件已存在；若开启校验且 md5 不符则重新下载
      if [[ "${VERIFY:-1}" == "1" ]] && have_cmd md5sum; then
        if [[ "$(md5sum "$local_path" | awk '{print $1}')" == "$hash" ]]; then
          log "已存在且校验通过，跳过：$file"
          continue
        fi
        warn "已存在但 md5 不符（$file），重新下载"
      else
        log "已存在，跳过：$file（可用 --verify 校验 md5）"
        continue
      fi
    fi

    log "下载 $name（V$version）..."
    if ! download_url "$local_path.part" "$link" "$(stable_url "$link")"; then
      err "下载失败：$file（.part 已保留，重试或重跑脚本会自动断点续传）"
      continue
    fi
    mv "$local_path.part" "$local_path"

    if [[ "${VERIFY:-1}" == "1" ]] && have_cmd md5sum; then
      local got
      got=$(md5sum "$local_path" | awk '{print $1}')
      if [[ "$got" == "$hash" ]]; then
        log "下载完成并校验通过：$file"
      else
        warn "下载完成但 md5 不符（期望 $hash，实际 $got）：$file"
      fi
    else
      log "下载完成：$file"
    fi
  done
  log "全部处理完成，安装包目录：$PACKAGE_DIR"
}

# -----------------------------------------------------------------------------
# 命令：install —— 安装本地 deb/rpm 安装包
# -----------------------------------------------------------------------------
install_deb() {
  local pkg="$1"
  if have_cmd apt-get; then
    log "使用 apt 安装：$pkg"
    DEBIAN_FRONTEND=noninteractive apt-get install -y "$pkg"
  else
    dpkg -i "$pkg" || { warn "dpkg 直接安装失败，尝试修复依赖：apt-get -f install -y"; apt-get -f install -y; }
  fi
}

install_rpm() {
  local pkg="$1"
  if have_cmd dnf; then
    dnf install -y "$pkg"
  elif have_cmd yum; then
    yum install -y "$pkg"
  else
    rpm -ivh "$pkg" || die "rpm 安装失败：$pkg"
  fi
}

cmd_install() {
  need_root
  (($# > 0)) || die "用法：sudo $0 install <pkg1> [pkg2...]"
  local pkg
  for pkg in "$@"; do
    [[ -f "$pkg" ]] || die "安装包不存在：$pkg"
    case "$pkg" in
      *.deb) install_deb "$pkg" ;;
      *.rpm) install_rpm "$pkg" ;;
      *) die "不支持的安装包格式：$pkg（仅支持 .deb / .rpm）" ;;
    esac
  done
  # 安装后校验安装目录
  init_install_dir
  if [[ -x "$INSTALL_DIR/feishu" ]]; then
    log "安装成功，客户端位于：$INSTALL_DIR"
  else
    warn "未在 $INSTALL_DIR 找到可执行文件 feishu，请确认安装路径后使用 --dir 参数"
  fi
}

# -----------------------------------------------------------------------------
# 备份 / 恢复
# 备份文件清单：manifest.json、lark_settings、桌面快捷方式
# -----------------------------------------------------------------------------
BACKUP_FILES=(
  "manifest.json:manifest.json"
  "lark_settings:lark_settings"
  "bytedance-feishu.desktop:desktop"
)

backup_now() {
  local stamp dir
  stamp=$(date +%Y%m%d-%H%M%S)
  dir="$BACKUP_DIR/$stamp"
  mkdir -p "$dir"
  local rel name src
  for entry in "${BACKUP_FILES[@]}"; do
    rel="${entry%%:*}"
    name="${entry##*:}"
    src="$INSTALL_DIR/$rel"
    [[ "$name" == "desktop" ]] && src="$DESKTOP_FILE"
    if [[ -f "$src" ]]; then
      cp -a "$src" "$dir/$name" 2>/dev/null || true
    fi
  done
  # 图标资源（若之前已被脚本安装过则一并备份，便于完整恢复）
  if [[ -f "$INSTALL_DIR/htone.png" ]]; then
    cp -a "$INSTALL_DIR/htone.png" "$dir/htone.png" 2>/dev/null || true
  fi
  # 安装目录内的 product_logo_*.png（图标定制会替换它们，先备份原件）
  local logo
  for logo in "$INSTALL_DIR"/product_logo_*.png; do
    [[ -f "$logo" ]] && cp -a "$logo" "$dir/$(basename "$logo")" 2>/dev/null || true
  done
  log "配置备份完成：$dir"
  # 清理旧备份，最多保留 MAX_BACKUPS 份
  local keep
  keep=$(ls -1d "$BACKUP_DIR"/*/ 2>/dev/null | sort -r | tail -n +$((MAX_BACKUPS + 1)))
  if [[ -n "$keep" ]]; then
    warn "清理过期备份：$(echo "$keep" | wc -l) 份"
    rm -rf $keep
  fi
}

latest_backup() {
  ls -1d "$BACKUP_DIR"/*/ 2>/dev/null | sort | tail -n 1
}

restore_from_backup() {
  local backup="$1"
  [[ -n "$backup" && -d "$backup" ]] || die "没有可用的备份，无法恢复"
  log "从备份恢复：$backup"
  local rel name src
  for entry in "${BACKUP_FILES[@]}"; do
    rel="${entry%%:*}"
    name="${entry##*:}"
    src="$INSTALL_DIR/$rel"
    [[ "$name" == "desktop" ]] && src="$DESKTOP_FILE"
    if [[ -f "$backup/$name" && -f "$src" ]]; then
      cp -a "$backup/$name" "$src"
      log "  已恢复：$src"
    fi
  done
  # 移除自定义图标（htone.png / htone.ico 均为脚本生成的产物，无条件清理）
  rm -f "$INSTALL_DIR/htone.png" "$INSTALL_DIR/htone.ico"
  log "  已移除自定义图标：$INSTALL_DIR/htone.png"
  # 恢复被替换的 product_logo_*.png 原件
  local logo
  for logo in "$backup"/product_logo_*.png; do
    if [[ -f "$logo" ]]; then
      cp -a "$logo" "$INSTALL_DIR/$(basename "$logo")"
      log "  已恢复：$(basename "$logo")"
    fi
  done
  log "恢复完成，请重启飞书客户端生效"
}

# -----------------------------------------------------------------------------
# 安装目录解析：优先 --dir 覆盖，其次原生目录，再次 Flatpak 目录
# 所有需要访问安装目录的命令（apply/backup/restore/cleanup/install）应先调用
# -----------------------------------------------------------------------------
init_install_dir() {
  if [[ -n "${DIR_OVERRIDE:-}" ]]; then
    INSTALL_DIR="$DIR_OVERRIDE"
  elif [[ ! -d "$INSTALL_DIR" && -d "$FLATPAK_FEISHU" ]]; then
    warn "未找到 $INSTALL_DIR，检测到 Flatpak 安装，将使用：$FLATPAK_FEISHU"
    INSTALL_DIR="$FLATPAK_FEISHU"
    DESKTOP_FILE="$HOME/.local/share/flatpak/exports/share/applications/com.bytedance.Feishu.desktop"
  fi
  [[ -d "$INSTALL_DIR" ]] || die "未找到飞书安装目录（$INSTALL_DIR），请先安装飞书客户端，或用 --dir 指定"
}

# -----------------------------------------------------------------------------
# 命令：apply —— 华通化定制
# -----------------------------------------------------------------------------
# 使用 python3 修改 manifest.json 字段
patch_manifest() {
  local path="$1"
  python3 - "$path" <<'PYEOF'
import json, sys
path = sys.argv[1]
with open(path, encoding='utf-8') as f:
    d = json.load(f)
d['channel'] = 'htone'
d['appIdName'] = 'Feishu-htone'
d['isKA'] = True
d['userDataPath'] = 'LarkShell-ka-htone'
d['oldDataDirectory'] = 'Lark-ka-htone'
d['geo'] = 'cn'
with open(path, 'w', encoding='utf-8') as f:
    json.dump(d, f, ensure_ascii=False, separators=(',', ':'))
print('manifest.json 已更新')
PYEOF
}

# 使用 python3 在 lark_settings 域名白名单中新增 htone 域名
patch_lark_settings() {
  local path="$1" d1="$2" d2="$3"
  python3 - "$path" "$d1" "$d2" <<'PYEOF'
import json, sys
path, d1, d2 = sys.argv[1], sys.argv[2], sys.argv[3]
with open(path, encoding='utf-8') as f:
    d = json.load(f)
wl = d.get('lark_security_sdk_config', {}).get('domain_config', {}).get('path_allow_list')
added = []
if isinstance(wl, dict):
    for host in (d1, d2):
        if host not in wl:
            wl[host] = ['/']
            added.append(host)
with open(path, 'w', encoding='utf-8') as f:
    json.dump(d, f, ensure_ascii=False, separators=(',', ':'))
print('lark_settings 白名单新增:', ','.join(added) if added else '(已存在)')
PYEOF
}

# 修改桌面快捷方式（品牌名 + 图标）
patch_desktop() {
  local file="$1"
  [[ -f "$file" ]] || return 0
  # 仅修改品牌字段，保留 Exec / MimeType 等关键内容
  # 注意：sed 使用 | 作分隔符，避免图标绝对路径中的 / 干扰
  sed -i \
    -e "s|^Name=.*|Name=${BRAND_NAME}|" \
    -e "s|^Name\[zh_CN\]=.*|Name[zh_CN]=${BRAND_NAME_ZH}|" \
    -e "s|^GenericName=.*|GenericName=${BRAND_NAME}|" \
    -e "s|^GenericName\[zh_CN\]=.*|GenericName[zh_CN]=${BRAND_NAME_ZH}|" \
    -e "s|^Icon=.*|Icon=${INSTALL_DIR}/htone.png|" \
    "$file"
  log "桌面快捷方式已更新：$file"
}

# -----------------------------------------------------------------------------
# 图标处理能力层：ImageMagick(convert) 或 python3-PIL 二选一
# 两者皆无时 install_icon_tool 自动安装依赖（imagemagick，失败降级 python3-pil）
# -----------------------------------------------------------------------------
have_icon_tool() {
  # 功能性检测：convert 需能正常运行（避免损坏的 ImageMagick 被误判为可用）
  if have_cmd convert && convert -version >/dev/null 2>&1; then
    return 0
  fi
  have_cmd python3 && python3 -c 'import PIL' 2>/dev/null && return 0
  return 1
}

install_icon_tool() {
  have_icon_tool && return 0
  warn "未检测到图标处理工具（ImageMagick / python3-PIL），自动安装依赖..."
  local ok=1
  if have_cmd apt-get; then
    DEBIAN_FRONTEND=noninteractive apt-get install -y imagemagick >/dev/null 2>&1 \
      || DEBIAN_FRONTEND=noninteractive apt-get install -y python3-pil >/dev/null 2>&1 || ok=0
  elif have_cmd dnf; then
    dnf install -y ImageMagick >/dev/null 2>&1 || dnf install -y python3-pillow >/dev/null 2>&1 || ok=0
  elif have_cmd yum; then
    yum install -y ImageMagick >/dev/null 2>&1 || yum install -y python3-pillow >/dev/null 2>&1 || ok=0
  else
    warn "未找到 apt/dnf/yum，无法自动安装依赖"
    ok=0
  fi
  have_icon_tool
}

# PNG 缩放：convert 或 PIL 任一实现
icon_resize() {
  local src="$1" size="$2" out="$3"
  if have_cmd convert; then
    convert "$src" -resize "${size}x${size}" "$out"
  else
    python3 - "$src" "$size" "$out" <<'PYEOF'
import sys
from PIL import Image
src, size, out = sys.argv[1], int(sys.argv[2]), sys.argv[3]
try:
    resample = Image.LANCZOS
except AttributeError:
    resample = Image.ANTIALIAS
Image.open(src).convert('RGBA').resize((size, size), resample).save(out)
PYEOF
  fi
}

# 生成多尺寸 .ico
icon_make_ico() {
  local src="$1" out="$2"
  if have_cmd convert; then
    convert "$src" -define icon:auto-resize=256,128,64,48,32,16 "$out"
  else
    python3 - "$src" "$out" <<'PYEOF'
import sys
from PIL import Image
src, out = sys.argv[1], sys.argv[2]
Image.open(src).convert('RGBA').save(out, format='ICO',
    sizes=[(256,256),(128,128),(64,64),(48,48),(32,32),(16,16)])
PYEOF
  fi
}

# 华通图标安装（Icon/ 目录有资源时执行，否则跳过）
# 替换安装目录内的 product_logo_*.png（窗口/任务栏/托盘实际使用的 logo）
install_htone_icons() {
  local app_icon="$ICON_DIR/app_icon.png"
  [[ -f "$app_icon" ]] || { warn "Icon/app_icon.png 不存在，跳过图标定制（不影响核心配置）"; return 0; }
  [[ -d "$INSTALL_DIR" ]] || return 0

  # 1. 拷贝 PNG 图标到安装目录，作为桌面快捷方式引用
  cp -a "$app_icon" "$INSTALL_DIR/htone.png"
  log "已安装应用图标：$INSTALL_DIR/htone.png"

  # 2. 图标处理能力：缺失时自动安装依赖；仍不可用则优雅降级（仅保留 htone.png）
  if ! have_icon_tool; then
    if ! install_icon_tool; then
      warn "图标处理工具安装失败，跳过 product_logo 替换，仅安装 htone.png（可手动安装 imagemagick 或 python3-pil 后重跑 apply）"
      return 0
    fi
    log "图标处理依赖就绪：$(have_cmd convert && echo ImageMagick || echo python3-PIL)"
  fi

  # 3. 替换安装目录内的 product_logo_*.png（仅替换已存在的尺寸）
  local size size_list notice_src tool_name
  tool_name=$(have_cmd convert && echo ImageMagick || echo python3-PIL)
  log "使用 $tool_name 处理图标..."
  size_list=$(ls -1 "$INSTALL_DIR"/product_logo_*.png 2>/dev/null | grep -oE '[0-9]+' | sort -u) || true
  for size in $size_list; do
    if icon_resize "$app_icon" "$size" "$INSTALL_DIR/product_logo_${size}.png" 2>/dev/null; then
      log "  已替换应用 logo：product_logo_${size}.png"
    fi
  done
  # 4. 托盘通知 logo（优先使用 tray_notice.png，缺失则用 app_icon）
  notice_src="$ICON_DIR/tray_notice.png"
  [[ -f "$notice_src" ]] || notice_src="$app_icon"
  [[ -f "$INSTALL_DIR/product_logo_32_notice.png" ]] && \
    icon_resize "$notice_src" 32 "$INSTALL_DIR/product_logo_32_notice.png" 2>/dev/null \
    && log "  已替换托盘通知 logo：product_logo_32_notice.png"
  # 5. 生成多尺寸 .ico
  if icon_make_ico "$app_icon" "$INSTALL_DIR/htone.ico" 2>/dev/null; then
    log "已生成图标：$INSTALL_DIR/htone.ico"
  else
    warn "生成 .ico 失败，跳过（不影响使用）"
  fi
}

cmd_apply() {
  need_root
  init_install_dir

  local manifest="$INSTALL_DIR/manifest.json"
  local settings="$INSTALL_DIR/lark_settings"
  [[ -f "$manifest" ]]   || die "未找到 $manifest，请确认飞书版本 ≥ 7.60 且安装完整"
  [[ -f "$settings" ]]   || warn "未找到 $settings（旧版本飞书可能没有该文件），将跳过白名单配置"

  log "开始华通化定制：$INSTALL_DIR"
  backup_now

  # 1. manifest.json
  patch_manifest "$manifest"
  log "manifest.json 已华通化（channel/htone, appIdName/Feishu-htone, isKA, userDataPath, oldDataDirectory, geo）"

  # 2. lark_settings 域名白名单
  if [[ -f "$settings" ]]; then
    patch_lark_settings "$settings" "${HTONE_DOMAINS[0]}" "${HTONE_DOMAINS[1]}"
    log "域名白名单已新增：${HTONE_DOMAINS[*]}"
  fi

  # 3. 桌面快捷方式
  patch_desktop "$DESKTOP_FILE"

  # 4. 图标
  install_htone_icons

  # 5. 恢复验证
  verify_apply "$manifest" "$settings"

  log "华通化完成！请重启飞书客户端（建议先退出再重新打开）"
  log "如需恢复原版飞书配置：sudo $0 restore"
}

# 应用后校验配置一致性
verify_apply() {
  local manifest="$1" settings="$2"
  local ok=1

  if python3 - "$manifest" <<'PYEOF' 2>/dev/null; then
import json, sys
d = json.load(open(sys.argv[1], encoding='utf-8'))
assert d.get('channel') == 'htone', 'channel 未生效'
assert d.get('appIdName') == 'Feishu-htone', 'appIdName 未生效'
assert d.get('isKA') is True, 'isKA 未生效'
assert d.get('geo') == 'cn', 'geo 未生效'
PYEOF
    log "  ✓ manifest.json 校验通过"
  else
    err "  ✗ manifest.json 校验失败！请检查配置"
    ok=0
  fi

  if [[ -f "$settings" ]] && python3 - "$settings" "${HTONE_DOMAINS[0]}" "${HTONE_DOMAINS[1]}" <<'PYEOF' 2>/dev/null; then
import json, sys
d = json.load(open(sys.argv[1], encoding='utf-8'))
wl = d.get('lark_security_sdk_config', {}).get('domain_config', {}).get('path_allow_list', {})
assert isinstance(wl, dict) and sys.argv[2] in wl and sys.argv[3] in wl, '白名单未生效'
PYEOF
    log "  ✓ lark_settings 白名单校验通过"
  else
    [[ -f "$settings" ]] && { err "  ✗ lark_settings 校验失败！请检查配置"; ok=0; }
  fi

  [[ "$ok" == "1" ]] || die "华通化校验未通过，可通过 sudo $0 restore 恢复"
}

# -----------------------------------------------------------------------------
# 命令：status —— 查看当前配置状态
# -----------------------------------------------------------------------------
cmd_status() {
  local dir="${DIR_OVERRIDE:-$INSTALL_DIR}"
  if [[ ! -d "$dir" ]]; then
    warn "未找到飞书安装目录：$dir（可先运行 sudo $0 install 或 --dir 指定）"
    return 0
  fi
  echo "=== 安装目录：$dir ==="
  local manifest="$dir/manifest.json"
  local settings="$dir/lark_settings"
  [[ -f "$manifest" ]] || { warn "未找到 manifest.json：$manifest"; return 0; }

  python3 - "$manifest" "$settings" "$DESKTOP_FILE" <<'PYEOF'
import json, os, sys
manifest, settings, desktop = sys.argv[1], sys.argv[2], sys.argv[3]
d = json.load(open(manifest, encoding='utf-8'))
checks = [
    ("channel = htone",        d.get('channel') == 'htone'),
    ("appIdName = Feishu-htone", d.get('appIdName') == 'Feishu-htone'),
    ("isKA = true",            d.get('isKA') is True),
    ("userDataPath = LarkShell-ka-htone", d.get('userDataPath') == 'LarkShell-ka-htone'),
    ("oldDataDirectory = Lark-ka-htone", d.get('oldDataDirectory') == 'Lark-ka-htone'),
    ("geo = cn",               d.get('geo') == 'cn'),
]
domain_ok = False
if os.path.isfile(settings):
    s = json.load(open(settings, encoding='utf-8'))
    wl = s.get('lark_security_sdk_config', {}).get('domain_config', {}).get('path_allow_list', {})
    domain_ok = isinstance(wl, dict) and 'htone.feishu.cn' in wl and 'htone.feishu-pre.cn' in wl
checks.append(("白名单 htone.feishu.cn / htone.feishu-pre.cn", domain_ok))

desktop_ok = False
if os.path.isfile(desktop):
    desktop_ok = any('Name[zh_CN]=华通' in l or 'Name=HTone' in l for l in open(desktop, encoding='utf-8', errors='ignore'))
checks.append(("桌面快捷方式名称 = 华通/HTone", desktop_ok))

icon_ok = os.path.isfile(os.path.join(os.path.dirname(manifest), 'htone.png'))
checks.append(("自定义图标 htone.png", icon_ok))

for label, ok in checks:
    print(f"  [{'✓' if ok else '✗'}] {label}")
done = all(ok for _, ok in checks)
print()
print("结论：", "已完全华通化" if done else "尚未完全华通化（可执行 sudo feishu2htone.sh apply）")
PYEOF
}

# -----------------------------------------------------------------------------
# 命令：backup / restore / cleanup
# -----------------------------------------------------------------------------
cmd_backup() {
  need_root
  init_install_dir
  backup_now
  log "备份完成：$BACKUP_DIR"
}

cmd_restore() {
  need_root
  init_install_dir
  local backup="${BACKUP_OVERRIDE:-$(latest_backup)}"
  restore_from_backup "$backup"
}

cmd_cleanup() {
  need_root
  cmd_restore
  if [[ -d "$BACKUP_DIR" ]]; then
    rm -rf "$BACKUP_DIR"
    log "已清理备份目录：$BACKUP_DIR"
  fi
  log "清理完成，飞书已恢复为原始配置"
}

# -----------------------------------------------------------------------------
# 命令：deploy —— 一体化全流程：查询 → 下载 → 安装 → 华通化
# -----------------------------------------------------------------------------
cmd_deploy() {
  local filters=("$@")
  # 无参数：自动检测本机架构与包管理器，只下载并安装对应版本
  if ((${#filters[@]} == 0)); then
    local arch fmt
    arch=$(detect_arch)
    fmt=$(detect_fmt)
    log "自动检测：架构=${arch}，包格式=${fmt}${DISTRO_NAME:+"（发行版：$DISTRO_NAME）"}"
    log "仅处理本机对应版本（如需全部平台，请使用：sudo $0 deploy all）"
    filters=("$arch" "$fmt")
  fi

  # 单平台场景：更新检测 —— 已安装且已是最新版本则跳过后续替换操作
  local ids=()
  mapfile -t ids < <(resolve_platforms "${filters[@]}")
  if ((${#ids[@]} == 1)); then
    local installed
    installed=$(get_installed_version)
    if [[ -n "$installed" ]]; then
      local json latest
      json=$(feishu_api "${ids[0]}")
      latest=$(api_version "$json")
      if [[ "$(ver_gt "$latest" "$installed")" != "1" ]]; then
        if is_htone_customized; then
          log "已安装版本 $installed 已是最新（$latest）且已完成华通化，无需任何操作"
          return 0
        fi
        log "已安装版本 $installed 已是最新（$latest），但尚未华通化，仅补执行华通化..."
        cmd_apply
        log "deploy 全流程完成！"
        return 0
      fi
      log "已安装版本 $installed，官方最新 $latest，将执行升级安装"
    else
      log "未检测到已安装的飞书，将执行全新安装"
    fi
  fi

  cmd_latest
  echo
  cmd_download "${filters[@]}"
  echo
  # 自动安装下载好的包
  need_root
  local ids=() id item file
  mapfile -t ids < <(resolve_platforms "${filters[@]}")
  local pkgs=()
  for id in "${ids[@]}"; do
    item=$(printf '%s\n' "${PLATFORMS[@]}" | grep "^$id:")
    local pkg fmt name file_arch
    IFS=: read -r _ name _ fmt <<<"$item"
    # 官方包文件名使用架构短名（平台名 Linux-x64-deb → x64），
    # 与下载文件名 Feishu-linux_x64-*.deb 保持一致，不能用平台字段的 x86_64
    file_arch=$(printf '%s' "$name" | cut -d- -f2)
    pkg=$(ls -1t "$PACKAGE_DIR"/Feishu-*"$file_arch"*."$fmt" 2>/dev/null | head -n 1 || true)
    [[ -n "$pkg" && -f "$pkg" ]] && pkgs+=("$pkg")
  done
  if ((${#pkgs[@]} > 0)); then
    log "自动安装 ${#pkgs[@]} 个安装包..."
    local p
    for p in "${pkgs[@]}"; do
      case "$p" in
        *.deb) install_deb "$p" ;;
        *.rpm) install_rpm "$p" ;;
      esac
    done
  else
    warn "没有找到可安装的安装包，跳过安装（可手动执行 sudo $0 install <pkg>）"
  fi
  echo
  cmd_apply
  log "deploy 全流程完成！"
}

# -----------------------------------------------------------------------------
# 命令：update —— 检查并更新飞书到最新版本（升级后自动重新华通化）
# 注意：升级安装会覆盖 manifest.json / lark_settings / 桌面快捷方式，
#       因此升级完成后必须重新执行 apply
# -----------------------------------------------------------------------------
cmd_update() {
  need_root
  init_install_dir
  local arch fmt
  arch=$(detect_arch)
  fmt=$(detect_fmt)
  log "检测：架构=${arch}，包格式=${fmt}${DISTRO_NAME:+"（发行版：$DISTRO_NAME）"}"

  # 已安装版本
  local installed
  installed=$(get_installed_version)
  [[ -n "$installed" ]] || die "未检测到已安装的飞书（可先执行 sudo $0 deploy 安装）"

  # 最新版本
  local ids id json latest
  mapfile -t ids < <(resolve_platforms "$arch" "$fmt")
  id="${ids[0]:-}"
  [[ -n "$id" ]] || die "平台解析失败：$arch + $fmt"
  json=$(feishu_api "$id")
  latest=$(api_version "$json")

  log "已安装版本：$installed ｜ 最新版本：$latest"
  if [[ "$(ver_gt "$latest" "$installed")" != "1" ]]; then
    log "已是最新版本，无需更新"
    return 0
  fi

  log "发现新版本 $latest，下载更新包..."
  cmd_download "$arch" "$fmt"
  echo

  # 匹配并升级安装新包
  local item name file_arch pkg
  item=$(printf '%s\n' "${PLATFORMS[@]}" | grep "^$id:")
  IFS=: read -r _ name _ fmt <<<"$item"
  file_arch=$(printf '%s' "$name" | cut -d- -f2)
  pkg=$(ls -1t "$PACKAGE_DIR"/Feishu-*"$file_arch"*."$fmt" 2>/dev/null | head -n 1 || true)
  [[ -n "$pkg" && -f "$pkg" ]] || die "未找到新版本安装包：$pkg"
  log "升级安装：$pkg"
  case "$pkg" in
    *.deb) install_deb "$pkg" ;;
    *.rpm) install_rpm "$pkg" ;;
  esac
  echo

  # 升级会覆盖华通化配置，重新应用
  log "升级完成，重新应用华通化配置..."
  cmd_apply

  local newver
  newver=$(get_installed_version)
  log "更新完成！当前版本：${newver:-$latest}"
}

# -----------------------------------------------------------------------------
# 主入口
# -----------------------------------------------------------------------------
usage() {
  cat <<'EOF'
用法：feishu2htone.sh <命令> [选项]
（无参数时默认执行 deploy 一键部署）

命令：
  deploy [平台过滤]    一键全流程（需 sudo）：自动检测本机架构与包管理器 → 下载对应版本 → 安装 → 华通化；已安装且已是最新版本则自动跳过
  latest               查询飞书官方最新 Linux 版本（全部架构）
  download [平台过滤]  下载安装包到 packages/（增量跳过 + md5 校验）
  install <pkg...>     安装本地 .deb / .rpm 安装包（需 sudo）
  apply                华通化定制已安装的客户端（需 sudo）
  status               查看当前华通化状态
  backup               备份当前配置（需 sudo）
  restore              从备份恢复原始飞书配置（需 sudo）
  cleanup              恢复配置 + 清理备份（需 sudo）
  update               检查并更新飞书到最新版本（升级后自动重新华通化，需 sudo）

平台过滤（download / deploy）：all | x64 | arm64 | mips64el | deb | rpm
  不指定时：deploy 自动检测本机架构与包管理器；download 默认全部
  多个条件取交集，例如 "x64 deb" 仅匹配 x86_64 的 deb 包

选项：
  --dir <路径>     指定飞书安装目录（默认 /opt/bytedance/feishu）
  --backup <路径>  指定恢复用的备份目录
  --no-verify      下载时跳过 md5 校验

示例：
  sudo ./feishu2htone.sh deploy              # 自动检测本机架构/包管理器，下载安装并华通化
  sudo ./feishu2htone.sh deploy all          # 全部 6 个平台：下载 + 安装 + 华通化
  sudo ./feishu2htone.sh deploy arm64 deb    # 仅 arm64 的 deb
  ./feishu2htone.sh latest                   # 只看最新版本
  ./feishu2htone.sh download x64             # 只下载 x64（deb + rpm）
  sudo ./feishu2htone.sh apply --dir /opt/custom/feishu
  sudo ./feishu2htone.sh restore
EOF
}

main() {
  local cmd="${1:-}" 
  shift || true
  local args=()
  while (($# > 0)); do
    case "$1" in
      --dir) DIR_OVERRIDE="$2"; shift 2 ;;
      --backup) BACKUP_OVERRIDE="$2"; shift 2 ;;
      --no-verify) VERIFY=0; shift ;;
      -h|--help) usage; exit 0 ;;
      *) args+=("$1"); shift ;;
    esac
  done

  case "$cmd" in
    latest)   cmd_latest ;;
    download) cmd_download "${args[@]}" ;;
    install)  cmd_install "${args[@]}" ;;
    apply)    cmd_apply ;;
    status)   cmd_status ;;
    backup)   cmd_backup ;;
    restore)  cmd_restore ;;
    cleanup)  cmd_cleanup ;;
    update)   cmd_update ;;
    deploy)   cmd_deploy "${args[@]}" ;;
    "")       cmd_deploy ;;     # 无参数默认执行一键部署（最短一键命令可用）
    help|-h|--help) usage ;;
    *)        err "未知命令：$cmd"; usage; exit 1 ;;
  esac
}

# 仅在被直接执行时运行主入口（source 方式加载时用于测试内部函数；
# 网络管道模式 BASH_SOURCE[0] 为空也视为直接执行）
if [[ -z "${BASH_SOURCE[0]:-}" || "${BASH_SOURCE[0]:-}" == "$0" ]]; then
  main "$@"
fi
