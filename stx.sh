#!/bin/bash

# =================================================================
# SillyTavern 管理脚本 (stx) - v4.0.1 多实例版
# =================================================================
# 支持在同一台服务器上运行多个独立的 SillyTavern 实例（上限可自选 1~20，默认 5）
# 用法:
#   stx                    — 自动选择实例（单实例直接进入，2个及以上弹出选择器）
#   stx N                  — 直接管理实例 N (1 ~ 当前实例上限)
#   stx ls / list          — 列出所有已安装实例的状态、备注、域名与端口
#   stx update [-y]        — 在线检查并更新 stx 管理脚本自身
#   stx --local-backup [N] — 静默执行纯本地定时备份与自定义天数滚动清理（免云盘）
#   stx --cloud-backup [N] — 静默云备份（云盘全量留档 + 本地按天清理，定时任务用）
#   stx -h / --help        — 查看命令行用法说明
#   stx -v / --version     — 查看当前脚本版本号
# 与单实例版的 st 命令相互独立，可在同一台机器共存
# 路径布局: 实例 N -> /root/SillyTavern_N (stN.service, /root/stN_backups, 建议端口 8001 起排)
#           /root/SillyTavern 由单实例 st 版专用，本脚本不使用
# =================================================================
# v4.0.1 变更:
#   - 优化: Google Drive 云备份新增自适应大分片传输——上传前按本机实时空闲内存与备份包体积自动匹配
#     32M ~ 512M 分片（如空闲内存 >=2.5G 的机器传大包自动启用 512M 分片，将 1.9G~3G 存档的 API
#     请求数从数百次压降至 4~6 次，大幅规避内置公共 client_id 每分钟配额 403 限流重传，同时保护
#     小内存机器不挤占酒馆运行内存；亦支持环境变量 STX_DRIVE_CHUNK_SIZE 手动指定）
#   - 优化: rclone 云传输统一增加跨分钟冷静重试与超时封顶（--retries 3 --retries-sleep 25s
#     --low-level-retries 5 --timeout 2m --contimeout 30s）——撞上每分钟配额墙时等待跨过当前分钟
#     再重试，且最多重试 3 轮即停下转入本地兜底留存，杜绝后台死循环刷流量
#   - 增强: [2. 配置云盘] 选择 Google Drive 时支持选填自定义 OAuth Client ID / Secret（直接回车
#     即可免申请跳过），无头粘贴 Token 显式附加 config_refresh_token false 防拉起本地刷新端口；
#     优化 cloud_backup.log 失败摘要提取，优先捕获 403/配额/超时关键报错行
# =================================================================
# v4.0.0 变更:
#   - 升级: 版本号升级至三段式语义化版本 v4.0.0；云盘授权改为「按机器一次授权，整机实例共享」
#     (stx-gdrive / stx-onedrive)——同一台机器只需认证一次网盘，本机所有已有及后续新建实例均可直接
#     共用（各实例继续保持独立的 st/子目录 路径、定时开关与本地保留天数）；同时兼容保留单实例独立
#     绑盘选项 (stN-*)
#   - 新增: 支持一键将本机任意已有实例的云盘配置提拔为「整机共享云盘」（直接克隆本地 rclone.conf 配置
#     块并可选一键归拢全机实例，免重新打开浏览器授权）
#   - 优化: 自动云备份新增整机级 flock 文件排队锁，多实例同时间点触发定时上传时自动串行排队执行，防止
#     并发刷新令牌冲突或同时打包占满带宽；删除单实例时自动保护整机共享云盘配置不误删；单实例菜单 [9]
#     切换活跃共享云盘时仅作用于当前实例偏好，不覆写已有整机默认共享盘
# =================================================================
# v3.12 变更:
#   - 升级: 云端留档改为「云盘全量保留 + 本地自选天数」——网盘端全量永久保留所有历史备份（不再自动
#     删除云端旧包）；在云菜单 [6] 开启/修改定时云端保存时直接联动询问本地服务器保留天数（1~365 天，
#     默认 7 天），亦支持单独调整本地保留天数并立即清理本地超期包（若云上传异常则本地自动兜底保留
#     至少 7 天防未上传包丢失）
#   - 优化: 云端自定义目录路径校验提前拦截冒号及 OneDrive 保留特殊字符（: * ? " < > |）
# =================================================================
# v3.11.2 变更:
#   - 新增: 云端备份目录支持网盘端同步改名与搬家（云菜单 [8]）——支持 `st/yang` 等多级子目录路径，
#     修改时若网盘存在原目录可一键在服务端重命名/迁移历史备份并清理旧空目录（智能识别父子重叠路径
#     与多实例共用目录，避免误动其它实例文件）；若网盘尚无原目录则当场创建新目录
# =================================================================
# v3.11.1 变更:
#   - 优化: 停用封存与解封启动的备份闭环——停用实例并选择暂停每日定时备份时，自动记录原备份模式
#     与北京时间（.stN_paused_backup）；日后重新启动/解封实例时自动提示一键恢复原定时备份任务，
#     并在备份管理菜单直观标注「已暂停」状态
# =================================================================
# v3.11 变更:
#   - 新增: 停用封存防自启机制——[2. 停止酒馆] 同步禁用 systemd 开机自启并可选一键暂停该实例的
#     每日定时备份（保留历史备份包不删）；[1. 启动酒馆] / [3. 重启服务] 自动恢复开机自启
#   - 升级: [10. 定时重启配置] 改用 `systemctl try-restart`（仅重启运行中实例，不再半夜唤醒已停用
#     实例），并在交互启动时自动将旧版 `systemctl restart stN.service` 定时任务平滑迁移为 `try-restart`
#   - 优化: `stx ls`、实例选择器、多实例面板与主菜单顶栏清晰区分「● 已停用 (不自启)」与异常「● 已停止」，
#     [13. 多实例管理] 新增快速启动/停用封存入口；已停用实例修改端口/账号/升级/恢复时保持停用不误拉起
# =================================================================
# v3.10 变更:
#   - 新增: 纯本地定时备份模式（免 rclone / 免云盘授权）——支持设置每日自动本地备份时间与自定义
#     保留天数（1~365 天，默认 7 天），按自然日滑动窗口自动去重清理并记录独立 local_backup.log
#   - 新增: 支持单实例或批量一键将「定时云备份」切换接管为「纯本地定时备份」（自动沿用原备份时间、
#     关闭过期云盘上传报错，并将已有本地 _CLOUD 归档平滑纳管至本地保留窗口）
#   - 新增: 命令行支持 `stx --local-backup [N]`，并在 [9. 数据备份与恢复] 菜单直显本地/云端定时状态
# =================================================================
# v3.9 变更:
#   - 新增: 实例槽位上限支持自选（1~20）——首次运行引导设定最大槽位数（先装实例 1，其余按需创建），
#     后续随时可在 [13. 多实例管理 -> 5. 调整最大实例数上限] 动态扩容/缩容（带已装实例防丢保护）
#   - 新增: 实例列表、主菜单顶栏、多实例面板与 `stx ls` 统一展示「实例N + [备注] + 域名 + 端口」，
#     支持为每个实例设置/修改自定义备注名；默认建议端口从 8001 起排
#   - 新增: 脚本在线自更新（主菜单 [u] / 选择器 [u] / 命令行 `stx update`），内置脚本头与
#     `bash -n` 语法校验，更新后自动热重载切入新版界面
#   - 修复: 多用户模式下删除默认 default-user 账号后重装跳过备份及云备份失效的问题，新增
#     has_user_data() 统一识别多用户目录结构
#   - 修复: 重装实例采用旧目录原子暂存与异常/中断自动回滚机制，断网或安装失败不再丢失
#     config.yaml 导致实例从列表消失
#   - 修复: 命令行入口严格拦截越界实例号与未知参数（支持 -h/--help 与 -v/--version），不再静默穿透
#   - 修复: 执行 npm 时前置绑定选定 Node v24 所在目录至 PATH（覆盖安装/升级/切分支/切Tag全部入口），
#     彻底杜绝 /usr/local/bin/node 旧版本通过 #!/usr/bin/env node 劫持 npm 导致崩溃
#   - 修复: 恢复历史备份前自动对当前现有数据执行强制兜底备份（保护待恢复目标包不被滚动清理误删）
#   - 修复: 手动备份与自动备份文件名精确到秒并自动防重名覆盖；从云端下载备份自动落盘为
#     _DOWNLOADED.tar.gz，避免被半夜定时清理误删
#   - 修复: 云端自定义目录自动剥离首尾斜杠、域名统一转小写防大小写绕过冲突、定时小时数支持
#     多前导零 (如 008) 十进制归一化；实时日志改为 trap '' INT 纯回车退出，方便 Ctrl+C 复制文本
#   - 优化: 云盘测试连接失败（如 OneDrive 缺 drive_id）支持原地一键交互重连；服务启动/重启/升级/
#     切版本失败自动打印最近 15 行 journalctl 报错日志
# =================================================================
# v3.8 变更:
#   - 升级: 云端与本地定时备份留档策略对齐——本地保留近 7 天存档（如 31 号保留 25~31 号），
#     云端同步保留近 7 天完整日常存档 + 所有历史月份的 07 / 17 / 27 号定点存档（永久保留、
#     无数量上限），跨月后上月普通日自动滑出清理仅留 07/17/27；同日重复执行自动去重留最新 1 份
#   - 修复: 旧版实例 1 (/root/SillyTavern) 迁移至 _1 时自动将 rclone 配置 st-gdrive /
#     st-onedrive 迁移重命名为 st1-*，同步修正 .st1_active_remote 及无编号 --cloud-backup 定时任务
#   - 修复: 无头授权 read_long_token 兼容超 4KB 长 Token 与终端多行硬折行粘贴，并在所有退出路径
#     自动排空残余输入缓冲，防止冲掉后续菜单
#   - 修复: 重装实例更换端口时自动同步更新 Caddyfile 反代端口；配置新域名补齐按端口反查旧域名兜底；
#     Caddy 块解析忽略双引号/反引号字符串内的 # 注释符与 {} 花括号
#   - 优化: 新装默认关闭 browserLaunch.enabled 避免无头环境启动拉起浏览器；加固 SCP 远程路径转义，
#     清理未使用变量与 ShellCheck 风格告警
# =================================================================
# v3.7 变更:
#   - 修复: 在线热备份期间有人聊天触发 GNU tar 退出码 1 时，误判失败并 rm -f 删包导致
#     定时云备份静默断更的严重 Bug；现统一收拢为 pack_user_data()，容忍退出码 1 并通过
#     gzip -t 校验归档完整性，同时兼容多用户模式下的 data 子目录
#   - 新增: 云端备份留档策略——每月 7 / 17 / 27 号备份永久保留（不设上限），其余普通日仅保留
#     最新 1 份日常救急滚动包（手动上传文件永不触碰）；新增 cloud_backup.log 日志与菜单内
#     一键测试上传/日志查看
#   - 修复: setup_command 增加脚本头特征与常规文件校验，防止 curl | bash 管道执行时把系统
#     /bin/bash 覆盖到 /usr/local/bin/stx；补齐顶部标准 PATH 适配 cron 极简环境
#   - 修复: 重装前强制执行无节流备份并校验返回值（备份失败立即中止 rm -rf），支持一键保留并
#     自动迁回原 data 用户数据；菜单明确区分“重装当前实例”与“无损切换分支”
#   - 修复: 新装优先从仓库 default/config.yaml 初始化配置（规避 8000 端口被占导致初始化失败）；
#     npm install 增加 --omit=dev 与 systemd NODE_ENV=production，防小内存机器 OOM；
#     优先定位 v24+ Node 路径，防止旧版 nvm 劫持
#   - 修复: 升级更新兼容版本回退后的游离指针 (detached HEAD) 与 package-lock.json 冲突
#   - 修复: 修改账号仅作用域限定在 basicAuthUser 块内（防误伤 requestProxy），增加空值保护
#   - 修复: 补齐精简 Debian/Ubuntu 缺失的 gnupg / unzip / ca-certificates / iproute2 依赖
#   - 增强: 恢复每实例 GDrive + OneDrive 双网盘并存与活跃网盘切换，恢复云端列表报错回显；
#     无头授权采用 stty -icanon 读取 token，彻底解决 OneDrive 超 4095 字节 JSON 粘贴截断与
#     drive_id 自动探测问题
#   - 增强: 端口冲突检测覆盖其它 stx 实例、单实例 st 版以及 ss -tuln 系统实时监听端口；
#     校准系统时区时自动换算已有定时任务，避免 8 小时偏移；全部目录切换改为子 shell 隔离，
#     允许删除最后一个实例，实时日志按 Ctrl+C 安全退回主菜单
# =================================================================

export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:$PATH"

# --- 常量 ---
STX_VERSION="v4.0.1"
DEFAULT_MAX_INSTANCES=5
HARD_MAX_INSTANCES=20
MAX_INSTANCES=$DEFAULT_MAX_INSTANCES
MAX_INSTANCES_FILE="/root/.stx_max_instances"
SHARED_ACTIVE_REMOTE_FILE="/root/.stx_active_remote"
DEFAULT_LOCAL_KEEP_DAYS=7
MAX_LOCAL_KEEP_DAYS=365
STX_RAW_URL="${STX_UPDATE_URL:-https://raw.githubusercontent.com/askkkale/stx/main/stx.sh}"
BJ_TZ="Asia/Shanghai"
# 脚本统一安装路径：首次运行会把自身复制到这里（真实拷贝）
# cron、stx 命令都指向它；与单实例版的 st 命令相互独立、可共存
ST_BIN="/usr/local/bin/stx"

# --- 颜色定义 ---
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
NC='\033[0m'

get_highest_installed_instance() {
    local highest=0 i
    for i in $(seq 1 "$HARD_MAX_INSTANCES"); do
        if [ -f "/root/SillyTavern_${i}/config.yaml" ]; then
            highest="$i"
        fi
    done
    echo "$highest"
}

