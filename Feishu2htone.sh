#!/bin/bash
# ==============================================================================
# Linux 飞书（Feishu）→ 华通（HTone）配置适配脚本
# ==============================================================================
# 功能：
#   1. backup  - 备份当前配置文件
#   2. apply   - 应用 HTone 配置（默认操作）
#   3. restore - 从备份恢复原始配置
#   4. cleanup - 卸载清理（恢复配置 + 删除备份 + 清理残留文件）
#   5. status  - 查看当前配置状态
# ==============================================================================
# 安装目录：/opt/bytedance/feishu/
# 适用版本：bytedance-feishu-stable (Linux x86_64)
# ==============================================================================

set -euo pipefail

# ---- 全局变量（由 detect_all_installations 填充） ----
INSTALL_DIR=""
MANIFEST=""
LARK_SETTINGS=""
BACKUP_DIR=""
INSTALL_TYPE=""

# 多实例检测结果
DETECT_DIRS=()
DETECT_MANIFESTS=()
DETECT_SETTINGS=()
DETECT_TYPES=()

TIMESTAMP=$(date +%Y%m%d_%H%M%S)

# ---- 检测是否通过管道运行（curl | bash / wget -O - | bash） ----
if [[ -t 0 ]]; then
    # 交互式终端 → 本地脚本文件
    SCRIPT_PATH="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"
    IS_PIPED=false
else
    # stdin 来自管道 → 网络运行
    IS_PIPED=true
    # 远程脚本基地址（用于下载图标等附属资源）
    REMOTE_BASE="https://mmt.atour.life/script"
    SCRIPT_PATH="bash"
fi

# ---- 图标目录（网络运行时尝试下载，否则使用本地路径） ----
DESKTOP_FILE="/usr/share/applications/bytedance-feishu.desktop"
ICON_DIR="${TMPDIR:-/tmp}/Feishu2htone_icons_$$"

# 获取图标目录（网络运行时从远程下载）
ensure_icon_dir() {
    if [[ -d "$ICON_DIR" ]] && [[ -f "$ICON_DIR/app_icon.png" ]]; then
        return 0
    fi
    mkdir -p "$ICON_DIR"

    local local_icon_dir
    local_icon_dir="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" 2>/dev/null && pwd)/Icon"

    # 1. 先尝试同目录下的 Icon/（本地克隆场景）
    if [[ -f "$local_icon_dir/app_icon.png" ]]; then
        ICON_DIR="$local_icon_dir"
        return 0
    fi

    # 2. 网络运行时从远程服务器下载图标
    if $IS_PIPED; then
        info "检测到网络运行模式，正在下载图标资源..."
        local ok=true
        for icon in app_icon.png tray.png tray_notice.png; do
            if curl -fsSLo "$ICON_DIR/$icon" "$REMOTE_BASE/Icon/$icon" 2>/dev/null; then
                dim "  已下载: $icon"
            else
                ok=false
                break
            fi
        done
        if $ok; then
            return 0
        fi
        warn "图标下载失败，将跳过图标替换"
    fi

    # 3. 回退：尝试当前工作目录
    if [[ -f "./Icon/app_icon.png" ]]; then
        ICON_DIR="./Icon"
        return 0
    fi

    return 0  # 虽失败但不阻止脚本继续（图标步骤容错）
}

# ---- 颜色输出 ----
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
WHITE='\033[1;37m'
DIM='\033[2m'
NC='\033[0m'

info()  { echo -e "${GREEN}[INFO]${NC}  $1"; }
warn()  { echo -e "${YELLOW}[WARN]${NC}  $1"; }
error() { echo -e "${RED}[ERROR]${NC} $1"; }
step()  { echo -e "${BLUE}[STEP]${NC}  $1"; }
green() { echo -e "${GREEN}$1${NC}"; }
dim()   { echo -e "${DIM}$1${NC}"; }

# ---- 终端宽度 ----
H='-'
term_cols() {
    local cols
    cols=$(tput cols 2>/dev/null || echo 80)
    [[ $cols -gt 120 ]] && cols=120
    [[ $cols -lt 40 ]] && cols=40
    echo $cols
}

hr() {
    local ch="${1:-$H}"
    local n; n=$(term_cols)
    printf '%*s' "$n" '' | tr ' ' "$ch"
}