load_max_instances() {
    MAX_INSTANCES="$DEFAULT_MAX_INSTANCES"
    if [ -r "$MAX_INSTANCES_FILE" ]; then
        local raw_max=""
        raw_max=$(tr -d '\r\n[:space:]' < "$MAX_INSTANCES_FILE" 2>/dev/null)
        if [[ "$raw_max" =~ ^[0-9]+$ ]]; then
            raw_max=$((10#$raw_max))
            if [ "$raw_max" -ge 1 ] && [ "$raw_max" -le "$HARD_MAX_INSTANCES" ]; then
                MAX_INSTANCES="$raw_max"
            fi
        fi
    fi
    local highest
    highest=$(get_highest_installed_instance)
    if [ "$highest" -gt "$MAX_INSTANCES" ]; then
        MAX_INSTANCES="$highest"
    fi
}

load_max_instances 2>/dev/null

show_cli_usage() {
    echo "SillyTavern 管理脚本 (stx) - ${STX_VERSION} 多实例版"
    echo "用法:"
    echo "  stx                    进入交互管理面板（单实例直进，多实例弹出选择器）"
    echo "  stx <1-${MAX_INSTANCES}>              直接管理指定实例 N (1-${MAX_INSTANCES}，上限可在多实例管理中调整)"
    echo "  stx ls                 列出所有已安装实例的状态、备注、域名与端口"
    echo "  stx update [-y]        在线检查并更新 stx 脚本自身"
    echo "  stx --local-backup [N] 静默执行实例 N (默认 1) 的纯本地定时备份与按天清理"
    echo "  stx --cloud-backup [N] 静默执行实例 N (默认 1) 的云端全量备份与本地按天清理"
    echo "  stx -h, --help         显示本帮助信息"
    echo "  stx -v, --version      显示脚本版本号"
}

if [ "${1:-}" == "-h" ] || [ "${1:-}" == "--help" ]; then
    if [ $# -gt 1 ]; then
        echo -e "${RED}[ERR]${NC} 参数过多: $*" >&2
        show_cli_usage >&2
        exit 1
    fi
    show_cli_usage
    exit 0
elif [ "${1:-}" == "-v" ] || [ "${1:-}" == "--version" ]; then
    if [ $# -gt 1 ]; then
        echo -e "${RED}[ERR]${NC} 参数过多: $*" >&2
        show_cli_usage >&2
        exit 1
    fi
    echo "stx ${STX_VERSION}"
    exit 0
fi

# --- 权限检查 ---
if [ "$(id -u)" -ne 0 ]; then
    echo -e "${RED}错误：请使用 sudo 或 root 运行${NC}"
    exit 1
fi

load_max_instances

# =================================================================
# 实例管理核心
# =================================================================

# 规范化云端目录路径（支持 st/yang 多级目录；剥离控制字符与首尾斜杠，转换反斜杠，拒绝 . / .. 路径段及特殊保留字符）
normalize_cloud_path() {
    local raw="$1"
    raw=$(printf '%s' "$raw" | tr '\t\\' ' /' | tr -d '\000-\037\177')
    local -a raw_parts=() clean_parts=()
    local IFS='/' part
    read -r -a raw_parts <<< "$raw"
    for part in "${raw_parts[@]}"; do
        part="${part#"${part%%[![:space:]]*}"}"
        part="${part%"${part##*[![:space:]]}"}"
        [ -z "$part" ] && continue
        case "$part" in
            .|..|*:*|*\**|*\?*|*\"*|*\<*|*\>*|*\|*)
                return 1
                ;;
        esac
        clean_parts+=("$part")
    done
    [ ${#clean_parts[@]} -eq 0 ] && return 1
    local joined=""
    for part in "${clean_parts[@]}"; do
        if [ -z "$joined" ]; then
            joined="$part"
        else
            joined="${joined}/${part}"
        fi
    done
    printf '%s' "$joined"
    return 0
}

load_instance() {
    local id="$1"
    CURRENT_INSTANCE="$id"
    ST_DIR="/root/SillyTavern_${id}"
    SERVICE_NAME="st${id}.service"
    SERVICE_FILE="/etc/systemd/system/st${id}.service"
    BACKUP_DIR="/root/st${id}_backups"
    CLOUD_LOG_FILE="$BACKUP_DIR/cloud_backup.log"
    LOCAL_LOG_FILE="$BACKUP_DIR/local_backup.log"
    CADDY_DOMAIN_FILE="/etc/caddy/.st${id}_domain"
    LAST_BACKUP_FILE="/root/.last_backup_time_st${id}"
    CLOUD_PATH_FILE="/root/.st${id}_cloud_path"
    ACTIVE_REMOTE_FILE="/root/.st${id}_active_remote"
    LOCAL_RETENTION_FILE="/root/.st${id}_local_keep_days"
    NOTE_FILE="/root/.st${id}_note"
    DISABLED_FLAG_FILE="/root/.st${id}_disabled"
    PAUSED_BACKUP_FILE="/root/.st${id}_paused_backup"
    CLOUD_PATH="SillyTavern_${id}_Backups"
    CONFIG_FILE="$ST_DIR/config.yaml"
    # 加载用户自定义的云端目录路径（若存在，自动规范化多级路径并拦截非法路径段）
    if [ -f "$CLOUD_PATH_FILE" ]; then
        local custom_path=""
        if custom_path=$(normalize_cloud_path "$(cat "$CLOUD_PATH_FILE" 2>/dev/null)") && [ -n "$custom_path" ]; then
            CLOUD_PATH="$custom_path"
        fi
    fi
}

detect_instances() {
    INSTALLED_INSTANCES=()
    local i
    for i in $(seq 1 "$MAX_INSTANCES"); do
        if [ -f "/root/SillyTavern_${i}/config.yaml" ]; then
            INSTALLED_INSTANCES+=("$i")
        fi
    done
}

get_next_slot() {
    detect_instances
    local i j found
    for i in $(seq 1 "$MAX_INSTANCES"); do
        found=0
        for j in "${INSTALLED_INSTANCES[@]}"; do
            [ "$j" == "$i" ] && { found=1; break; }
        done
        if [ $found -eq 0 ]; then echo "$i"; return 0; fi
    done
    return 1
}

# --- 旧版实例1 迁移：/root/SillyTavern -> /root/SillyTavern_1 ---
migrate_legacy_instance1() {
    echo -e "${CYAN}>>> 开始迁移旧版实例1 ...${NC}"
    systemctl stop st.service 2>/dev/null
    systemctl disable st.service 2>/dev/null

    if ! mv /root/SillyTavern /root/SillyTavern_1; then
        error "目录迁移失败，已中止（服务保持停止状态，数据未动）"
        return 1
    fi

    # 备份目录（若新目录已存在则并入）
    if [ -d /root/st_backups ]; then
        if [ -d /root/st1_backups ]; then
            mv /root/st_backups/* /root/st1_backups/ 2>/dev/null
            rmdir /root/st_backups 2>/dev/null
        else
            mv /root/st_backups /root/st1_backups
        fi
    fi

    # 标记文件
    [ -f /root/.last_backup_time ]   && mv /root/.last_backup_time /root/.last_backup_time_st1
    [ -f /root/.st_cloud_path ]      && mv /root/.st_cloud_path /root/.st1_cloud_path
    [ -f /root/.st_active_remote ]   && mv /root/.st_active_remote /root/.st1_active_remote
    [ -f /root/.st_local_keep_days ] && mv /root/.st_local_keep_days /root/.st1_local_keep_days
    [ -f /root/.st_note ]            && mv /root/.st_note /root/.st1_note
    [ -f /root/.st_disabled ]        && mv /root/.st_disabled /root/.st1_disabled
    [ -f /root/.st_paused_backup ]   && mv /root/.st_paused_backup /root/.st1_paused_backup
    [ -f /etc/caddy/.st_domain ]     && mv /etc/caddy/.st_domain /etc/caddy/.st1_domain

    # 迁移 rclone remote: st-gdrive -> st1-gdrive, st-onedrive -> st1-onedrive
    if command -v rclone &> /dev/null; then
        local cur_remotes rconf rtype
        cur_remotes=$(rclone listremotes 2>/dev/null)
        rconf="${RCLONE_CONFIG:-$(rclone config file 2>/dev/null | awk 'NF{line=$0} END{print line}')}"
        [ -z "$rconf" ] && rconf="/root/.config/rclone/rclone.conf"
        for rtype in gdrive onedrive; do
            if echo "$cur_remotes" | grep -qx "st-${rtype}:" && ! echo "$cur_remotes" | grep -qx "st1-${rtype}:"; then
                if ! rclone config rename "st-${rtype}" "st1-${rtype}" </dev/null >/dev/null 2>&1; then
                    if [ -f "$rconf" ]; then
                        RTYPE="$rtype" perl -pi -e 's/^\h*\[st-\Q$ENV{RTYPE}\E\]\h*$/[st1-$ENV{RTYPE}]/' "$rconf"
                    fi
                elif [ -f "$rconf" ] && grep -qE "^\s*\[st-${rtype}\]\s*$" "$rconf" 2>/dev/null; then
                    RTYPE="$rtype" perl -pi -e 's/^\h*\[st-\Q$ENV{RTYPE}\E\]\h*$/[st1-$ENV{RTYPE}]/' "$rconf"
                fi
            fi
        done
    fi

    # 修正活跃云盘标记文件中的旧名称 (st-gdrive -> st1-gdrive / st-onedrive -> st1-onedrive)
    if [ -f /root/.st1_active_remote ]; then
        sed -i -E 's/^st-(gdrive|onedrive)$/st1-\1/' /root/.st1_active_remote
    fi

    # 定时任务迁移：st.service -> st1.service，旧版无编号 --cloud-backup / --local-backup -> $ST_BIN --*-backup 1
    local old_cron
    if old_cron=$(crontab -l 2>/dev/null) && [ -n "$old_cron" ]; then
        local has_cb1=0 has_lb1=0
        if printf '%s\n' "$old_cron" | awk '$0 !~ /^[[:space:]]*#/ && $0 ~ /--cloud-backup[ \t]+1[ \t]*$/ { found=1 } END { exit !found }'; then
            has_cb1=1
        fi
        if printf '%s\n' "$old_cron" | awk '$0 !~ /^[[:space:]]*#/ && $0 ~ /--local-backup[ \t]+1[ \t]*$/ { found=1 } END { exit !found }'; then
            has_lb1=1
        fi
        printf '%s\n' "$old_cron" | awk -v st_bin="$ST_BIN" -v has_cb1="$has_cb1" -v has_lb1="$has_lb1" '
            /^[[:space:]]*#/ { print; next }
            {
                if ($0 ~ /systemctl[[:space:]]+(try-)?restart[[:space:]]+st\.service([[:space:]]|$)/) {
                    gsub(/systemctl[[:space:]]+(try-)?restart[[:space:]]+st\.service([[:space:]]|$)/, "systemctl try-restart st1.service ")
                    sub(/[[:space:]]+$/, "")
                }
                if ($0 ~ /--cloud-backup[ \t]*$/) {
                    if (has_cb1 == 1) { next }
                    if ($1 ~ /^@/ && NF >= 3) {
                        print $1, st_bin " --cloud-backup 1"
                        has_cb1 = 1
                        next
                    }
                    if (NF >= 6) {
                        print $1, $2, $3, $4, $5, st_bin " --cloud-backup 1"
                        has_cb1 = 1
                        next
                    }
                }
                if ($0 ~ /--local-backup[ \t]*$/) {
                    if (has_lb1 == 1) { next }
                    if ($1 ~ /^@/ && NF >= 3) {
                        print $1, st_bin " --local-backup 1"
                        has_lb1 = 1
                        next
                    }
                    if (NF >= 6) {
                        print $1, $2, $3, $4, $5, st_bin " --local-backup 1"
                        has_lb1 = 1
                        next
                    }
                }
                print
            }
        ' | crontab - 2>/dev/null
    fi

    # 旧服务文件移除，按新路径重建 st1.service
    rm -f /etc/systemd/system/st.service
    load_instance 1
    install_service_file
    systemctl enable "$SERVICE_NAME" >/dev/null 2>&1
    rm -f "$DISABLED_FLAG_FILE"
    systemctl start "$SERVICE_NAME"
    sleep 2
    if check_status; then
        success "迁移完成：/root/SillyTavern_1 (st1.service) 已启动"
        info "现在 /root/SillyTavern 路径已空出，可供单实例 st 版使用"
    else
        error "迁移完成但服务未能启动，请查看下方报错或主菜单 [8]："
        show_startup_failure_logs
    fi
    read -p "按回车继续..."
}

# 启动时检测是否存在待迁移的旧版实例1（仅交互模式下询问）
check_legacy_instance1() {
    [ -d /root/SillyTavern_1 ] && return
    [ -f /root/.stx_no_migrate ] && return
    [ -f /root/SillyTavern/config.yaml ] || return

    clear
    echo -e "=============================================================="
    echo -e "   检测到 /root/SillyTavern 存在已安装的酒馆"
    echo -e "=============================================================="
    echo -e "它可能是 ${CYAN}旧版 stx 的实例1${NC}，也可能是 ${CYAN}单实例 st 版${NC} 的安装。"
    echo -e ""
    echo -e "本版本起，stx 的实例1 使用独立路径 ${GREEN}/root/SillyTavern_1${NC}，"
    echo -e "${GREEN}/root/SillyTavern${NC} 完全留给单实例 st 版。"
    echo -e "--------------------------------------------------------------"
    echo -e "  1. 这是旧版 stx 的实例1 —— ${YELLOW}迁移${NC}到 /root/SillyTavern_1"
    echo -e "     (目录/服务/备份/定时任务整体搬迁，数据不变)"
    echo -e "  2. 这是单实例 st 版 —— ${YELLOW}不迁移${NC}，stx 以后不管它"
    echo -e "     (本提示不再出现)"
    echo -e "=============================================================="
    read -p " 请选择 [1/2]: " mig
    case "$mig" in
        1) migrate_legacy_instance1 ;;
        2) touch /root/.stx_no_migrate
           info "已记录：/root/SillyTavern 归单实例 st 版管理"
           sleep 1 ;;
        *) warn "未选择，本次跳过（下次启动会再询问）"; sleep 1 ;;
    esac
}

# --- 辅助函数 ---
info()    { echo -e "${BLUE}[INFO]${NC} $1"; }
success() { echo -e "${GREEN}[OK]${NC} $1"; }
warn()    { echo -e "${YELLOW}[WARN]${NC} $1"; }
error()   { echo -e "${RED}[ERR]${NC} $1"; }

setup_command() {
    local src="${BASH_SOURCE[0]:-$0}"
    [ -f "$src" ] || return
    local self
    self=$(readlink -f "$src" 2>/dev/null)
    [ -z "$self" ] || [ ! -f "$self" ] && return
    [ "$self" == "$ST_BIN" ] && return

    # 校验文件头部确实是本脚本（防止 curl ... | bash 时将 /usr/bin/bash 误拷到 /usr/local/bin/stx）
    if ! head -n 10 "$self" 2>/dev/null | grep -q "SillyTavern"; then
        return
    fi

    if ! cmp -s "$self" "$ST_BIN" 2>/dev/null; then
        mkdir -p "$(dirname "$ST_BIN")"
        rm -f "$ST_BIN"
        cp -f "$self" "$ST_BIN"
        chmod +x "$ST_BIN"
        info "脚本已安装/更新到 $ST_BIN，之后随时输入 stx 即可使用"
    fi
}

# --- 在线更新 stx 脚本自身 ---
update_script_online() {
    local mode="${1:-menu}"
    local auto_yes="${2:-}"
    if ! command -v curl &>/dev/null; then
        check_dependencies
    fi

    local fetch_url="$STX_RAW_URL"
    if [[ "$fetch_url" =~ ^https?:// ]]; then
        if [[ "$fetch_url" == *\?* ]]; then
            fetch_url="${fetch_url}&t=$(date +%s)"
        else
            fetch_url="${fetch_url}?t=$(date +%s)"
        fi
    fi

    info "正在从官方源检查最新 stx 脚本..."
    local tmp_script
    tmp_script=$(mktemp)
    if ! curl -fsSL --connect-timeout 10 --max-time 30 "$fetch_url" -o "$tmp_script" || [ ! -s "$tmp_script" ]; then
        rm -f "$tmp_script"
        error "下载最新脚本失败，请检查服务器到 GitHub 的网络连接"
        return 1
    fi

    # 校验脚本头特征与 bash 语法完整性，防止网络异常拉取到错误页面覆盖损坏本地命令
    if ! head -n 5 "$tmp_script" 2>/dev/null | grep -q "^#!/bin/bash" || \
       ! grep -q "SillyTavern 管理脚本 (stx)" "$tmp_script" 2>/dev/null || \
       ! grep -q "load_instance()" "$tmp_script" 2>/dev/null || \
       ! bash -n "$tmp_script" >/dev/null 2>&1; then
        rm -f "$tmp_script"
        error "下载的脚本校验未通过（内容不完整或语法异常），已中止更新，原脚本未受影响"
        return 1
    fi

    local remote_ver=""
    remote_ver=$(awk -F'- ' '/SillyTavern 管理脚本 \(stx\) - v/{print $2; exit}' "$tmp_script" | awk '{print $1}')

    local compare_target="$ST_BIN"
    local src_self=""
    src_self=$(readlink -f "${BASH_SOURCE[0]:-$0}" 2>/dev/null || true)
    if [ ! -f "$compare_target" ] && [ -n "$src_self" ] && [ -f "$src_self" ]; then
        compare_target="$src_self"
    fi

    if [ -f "$compare_target" ] && cmp -s "$tmp_script" "$compare_target" 2>/dev/null; then
        rm -f "$tmp_script"
        success "当前已是最新版本 (${remote_ver:-$STX_VERSION})，无需更新"
        return 0
    fi

    echo -e "当前版本: ${YELLOW}${STX_VERSION}${NC}  ->  云端最新: ${GREEN}${remote_ver:-最新版}${NC}"
    if [ "$auto_yes" != "-y" ] && [ "$auto_yes" != "--yes" ]; then
        local up_ans=""
        read -p "确认立即更新脚本? [Y/n] (默认 Y): " up_ans
        if [[ "$up_ans" =~ ^[nN]$ ]]; then
            rm -f "$tmp_script"
            info "已取消脚本更新"
            return 0
        fi
    fi

    mkdir -p "$(dirname "$ST_BIN")"
    chmod 755 "$tmp_script"
    if ! mv -f "$tmp_script" "$ST_BIN"; then
        rm -f "$tmp_script"
        error "写入 $ST_BIN 失败"
        return 1
    fi

    # 若用户从本地独立脚本文件直接启动且该文件可写，同步更新避免下次误跑旧副本
    if [ -n "$src_self" ] && [ -f "$src_self" ] && [ "$src_self" != "$ST_BIN" ] && head -n 10 "$src_self" 2>/dev/null | grep -q "SillyTavern"; then
        cp -f "$ST_BIN" "$src_self" 2>/dev/null && chmod 755 "$src_self" 2>/dev/null || true
    fi

    if [ "$mode" == "cli" ]; then
        success "stx 已更新至 ${remote_ver:-最新版} ($ST_BIN)"
        return 0
    fi

    success "stx 已更新至 ${remote_ver:-最新版}，正在重新加载新版本界面..."
    sleep 1
    if [ -n "${CURRENT_INSTANCE:-}" ] && [ -f "/root/SillyTavern_${CURRENT_INSTANCE}/config.yaml" ]; then
        exec "$ST_BIN" "$CURRENT_INSTANCE"
    else
        exec "$ST_BIN"
    fi
}

# --- 时区转换辅助函数（cron 用系统本地时间触发，但 UI 统一按北京时间）---
bj_to_local_hour() {
    local bj_h="$1"
    [[ "$bj_h" =~ ^[0-9]+$ ]] && bj_h="$((10#$bj_h))"
    local epoch result
    epoch=$(TZ="$BJ_TZ" date -d "today ${bj_h}:00" "+%s" 2>/dev/null)
    [ -z "$epoch" ] && { echo "$bj_h"; return; }
    result=$(date -d "@$epoch" "+%H" 2>/dev/null)
    [ -z "$result" ] && result="$bj_h"
    echo "$((10#$result))"
}

local_to_bj_hour() {
    local local_h="$1"
    [[ "$local_h" =~ ^[0-9]+$ ]] && local_h="$((10#$local_h))"
    local epoch result
    epoch=$(date -d "today ${local_h}:00" "+%s" 2>/dev/null)
    [ -z "$epoch" ] && { echo "$local_h"; return; }
    result=$(TZ="$BJ_TZ" date -d "@$epoch" "+%H" 2>/dev/null)
    [ -z "$result" ] && result="$local_h"
    echo "$((10#$result))"
}

cron_line_to_bj_hour() {
    local cline="$1"
    local f1 f2
    f1=$(echo "$cline" | awk '{print $1}')
    f2=$(echo "$cline" | awk '{print $2}')
    if [[ "$f1" == @* ]]; then
        local_to_bj_hour 0
    elif [[ "$f2" =~ ^[0-9]+$ ]] && [ "$((10#$f2))" -le 23 ]; then
        local_to_bj_hour "$f2"
    else
        echo "4"
    fi
}

cron_line_to_minute() {
    local cline="$1"
    local f1
    f1=$(echo "$cline" | awk '{print $1}')
    if [[ "$f1" == @* ]]; then
        echo "0"
    elif [[ "$f1" =~ ^[0-9]+$ ]] && [ "$((10#$f1))" -le 59 ]; then
        echo "$((10#$f1))"
    else
        echo "0"
    fi
}

cron_line_to_bj_time() {
    local cline="$1"
    local h m
    h=$(cron_line_to_bj_hour "$cline")
    m=$(cron_line_to_minute "$cline")
    printf '%d:%02d' "$h" "$m"
}

check_status() {
    systemctl is-active --quiet "$SERVICE_NAME" 2>/dev/null
}

# 判断当前实例是否已被设为禁用开机自启（停用封存态）
is_autostart_disabled() {
    local en_state
    en_state=$(systemctl is-enabled "$SERVICE_NAME" 2>/dev/null || true)
    case "$en_state" in
        disabled|masked) return 0 ;;
        enabled|enabled-runtime|static|indirect|generated) return 1 ;;
    esac
    [ -f "${DISABLED_FLAG_FILE:-/root/.st${CURRENT_INSTANCE}_disabled}" ] && return 0
    return 1
}

get_instance_status_badge() {
    if check_status; then
        if is_autostart_disabled; then
            echo "${GREEN}● 运行中${NC} ${YELLOW}(未开自启)${NC}"
        else
            echo "${GREEN}● 运行中${NC}"
        fi
    else
        if is_autostart_disabled; then
            echo "${YELLOW}● 已停用 (不自启)${NC}"
        else
            echo "${RED}● 已停止${NC}"
        fi
    fi
}

show_startup_failure_logs() {
    if command -v journalctl &>/dev/null; then
        echo -e "${YELLOW}--- 最近 15 行服务日志 ($SERVICE_NAME) ---${NC}"
        journalctl -u "$SERVICE_NAME" -n 15 --no-pager 2>/dev/null || true
        echo -e "${YELLOW}------------------------------------------${NC}"
    fi
}

# --- Node / npm 路径解析（优先定位 v24+，避免旧版 nvm 路径劫持）---
resolve_node_bin() {
    local cand ver
    for cand in "/usr/bin/node" "$(command -v node 2>/dev/null)" "/usr/local/bin/node" "$(command -v nodejs 2>/dev/null)"; do
        [ -n "$cand" ] && [ -x "$cand" ] || continue
        ver=$("$cand" -v 2>/dev/null | sed 's/^v//;s/\..*//')
        if [[ "$ver" =~ ^[0-9]+$ ]] && [ "$ver" -ge 24 ]; then
            echo "$cand"
            return 0
        fi
    done
    for cand in "/usr/bin/node" "$(command -v node 2>/dev/null)" "$(command -v nodejs 2>/dev/null)"; do
        if [ -n "$cand" ] && [ -x "$cand" ]; then
            echo "$cand"
            return 0
        fi
    done
    echo "/usr/bin/node"
}

get_node_major() {
    local nbin ver
    nbin=$(resolve_node_bin)
    [ -x "$nbin" ] || { echo ""; return; }
    ver=$("$nbin" -v 2>/dev/null | sed 's/^v//;s/\..*//')
    [[ "$ver" =~ ^[0-9]+$ ]] && echo "$ver" || echo ""
}

resolve_npm_bin() {
    local nbin ndir
    nbin=$(resolve_node_bin)
    ndir=$(dirname "$nbin")
    if [ -x "$ndir/npm" ]; then
        echo "$ndir/npm"
    elif command -v npm &>/dev/null; then
        command -v npm
    else
        echo "/usr/bin/npm"
    fi
}

# 在指定目录运行 npm，强制前置绑定选定的 Node v24 目录至 PATH（防止 /usr/local/bin/node 旧版通过 env 劫持 npm）
run_npm_in_dir() {
    local target_dir="$1"
    shift
    local nbin ndir npm_bin
    nbin=$(resolve_node_bin)
    ndir=$(dirname "$nbin")
    npm_bin=$(resolve_npm_bin)
    (
        cd "$target_dir" || exit 1
        PATH="${ndir}:$PATH" "$npm_bin" "$@"
    )
}

ensure_node_24() {
    local node_major
    node_major=$(get_node_major)
    if [ -z "$node_major" ] || [ "$node_major" -lt 24 ]; then
        info "正在安装/升级 Node.js v24..."
        if ! curl -fsSL https://deb.nodesource.com/setup_24.x | bash - > /tmp/node_setup.log 2>&1; then
            error "Node 源配置失败，详情请查看报错日志：cat /tmp/node_setup.log"
            return 1
        fi
        if ! DEBIAN_FRONTEND=noninteractive apt-get install -y nodejs -qq; then
            error "Node.js 安装失败"
            return 1
        fi
        hash -r 2>/dev/null
    fi
    return 0
}

# --- YAML 安全精准编辑（避免误伤 browserLaunch.port 与 requestProxy.username/password）---
update_config_port() {
    local port="$1"
    [ -f "$CONFIG_FILE" ] || return 1
    PORT_VAL="$port" perl -pi -e 's/^port:\h*.*/port: $ENV{PORT_VAL}/' "$CONFIG_FILE"
}

init_config_defaults() {
    [ -f "$CONFIG_FILE" ] || return 1
    perl -pi -e '
        s/^listen:\s*false\b/listen: true/;
        s/^whitelistMode:\s*true\b/whitelistMode: false/;
        s/^basicAuthMode:\s*false\b/basicAuthMode: true/;
        if (/^browserLaunch:\s*(#.*)?$/) { $in_bl = 1; }
        elsif (/^\S/) { $in_bl = 0; }
        elsif ($in_bl) {
            s/^(\s*enabled:\s*)true\b/${1}false/;
        }
    ' "$CONFIG_FILE"
}

update_config_auth() {
    local user="$1"
    local pass="$2"
    [ -f "$CONFIG_FILE" ] || return 1
    perl -pi -e 's/^basicAuthMode:\s*false\b/basicAuthMode: true/' "$CONFIG_FILE"
    ST_USER="$user" ST_PASS="$pass" perl -pi -e '
        BEGIN {
            $u = $ENV{ST_USER}; $u =~ s/(["\\])/\\$1/g;
            $p = $ENV{ST_PASS}; $p =~ s/(["\\])/\\$1/g;
        }
        if (/^basicAuthUser:\s*(#.*)?$/) { $in_auth = 1; }
        elsif (/^\S/) { $in_auth = 0; }
        elsif ($in_auth) {
            s/^(\h*username:\h*).*/${1}"$u"/;
            s/^(\h*password:\h*).*/${1}"$p"/;
        }
    ' "$CONFIG_FILE"
}

# --- 云备份与本地定时备份 cron 条目管理（按 "--cloud-backup N" / "--local-backup N" 尾部标记匹配）---
# 注意：无编号的 "--cloud-backup" / "--local-backup" 条目属于单实例 st 版，本脚本一律不碰
get_cloud_cron_line() {
    local n="$1"
    crontab -l 2>/dev/null | awk -v n="$n" '
        $0 !~ /^[[:space:]]*#/ && $0 ~ ("--cloud-backup[ \t]+" n "[ \t]*$") { print; exit }
    '
}

clean_cloud_cron() {
    local n="$1"
    local existing
    existing=$(crontab -l 2>/dev/null) || return 0
    [ -z "$existing" ] && return 0
    printf '%s\n' "$existing" | awk -v n="$n" '
        $0 !~ /^[[:space:]]*#/ && $0 ~ ("--cloud-backup[ \t]+" n "[ \t]*$") { next }
        { print }
    ' | crontab - 2>/dev/null
}

get_local_cron_line() {
    local n="$1"
    crontab -l 2>/dev/null | awk -v n="$n" '
        $0 !~ /^[[:space:]]*#/ && $0 ~ ("--local-backup[ \t]+" n "[ \t]*$") { print; exit }
    '
}

clean_local_cron() {
    local n="$1"
    local existing
    existing=$(crontab -l 2>/dev/null) || return 0
    [ -z "$existing" ] && return 0
    printf '%s\n' "$existing" | awk -v n="$n" '
        $0 !~ /^[[:space:]]*#/ && $0 ~ ("--local-backup[ \t]+" n "[ \t]*$") { next }
        { print }
    ' | crontab - 2>/dev/null
}

# --- 定时重启 cron 条目管理（统一采用 try-restart，仅重启运行中实例，不唤醒已停用实例）---
# 注意：仅匹配带编号的 stN.service，绝不触碰单实例版的 st.service
get_restart_cron_line() {
    local n="$1"
    crontab -l 2>/dev/null | awk -v n="$n" '
        $0 !~ /^[[:space:]]*#/ && $0 ~ ("systemctl[[:space:]]+(try-)?restart[[:space:]]+st" n "\\.service([[:space:]]|$)") { print; exit }
    '
}

clean_restart_cron() {
    local n="$1"
    local existing
    existing=$(crontab -l 2>/dev/null) || return 0
    [ -z "$existing" ] && return 0
    printf '%s\n' "$existing" | awk -v n="$n" '
        $0 !~ /^[[:space:]]*#/ && $0 ~ ("systemctl[[:space:]]+(try-)?restart[[:space:]]+st" n "\\.service([[:space:]]|$)") { next }
        { print }
    ' | crontab - 2>/dev/null
}

upgrade_legacy_restart_crons() {
    command -v crontab &>/dev/null || return 0
    local existing
    existing=$(crontab -l 2>/dev/null) || return 0
    [ -z "$existing" ] && return 0
    if ! printf '%s\n' "$existing" | awk '
        $0 !~ /^[[:space:]]*#/ && $0 ~ /systemctl[[:space:]]+restart[[:space:]]+st[0-9]+\.service([[:space:]]|$)/ { found=1 }
        END { exit !found }
    '; then
        return 0
    fi
    printf '%s\n' "$existing" | awk '
        $0 !~ /^[[:space:]]*#/ && $0 ~ /systemctl[[:space:]]+try-restart[[:space:]]+st[0-9]+\.service([[:space:]]|$)/ {
            tmp = $0
            sub(/^.*systemctl[[:space:]]+try-restart[[:space:]]+st/, "", tmp)
            sub(/\.service.*$/, "", tmp)
            has_try[tmp] = 1
        }
        { lines[++cnt] = $0 }
        END {
            for (i = 1; i <= cnt; i++) {
                line = lines[i]
                if (line !~ /^[[:space:]]*#/ && line ~ /systemctl[[:space:]]+restart[[:space:]]+st[0-9]+\.service([[:space:]]|$)/) {
                    tmp = line
                    sub(/^.*systemctl[[:space:]]+restart[[:space:]]+st/, "", tmp)
                    sub(/\.service.*$/, "", tmp)
                    if (has_try[tmp]) {
                        continue
                    }
                    sub(/systemctl[[:space:]]+restart[[:space:]]+st/, "systemctl try-restart st", line)
                    has_try[tmp] = 1
                }
                print line
            }
        }
    ' | crontab - 2>/dev/null
}

get_paused_backup_time() {
    local target_mode="$1"
    local pfile="${PAUSED_BACKUP_FILE:-/root/.st${CURRENT_INSTANCE}_paused_backup}"
    [ -r "$pfile" ] || return 0
    local p_mode p_bh p_min
    while read -r p_mode p_bh p_min _; do
        [ "$p_mode" == "$target_mode" ] || continue
        if [[ "$p_bh" =~ ^[0-9]+$ ]] && [[ "$p_min" =~ ^[0-9]+$ ]] && \
           [ "$((10#$p_bh))" -le 23 ] && [ "$((10#$p_min))" -le 59 ]; then
            printf '%d:%02d' "$((10#$p_bh))" "$((10#$p_min))"
            return 0
        fi
    done < "$pfile"
}

clear_paused_backup_mode() {
    local target_mode="${1:-all}"
    local pfile="${PAUSED_BACKUP_FILE:-/root/.st${CURRENT_INSTANCE}_paused_backup}"
    [ -f "$pfile" ] || return 0
    if [ "$target_mode" == "all" ]; then
        rm -f "$pfile"
        return 0
    fi
    local kept="" line p_mode
    while IFS= read -r line; do
        [ -z "$line" ] && continue
        p_mode="${line%% *}"
        [ "$p_mode" == "$target_mode" ] && continue
        kept+="${line}"$'\n'
    done < "$pfile"
    if [ -n "$kept" ]; then
        printf '%s' "$kept" > "$pfile"
    else
        rm -f "$pfile"
    fi
}

prompt_restore_paused_backup() {
    local pfile="${PAUSED_BACKUP_FILE:-/root/.st${CURRENT_INSTANCE}_paused_backup}"
    [ -s "$pfile" ] || { rm -f "$pfile" 2>/dev/null; return 0; }

    local -a pend_modes=() pend_bhs=() pend_mins=()
    local desc_list="" p_mode p_bh p_min t_disp
    while read -r p_mode p_bh p_min _; do
        [[ "$p_mode" == "local" || "$p_mode" == "cloud" ]] || continue
        [[ "$p_bh" =~ ^[0-9]+$ && "$p_min" =~ ^[0-9]+$ ]] || continue
        p_bh=$((10#$p_bh))
        p_min=$((10#$p_min))
        [ "$p_bh" -le 23 ] && [ "$p_min" -le 59 ] || continue

        if [ "$p_mode" == "local" ] && [ -n "$(get_local_cron_line "$CURRENT_INSTANCE")" ]; then
            continue
        fi
        if [ "$p_mode" == "cloud" ] && [ -n "$(get_cloud_cron_line "$CURRENT_INSTANCE")" ]; then
            continue
        fi

        pend_modes+=("$p_mode")
        pend_bhs+=("$p_bh")
        pend_mins+=("$p_min")
        t_disp=$(printf '%d:%02d' "$p_bh" "$p_min")
        [ -n "$desc_list" ] && desc_list="${desc_list} + "
        if [ "$p_mode" == "local" ]; then
            desc_list="${desc_list}本地定时备份 (每天 ${t_disp} 北京时间，保留 $(get_local_keep_days) 天)"
        else
            desc_list="${desc_list}云端定时备份 (每天 ${t_disp} 北京时间，云盘全量 / 本地保留 $(get_local_keep_days) 天)"
        fi
    done < "$pfile"

    if [ ${#pend_modes[@]} -eq 0 ]; then
        rm -f "$pfile"
        return 0
    fi

    echo -e "${CYAN}检测到停用前曾暂停本实例的每日定时备份：${desc_list}${NC}"
    local res_ans=""
    read -p "是否同步恢复上述每日定时备份? [Y/n] (默认 Y): " res_ans
    if [[ "$res_ans" =~ ^[nN]$ ]]; then
        rm -f "$pfile"
        info "未恢复定时备份（后续如需开启可随时前往主菜单 [9. 数据备份与恢复] 设置）"
        return 0
    fi

    command -v crontab &>/dev/null || check_dependencies
    local idx m bh mn h_loc t_str
    for ((idx=0; idx<${#pend_modes[@]}; idx++)); do
        m="${pend_modes[$idx]}"
        bh="${pend_bhs[$idx]}"
        mn="${pend_mins[$idx]}"
        h_loc=$(bj_to_local_hour "$bh")
        t_str=$(printf '%d:%02d' "$bh" "$mn")
        if [ "$m" == "local" ]; then
            clean_local_cron "$CURRENT_INSTANCE"
            (crontab -l 2>/dev/null; echo "$mn $h_loc * * * $ST_BIN --local-backup $CURRENT_INSTANCE") | crontab -
            success "已恢复实例 $CURRENT_INSTANCE 本地定时备份：每天 ${t_str} (北京时间)，保留 $(get_local_keep_days) 天"
        elif [ "$m" == "cloud" ]; then
            if [ -n "$(get_rclone_remote)" ]; then
                clean_cloud_cron "$CURRENT_INSTANCE"
                (crontab -l 2>/dev/null; echo "$mn $h_loc * * * $ST_BIN --cloud-backup $CURRENT_INSTANCE") | crontab -
                success "已恢复实例 $CURRENT_INSTANCE 云端定时备份：每天 ${t_str} (北京时间)（云盘全量保留，本地保留 $(get_local_keep_days) 天）"
            else
                warn "实例 $CURRENT_INSTANCE 当前无可用云盘配置，无法直接恢复云端上传"
                local fb_ans=""
                read -p "是否改为恢复为「纯本地定时备份」(每天 ${t_str} 北京时间，保留 $(get_local_keep_days) 天)? [Y/n] (默认 Y): " fb_ans
                if [[ ! "$fb_ans" =~ ^[nN]$ ]]; then
                    clean_local_cron "$CURRENT_INSTANCE"
                    (crontab -l 2>/dev/null; echo "$mn $h_loc * * * $ST_BIN --local-backup $CURRENT_INSTANCE") | crontab -
                    adopt_local_cloud_backups 0
                    success "已改为恢复纯本地定时备份：每天 ${t_str} (北京时间)"
                fi
            fi
        fi
    done
    rm -f "$pfile"
    return 0
}

start_current_instance() {
    if ! check_status; then
        systemctl enable "$SERVICE_NAME" >/dev/null 2>&1
        rm -f "$DISABLED_FLAG_FILE"
        systemctl start "$SERVICE_NAME"
        sleep 2
        if check_status; then
            success "实例 $CURRENT_INSTANCE 启动成功（已开启开机自启）"
            prompt_restore_paused_backup
            return 0
        else
            error "启动失败，请查看下方报错或主菜单 [8]："
            show_startup_failure_logs
            return 1
        fi
    else
        if is_autostart_disabled; then
            systemctl enable "$SERVICE_NAME" >/dev/null 2>&1
            rm -f "$DISABLED_FLAG_FILE"
            success "实例 $CURRENT_INSTANCE 已在运行，已同步恢复开机自启"
        else
            warn "实例 $CURRENT_INSTANCE 已在运行"
        fi
        prompt_restore_paused_backup
        return 0
    fi
}

stop_current_instance() {
    systemctl stop "$SERVICE_NAME" 2>/dev/null
    systemctl disable "$SERVICE_NAME" >/dev/null 2>&1
    touch "$DISABLED_FLAG_FILE" 2>/dev/null || true
    upgrade_legacy_restart_crons
    success "实例 $CURRENT_INSTANCE 已停止并禁用开机自启（定时重启任务不会唤醒已停用实例）"

    local stop_lc stop_cc
    stop_lc=$(get_local_cron_line "$CURRENT_INSTANCE")
    stop_cc=$(get_cloud_cron_line "$CURRENT_INSTANCE")
    if [ -n "$stop_lc" ] || [ -n "$stop_cc" ]; then
        local stop_sched_desc=""
        [ -n "$stop_lc" ] && stop_sched_desc="本地定时备份 (每天 $(cron_line_to_bj_time "$stop_lc"))"
        if [ -n "$stop_cc" ]; then
            [ -n "$stop_sched_desc" ] && stop_sched_desc="${stop_sched_desc} + "
            stop_sched_desc="${stop_sched_desc}云端定时备份 (每天 $(cron_line_to_bj_time "$stop_cc"))"
        fi
        echo -e "${YELLOW}检测到本实例开启了每日定时备份：${stop_sched_desc}${NC}"
        local pause_bk=""
        read -p "停用期间是否一并暂停每日定时备份（下次启动时提示恢复，已有备份保留不删）? [y/N] (默认 N 保留): " pause_bk
        if [[ "$pause_bk" =~ ^[yY]$ ]]; then
            local tmp_paused="" p_bh p_min
            if [ -n "$stop_lc" ]; then
                p_bh=$(cron_line_to_bj_hour "$stop_lc")
                p_min=$(cron_line_to_minute "$stop_lc")
                tmp_paused+="local ${p_bh} ${p_min}"$'\n'
            fi
            if [ -n "$stop_cc" ]; then
                p_bh=$(cron_line_to_bj_hour "$stop_cc")
                p_min=$(cron_line_to_minute "$stop_cc")
                tmp_paused+="cloud ${p_bh} ${p_min}"$'\n'
            fi
            printf '%s' "$tmp_paused" > "$PAUSED_BACKUP_FILE"
            [ -n "$stop_lc" ] && clean_local_cron "$CURRENT_INSTANCE"
            [ -n "$stop_cc" ] && clean_cloud_cron "$CURRENT_INSTANCE"
            success "已暂停实例 $CURRENT_INSTANCE 的每日定时备份（下次启动时将提示一键恢复，历史备份包均完整保留）"
        else
            info "已保留每日定时备份任务"
        fi
    elif [ -s "$PAUSED_BACKUP_FILE" ]; then
        info "本实例的每日定时备份处于已暂停状态（重新启动实例时将提示一键恢复）"
    fi
}

get_local_keep_days() {
    local days="$DEFAULT_LOCAL_KEEP_DAYS"
    local rfile="${LOCAL_RETENTION_FILE:-/root/.st${CURRENT_INSTANCE}_local_keep_days}"
    if [ -r "$rfile" ]; then
        local raw_d=""
        raw_d=$(tr -d '\r\n[:space:]' < "$rfile" 2>/dev/null)
        if [[ "$raw_d" =~ ^[0-9]+$ ]]; then
            raw_d=$((10#$raw_d))
            if [ "$raw_d" -ge 1 ] && [ "$raw_d" -le "$MAX_LOCAL_KEEP_DAYS" ]; then
                days="$raw_d"
            fi
        fi
    fi
    echo "$days"
}

# --- 端口冲突检测（其它 stx 实例 + 单实例 st 版 + ss 实时监听端口）---
# 返回 0 表示冲突（stdout 输出原因），返回 1 表示可用
check_port_conflict() {
    local port="$1"
    local i cfg p
    for i in $(seq 1 "$MAX_INSTANCES"); do
        [ "$i" == "$CURRENT_INSTANCE" ] && continue
        cfg="/root/SillyTavern_${i}/config.yaml"
        if [ -f "$cfg" ]; then
            p=$(awk '/^port:[[:space:]]*/{print $2; exit}' "$cfg" | tr -cd '0-9')
            if [ -n "$p" ] && [ "$p" == "$port" ]; then
                echo "已被实例 $i 配置占用"
                return 0
            fi
        fi
    done
    if [ -f "/root/SillyTavern/config.yaml" ]; then
        p=$(awk '/^port:[[:space:]]*/{print $2; exit}' "/root/SillyTavern/config.yaml" | tr -cd '0-9')
        if [ -n "$p" ] && [ "$p" == "$port" ]; then
            echo "已被单实例版 (/root/SillyTavern) 配置占用"
            return 0
        fi
    fi
    local self_running_port=""
    if [ -f "$CONFIG_FILE" ] && check_status; then
        self_running_port=$(get_st_port)
    fi
    if [ "$port" != "$self_running_port" ] && command -v ss &>/dev/null; then
        if ss -tuln 2>/dev/null | awk 'NR>1 {print $5}' | grep -qE "(^|[:.])${port}$"; then
            echo "已被本机其它运行中的服务监听占用"
            return 0
        fi
    fi
    return 1
}

# --- Caddy 安全块操作（剥离双引号/反引号字面量与 # 注释的花括号深度计数，支持 tls{} 等嵌套块）---
caddy_strip_block() {
    local file="$1"
    local domain="$2"
    [ -f "$file" ] || return 1
    awk -v target="$domain" '
        function skeleton_line(s,   i, n, c, prev, in_dq, in_bt, esc, out) {
            n = length(s); in_dq = 0; in_bt = 0; esc = 0; out = ""
            for (i = 1; i <= n; i++) {
                c = substr(s, i, 1)
                if (in_dq) {
                    if (esc) { esc = 0 }
                    else if (c == "\\") { esc = 1 }
                    else if (c == "\"") { in_dq = 0; out = out "\"" }
                } else if (in_bt) {
                    if (c == "`") { in_bt = 0; out = out "`" }
                } else {
                    if (c == "\"") { in_dq = 1; out = out "\"" }
                    else if (c == "`") { in_bt = 1; out = out "`" }
                    else if (c == "#") {
                        prev = (i == 1) ? "" : substr(s, i - 1, 1)
                        if (i == 1 || prev == " " || prev == "\t") { break }
                        out = out c
                    } else { out = out c }
                }
            }
            return out
        }
        function brace_delta(sk,   i, n, c, d) {
            n = length(sk); d = 0
            for (i = 1; i <= n; i++) {
                c = substr(sk, i, 1)
                if (c == "{") d++
                else if (c == "}") d--
            }
            return d
        }
        BEGIN { in_block = 0; depth = 0; skip_blank = 0 }
        in_block == 0 {
            sk = skeleton_line($0)
            if (target != "") {
                tmp = sk
                sub(/^[[:space:]]+/, "", tmp)
                sub(/[[:space:]]+$/, "", tmp)
                if (index(tolower(tmp), tolower(target)) == 1 && index(sk, "{") > 0) {
                    after = substr(tmp, length(target) + 1, 1)
                    if (after == "" || after == " " || after == "\t" || after == "," || after == "{") {
                        in_block = 1
                        depth = brace_delta(sk)
                        if (depth <= 0) { in_block = 0; depth = 0 }
                        skip_blank = 1
                        next
                    }
                }
            }
            if (skip_blank && $0 ~ /^[[:space:]]*$/) { skip_blank = 0; next }
            skip_blank = 0
            print
            next
        }
        {
            depth += brace_delta(skeleton_line($0))
            if (depth <= 0) { in_block = 0; depth = 0 }
            next
        }
    ' "$file"
}

caddy_replace_port_in_block() {
    local file="$1"
    local domain="$2"
    local newport="$3"
    [ -f "$file" ] || return 1
    awk -v target="$domain" -v newport="$newport" '
        function skeleton_line(s,   i, n, c, prev, in_dq, in_bt, esc, out) {
            n = length(s); in_dq = 0; in_bt = 0; esc = 0; out = ""
            for (i = 1; i <= n; i++) {
                c = substr(s, i, 1)
                if (in_dq) {
                    if (esc) { esc = 0 }
                    else if (c == "\\") { esc = 1 }
                    else if (c == "\"") { in_dq = 0; out = out "\"" }
                } else if (in_bt) {
                    if (c == "`") { in_bt = 0; out = out "`" }
                } else {
                    if (c == "\"") { in_dq = 1; out = out "\"" }
                    else if (c == "`") { in_bt = 1; out = out "`" }
                    else if (c == "#") {
                        prev = (i == 1) ? "" : substr(s, i - 1, 1)
                        if (i == 1 || prev == " " || prev == "\t") { break }
                        out = out c
                    } else { out = out c }
                }
            }
            return out
        }
        function brace_delta(sk,   i, n, c, d) {
            n = length(sk); d = 0
            for (i = 1; i <= n; i++) {
                c = substr(sk, i, 1)
                if (c == "{") d++
                else if (c == "}") d--
            }
            return d
        }
        BEGIN { in_block = 0; depth = 0 }
        in_block == 0 {
            sk = skeleton_line($0)
            tmp = sk
            sub(/^[[:space:]]+/, "", tmp)
            sub(/[[:space:]]+$/, "", tmp)
            if (target != "" && index(tolower(tmp), tolower(target)) == 1 && index(sk, "{") > 0) {
                after = substr(tmp, length(target) + 1, 1)
                if (after == "" || after == " " || after == "\t" || after == "," || after == "{") {
                    in_block = 1
                    depth = brace_delta(sk)
                    line_out = $0
                    if (sk ~ /reverse_proxy[[:space:]]+(localhost|127\.0\.0\.1):[0-9]+/) {
                        gsub(/reverse_proxy[[:space:]]+(localhost|127\.0\.0\.1):[0-9]+/, "reverse_proxy localhost:" newport, line_out)
                    }
                    print line_out
                    if (depth <= 0) { in_block = 0; depth = 0 }
                    next
                }
            }
            print
            next
        }
        {
            sk = skeleton_line($0)
            line_out = $0
            if (in_block && depth > 0 && sk ~ /reverse_proxy[[:space:]]+(localhost|127\.0\.0\.1):[0-9]+/) {
                gsub(/reverse_proxy[[:space:]]+(localhost|127\.0\.0\.1):[0-9]+/, "reverse_proxy localhost:" newport, line_out)
            }
            depth += brace_delta(sk)
            if (depth <= 0) { in_block = 0; depth = 0 }
            print line_out
            next
        }
    ' "$file"
}

caddy_find_domain_by_port() {
    local file="$1"
    local port="$2"
    [ -f "$file" ] && [ -n "$port" ] || return 1
    awk -v port="$port" '
        function skeleton_line(s,   i, n, c, prev, in_dq, in_bt, esc, out) {
            n = length(s); in_dq = 0; in_bt = 0; esc = 0; out = ""
            for (i = 1; i <= n; i++) {
                c = substr(s, i, 1)
                if (in_dq) {
                    if (esc) { esc = 0 }
                    else if (c == "\\") { esc = 1 }
                    else if (c == "\"") { in_dq = 0; out = out "\"" }
                } else if (in_bt) {
                    if (c == "`") { in_bt = 0; out = out "`" }
                } else {
                    if (c == "\"") { in_dq = 1; out = out "\"" }
                    else if (c == "`") { in_bt = 1; out = out "`" }
                    else if (c == "#") {
                        prev = (i == 1) ? "" : substr(s, i - 1, 1)
                        if (i == 1 || prev == " " || prev == "\t") { break }
                        out = out c
                    } else { out = out c }
                }
            }
            return out
        }
        function brace_delta(sk,   i, n, c, d) {
            n = length(sk); d = 0
            for (i = 1; i <= n; i++) {
                c = substr(sk, i, 1)
                if (c == "{") d++
                else if (c == "}") d--
            }
            return d
        }
        BEGIN { in_block = 0; depth = 0; cur_dom = "" }
        in_block == 0 {
            sk = skeleton_line($0)
            if (index(sk, "{") > 0) {
                tmp = sk
                sub(/^[[:space:]]+/, "", tmp)
                sub(/[[:space:],{].*$/, "", tmp)
                if (tmp != "" && substr(tmp, 1, 1) != "(" && substr(tmp, 1, 1) != "{") {
                    in_block = 1
                    cur_dom = tmp
                    depth = brace_delta(sk)
                    if (sk ~ ("reverse_proxy[[:space:]]+(localhost|127\\.0\\.0\\.1):" port "([^0-9]|$)")) {
                        print cur_dom
                        exit
                    }
                    if (depth <= 0) { in_block = 0; depth = 0; cur_dom = "" }
                }
            }
            next
        }
        {
            sk = skeleton_line($0)
            if (sk ~ ("reverse_proxy[[:space:]]+(localhost|127\\.0\\.0\\.1):" port "([^0-9]|$)")) {
                print cur_dom
                exit
            }
            depth += brace_delta(sk)
            if (depth <= 0) { in_block = 0; depth = 0; cur_dom = "" }
        }
    ' "$file"
}

caddy_has_domain_block() {
    local file="$1"
    local domain="$2"
    [ -f "$file" ] && [ -n "$domain" ] || return 1
    awk -v target="${domain,,}" '
        function skeleton_line(s,   i, n, c, prev, in_dq, in_bt, esc, out) {
            n = length(s); in_dq = 0; in_bt = 0; esc = 0; out = ""
            for (i = 1; i <= n; i++) {
                c = substr(s, i, 1)
                if (in_dq) {
                    if (esc) { esc = 0 }
                    else if (c == "\\") { esc = 1 }
                    else if (c == "\"") { in_dq = 0; out = out "\"" }
                } else if (in_bt) {
                    if (c == "`") { in_bt = 0; out = out "`" }
                } else {
                    if (c == "\"") { in_dq = 1; out = out "\"" }
                    else if (c == "`") { in_bt = 1; out = out "`" }
                    else if (c == "#") {
                        prev = (i == 1) ? "" : substr(s, i - 1, 1)
                        if (i == 1 || prev == " " || prev == "\t") { break }
                        out = out c
                    } else { out = out c }
                }
            }
            return out
        }
        function brace_delta(sk,   i, n, c, d) {
            n = length(sk); d = 0
            for (i = 1; i <= n; i++) {
                c = substr(sk, i, 1)
                if (c == "{") d++
                else if (c == "}") d--
            }
            return d
        }
        BEGIN { depth = 0; found = 0 }
        depth == 0 {
            sk = skeleton_line($0)
            tmp = tolower(sk)
            sub(/^[[:space:]]+/, "", tmp)
            if (index(tmp, target) == 1 && index(sk, "{") > 0) {
                after = substr(tmp, length(target) + 1, 1)
                if (after == "" || after == " " || after == "\t" || after == "," || after == "{") {
                    found = 1
                    exit 0
                }
            }
            depth += brace_delta(sk)
            if (depth < 0) depth = 0
            next
        }
        {
            depth += brace_delta(skeleton_line($0))
            if (depth < 0) depth = 0
        }
        END { exit(found ? 0 : 1) }
    ' "$file"
}

sync_caddy_port() {
    local old_port="$1"
    local new_port="$2"
    local caddyfile="${CADDYFILE_OVERRIDE:-/etc/caddy/Caddyfile}"
    command -v caddy &> /dev/null && [ -f "$caddyfile" ] || return 0

    local st_domain=""
    if [ -f "$CADDY_DOMAIN_FILE" ]; then
        st_domain=$(cat "$CADDY_DOMAIN_FILE")
    elif [ -n "$old_port" ]; then
        st_domain=$(caddy_find_domain_by_port "$caddyfile" "$old_port")
        [ -n "$st_domain" ] && echo "$st_domain" > "$CADDY_DOMAIN_FILE"
    fi

    if [ -n "$st_domain" ] && grep -qiF "$st_domain" "$caddyfile" 2>/dev/null; then
        local tmpfile
        tmpfile=$(mktemp)
        caddy_replace_port_in_block "$caddyfile" "$st_domain" "$new_port" > "$tmpfile"
        if cmp -s "$tmpfile" "$caddyfile" 2>/dev/null; then
            rm -f "$tmpfile"
            return 0
        fi
        if caddy validate --config "$tmpfile" --adapter caddyfile > /dev/null 2>&1; then
            mv "$tmpfile" "$caddyfile" && chmod 644 "$caddyfile"
            systemctl reload caddy 2>/dev/null || systemctl restart caddy 2>/dev/null
            info "Caddy 反代已同步: $st_domain -> localhost:$new_port"
        else
            rm -f "$tmpfile"
            warn "Caddyfile 修改后验证失败，已保留原配置，请手动检查"
        fi
    fi
}

domain_used_by_other_instance() {
    local target_lc="${1,,}"
    local caddyfile="${CADDYFILE_OVERRIDE:-/etc/caddy/Caddyfile}"
    local i dfile cfg p d
    for i in $(seq 1 "$MAX_INSTANCES"); do
        [ "$i" == "$CURRENT_INSTANCE" ] && continue
        d=""
        dfile="/etc/caddy/.st${i}_domain"
        cfg="/root/SillyTavern_${i}/config.yaml"
        if [ -f "$dfile" ]; then
            d=$(tr -d '\r\n[:space:]' < "$dfile" 2>/dev/null)
        elif [ -f "$cfg" ] && [ -f "$caddyfile" ]; then
            p=$(awk '/^port:[[:space:]]*/{print $2; exit}' "$cfg" | tr -cd '0-9')
            [ -n "$p" ] && d=$(caddy_find_domain_by_port "$caddyfile" "$p")
        fi
        if [ -n "$d" ] && [ "${d,,}" == "$target_lc" ]; then
            echo "实例 $i"
            return 0
        fi
    done
    if [ -f "/etc/caddy/.st_domain" ]; then
        d=$(tr -d '\r\n[:space:]' < /etc/caddy/.st_domain 2>/dev/null)
        if [ "${d,,}" == "$target_lc" ]; then
            echo "单实例 st 版"
            return 0
        fi
    fi
    return 1
}

get_pid() {
    if check_status; then
        systemctl show --property MainPID --value "$SERVICE_NAME"
    else
        echo "0"
    fi
}

get_st_port() {
    local fallback_port=$((8000 + ${CURRENT_INSTANCE:-1}))
    if [ -f "$CONFIG_FILE" ]; then
        local port
        port=$(awk '/^port:[[:space:]]*/{print $2; exit}' "$CONFIG_FILE" | tr -cd '0-9')
        echo "${port:-$fallback_port}"
    else
        echo "$fallback_port"
    fi
}

sanitize_note() {
    RAW_NOTE="$1" perl -e '
        use strict;
        use warnings;
        my $s = defined($ENV{RAW_NOTE}) ? $ENV{RAW_NOTE} : "";
        $s =~ s/[\x00-\x1f\x7f]+//g;
        my @chars = $s =~ /([\x20-\x7e]|[\xc2-\xdf][\x80-\xbf]|\xe0[\xa0-\xbf][\x80-\xbf]|[\xe1-\xec][\x80-\xbf]{2}|\xed[\x80-\x9f][\x80-\xbf]|[\xee-\xef][\x80-\xbf]{2}|\xf0[\x90-\xbf][\x80-\xbf]{2}|[\xf1-\xf3][\x80-\xbf]{3}|\xf4[\x80-\x8f][\x80-\xbf]{2})/g;
        @chars = grep { $_ ne "\xef\xbf\xbd" && $_ ne "\xef\xbb\xbf" } @chars;
        while (@chars && ($chars[0] eq " " || $chars[0] eq "\xc2\xa0" || $chars[0] eq "\xe3\x80\x80")) { shift @chars; }
        while (@chars && ($chars[$#chars] eq " " || $chars[$#chars] eq "\xc2\xa0" || $chars[$#chars] eq "\xe3\x80\x80")) { pop @chars; }
        splice(@chars, 24) if @chars > 24;
        print join("", @chars);
    '
}

get_instance_note() {
    local note_path="${NOTE_FILE:-/root/.st${CURRENT_INSTANCE}_note}"
    [ -f "$note_path" ] || return 0
    sanitize_note "$(cat "$note_path" 2>/dev/null)"
}

get_instance_domain() {
    local caddyfile="${CADDYFILE_OVERRIDE:-/etc/caddy/Caddyfile}"
    local dom=""
    if [ -f "$CADDY_DOMAIN_FILE" ]; then
        dom=$(tr -d '\r\n[:space:]' < "$CADDY_DOMAIN_FILE" 2>/dev/null)
    elif [ -f "$caddyfile" ] && [ -f "$CONFIG_FILE" ]; then
        dom=$(caddy_find_domain_by_port "$caddyfile" "$(get_st_port)")
    fi
    echo "$dom"
}

# =================================================================
# 核心功能模块
# =================================================================

# 1. 依赖安装（含精简 Debian/Ubuntu 所需的 gnupg / unzip / ca-certificates / iproute2）
check_dependencies() {
    local pkgs=("git" "curl" "ca-certificates" "gnupg" "unzip" "openssh-client" "cron" "iproute2")
    local need_install=0 pkg
    for pkg in "${pkgs[@]}"; do
        if ! dpkg -s "$pkg" >/dev/null 2>&1; then
            need_install=1; break
        fi
    done
    if [ $need_install -eq 1 ]; then
        apt-get update -qq
        DEBIAN_FRONTEND=noninteractive apt-get install -y "${pkgs[@]}" -qq
        systemctl enable cron >/dev/null 2>&1
        systemctl start cron >/dev/null 2>&1
    fi
}

# 2. 服务配置
install_service_file() {
    local node_path node_dir
    node_path=$(resolve_node_bin)
    node_dir=$(dirname "$node_path")

    cat > "$SERVICE_FILE" <<EOF
[Unit]
Description=SillyTavern Instance $CURRENT_INSTANCE
After=network.target

[Service]
Type=simple
User=root
Environment=NODE_ENV=production
Environment="PATH=${node_dir}:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
WorkingDirectory=$ST_DIR
ExecStart=$node_path server.js
Restart=always
RestartSec=3
StandardOutput=journal
StandardError=journal

[Install]
WantedBy=multi-user.target
EOF
    systemctl daemon-reload
}

# 重装异常/中断时自动回滚原实例目录，防止中途断网丢失 config.yaml 导致实例消失
rollback_install_dir() {
    local old_dir="$1"
    local restart_svc="${2:-0}"
    rm -rf "$ST_DIR"
    if [ -n "$old_dir" ] && [ -d "$old_dir" ]; then
        mv "$old_dir" "$ST_DIR"
        warn "已自动回滚并恢复原实例目录与配置 ($ST_DIR)"
        if [ "$restart_svc" -eq 1 ]; then
            systemctl start "$SERVICE_NAME" 2>/dev/null
        fi
    fi
}

# 3. 安装 / 重装逻辑
install_st() {
    check_dependencies
    echo -e "${BLUE}>>> 开始安装实例 $CURRENT_INSTANCE ...${NC}"
    if command -v screen &> /dev/null; then screen -X -S st_session quit 2>/dev/null; fi

    local keep_data="n"
    local prev_port=""
    local was_running=0
    local old_st_dir=""
    [ -f "$CONFIG_FILE" ] && prev_port=$(get_st_port)
    check_status && was_running=1

    # 重装保护：强制无节流备份（兼容多用户模式删除了 default-user 的情况；备份失败立即中止）
    if has_user_data; then
        echo -e "${YELLOW}检测到实例 $CURRENT_INSTANCE 已有用户数据，正在执行重装前强制备份...${NC}"
        if ! create_backup_auto "force"; then
            error "重装前备份失败，为保护现有存档已中止重装！请检查磁盘空间。"
            read -p "按回车键返回..."
            return 1
        fi
        local kd_ans=""
        read -p "重装后是否自动保留并迁回当前用户数据 (data 目录)? [Y/n] (默认 Y): " kd_ans
        if [[ ! "$kd_ans" =~ ^[nN]$ ]]; then
            keep_data="y"
        fi
    fi

    if ! ensure_node_24; then
        read -p "按回车键返回..."
        return 1
    fi

    echo -e "分支选择: 1) Release(稳定)  2) Staging(测试)"
    local b=""
    read -p "选项 (默认1): " b
    local branch="release"
    [ "$b" == "2" ] && branch="staging"

    systemctl stop "$SERVICE_NAME" 2>/dev/null

    # 离开待操作目录，防止 cwd 悬空；若旧目录存在则先原子暂存，后续失败自动完整回滚
    cd /root 2>/dev/null || cd /
    if [ -d "$ST_DIR" ]; then
        old_st_dir="/root/.st${CURRENT_INSTANCE}_reinstall_old_$$"
        rm -rf "$old_st_dir"
        if ! mv "$ST_DIR" "$old_st_dir"; then
            error "暂存原实例目录失败，已中止重装（原实例未受影响）"
            [ "$was_running" -eq 1 ] && systemctl start "$SERVICE_NAME" 2>/dev/null
            read -p "按回车键返回..."
            return 1
        fi
    fi
    trap 'rollback_install_dir "$old_st_dir" "$was_running"; trap - INT TERM; exit 130' INT TERM

    if ! git clone https://github.com/SillyTavern/SillyTavern -b "$branch" "$ST_DIR"; then
        error "git clone 失败（网络问题或分支不存在）"
        rollback_install_dir "$old_st_dir" "$was_running"
        trap - INT TERM
        read -p "按回车键返回..."
        return 1
    fi

    if ! run_npm_in_dir "$ST_DIR" install --no-audit --no-fund --omit=dev; then
        error "npm install 失败"
        rollback_install_dir "$old_st_dir" "$was_running"
        trap - INT TERM
        read -p "按回车键返回..."
        return 1
    fi

    # 配置文件生成：优先直接拷贝仓库内置模板（零延迟且规避 8000 端口冲突），回退采用临时空闲端口启动
    local node_bin
    node_bin=$(resolve_node_bin)
    if [ -f "$ST_DIR/default/config.yaml" ]; then
        cp -f "$ST_DIR/default/config.yaml" "$CONFIG_FILE"
    else
        local init_port=$((18000 + CURRENT_INSTANCE))
        ( cd "$ST_DIR" && "$node_bin" server.js --port "$init_port" > /dev/null 2>&1 ) &
        local IPID=$!
        echo -e "${BLUE}>>> 等待配置文件生成...${NC}"
        local count=0
        while [ ! -f "$CONFIG_FILE" ] && [ $count -lt 30 ]; do
            if ! kill -0 "$IPID" 2>/dev/null; then
                error "Node 进程意外退出"; break
            fi
            sleep 1; ((++count))
        done
        kill "$IPID" 2>/dev/null
        wait "$IPID" 2>/dev/null
    fi

    if [ ! -f "$CONFIG_FILE" ]; then
        error "配置文件生成失败！"
        rollback_install_dir "$old_st_dir" "$was_running"
        trap - INT TERM
        read -p "按回车键返回..."
        return 1
    fi

    # 迁回保留的用户数据，成功后清理旧实例暂存目录并解除回滚 trap
    if [ "$keep_data" == "y" ] && [ -n "$old_st_dir" ] && [ -d "$old_st_dir/data" ]; then
        rm -rf "$ST_DIR/data"
        if mv "$old_st_dir/data" "$ST_DIR/data"; then
            success "原用户数据 (data 目录) 已无损迁回"
        else
            error "迁回原 data 目录失败，正在回滚重装..."
            rollback_install_dir "$old_st_dir" "$was_running"
            trap - INT TERM
            read -p "按回车键返回..."
            return 1
        fi
    fi
    [ -n "$old_st_dir" ] && rm -rf "$old_st_dir"
    trap - INT TERM

    # 自动计算建议端口（重装时若原端口可用则优先沿用原端口，否则从 8000+N 起算寻找空闲端口）
    local suggested_port=$((8000 + CURRENT_INSTANCE))
    if [ -n "$prev_port" ] && ! check_port_conflict "$prev_port" >/dev/null 2>&1; then
        suggested_port="$prev_port"
    else
        while check_port_conflict "$suggested_port" >/dev/null 2>&1 && [ $suggested_port -lt 65500 ]; do
            ((++suggested_port))
        done
    fi
    init_config_defaults
    update_config_port "$suggested_port"

    local custom_port="" conflict_reason=""
    while true; do
        read -p "设置端口 (建议 $suggested_port): " custom_port
        custom_port="${custom_port:-$suggested_port}"
        if ! [[ "$custom_port" =~ ^[0-9]+$ ]] || [ "$custom_port" -lt 1 ] || [ "$custom_port" -gt 65535 ]; then
            error "无效端口号 (1-65535)"
            continue
        fi
        if conflict_reason=$(check_port_conflict "$custom_port"); then
            error "端口 $custom_port 不可用（${conflict_reason}），请换一个"
            continue
        fi
        break
    done
    update_config_port "$custom_port"

    local U="" P=""
    while [ -z "$U" ]; do
        read -p "设置用户名: " U
        [ -z "$U" ] && warn "用户名不能为空"
    done
    while [ -z "$P" ]; do
        read -s -p "设置密码: " P
        echo
        [ -z "$P" ] && warn "密码不能为空"
    done

    update_config_auth "$U" "$P"

    install_service_file
    systemctl enable "$SERVICE_NAME" >/dev/null 2>&1
    rm -f "$DISABLED_FLAG_FILE"
    systemctl start "$SERVICE_NAME"
    if [ -f "$CADDY_DOMAIN_FILE" ] || [ -n "$prev_port" ]; then
        sync_caddy_port "$prev_port" "$custom_port"
    fi
    sleep 2
    if check_status; then
        success "实例 $CURRENT_INSTANCE 安装完成 (端口 $custom_port)"
        prompt_restore_paused_backup
    else
        error "安装完成但服务未能启动，请查看下方报错或主菜单 [8]："
        show_startup_failure_logs
    fi
    read -p "按回车键继续..."
    return 0
}

# 4. 日志查看（仅认回车返回主菜单；彻底屏蔽 Ctrl+C，方便终端复制文本且不断流）
view_logs() {
    clear
    echo -e "${YELLOW}=== 实例 $CURRENT_INSTANCE 实时日志 (按回车返回主菜单) ===${NC}"
    echo -e "--------------------------------------------------------------"
    trap '' INT
    journalctl -u "$SERVICE_NAME" -f -n 50 &
    local log_pid=$!
    read -r _
    kill "$log_pid" 2>/dev/null
    wait "$log_pid" 2>/dev/null
    trap - INT
}

# 检测实例 data 下是否存在有效用户数据目录（兼容删除了 default-user 的纯多用户模式）
has_user_data() {
    [ -d "$ST_DIR/data" ] || return 1
    local entry base
    for entry in "$ST_DIR/data"/*; do
        [ -d "$entry" ] || continue
        base=$(basename "$entry")
        case "$base" in
            _cache|*.old) continue ;;
            *) return 0 ;;
        esac
    done
    return 1
}

# 生成同秒内不重名的备份文件名
next_unique_backup_name() {
    local dir="$1"
    local prefix="$2"
    local suffix="$3"
    local cand="${prefix}${suffix}"
    if [ ! -e "$dir/$cand" ]; then
        echo "$cand"
        return 0
    fi
    local seq_n=2
    while [ -e "$dir/${prefix}_${seq_n}${suffix}" ]; do
        ((++seq_n))
    done
    echo "${prefix}_${seq_n}${suffix}"
}

# --- 统一数据打包函数（修复在线聊天写入触发 GNU tar 退出码 1 误删备份包的 Bug，并完整支持多用户无 default-user 场景）---
pack_user_data() {
    local out_file="$1"
    PACK_WARN=0
    PACK_LAST_ERR=""
    if ! has_user_data; then
        PACK_LAST_ERR="未检测到有效用户数据目录 ($ST_DIR/data)"
        return 1
    fi
    mkdir -p "$(dirname "$out_file")"

    # 若 default-user 存在则排在首位以兼容旧版恢复校验，同时打包多用户模式下的其余目录与文件（排除 _cache 与 *.old）
    local items=()
    [ -d "$ST_DIR/data/default-user" ] && items+=("default-user")
    local entry base
    for entry in "$ST_DIR/data"/*; do
        [ -e "$entry" ] || continue
        base=$(basename "$entry")
        case "$base" in
            default-user|_cache|*.old) continue ;;
            *) items+=("$base") ;;
        esac
    done
    if [ ${#items[@]} -eq 0 ]; then
        PACK_LAST_ERR="未找到可打包的数据项 ($ST_DIR/data)"
        return 1
    fi

    local tmp_out="${out_file}.tmp.$$"
    rm -f "$tmp_out"

    local tar_err rc
    tar_err=$(tar -C "$ST_DIR/data" \
        --warning=no-file-changed \
        --ignore-failed-read \
        -zcf "$tmp_out" "${items[@]}" 2>&1)
    rc=$?

    # GNU tar: 0 = 无警告, 1 = 打包期间有聊天文件被实时写入/轮转（归档本身可用）, >=2 = 磁盘满等致命错误
    if [ $rc -le 1 ] && [ -s "$tmp_out" ] && gzip -t "$tmp_out" >/dev/null 2>&1 && mv -f "$tmp_out" "$out_file"; then
        [ $rc -eq 1 ] && PACK_WARN=1
        return 0
    else
        rm -f "$tmp_out"
        PACK_LAST_ERR="tar exit=$rc${tar_err:+ ($(echo "$tar_err" | tr '\n' ' ' | head -c 180))}"
        return 1
    fi
}

# 计算 YYYYMMDD 往前推 (N-1) 天（含当天共 N 个自然日窗口，UTC 正午锚定彻底规避夏令时与时区语法歧义）
ymd_window_nd_cutoff() {
    local ref_ymd="$1"
    local days="${2:-7}"
    if [[ "$days" =~ ^[0-9]+$ ]]; then
        days=$((10#$days))
    else
        days=7
    fi
    [ "$days" -lt 1 ] && days=1
    local ref_epoch
    ref_epoch=$(date -u -d "${ref_ymd:0:4}-${ref_ymd:4:2}-${ref_ymd:6:2} 12:00:00" "+%s" 2>/dev/null) || return 1
    [ -n "$ref_epoch" ] || return 1
    date -u -d "@$((ref_epoch - (days - 1) * 86400))" "+%Y%m%d" 2>/dev/null
}

# --- 本地备份滚动清理（仅清理服务器本地的 AUTO、LOCAL 与 CLOUD，手动备份与云端下载包永不删除）---
# - LOCAL / CLOUD: 同日重复包仅保留最新 1 份，并按自定义天数（默认 7 天，可设 1~365 天）保留本地自然日窗口
# - AUTO:          保留最近 7 份升级/重装/恢复/切版本前的自动快照
cleanup_old_backups() {
    local type="$1"
    local custom_days="${2:-}"
    local max=7
    LOCAL_CLEAN_SUMMARY=""
    [ -d "$BACKUP_DIR" ] || return 0

    if [ "$type" == "CLOUD" ] || [ "$type" == "LOCAL" ]; then
        local keep_days
        if [[ "$custom_days" =~ ^[0-9]+$ ]] && [ "$((10#$custom_days))" -ge 1 ] && [ "$((10#$custom_days))" -le "$MAX_LOCAL_KEEP_DAYS" ]; then
            keep_days=$((10#$custom_days))
        else
            keep_days=$(get_local_keep_days)
        fi

        local sched_files=()
        mapfile -t sched_files < <(
            find "$BACKUP_DIR" -maxdepth 1 -type f -name "ST${CURRENT_INSTANCE}_Backup_*_${type}.tar.gz" -printf '%f\n' 2>/dev/null | \
            grep -E "^ST${CURRENT_INSTANCE}_Backup_[0-9]{8}_[0-9]{4}_${type}\.tar\.gz$" | \
            LC_ALL=C sort -r
        )
        if [ ${#sched_files[@]} -eq 0 ]; then
            LOCAL_CLEAN_SUMMARY="当前无本地定时备份包"
            return 0
        fi

        local newest_ymd="" cutoff_ymd=""
        if [[ "${sched_files[0]}" =~ ^ST${CURRENT_INSTANCE}_Backup_([0-9]{8})_[0-9]{4}_${type}\.tar\.gz$ ]]; then
            newest_ymd="${BASH_REMATCH[1]}"
            cutoff_ymd=$(ymd_window_nd_cutoff "$newest_ymd" "$keep_days")
        fi

        local -A seen_local_day=()
        local kept_days=0 kept_count=0 del_count=0 fname ymd
        for fname in "${sched_files[@]}"; do
            if [[ "$fname" =~ ^ST${CURRENT_INSTANCE}_Backup_([0-9]{8})_[0-9]{4}_${type}\.tar\.gz$ ]]; then
                ymd="${BASH_REMATCH[1]}"
                if [ -n "${seen_local_day[$ymd]+x}" ]; then
                    if [ -n "${PROTECT_BACKUP_FILE:-}" ] && [ "$BACKUP_DIR/$fname" == "$PROTECT_BACKUP_FILE" ]; then
                        ((++kept_count))
                        continue
                    fi
                    rm -f "$BACKUP_DIR/$fname"
                    ((++del_count))
                    continue
                fi
                seen_local_day["$ymd"]=1
                ((++kept_days))
                if [ -n "$cutoff_ymd" ]; then
                    if [ "$ymd" -lt "$cutoff_ymd" ]; then
                        if [ -n "${PROTECT_BACKUP_FILE:-}" ] && [ "$BACKUP_DIR/$fname" == "$PROTECT_BACKUP_FILE" ]; then
                            ((++kept_count))
                        else
                            rm -f "$BACKUP_DIR/$fname"
                            ((++del_count))
                        fi
                    else
                        ((++kept_count))
                    fi
                elif [ "$kept_days" -gt "$keep_days" ]; then
                    if [ -n "${PROTECT_BACKUP_FILE:-}" ] && [ "$BACKUP_DIR/$fname" == "$PROTECT_BACKUP_FILE" ]; then
                        ((++kept_count))
                    else
                        rm -f "$BACKUP_DIR/$fname"
                        ((++del_count))
                    fi
                else
                    ((++kept_count))
                fi
            fi
        done
        LOCAL_CLEAN_SUMMARY="清理本地超期/重复包 ${del_count} 份，本地保留近 ${keep_days} 日存档 ${kept_count} 份"
        return 0
    fi

    local pattern="*_${type}.tar.gz"
    local files=()
    mapfile -t files < <(ls -t "$BACKUP_DIR"/$pattern 2>/dev/null)
    if [ ${#files[@]} -gt $max ]; then
        local i
        for ((i=max; i<${#files[@]}; i++)); do
            [ -n "${PROTECT_BACKUP_FILE:-}" ] && [ "${files[$i]}" == "$PROTECT_BACKUP_FILE" ] && continue
            rm -f "${files[$i]}"
        done
    fi
}

# 保存本地保留天数，并立即对现有本地定时包（_CLOUD / _LOCAL）执行一次滚动清理
apply_local_retention_days() {
    local new_days="$1"
    echo "$new_days" > "$LOCAL_RETENTION_FILE"
    local sum_parts="" has_c=0 has_l=0
    if [ -d "$BACKUP_DIR" ]; then
        compgen -G "$BACKUP_DIR/ST${CURRENT_INSTANCE}_Backup_*_CLOUD.tar.gz" >/dev/null && has_c=1
        compgen -G "$BACKUP_DIR/ST${CURRENT_INSTANCE}_Backup_*_LOCAL.tar.gz" >/dev/null && has_l=1
    fi
    if [ "$has_c" -eq 1 ]; then
        cleanup_old_backups "CLOUD" "$new_days"
        sum_parts="$LOCAL_CLEAN_SUMMARY"
    fi
    if [ "$has_l" -eq 1 ]; then
        cleanup_old_backups "LOCAL" "$new_days"
        if [ -n "$sum_parts" ]; then
            sum_parts="${sum_parts}；${LOCAL_CLEAN_SUMMARY}"
        else
            sum_parts="$LOCAL_CLEAN_SUMMARY"
        fi
    fi
    if [ -z "$sum_parts" ]; then
        sum_parts="当前暂无本地定时备份包，后续将按近 ${new_days} 天自动保留"
    fi
    LOCAL_CLEAN_SUMMARY="$sum_parts"
}

# --- 自动备份（参数 $1 == "force" 时跳过 10 分钟节流，用于重装/恢复前强保护）---
create_backup_auto() {
    local mode="${1:-normal}"
    local last_backup_time=0
    if [ -f "$LAST_BACKUP_FILE" ]; then
        last_backup_time=$(cat "$LAST_BACKUP_FILE")
        [[ "$last_backup_time" =~ ^[0-9]+$ ]] || last_backup_time=0
    fi
    local current_time
    current_time=$(date +%s)
    local time_diff=$((current_time - last_backup_time))
    if [ "$mode" != "force" ] && [ $time_diff -lt 600 ]; then
        warn "自动备份跳过：10分钟内已有备份"
        return 0
    fi

    mkdir -p "$BACKUP_DIR"
    if ! has_user_data; then
        warn "自动备份跳过：未检测到有效用户数据 ($ST_DIR/data)"
        return 1
    fi

    local bname
    bname=$(next_unique_backup_name "$BACKUP_DIR" "ST${CURRENT_INSTANCE}_Backup_$(TZ="$BJ_TZ" date +%Y%m%d_%H%M%S)" "_AUTO.tar.gz")
    echo -e "${CYAN}>>> 正在进行自动备份...${NC}"
    if pack_user_data "$BACKUP_DIR/$bname"; then
        success "自动备份完成: $bname"
        echo "$current_time" > "$LAST_BACKUP_FILE"
        cleanup_old_backups "AUTO"
        echo -e "${CYAN}>>> 备份完成，继续执行后续操作...${NC}"
        return 0
    else
        error "自动备份失败: $PACK_LAST_ERR"
        return 1
    fi
}

# --- 远程上传 (SCP) ---
perform_scp_upload() {
    local file="$1"
    if [ -z "$file" ] || [ ! -f "$file" ]; then
        error "文件不存在: $file"; return 1
    fi
    local remote_host remote_user remote_port remote_path
    read -p "远程主机 (IP 或域名, 直接回车取消): " remote_host
    if [ -z "$remote_host" ]; then
        info "已取消上传"
        return 0
    fi
    read -p "远程用户 (默认 root): " remote_user
    remote_user="${remote_user:-root}"
    read -p "远程端口 (默认 22): " remote_port
    remote_port="${remote_port:-22}"
    if ! [[ "$remote_port" =~ ^[0-9]+$ ]] || [ "$remote_port" -lt 1 ] || [ "$remote_port" -gt 65535 ]; then
        error "无效远程端口: $remote_port"
        return 1
    fi
    read -p "远程目录 (默认 /root/st_backups): " remote_path
    remote_path="${remote_path:-/root/st_backups}"

    # scp 需为 IPv6 地址套方括号，ssh 保持裸 IPv6
    local scp_target="${remote_user}@${remote_host}"
    if [[ "$remote_host" == *:* ]]; then
        scp_target="${remote_user}@[${remote_host}]"
    fi

    info "正在上传: $(basename "$file") -> ${scp_target}:${remote_path}/"
    local remote_mkdir_cmd
    if [[ "$remote_path" == "~/"* ]]; then
        local rel_sub="${remote_path#\~/}"
        local rel_escaped
        printf -v rel_escaped '%q' "$rel_sub"
        remote_mkdir_cmd="mkdir -p \"\$HOME/\"${rel_escaped}"
    else
        local path_escaped
        printf -v path_escaped '%q' "$remote_path"
        remote_mkdir_cmd="mkdir -p ${path_escaped}"
    fi
    ssh -p "$remote_port" "${remote_user}@${remote_host}" "$remote_mkdir_cmd" 2>/dev/null
    scp -P "$remote_port" "$file" "${scp_target}:${remote_path}/" && \
        success "上传完成" || error "上传失败"
}

# =================================================================
# 纯本地定时备份管理（免云盘 / 自定义保留天数）
# =================================================================

log_local_backup() {
    local msg="$1"
    mkdir -p "$BACKUP_DIR"
    local ts
    ts=$(TZ="$BJ_TZ" date "+%Y-%m-%d %H:%M:%S")
    echo "[$ts] $msg" >> "$LOCAL_LOG_FILE"
    if [ -f "$LOCAL_LOG_FILE" ] && [ "$(wc -l < "$LOCAL_LOG_FILE")" -gt 200 ]; then
        local tmp_log
        tmp_log=$(tail -n 200 "$LOCAL_LOG_FILE")
        printf '%s\n' "$tmp_log" > "$LOCAL_LOG_FILE"
    fi
}

# 将实例原有的本地 _CLOUD.tar.gz 归档平滑纳管为 _LOCAL.tar.gz，以便随自定义保留天数自然滚动清理
adopt_local_cloud_backups() {
    local quiet="${1:-0}"
    [ -d "$BACKUP_DIR" ] || return 0
    local adopted=0 cf base target_lf
    for cf in "$BACKUP_DIR"/ST"${CURRENT_INSTANCE}"_Backup_*_CLOUD.tar.gz; do
        [ -f "$cf" ] || continue
        base=$(basename "$cf")
        if [[ "$base" =~ ^(ST${CURRENT_INSTANCE}_Backup_[0-9]{8}_[0-9]{4})_CLOUD\.tar\.gz$ ]]; then
            target_lf="$BACKUP_DIR/${BASH_REMATCH[1]}_LOCAL.tar.gz"
            if [ -f "$target_lf" ]; then
                rm -f "$cf"
            else
                mv -f "$cf" "$target_lf"
            fi
            ((++adopted))
        fi
    done
    if [ "$adopted" -gt 0 ]; then
        cleanup_old_backups "LOCAL"
        [ "$quiet" -eq 0 ] && info "已将本实例原有的 ${adopted} 份本地 _CLOUD 包纳管为本地定时包（${LOCAL_CLEAN_SUMMARY}）"
    fi
    return 0
}

# 反向切回定时云备份时，将原有的 _LOCAL.tar.gz 归档对称纳管为本地 _CLOUD.tar.gz（随本地自定义保留天数自然老化，不留陈旧孤儿包）
adopt_local_to_cloud_backups() {
    local quiet="${1:-0}"
    local target_days="${2:-}"
    [ -d "$BACKUP_DIR" ] || return 0
    local adopted=0 lf base target_cf
    for lf in "$BACKUP_DIR"/ST"${CURRENT_INSTANCE}"_Backup_*_LOCAL.tar.gz; do
        [ -f "$lf" ] || continue
        base=$(basename "$lf")
        if [[ "$base" =~ ^(ST${CURRENT_INSTANCE}_Backup_[0-9]{8}_[0-9]{4})_LOCAL\.tar\.gz$ ]]; then
            target_cf="$BACKUP_DIR/${BASH_REMATCH[1]}_CLOUD.tar.gz"
            if [ -f "$target_cf" ]; then
                rm -f "$lf"
            else
                mv -f "$lf" "$target_cf"
            fi
            ((++adopted))
        fi
    done
    if [ "$adopted" -gt 0 ]; then
        cleanup_old_backups "CLOUD" "$target_days"
        [ "$quiet" -eq 0 ] && info "已将本实例原有的 ${adopted} 份本地 _LOCAL 包纳管进云备本地保留窗口（${LOCAL_CLEAN_SUMMARY}）"
    fi
    return 0
}

# 执行单次纯本地定时备份（$1: 1=cron 静默模式, 0=菜单交互测试模式）
run_local_backup_job() {
    local quiet="${1:-1}"
    mkdir -p "$BACKUP_DIR"

    if ! has_user_data; then
        log_local_backup "[SKIP] 实例 $CURRENT_INSTANCE 未检测到有效用户数据 ($ST_DIR/data)"
        [ "$quiet" -eq 0 ] && error "未检测到有效用户数据: $ST_DIR/data"
        return 1
    fi

    local lb_bname full_pkg
    lb_bname="ST${CURRENT_INSTANCE}_Backup_$(TZ="$BJ_TZ" date +%Y%m%d_%H%M)_LOCAL.tar.gz"
    full_pkg="$BACKUP_DIR/$lb_bname"
    [ "$quiet" -eq 0 ] && info "正在打包: $lb_bname ..."

    if ! pack_user_data "$full_pkg"; then
        log_local_backup "[ERR] 本地打包失败 ($lb_bname): $PACK_LAST_ERR"
        [ "$quiet" -eq 0 ] && error "打包失败: $PACK_LAST_ERR"
        return 1
    fi

    local pkg_size note=""
    pkg_size=$(du -h "$full_pkg" 2>/dev/null | cut -f1)
    [ "$PACK_WARN" -eq 1 ] && note=" (打包期间有在线聊天写入，已容错校验通过)"

    if [ -z "$(get_cloud_cron_line "$CURRENT_INSTANCE")" ]; then
        adopt_local_cloud_backups 1
    fi
    cleanup_old_backups "LOCAL"
    cleanup_old_backups "AUTO"
    log_local_backup "[OK] 本地备份完成: $lb_bname ($pkg_size)${note} | ${LOCAL_CLEAN_SUMMARY}"
    [ "$quiet" -eq 0 ] && success "本地定时备份完成: $lb_bname ($pkg_size)${note} | ${LOCAL_CLEAN_SUMMARY}"
    return 0
}

local_backup_menu() {
    while true; do
        clear
        local keep_days local_cron_line cloud_cron_line local_pkg_count=0
        keep_days=$(get_local_keep_days)
        local_cron_line=$(get_local_cron_line "$CURRENT_INSTANCE")
        cloud_cron_line=$(get_cloud_cron_line "$CURRENT_INSTANCE")
        if [ -d "$BACKUP_DIR" ]; then
            local_pkg_count=$(find "$BACKUP_DIR" -maxdepth 1 -type f -name "ST${CURRENT_INSTANCE}_Backup_*_LOCAL.tar.gz" 2>/dev/null | wc -l)
        fi

        echo -e "=============================================================="
        echo -e "   纯本地定时备份设置 [实例 $CURRENT_INSTANCE] (免云盘)"
        echo -e "=============================================================="
        echo -e "备份目录: ${CYAN}$BACKUP_DIR${NC} (当前本地定时包: ${local_pkg_count} 份)"
        echo -e "保留规则: ${CYAN}保留最近 ${keep_days} 天本地定时存档${NC} (同日多次仅留最新 1 份；手动包与下载包永不删除)"

        if [ -n "$local_cron_line" ]; then
            local lt_bj_disp
            lt_bj_disp=$(cron_line_to_bj_time "$local_cron_line")
            echo -e "本地定时: ${GREEN}● 已启用 — 每天 ${lt_bj_disp} (北京时间) 自动打包${NC}"
        else
            local lp_paused_disp=""
            lp_paused_disp=$(get_paused_backup_time "local")
            if [ -n "$lp_paused_disp" ]; then
                echo -e "本地定时: ${YELLOW}⏸ 已随停用暂停 — 原设每天 ${lp_paused_disp} (北京时间)，启动实例时将提示恢复${NC}"
            else
                echo -e "本地定时: ${RED}✗ 未启用${NC}"
            fi
        fi

        if [ -n "$cloud_cron_line" ]; then
            local ct_bj_hdr
            ct_bj_hdr=$(cron_line_to_bj_time "$cloud_cron_line")
            echo -e "云端定时: ${YELLOW}● 当前仍开启着定时云备份 (每天 ${ct_bj_hdr} 北京时间)${NC}"
            echo -e "${YELLOW}  提示: 若云盘授权已过期暂不重授，可选 [4] 或 [7] 一键转为纯本地定时备份${NC}"
        fi

        if [ -f "$LOCAL_LOG_FILE" ]; then
            local last_llog
            last_llog=$(tail -n 1 "$LOCAL_LOG_FILE")
            [ -n "$last_llog" ] && echo -e "最近执行: ${YELLOW}${last_llog}${NC}"
        fi

        echo -e "--------------------------------------------------------------"
        echo -e "  1. 开启 / 修改每日备份时间 (北京时间)"
        echo -e "  2. 修改本地保留天数 (当前: ${keep_days} 天，可设 1~${MAX_LOCAL_KEEP_DAYS} 天)"
        echo -e "  3. 关闭本地定时备份"
        echo -e "  4. 一键将本实例「定时云备份」转为「纯本地定时备份」"
        echo -e "  5. 立即执行一次本地定时备份"
        echo -e "  6. 查看本地定时备份日志"
        echo -e "  7. 批量将多个实例的「定时云备份」转为「纯本地定时备份」"
        echo -e "--------------------------------------------------------------"
        echo -e "  0. 返回上级"
        echo -e "=============================================================="
        echo ""
        local lopt=""
        read -p " 请选择: " lopt

        case "$lopt" in
            1)
                check_dependencies
                local h=""
                read -p "每天自动备份小时 (0-23, 北京时间, 直接回车取消): " h
                if [ -z "$h" ]; then
                    info "已取消"
                else
                    [[ "$h" =~ ^[0-9]+$ ]] && h=$((10#$h))
                    if [[ "$h" =~ ^[0-9]+$ ]] && [ "$h" -ge 0 ] && [ "$h" -le 23 ]; then
                        local h_local local_cron_cmd
                        h_local=$(bj_to_local_hour "$h")
                        local_cron_cmd="$ST_BIN --local-backup $CURRENT_INSTANCE"
                        clean_local_cron "$CURRENT_INSTANCE"
                        (crontab -l 2>/dev/null; echo "0 $h_local * * * $local_cron_cmd") | crontab -
                        clear_paused_backup_mode "all"
                        success "已设置: 每天 ${h}:00 (北京时间) 自动本地备份（保留最近 $(get_local_keep_days) 天）"
                        if [ -n "$(get_cloud_cron_line "$CURRENT_INSTANCE")" ]; then
                            local sw_ans=""
                            read -p "检测到本实例还开着「定时云备份」，是否关闭定时云备份并纳管已有本地包? [Y/n] (默认 Y): " sw_ans
                            if [[ ! "$sw_ans" =~ ^[nN]$ ]]; then
                                clean_cloud_cron "$CURRENT_INSTANCE"
                                adopt_local_cloud_backups
                                success "已关闭本实例定时云备份（原 rclone 网盘配置已保留，日后重授可随时恢复）"
                            fi
                        fi
                    else
                        error "无效输入（请输入 0-23 之间的整数）"
                    fi
                fi
                ;;
            2)
                local new_days=""
                read -p "请输入本地定时备份保留天数 [1-${MAX_LOCAL_KEEP_DAYS}, 当前 ${keep_days}, 直接回车取消]: " new_days
                if [ -z "$new_days" ]; then
                    info "已取消"
                elif ! [[ "$new_days" =~ ^[0-9]+$ ]]; then
                    error "无效输入，请输入正整数"
                else
                    new_days=$((10#$new_days))
                    if [ "$new_days" -lt 1 ] || [ "$new_days" -gt "$MAX_LOCAL_KEEP_DAYS" ]; then
                        error "超出范围，请输入 1 ~ ${MAX_LOCAL_KEEP_DAYS} 之间的天数"
                    else
                        apply_local_retention_days "$new_days"
                        success "本地保留天数已设为 ${new_days} 天（${LOCAL_CLEAN_SUMMARY}）"
                    fi
                fi
                ;;
            3)
                if [ -z "$(get_local_cron_line "$CURRENT_INSTANCE")" ]; then
                    if [ -n "$(get_paused_backup_time "local")" ]; then
                        clear_paused_backup_mode "local"
                        success "已清除暂停中的本地定时备份计划（已有本地备份文件不会删除）"
                    else
                        warn "当前实例未启用本地定时备份"
                    fi
                else
                    clean_local_cron "$CURRENT_INSTANCE"
                    clear_paused_backup_mode "local"
                    success "已关闭本地定时备份（已有本地备份文件不会删除）"
                fi
                ;;
            4)
                check_dependencies
                local cur_cc
                cur_cc=$(get_cloud_cron_line "$CURRENT_INSTANCE")
                if [ -z "$cur_cc" ]; then
                    local leftover_c=0
                    if [ -d "$BACKUP_DIR" ]; then
                        leftover_c=$(find "$BACKUP_DIR" -maxdepth 1 -type f -name "ST${CURRENT_INSTANCE}_Backup_*_CLOUD.tar.gz" 2>/dev/null | wc -l)
                    fi
                    warn "当前实例未开启定时云备份"
                    if [ "$leftover_c" -gt 0 ]; then
                        local ad_ans=""
                        read -p "检测到本地有 ${leftover_c} 份旧的 _CLOUD 备份包，是否纳管为本地定时包? [Y/n] (默认 Y): " ad_ans
                        if [[ ! "$ad_ans" =~ ^[nN]$ ]]; then
                            adopt_local_cloud_backups
                        fi
                    else
                        info "如需直接开启纯本地定时备份，请选择选项 [1]"
                    fi
                else
                    local cc_bj_h cc_min cc_bj_disp target_h_local ask_days=""
                    cc_bj_h=$(cron_line_to_bj_hour "$cur_cc")
                    cc_min=$(cron_line_to_minute "$cur_cc")
                    cc_bj_disp=$(printf '%d:%02d' "$cc_bj_h" "$cc_min")
                    echo -e "将把实例 ${CURRENT_INSTANCE} 从「定时云备份」切换为「纯本地定时备份」："
                    echo -e "  • 自动备份时间: 沿用 ${GREEN}每天 ${cc_bj_disp} (北京时间)${NC}"
                    echo -e "  • 原云盘配置项: ${CYAN}保留不删${NC}（仅关闭每日云上传定时任务，不再产生过期报错）"
                    read -p "设置本地保留天数 [1-${MAX_LOCAL_KEEP_DAYS}, 直接回车保持 ${keep_days} 天]: " ask_days
                    local days_valid=1
                    if [ -n "$ask_days" ]; then
                        if [[ "$ask_days" =~ ^[0-9]+$ ]] && [ "$((10#$ask_days))" -ge 1 ] && [ "$((10#$ask_days))" -le "$MAX_LOCAL_KEEP_DAYS" ]; then
                            keep_days=$((10#$ask_days))
                            echo "$keep_days" > "$LOCAL_RETENTION_FILE"
                        else
                            error "无效的保留天数，已取消切换"
                            days_valid=0
                        fi
                    fi
                    if [ $days_valid -eq 1 ]; then
                        target_h_local=$(bj_to_local_hour "$cc_bj_h")
                        clean_cloud_cron "$CURRENT_INSTANCE"
                        clean_local_cron "$CURRENT_INSTANCE"
                        (crontab -l 2>/dev/null; echo "$cc_min $target_h_local * * * $ST_BIN --local-backup $CURRENT_INSTANCE") | crontab -
                        clear_paused_backup_mode "all"
                        adopt_local_cloud_backups 0
                        success "已切换为纯本地定时备份：每天 ${cc_bj_disp} (北京时间)，保留最近 ${keep_days} 天"
                    fi
                fi
                ;;
            5)
                run_local_backup_job 0
                ;;
            6)
                echo -e "--------------------------------------------------------------"
                if [ -f "$LOCAL_LOG_FILE" ]; then
                    tail -n 30 "$LOCAL_LOG_FILE"
                else
                    warn "尚无本地定时备份日志记录"
                fi
                echo -e "--------------------------------------------------------------"
                ;;
            7)
                check_dependencies
                local saved_inst="$CURRENT_INSTANCE"
                local -a cc_insts=()
                local -A cc_bj_map=()
                local -A cc_min_map=()
                local idx_i cline cb_h cb_m cb_disp inote iremote
                echo -e "--------------------------------------------------------------"
                echo -e "当前开启了「定时云备份」的实例列表:"
                for idx_i in $(seq 1 "$MAX_INSTANCES"); do
                    cline=$(get_cloud_cron_line "$idx_i")
                    [ -z "$cline" ] && continue
                    load_instance "$idx_i"
                    cb_h=$(cron_line_to_bj_hour "$cline")
                    cb_m=$(cron_line_to_minute "$cline")
                    cb_disp=$(printf '%d:%02d' "$cb_h" "$cb_m")
                    cc_insts+=("$idx_i")
                    cc_bj_map["$idx_i"]="$cb_h"
                    cc_min_map["$idx_i"]="$cb_m"
                    inote=$(get_instance_note)
                    iremote=$(get_rclone_remote)
                    echo -e "  [${idx_i}] 实例 ${idx_i}${inote:+ (${inote})} — 每天 ${cb_disp} (北京时间) | 云盘: ${iremote:-未配置}"
                done
                load_instance "$saved_inst"
                echo -e "--------------------------------------------------------------"
                if [ ${#cc_insts[@]} -eq 0 ]; then
                    warn "本机当前没有任何实例开启定时云备份"
                else
                    local batch_sel="" batch_trimmed=""
                    read -r -p "输入要转为纯本地备份的实例号 (空格或逗号分隔，如 1 3 4；输入 all 全部转换；回车取消): " batch_sel
                    batch_trimmed="${batch_sel//,/ }"
                    batch_trimmed="${batch_trimmed#"${batch_trimmed%%[![:space:]]*}"}"
                    batch_trimmed="${batch_trimmed%"${batch_trimmed##*[![:space:]]}"}"
                    if [ -z "$batch_trimmed" ]; then
                        info "已取消"
                    else
                        local -a target_ids=()
                        local -A picked=()
                        local parse_ok=1 tok norm_id allowed_hit k
                        if [ "${batch_trimmed,,}" == "all" ]; then
                            target_ids=("${cc_insts[@]}")
                        else
                            local -a raw_toks=()
                            read -r -a raw_toks <<< "$batch_trimmed"
                            for tok in "${raw_toks[@]}"; do
                                if ! [[ "$tok" =~ ^[0-9]+$ ]]; then
                                    error "无效实例编号: $tok"
                                    parse_ok=0; break
                                fi
                                norm_id=$((10#$tok))
                                allowed_hit=0
                                for k in "${cc_insts[@]}"; do
                                    [ "$k" == "$norm_id" ] && { allowed_hit=1; break; }
                                done
                                if [ $allowed_hit -eq 0 ]; then
                                    error "实例 $norm_id 当前未开启定时云备份，无法在此批量转换"
                                    parse_ok=0; break
                                fi
                                if [ -z "${picked[$norm_id]+x}" ]; then
                                    picked["$norm_id"]=1
                                    target_ids+=("$norm_id")
                                fi
                            done
                        fi
                        if [ $parse_ok -eq 1 ] && [ ${#target_ids[@]} -gt 0 ]; then
                            local batch_days="" days_ok=1
                            read -p "统一设置这些实例的本地保留天数 [1-${MAX_LOCAL_KEEP_DAYS}, 直接回车保持各实例当前设置(默认 ${DEFAULT_LOCAL_KEEP_DAYS} 天)]: " batch_days
                            if [ -n "$batch_days" ]; then
                                if [[ "$batch_days" =~ ^[0-9]+$ ]] && [ "$((10#$batch_days))" -ge 1 ] && [ "$((10#$batch_days))" -le "$MAX_LOCAL_KEEP_DAYS" ]; then
                                    batch_days=$((10#$batch_days))
                                else
                                    error "无效的保留天数，已取消批量转换"
                                    days_ok=0
                                fi
                            fi
                            if [ $days_ok -eq 1 ]; then
                                local tid th_bj th_min th_loc th_disp
                                for tid in "${target_ids[@]}"; do
                                    load_instance "$tid"
                                    [ -n "$batch_days" ] && echo "$batch_days" > "$LOCAL_RETENTION_FILE"
                                    th_bj="${cc_bj_map[$tid]}"
                                    th_min="${cc_min_map[$tid]:-0}"
                                    th_loc=$(bj_to_local_hour "$th_bj")
                                    th_disp=$(printf '%d:%02d' "$th_bj" "$th_min")
                                    clean_cloud_cron "$tid"
                                    clean_local_cron "$tid"
                                    (crontab -l 2>/dev/null; echo "$th_min $th_loc * * * $ST_BIN --local-backup $tid") | crontab -
                                    clear_paused_backup_mode "all"
                                    adopt_local_cloud_backups 0
                                    success "实例 ${tid} 已转为纯本地定时备份（每天 ${th_disp} 北京时间，保留 $(get_local_keep_days) 天）"
                                done
                                load_instance "$saved_inst"
                            fi
                        fi
                    fi
                fi
                ;;
            0) return ;;
        esac
        read -p "按回车继续..."
    done
}

# =================================================================
# 云端备份管理 (rclone) — 云盘全量保留 + 本地自定义保留天数
# =================================================================

log_cloud_backup() {
    local msg="$1"
    mkdir -p "$BACKUP_DIR"
    local ts
    ts=$(TZ="$BJ_TZ" date "+%Y-%m-%d %H:%M:%S")
    echo "[$ts] $msg" >> "$CLOUD_LOG_FILE"
    # 滚动保留最近 200 行日志
    if [ -f "$CLOUD_LOG_FILE" ] && [ "$(wc -l < "$CLOUD_LOG_FILE")" -gt 200 ]; then
        local tmp_log
        tmp_log=$(tail -n 200 "$CLOUD_LOG_FILE")
        printf '%s\n' "$tmp_log" > "$CLOUD_LOG_FILE"
    fi
}

# 获取 rclone 配置文件路径
get_rclone_config_path() {
    local rconf="${RCLONE_CONFIG:-}"
    if [ -z "$rconf" ] && command -v rclone &> /dev/null; then
        rconf=$(rclone config file 2>/dev/null | awk 'NF{line=$0} END{print line}')
    fi
    if [ -z "$rconf" ] || [[ "$rconf" != /* ]]; then
        rconf="/root/.config/rclone/rclone.conf"
    fi
    printf '%s' "$rconf"
}

# 格式化云盘 remote 显示标签（区分整机共享与单实例独立配置）
format_remote_label() {
    local r="$1"
    case "$r" in
        stx-gdrive)   printf 'Google Drive [整机共享]' ;;
        stx-onedrive) printf 'OneDrive [整机共享]' ;;
        st*-gdrive)
            local n="${r#st}"; n="${n%-gdrive}"
            printf 'Google Drive [实例%s独立]' "$n"
            ;;
        st*-onedrive)
            local n="${r#st}"; n="${n%-onedrive}"
            printf 'OneDrive [实例%s独立]' "$n"
            ;;
        *) printf '%s' "$r" ;;
    esac
}

# 列出指定实例（默认当前实例）所有可用的云盘 remote（含整机共享 stx-* 与本实例独立 stN-*）
# shellcheck disable=SC2120
list_rclone_remotes() {
    command -v rclone &> /dev/null || return
    local inst="${1:-$CURRENT_INSTANCE}"
    local prefix="st${inst}"
    local all cand
    all=$(rclone listremotes 2>/dev/null)
    [ -z "$all" ] && return
    for cand in "stx-gdrive" "stx-onedrive" "${prefix}-gdrive" "${prefix}-onedrive"; do
        if echo "$all" | grep -qx "${cand}:"; then
            echo "$cand"
        fi
    done
}

# 列出本机所有实例独立配置的云盘 remote (st1-gdrive, st2-onedrive ...)
list_all_instance_dedicated_remotes() {
    command -v rclone &> /dev/null || return
    rclone listremotes 2>/dev/null | grep -E '^st[0-9]+-(gdrive|onedrive):$' | sed 's/:$//' | sort -V
}

# 获取指定实例（默认当前实例）的当前活跃云盘 remote
# 优先级：实例活跃标记文件 > 实例独立配置 (stN-*) > 整机共享活跃标记 > 整机共享配置 (stx-*)
get_rclone_remote() {
    command -v rclone &> /dev/null || return
    local inst="${1:-$CURRENT_INSTANCE}"
    local prefix="st${inst}"
    local act_file="/root/.st${inst}_active_remote"
    local all
    all=$(rclone listremotes 2>/dev/null)
    [ -z "$all" ] && return

    if [ -f "$act_file" ]; then
        local active
        active=$(tr -d '[:space:]' < "$act_file" 2>/dev/null)
        if [[ "$active" =~ ^(stx|${prefix})-(gdrive|onedrive)$ ]] && echo "$all" | grep -qx "${active}:"; then
            echo "$active"
            return
        fi
    fi
    if echo "$all" | grep -qx "${prefix}-gdrive:"; then
        echo "${prefix}-gdrive"
        return
    elif echo "$all" | grep -qx "${prefix}-onedrive:"; then
        echo "${prefix}-onedrive"
        return
    fi
    if [ -f "$SHARED_ACTIVE_REMOTE_FILE" ]; then
        local s_active
        s_active=$(tr -d '[:space:]' < "$SHARED_ACTIVE_REMOTE_FILE" 2>/dev/null)
        if [[ "$s_active" =~ ^stx-(gdrive|onedrive)$ ]] && echo "$all" | grep -qx "${s_active}:"; then
            echo "$s_active"
            return
        fi
    fi
    if echo "$all" | grep -qx "stx-gdrive:"; then
        echo "stx-gdrive"
    elif echo "$all" | grep -qx "stx-onedrive:"; then
        echo "stx-onedrive"
    fi
}

# 在本地 rclone.conf 中直接复制已有 remote 配置块为新名称（免重新浏览器授权）
copy_rclone_remote_section() {
    local src_remote="$1"
    local dst_remote="$2"
    [ -z "$src_remote" ] || [ -z "$dst_remote" ] && return 1
    [ "$src_remote" == "$dst_remote" ] && return 0

    local rconf
    rconf=$(get_rclone_config_path)
    if [ ! -f "$rconf" ]; then
        error "未找到 rclone 配置文件: $rconf"
        return 1
    fi
    if head -n 5 "$rconf" 2>/dev/null | grep -q "RCLONE_ENCRYPT_V0:"; then
        error "检测到 rclone.conf 已启用密码加密，无法直接复制配置块，请使用重新授权方式配置"
        return 1
    fi

    local tmp_conf
    tmp_conf=$(mktemp "${rconf}.stx_tmp.XXXXXX") || return 1
    chmod --reference="$rconf" "$tmp_conf" 2>/dev/null || chmod 600 "$tmp_conf"

    if ! SRC_R="$src_remote" DST_R="$dst_remote" perl -e '
        use strict;
        use warnings;
        my $src = $ENV{SRC_R};
        my $dst = $ENV{DST_R};
        my ($in_file) = @ARGV;
        open my $fh, "<", $in_file or exit 2;
        my @lines = <$fh>;
        close $fh;

        my @src_body = ();
        my $found_src = 0;
        my $mode = "";
        my @out = ();

        for my $line (@lines) {
            if ($line =~ /^\s*\[([^\]]+)\]\s*$/) {
                my $sec = $1;
                if ($sec eq $src) {
                    $found_src = 1;
                    $mode = "src";
                    push @out, $line;
                    next;
                } elsif ($sec eq $dst) {
                    $mode = "dst_skip";
                    next;
                } else {
                    $mode = "other";
                    push @out, $line;
                    next;
                }
            }
            if ($mode eq "src") {
                push @src_body, $line;
                push @out, $line;
            } elsif ($mode eq "dst_skip") {
                next;
            } else {
                push @out, $line;
            }
        }

        exit 3 unless $found_src;
        while (@src_body && $src_body[-1] =~ /^\s*$/) { pop @src_body; }
        while (@out && $out[-1] =~ /^\s*$/) { pop @out; }
        push @out, "\n" if @out;
        push @out, "[$dst]\n", @src_body, "\n";
        print @out;
    ' "$rconf" > "$tmp_conf"; then
        rm -f "$tmp_conf"
        error "从 $rconf 读取 [$src_remote] 配置块失败"
        return 1
    fi

    if ! mv -f "$tmp_conf" "$rconf"; then
        rm -f "$tmp_conf"
        error "写入 $rconf 失败"
        return 1
    fi

    rclone listremotes 2>/dev/null | grep -qx "${dst_remote}:"
}

# 启用整机共享云盘后，激活当前实例（及提拔来源实例），并可选一键归拢本机其它实例共用该云盘
apply_shared_remote_to_instances() {
    local shared_remote="$1"
    local src_inst="${2:-}"
    echo "$shared_remote" > "$SHARED_ACTIVE_REMOTE_FILE"
    echo "$shared_remote" > "$ACTIVE_REMOTE_FILE"
    if [ -n "$src_inst" ] && [[ "$src_inst" =~ ^[0-9]+$ ]]; then
        echo "$shared_remote" > "/root/.st${src_inst}_active_remote"
    fi

    local idx cur_eff note_i
    local -a bound_others=()
    local bound_desc=""
    for idx in $(seq 1 "$MAX_INSTANCES"); do
        [ "$idx" -eq "$CURRENT_INSTANCE" ] && continue
        [ -n "$src_inst" ] && [ "$idx" -eq "$src_inst" ] && continue
        [ -f "/root/SillyTavern_${idx}/config.yaml" ] || continue
        cur_eff=$(get_rclone_remote "$idx")
        if [ -n "$cur_eff" ] && [ "$cur_eff" != "$shared_remote" ]; then
            bound_others+=("$idx")
            note_i=""
            [ -f "/root/.st${idx}_note" ] && note_i=$(tr -d '\r\n' < "/root/.st${idx}_note" 2>/dev/null)
            bound_desc="${bound_desc:+${bound_desc}, }实例${idx}${note_i:+(${note_i})}[${cur_eff}]"
        fi
    done

    if [ ${#bound_others[@]} -gt 0 ]; then
        echo -e "检测到本机其它实例当前仍绑定着各自独立的云盘配置: ${YELLOW}${bound_desc}${NC}"
        local unify_ans=""
        read -r -p "是否将它们也统一切换为共用 ${shared_remote}（各实例各自的云端目录保持不变）? [Y/n] (默认 Y): " unify_ans
        if [[ ! "$unify_ans" =~ ^[nN]$ ]]; then
            for idx in "${bound_others[@]}"; do
                echo "$shared_remote" > "/root/.st${idx}_active_remote"
            done
            success "已将本机全部已安装实例统一归拢至整机共享云盘: ${shared_remote}"
        else
            info "已保留上述实例原有的独立云盘绑定（未单独绑盘的实例及后续新建实例将自动共用 ${shared_remote}）"
        fi
    else
        success "本机所有已安装实例及后续新建实例均已自动共用: ${shared_remote}"
    fi
}

# 整机共享云盘连通测试通过后，可选清理已归拢实例下同网盘类型的冗余旧单实例配置块 (stN-gdrive / stN-onedrive)
offer_cleanup_redundant_dedicated_remotes() {
    local shared_remote="$1"
    local suffix=""
    case "$shared_remote" in
        stx-gdrive)   suffix="gdrive" ;;
        stx-onedrive) suffix="onedrive" ;;
        *) return 0 ;;
    esac

    local all_r idx cand
    local -a redundant=()
    all_r=$(rclone listremotes 2>/dev/null)
    for idx in $(seq 1 "$MAX_INSTANCES"); do
        cand="st${idx}-${suffix}"
        if echo "$all_r" | grep -qx "${cand}:" && [ "$(get_rclone_remote "$idx")" == "$shared_remote" ]; then
            redundant+=("$cand")
        fi
    done

    if [ ${#redundant[@]} -gt 0 ]; then
        local clean_ans=""
        read -r -p "是否顺手清理已归拢实例的旧独立配置项 (${redundant[*]})，避免多个令牌副本并存? [Y/n] (默认 Y): " clean_ans
        if [[ ! "$clean_ans" =~ ^[nN]$ ]]; then
            local r_old
            for r_old in "${redundant[@]}"; do
                rclone config delete "$r_old" 2>/dev/null || true
            done
            success "已清理冗余旧单实例配置项: ${redundant[*]}"
        fi
    fi
}

# 将本机已有实例的独立云盘配置一键提拔为整机共享云盘（免重新浏览器授权）
promote_instance_remote_interactive() {
    local -a inst_remotes=()
    mapfile -t inst_remotes < <(list_all_instance_dedicated_remotes)
    if [ ${#inst_remotes[@]} -eq 0 ]; then
        warn "本机暂未检测到任何实例独立云盘配置 (stN-gdrive / stN-onedrive)，请直接选择「1. 整机共享云盘」授权一次即可"
        return 1
    fi

    echo -e "--------------------------------------------------------------"
    echo -e "检测到本机已有以下实例云盘凭证（可直接提拔为整机共享，无需重新打开浏览器授权）："
    local i=1 r r_inst r_note r_cp r_norm
    for r in "${inst_remotes[@]}"; do
        r_inst="${r#st}"; r_inst="${r_inst%%-*}"
        r_note=""
        [ -f "/root/.st${r_inst}_note" ] && r_note=$(tr -d '\r\n' < "/root/.st${r_inst}_note" 2>/dev/null)
        r_cp="SillyTavern_${r_inst}_Backups"
        if [ -f "/root/.st${r_inst}_cloud_path" ]; then
            if r_norm=$(normalize_cloud_path "$(cat "/root/.st${r_inst}_cloud_path" 2>/dev/null)") && [ -n "$r_norm" ]; then
                r_cp="$r_norm"
            fi
        fi
        echo -e "  ${i}. ${GREEN}${r}${NC} — 来自 实例 ${r_inst}${r_note:+ (${r_note})} [目录: ${r_cp}]"
        ((i++))
    done
    echo -e "  0. 取消"
    echo -e "--------------------------------------------------------------"

    local src_remote=""
    if [ ${#inst_remotes[@]} -eq 1 ]; then
        local one_ans=""
        read -r -p "确认将 ${inst_remotes[0]} 提拔为整机共享云盘? [Y/n] (默认 Y): " one_ans
        if [[ "$one_ans" =~ ^[nN]$ ]]; then
            info "已取消"
            return 0
        fi
        src_remote="${inst_remotes[0]}"
    else
        local sel_idx=""
        read -r -p "请选择要提拔为整机共享的云盘编号 [1-${#inst_remotes[@]}, 0 取消]: " sel_idx
        if [ -z "$sel_idx" ] || [ "$sel_idx" == "0" ]; then
            info "已取消"
            return 0
        elif ! [[ "$sel_idx" =~ ^[1-9][0-9]*$ ]] || [ "$sel_idx" -gt "${#inst_remotes[@]}" ]; then
            error "无效选择"
            return 1
        fi
        src_remote="${inst_remotes[$((sel_idx-1))]}"
    fi

    local dst_remote="" src_inst=""
    src_inst="${src_remote#st}"; src_inst="${src_inst%%-*}"
    case "$src_remote" in
        *-gdrive)   dst_remote="stx-gdrive" ;;
        *-onedrive) dst_remote="stx-onedrive" ;;
        *) error "不支持的云盘类型: $src_remote"; return 1 ;;
    esac

    if rclone listremotes 2>/dev/null | grep -qx "${dst_remote}:"; then
        local ow_sh=""
        warn "本机已存在整机共享配置 ${dst_remote}"
        read -r -p "是否用 ${src_remote} 的凭证覆盖现有的 ${dst_remote}? [Y/n] (默认 Y): " ow_sh
        if [[ "$ow_sh" =~ ^[nN]$ ]]; then
            info "已取消"
            return 0
        fi
    fi

    if ! copy_rclone_remote_section "$src_remote" "$dst_remote"; then
        error "提拔共享云盘配置失败"
        return 1
    fi

    success "已将 ${src_remote} 提拔为整机共享云盘: ${dst_remote}"
    apply_shared_remote_to_instances "$dst_remote" "$src_inst"

    info "正在测试共享云盘连接并确保当前实例目录 (${CLOUD_PATH}) 就绪..."
    local mk_err=""
    if mk_err=$(rclone mkdir "${dst_remote}:${CLOUD_PATH}" 2>&1); then
        success "连接成功！当前实例云端目录已就绪: ${dst_remote}:${CLOUD_PATH}"
        offer_cleanup_redundant_dedicated_remotes "$dst_remote"
    else
        warn "共享云盘连接测试未通过（可能是所选来源 ${src_remote} 自身的授权已过期）："
        echo -e "${YELLOW}$(echo "$mk_err" | tail -n 2 | tr '\n' ' ' | head -c 200)${NC}"
        warn "若该凭证已过期，请重新进入 [2. 配置云盘 -> 1. 整机共享云盘] 授权一次即可全机生效"
    fi
    return 0
}

# 读取本机当前可用空闲内存（单位: MiB；优先取 MemAvailable，兜底 MemFree+Buffers+Cached）
get_available_mem_mb() {
    if [ -r /proc/meminfo ]; then
        local avail_mb
        avail_mb=$(awk '
            /^MemAvailable:/ { avail = $2 }
            /^MemFree:/      { free = $2 }
            /^Buffers:/      { buf = $2 }
            /^Cached:/       { cache = $2 }
            END {
                kb = (avail > 0) ? avail : (free + buf + cache)
                if (kb > 0) printf "%d", int(kb / 1024)
            }
        ' /proc/meminfo 2>/dev/null)
        if [[ "$avail_mb" =~ ^[0-9]+$ ]] && [ "$avail_mb" -gt 0 ]; then
            echo "$avail_mb"
            return 0
        fi
    fi
    echo "512"
}

# 按本机实时空闲内存与待传备份包大小自适应计算 Google Drive 上传分片大小 (32M ~ 512M)
# 可通过环境变量 STX_DRIVE_CHUNK_SIZE (如 128M / 256M / 512M) 手动覆盖
select_gdrive_chunk_size() {
    local src_file="${1:-}"
    if [[ "${STX_DRIVE_CHUNK_SIZE:-}" =~ ^[1-9][0-9]*(M|G)$ ]]; then
        printf '%s' "$STX_DRIVE_CHUNK_SIZE"
        return 0
    fi

    local avail_mb ram_cap_mb=64
    avail_mb=$(get_available_mem_mb)
    if [ "$avail_mb" -ge 2560 ]; then
        ram_cap_mb=512
    elif [ "$avail_mb" -ge 1280 ]; then
        ram_cap_mb=256
    elif [ "$avail_mb" -ge 640 ]; then
        ram_cap_mb=128
    elif [ "$avail_mb" -ge 320 ]; then
        ram_cap_mb=64
    else
        ram_cap_mb=32
    fi

    local chunk_mb="$ram_cap_mb"
    if [ -n "$src_file" ] && [ -f "$src_file" ]; then
        local f_bytes=""
        f_bytes=$(stat -c '%s' "$src_file" 2>/dev/null || wc -c < "$src_file" 2>/dev/null | tr -d '[:space:]')
        if [[ "$f_bytes" =~ ^[0-9]+$ ]] && [ "$f_bytes" -gt 0 ]; then
            local f_mb=$(( (f_bytes + 1048575) / 1048576 ))
            local need_mb=512
            if [ "$f_mb" -le 32 ]; then
                need_mb=32
            elif [ "$f_mb" -le 64 ]; then
                need_mb=64
            elif [ "$f_mb" -le 128 ]; then
                need_mb=128
            elif [ "$f_mb" -le 256 ]; then
                need_mb=256
            fi
            if [ "$need_mb" -lt "$chunk_mb" ]; then
                chunk_mb="$need_mb"
            fi
        fi
    fi

    printf '%sM' "$chunk_mb"
}

_RCLONE_HAS_RETRIES_SLEEP=""
RCLONE_TRANSFER_ARGS=()
RCLONE_TRANSFER_DESC=""

rclone_supports_retries_sleep() {
    if [ -z "$_RCLONE_HAS_RETRIES_SLEEP" ]; then
        if rclone help flags 2>/dev/null | grep -q -- '--retries-sleep'; then
            _RCLONE_HAS_RETRIES_SLEEP="1"
        else
            _RCLONE_HAS_RETRIES_SLEEP="0"
        fi
    fi
    [ "$_RCLONE_HAS_RETRIES_SLEEP" == "1" ]
}

# 构建 rclone 上传/下载稳妥传输参数（自适应大分片 + 跨分钟冷静重试 + 次数与超时封顶）
# 参数: $1=remote 名称, $2=模式(upload|download), $3=本地源文件路径(可选)
build_rclone_transfer_args() {
    local remote="$1"
    local mode="${2:-upload}"
    local src_file="${3:-}"
    RCLONE_TRANSFER_ARGS=(--retries 3 --low-level-retries 5 --timeout 2m --contimeout 30s)
    local desc_parts="重试上限 3 次"

    if rclone_supports_retries_sleep; then
        RCLONE_TRANSFER_ARGS+=(--retries-sleep 25s)
        desc_parts="跨分钟重试上限 3 次/间隔 25s"
    fi

    if [ "$mode" == "upload" ] && [[ "$remote" == *-gdrive ]]; then
        local chunk_sz
        chunk_sz=$(select_gdrive_chunk_size "$src_file")
        RCLONE_TRANSFER_ARGS+=(--drive-chunk-size "$chunk_sz")
        desc_parts="自适应分片 ${chunk_sz}，${desc_parts}"
    fi

    RCLONE_TRANSFER_DESC="$desc_parts"
}

# 提取 rclone 报错关键摘要（优先捕获 403/配额/超时/令牌失效等核心错误行）
extract_rclone_err_brief() {
    local raw="$1"
    [ -z "$raw" ] && return 0
    local hit=""
    hit=$(printf '%s\n' "$raw" | grep -iE 'ERROR|Failed|Quota|403|429|timeout|expired|invalid_grant|unauthorized' | tail -n 2 | tr '\n' ' ' | sed 's/[[:space:]]\+/ /g' | head -c 220)
    if [ -z "$hit" ]; then
        hit=$(printf '%s\n' "$raw" | tail -n 2 | tr '\n' ' ' | sed 's/[[:space:]]\+/ /g' | head -c 220)
    fi
    printf '%s' "$hit"
}

# 云端全量留档统计（网盘端全量永久保留所有历史存档，不自动删除任何云端旧包）
summarize_cloud_backups() {
    local remote="$1"
    local cloud_path="$2"
    CLOUD_CLEAN_SUMMARY="云端全量保留（不自动删旧包）"
    [ -z "$remote" ] || [ -z "$cloud_path" ] && return 0

    local raw_list
    if ! raw_list=$(rclone lsf "${remote}:${cloud_path}/" --files-only 2>/dev/null); then
        return 0
    fi
    local total_cnt=0
    if [ -n "$raw_list" ]; then
        total_cnt=$(printf '%s\n' "$raw_list" | grep -c '\.tar\.gz$' || true)
    fi
    CLOUD_CLEAN_SUMMARY="云端全量保留（当前目录共 ${total_cnt} 份备份包）"
    return 0
}

# 执行单次自动云备份（内部无锁实现，由 run_cloud_backup_job 加整机文件锁串行调用）
_run_cloud_backup_job_unlocked() {
    local quiet="${1:-1}"
    mkdir -p "$BACKUP_DIR"

    if ! has_user_data; then
        log_cloud_backup "[SKIP] 实例 $CURRENT_INSTANCE 未检测到有效用户数据 ($ST_DIR/data)"
        [ "$quiet" -eq 0 ] && error "未检测到有效用户数据: $ST_DIR/data"
        return 1
    fi

    local cb_remote
    cb_remote=$(get_rclone_remote)
    if [ -z "$cb_remote" ]; then
        log_cloud_backup "[ERR] 实例 $CURRENT_INSTANCE 未配置云盘 remote，跳过自动备份"
        [ "$quiet" -eq 0 ] && error "未配置云盘，请先配置云盘"
        return 1
    fi

    local cb_bname full_pkg
    cb_bname="ST${CURRENT_INSTANCE}_Backup_$(TZ="$BJ_TZ" date +%Y%m%d_%H%M)_CLOUD.tar.gz"
    full_pkg="$BACKUP_DIR/$cb_bname"
    [ "$quiet" -eq 0 ] && info "正在打包: $cb_bname ..."

    if ! pack_user_data "$full_pkg"; then
        log_cloud_backup "[ERR] 打包失败 ($cb_bname): $PACK_LAST_ERR"
        [ "$quiet" -eq 0 ] && error "打包失败: $PACK_LAST_ERR"
        return 1
    fi

    local pkg_size note=""
    pkg_size=$(du -h "$full_pkg" 2>/dev/null | cut -f1)
    [ "$PACK_WARN" -eq 1 ] && note=" (打包期间有在线聊天写入，已容错校验通过)"
    [ "$quiet" -eq 0 ] && success "本地打包完成: $cb_bname ($pkg_size)$note"

    build_rclone_transfer_args "$cb_remote" "upload" "$full_pkg"
    local chunk_tag=""
    if [[ "$cb_remote" == *-gdrive ]]; then
        chunk_tag=", ${RCLONE_TRANSFER_DESC%%，*}"
    fi
    [ "$quiet" -eq 0 ] && info "正在上传至 ${cb_remote}:${CLOUD_PATH}/ (${RCLONE_TRANSFER_DESC}) ..."
    local rclone_err="" up_rc=0
    if [ "$quiet" -eq 0 ]; then
        rclone copy "$full_pkg" "${cb_remote}:${CLOUD_PATH}/" "${RCLONE_TRANSFER_ARGS[@]}" --progress
        up_rc=$?
    else
        rclone_err=$(rclone copy "$full_pkg" "${cb_remote}:${CLOUD_PATH}/" "${RCLONE_TRANSFER_ARGS[@]}" 2>&1)
        up_rc=$?
    fi

    local ret=0 local_keep_days
    local_keep_days=$(get_local_keep_days)
    if [ $up_rc -eq 0 ]; then
        summarize_cloud_backups "$cb_remote" "$CLOUD_PATH"
        if [ -z "$(get_local_cron_line "$CURRENT_INSTANCE")" ]; then
            adopt_local_to_cloud_backups 1 "$local_keep_days"
        fi
        cleanup_old_backups "CLOUD" "$local_keep_days"
        cleanup_old_backups "AUTO"
        log_cloud_backup "[OK] 上传成功: $cb_bname (${pkg_size}${chunk_tag}) -> ${cb_remote}:${CLOUD_PATH}/${note} | ${CLOUD_CLEAN_SUMMARY} | ${LOCAL_CLEAN_SUMMARY}"
        [ "$quiet" -eq 0 ] && success "云端上传完成！${CLOUD_CLEAN_SUMMARY}；${LOCAL_CLEAN_SUMMARY}"
    else
        local err_brief fallback_keep="$local_keep_days"
        [ "$fallback_keep" -lt 7 ] && fallback_keep=7
        if [ -z "$(get_local_cron_line "$CURRENT_INSTANCE")" ]; then
            adopt_local_to_cloud_backups 1 "$fallback_keep"
        fi
        cleanup_old_backups "CLOUD" "$fallback_keep"
        cleanup_old_backups "AUTO"
        err_brief=$(extract_rclone_err_brief "$rclone_err")
        log_cloud_backup "[ERR] 上传失败: $cb_bname (${pkg_size}${chunk_tag}) -> ${cb_remote}:${CLOUD_PATH}/ (${err_brief:-exit=$up_rc}) | 本地兜底保留近 ${fallback_keep} 日存档"
        [ "$quiet" -eq 0 ] && error "云端上传失败（本地已兜底保留近 ${fallback_keep} 日存档，防未上传包丢失）"
        ret=1
    fi
    return $ret
}

# 执行单次自动云备份（$1: 1=cron 静默模式, 0=菜单交互测试模式；带整机 flock 排队锁防多实例同点并发冲突）
run_cloud_backup_job() {
    local quiet="${1:-1}"
    if ! command -v flock &> /dev/null; then
        _run_cloud_backup_job_unlocked "$quiet"
        return $?
    fi

    local lock_dir="/var/lock"
    if [ ! -d "$lock_dir" ] || [ ! -w "$lock_dir" ]; then
        lock_dir="/tmp"
    fi
    local lock_file="${lock_dir}/stx_cloud_backup.lock"
    local lock_fd="" rc=0
    if ! exec {lock_fd}>"$lock_file" 2>/dev/null; then
        _run_cloud_backup_job_unlocked "$quiet"
        return $?
    fi

    if ! flock -n "$lock_fd"; then
        local wait_sec=3600
        if [ "$quiet" -eq 0 ]; then
            wait_sec=600
            info "检测到本机其它实例正在执行云端备份，正在排队等待其完成..."
        fi
        if ! flock -w "$wait_sec" "$lock_fd"; then
            exec {lock_fd}>&- 2>/dev/null || true
            log_cloud_backup "[ERR] 实例 $CURRENT_INSTANCE 等待整机云备份排队锁超时 (${wait_sec}s)，跳过本次上传"
            [ "$quiet" -eq 0 ] && error "等待本机云备份排队锁超时 (${wait_sec}s)"
            return 1
        fi
    fi

    _run_cloud_backup_job_unlocked "$quiet"
    rc=$?
    flock -u "$lock_fd" 2>/dev/null || true
    exec {lock_fd}>&- 2>/dev/null || true
    return $rc
}

# 读取超长/多行折行 token（关闭 icanon 4095 字节行缓冲上限，兼容 Windows 终端硬折行与前后提示语）
read_long_token() {
    local prompt="$1"
    local saved_stty=""
    if [ -t 0 ] && command -v stty &>/dev/null; then
        saved_stty=$(stty -g 2>/dev/null)
        trap 'stty "$saved_stty" 2>/dev/null' INT TERM
        stty -icanon min 1 time 0 icrnl 2>/dev/null
        printf '%s' "$prompt" >&2
    else
        printf '%s' "$prompt" >&2
    fi

    local extracted
    extracted=$(perl -e '
        use strict;
        use warnings;
        sub drain_stdin {
            while (1) {
                my $rin = "";
                vec($rin, fileno(STDIN), 1) = 1;
                my $ready = select($rin, undef, undef, 0.08);
                last if !$ready || $ready <= 0;
                my $drain = "";
                my $rn = sysread(STDIN, $drain, 65536);
                last if !defined($rn) || $rn == 0;
            }
        }
        my $acc = "";
        my $json = "";
        while (1) {
            my $buf = "";
            my $n = sysread(STDIN, $buf, 65536);
            last if !defined($n) || $n == 0;
            $acc .= $buf;

            # 空行直接回车：取消输入
            if ($acc !~ /\S/ && $acc =~ /[\r\n]/) {
                last;
            }

            # 剥离终端自动折行产生的 CR/LF 后提取首个括号平衡的 {...} JSON 对象
            my $clean = $acc;
            $clean =~ tr/\r\n//d;
            my $start = index($clean, "{");
            if ($start >= 0) {
                my $depth = 0;
                my $in_str = 0;
                my $esc = 0;
                my $len = length($clean);
                for (my $i = $start; $i < $len; $i++) {
                    my $c = substr($clean, $i, 1);
                    if ($in_str) {
                        if ($esc) { $esc = 0; }
                        elsif ($c eq "\\") { $esc = 1; }
                        elsif ($c eq "\"") { $in_str = 0; }
                    } else {
                        if ($c eq "\"") { $in_str = 1; }
                        elsif ($c eq "{") { $depth++; }
                        elsif ($c eq "}") {
                            $depth--;
                            if ($depth == 0) {
                                $json = substr($clean, $start, $i - $start + 1);
                                last;
                            }
                        }
                    }
                }
                last if $json ne "";
                # 已出现 { 但未闭合：若用户连续按两次回车则中止等待
                last if $acc =~ /\r?\n\r?\n\z/;
            } elsif ($acc =~ /[\r\n]/) {
                # 尚未出现 { 但已有换行（可能是连带复制了 Paste the following 标题行，或输入了无效文本）
                my $rin = "";
                vec($rin, fileno(STDIN), 1) = 1;
                my $ready = select($rin, undef, undef, 0.15);
                last if !$ready || $ready <= 0;
            }
        }
        drain_stdin();
        print $json;
    ')

    if [ -n "$saved_stty" ]; then
        stty "$saved_stty" 2>/dev/null
        trap - INT TERM
        echo >&2
    fi
    printf '%s' "$extracted"
}

# 检查本机其它已安装实例是否正在使用指定云端目录或其子目录
find_other_instances_using_cloud_path() {
    local target_p="$1"
    [ -z "$target_p" ] && return 1
    local idx cp_file other_p norm_p hits=""
    for idx in $(seq 1 "$MAX_INSTANCES"); do
        [ "$idx" -eq "$CURRENT_INSTANCE" ] && continue
        [ -f "/root/SillyTavern_${idx}/config.yaml" ] || continue
        other_p="SillyTavern_${idx}_Backups"
        cp_file="/root/.st${idx}_cloud_path"
        if [ -f "$cp_file" ]; then
            if norm_p=$(normalize_cloud_path "$(cat "$cp_file" 2>/dev/null)") && [ -n "$norm_p" ]; then
                other_p="$norm_p"
            fi
        fi
        if [ "$other_p" == "$target_p" ] || [[ "$other_p" == "$target_p/"* ]]; then
            hits="${hits:+${hits}, }实例${idx}(${other_p})"
        fi
    done
    if [ -n "$hits" ]; then
        printf '%s' "$hits"
        return 0
    fi
    return 1
}

# 修改云端备份目录路径，并同步在网盘创建或重命名/迁移原目录
change_cloud_folder_interactive() {
    local old_path="$CLOUD_PATH"
    local cur_remote
    cur_remote=$(get_rclone_remote)

    echo -e "--------------------------------------------------------------"
    echo -e "当前云端目录: ${CYAN}${old_path}${NC}"
    if [ -n "$cur_remote" ]; then
        echo -e "当前活跃云盘: ${GREEN}${cur_remote}${NC}（修改后将同步在网盘创建或重命名/迁移目录）"
    else
        echo -e "当前活跃云盘: ${YELLOW}未配置${NC}（将先保存目录配置，后续配置云盘后自动生效）"
    fi
    echo -e "提示: 支持多级目录路径，例如输入 ${CYAN}st/yang${NC} 可将备份统一归拢在网盘 st 文件夹下"
    echo -e "--------------------------------------------------------------"

    local raw_new_path="" new_path=""
    read -r -p "请输入新的云端目录路径 (直接回车取消): " raw_new_path
    if [ -z "${raw_new_path//[[:space:]]/}" ]; then
        info "已取消"
        return 0
    fi

    if ! new_path=$(normalize_cloud_path "$raw_new_path") || [ -z "$new_path" ]; then
        error "无效目录路径（不能含 . / .. 路径段，也不能包含冒号或 : * ? \" < > | 特殊符号）"
        return 1
    fi

    local mk_err=""
    if [ "$new_path" == "$old_path" ]; then
        echo "$CLOUD_PATH" > "$CLOUD_PATH_FILE"
        if [ -n "$cur_remote" ]; then
            info "路径未变 ($CLOUD_PATH)，正在检查并确保网盘目录已创建..."
            if mk_err=$(rclone mkdir "${cur_remote}:${CLOUD_PATH}" 2>&1); then
                success "网盘目录已就绪: ${cur_remote}:${CLOUD_PATH}"
            else
                warn "网盘目录检查/创建失败: $(echo "$mk_err" | tail -n 2 | tr '\n' ' ' | head -c 180)"
            fi
        else
            info "输入路径与当前一致 ($CLOUD_PATH)，无需修改"
        fi
        return 0
    fi

    if [ -z "$cur_remote" ]; then
        CLOUD_PATH="$new_path"
        echo "$CLOUD_PATH" > "$CLOUD_PATH_FILE"
        success "云端目录已改为: $CLOUD_PATH（当前未配置云盘，配置后将自动创建此目录）"
        return 0
    fi

    info "正在检查网盘 (${cur_remote}) 上的原目录: ${old_path} ..."
    local old_lsf="" old_rc=0
    old_lsf=$(rclone lsf "${cur_remote}:${old_path}/" 2>&1) || old_rc=$?

    if [ "$old_rc" -ne 0 ]; then
        if [ "$old_rc" -eq 3 ] || echo "$old_lsf" | grep -qiE 'directory not found|dir not found'; then
            info "网盘上尚无原目录 ${old_path}，正在直接创建新目录: ${new_path} ..."
            if mk_err=$(rclone mkdir "${cur_remote}:${new_path}" 2>&1); then
                CLOUD_PATH="$new_path"
                echo "$CLOUD_PATH" > "$CLOUD_PATH_FILE"
                success "云端目录已改为: $CLOUD_PATH（已在网盘 ${cur_remote} 创建就绪）"
            else
                CLOUD_PATH="$new_path"
                echo "$CLOUD_PATH" > "$CLOUD_PATH_FILE"
                warn "本地云端目录已改为: $CLOUD_PATH，但网盘创建目录失败（请检查授权是否过期）"
                echo -e "${YELLOW}rclone 报错: $(echo "$mk_err" | tail -n 2 | tr '\n' ' ' | head -c 180)${NC}"
            fi
        else
            CLOUD_PATH="$new_path"
            echo "$CLOUD_PATH" > "$CLOUD_PATH_FILE"
            warn "本地云端目录已改为: $CLOUD_PATH，但当前无法连接网盘 ${cur_remote}（若网盘存在旧目录 ${old_path}，重新授权后请留意整理）"
            echo -e "${YELLOW}rclone 报错: $(echo "$old_lsf" | tail -n 2 | tr '\n' ' ' | head -c 180)${NC}"
        fi
        return 0
    fi

    local shared_by=""
    shared_by=$(find_other_instances_using_cloud_path "$old_path" || true)

    # 原目录为空文件夹
    if [ -z "$old_lsf" ]; then
        if [ -n "$shared_by" ] || [[ "$new_path" == "$old_path/"* ]]; then
            if mk_err=$(rclone mkdir "${cur_remote}:${new_path}" 2>&1); then
                CLOUD_PATH="$new_path"
                echo "$CLOUD_PATH" > "$CLOUD_PATH_FILE"
                success "云端目录已改为: $CLOUD_PATH（已在网盘 ${cur_remote} 创建就绪）"
            else
                error "网盘创建新目录失败，未修改当前路径: $(echo "$mk_err" | tail -n 2 | tr '\n' ' ' | head -c 180)"
                return 1
            fi
            return 0
        fi

        local mv_empty_ans=""
        read -r -p "检测到网盘 (${cur_remote}) 存在空的原目录 \"${old_path}\"，是否同步重命名为 \"${new_path}\"? [Y/n] (默认 Y): " mv_empty_ans
        if mk_err=$(rclone mkdir "${cur_remote}:${new_path}" 2>&1); then
            if [[ ! "$mv_empty_ans" =~ ^[nN]$ ]]; then
                rclone rmdir "${cur_remote}:${old_path}" >/dev/null 2>&1 || true
                CLOUD_PATH="$new_path"
                echo "$CLOUD_PATH" > "$CLOUD_PATH_FILE"
                success "云端目录已同步重命名为: $CLOUD_PATH"
            else
                CLOUD_PATH="$new_path"
                echo "$CLOUD_PATH" > "$CLOUD_PATH_FILE"
                success "云端目录已改为: $CLOUD_PATH（已在网盘创建新目录，原空目录 ${old_path} 保留）"
            fi
        else
            error "网盘创建新目录失败，未修改当前路径: $(echo "$mk_err" | tail -n 2 | tr '\n' ' ' | head -c 180)"
            return 1
        fi
        return 0
    fi

    # 原目录非空：分类统计直接子项
    local -a own_inst_files=() unprefixed_files=() foreign_files=() sub_dirs=()
    local entry inst_num
    while IFS= read -r entry; do
        [ -z "$entry" ] && continue
        if [[ "$entry" == */ ]]; then
            sub_dirs+=("$entry")
        elif [[ "$entry" =~ ^ST([0-9]+)_Backup_ ]]; then
            inst_num=$((10#${BASH_REMATCH[1]}))
            if [ "$inst_num" -eq "$CURRENT_INSTANCE" ]; then
                own_inst_files+=("$entry")
            else
                foreign_files+=("$entry")
            fi
        else
            unprefixed_files+=("$entry")
        fi
    done <<< "$old_lsf"

    local is_overlap=0
    if [[ "$new_path" == "$old_path/"* ]] || [[ "$old_path" == "$new_path/"* ]]; then
        is_overlap=1
    fi

    local use_file_level_move=0
    if [ "$is_overlap" -eq 1 ] || [ -n "$shared_by" ] || [ ${#foreign_files[@]} -gt 0 ]; then
        use_file_level_move=1
    elif [ ${#sub_dirs[@]} -gt 0 ]; then
        echo -e "检测到网盘 (${cur_remote}) 原目录 \"${old_path}\" 下含直接文件 $(( ${#own_inst_files[@]} + ${#unprefixed_files[@]} )) 个，以及子目录 ${#sub_dirs[@]} 个。"
        echo -e "  1. 整体迁移/重命名整个目录（含全部文件与子目录，默认）"
        echo -e "  2. 仅迁移本实例备份文件（保留原目录中的子目录不动）"
        echo -e "  3. 不迁移旧文件，仅在网盘新建目标目录 \"${new_path}\""
        echo -e "  0. 取消修改"
        local sub_choice=""
        read -r -p "请选择 [1/2/3/0, 默认 1]: " sub_choice
        sub_choice="${sub_choice:-1}"
        case "$sub_choice" in
            1) use_file_level_move=0 ;;
            2) use_file_level_move=1 ;;
            3)
                info "正在网盘创建新目录: ${new_path} ..."
                if mk_err=$(rclone mkdir "${cur_remote}:${new_path}" 2>&1); then
                    CLOUD_PATH="$new_path"
                    echo "$CLOUD_PATH" > "$CLOUD_PATH_FILE"
                    success "云端目录已改为: $CLOUD_PATH（已在网盘创建新目录，原目录 ${old_path} 保留未动）"
                else
                    CLOUD_PATH="$new_path"
                    echo "$CLOUD_PATH" > "$CLOUD_PATH_FILE"
                    warn "本地配置已改为: $CLOUD_PATH，但网盘创建新目录失败: $(echo "$mk_err" | tail -n 2 | tr '\n' ' ' | head -c 180)"
                fi
                return 0
                ;;
            *)
                info "已取消"
                return 0
                ;;
        esac
    fi

    if [ "$use_file_level_move" -eq 1 ]; then
        local -a movable_files=("${own_inst_files[@]}")
        if [ -z "$shared_by" ] && [ ${#foreign_files[@]} -eq 0 ] && [ ${#sub_dirs[@]} -eq 0 ]; then
            movable_files+=("${unprefixed_files[@]}")
        fi

        if [ ${#movable_files[@]} -eq 0 ]; then
            info "原目录 \"${old_path}\" 下无本实例可迁移文件，正在网盘创建新目录: ${new_path} ..."
            if mk_err=$(rclone mkdir "${cur_remote}:${new_path}" 2>&1); then
                if [ -z "$shared_by" ] && [[ "$old_path" == "$new_path/"* ]]; then
                    rclone rmdir "${cur_remote}:${old_path}" >/dev/null 2>&1 || true
                fi
                CLOUD_PATH="$new_path"
                echo "$CLOUD_PATH" > "$CLOUD_PATH_FILE"
                success "云端目录已改为: $CLOUD_PATH（已在网盘 ${cur_remote} 创建就绪）"
            else
                error "网盘创建新目录失败，未修改当前路径: $(echo "$mk_err" | tail -n 2 | tr '\n' ' ' | head -c 180)"
                return 1
            fi
            return 0
        fi

        local extra_note=""
        [ -n "$shared_by" ] && extra_note="${extra_note}（原目录关联 ${shared_by}，仅迁移本实例文件）"
        [ ${#foreign_files[@]} -gt 0 ] && extra_note="${extra_note}（已自动跳过其它实例备份 ${#foreign_files[@]} 个）"
        echo -e "检测到网盘 (${cur_remote}) 原目录 \"${old_path}\" 下有 ${CYAN}${#movable_files[@]} 个${NC}本实例备份文件可迁移${extra_note}。"
        local mv_part_ans=""
        read -r -p "是否将这些文件同步移入网盘新目录 \"${new_path}\"? [Y/n] (默认 Y): " mv_part_ans
        if [[ ! "$mv_part_ans" =~ ^[nN]$ ]]; then
            if ! mk_err=$(rclone mkdir "${cur_remote}:${new_path}" 2>&1); then
                error "网盘创建目标目录失败，已取消修改: $(echo "$mk_err" | tail -n 2 | tr '\n' ' ' | head -c 180)"
                return 1
            fi
            info "正在网盘服务端逐个迁移文件 (${#movable_files[@]} 个): ${old_path} -> ${new_path} ..."
            local mv_ok=0 mv_fail=0 mf
            for mf in "${movable_files[@]}"; do
                if rclone moveto "${cur_remote}:${old_path}/${mf}" "${cur_remote}:${new_path}/${mf}"; then
                    ((++mv_ok))
                else
                    ((++mv_fail))
                fi
            done
            if [ "$mv_fail" -eq 0 ]; then
                if [ -z "$shared_by" ] && [[ "$new_path" != "$old_path/"* ]]; then
                    rclone rmdir "${cur_remote}:${old_path}" >/dev/null 2>&1 || true
                fi
                CLOUD_PATH="$new_path"
                echo "$CLOUD_PATH" > "$CLOUD_PATH_FILE"
                success "云端目录已改为: $CLOUD_PATH（已同步迁移 ${mv_ok} 个文件）"
            else
                warn "已迁移 ${mv_ok} 个文件，另有 ${mv_fail} 个文件迁移失败；请检查网盘目录"
                local force_part_ans=""
                read -r -p "是否仍将本实例云端目录切换为 \"${new_path}\"? [Y/n] (默认 Y): " force_part_ans
                if [[ ! "$force_part_ans" =~ ^[nN]$ ]]; then
                    CLOUD_PATH="$new_path"
                    echo "$CLOUD_PATH" > "$CLOUD_PATH_FILE"
                    warn "已切换云端目录为: $CLOUD_PATH"
                fi
            fi
        else
            info "保留原目录文件不迁移，正在网盘创建新目录: ${new_path} ..."
            if mk_err=$(rclone mkdir "${cur_remote}:${new_path}" 2>&1); then
                CLOUD_PATH="$new_path"
                echo "$CLOUD_PATH" > "$CLOUD_PATH_FILE"
                success "云端目录已改为: $CLOUD_PATH（已在网盘创建新目录，原目录文件保留未动）"
            else
                CLOUD_PATH="$new_path"
                echo "$CLOUD_PATH" > "$CLOUD_PATH_FILE"
                warn "本地配置已改为: $CLOUD_PATH，但网盘创建新目录失败: $(echo "$mk_err" | tail -n 2 | tr '\n' ' ' | head -c 180)"
            fi
        fi
        return 0
    fi

    # 常规独立目录（无父子重叠、无其它实例共用）：使用 rclone move 服务端整目录重命名/合并迁移
    local total_direct_files=$(( ${#own_inst_files[@]} + ${#unprefixed_files[@]} ))
    if [ ${#sub_dirs[@]} -eq 0 ]; then
        echo -e "检测到网盘 (${cur_remote}) 存在原目录 \"${old_path}\"（含文件 ${total_direct_files} 个）。"
        local mv_all_ans=""
        read -r -p "是否将网盘上的 \"${old_path}\" 同步重命名/迁移为 \"${new_path}\"? [Y/n] (默认 Y): " mv_all_ans
        if [[ "$mv_all_ans" =~ ^[nN]$ ]]; then
            info "已保留原目录不迁移，正在网盘创建新目录: ${new_path} ..."
            if mk_err=$(rclone mkdir "${cur_remote}:${new_path}" 2>&1); then
                CLOUD_PATH="$new_path"
                echo "$CLOUD_PATH" > "$CLOUD_PATH_FILE"
                success "云端目录已改为: $CLOUD_PATH（已在网盘创建新目录，原目录 ${old_path} 保留未动）"
            else
                CLOUD_PATH="$new_path"
                echo "$CLOUD_PATH" > "$CLOUD_PATH_FILE"
                warn "本地配置已改为: $CLOUD_PATH，但网盘创建新目录失败: $(echo "$mk_err" | tail -n 2 | tr '\n' ' ' | head -c 180)"
            fi
            return 0
        fi
    fi

    info "正在网盘服务端同步迁移目录: ${cur_remote}:${old_path} -> ${cur_remote}:${new_path} ..."
    if rclone move "${cur_remote}:${old_path}" "${cur_remote}:${new_path}" --delete-empty-src-dirs --progress; then
        rclone mkdir "${cur_remote}:${new_path}" >/dev/null 2>&1 || true
        rclone rmdir "${cur_remote}:${old_path}" >/dev/null 2>&1 || true
        CLOUD_PATH="$new_path"
        echo "$CLOUD_PATH" > "$CLOUD_PATH_FILE"
        success "云端目录已同步重命名/迁移为: $CLOUD_PATH"
    else
        error "网盘目录迁移失败，为防备份路径脱节，当前仍保留原路径: $CLOUD_PATH"
        local force_local_ans=""
        read -r -p "是否仅将本地配置强制改为 \"${new_path}\"（网盘文件稍后手动处理）? [y/N] (默认 N): " force_local_ans
        if [[ "$force_local_ans" =~ ^[yY]$ ]]; then
            CLOUD_PATH="$new_path"
            echo "$CLOUD_PATH" > "$CLOUD_PATH_FILE"
            warn "已仅将本地云端目录配置改为: $CLOUD_PATH"
        fi
        return 1
    fi
    return 0
}

# 配置定时云端保存（云盘全量保留 + 联动设置本地保留天数）
configure_cloud_schedule_interactive() {
    local remote cron_line
    remote=$(get_rclone_remote)
    cron_line=$(get_cloud_cron_line "$CURRENT_INSTANCE")
    if [ -z "$remote" ]; then
        if [ -n "$cron_line" ]; then
            warn "检测到本实例尚有定时云上传任务，但当前未配置云盘"
            local cl_orphan=""
            read -r -p "是否立即关闭该无效的定时上传任务? [Y/n] (默认 Y): " cl_orphan
            if [[ ! "$cl_orphan" =~ ^[nN]$ ]]; then
                clean_cloud_cron "$CURRENT_INSTANCE"
                clear_paused_backup_mode "cloud"
                success "已关闭无效的定时自动上传任务"
            fi
            return 0
        fi
        error "请先配置云盘 (选项 2)"
        return 1
    fi
    check_dependencies

    local cloud_cron_cmd="$ST_BIN --cloud-backup $CURRENT_INSTANCE"
    local cur_keep
    cur_keep=$(get_local_keep_days)

    echo -e "--------------------------------------------------------------"
    echo -e "留档规则：云盘端 ${CYAN}全量永久保留${NC} 所有历史存档（不自动删除旧包）；"
    echo -e "          服务器本地仅保留指定天数存档（可设 1~${MAX_LOCAL_KEEP_DAYS} 天），超期自动清理。"
    echo -e "--------------------------------------------------------------"

    local target_bj_h="" target_min=0 final_keep="$cur_keep" do_schedule=0

    if [ -n "$cron_line" ]; then
        local cur_bj_h cur_min ct_bj_disp copt=""
        cur_bj_h=$(cron_line_to_bj_hour "$cron_line")
        cur_min=$(cron_line_to_minute "$cron_line")
        ct_bj_disp=$(printf '%d:%02d' "$cur_bj_h" "$cur_min")
        echo -e "当前状态: ${GREEN}每天 ${ct_bj_disp} (北京时间) 自动上传${NC} | 云盘全量保留 | 本地保留 ${CYAN}${cur_keep} 天${NC}"
        echo -e "  1. 修改设置（上传时间 + 本地保留天数）"
        echo -e "  2. 仅修改本地保留天数 (当前: ${cur_keep} 天)"
        echo -e "  3. 关闭定时自动上传"
        echo -e "  0. 取消"
        read -r -p "选择: " copt
        case "$copt" in
            1)
                local h=""
                read -r -p "每天自动上传小时 (0-23, 北京时间, 直接回车保持 ${ct_bj_disp}): " h
                h="${h//[[:space:]]/}"
                if [ -z "$h" ]; then
                    target_bj_h="$cur_bj_h"
                    target_min="$cur_min"
                elif [[ "$h" =~ ^[0-9]+$ ]] && [ "$((10#$h))" -ge 0 ] && [ "$((10#$h))" -le 23 ]; then
                    target_bj_h=$((10#$h))
                    target_min=0
                else
                    error "无效小时输入（请输入 0-23 之间的整数）"
                    return 1
                fi
                do_schedule=1
                ;;
            2)
                local only_d=""
                read -r -p "本地服务器保留几天存档? [1-${MAX_LOCAL_KEEP_DAYS}, 当前 ${cur_keep} 天, 直接回车取消]: " only_d
                only_d="${only_d//[[:space:]]/}"
                if [ -z "$only_d" ]; then
                    info "已取消"
                    return 0
                elif ! [[ "$only_d" =~ ^[0-9]+$ ]] || [ "$((10#$only_d))" -lt 1 ] || [ "$((10#$only_d))" -gt "$MAX_LOCAL_KEEP_DAYS" ]; then
                    error "无效输入，请输入 1 ~ ${MAX_LOCAL_KEEP_DAYS} 之间的天数"
                    return 1
                fi
                final_keep=$((10#$only_d))
                apply_local_retention_days "$final_keep"
                success "设置完成：云盘全量保留，本地保留 ${final_keep} 天（${LOCAL_CLEAN_SUMMARY}）"
                return 0
                ;;
            3)
                clean_cloud_cron "$CURRENT_INSTANCE"
                clear_paused_backup_mode "cloud"
                success "已关闭定时自动上传"
                return 0
                ;;
            *)
                info "已取消"
                return 0
                ;;
        esac
    else
        local paused_ct="" h=""
        paused_ct=$(get_paused_backup_time "cloud")
        if [ -n "$paused_ct" ]; then
            echo -e "当前状态: ${YELLOW}⏸ 已随停用暂停 (原设每天 ${paused_ct} 北京时间 | 本地保留 ${cur_keep} 天)${NC}"
        else
            echo -e "当前状态: ${RED}未启用${NC}（当前本地保留设置: ${cur_keep} 天）"
        fi
        read -r -p "每天自动上传小时 (0-23, 北京时间, 直接回车取消${paused_ct:+；输入 - 清除暂停计划}): " h
        h="${h//[[:space:]]/}"
        if [ "$h" == "-" ] && [ -n "$paused_ct" ]; then
            clear_paused_backup_mode "cloud"
            success "已清除暂停中的云端定时上传计划"
            return 0
        elif [ -z "$h" ]; then
            info "已取消"
            return 0
        elif [[ "$h" =~ ^[0-9]+$ ]] && [ "$((10#$h))" -ge 0 ] && [ "$((10#$h))" -le 23 ]; then
            target_bj_h=$((10#$h))
            target_min=0
            do_schedule=1
        else
            error "无效小时输入（请输入 0-23 之间的整数）"
            return 1
        fi
    fi

    if [ "$do_schedule" -eq 1 ]; then
        local ask_d=""
        while true; do
            read -r -p "本地服务器保留几天存档? [1-${MAX_LOCAL_KEEP_DAYS}, 直接回车默认 ${cur_keep} 天, 输入 q 取消]: " ask_d
            ask_d="${ask_d//[[:space:]]/}"
            if [ -z "$ask_d" ]; then
                final_keep="$cur_keep"
                break
            elif [[ "$ask_d" =~ ^[qQ]$ ]]; then
                info "已取消"
                return 0
            elif [[ "$ask_d" =~ ^[0-9]+$ ]] && [ "$((10#$ask_d))" -ge 1 ] && [ "$((10#$ask_d))" -le "$MAX_LOCAL_KEEP_DAYS" ]; then
                final_keep=$((10#$ask_d))
                break
            else
                warn "请输入 1 ~ ${MAX_LOCAL_KEEP_DAYS} 之间的整数（或输入 q 取消）"
            fi
        done

        local h_local t_disp
        h_local=$(bj_to_local_hour "$target_bj_h")
        t_disp=$(printf '%d:%02d' "$target_bj_h" "$target_min")
        apply_local_retention_days "$final_keep"
        clean_cloud_cron "$CURRENT_INSTANCE"
        (crontab -l 2>/dev/null; echo "$target_min $h_local * * * $cloud_cron_cmd") | crontab -
        clear_paused_backup_mode "all"
        success "设置完成：每天 ${t_disp} (北京时间) 自动上传云盘（云盘全量保留，本地保留 ${final_keep} 天；${LOCAL_CLEAN_SUMMARY}）"

        if [ -n "$(get_local_cron_line "$CURRENT_INSTANCE")" ]; then
            local close_lb=""
            read -r -p "检测到本实例开启了「纯本地定时备份」，定时云备份已含每日自动本地打包，是否关闭重复的纯本地定时任务并纳管已有本地包? [Y/n] (默认 Y): " close_lb
            if [[ ! "$close_lb" =~ ^[nN]$ ]]; then
                clean_local_cron "$CURRENT_INSTANCE"
                adopt_local_to_cloud_backups 0 "$final_keep"
                info "已同步关闭纯本地定时备份任务"
            fi
        elif [ -d "$BACKUP_DIR" ]; then
            local leftover_l=0
            leftover_l=$(find "$BACKUP_DIR" -maxdepth 1 -type f -name "ST${CURRENT_INSTANCE}_Backup_*_LOCAL.tar.gz" 2>/dev/null | wc -l)
            if [ "$leftover_l" -gt 0 ]; then
                local adopt_lb=""
                read -r -p "检测到本地遗留 ${leftover_l} 份旧的 _LOCAL 定时包，是否纳管进当前本地 ${final_keep} 天保留窗口? [Y/n] (默认 Y): " adopt_lb
                if [[ ! "$adopt_lb" =~ ^[nN]$ ]]; then
                    adopt_local_to_cloud_backups 0 "$final_keep"
                fi
            fi
        fi
    fi
    return 0
}

cloud_menu() {
    while true; do
        clear
        echo -e "=============================================================="
        echo -e "   云端备份管理 [实例 $CURRENT_INSTANCE]"
        echo -e "=============================================================="
        if command -v rclone &> /dev/null; then
            echo -e "rclone 状态: ${GREEN}● 已安装${NC} ($(rclone version 2>/dev/null | head -1 | awk '{print $2}'))"
        else
            echo -e "rclone 状态: ${RED}✗ 未安装${NC}"
        fi

        local all_remotes active_remote other_dedicated
        all_remotes=$(list_rclone_remotes)
        active_remote=$(get_rclone_remote)
        if [ -n "$all_remotes" ]; then
            echo -e "已配置云盘:"
            while IFS= read -r r; do
                [ -z "$r" ] && continue
                local label=""
                label=$(format_remote_label "$r")
                if [ "$r" == "$active_remote" ]; then
                    echo -e "  ${GREEN}● $label${NC} (remote: $r) ${YELLOW}[活跃]${NC}"
                else
                    echo -e "  ○ $label (remote: $r)"
                fi
            done <<< "$all_remotes"
        else
            echo -e "云盘配置: ${YELLOW}未配置${NC}"
            other_dedicated=$(list_all_instance_dedicated_remotes | tr '\n' ' ' | sed 's/[[:space:]]*$//')
            if [ -n "$other_dedicated" ]; then
                echo -e "共享提示: ${CYAN}检测到本机其它实例已配云盘 (${other_dedicated})，进 [2] 可一键设为整机共享（免重授权）${NC}"
            fi
        fi

        local cur_local_keep
        cur_local_keep=$(get_local_keep_days)
        echo -e "云端目录: ${CYAN}$CLOUD_PATH${NC}"
        echo -e "云端留档: ${CYAN}全量永久保留（网盘不自动删旧包）${NC}"
        echo -e "本地留存: ${CYAN}保留最近 ${cur_local_keep} 天本地存档${NC}（超期仅清理服务器本地，可在 [6] 中修改）"

        local cron_line local_only_line
        cron_line=$(get_cloud_cron_line "$CURRENT_INSTANCE")
        local_only_line=$(get_local_cron_line "$CURRENT_INSTANCE")
        if [ -n "$cron_line" ]; then
            local ct_bj_disp
            ct_bj_disp=$(cron_line_to_bj_time "$cron_line")
            echo -e "定时上传: ${GREEN}每天 ${ct_bj_disp} (北京时间) 自动备份上传${NC} ${CYAN}(云盘全量 | 本地留 ${cur_local_keep} 天)${NC}"
            if [ -z "$active_remote" ]; then
                echo -e "${RED}⚠ 定时上传任务存在但本实例尚未配置云盘，备份不会上传${NC}"
                echo -e "${RED}  请进入 [2. 配置云盘] 完成配置，或 [6. 定时云端保存设置] 关闭任务${NC}"
            fi
        else
            local cp_paused_disp="" lp_paused_in_c=""
            cp_paused_disp=$(get_paused_backup_time "cloud")
            lp_paused_in_c=$(get_paused_backup_time "local")
            if [ -n "$cp_paused_disp" ]; then
                echo -e "定时上传: ${YELLOW}⏸ 已随停用暂停 — 原设每天 ${cp_paused_disp} (北京时间)，启动实例时将提示恢复${NC}"
            else
                echo -e "定时上传: ${RED}未启用${NC}"
            fi
            if [ -n "$local_only_line" ]; then
                echo -e "本地定时: ${CYAN}● 当前已启用纯本地定时备份 (每天 $(cron_line_to_bj_time "$local_only_line") 北京时间，保留 $(get_local_keep_days) 天)${NC}"
            elif [ -n "$lp_paused_in_c" ]; then
                echo -e "本地定时: ${YELLOW}⏸ 纯本地定时备份已随停用暂停 (原设每天 ${lp_paused_in_c} 北京时间，保留 $(get_local_keep_days) 天)${NC}"
            fi
        fi

        if [ -f "$CLOUD_LOG_FILE" ]; then
            local last_log
            last_log=$(tail -n 1 "$CLOUD_LOG_FILE")
            [ -n "$last_log" ] && echo -e "最近执行: ${YELLOW}${last_log}${NC}"
        fi

        echo -e "--------------------------------------------------------------"
        echo -e "  1. 安装 rclone"
        echo -e "  2. 配置云盘 (支持整机一次授权共享 / 已有凭证一键转共享)"
        echo -e "  3. 手动上传本地备份到云盘"
        echo -e "  4. 查看云端备份"
        echo -e "  5. 从云端下载备份"
        echo -e "  6. 定时云端保存设置 (上传时间 / 本地保留天数)"
        echo -e "  7. 删除云盘配置"
        echo -e "  8. 修改云端目录路径 (支持 st/子目录 同步改名/迁移)"
        echo -e "  9. 切换活跃云盘（同时配置两个时使用）"
        echo -e " 10. 立即执行一次自动云备份 / 查看备份日志"
        echo -e "--------------------------------------------------------------"
        echo -e "  0. 返回上级"
        echo -e "=============================================================="
        echo ""
        read -p " 请选择: " opt

        case $opt in
            1)
                if command -v rclone &> /dev/null; then
                    warn "rclone 已安装"
                else
                    check_dependencies
                    info "正在安装 rclone..."
                    curl -fsSL https://rclone.org/install.sh | bash
                    command -v rclone &> /dev/null && success "rclone 安装完成" || error "rclone 安装失败，请检查网络"
                fi
                ;;
            2)
                if ! command -v rclone &> /dev/null; then
                    error "请先安装 rclone (选项 1)"; read -p "按回车继续..."; continue
                fi
                local has_ded_remotes=""
                has_ded_remotes=$(list_all_instance_dedicated_remotes)
                echo -e "--------------------------------------------------------------"
                echo -e "请选择云盘授权范围:"
                echo -e "  1. ${GREEN}整机共享云盘${NC}（推荐：本机认证一次，所有实例及新建实例自动共用）"
                echo -e "  2. 仅当前实例独立云盘（实例 ${CURRENT_INSTANCE} 专用，适合绑定不同网盘账号）"
                if [ -n "$has_ded_remotes" ]; then
                    echo -e "  3. ${CYAN}将本机已有实例的云盘直接提拔为「整机共享」（免重新浏览器授权）${NC}"
                fi
                echo -e "  0. 取消"
                echo -e "--------------------------------------------------------------"
                local scope_sel="" is_shared_scope=1 remote_prefix="stx"
                if [ -n "$has_ded_remotes" ]; then
                    read -r -p "选择 [1/2/3/0, 直接回车默认 1]: " scope_sel
                else
                    read -r -p "选择 [1/2/0, 直接回车默认 1]: " scope_sel
                fi
                scope_sel="${scope_sel:-1}"
                case "$scope_sel" in
                    1) is_shared_scope=1; remote_prefix="stx" ;;
                    2) is_shared_scope=0; remote_prefix="st${CURRENT_INSTANCE}" ;;
                    3)
                        if [ -n "$has_ded_remotes" ]; then
                            promote_instance_remote_interactive
                            read -p "按回车继续..."
                            continue
                        else
                            error "无效选择"; read -p "按回车继续..."; continue
                        fi
                        ;;
                    0) info "已取消"; read -p "按回车继续..."; continue ;;
                    *) error "无效选择"; read -p "按回车继续..."; continue ;;
                esac

                echo -e "--------------------------------------------------------------"
                echo -e "请选择网盘类型:"
                echo -e "  1. Google Drive"
                echo -e "  2. OneDrive"
                echo -e "--------------------------------------------------------------"
                read -p "选择 [1/2]: " cloud_type
                local remote_name="" drive_type=""
                case $cloud_type in
                    1) remote_name="${remote_prefix}-gdrive"; drive_type="drive" ;;
                    2) remote_name="${remote_prefix}-onedrive"; drive_type="onedrive" ;;
                    *) error "无效选择"; read -p "按回车继续..."; continue ;;
                esac
                local do_overwrite_remote=0
                if rclone listremotes 2>/dev/null | grep -qx "${remote_name}:"; then
                    warn "已存在 $remote_name 配置"
                    read -p "确认覆盖现有配置? (y/n): " ow
                    if [ "$ow" != "y" ]; then
                        info "已取消，保留原配置"
                        read -p "按回车继续..."; continue
                    fi
                    do_overwrite_remote=1
                fi
                local -a gd_client_args=()
                local gd_custom_cid="" gd_custom_csec=""
                if [ "$drive_type" == "drive" ]; then
                    echo -e "${CYAN}提示: 直接按回车即可免申请跳过（上传已内置 32M~512M 自适应大分片防公共配额限流）${NC}"
                    read -r -p "自定义 Google Client ID (选填，直接回车跳过): " gd_custom_cid
                    gd_custom_cid="${gd_custom_cid//[[:space:]]/}"
                    if [ -n "$gd_custom_cid" ]; then
                        read -r -p "请输入对应的 Google Client Secret: " gd_custom_csec
                        gd_custom_csec="${gd_custom_csec//[[:space:]]/}"
                        if [ -z "$gd_custom_csec" ]; then
                            warn "未输入 Client Secret，已改用 rclone 默认内置凭证"
                            gd_custom_cid=""
                        else
                            gd_client_args=(client_id "$gd_custom_cid" client_secret "$gd_custom_csec")
                        fi
                    fi
                fi
                if [ -z "$DISPLAY" ] && ! command -v xdg-open &> /dev/null; then
                    local ssh_ip ipv4 ipv6 server_ip ssh_user
                    ssh_user="${SUDO_USER:-root}"
                    ssh_ip=$(echo "$SSH_CONNECTION" | awk '{print $3}')
                    ssh_ip="${ssh_ip#::ffff:}"
                    ipv4=$(curl -s4 --connect-timeout 3 ip.sb 2>/dev/null || curl -s4 --connect-timeout 3 ifconfig.me 2>/dev/null)
                    [ -z "$ipv4" ] && ipv4=$(hostname -I 2>/dev/null | tr ' ' '\n' | grep -E '^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$' | grep -v '^127\.' | head -1)
                    ipv6=$(curl -s6 --connect-timeout 3 ip.sb 2>/dev/null || curl -s6 --connect-timeout 3 ifconfig.me 2>/dev/null)
                    [ -z "$ipv6" ] && ipv6=$(hostname -I 2>/dev/null | tr ' ' '\n' | grep ':' | grep -vE '^(fe80|::1)' | head -1)

                    if [ -n "$ssh_ip" ]; then
                        server_ip="$ssh_ip"
                    elif [ -n "$ipv4" ] && [ -n "$ipv6" ]; then
                        echo -e "${CYAN}检测到服务器同时有 IPv4 与 IPv6 地址${NC}"
                        echo -e "  1. IPv4: ${GREEN}$ipv4${NC}"
                        echo -e "  2. IPv6: ${GREEN}$ipv6${NC}"
                        read -p "SSH 端口转发使用哪个? [1/2, 默认 1]: " ip_choice
                        case "$ip_choice" in
                            2) server_ip="$ipv6" ;;
                            *) server_ip="$ipv4" ;;
                        esac
                    elif [ -n "$ipv4" ]; then
                        server_ip="$ipv4"
                    elif [ -n "$ipv6" ]; then
                        server_ip="$ipv6"
                        info "未检测到 IPv4 地址，使用 IPv6"
                    else
                        server_ip="你的服务器IP"
                        warn "未能自动检测到服务器 IP，请在 ssh 命令里手填"
                    fi
                    echo -e "${CYAN}==============================================================${NC}"
                    echo -e "${CYAN}  检测到无图形界面的服务器，请选择授权方式${NC}"
                    echo -e "${CYAN}==============================================================${NC}"
                    echo ""
                    echo -e "  ${GREEN}1.${NC} SSH 端口转发（${YELLOW}推荐，无需本地装 rclone${NC}）"
                    echo -e "  ${GREEN}2.${NC} 本地电脑运行 rclone authorize（支持超长 OneDrive Token 粘贴）"
                    echo ""
                    read -p "选择 [1/2]: " auth_method
                    case $auth_method in
                        1)
                            echo ""
                            echo -e "${YELLOW}请按以下步骤操作：${NC}"
                            echo -e "  1. 本地新开一个终端运行: ${CYAN}ssh -L 53682:127.0.0.1:53682 ${ssh_user}@${server_ip}${NC}"
                            echo -e "  2. 保持该终端不关闭，回到这里按回车"
                            echo -e "  3. 在本地浏览器打开 rclone 显示的 http://127.0.0.1:53682/... 链接完成授权"
                            read -p "按回车继续..."
                            [ "$do_overwrite_remote" -eq 1 ] && rclone config delete "$remote_name" 2>/dev/null
                            rclone config create "$remote_name" "$drive_type" "${gd_client_args[@]}" 2>&1
                            ;;
                        2)
                            echo ""
                            echo -e "${YELLOW}请在你的本地电脑终端运行：${NC}"
                            if [ -n "$gd_custom_cid" ]; then
                                echo -e "  ${CYAN}rclone authorize \"${drive_type}\" \"${gd_custom_cid}\" \"${gd_custom_csec}\"${NC}"
                            else
                                echo -e "  ${CYAN}rclone authorize \"${drive_type}\"${NC}"
                            fi
                            echo -e "浏览器授权完成后，复制终端里 Paste the following 下方那整段 ${YELLOW}{...} JSON${NC}"
                            echo -e "${CYAN}(支持超 4KB 长 Token 与 Windows 终端多行折行直接粘贴；直接按回车可取消)${NC}"
                            local token_json
                            token_json=$(read_long_token "请粘贴 token JSON: ")
                            if [ -z "$token_json" ]; then
                                warn "未检测到有效 JSON 输入，已取消"
                                read -p "按回车继续..."; continue
                            elif ! echo "$token_json" | grep -q '"access_token"'; then
                                error "token 格式不正确（未识别到 access_token 字段）"
                                read -p "按回车继续..."; continue
                            fi
                            info "正在创建云盘配置（若 OneDrive 询问盘符，直接按默认提示回车即可）..."
                            [ "$do_overwrite_remote" -eq 1 ] && rclone config delete "$remote_name" 2>/dev/null
                            rclone config create "$remote_name" "$drive_type" "${gd_client_args[@]}" config_refresh_token false token "$token_json"
                            ;;
                        *) error "无效选择"; read -p "按回车继续..."; continue ;;
                    esac
                else
                    read -p "按回车开始配置..."
                    [ "$do_overwrite_remote" -eq 1 ] && rclone config delete "$remote_name" 2>/dev/null
                    rclone config create "$remote_name" "$drive_type" "${gd_client_args[@]}" 2>&1
                fi
                if rclone listremotes 2>/dev/null | grep -qx "${remote_name}:"; then
                    if [ "$is_shared_scope" -eq 1 ]; then
                        success "整机共享云盘配置完成: $remote_name"
                        apply_shared_remote_to_instances "$remote_name"
                    else
                        echo "$remote_name" > "$ACTIVE_REMOTE_FILE"
                        success "当前实例独立云盘配置完成并已设为活跃云盘: $remote_name"
                    fi
                    info "测试云端连接..."
                    if rclone mkdir "${remote_name}:${CLOUD_PATH}"; then
                        success "连接成功，已就绪云端目录: ${CLOUD_PATH}"
                        [ "$is_shared_scope" -eq 1 ] && offer_cleanup_redundant_dedicated_remotes "$remote_name"
                    else
                        warn "连接测试失败（常见于 OneDrive 无头粘贴 Token 后尚未绑定 drive_id 盘符）"
                        local reconn_ans=""
                        read -p "是否立即运行交互重连 (rclone config reconnect ${remote_name}:) 绑定盘符? [Y/n] (默认 Y): " reconn_ans
                        if [[ ! "$reconn_ans" =~ ^[nN]$ ]]; then
                            rclone config reconnect "${remote_name}:"
                            info "正在重新测试云端连接..."
                            if rclone mkdir "${remote_name}:${CLOUD_PATH}"; then
                                success "重连并测试成功，已就绪云端目录: ${CLOUD_PATH}"
                                [ "$is_shared_scope" -eq 1 ] && offer_cleanup_redundant_dedicated_remotes "$remote_name"
                            else
                                warn "重连后目录创建仍未成功，请检查网络或重新配置"
                            fi
                        fi
                    fi
                else
                    error "配置失败"
                fi
                ;;
            3)
                local remote
                remote=$(get_rclone_remote)
                if [ -z "$remote" ]; then error "请先配置云盘 (选项 2)"; read -p "按回车继续..."; continue; fi
                local local_files=()
                mapfile -t local_files < <(ls -t "$BACKUP_DIR"/*.tar.gz 2>/dev/null)
                if [ ${#local_files[@]} -eq 0 ]; then warn "暂无本地备份"; read -p "按回车继续..."; continue; fi
                echo -e "--------------------------------------------------------------"
                echo -e "选择要上传的备份:"
                local idx=1 f
                for f in "${local_files[@]}"; do
                    echo -e "  $idx. $(basename "$f") ($(du -h "$f" | cut -f1))"
                    ((idx++))
                done
                echo -e "  0. 取消"
                read -p "选择: " sel
                if [ "$sel" == "0" ] || [ -z "$sel" ]; then continue; fi
                if [[ "$sel" =~ ^[0-9]+$ ]]; then
                    local fidx=$((sel-1))
                    if [ $fidx -ge 0 ] && [ $fidx -lt ${#local_files[@]} ]; then
                        local upload_file="${local_files[$fidx]}"
                        build_rclone_transfer_args "$remote" "upload" "$upload_file"
                        info "正在上传: $(basename "$upload_file") -> ${remote}:${CLOUD_PATH}/ (${RCLONE_TRANSFER_DESC})"
                        rclone copy "$upload_file" "${remote}:${CLOUD_PATH}/" "${RCLONE_TRANSFER_ARGS[@]}" --progress && \
                            success "上传完成" || error "上传失败"
                    else error "无效选择"; fi
                else
                    error "无效选择"
                fi
                ;;
            4)
                local remote
                remote=$(get_rclone_remote)
                if [ -z "$remote" ]; then error "请先配置云盘 (选项 2)"; read -p "按回车继续..."; continue; fi
                echo -e "--------------------------------------------------------------"
                echo -e "${CYAN}=== 云端备份列表 (${remote}:${CLOUD_PATH}/) ===${NC}"
                echo ""
                local lsf_output lsf_rc
                lsf_output=$(rclone lsf "${remote}:${CLOUD_PATH}/" --format "tsp" 2>&1)
                lsf_rc=$?
                if [ $lsf_rc -ne 0 ]; then
                    warn "云端连接失败或目录不存在"
                    echo -e "${YELLOW}rclone 错误信息:${NC}"
                    echo "$lsf_output" | head -5
                elif [ -z "$lsf_output" ]; then
                    warn "云端当前无备份文件"
                else
                    while IFS= read -r line; do
                        echo -e "  $line"
                    done <<< "$lsf_output"
                fi
                echo ""
                ;;
            5)
                local remote
                remote=$(get_rclone_remote)
                if [ -z "$remote" ]; then error "请先配置云盘 (选项 2)"; read -p "按回车继续..."; continue; fi
                local cloud_files=()
                mapfile -t cloud_files < <(rclone lsf "${remote}:${CLOUD_PATH}/" --files-only 2>/dev/null)
                if [ ${#cloud_files[@]} -eq 0 ]; then warn "云端无备份或连接失败"; read -p "按回车继续..."; continue; fi
                echo -e "选择要下载的备份:"
                local idx=1 f
                for f in "${cloud_files[@]}"; do echo -e "  $idx. $f"; ((idx++)); done
                echo -e "  0. 取消"
                read -p "选择: " sel
                if [ "$sel" == "0" ] || [ -z "$sel" ]; then continue; fi
                if [[ "$sel" =~ ^[0-9]+$ ]]; then
                    local fidx=$((sel-1))
                    if [ $fidx -ge 0 ] && [ $fidx -lt ${#cloud_files[@]} ]; then
                        local remote_fname="${cloud_files[$fidx]}"
                        local dl_base="${remote_fname%.tar.gz}"
                        dl_base="${dl_base%_CLOUD}"
                        dl_base="${dl_base%_LOCAL}"
                        dl_base="${dl_base%_AUTO}"
                        dl_base="${dl_base%_DOWNLOADED}"
                        local local_fname
                        local_fname=$(next_unique_backup_name "$BACKUP_DIR" "${dl_base}_DOWNLOADED" ".tar.gz")
                        local tmp_dl="$BACKUP_DIR/.dl_tmp_$$"
                        mkdir -p "$tmp_dl"
                        build_rclone_transfer_args "$remote" "download"
                        info "正在下载: ${remote_fname} -> ${local_fname} (${RCLONE_TRANSFER_DESC})"
                        if rclone copy "${remote}:${CLOUD_PATH}/${remote_fname}" "$tmp_dl/" "${RCLONE_TRANSFER_ARGS[@]}" --progress && \
                           [ -f "$tmp_dl/$remote_fname" ] && \
                           mv -f "$tmp_dl/$remote_fname" "$BACKUP_DIR/$local_fname"; then
                            rm -rf "$tmp_dl"
                            success "下载完成: $BACKUP_DIR/$local_fname（已存为云端下载包，不会被定时清理误删）"
                        else
                            rm -rf "$tmp_dl"
                            error "下载失败"
                        fi
                    else error "无效选择"; fi
                else
                    error "无效选择"
                fi
                ;;
            6)
                configure_cloud_schedule_interactive
                ;;
            7)
                local remotes_list
                remotes_list=$(list_rclone_remotes)
                if [ -z "$remotes_list" ]; then
                    warn "无云盘配置"
                else
                    local remote_count target_remote=""
                    remote_count=$(echo "$remotes_list" | wc -l)
                    if [ "$remote_count" -eq 1 ]; then
                        target_remote="$remotes_list"
                    else
                        echo -e "已配置云盘:"
                        local i=1 r
                        local -a rmarr=()
                        while IFS= read -r r; do
                            rmarr+=("$r")
                            echo -e "  $i. $(format_remote_label "$r") ($r)"
                            ((i++))
                        done <<< "$remotes_list"
                        echo -e "  0. 取消"
                        read -p "要删除哪一个? " del_sel
                        if [[ "$del_sel" =~ ^[1-9][0-9]*$ ]] && [ "$del_sel" -le "${#rmarr[@]}" ]; then
                            target_remote="${rmarr[$((del_sel-1))]}"
                        fi
                    fi
                    if [ -n "$target_remote" ]; then
                        if [[ "$target_remote" =~ ^stx-(gdrive|onedrive)$ ]]; then
                            local idx using_str=""
                            for idx in $(seq 1 "$MAX_INSTANCES"); do
                                [ -f "/root/SillyTavern_${idx}/config.yaml" ] || continue
                                if [ "$(get_rclone_remote "$idx")" == "$target_remote" ]; then
                                    using_str="${using_str:+${using_str}, }实例${idx}"
                                fi
                            done
                            warn "注意: ${target_remote} 是「整机共享云盘」，当前正被以下实例使用: ${using_str:-无}"
                            read -p "确认从整机删除共享云盘配置 ($target_remote)? (y/n): " c
                            if [ "$c" == "y" ]; then
                                rclone config delete "$target_remote"
                                if [ -f "$SHARED_ACTIVE_REMOTE_FILE" ] && [ "$(tr -d '[:space:]' < "$SHARED_ACTIVE_REMOTE_FILE" 2>/dev/null)" == "$target_remote" ]; then
                                    rm -f "$SHARED_ACTIVE_REMOTE_FILE"
                                fi
                                local saved_del_inst="$CURRENT_INSTANCE"
                                for idx in $(seq 1 "$MAX_INSTANCES"); do
                                    if [ -f "/root/.st${idx}_active_remote" ] && [ "$(tr -d '[:space:]' < "/root/.st${idx}_active_remote" 2>/dev/null)" == "$target_remote" ]; then
                                        rm -f "/root/.st${idx}_active_remote"
                                    fi
                                    [ -f "/root/SillyTavern_${idx}/config.yaml" ] || continue
                                    load_instance "$idx"
                                    if [ -z "$(get_rclone_remote "$idx")" ]; then
                                        if [ -n "$(get_cloud_cron_line "$idx")" ] || [ -n "$(get_paused_backup_time "cloud")" ]; then
                                            clean_cloud_cron "$idx"
                                            clear_paused_backup_mode "cloud"
                                            info "实例 ${idx} 已无可用云盘配置，已同步关闭其定时自动上传"
                                        fi
                                    fi
                                done
                                load_instance "$saved_del_inst"
                                success "整机共享云盘配置已删除: $target_remote"
                            fi
                        else
                            read -p "确认删除当前实例独立云盘配置 ($target_remote)? (y/n): " c
                            if [ "$c" == "y" ]; then
                                rclone config delete "$target_remote"
                                if [ -f "$ACTIVE_REMOTE_FILE" ] && [ "$(tr -d '[:space:]' < "$ACTIVE_REMOTE_FILE" 2>/dev/null)" == "$target_remote" ]; then
                                    rm -f "$ACTIVE_REMOTE_FILE"
                                fi
                                local fallback_r
                                fallback_r=$(get_rclone_remote)
                                if [ -n "$fallback_r" ]; then
                                    info "本实例已自动切换使用可用云盘: ${fallback_r} ($(format_remote_label "$fallback_r"))"
                                else
                                    clean_cloud_cron "$CURRENT_INSTANCE"
                                    clear_paused_backup_mode "cloud"
                                    info "本实例已无任何云盘配置，已同步关闭定时自动上传"
                                fi
                                success "云盘配置已删除: $target_remote"
                            fi
                        fi
                    fi
                fi
                ;;
            8)
                change_cloud_folder_interactive
                ;;
            9)
                local remotes_list
                remotes_list=$(list_rclone_remotes)
                if [ -z "$remotes_list" ]; then
                    warn "尚未配置云盘"
                else
                    local cur_active
                    cur_active=$(get_rclone_remote)
                    echo -e "当前活跃: ${GREEN}${cur_active:-无}${NC}${cur_active:+ ($(format_remote_label "$cur_active"))}"
                    echo -e "可选云盘:"
                    local i=1 r
                    local -a rmarr=()
                    while IFS= read -r r; do
                        rmarr+=("$r")
                        echo -e "  $i. $(format_remote_label "$r") ($r)"
                        ((i++))
                    done <<< "$remotes_list"
                    echo -e "  0. 取消"
                    read -p "切换到? " sw_sel
                    if [[ "$sw_sel" =~ ^[1-9][0-9]*$ ]] && [ "$sw_sel" -le "${#rmarr[@]}" ]; then
                        local chosen_r="${rmarr[$((sw_sel-1))]}"
                        echo "$chosen_r" > "$ACTIVE_REMOTE_FILE"
                        if [[ "$chosen_r" =~ ^stx-(gdrive|onedrive)$ ]] && [ ! -f "$SHARED_ACTIVE_REMOTE_FILE" ]; then
                            echo "$chosen_r" > "$SHARED_ACTIVE_REMOTE_FILE"
                        fi
                        success "已切换活跃云盘: ${chosen_r} ($(format_remote_label "$chosen_r"))"
                    fi
                fi
                ;;
            10)
                echo -e "--------------------------------------------------------------"
                echo -e "  1. 立即执行一次自动云备份（打包上传至云盘全量保留 + 本地按 $(get_local_keep_days) 天清理旧包）"
                echo -e "  2. 查看最近自动备份日志 ($CLOUD_LOG_FILE)"
                echo -e "  0. 返回"
                echo -e "--------------------------------------------------------------"
                read -p "选择: " t_sel
                case "$t_sel" in
                    1) run_cloud_backup_job 0 ;;
                    2)
                        echo -e "--------------------------------------------------------------"
                        if [ -f "$CLOUD_LOG_FILE" ]; then
                            tail -n 30 "$CLOUD_LOG_FILE"
                        else
                            warn "尚无自动云备份日志记录"
                        fi
                        echo -e "--------------------------------------------------------------"
                        ;;
                esac
                ;;
            0) return ;;
        esac
        read -p "按回车继续..."
    done
}

data_menu() {
    while true; do
        clear
        echo -e "=============================================================="
        echo -e "   备份与数据管理 [实例 $CURRENT_INSTANCE]"
        echo -e "=============================================================="
        [ ! -d "$BACKUP_DIR" ] && mkdir -p "$BACKUP_DIR"
        local files=()
        mapfile -t files < <(ls -t "$BACKUP_DIR"/*.tar.gz 2>/dev/null)
        echo -e "  1. 创建新备份"
        echo -e "--------------------------------------------------------------"
        if [ ${#files[@]} -eq 0 ]; then
            echo -e "  (暂无备份文件)"
        else
            local i=0 file f_name f_size f_time mark
            for file in "${files[@]}"; do
                f_name=$(basename "$file")
                f_size=$(du -h "$file" | cut -f1)
                f_time=$(TZ="$BJ_TZ" date -r "$file" "+%Y-%m-%d %H:%M")
                mark=""
                [[ "$f_name" == *_AUTO.tar.gz ]] && mark="（自动备份）"
                [[ "$f_name" == *_LOCAL.tar.gz ]] && mark="（本地定时备份）"
                [[ "$f_name" == *_CLOUD.tar.gz ]] && mark="（定时云备份）"
                [[ "$f_name" == *_DOWNLOADED.tar.gz ]] && mark="（云端下载）"
                echo -e "  $((i+2)). $f_name"
                echo -e "     >> 大小: $f_size  |  时间: $f_time${mark}"
                echo -e "--------------------------------------------------------------"
                ((++i))
            done
        fi
        local dm_keep dm_lc dm_cc dm_lp dm_cp dm_local_badge dm_cloud_badge=""
        dm_keep=$(get_local_keep_days)
        dm_lc=$(get_local_cron_line "$CURRENT_INSTANCE")
        dm_cc=$(get_cloud_cron_line "$CURRENT_INSTANCE")
        dm_lp=$(get_paused_backup_time "local")
        dm_cp=$(get_paused_backup_time "cloud")
        if [ -n "$dm_lc" ]; then
            local dm_lh
            dm_lh=$(cron_line_to_bj_time "$dm_lc")
            dm_local_badge="${GREEN}[已开启: 每天 ${dm_lh} | 保留 ${dm_keep} 天]${NC}"
        elif [ -n "$dm_lp" ]; then
            dm_local_badge="${YELLOW}[已暂停: 每天 ${dm_lp} | 保留 ${dm_keep} 天]${NC}"
        else
            dm_local_badge="${YELLOW}[未启用 | 保留 ${dm_keep} 天]${NC}"
        fi
        if [ -n "$dm_cc" ]; then
            local dm_ch
            dm_ch=$(cron_line_to_bj_time "$dm_cc")
            dm_cloud_badge=" ${GREEN}[定时上传: 每天 ${dm_ch} | 云盘全量 / 本地留 ${dm_keep} 天]${NC}"
        elif [ -n "$dm_cp" ]; then
            dm_cloud_badge=" ${YELLOW}[已暂停: 每天 ${dm_cp} | 云盘全量 / 本地留 ${dm_keep} 天]${NC}"
        fi
        echo -e "  0. 返回主菜单"
        echo -e "--------------------------------------------------------------"
        echo -e "  l. ⏱ 本地定时备份设置 (免云盘/自定义天数) ${dm_local_badge}"
        echo -e "  c. ☁ 云端备份管理${dm_cloud_badge}"
        echo -e "=============================================================="
        echo ""
        read -p " 请选择: " choice
        if [ "$choice" == "0" ]; then return; fi
        if [ "$choice" == "l" ] || [ "$choice" == "L" ]; then local_backup_menu; continue; fi
        if [ "$choice" == "c" ] || [ "$choice" == "C" ]; then cloud_menu; continue; fi
        if [ "$choice" == "1" ]; then
            if has_user_data; then
                local bname
                bname=$(next_unique_backup_name "$BACKUP_DIR" "ST${CURRENT_INSTANCE}_Backup_$(TZ="$BJ_TZ" date +%Y%m%d_%H%M%S)" ".tar.gz")
                if pack_user_data "$BACKUP_DIR/$bname"; then
                    success "备份已创建: $bname"
                    read -p "上传到其他机器 (SCP)? (y/n): " up
                    [ "$up" == "y" ] && perform_scp_upload "$BACKUP_DIR/$bname"
                else
                    error "备份失败: $PACK_LAST_ERR"
                fi
            else
                error "未检测到有效用户数据目录: $ST_DIR/data"
            fi
            read -p "按回车继续..."; continue
        fi
        if ! [[ "$choice" =~ ^[0-9]+$ ]]; then
            warn "无效输入"
            read -p "按回车继续..."; continue
        fi
        local idx=$((choice-2))
        if [ $idx -ge 0 ] && [ $idx -lt ${#files[@]} ]; then
            local target="${files[$idx]}"
            echo -e "选中: ${GREEN}$(basename "$target")${NC}"
            echo -e "  1. 恢复数据  2. 远程上传(SCP)  3. 删除  0. 取消"
            read -p "操作: " act
            case $act in
                1) echo -e "${RED}警告：将覆盖当前实例的用户数据！${NC}"
                   read -p "确认? (y/n): " c
                   if [ "$c" == "y" ]; then
                       if ! tar -tf "$target" >/dev/null 2>&1; then
                           error "备份包损坏，无法读取"
                       elif ! tar -tf "$target" 2>/dev/null | sed 's|^\./||' | grep -qE '^((default-user|_storage|_uploads)(/|$)|[^/]+/(settings\.json|chats|characters|worlds|secrets\.json|User Avatars)(/|$))'; then
                           error "备份包结构不正确（未识别到有效的酒馆用户数据目录），已取消恢复"
                       else
                           local safety_ok=1
                           if has_user_data; then
                               info "恢复前正在对当前现有数据执行强制兜底备份..."
                               if ! PROTECT_BACKUP_FILE="$target" create_backup_auto "force"; then
                                   error "恢复前兜底备份失败，为防止现有数据丢失已中止恢复！请检查磁盘空间。"
                                   safety_ok=0
                               fi
                           fi
                           if [ $safety_ok -eq 1 ]; then
                               local was_disabled_res=0
                               if ! check_status && is_autostart_disabled; then
                                   was_disabled_res=1
                               fi
                               systemctl stop "$SERVICE_NAME"
                               local data_root="$ST_DIR/data"
                               local data_bak="${ST_DIR}/data.restore_old"
                               rm -rf "$data_bak"
                               [ -d "$data_root" ] && mv "$data_root" "$data_bak"
                               mkdir -p "$data_root"
                               if tar -xf "$target" -C "$data_root"; then
                                   rm -rf "$data_bak"
                                   success "恢复成功"
                               else
                                   error "解压失败，正在回滚原数据..."
                                   rm -rf "$data_root"
                                   [ -d "$data_bak" ] && mv "$data_bak" "$data_root"
                                   warn "已回滚，原数据未受影响"
                               fi
                               if [ $was_disabled_res -eq 1 ]; then
                                   info "当前实例处于已停用状态，数据已恢复并保持停用（如需启动请选主菜单 [1]）"
                               else
                                   systemctl start "$SERVICE_NAME"
                                   sleep 1
                                   if ! check_status; then
                                       error "数据恢复后服务未能正常启动，请检查下方报错："
                                       show_startup_failure_logs
                                   fi
                               fi
                           fi
                       fi
                   fi ;;
                2) perform_scp_upload "$target" ;;
                3) rm -f "$target"; success "已删除" ;;
            esac
            read -p "按回车继续..."
        fi
    done
}

# 时区切换前预换算本机 crontab 中的 st/stx 小时数（避免切换整机时区后既有定时任务偏移 8 小时）
calibrate_timezone_shanghai() {
    local cur_tz=""
    cur_tz=$(timedatectl show -p Timezone --value 2>/dev/null || cat /etc/timezone 2>/dev/null)
    if [ "$cur_tz" == "$BJ_TZ" ]; then
        systemctl restart cron 2>/dev/null
        success "当前系统时区已是 $BJ_TZ（已同步刷新 cron 服务）"
        return 0
    fi

    local old_cron new_cron="" line m h rest bj_h converted=0
    old_cron=$(crontab -l 2>/dev/null || true)
    if [ -n "$old_cron" ]; then
        while IFS= read -r line; do
            if [[ "$line" =~ ^([0-9]+)[[:space:]]+([0-9]+)[[:space:]]+\*[[:space:]]+\*[[:space:]]+\*[[:space:]]+(.*)$ ]]; then
                m="${BASH_REMATCH[1]}"
                h="${BASH_REMATCH[2]}"
                rest="${BASH_REMATCH[3]}"
                if [ "$((10#$m))" -le 59 ] && [ "$((10#$h))" -le 23 ] && \
                   [[ "$rest" =~ (systemctl[[:space:]]+(try-)?restart[[:space:]]+st[0-9]*\.service|--(cloud|local)-backup([[:space:]]+[0-9]+)?)[[:space:]]*$ ]]; then
                    bj_h=$(local_to_bj_hour "$h")
                    line="$((10#$m)) $bj_h * * * $rest"
                    ((++converted))
                fi
            fi
            new_cron+="${line}"$'\n'
        done <<< "$old_cron"
    fi

    if timedatectl set-timezone "$BJ_TZ"; then
        if [ $converted -gt 0 ]; then
            printf '%s' "$new_cron" | crontab - 2>/dev/null
            info "已自动对齐 $converted 条酒馆定时任务的触发时间"
        fi
        systemctl restart cron 2>/dev/null
        success "系统时区已校准为 $BJ_TZ"
    else
        error "时区校准失败"
        return 1
    fi
}

# 定时重启（统一使用 systemctl try-restart：仅重启运行中实例，绝不唤醒已停止/已停用实例）
cron_menu() {
    check_dependencies
    upgrade_legacy_restart_crons
    local cron_cmd="systemctl try-restart $SERVICE_NAME"
    while true; do
        clear
        echo -e "=============================================================="
        echo -e "   定时重启配置 [实例 $CURRENT_INSTANCE]"
        echo -e "=============================================================="
        echo -e "当前时间: $(TZ="$BJ_TZ" date "+%Y-%m-%d %H:%M:%S") (北京时间)"
        local r_line=""
        r_line=$(get_restart_cron_line "$CURRENT_INSTANCE")
        if [ -n "$r_line" ]; then
            local t_bj_disp
            t_bj_disp=$(cron_line_to_bj_time "$r_line")
            echo -e "当前配置: ${GREEN}每天 ${t_bj_disp} (北京时间) 自动重启${NC} ${CYAN}(仅运行中生效，已停用不唤醒)${NC}"
        else
            echo -e "当前配置: ${RED}未启用${NC}"
        fi
        if ! check_status; then
            echo -e "实例状态: ${YELLOW}当前实例未运行，定时重启触发时会自动跳过，不会拉起本实例${NC}"
        fi
        echo -e "--------------------------------------------------------------"
        echo -e "  1. 设置重启时间"
        echo -e "  2. 关闭定时重启"
        echo -e "  3. 校准系统时区 (Asia/Shanghai，自动对齐已有酒馆定时任务)"
        echo -e "--------------------------------------------------------------"
        echo -e "  0. 返回主菜单"
        echo -e "=============================================================="
        echo ""
        read -p " 请选择: " opt
        case $opt in
            1) read -p "小时 (0-23, 北京时间): " h
               if [[ "$h" =~ ^[0-9]+$ ]]; then h=$((10#$h)); fi
               if ! [[ "$h" =~ ^[0-9]+$ ]] || [ "$h" -lt 0 ] || [ "$h" -gt 23 ]; then
                   error "无效输入"
               else
                   local h_local
                   h_local=$(bj_to_local_hour "$h")
                   clean_restart_cron "$CURRENT_INSTANCE"
                   (crontab -l 2>/dev/null; echo "0 $h_local * * * $cron_cmd") | crontab -
                   success "已设置: 每天 ${h}:00 (北京时间) 自动重启（仅在实例运行中生效，停用期间不唤醒）"
               fi ;;
            2) clean_restart_cron "$CURRENT_INSTANCE"; success "已关闭定时重启" ;;
            3)
                warn "此操作会修改整机时区为 Asia/Shanghai（酒馆定时任务会自动重算保持北京时间不变）"
                read -p "确认继续? (y/n): " c
                if [ "$c" == "y" ]; then
                    calibrate_timezone_shanghai
                else
                    info "已取消"
                fi
                ;;
            0) return ;;
        esac
        read -p "按回车继续..."
    done
}

# 版本管理（全程使用子 shell 隔离目录切换，防止污染主脚本工作目录）
list_recent_tags_5() {
    (
        cd "$ST_DIR" || exit 1
        git fetch --tags --quiet 2>/dev/null
        git tag -l | grep -E '^[0-9]+\.[0-9]+\.[0-9]+$' | sort -V | tail -n 5
    )
}

get_current_version_label() {
    (
        cd "$ST_DIR" || exit 1
        local br nearest_tag hash
        br=$(git symbolic-ref --short -q HEAD 2>/dev/null)
        nearest_tag=$(git describe --tags --abbrev=0 2>/dev/null)
        hash=$(git rev-parse --short HEAD 2>/dev/null)
        if [ -n "$br" ] && [ -n "$nearest_tag" ]; then
            echo "$br / $nearest_tag ($hash)"
        elif [ -n "$nearest_tag" ]; then
            echo "固定Tag $nearest_tag ($hash)"
        else
            echo "${br:+$br / }$hash"
        fi
    )
}

switch_to_tag() {
    local tag="$1"
    [ -z "$tag" ] && return 1
    local was_disabled=0
    if ! check_status && is_autostart_disabled; then
        was_disabled=1
    fi
    create_backup_auto
    systemctl stop "$SERVICE_NAME" >/dev/null 2>&1

    if ! (
        cd "$ST_DIR" || { error "进入安装目录失败"; exit 1; }
        git fetch --tags --quiet
        git reset --hard --quiet
        git clean -fd --quiet
        git rev-parse "$tag" >/dev/null 2>&1 || { error "找不到 tag：$tag"; exit 1; }
        git checkout -f "$tag" >/dev/null 2>&1 || { error "checkout 失败"; exit 1; }
        info "安装依赖..."
        run_npm_in_dir "$ST_DIR" install --no-audit --no-fund --omit=dev --quiet || { error "npm install 失败"; exit 1; }
    ); then
        if [ $was_disabled -eq 1 ]; then
            warn "切换失败（当前实例保持已停用状态）"
        else
            systemctl start "$SERVICE_NAME" >/dev/null 2>&1
            warn "切换失败，已尝试重新拉起原服务"
        fi
        return 1
    fi

    if [ $was_disabled -eq 1 ]; then
        success "已切换至 $tag（当前实例处于已停用状态，保持不启动；如需启动请选主菜单 [1]）"
    else
        systemctl start "$SERVICE_NAME" >/dev/null 2>&1
        sleep 2
        if check_status; then
            success "已切换并启动：$tag"
        else
            error "启动失败，请查看下方报错或主菜单 [8]："
            show_startup_failure_logs
        fi
    fi
}

back_to_branch_latest() {
    local branch="${1:-release}"
    local was_disabled=0
    if ! check_status && is_autostart_disabled; then
        was_disabled=1
    fi
    create_backup_auto
    systemctl stop "$SERVICE_NAME" >/dev/null 2>&1

    if ! (
        cd "$ST_DIR" || { error "进入安装目录失败"; exit 1; }
        git fetch --all --prune --quiet || { error "git fetch 失败"; exit 1; }
        git reset --hard --quiet
        git clean -fd --quiet
        git checkout -f "$branch" >/dev/null 2>&1 || { error "切换分支失败：$branch"; exit 1; }
        git reset --hard "origin/$branch" --quiet || git pull --quiet || { error "更新分支失败"; exit 1; }
        info "安装依赖..."
        run_npm_in_dir "$ST_DIR" install --no-audit --no-fund --omit=dev --quiet || { error "npm install 失败"; exit 1; }
    ); then
        if [ $was_disabled -eq 1 ]; then
            warn "切换分支失败（当前实例保持已停用状态）"
        else
            systemctl start "$SERVICE_NAME" >/dev/null 2>&1
            warn "切换分支失败，已尝试重新拉起原服务"
        fi
        return 1
    fi

    if [ $was_disabled -eq 1 ]; then
        success "已无损切回 $branch 最新（当前实例处于已停用状态，保持不启动；如需启动请选主菜单 [1]）"
    else
        systemctl start "$SERVICE_NAME" >/dev/null 2>&1
        sleep 2
        if check_status; then
            success "已无损切回 $branch 最新并启动"
        else
            error "启动失败，请查看下方报错或主菜单 [8]："
            show_startup_failure_logs
        fi
    fi
}

version_menu() {
    check_dependencies
    if [ ! -d "$ST_DIR/.git" ]; then
        error "未检测到 git 仓库：$ST_DIR"; read -p "按回车返回..."; return
    fi
    local current
    current=$(get_current_version_label)
    local tags=() line
    while IFS= read -r line; do
        [ -n "$line" ] && tags+=("$line")
    done < <(list_recent_tags_5)
    clear
    echo -e "=============================================================="
    echo -e "   版本回退 / 无损切换分支 [实例 $CURRENT_INSTANCE]"
    echo -e "=============================================================="
    echo -e "当前版本: ${GREEN}$current${NC}"
    echo -e "--------------------------------------------------------------"
    echo -e "${YELLOW}提示：切换前会自动备份，保留全部用户数据与 config.yaml。${NC}"
    echo -e "--------------------------------------------------------------"
    if [ ${#tags[@]} -gt 0 ]; then
        echo -e "回退到近期稳定 Tag（新 -> 旧）："
        local idx=1 i
        for ((i=${#tags[@]}-1; i>=0; i--)); do
            echo -e "  $idx) ${tags[$i]}"; ((idx++))
        done
        echo -e "--------------------------------------------------------------"
    else
        warn "暂未获取到语义化 tag 列表，仍可直接切换下方分支"
        echo -e "--------------------------------------------------------------"
    fi
    echo -e "  r) 无损切换到 release (稳定分支) 最新"
    echo -e "  s) 无损切换到 staging (测试分支) 最新"
    echo -e "  0) 返回主菜单"
    echo -e "=============================================================="
    read -p "请选择: " sel
    case "$sel" in
        0) return ;;
        r|R) read -p "确认切换到 release 最新? (y/n): " c; [ "$c" == "y" ] && back_to_branch_latest "release"; read -p "按回车继续..."; return ;;
        s|S) read -p "确认切换到 staging 最新? (y/n): " c; [ "$c" == "y" ] && back_to_branch_latest "staging"; read -p "按回车继续..."; return ;;
        *)
            if [ ${#tags[@]} -gt 0 ] && [[ "$sel" =~ ^[0-9]+$ ]] && [ "$sel" -ge 1 ] && [ "$sel" -le "${#tags[@]}" ]; then
                local pick=$((sel-1))
                local pick_index=$((${#tags[@]}-1-pick))
                if [ $pick_index -ge 0 ] && [ $pick_index -lt ${#tags[@]} ]; then
                    local target_tag="${tags[$pick_index]}"
                    read -p "确认切换到 ${target_tag}? (y/n): " c
                    [ "$c" == "y" ] && switch_to_tag "$target_tag"
                    read -p "按回车继续..."; return
                fi
            fi
            warn "输入无效"; read -p "按回车继续..." ;;
    esac
}

# Caddy 域名反代管理
caddy_menu() {
    local CADDYFILE="${CADDYFILE_OVERRIDE:-/etc/caddy/Caddyfile}"
    while true; do
        clear
        echo -e "=============================================================="
        echo -e "   域名反代配置 (Caddy) [实例 $CURRENT_INSTANCE]"
        echo -e "=============================================================="
        if command -v caddy &> /dev/null; then
            local caddy_ver
            caddy_ver=$(caddy version 2>/dev/null | awk '{print $1}')
            if systemctl is-active --quiet caddy; then
                echo -e "Caddy 状态: ${GREEN}● 运行中${NC} ($caddy_ver)"
            else
                echo -e "Caddy 状态: ${RED}● 已停止${NC} ($caddy_ver)"
            fi
        else
            echo -e "Caddy 状态: ${RED}未安装${NC}"
        fi
        local current_domain="" st_port
        st_port=$(get_st_port)
        if [ -f "$CADDY_DOMAIN_FILE" ]; then
            current_domain=$(cat "$CADDY_DOMAIN_FILE")
        elif [ -f "$CADDYFILE" ]; then
            current_domain=$(caddy_find_domain_by_port "$CADDYFILE" "$st_port")
        fi
        if [ -n "$current_domain" ]; then
            echo -e "当前域名: ${GREEN}$current_domain${NC} -> localhost:$st_port"
        else
            echo -e "当前域名: ${YELLOW}未配置${NC}"
        fi
        echo -e "--------------------------------------------------------------"
        echo -e "  1. 安装 Caddy"
        echo -e "  2. 配置域名"
        echo -e "  3. 查看当前配置"
        echo -e "  4. 移除本实例域名配置"
        echo -e "  5. 卸载 Caddy（整机移除）"
        echo -e "--------------------------------------------------------------"
        echo -e "  0. 返回主菜单"
        echo -e "=============================================================="
        echo ""
        read -p " 请选择: " opt
        case $opt in
            1)
                if command -v caddy &> /dev/null; then warn "Caddy 已安装"
                else
                    check_dependencies
                    info "正在安装 Caddy..."
                    DEBIAN_FRONTEND=noninteractive apt-get install -y debian-keyring debian-archive-keyring apt-transport-https curl gnupg -qq
                    curl -1sLf 'https://dl.cloudsmith.io/public/caddy/stable/gpg.key' | \
                        gpg --batch --yes --dearmor -o /usr/share/keyrings/caddy-stable-archive-keyring.gpg 2>/dev/null
                    curl -1sLf 'https://dl.cloudsmith.io/public/caddy/stable/debian.deb.txt' | \
                        tee /etc/apt/sources.list.d/caddy-stable.list > /dev/null
                    apt-get update -qq
                    DEBIAN_FRONTEND=noninteractive apt-get install -y caddy -qq
                    if command -v caddy &> /dev/null; then
                        systemctl enable caddy > /dev/null 2>&1
                        systemctl start caddy > /dev/null 2>&1
                        success "Caddy 安装完成"
                    else error "Caddy 安装失败，请检查网络与 apt 源"; fi
                fi
                ;;
            2)
                if ! command -v caddy &> /dev/null; then
                    error "请先安装 Caddy (选项 1)"; read -p "按回车继续..."; continue
                fi
                local st_port domain other_holder
                st_port=$(get_st_port)
                echo -e "当前酒馆端口: ${CYAN}$st_port${NC}"
                read -p "请输入域名 (如 st.example.com，直接回车取消): " domain
                # 自动剥离首尾空白、http(s):// 前缀、末尾路径/点号，并统一转为小写防止大小写绕过冲突检测
                domain="${domain#"${domain%%[![:space:]]*}"}"
                domain="${domain%"${domain##*[![:space:]]}"}"
                domain="${domain,,}"
                domain="${domain#https://}"
                domain="${domain#http://}"
                domain="${domain%%/*}"
                domain="${domain%.}"
                if [ -z "$domain" ]; then
                    info "已取消"
                elif [[ "$domain" =~ [[:space:]\{\}\;\"\'\\] ]]; then
                    error "域名格式不合法（包含空白或特殊符号）"
                elif other_holder=$(domain_used_by_other_instance "$domain"); then
                    error "域名 $domain 已被 ${other_holder} 绑定，请更换其它子域名"
                else
                    local old_domain=""
                    if [ -f "$CADDY_DOMAIN_FILE" ]; then
                        old_domain=$(tr -d '\r\n[:space:]' < "$CADDY_DOMAIN_FILE" 2>/dev/null)
                    elif [ -f "$CADDYFILE" ]; then
                        old_domain=$(caddy_find_domain_by_port "$CADDYFILE" "$st_port")
                    fi

                    if [ -f "$CADDYFILE" ] && [ "${domain,,}" != "${old_domain,,}" ] && caddy_has_domain_block "$CADDYFILE" "$domain"; then
                        warn "Caddyfile 中已存在 $domain 的其它站点块"
                        read -p "是否覆盖该域名的现有反代配置? (y/n): " ow_dom
                        if [ "$ow_dom" != "y" ]; then
                            info "已取消"
                            read -p "按回车继续..."; continue
                        fi
                    fi

                    mkdir -p /etc/caddy
                    [ -f "$CADDYFILE" ] && cp "$CADDYFILE" "${CADDYFILE}.bak"

                    local tmpfile tmpfile2
                    tmpfile=$(mktemp)
                    if [ -f "$CADDYFILE" ]; then
                        caddy_strip_block "$CADDYFILE" "$old_domain" > "$tmpfile"
                        if [ "$domain" != "$old_domain" ]; then
                            tmpfile2=$(mktemp)
                            caddy_strip_block "$tmpfile" "$domain" > "$tmpfile2"
                            mv "$tmpfile2" "$tmpfile"
                        fi
                    fi
                    [ -s "$tmpfile" ] && printf '\n' >> "$tmpfile"
                    printf '%s {\n    reverse_proxy localhost:%s\n}\n' "$domain" "$st_port" >> "$tmpfile"

                    if caddy validate --config "$tmpfile" --adapter caddyfile > /dev/null 2>&1; then
                        mv "$tmpfile" "$CADDYFILE" && chmod 644 "$CADDYFILE"
                        echo "$domain" > "$CADDY_DOMAIN_FILE"
                        systemctl reload caddy 2>/dev/null || systemctl restart caddy
                        success "域名配置完成: $domain -> localhost:$st_port"
                        echo -e "${CYAN}提示：请确保 DNS 已解析到本机，Caddy 自动申请和续期 HTTPS${NC}"
                    else
                        rm -f "$tmpfile"
                        error "Caddyfile 验证失败，原配置未改动"
                    fi
                fi
                ;;
            3)
                if [ -f "$CADDYFILE" ]; then
                    echo -e "${CYAN}=== Caddyfile 内容 ===${NC}"
                    echo ""; cat "$CADDYFILE"; echo ""
                    if command -v caddy &> /dev/null && systemctl is-active --quiet caddy; then
                        echo -e "${GREEN}Caddy 运行中，HTTPS 证书由 Caddy 自动管理${NC}"
                    fi
                else warn "Caddyfile 不存在"; fi
                ;;
            4)
                local rm_domain=""
                if [ -f "$CADDY_DOMAIN_FILE" ]; then
                    rm_domain=$(cat "$CADDY_DOMAIN_FILE")
                elif [ -f "$CADDYFILE" ]; then
                    rm_domain=$(caddy_find_domain_by_port "$CADDYFILE" "$(get_st_port)")
                fi
                if [ -n "$rm_domain" ] && grep -qiF "$rm_domain" "$CADDYFILE" 2>/dev/null; then
                    read -p "确认移除域名 ($rm_domain)? (y/n): " c
                    if [ "$c" == "y" ]; then
                        cp "$CADDYFILE" "${CADDYFILE}.bak"
                        local tmpfile
                        tmpfile=$(mktemp)
                        caddy_strip_block "$CADDYFILE" "$rm_domain" > "$tmpfile"
                        if caddy validate --config "$tmpfile" --adapter caddyfile > /dev/null 2>&1; then
                            mv "$tmpfile" "$CADDYFILE" && chmod 644 "$CADDYFILE"
                            rm -f "$CADDY_DOMAIN_FILE"
                            systemctl reload caddy 2>/dev/null
                            success "域名配置已移除（其它实例/域名不受影响）"
                        else
                            rm -f "$tmpfile"
                            error "移除后配置验证失败，已保留原配置"
                        fi
                    fi
                else
                    rm -f "$CADDY_DOMAIN_FILE"
                    warn "当前实例无已生效的域名配置"
                fi
                ;;
            5)
                if ! command -v caddy &> /dev/null; then warn "Caddy 未安装"
                else
                    echo -e "${RED}警告：卸载 Caddy 会影响本机所有酒馆实例及其它网站的反代服务！${NC}"
                    echo -e "${YELLOW}如果只想取消当前实例的域名，请选 [4. 移除本实例域名配置]。${NC}"
                    read -p "输入 'yes' 确认整机卸载 Caddy: " c
                    if [ "$c" == "yes" ]; then
                        systemctl stop caddy 2>/dev/null
                        systemctl disable caddy 2>/dev/null
                        DEBIAN_FRONTEND=noninteractive apt-get remove --purge -y caddy -qq
                        rm -f /etc/apt/sources.list.d/caddy-stable.list
                        rm -f /usr/share/keyrings/caddy-stable-archive-keyring.gpg
                        rm -f /etc/caddy/.st*_domain
                        success "Caddy 已卸载"
                    else
                        info "已取消"
                    fi
                fi
                ;;
            0) return ;;
        esac
        read -p "按回车继续..."
    done
}

# =================================================================
# 多实例展示、备注、槽位上限与选择器
# =================================================================

print_instances_list_cli() {
    detect_instances
    local saved_cur="${CURRENT_INSTANCE:-}"
    echo -e "=============================================================="
    echo -e "   SillyTavern 多实例状态一览 (stx ${STX_VERSION} | 已安装 ${#INSTALLED_INSTANCES[@]} / 上限 ${MAX_INSTANCES})"
    echo -e "=============================================================="
    if [ ${#INSTALLED_INSTANCES[@]} -eq 0 ]; then
        echo -e "  ${YELLOW}当前尚未安装任何 stx 实例${NC}"
    else
        local i port dom note note_str dom_str st_str
        for i in "${INSTALLED_INSTANCES[@]}"; do
            load_instance "$i"
            port=$(get_st_port)
            dom=$(get_instance_domain)
            note=$(get_instance_note)
            note_str=""
            [ -n "$note" ] && note_str=" ${YELLOW}[${note}]${NC}"
            if [ -n "$dom" ]; then
                dom_str="${CYAN}${dom}${NC}"
            else
                dom_str="${YELLOW}未绑域名${NC}"
            fi
            st_str=$(get_instance_status_badge)
            echo -e "  实例 ${i}${note_str} — ${st_str} | 域名: ${dom_str} | 端口: ${CYAN}${port}${NC} | ${ST_DIR}"
        done
    fi
    echo -e "=============================================================="
    [ -n "$saved_cur" ] && load_instance "$saved_cur"
}

prompt_initial_max_instances() {
    [ -f "$MAX_INSTANCES_FILE" ] && return 0
    clear
    echo -e "=============================================================="
    echo -e "   SillyTavern 多实例管理器 (stx ${STX_VERSION}) - 初始槽位设置"
    echo -e "=============================================================="
    echo -e "首次运行：请设置本机允许开启的最大实例槽位数 (1 ~ ${HARD_MAX_INSTANCES})。"
    echo -e "说明：现在只会先引导安装 ${CYAN}实例 1${NC}（默认建议端口从 ${GREEN}8001${NC} 起排），"
    echo -e "      其余槽位可稍后在 ${CYAN}[13. 多实例管理]${NC} 中按需创建，也可随时调整上限。"
    echo -e "--------------------------------------------------------------"
    local input_max=""
    while true; do
        read -p "请输入最大实例槽位数 [1-${HARD_MAX_INSTANCES}, 默认 ${DEFAULT_MAX_INSTANCES}]: " input_max
        input_max="${input_max:-$DEFAULT_MAX_INSTANCES}"
        if [[ "$input_max" =~ ^[0-9]+$ ]]; then
            input_max=$((10#$input_max))
            if [ "$input_max" -ge 1 ] && [ "$input_max" -le "$HARD_MAX_INSTANCES" ]; then
                MAX_INSTANCES="$input_max"
                echo "$MAX_INSTANCES" > "$MAX_INSTANCES_FILE"
                success "已设定最大实例槽位数为 ${MAX_INSTANCES}（后续可在 [13. 多实例管理] 中随时调整）"
                sleep 1
                break
            fi
        fi
        error "无效输入，请输入 1 ~ ${HARD_MAX_INSTANCES} 之间的整数"
    done
}

instance_menu() {
    while true; do
        load_max_instances
        detect_instances
        local saved_instance=$CURRENT_INSTANCE
        clear
        echo -e "=============================================================="
        echo -e "   多实例管理 [已安装 ${#INSTALLED_INSTANCES[@]} / 槽位上限 ${MAX_INSTANCES}]"
        echo -e "=============================================================="
        echo -e "实例状态一览:"
        echo -e "--------------------------------------------------------------"
        local i port dom note note_str dom_str st_str
        for i in $(seq 1 "$MAX_INSTANCES"); do
            load_instance "$i"
            if [ -f "$CONFIG_FILE" ]; then
                port=$(get_st_port)
                dom=$(get_instance_domain)
                note=$(get_instance_note)
                note_str=""
                [ -n "$note" ] && note_str=" ${YELLOW}[${note}]${NC}"
                if [ -n "$dom" ]; then
                    dom_str="${CYAN}${dom}${NC}"
                else
                    dom_str="${YELLOW}未绑域名${NC}"
                fi
                st_str=$(get_instance_status_badge)
                echo -e "  实例 ${i}${note_str}: ${st_str} | 域名: ${dom_str} | 端口: ${CYAN}${port}${NC} | $ST_DIR"
            else
                echo -e "  实例 $i: ${YELLOW}— 未安装${NC}"
            fi
        done
        load_instance "$saved_instance"
        local cur_note cur_dom cur_port cur_note_str=""
        cur_note=$(get_instance_note)
        cur_dom=$(get_instance_domain)
        cur_port=$(get_st_port)
        [ -n "$cur_note" ] && cur_note_str=" (${cur_note})"
        echo -e "--------------------------------------------------------------"
        echo -e "  当前管理: ${CYAN}实例 ${CURRENT_INSTANCE}${cur_note_str} | 域名: ${cur_dom:-未绑域名} | 端口: ${cur_port}${NC}"
        echo -e "--------------------------------------------------------------"
        echo -e "  1. 创建新实例"
        echo -e "  2. 切换管理实例"
        echo -e "  3. 删除实例"
        echo -e "  4. 设置/修改实例备注"
        echo -e "  5. 调整最大实例数上限 (当前: ${MAX_INSTANCES}，可设 1~${HARD_MAX_INSTANCES})"
        echo -e "  6. 快速启动 / 停用封存指定实例"
        echo -e "--------------------------------------------------------------"
        echo -e "  0. 返回主菜单"
        echo -e "=============================================================="
        echo ""
        read -p " 请选择: " opt

        case $opt in
            1)
                local next
                next=$(get_next_slot)
                if [ -z "$next" ]; then
                    if [ "$MAX_INSTANCES" -lt "$HARD_MAX_INSTANCES" ]; then
                        error "已达当前实例槽位上限 ($MAX_INSTANCES)，请先选 [5. 调整最大实例数上限] 扩容后再创建"
                    else
                        error "已达系统最大实例数上限 ($MAX_INSTANCES)"
                    fi
                    read -p "按回车继续..."; continue
                fi
                local old=$CURRENT_INSTANCE
                load_instance "$next"
                echo -e ""
                echo -e "将创建 ${CYAN}实例 $next${NC}"
                echo -e "  安装目录: ${CYAN}$ST_DIR${NC}"
                echo -e "  服务名称: ${CYAN}$SERVICE_NAME${NC}"
                read -p "确认创建? (y/n): " c
                if [ "$c" == "y" ]; then
                    if install_st; then
                        success "当前已切换到管理实例 $CURRENT_INSTANCE"
                    else
                        warn "实例 $next 创建未完成"
                        load_instance "$old"
                    fi
                else
                    load_instance "$old"
                fi
                ;;
            2)
                detect_instances
                if [ ${#INSTALLED_INSTANCES[@]} -le 1 ]; then
                    warn "当前只有一个已安装实例，无需切换"
                    read -p "按回车继续..."; continue
                fi
                echo -e "选择要管理的实例:"
                for i in "${INSTALLED_INSTANCES[@]}"; do
                    local mark=""
                    [ "$i" == "$saved_instance" ] && mark=" ${CYAN}(当前)${NC}"
                    load_instance "$i"
                    port=$(get_st_port)
                    dom=$(get_instance_domain)
                    note=$(get_instance_note)
                    note_str=""
                    [ -n "$note" ] && note_str=" ${YELLOW}[${note}]${NC}"
                    echo -e "  $i. 实例 ${i}${note_str} — 域名: ${dom:-未绑域名} | 端口: ${port}${mark}"
                done
                load_instance "$saved_instance"
                read -p "输入实例编号: " sel
                [[ "$sel" =~ ^[0-9]+$ ]] && sel=$((10#$sel))
                local valid=0
                for i in "${INSTALLED_INSTANCES[@]}"; do
                    [ "$sel" == "$i" ] && { valid=1; break; }
                done
                if [ $valid -eq 1 ]; then
                    load_instance "$sel"
                    success "已切换到管理实例 $sel"
                else
                    error "无效选择"
                fi
                ;;
            3)
                detect_instances
                if [ ${#INSTALLED_INSTANCES[@]} -eq 0 ]; then
                    warn "当前没有已安装的实例"
                    read -p "按回车继续..."; continue
                fi
                echo -e "选择要删除的实例:"
                for i in "${INSTALLED_INSTANCES[@]}"; do
                    load_instance "$i"
                    port=$(get_st_port)
                    dom=$(get_instance_domain)
                    note=$(get_instance_note)
                    note_str=""
                    [ -n "$note" ] && note_str=" ${YELLOW}[${note}]${NC}"
                    echo -e "  $i. 实例 ${i}${note_str} — 域名: ${dom:-未绑域名} | 端口: ${port} | $ST_DIR"
                done
                load_instance "$saved_instance"
                echo -e "  0. 取消"
                read -p "选择: " sel
                if [ "$sel" == "0" ] || [ -z "$sel" ]; then read -p "按回车继续..."; continue; fi
                [[ "$sel" =~ ^[0-9]+$ ]] && sel=$((10#$sel))
                local valid=0
                for i in "${INSTALLED_INSTANCES[@]}"; do
                    [ "$sel" == "$i" ] && { valid=1; break; }
                done
                if [ $valid -eq 0 ]; then error "无效选择"; read -p "按回车继续..."; continue; fi

                load_instance "$sel"
                echo -e ""
                echo -e "${RED}警告：将彻底卸载实例 $sel 及其运行目录！${NC}"
                echo -e "  安装目录: $ST_DIR"
                read -p "输入 'yes' 确认删除: " c
                if [ "$c" != "yes" ]; then
                    load_instance "$saved_instance"
                    read -p "按回车继续..."; continue
                fi

                cd /root 2>/dev/null || cd /

                # 停止并移除服务
                systemctl stop "$SERVICE_NAME" 2>/dev/null
                systemctl disable "$SERVICE_NAME" 2>/dev/null
                rm -f "$SERVICE_FILE"
                systemctl daemon-reload

                # 移除安装目录
                rm -rf "$ST_DIR"

                # 移除 Caddy 配置
                local caddyfile_del="${CADDYFILE_OVERRIDE:-/etc/caddy/Caddyfile}"
                if [ -f "$CADDY_DOMAIN_FILE" ]; then
                    local domain
                    domain=$(tr -d '\r\n[:space:]' < "$CADDY_DOMAIN_FILE" 2>/dev/null)
                    if [ -n "$domain" ] && [ -f "$caddyfile_del" ]; then
                        local tmpfile
                        tmpfile=$(mktemp)
                        caddy_strip_block "$caddyfile_del" "$domain" > "$tmpfile"
                        if command -v caddy &> /dev/null && caddy validate --config "$tmpfile" --adapter caddyfile > /dev/null 2>&1; then
                            mv "$tmpfile" "$caddyfile_del" && chmod 644 "$caddyfile_del"
                            systemctl reload caddy 2>/dev/null
                        else
                            rm -f "$tmpfile"
                            warn "Caddy 配置未能自动清理，请手动检查 $caddyfile_del"
                        fi
                    fi
                    rm -f "$CADDY_DOMAIN_FILE"
                fi

                # 移除定时任务（重启 + 云备份 + 本地定时备份）
                clean_restart_cron "$sel"
                clean_cloud_cron "$sel"
                clean_local_cron "$sel"

                # 移除本实例的 rclone remote
                if command -v rclone &> /dev/null; then
                    local r
                    for r in "st${sel}-gdrive" "st${sel}-onedrive"; do
                        if rclone listremotes 2>/dev/null | grep -qx "${r}:"; then
                            rclone config delete "$r" 2>/dev/null
                            info "已删除云盘配置: $r"
                        fi
                    done
                fi

                # 移除标记与备注文件
                rm -f "$LAST_BACKUP_FILE" "$CLOUD_PATH_FILE" "$ACTIVE_REMOTE_FILE" "$LOCAL_RETENTION_FILE" "$NOTE_FILE" "$DISABLED_FLAG_FILE" "$PAUSED_BACKUP_FILE"

                # 询问是否删除本地备份目录
                if [ -d "$BACKUP_DIR" ]; then
                    read -p "是否同时删除本地备份包目录 ($BACKUP_DIR)? (y/n): " del_bak
                    [ "$del_bak" == "y" ] && rm -rf "$BACKUP_DIR"
                fi

                success "实例 $sel 已删除"

                detect_instances
                if [ ${#INSTALLED_INSTANCES[@]} -eq 0 ]; then
                    if command -v rclone &> /dev/null && rclone listremotes 2>/dev/null | grep -qE '^stx-(gdrive|onedrive):$'; then
                        local del_shared=""
                        read -p "本机所有实例均已删除，是否同时清理整机共享云盘配置 (stx-gdrive / stx-onedrive)? [y/N] (默认 N 保留): " del_shared
                        if [[ "$del_shared" =~ ^[yY]$ ]]; then
                            local sr
                            for sr in "stx-gdrive" "stx-onedrive"; do
                                if rclone listremotes 2>/dev/null | grep -qx "${sr}:"; then
                                    rclone config delete "$sr" 2>/dev/null
                                    info "已删除整机共享云盘配置: $sr"
                                fi
                            done
                            rm -f "$SHARED_ACTIVE_REMOTE_FILE"
                        fi
                    fi
                    info "本机所有 stx 实例均已卸载完毕，即将退出脚本。"
                    exit 0
                elif [ "$sel" == "$saved_instance" ]; then
                    load_instance "${INSTALLED_INSTANCES[0]}"
                    info "已自动切换到管理实例 $CURRENT_INSTANCE"
                else
                    load_instance "$saved_instance"
                fi
                ;;
            4)
                detect_instances
                if [ ${#INSTALLED_INSTANCES[@]} -eq 0 ]; then
                    warn "当前没有已安装的实例"
                    read -p "按回车继续..."; continue
                fi
                echo -e "已安装实例:"
                for i in "${INSTALLED_INSTANCES[@]}"; do
                    load_instance "$i"
                    port=$(get_st_port)
                    dom=$(get_instance_domain)
                    note=$(get_instance_note)
                    echo -e "  $i. 实例 $i — 备注: ${YELLOW}${note:-未设置}${NC} | 域名: ${dom:-未绑域名} | 端口: $port"
                done
                load_instance "$saved_instance"
                local note_sel=""
                read -p "选择实例编号 [默认 ${saved_instance}, 输入 0 取消]: " note_sel
                if [ "$note_sel" == "0" ]; then
                    info "已取消"
                    read -p "按回车继续..."; continue
                fi
                note_sel="${note_sel:-$saved_instance}"
                [[ "$note_sel" =~ ^[0-9]+$ ]] && note_sel=$((10#$note_sel))
                local valid_n=0
                for i in "${INSTALLED_INSTANCES[@]}"; do
                    [ "$note_sel" == "$i" ] && { valid_n=1; break; }
                done
                if [ $valid_n -eq 0 ]; then
                    error "无效的实例编号"
                    read -p "按回车继续..."; continue
                fi
                local raw_note="" clean_note=""
                read -p "请输入实例 ${note_sel} 的备注名 (最多24字，如 主力服/测试服；输入 - 清空，直接回车取消): " raw_note
                if [ -z "$raw_note" ]; then
                    info "已取消"
                elif [ "$raw_note" == "-" ]; then
                    rm -f "/root/.st${note_sel}_note"
                    success "已清空实例 ${note_sel} 的备注"
                else
                    clean_note=$(sanitize_note "$raw_note")
                    if [ -z "$clean_note" ]; then
                        error "备注内容无效（不能仅包含空白或控制字符）"
                    else
                        printf '%s\n' "$clean_note" > "/root/.st${note_sel}_note"
                        success "实例 ${note_sel} 备注已更新为: ${clean_note}"
                    fi
                fi
                ;;
            5)
                local highest min_allowed new_max=""
                highest=$(get_highest_installed_instance)
                min_allowed=$(( highest > 1 ? highest : 1 ))
                echo -e "--------------------------------------------------------------"
                echo -e "当前最大实例槽位数: ${CYAN}${MAX_INSTANCES}${NC} (允许调整范围: ${GREEN}${min_allowed} ~ ${HARD_MAX_INSTANCES}${NC})"
                if [ "$highest" -gt 1 ]; then
                    echo -e "提示: 实例 ${highest} 已安装，为防实例隐身失管，上限最低不能小于 ${highest}。"
                fi
                echo -e "--------------------------------------------------------------"
                read -p "请输入新的最大实例槽位数 [${min_allowed}-${HARD_MAX_INSTANCES}, 直接回车取消]: " new_max
                if [ -z "$new_max" ]; then
                    info "已取消"
                elif ! [[ "$new_max" =~ ^[0-9]+$ ]]; then
                    error "无效输入，请输入正整数"
                else
                    new_max=$((10#$new_max))
                    if [ "$new_max" -lt "$min_allowed" ]; then
                        error "不能小于当前已存在的最高实例编号 (${highest})，请先删除更大编号的实例后再调小"
                    elif [ "$new_max" -gt "$HARD_MAX_INSTANCES" ] || [ "$new_max" -lt 1 ]; then
                        error "超出可设范围，请输入 ${min_allowed} ~ ${HARD_MAX_INSTANCES} 之间的整数"
                    else
                        MAX_INSTANCES="$new_max"
                        echo "$MAX_INSTANCES" > "$MAX_INSTANCES_FILE"
                        success "最大实例槽位上限已更新为: ${MAX_INSTANCES}"
                    fi
                fi
                ;;
            6)
                detect_instances
                if [ ${#INSTALLED_INSTANCES[@]} -eq 0 ]; then
                    warn "当前没有已安装的实例"
                    read -p "按回车继续..."; continue
                fi
                echo -e "已安装实例:"
                for i in "${INSTALLED_INSTANCES[@]}"; do
                    load_instance "$i"
                    port=$(get_st_port)
                    dom=$(get_instance_domain)
                    note=$(get_instance_note)
                    st_str=$(get_instance_status_badge)
                    note_str=""
                    [ -n "$note" ] && note_str=" ${YELLOW}[${note}]${NC}"
                    echo -e "  $i. 实例 ${i}${note_str} — ${st_str} | 域名: ${dom:-未绑域名} | 端口: $port"
                done
                load_instance "$saved_instance"
                local tog_sel=""
                read -p "选择要操作的实例编号 [输入 0 或直接回车取消]: " tog_sel
                if [ -z "$tog_sel" ] || [ "$tog_sel" == "0" ]; then
                    info "已取消"
                    read -p "按回车继续..."; continue
                fi
                [[ "$tog_sel" =~ ^[0-9]+$ ]] && tog_sel=$((10#$tog_sel))
                local valid_t=0
                for i in "${INSTALLED_INSTANCES[@]}"; do
                    [ "$tog_sel" == "$i" ] && { valid_t=1; break; }
                done
                if [ $valid_t -eq 0 ]; then
                    error "无效的实例编号"
                    read -p "按回车继续..."; continue
                fi
                load_instance "$tog_sel"
                if check_status; then
                    local cf_stop=""
                    read -p "确认停用实例 ${tog_sel}（停止运行并禁用开机自启）? [Y/n] (默认 Y): " cf_stop
                    if [[ ! "$cf_stop" =~ ^[nN]$ ]]; then
                        stop_current_instance
                    else
                        info "已取消"
                    fi
                elif ! is_autostart_disabled; then
                    echo -e "实例 ${tog_sel} 当前未运行，但开机自启仍处于开启状态："
                    echo -e "  1. 彻底停用封存（禁用开机自启 + 可选暂停定时备份）"
                    echo -e "  2. 立即启动该实例"
                    echo -e "  0. 取消"
                    local sub_act=""
                    read -p "请选择 [默认 1]: " sub_act
                    sub_act="${sub_act:-1}"
                    case "$sub_act" in
                        1) stop_current_instance ;;
                        2) start_current_instance ;;
                        *) info "已取消" ;;
                    esac
                else
                    local cf_start=""
                    read -p "实例 ${tog_sel} 当前处于已停用状态，确认重新启动并恢复开机自启? [Y/n] (默认 Y): " cf_start
                    if [[ ! "$cf_start" =~ ^[nN]$ ]]; then
                        start_current_instance
                    else
                        info "已取消"
                    fi
                fi
                load_instance "$saved_instance"
                ;;
            0) return ;;
        esac
        read -p "按回车继续..."
    done
}

# =================================================================
# 实例选择器（已安装 2 个及以上实例时启动显示）
# =================================================================
instance_selector() {
    while true; do
        load_max_instances
        detect_instances
        clear
        echo -e "=============================================================="
        echo -e "   SillyTavern 多实例管理器 (stx ${STX_VERSION}) - 选择实例"
        echo -e "=============================================================="
        local i port dom note note_str dom_str st_str
        for i in "${INSTALLED_INSTANCES[@]}"; do
            load_instance "$i"
            port=$(get_st_port)
            dom=$(get_instance_domain)
            note=$(get_instance_note)
            note_str=""
            [ -n "$note" ] && note_str=" ${YELLOW}[${note}]${NC}"
            if [ -n "$dom" ]; then
                dom_str="${CYAN}${dom}${NC}"
            else
                dom_str="${YELLOW}未绑域名${NC}"
            fi
            st_str=$(get_instance_status_badge)
            echo -e "  [$i] 实例 ${i}${note_str} — ${st_str} | 域名: ${dom_str} | 端口: ${CYAN}${port}${NC}"
        done
        echo -e "--------------------------------------------------------------"
        echo -e "  [n] 创建新实例 (已安装 ${#INSTALLED_INSTANCES[@]} / 上限 ${MAX_INSTANCES})"
        echo -e "  [u] 在线更新脚本 (stx)"
        echo -e "  [0] 退出"
        echo -e "=============================================================="
        echo ""
        local sel=""
        read -p " 请选择实例编号: " sel

        if [ "$sel" == "0" ]; then exit 0; fi
        if [ "$sel" == "u" ] || [ "$sel" == "U" ]; then
            CURRENT_INSTANCE=""
            update_script_online "menu"
            read -p "按回车返回..."
            continue
        fi
        if [ "$sel" == "n" ] || [ "$sel" == "N" ]; then
            local next
            next=$(get_next_slot)
            if [ -z "$next" ]; then
                if [ "$MAX_INSTANCES" -lt "$HARD_MAX_INSTANCES" ]; then
                    error "已达当前实例槽位上限 ($MAX_INSTANCES)，可先进入任一实例的 [13. 多实例管理] 调大上限"
                else
                    error "已达最大实例数 ($MAX_INSTANCES)"
                fi
                read -p "按回车返回..."
                continue
            fi
            load_instance "$next"
            if ! install_st; then
                continue
            fi
            return
        fi

        [[ "$sel" =~ ^[0-9]+$ ]] && sel=$((10#$sel))
        local valid=0
        for i in "${INSTALLED_INSTANCES[@]}"; do
            [ "$sel" == "$i" ] && { valid=1; break; }
        done
        if [ $valid -eq 1 ]; then
            load_instance "$sel"
            return
        else
            error "无效选择: $sel"
            sleep 1
        fi
    done
}

# =================================================================
# 入口逻辑
# =================================================================

# 1. 命令行静默定时备份模式（cron 调用: stx --cloud-backup [N] / stx --local-backup [N]）
if [ "${1:-}" == "--cloud-backup" ] || [ "${1:-}" == "--local-backup" ]; then
    if [ $# -gt 2 ]; then
        error "参数过多: $*" >&2
        show_cli_usage >&2
        exit 1
    fi
    setup_command
    cb_inst="${2:-1}"
    if [[ "$cb_inst" =~ ^[0-9]+$ ]]; then
        cb_inst=$((10#$cb_inst))
    fi
    if ! [[ "$cb_inst" =~ ^[0-9]+$ ]] || [ "$cb_inst" -lt 1 ] || [ "$cb_inst" -gt "$MAX_INSTANCES" ]; then
        error "无效的实例编号: ${2:-1}（当前允许范围: 1 ~ ${MAX_INSTANCES}）" >&2
        exit 1
    fi
    load_instance "$cb_inst"
    if [ "$1" == "--local-backup" ]; then
        run_local_backup_job 1
    else
        run_cloud_backup_job 1
    fi
    exit $?
fi

# 2. 命令行实例状态速览（stx ls / list / status）
if [ "${1:-}" == "ls" ] || [ "${1:-}" == "list" ] || [ "${1:-}" == "status" ]; then
    if [ $# -gt 1 ]; then
        error "参数过多: $*" >&2
        show_cli_usage >&2
        exit 1
    fi
    setup_command
    print_instances_list_cli
    exit 0
fi

# 3. 命令行在线更新脚本（stx update [-y|--yes]）
if [ "${1:-}" == "update" ] || [ "${1:-}" == "--update" ]; then
    if [ $# -gt 2 ] || { [ $# -eq 2 ] && [ "$2" != "-y" ] && [ "$2" != "--yes" ]; }; then
        error "无效的更新参数: $*" >&2
        show_cli_usage >&2
        exit 1
    fi
    setup_command
    update_script_online "cli" "${2:-}"
    exit $?
fi

# 4. 校验其余命令行参数（严格拦截越界实例号与未知参数，禁止静默穿透）
if [ $# -gt 0 ]; then
    if [ $# -gt 1 ] || ! [[ "$1" =~ ^[0-9]+$ ]]; then
        error "未知参数或无效用法: $*" >&2
        show_cli_usage >&2
        exit 1
    fi
    req_inst=$((10#$1))
    if [ "$req_inst" -lt 1 ] || [ "$req_inst" -gt "$MAX_INSTANCES" ]; then
        error "实例编号超出范围: $1（当前允许 1 ~ ${MAX_INSTANCES}，可在 [13. 多实例管理] 中调整上限，最高 ${HARD_MAX_INSTANCES}）" >&2
        show_cli_usage >&2
        exit 1
    fi
    setup_command
    upgrade_legacy_restart_crons
    check_legacy_instance1
    load_instance "$req_inst"
    if [ ! -f "$CONFIG_FILE" ]; then
        echo -e "${YELLOW}实例 $req_inst 未安装，是否现在安装？${NC}"
        read -p "(y/n): " c
        if [ "$c" == "y" ]; then
            install_st || exit 1
        else
            exit 0
        fi
    fi
else
    setup_command
    upgrade_legacy_restart_crons
    check_legacy_instance1
    load_max_instances
    detect_instances
    if [ ${#INSTALLED_INSTANCES[@]} -eq 0 ]; then
        prompt_initial_max_instances
        clear
        echo -e "${YELLOW}检测到未安装任何实例，即将开始安装实例 1 (建议端口 8001)...${NC}"
        sleep 1
        load_instance 1
        install_st || exit 1
    else
        [ ! -f "$MAX_INSTANCES_FILE" ] && echo "$MAX_INSTANCES" > "$MAX_INSTANCES_FILE" 2>/dev/null || true
        if [ ${#INSTALLED_INSTANCES[@]} -eq 1 ]; then
            load_instance "${INSTALLED_INSTANCES[0]}"
        else
            instance_selector
        fi
    fi
fi

# =================================================================
# 主界面
# =================================================================
while true; do
    cd /root 2>/dev/null || cd /

    if check_status; then
        PID=$(get_pid)
        if is_autostart_disabled; then
            STATUS_TEXT="${GREEN}● 运行中${NC} (PID: $PID | ${YELLOW}未开开机自启，选 [1] 可补开${NC})"
        else
            STATUS_TEXT="${GREEN}● 运行中${NC} (PID: $PID)"
        fi
    else
        if is_autostart_disabled; then
            STATUS_TEXT="${YELLOW}● 已停用 (已禁开机自启，定时重启不唤醒)${NC}"
        else
            STATUS_TEXT="${RED}● 已停止${NC} ${YELLOW}(开机自启仍开启，如需彻底停用请选 [2])${NC}"
        fi
    fi

    st_port=$(get_st_port)
    st_dom=$(get_instance_domain)
    st_note=$(get_instance_note)
    st_note_hdr=""
    [ -n "$st_note" ] && st_note_hdr=" (${st_note})"
    st_dom_hdr="${st_dom:-未绑域名}"

    clear
    echo -e "=============================================================="
    echo -e "   SillyTavern 管理脚本 (stx) - ${STX_VERSION} 多实例版"
    echo -e "   ${CYAN}[实例 ${CURRENT_INSTANCE}${st_note_hdr} | 域名: ${st_dom_hdr} | 端口: ${st_port} | ${ST_DIR}]${NC}"
    echo -e "=============================================================="
    echo -e "当前状态: $STATUS_TEXT"
    echo -e "--------------------------------------------------------------"
    echo -e "  1. 启动酒馆"
    echo -e "  2. 停止酒馆 (停用并禁自启)"
    echo -e "  3. 重启服务"
    echo -e "  4. 升级更新"
    echo -e "--------------------------------------------------------------"
    echo -e "  5. 修改端口"
    echo -e "  6. 修改账号"
    echo -e "  7. 重装当前实例"
    echo -e "  8. 查看实时日志"
    echo -e "--------------------------------------------------------------"
    echo -e "  9. 数据备份与恢复"
    echo -e " 10. 定时重启配置"
    echo -e " 11. 版本回退/切换分支"
    echo -e " 12. 域名反代配置"
    echo -e " 13. 多实例管理 (槽位/切换/备注/启停)"
    echo -e "  u. 在线更新脚本 (stx)"
    echo -e "  0. 退出脚本"
    echo -e "=============================================================="
    echo ""
    read -p " 请输入选项 [0-13 / u]: " choice

    case $choice in
        1)
            start_current_instance
            read -p "按回车继续..." ;;
        2)
            stop_current_instance
            read -p "按回车继续..." ;;
        3)
            systemctl enable "$SERVICE_NAME" >/dev/null 2>&1
            rm -f "$DISABLED_FLAG_FILE"
            systemctl restart "$SERVICE_NAME"
            sleep 1
            if check_status; then
                success "已重启（开机自启处于开启状态）"
                prompt_restore_paused_backup
            else
                error "重启后服务未正常运行，请查看下方报错或主菜单 [8]："
                show_startup_failure_logs
            fi
            read -p "按回车继续..." ;;
        4)
            was_disabled_before_up=0
            if ! check_status && is_autostart_disabled; then
                was_disabled_before_up=1
            fi
            create_backup_auto
            systemctl stop "$SERVICE_NAME"
            echo -e "${BLUE}>>> 正在检查环境更新...${NC}"
            if ! ensure_node_24; then
                warn "Node.js 更新未成功，继续使用现有环境尝试更新代码"
            fi
            # 同步刷新 service 文件（确保 NODE_ENV=production 与最新 Node v24 路径生效）
            install_service_file

            echo -e "${BLUE}>>> 更新酒馆代码...${NC}"
            upgrade_failed=0
            if [ ! -d "$ST_DIR/.git" ]; then
                error "未找到 Git 仓库：$ST_DIR"
                upgrade_failed=1
            else
                cur_branch=$(git -C "$ST_DIR" symbolic-ref --short -q HEAD 2>/dev/null)
                if [ -z "$cur_branch" ]; then
                    warn "当前处于历史回退的固定版本 ($(get_current_version_label))，无法直接 git pull"
                    echo -e "请选择要升级到的目标分支: 1) release(稳定版, 默认)  2) staging(测试版)  0) 取消升级"
                    read -p "选择: " up_br_sel
                    if [ "$up_br_sel" == "0" ]; then
                        upgrade_failed=1
                    else
                        target_br="release"
                        [ "$up_br_sel" == "2" ] && target_br="staging"
                        if ! (
                            cd "$ST_DIR" && \
                            git fetch --all --prune --quiet && \
                            git reset --hard --quiet && \
                            git clean -fd --quiet && \
                            git checkout -f "$target_br" && \
                            git reset --hard "origin/$target_br"
                        ); then
                            error "切换到 $target_br 最新代码失败"
                            upgrade_failed=1
                        fi
                    fi
                else
                    # 自动复位 npm install 可能弄脏的 package-lock.json，避免无意义的 pull 冲突
                    git -C "$ST_DIR" checkout -- package-lock.json 2>/dev/null
                    if ! ( cd "$ST_DIR" && git pull ); then
                        warn "git pull 遇到本地代码冲突或网络异常"
                        read -p "是否重置本地代码改动并强制同步官方最新 $cur_branch（不影响 data 存档与 config.yaml）? (y/n): " force_sync
                        if [ "$force_sync" == "y" ]; then
                            if ! ( cd "$ST_DIR" && git fetch --all --prune && git reset --hard "origin/$cur_branch" ); then
                                error "强制同步失败，请检查服务器网络"
                                upgrade_failed=1
                            fi
                        else
                            upgrade_failed=1
                        fi
                    fi
                fi
            fi

            if [ $upgrade_failed -eq 0 ]; then
                if ! run_npm_in_dir "$ST_DIR" install --no-audit --no-fund --omit=dev; then
                    error "npm install 失败"
                    upgrade_failed=1
                fi
            fi

            if [ $was_disabled_before_up -eq 1 ]; then
                if [ $upgrade_failed -eq 0 ]; then
                    success "代码更新完成（当前实例处于已停用状态，保持不启动；如需启动请选主菜单 [1]）"
                else
                    warn "更新未完成（当前实例保持已停用状态）"
                fi
            else
                systemctl start "$SERVICE_NAME"
                sleep 2
                if [ $upgrade_failed -eq 0 ]; then
                    if check_status; then
                        success "更新完成"
                    else
                        error "代码更新成功但服务启动失败，请查看下方报错或主菜单 [8]："
                        show_startup_failure_logs
                    fi
                else
                    if check_status; then
                        warn "更新未完成，已恢复原服务运行"
                    else
                        error "更新未完成且服务启动失败，请查看下方报错或主菜单 [8]："
                        show_startup_failure_logs
                    fi
                fi
            fi
            read -p "按回车继续..."
            ;;
        5)
            read -p "新端口 (直接回车取消): " p
            if [ -z "$p" ]; then
                info "已取消"
            elif ! [[ "$p" =~ ^[0-9]+$ ]] || [ "$p" -lt 1 ] || [ "$p" -gt 65535 ]; then
                error "无效端口号 (1-65535)"
            elif conflict_reason=$(check_port_conflict "$p"); then
                error "端口 $p 不可用（${conflict_reason}），请换一个"
            else
                was_active_port=0
                check_status && was_active_port=1
                old_port=$(get_st_port)
                update_config_port "$p"
                if [ $was_active_port -eq 1 ]; then
                    systemctl restart "$SERVICE_NAME"
                    sleep 1
                fi
                sync_caddy_port "$old_port" "$p"
                if [ $was_active_port -eq 1 ]; then
                    if check_status; then
                        success "端口已修改为 $p"
                    else
                        error "端口已修改为 $p，但服务重启失败，请检查下方报错："
                        show_startup_failure_logs
                    fi
                else
                    success "端口已修改为 $p（当前实例未运行，保持停止状态，下次启动时生效）"
                fi
            fi
            read -p "按回车继续..." ;;
        6)
            read -p "新用户 (直接回车取消): " u
            if [ -z "$u" ]; then
                info "已取消"
            else
                p=""
                while [ -z "$p" ]; do
                    read -s -p "新密码: " p
                    echo
                    [ -z "$p" ] && warn "密码不能为空"
                done
                update_config_auth "$u" "$p"
                if check_status; then
                    systemctl restart "$SERVICE_NAME"
                    success "账号密码已修改（已确保开启 Basic Auth 认证）"
                else
                    success "账号密码已修改（当前实例未运行，保持停止状态，下次启动时生效）"
                fi
            fi
            read -p "按回车继续..." ;;
        7)
            echo -e "${YELLOW}提示：若只是想在 release / staging 之间切换分支且保留配置，请选主菜单 [11]。${NC}"
            read -p "确认重装实例 $CURRENT_INSTANCE? (y/n): " c
            if [ "$c" == "y" ]; then install_st; fi ;;
        8) view_logs ;;
        9) data_menu ;;
        10) cron_menu ;;
        11) version_menu ;;
        12) caddy_menu ;;
        13) instance_menu ;;
        u|U)
            update_script_online "menu"
            read -p "按回车继续..." ;;
        0) exit 0 ;;
        *) ;;
    esac
done