# ---- 将时间戳 YYYYMMDD_HHMMSS 格式化为可读日期 ----
format_timestamp() {
    local ts="$1"
    if [[ ! "$ts" =~ ^([0-9]{4})([0-9]{2})([0-9]{2})_([0-9]{2})([0-9]{2})([0-9]{2})$ ]]; then
        echo "$ts"
        return
    fi
    local Y="${BASH_REMATCH[1]}"
    local M="${BASH_REMATCH[2]}"
    local D="${BASH_REMATCH[3]}"
    local h="${BASH_REMATCH[4]}"
    local m="${BASH_REMATCH[5]}"
    local s="${BASH_REMATCH[6]}"
    # 去掉月份和日期的前导零
    M=$((10#$M))
    D=$((10#$D))
    printf "%d/%d/%d %s:%s:%s" "$Y" "$M" "$D" "$h" "$m" "$s"
}

# ---- 打印两列键值表 ----
print_kv() {
    local indent="${1:-4}"; shift
    local keyw="$1"; shift
    while [[ $# -ge 2 ]]; do
        printf "%${indent}s%-${keyw}s %s\n" '' "$1" "$2"
        shift 2
    done
}

# ---- 打印域名列 ----
print_domains_cols() {
    local indent="${1:-4}"
    local -n _list=$2
    local count="${#_list[@]}"
    [[ $count -eq 0 ]] && { echo -e "$(printf '%*s' "$indent" '')${DIM}（无白名单或配置缺失）${NC}"; return; }

    local cols term_w col_w
    term_w=$(term_cols)
    col_w=0
    for d in "${_list[@]}"; do
        [[ ${#d} -gt $col_w ]] && col_w=${#d}
    done
    col_w=$((col_w + 6))  # 编号 + 间距
    cols=$(( (term_w - indent) / col_w ))
    [[ $cols -lt 1 ]] && cols=1

    local i=0
    while [[ $i -lt $count ]]; do
        local line=""
        local end=$(( i + cols ))
        [[ $end -gt $count ]] && end=$count
        for ((j = i; j < end; j++)); do
            local num; num=$(printf "%2d" $((j + 1)))
            line+="${DIM}${num}${NC} ${_list[$j]}$(printf '%*s' $((col_w - ${#_list[$j]} - 4)) '')"
        done
        echo -e "$(printf '%*s' "$indent" '')$line"
        i=$((i + cols))
    done
}

# ==============================================================================
# 飞书安装目录自动检测（收集全部实例）
# ==============================================================================
# 支持：
#   - 原生 deb/rpm 安装（已知路径）
#   - Flatpak 安装
#   - find 搜索兜底
# 结果存入全局 DETECT_DIRS / DETECT_MANIFESTS / DETECT_SETTINGS / DETECT_TYPES
# ==============================================================================
detect_all_installations() {
    DETECT_DIRS=()
    DETECT_MANIFESTS=()
    DETECT_SETTINGS=()
    DETECT_TYPES=()

    # ═══ 1. 原生安装已知路径 ═══
    local -a native_dirs=(
        /opt/bytedance/feishu
        /usr/lib/bytedance/feishu
        /usr/share/bytedance/feishu
        /opt/feishu
        /opt/Feishu
        /opt/bytedance/lark
    )
    for d in "${native_dirs[@]}"; do
        if [[ -f "$d/manifest.json" ]]; then
            DETECT_DIRS+=("$d")
            DETECT_MANIFESTS+=("$d/manifest.json")
            DETECT_SETTINGS+=("$(find_settings_file "$d" || true)")
            DETECT_TYPES+=("native")
        fi
    done

    # ═══ 2. Flatpak 安装 ═══
    # 动态扫描 flatpak 根目录，不再硬编码应用 ID
    # 通过直接 lark_settings 反推 manifest 目录，避免 find_manifest_json
    # 找到错误的 flatpak 包装层 manifest.json
    local -a flatpak_roots=(
        /var/lib/flatpak/app
        "$HOME/.local/share/flatpak/app"
    )
    for root in "${flatpak_roots[@]}"; do
        [[ -d "$root" ]] || continue
        local entry
        for entry in "$root"/*; do
            [[ -d "$entry" ]] || continue
            local app_id; app_id=$(basename "$entry")
            # 只处理飞书/ Lark 相关的应用 ID（不区分大小写）
            if ! (echo "$app_id" | grep -qi 'feishu\|lark'); then
                continue
            fi

            # current/active/files 可能是符号链接，用 realpath 展开
            local base
            base=$(realpath "$entry/current/active/files" 2>/dev/null || true)
            [[ -n "$base" && -d "$base" ]] || continue

            # 直接找 lark_settings（flatpak 实际在 extra/*/ 子目录下）
            local lark_found
            lark_found=$(find "$base" -name 'lark_settings' -type f 2>/dev/null | head -1 || true)
            if [[ -z "$lark_found" ]]; then continue; fi

            local dir; dir=$(dirname "$lark_found")
            local mf="$dir/manifest.json"
            [[ -f "$mf" ]] || continue

            # 按 manifest 路径去重
            local dup=0
            for existing in "${DETECT_MANIFESTS[@]}"; do
                [[ "$existing" == "$mf" ]] && { dup=1; break; }
            done
            [[ $dup -eq 1 ]] && continue

            DETECT_DIRS+=("$dir")
            DETECT_MANIFESTS+=("$mf")
            DETECT_SETTINGS+=("$lark_found")
            DETECT_TYPES+=("flatpak")
        done
    done

    # ═══ 3. 仅在未找到任何安装时，采用广泛 find 搜索兜底 ═══
    if [[ ${#DETECT_DIRS[@]} -eq 0 ]]; then
        local -a search_dirs=(/opt /usr/lib /usr/share)
        for sd in "${search_dirs[@]}"; do
            [[ -d "$sd" ]] || continue
            local mf
            mf=$(find_manifest_json "$sd" 2>/dev/null || true)
            if [[ -n "$mf" ]]; then
                local dir; dir=$(dirname "$mf")
                local settings; settings=$(find_settings_file "$dir" || true)
                DETECT_DIRS+=("$dir")
                DETECT_MANIFESTS+=("$mf")
                DETECT_SETTINGS+=("$settings")
                DETECT_TYPES+=("search")
                break
            fi
        done
    fi
}

# ---- 选择一个安装实例（交互式或自动） ----
# 结果写入 INSTALL_DIR / MANIFEST / LARK_SETTINGS / INSTALL_TYPE / BACKUP_DIR
select_installation() {
    local count="${#DETECT_DIRS[@]}"

    if [[ $count -eq 0 ]]; then
        return 1
    fi

    if [[ $count -eq 1 ]]; then
        INSTALL_DIR="${DETECT_DIRS[0]}"
        MANIFEST="${DETECT_MANIFESTS[0]}"
        LARK_SETTINGS="${DETECT_SETTINGS[0]}"
        INSTALL_TYPE="${DETECT_TYPES[0]}"
        BACKUP_DIR="${INSTALL_DIR}/backups"
        return 0
    fi

    # 多个安装 → 交互选择
    echo ""
    echo -e "  ${YELLOW}检测到多个飞书安装，请选择要操作的目标：${NC}"
    echo ""
    local i
    for ((i = 0; i < count; i++)); do
        local type_label="${DETECT_TYPES[$i]}"
        case "$type_label" in
            native)  type_label="原生安装" ;;
            flatpak) type_label="Flatpak 安装" ;;
            search)  type_label="其他" ;;
        esac
        printf "  ${CYAN}[%d]${NC}  %s  ${DIM}%s${NC}\n" $((i+1)) "$type_label" "${DETECT_DIRS[$i]}"
    done
    echo ""
    local sel
    read -p "  请输入编号 (1-${count}): " sel
    local idx=$((sel - 1))
    if [[ $idx -ge 0 && $idx -lt $count ]]; then
        INSTALL_DIR="${DETECT_DIRS[$idx]}"
        MANIFEST="${DETECT_MANIFESTS[$idx]}"
        LARK_SETTINGS="${DETECT_SETTINGS[$idx]}"
        INSTALL_TYPE="${DETECT_TYPES[$idx]}"
        BACKUP_DIR="${INSTALL_DIR}/backups"
        return 0
    else
        echo -e "  ${RED}无效选择，请输入 1-${count}。${NC}"
        select_installation  # 重试
        return $?
    fi
}

# ---- 用 find 递归搜索 manifest.json（最大深度 6） ----
find_manifest_json() {
    local search_root="$1"
    find "$search_root" -maxdepth 6 -type f -name 'manifest.json' 2>/dev/null | head -1
}

# ---- 搜索 lark_settings（先同目录，再搜周边） ----
find_settings_file() {
    local manifest_dir="$1"

    # 1. 同目录
    [[ -f "$manifest_dir/lark_settings" ]] && { echo "$manifest_dir/lark_settings"; return 0; }
    # 2. 父目录
    [[ -f "$manifest_dir/../lark_settings" ]] && { realpath "$manifest_dir/../lark_settings"; return 0; }
    # 3. 上两级
    [[ -f "$manifest_dir/../../lark_settings" ]] && { realpath "$manifest_dir/../../lark_settings"; return 0; }

    # 4. 如果 manifest_dir 路径含 extra/Lark，尝试去掉它
    local alt_dir="${manifest_dir/\/extra\//\/}"
    alt_dir="${alt_dir/\/Lark\//\/}"
    if [[ "$alt_dir" != "$manifest_dir" ]]; then
        [[ -f "$alt_dir/lark_settings" ]] && { echo "$alt_dir/lark_settings"; return 0; }
    fi

    # 未找到 → 输出空串，正常返回 0（避免触发 set -e）
    echo ""
    return 0
}

# ==============================================================================
# 检查运行环境
# ==============================================================================
check_env() {
    if [[ $EUID -ne 0 ]]; then
        error "此脚本需要 root 权限运行（${INSTALL_DIR} 属于 root）"
        if $IS_PIPED; then
            info "请使用: sudo bash -c \"\$(curl -fsSL ${REMOTE_BASE}/Feishu2htone.sh)\" -- ${1:-apply}"
        else
            info "请使用: sudo \"$SCRIPT_PATH\" ${*}"
        fi
        exit 1
    fi

    if [[ ! -d "$INSTALL_DIR" ]]; then
        error "未找到飞书安装目录: $INSTALL_DIR"
        info "请先安装 Linux 版飞书"
        exit 1
    fi

    if [[ ! -f "$MANIFEST" ]]; then
        error "未找到 manifest.json: $MANIFEST"
        info "请确认飞书安装完整"
        exit 1
    fi

    if [[ ! -f "$LARK_SETTINGS" ]]; then
        error "未找到 lark_settings: $LARK_SETTINGS"
        info "请确认飞书版本 ≥ 7.60"
        exit 1
    fi

    # 检查 jq 是否可用
    if ! command -v jq &>/dev/null; then
        error "需要 jq 命令来处理 JSON，请先安装"
        info "Ubuntu/Debian: sudo apt install jq"
        info "CentOS/RHEL/Fedora: sudo yum install jq"
        exit 1
    fi

    # 检查 ImageMagick 是否可用（apply 需要用于图标转换）
    if ! command -v convert &>/dev/null; then
        error "需要 ImageMagick（convert 命令）来处理图标转换"
        info "Ubuntu/Debian: sudo apt install imagemagick"
        info "CentOS/RHEL/Fedora: sudo yum install imagemagick"
        exit 1
    fi
}

# ==============================================================================
# 备份配置
# ==============================================================================
do_backup() {
    mkdir -p "$BACKUP_DIR"
    local bk_manifest="$BACKUP_DIR/manifest.json.$TIMESTAMP"
    local bk_settings="$BACKUP_DIR/lark_settings.$TIMESTAMP"

    cp -a "$MANIFEST" "$bk_manifest"
    cp -a "$LARK_SETTINGS" "$bk_settings"
    green "  ✓ 配置已备份"

    # --- 备份图标文件 ---
    local -a icon_files=(
        "icon.ico"
        "app/icon.ico"
        "app/assets/image/tray.ico"
        "app/assets/image/tray_notice.ico"
    )
    local ico_count=0
    for ico_rel in "${icon_files[@]}"; do
        local src="$INSTALL_DIR/$ico_rel"
        if [[ -f "$src" ]]; then
            local safe_name; safe_name=$(echo "$ico_rel" | tr '/' '_')
            cp -a "$src" "$BACKUP_DIR/$safe_name.$TIMESTAMP"
            ((ico_count++)) || true
        fi
    done
    if [[ $ico_count -gt 0 ]]; then
        green "  ✓ 图标已备份 ($ico_count 个)"
    else
        warn "  未找到图标文件，跳过"
    fi

    # --- 备份桌面快捷方式 ---
    if [[ -f "$DESKTOP_FILE" ]]; then
        cp -a "$DESKTOP_FILE" "$BACKUP_DIR/bytedance-feishu.desktop.$TIMESTAMP"
        green "  ✓ 桌面快捷方式已备份"
    fi

    dim "    $bk_manifest"
    dim "    $bk_settings"

    # 清理旧备份，只保留最近 10 份
    local kept=0
    # 开启 nullglob 以避免 glob 无匹配时 ls 报错触发 set -e
    local old_list
    old_list=$(shopt -s nullglob; ls -t "$BACKUP_DIR"/manifest.json.* 2>/dev/null || true)
    for old in $old_list; do
        ((kept++)) || true
        if [[ $kept -gt 10 ]]; then
            local old_settings="${old/manifest.json/lark_settings}"
            local old_icon="${old/manifest.json/icon_ico}"
            rm -f "$old" "$old_settings" 2>/dev/null || true
            # 清理同批次图标和 desktop 备份
            local ts; ts="${old#*manifest.json.}"
            rm -f "$BACKUP_DIR"/icon.ico."$ts" \
                  "$BACKUP_DIR"/app_icon.ico."$ts" \
                  "$BACKUP_DIR"/app_assets_image_tray.ico."$ts" \
                  "$BACKUP_DIR"/app_assets_image_tray_notice.ico."$ts" \
                  "$BACKUP_DIR"/bytedance-feishu.desktop."$ts" 2>/dev/null || true
        fi
    done
}

# ==============================================================================
# 应用 HTone 配置
# ==============================================================================
do_apply() {
    step "===== 第 1 步：备份原始配置 ====="
    do_backup

    step "===== 第 2 步：修改 manifest.json ====="
    echo ""

    # --- 读取当前值 ---
    local old_channel old_appIdName old_isKA old_userDataPath old_oldDataDir
    old_channel=$(jq -r '.channel // "（空）"' "$MANIFEST")
    old_appIdName=$(jq -r '.appIdName // "（空）"' "$MANIFEST")
    old_isKA=$(jq -r '.isKA // "（空）"' "$MANIFEST")
    old_userDataPath=$(jq -r '.userDataPath // "（空）"' "$MANIFEST")
    old_oldDataDir=$(jq -r '.oldDataDirectory // "（空）"' "$MANIFEST")

    echo "  --- 修改前 ---"
    printf "    %-20s %s\n" "channel"          "$old_channel"
    printf "    %-20s %s\n" "appIdName"        "$old_appIdName"
    printf "    %-20s %s\n" "isKA"             "$old_isKA"
    printf "    %-20s %s\n" "userDataPath"     "$old_userDataPath"
    printf "    %-20s %s\n" "oldDataDirectory" "$old_oldDataDir"
    echo ""

    # --- 修改字段 ---
    local tmp_manifest=$(mktemp)
    jq '
        .channel = "htone"
        | .appIdName = "Feishu-htone"
        | .isKA = true
        | .userDataPath = "LarkShell-ka-htone"
        | .oldDataDirectory = "Lark-ka-htone"
        | .geo = "cn"
    ' "$MANIFEST" > "$tmp_manifest"
    mv "$tmp_manifest" "$MANIFEST"
    chmod 644 "$MANIFEST"

    echo "  --- 修改后 ---"
    printf "    %-20s %s\n" "channel"          '"htone"'
    printf "    %-20s %s\n" "appIdName"        '"Feishu-htone"'
    printf "    %-20s %s\n" "isKA"             'true'
    printf "    %-20s %s\n" "userDataPath"     '"LarkShell-ka-htone"'
    printf "    %-20s %s\n" "oldDataDirectory" '"Lark-ka-htone"'
    printf "    %-20s %s\n" "geo"              '"cn"（新增）'
    echo ""

    step "===== 第 3 步：修改 lark_settings ====="

    # --- 检查当前域名白名单状态 ---
    local domain_switch
    domain_switch=$(jq -r '.["release_eu_nc_feishu_lgw_domain_config"].switch // false' "$LARK_SETTINGS")

    if [[ "$domain_switch" == "true" ]]; then
        warn "域名白名单开关当前为 ON，需要添加华通相关域名"
        local tmp_settings=$(mktemp)
        jq '
            .release_eu_nc_feishu_lgw_domain_config.allow_list += [
                "htone.feishu.cn",
                "htone.feishu-pre.cn"
            ]
        ' "$LARK_SETTINGS" > "$tmp_settings"
        mv "$tmp_settings" "$LARK_SETTINGS"
        chmod 644 "$LARK_SETTINGS"
        info "已在 allow_list 中添加 htone.feishu.cn 相关域名"
    else
        info "域名白名单开关为 OFF，无需修改（域名不会被过滤）"
    fi

    info "lark_settings 其他与登录相关的配置保持默认值："
    echo "    SSO 认证: Google_SSO_By_Web=true, anycross_sso_fetch=false"
    echo "    第一方登录: firstPartyLoginOpt 保持原有"
    echo "    passport 功能: enable_passport_jsapi_v2=true"

    step "===== 第 4 步：替换应用程序图标 ====="
    echo ""

    # 确保图标目录可用（网络运行时自动下载）
    ensure_icon_dir

    if [[ ! -d "$ICON_DIR" ]]; then
        warn "图标目录不存在: $ICON_DIR，跳过图标替换"
        warn "请将自定义 PNG 图标放入脚本同级的 Icon/ 目录中"
    else
        # --- 检查 PNG 源图是否存在 ---
        local icon_app_ok=false icon_tray_ok=false icon_tray_notice_ok=false
        [[ -f "$ICON_DIR/app_icon.png" ]]     && icon_app_ok=true
        [[ -f "$ICON_DIR/tray.png" ]]         && icon_tray_ok=true
        [[ -f "$ICON_DIR/tray_notice.png" ]]  && icon_tray_notice_ok=true

        # --- 生成并替换 app/icon.ico ---
        if $icon_app_ok; then
            echo "  --- 应用主图标 ---"
            convert "$ICON_DIR/app_icon.png" \
                -define icon:auto-resize=256,128,64,48,32,24,20,16 \
                "$BACKUP_DIR/.tmp_icon.ico"
            cp -a "$BACKUP_DIR/.tmp_icon.ico" "$INSTALL_DIR/icon.ico"
            cp -a "$BACKUP_DIR/.tmp_icon.ico" "$INSTALL_DIR/app/icon.ico"
            rm -f "$BACKUP_DIR/.tmp_icon.ico"
            chmod 644 "$INSTALL_DIR/icon.ico" "$INSTALL_DIR/app/icon.ico"
            green "  ✓ 主图标已替换 (icon.ico + app/icon.ico)"
        else
            warn "  未找到 $ICON_DIR/app_icon.png，跳过主图标替换"
        fi

        # --- 生成并替换 tray.ico ---
        if $icon_tray_ok; then
            echo "  --- 系统托盘图标 ---"
            convert "$ICON_DIR/tray.png" \
                -define icon:auto-resize=256,128,64,48,32,24,20,16 \
                "$INSTALL_DIR/app/assets/image/tray.ico"
            chmod 644 "$INSTALL_DIR/app/assets/image/tray.ico"
            green "  ✓ 托盘图标已替换 (tray.ico)"
        else
            warn "  未找到 $ICON_DIR/tray.png，跳过托盘图标替换"
        fi

        # --- 生成并替换 tray_notice.ico ---
        if $icon_tray_notice_ok; then
            echo "  --- 托盘通知图标 ---"
            convert "$ICON_DIR/tray_notice.png" \
                -define icon:auto-resize=256,128,64,48,32,24,20,16 \
                "$INSTALL_DIR/app/assets/image/tray_notice.ico"
            chmod 644 "$INSTALL_DIR/app/assets/image/tray_notice.ico"
            green "  ✓ 托盘通知图标已替换 (tray_notice.ico)"
        else
            warn "  未找到 $ICON_DIR/tray_notice.png，跳过托盘通知图标替换"
        fi

        # --- 生成 256x256 PNG 供 .desktop 引用 ---
        if $icon_app_ok; then
            mkdir -p "$INSTALL_DIR/app/assets/image"
            cp "$ICON_DIR/app_icon.png" "$INSTALL_DIR/app/assets/image/app_icon.png"
            chmod 644 "$INSTALL_DIR/app/assets/image/app_icon.png"
            green "  ✓ 已生成 PNG 图标 (app/assets/image/app_icon.png)"
        fi
    fi

    step "===== 第 5 步：修改桌面快捷方式 ====="
    echo ""
    if [[ ! -f "$DESKTOP_FILE" ]]; then
        warn "桌面快捷方式不存在: $DESKTOP_FILE，跳过"
    else
        local desktop_icon_path="$INSTALL_DIR/app/assets/image/app_icon.png"

        # 备份（理论上 do_backup 已经做了，但以防单独调用时没走 backup）
        if [[ ! -f "$BACKUP_DIR/bytedance-feishu.desktop.$TIMESTAMP" ]]; then
            cp -a "$DESKTOP_FILE" "$BACKUP_DIR/bytedance-feishu.desktop.$TIMESTAMP" 2>/dev/null || true
        fi

        # 读取原值
        local old_name old_name_zh old_icon
        old_name=$(grep -m1 '^Name=' "$DESKTOP_FILE" || echo "Name=Feishu")
        old_name_zh=$(grep -m1 '^Name\[zh_CN\]=' "$DESKTOP_FILE" || echo "Name[zh_CN]=飞书")
        old_icon=$(grep -m1 '^Icon=' "$DESKTOP_FILE" || echo "Icon=bytedance-feishu")
        echo "  --- 修改前 ---"
        echo "    $old_name"
        echo "    $old_name_zh"
        echo "    $old_icon"
        echo ""

        # 修改：Name / Name[zh_CN] / Icon
        sed -i \
            -e 's/^Name=Feishu$/Name=HTone/' \
            -e 's/^Name\[zh_CN\]=飞书$/Name[zh_CN]=华通/' \
            -e "s|^Icon=.*|Icon=$desktop_icon_path|" \
            "$DESKTOP_FILE"

        echo "  --- 修改后 ---"
        echo "    Name=HTone"
        echo "    Name[zh_CN]=华通"
        echo "    Icon=$desktop_icon_path"
        green "  ✓ 桌面快捷方式已修改"
    fi

    step "===== 第 6 步：验证修改 ====="
    echo ""

    # --- manifest 验证 ---
    echo "  --- manifest.json 验证 ---"
    jq -r '
        "    channel          = " + (.channel // "—"),
        "    appIdName        = " + (.appIdName // "—"),
        "    isKA             = " + (.isKA // "—"),
        "    userDataPath     = " + (.userDataPath // "—"),
        "    oldDataDirectory = " + (.oldDataDirectory // "—"),
        "    geo              = " + (.geo // "—"),
        "    appVersion       = " + (.appVersion // "—")
    ' "$MANIFEST"
    echo ""

    # --- 域名白名单完整显示 ---
    local sw
    sw=$(jq -r '.release_eu_nc_feishu_lgw_domain_config.switch // "缺失"' "$LARK_SETTINGS")
    echo "  --- 域名白名单开关: ${sw} ---"

    # 读取所有域名到数组
    local -a all_domains=()
    while IFS= read -r d; do
        all_domains+=("$d")
    done < <(jq -r '.release_eu_nc_feishu_lgw_domain_config.allow_list[] // empty' "$LARK_SETTINGS" 2>/dev/null)

    local total=${#all_domains[@]}
    echo "  --- 域名白名单 (共 ${total} 项) ---"
    print_domains_cols 4 all_domains

    echo ""
    echo "$(hr '=')"
    green "  ✅ HTone 配置已应用！"
    warn "  请重启飞书客户端以使配置生效"
    if $IS_PIPED; then
        echo "  恢复命令: sudo bash -c \"\$(curl -fsSL ${REMOTE_BASE}/Feishu2htone.sh)\" -- restore"
    else
        echo "  恢复命令: sudo \"$SCRIPT_PATH\" restore"
    fi
    echo "$(hr '=')"
    echo ""
}

# ==============================================================================
# 恢复配置
# ==============================================================================
do_restore() {
    local -a all_backups=()
    while IFS= read -r f; do
        all_backups+=("$f")
    done < <(ls -t "$BACKUP_DIR"/manifest.json.* 2>/dev/null || true)

    local bk_count=${#all_backups[@]}

    if [[ $bk_count -eq 0 ]]; then
        error "没有找到备份文件，无法恢复"
        info "备份目录: $BACKUP_DIR"
        exit 1
    fi

    echo ""
    echo "$(hr)"
    echo "  恢复配置 - 选择备份"
    echo "$(hr)"

    local num_w=${#bk_count}
    for ((i = 0; i < bk_count; i++)); do
        local idx; idx=$(printf "%${num_w}d" $((i + 1)))
        local base; base=$(basename "${all_backups[$i]}")
        local ts="${base#manifest.json.}"
        local settings_file="$BACKUP_DIR/lark_settings.$ts"
        local date_str; date_str=$(format_timestamp "$ts")
        local indent; indent=$(printf "%*s" "$((num_w + 9))" "")
        echo -e "  ${CYAN}[${idx}]${NC}  ${WHITE}${date_str}${NC}"
        echo -e "${indent}manifest.json.${ts}"
        echo -e "${indent}lark_settings.${ts}"
    done

    echo ""
    read -r -p "$(printf "  请输入编号 (1-%s) " "$bk_count")" choice

    if [[ ! "$choice" =~ ^[0-9]+$ ]] || [[ $choice -lt 1 ]] || [[ $choice -gt $bk_count ]]; then
        error "无效编号，取消恢复"
        exit 1
    fi

    local selected_manifest="${all_backups[$((choice - 1))]}"
    local selected_base; selected_base=$(basename "$selected_manifest")
    local selected_ts="${selected_base#manifest.json.}"
    local selected_settings="$BACKUP_DIR/lark_settings.$selected_ts"
    local selected_date; selected_date=$(format_timestamp "$selected_ts")

    echo ""
    echo -e "  选中: ${WHITE}${selected_date}${NC}  (${selected_ts})"
    echo ""

    cp -a "$selected_manifest" "$MANIFEST"
    chmod 644 "$MANIFEST"
    green "  ✓ manifest.json 已恢复"

    if [[ -f "$selected_settings" ]]; then
        cp -a "$selected_settings" "$LARK_SETTINGS"
        chmod 644 "$LARK_SETTINGS"
        green "  ✓ lark_settings 已恢复"
    fi

    # --- 恢复图标文件 ---
    local -a restore_ico_pairs=(
        "icon.ico:icon.ico"
        "app_icon.ico:app/icon.ico"
        "app_assets_image_tray.ico:app/assets/image/tray.ico"
        "app_assets_image_tray_notice.ico:app/assets/image/tray_notice.ico"
    )
    local ico_ok=0
    for pair in "${restore_ico_pairs[@]}"; do
        local bak_name="${pair%%:*}"
        local ico_rel="${pair#*:}"
        local src="$BACKUP_DIR/$bak_name.$selected_ts"
        local dst="$INSTALL_DIR/$ico_rel"
        if [[ -f "$src" ]]; then
            cp -a "$src" "$dst"
            chmod 644 "$dst" 2>/dev/null || true
            green "  ✓ 图标已恢复: $ico_rel"
            ((ico_ok++)) || true
        fi
    done
    if [[ $ico_ok -eq 0 ]]; then
        warn "  没有找到图标备份，跳过图标恢复"
    fi

    # --- 恢复桌面快捷方式 ---
    local desktop_bak="$BACKUP_DIR/bytedance-feishu.desktop.$selected_ts"
    if [[ -f "$desktop_bak" ]]; then
        cp -a "$desktop_bak" "$DESKTOP_FILE"
        chmod 644 "$DESKTOP_FILE" 2>/dev/null || true
        green "  ✓ 桌面快捷方式已恢复"
    fi

    echo ""
    echo "$(hr '=')"
    green "  ✅ 配置已恢复！请重启飞书客户端"
    echo "$(hr '=')"
    echo ""
}

# ==============================================================================
# 查看状态
# ==============================================================================
do_status() {
    if [[ ! -f "$LARK_SETTINGS" ]]; then
        error "未找到 lark_settings: $LARK_SETTINGS"
        info "请确认飞书版本 ≥ 7.60"
        exit 1
    fi

    local w; w=$(term_cols)

    # ── 头部 ──
    echo "$(hr)"
    echo -e "  ${WHITE}📊 飞书 HTone 配置状态${NC}"
    echo "$(hr)"
    echo -e "  安装目录  ${DIM}$INSTALL_DIR${NC}"
    echo -e "  飞书版本  ${YELLOW}$(jq -r '.appVersion // "未知"' "$MANIFEST")${NC}"
    echo "$(hr)"
    echo ""

    # ── manifest.json ──
    echo -e "  ${WHITE}manifest.json${NC}"
    echo "  $(printf '%*s' 48 '' | tr ' ' "$H")"
    local fields=(
        "channel" "appIdName" "isKA" "userDataPath" "oldDataDirectory"
        "geo" "appChannel" "appVersion"
    )
    for key in "${fields[@]}"; do
        local val
        val=$(jq -r ".${key} // \"—\"" "$MANIFEST")
        if [[ "$key" == "channel" ]]; then
            if [[ "$val" == "htone" ]]; then
                printf "  %-20s ${GREEN}%s${NC}\n" "$key" "$val"
            else
                printf "  %-20s ${YELLOW}%s${NC}\n" "$key" "$val"
            fi
        else
            printf "  %-20s ${WHITE}%s${NC}\n" "$key" "$val"
        fi
    done
    echo "  $(printf '%*s' 48 '' | tr ' ' "$H")"
    echo ""

    # ── 域名白名单 ──
    local sw
    sw=$(jq -r '.release_eu_nc_feishu_lgw_domain_config.switch // "缺失"' "$LARK_SETTINGS")
    local sw_display
    if [[ "$sw" == "true" ]]; then
        sw_display="${GREEN}ON${NC}"
    elif [[ "$sw" == "false" ]]; then
        sw_display="${YELLOW}OFF${NC}"
    else
        sw_display="${RED}${sw}${NC}"
    fi

    local -a all_domains=()
    while IFS= read -r d; do
        all_domains+=("$d")
    done < <(jq -r '.release_eu_nc_feishu_lgw_domain_config.allow_list[] // empty' "$LARK_SETTINGS" 2>/dev/null)
    local total=${#all_domains[@]}

    echo -e "  ${WHITE}域名白名单  (开关: ${sw_display}${WHITE}  |  共 ${total} 项)${NC}"

    local panel_w=$(( w - 4 > 80 ? 80 : w - 4 ))
    echo "  $(printf '%*s' "$panel_w" '' | tr ' ' "$H")"

    if [[ $total -gt 0 ]]; then
        local col_w=0
        for d in "${all_domains[@]}"; do
            [[ ${#d} -gt $col_w ]] && col_w=${#d}
        done
        col_w=$((col_w + 6))
        local cols=$(( panel_w / col_w ))
        [[ $cols -lt 1 ]] && cols=1

        local i=0
        while [[ $i -lt $total ]]; do
            local line=""
            local end=$(( i + cols ))
            [[ $end -gt $total ]] && end=$total
            for ((j = i; j < end; j++)); do
                local num; num=$(printf "%2d" $((j + 1)))
                line+="${DIM}${num}${NC} ${all_domains[$j]}$(printf '%*s' $((col_w - ${#all_domains[$j]} - 4)) '')"
            done
            echo -e "  $line"
            i=$((i + cols))
        done
    else
        echo -e "  ${DIM}（无白名单或配置缺失）${NC}"
    fi
    echo "  $(printf '%*s' "$panel_w" '' | tr ' ' "$H")"
    echo ""

    # ── 备份列表 ──
    local -a backups=()
    while IFS= read -r f; do
        backups+=("$f")
    done < <(ls -t "$BACKUP_DIR"/manifest.json.* 2>/dev/null || true)
    local bk_count=${#backups[@]}

    echo -e "  ${WHITE}备份列表 (共 ${bk_count} 份)${NC}"
    local bkW=$(( panel_w - 4 > 56 ? 56 : panel_w - 4 ))
    echo "  $(printf '%*s' "$bkW" '' | tr ' ' "$H")"

    if [[ $bk_count -gt 0 ]]; then
        local show=8
        [[ $bk_count -lt $show ]] && show=$bk_count
        for ((i = 0; i < show; i++)); do
            local base; base=$(basename "${backups[$i]}")
            local ts; ts="${base#manifest.json.}"
            local date_str; date_str=$(format_timestamp "$ts")
            echo -e "  ${DIM}•${NC} ${WHITE}${date_str}${NC}  ${DIM}(${ts})${NC}"
        done
        if [[ $bk_count -gt 8 ]]; then
            echo -e "  ${DIM}... 还有 $((bk_count - 8)) 份${NC}"
        fi
    else
        echo -e "  ${DIM}（无备份）${NC}"
    fi
    echo "  $(printf '%*s' "$bkW" '' | tr ' ' "$H")"
    echo ""

    # ── 底部状态 ──
    echo "$(hr '=')"
    if [[ "$(jq -r '.channel // ""' "$MANIFEST")" == "htone" ]]; then
        green "  ✅ 当前为 HTone 配置模式"
    else
        echo -e "  ${YELLOW}⚠️  当前为原始飞书模式（channel=$(jq -r '.channel' "$MANIFEST")）${NC}"
    fi
    echo "$(hr '=')"
    echo ""
}

# ==============================================================================
# 卸载清理
# ==============================================================================
do_cleanup() {
    echo ""
    echo "$(hr '=')"
    echo -e "  ${YELLOW}🧹 卸载清理${NC}"
    echo "$(hr '=')"
    echo ""
    warn "此操作将："
    echo "    • 从备份恢复原始配置（manifest.json / lark_settings / 图标）"
    echo -e "    • ${RED}删除${NC}备份目录（${BACKUP_DIR}）"
    echo -e "    • ${RED}删除${NC}脚本生成的图标目录（app/assets/image/）"
    echo "    • 可选移除系统桌面快捷方式（${DESKTOP_FILE}）"
    echo ""
    echo -e "  ${RED}该操作不可撤销！${NC}"
    echo ""

    local confirm
    read -r -p "$(printf "  确认卸载清理？(yes/NO) ")" confirm
    if [[ "$confirm" != "yes" && "$confirm" != "y" ]]; then
        echo ""
        info "已取消"
        exit 0
    fi
    echo ""

    # ── 1. 从最新备份恢复 ──
    local -a all_bk=()
    while IFS= read -r f; do
        all_bk+=("$f")
    done < <(ls -t "$BACKUP_DIR"/manifest.json.* 2>/dev/null || true)

    if [[ ${#all_bk[@]} -gt 0 ]]; then
        step "===== 第 1 步：从最新备份恢复配置 ====="
        local latest_mf="${all_bk[0]}"
        local latest_base; latest_base=$(basename "$latest_mf")
        local latest_ts="${latest_base#manifest.json.}"
        local latest_settings="$BACKUP_DIR/lark_settings.$latest_ts"
        local latest_date; latest_date=$(format_timestamp "$latest_ts")

        # 恢复 manifest.json
        cp -a "$latest_mf" "$MANIFEST"
        chmod 644 "$MANIFEST"
        green "  ✓ manifest.json 已恢复（备份: $latest_date）"

        # 恢复 lark_settings
        if [[ -f "$latest_settings" ]]; then
            cp -a "$latest_settings" "$LARK_SETTINGS"
            chmod 644 "$LARK_SETTINGS"
            green "  ✓ lark_settings 已恢复"
        fi

        # 恢复图标
        local -a restore_pairs=(
            "icon.ico:icon.ico"
            "app_icon.ico:app/icon.ico"
            "app_assets_image_tray.ico:app/assets/image/tray.ico"
            "app_assets_image_tray_notice.ico:app/assets/image/tray_notice.ico"
        )
        local ico_ok=0
        for pair in "${restore_pairs[@]}"; do
            local bak_name="${pair%%:*}"
            local ico_rel="${pair#*:}"
            local src="$BACKUP_DIR/$bak_name.$latest_ts"
            local dst="$INSTALL_DIR/$ico_rel"
            if [[ -f "$src" ]]; then
                mkdir -p "$(dirname "$dst")"
                cp -a "$src" "$dst"
                chmod 644 "$dst" 2>/dev/null || true
                green "  ✓ 图标已恢复: $ico_rel"
                ((ico_ok++)) || true
            fi
        done
        if [[ $ico_ok -eq 0 ]]; then
            warn "  没有找到图标备份"
        fi

        # 恢复桌面快捷方式
        local desktop_bak="$BACKUP_DIR/bytedance-feishu.desktop.$latest_ts"
        if [[ -f "$desktop_bak" && -f "$DESKTOP_FILE" ]]; then
            cp -a "$desktop_bak" "$DESKTOP_FILE"
            chmod 644 "$DESKTOP_FILE" 2>/dev/null || true
            green "  ✓ 系统桌面快捷方式已恢复"
        fi
    else
        warn "没有找到备份，跳过文件恢复"
    fi
    echo ""

    # ── 2. 删除备份目录 ──
    step "===== 第 2 步：删除备份目录 ====="
    if [[ -d "$BACKUP_DIR" ]]; then
        rm -rf "$BACKUP_DIR"
        green "  ✓ 已删除: $BACKUP_DIR"
    else
        warn "  备份目录不存在，跳过"
    fi
    echo ""

    # ── 3. 清理脚本生成的图标和目录 ──
    step "===== 第 3 步：清理脚本生成的图标目录 ====="
    local removed_any=0

    # 删除脚本生成的 PNG 图标
    if [[ -f "$INSTALL_DIR/app/assets/image/app_icon.png" ]]; then
        rm -f "$INSTALL_DIR/app/assets/image/app_icon.png"
        green "  ✓ 已删除: app/assets/image/app_icon.png"
        ((removed_any++)) || true
    fi

    # 删除空的 app 子目录（从最深到浅）
    local -a dirs_to_clean=(
        "$INSTALL_DIR/app/assets/image"
        "$INSTALL_DIR/app/assets"
        "$INSTALL_DIR/app"
    )
    for d in "${dirs_to_clean[@]}"; do
        if [[ -d "$d" ]]; then
            rmdir "$d" 2>/dev/null && {
                green "  ✓ 已删除空目录: ${d#$INSTALL_DIR/}"
                ((removed_any++)) || true
            } || true
        fi
    done

    if [[ $removed_any -eq 0 ]]; then
        warn "  没有需要清理的额外文件"
    fi
    echo ""

    # ── 4. 询问是否移除系统桌面快捷方式 ──
    step "===== 第 4 步：系统桌面快捷方式 ====="
    if [[ -f "$DESKTOP_FILE" ]]; then
        warn "系统桌面快捷方式 ${DESKTOP_FILE} 在 flatpak 卸载后可能残留"
        echo ""
        local rm_desktop
        read -r -p "  是否移除该文件？(yes/NO) " rm_desktop
        if [[ "$rm_desktop" == "yes" || "$rm_desktop" == "y" ]]; then
            rm -f "$DESKTOP_FILE"
            green "  ✓ 已移除: $DESKTOP_FILE"
        else
            info "已保留: $DESKTOP_FILE"
        fi
    else
        warn "  系统桌面快捷方式不存在，跳过"
    fi
    echo ""

    # 如果只有一处安装，额外清理 flatpak 级别的 desktop 文件
    if [[ "$INSTALL_TYPE" == "flatpak" ]]; then
        step "===== 第 5 步：flatpak 桌面文件备注 ====="
        info "flatpak 桌面文件（export/share/applications/ 等）已随配置恢复还原"
        info "如果彻底卸载 flatpak 应用：flatpak uninstall cn.feishu.Feishu"
        info "卸载后所有 flatpak 安装目录内的文件自动清除"
        echo ""
    fi

    echo "$(hr '=')"
    green "  ✅ 卸载清理完成！"
    echo ""
    info "如果你要彻底卸载飞书应用："
    if [[ "$INSTALL_TYPE" == "flatpak" ]]; then
        echo "    flatpak uninstall cn.feishu.Feishu"
    elif [[ -f /usr/share/applications/bytedance-feishu.desktop ]]; then
        echo "    系统安装包管理器卸载（dpkg/rpm）"
    fi
    echo "$(hr '=')"
    echo ""
}

# ==============================================================================
# 主入口
# ==============================================================================
main() {
    local cmd="${1:-}"

    # 先检测所有飞书安装
    detect_all_installations
    if ! select_installation; then
        error "未找到飞书安装目录。"
        info "请确认已安装 Linux 版飞书（原生包 或 Flatpak）"
        echo ""
        echo "  脚本搜索了以下位置："
        echo "    - /opt/bytedance/feishu/"
        echo "    - /usr/lib/bytedance/feishu/"
        echo "    - /usr/share/bytedance/feishu/"
        echo "    - /opt/feishu , /opt/Feishu , /opt/bytedance/lark"
        echo "    - Flatpak: 扫描 /var/lib/flatpak/app/ 和 ~/.local/share/flatpak/app/"
        echo ""
        exit 1
    fi

    if [[ -z "$cmd" ]]; then
        # 无参数时显示帮助并退出
        echo ""
        echo "$(hr)"
        echo -e "  飞书 → HTone 配置适配脚本"
        echo "$(hr)"
        echo ""
        if $IS_PIPED; then
            echo -e "  ${WHITE}网络运行:${NC}"
            echo -e "    curl -fsSL ${REMOTE_BASE}/Feishu2htone.sh | sudo bash -s -- ${CYAN}{命令}${NC}"
            echo ""
        else
            echo -e "  ${WHITE}用法:${NC}  sudo \"$SCRIPT_PATH\" ${CYAN}{命令}${NC}"
            echo ""
        fi
        echo -e "  ${WHITE}命令说明:${NC}"
        echo -e "    ${GREEN}apply${NC}   应用 HTone 配置"
        echo -e "    ${GREEN}backup${NC}  仅备份当前配置，不做修改"
        echo -e "    ${GREEN}restore${NC} 从备份恢复原始配置"
        echo -e "    ${GREEN}status${NC}  查看当前配置状态"
        echo -e "    ${GREEN}cleanup${NC} 卸载清理（恢复配置 + 删除备份 + 清理残留）"
        echo ""
        exit 1
    fi

    local extra_args=("${@:2}")

    case "$cmd" in
        backup|apply|restore|cleanup)
            check_env "$@"
            ;;
        status)
            if [[ ! -f "$MANIFEST" ]]; then
                error "未找到飞书安装目录: $INSTALL_DIR"
                exit 1
            fi
            ;;
    esac

    case "$cmd" in
        backup)
            do_backup
            ;;
        apply)
            do_apply "${extra_args[@]}"
            ;;
        restore)
            do_restore
            ;;
        cleanup)
            do_cleanup
            ;;
        status)
            do_status
            ;;
        *)
            echo ""
            echo "$(hr)"
            echo -e "  飞书 → HTone 配置适配脚本"
            echo "$(hr)"
            echo ""
            if $IS_PIPED; then
                echo -e "  ${WHITE}网络运行:${NC}"
                echo -e "    curl -fsSL ${REMOTE_BASE}/Feishu2htone.sh | sudo bash -s -- ${CYAN}{命令}${NC}"
                echo ""
            else
                echo -e "  ${WHITE}用法:${NC}  sudo \"$SCRIPT_PATH\" ${CYAN}{命令}${NC}"
                echo ""
            fi
            echo -e "  ${WHITE}命令说明:${NC}"
            echo -e "    ${GREEN}apply${NC}   应用 HTone 配置（默认）"
            echo -e "    ${GREEN}backup${NC}  仅备份当前配置，不做修改"
            echo -e "    ${GREEN}restore${NC} 从备份恢复原始配置"
            echo -e "    ${GREEN}cleanup${NC} 卸载清理（恢复配置 + 删除备份 + 清理残留）"
            echo -e "    ${GREEN}status${NC}  查看当前配置状态"
            echo ""
            exit 1
            ;;
    esac
}

main "$@"
