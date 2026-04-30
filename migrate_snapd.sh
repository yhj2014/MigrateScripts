#!/bin/bash
# snapd 数据目录迁移脚本 (企业级终极增强版)
# 版本: 3.5.0
# 用法: sudo ./migrate_snapd.sh [选项]

set -euo pipefail

# ============ 版本和配置 ============
VERSION="3.5.0"
STATE_FILE="/var/run/snapd_migrate.state"
PID_FILE="/var/run/snapd_migrate.pid"
PROGRESS_FILE="/var/run/snapd_migrate.progress"
WEBHOOK_URL="${WEBHOOK_URL:-}"
DINGTALK_WEBHOOK="${DINGTALK_WEBHOOK:-}"
SLACK_WEBHOOK="${SLACK_WEBHOOK:-}"

# 默认配置
AUTO_YES=false
KEEP_BACKUP=true
DRY_RUN=false
EXCLUDE_CACHE=false
REMOTE_DEST=""
SNAP_NEW=""
USE_PV=false
LOW_MEMORY_MODE=false
SKIP_PERF_TEST=false
USE_PARALLEL_RSYNC=false
KEEP_BACKUP_DAYS=30

# 颜色定义
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

# 全局变量（显式声明）
declare -g SNAP_OLD="/var/lib/snapd"
declare -g BACKUP_DIR=""
declare -g TIMESTAMP=""
declare -g LOG_FILE=""
declare -g ROLLBACK_EXECUTED=false
declare -g TEMP_MIGRATE_DIR=""
declare -g SNAP_PRE_SNAPSHOT=""
declare -g MIGRATION_START_TIME=0
declare -g STATE=""
declare -g CLEANUP_DONE=false
declare -g LOCAL_MOUNT_POINT=""
declare -g HEALTH_SCORE=0
declare -g OLD_SNAP_RESPONSE=""
declare -g NEW_SNAP_RESPONSE=""

# ============ 帮助信息 ============
show_help() {
    cat << EOF
snapd 数据目录迁移脚本 v$VERSION

用法: sudo $0 [选项]

选项:
  -h, --help          显示此帮助信息
  -v, --version       显示版本信息
  -y, --yes           自动确认所有提示
  -d, --dest PATH     直接指定目标路径（跳过交互）
  --no-backup         迁移成功后不保留备份
  --dry-run           试运行，不实际执行迁移
  --exclude-cache     排除缓存目录（*/cache/*, */tmp/*）
  --remote USER@HOST:PATH  远程迁移到远程服务器
  --use-pv            使用 pv 显示进度（需要安装 pv）
  --low-memory        低内存模式（限制并发和缓冲区）
  --skip-perf-test    跳过性能基准测试
  --use-parallel      使用并行 rsync 加速大量小文件迁移
  --keep-backup-days N 保留备份天数（默认30天）

环境变量:
  WEBHOOK_URL         通用 Webhook URL
  DINGTALK_WEBHOOK    钉钉机器人 Webhook
  SLACK_WEBHOOK       Slack Webhook URL

示例:
  sudo $0                                    # 交互式迁移
  sudo $0 -d /mnt/ssd/snapd                  # 指定目标路径
  sudo $0 -y -d /mnt/ssd/snapd --no-backup   # 全自动迁移
  sudo $0 --exclude-cache -d /mnt/ssd/snapd  # 排除缓存目录
  sudo $0 --dry-run                          # 试运行
  sudo $0 --remote user@server:/path         # 远程迁移
  sudo $0 --skip-perf-test                   # 跳过性能测试
  sudo $0 --use-parallel                     # 并行迁移模式
  sudo $0 --keep-backup-days 7               # 保留7天备份

EOF
}

# ============ 辅助函数 ============
log() { echo -e "$(date '+%Y-%m-%d %H:%M:%S') - $1" | tee -a "$LOG_FILE"; }
log_error() { echo -e "${RED}$(date '+%Y-%m-%d %H:%M:%S') - ERROR: $1${NC}" | tee -a "$LOG_FILE"; }
log_success() { echo -e "${GREEN}$(date '+%Y-%m-%d %H:%M:%S') - SUCCESS: $1${NC}" | tee -a "$LOG_FILE"; }
log_info() { echo -e "${BLUE}$(date '+%Y-%m-%d %H:%M:%S') - INFO: $1${NC}" | tee -a "$LOG_FILE"; }
log_warning() { echo -e "${YELLOW}$(date '+%Y-%m-%d %H:%M:%S') - WARNING: $1${NC}" | tee -a "$LOG_FILE"; }

# ============ 增强的通知函数 ============
send_notification() {
    local subject="$1"
    local message="$2"
    local status="$3"
    
    logger -t "snapd-migrate" "$status: $message"
    
    # Webhook 通知
    if [ -n "$WEBHOOK_URL" ]; then
        curl -X POST -H "Content-Type: application/json" \
            -d "{\"subject\":\"$subject\",\"message\":\"$message\",\"status\":\"$status\",\"host\":\"$(hostname)\",\"timestamp\":\"$(date -Iseconds)\"}" \
            "$WEBHOOK_URL" --connect-timeout 5 --max-time 10 2>/dev/null || true
    fi
    
    # 钉钉机器人
    if [ -n "$DINGTALK_WEBHOOK" ]; then
        local dingtalk_msg="{\"msgtype\":\"text\",\"text\":{\"content\":\"[$status] $subject\\n主机: $(hostname)\\n时间: $(date '+%Y-%m-%d %H:%M:%S')\\n详情: $message\"}}"
        curl -X POST -H "Content-Type: application/json" \
            -d "$dingtalk_msg" \
            "$DINGTALK_WEBHOOK" --connect-timeout 5 --max-time 10 2>/dev/null || true
    fi
    
    # Slack Webhook
    if [ -n "$SLACK_WEBHOOK" ]; then
        local color="good"
        [ "$status" = "ERROR" ] && color="danger"
        [ "$status" = "WARNING" ] && color="warning"
        
        curl -X POST -H "Content-Type: application/json" \
            -d "{\"attachments\":[{\"color\":\"$color\",\"title\":\"[$status] $subject\",\"text\":\"$message\",\"fields\":[{\"title\":\"Host\",\"value\":\"$(hostname)\",\"short\":true},{\"title\":\"Time\",\"value\":\"$(date '+%Y-%m-%d %H:%M:%S')\",\"short\":true}]}]}" \
            "$SLACK_WEBHOOK" --connect-timeout 5 --max-time 10 2>/dev/null || true
    fi
}

# ============ 日志轮转 ============
rotate_logs() {
    local log_dir="/var/log"
    local max_size=$((100 * 1024 * 1024))  # 100MB
    
    for log_file in "$log_dir"/snapd_migrate_*.log; do
        if [ -f "$log_file" ] && [ "$(stat -c%s "$log_file" 2>/dev/null || echo 0)" -gt "$max_size" ]; then
            gzip "$log_file" 2>/dev/null || true
            log_info "已压缩大日志文件: $(basename "$log_file")"
        fi
    done
}

# ============ 清理过期备份 ============
cleanup_old_backups() {
    local backup_base="/var/backups/snapd"
    local keep_days="${KEEP_BACKUP_DAYS:-30}"
    
    if [ -d "$backup_base" ]; then
        log_info "清理超过 ${keep_days} 天的旧备份..."
        find "$backup_base" -name "snapd.bak.*" -type d -mtime +"$keep_days" -exec rm -rf {} \; 2>/dev/null || true
        find "$backup_base" -name "snapd_migrate_*.log.gz" -type f -mtime +"$keep_days" -delete 2>/dev/null || true
        log_success "旧备份清理完成"
    fi
}

# ============ 健康评分系统 ============
health_score_check() {
    log_info "执行系统健康评分..."
    HEALTH_SCORE=0
    local max_score=100
    
    # 检查 snapd 服务状态 (20分)
    if systemctl is-active snapd &>/dev/null; then
        ((HEALTH_SCORE+=20))
        log_info "✓ snapd 服务运行正常 (+20)"
    else
        log_warning "✗ snapd 服务未运行"
    fi
    
    # 检查目录结构完整性 (15分)
    if [ -d "$SNAP_OLD/snaps" ] && [ -d "$SNAP_OLD/meta" ]; then
        ((HEALTH_SCORE+=15))
        log_info "✓ snapd 目录结构完整 (+15)"
    else
        log_warning "✗ snapd 目录结构不完整"
    fi
    
    # 检查 snap 命令可用性 (15分)
    if snap list &>/dev/null; then
        ((HEALTH_SCORE+=15))
        log_info "✓ snap 命令可用 (+15)"
    else
        log_warning "✗ snap 命令不可用"
    fi
    
    # 检查磁盘健康 (10分)
    if command -v smartctl &>/dev/null; then
        local disk
        disk=$(df "$SNAP_OLD" 2>/dev/null | awk 'NR==2 {print $1}' | sed 's/[0-9]*$//' | sed 's/p[0-9]*$//')
        if [ -n "$disk" ] && smartctl -H "$disk" 2>/dev/null | grep -q "PASSED"; then
            ((HEALTH_SCORE+=10))
            log_info "✓ 磁盘健康检查通过 (+10)"
        else
            log_warning "✗ 磁盘健康检查未通过或无法检测"
        fi
    fi
    
    # 检查文件系统空间 (10分)
    local avail_space_percent
    avail_space_percent=$(df "$SNAP_OLD" 2>/dev/null | awk 'NR==2 {print $5}' | sed 's/%//')
    if [ -n "$avail_space_percent" ] && [ "$avail_space_percent" -lt 80 ]; then
        ((HEALTH_SCORE+=10))
        log_info "✓ 磁盘空间充足 (+10)"
    else
        log_warning "✗ 磁盘空间不足"
    fi
    
    # 检查 inode 使用率 (10分)
    local inode_usage
    inode_usage=$(df -i "$SNAP_OLD" 2>/dev/null | awk 'NR==2 {print $5}' | sed 's/%//')
    if [ -n "$inode_usage" ] && [ "$inode_usage" -lt 80 ]; then
        ((HEALTH_SCORE+=10))
        log_info "✓ inode 使用率正常 (+10)"
    fi
    
    # 检查内存状态 (10分)
    local mem_available_percent
    mem_available_percent=$(free 2>/dev/null | awk '/^Mem:/{printf "%.0f", $7/$2 * 100}')
    if [ -n "$mem_available_percent" ] && [ "$mem_available_percent" -gt 20 ]; then
        ((HEALTH_SCORE+=10))
        log_info "✓ 内存充足 (+10)"
    else
        log_warning "✗ 内存不足"
        LOW_MEMORY_MODE=true
    fi
    
    # 检查负载 (10分)
    local load_avg
    load_avg=$(uptime | awk -F 'load average:' '{print $2}' | cut -d, -f1 | sed 's/ //g' | cut -d. -f1)
    local cpu_cores
    cpu_cores=$(nproc)
    if [ -n "$load_avg" ] && [ "$load_avg" -lt "$cpu_cores" ]; then
        ((HEALTH_SCORE+=10))
        log_info "✓ 系统负载正常 (+10)"
    else
        log_warning "✗ 系统负载过高"
    fi
    
    log_info "健康评分: $HEALTH_SCORE/$max_score"
    
    if [ "$HEALTH_SCORE" -lt 50 ]; then
        log_error "系统健康评分过低 ($HEALTH_SCORE/100)，不建议迁移"
        if [ "$AUTO_YES" = false ]; then
            read -p "强制继续迁移? (y/N): " -n 1 -r
            echo
            [[ ! $REPLY =~ ^[Yy]$ ]] && exit 1
        fi
    elif [ "$HEALTH_SCORE" -lt 70 ]; then
        log_warning "系统健康评分较低 ($HEALTH_SCORE/100)，迁移可能存在风险"
        if [ "$AUTO_YES" = false ]; then
            read -p "是否继续? (y/N): " -n 1 -r
            echo
            [[ ! $REPLY =~ ^[Yy]$ ]] && exit 1
        fi
    else
        log_success "系统健康评分优秀，可以安全迁移"
    fi
}

# ============ 快速健康评分（用于对比） ============
health_score_check_quick() {
    local score=0
    
    systemctl is-active snapd &>/dev/null && ((score+=20))
    [ -d "$SNAP_OLD/snaps" ] && [ -d "$SNAP_OLD/meta" ] && ((score+=15))
    snap list &>/dev/null && ((score+=15))
    
    echo $score
}

# ============ 迁移时间预估 ============
estimate_migration_time() {
    local size_mb
    size_mb=$(du -sm "$SNAP_OLD" 2>/dev/null | cut -f1)
    if [ -n "$size_mb" ] && [ "$size_mb" -gt 0 ]; then
        local estimated_minutes=$((size_mb / 500))  # 假设 500MB/分钟
        if [ "$estimated_minutes" -lt 1 ]; then
            estimated_minutes=1
        fi
        log_info "预计迁移时间: ~${estimated_minutes} 分钟 (基于 ${size_mb}MB 数据)"
    fi
}

# ============ 预检报告生成 ============
generate_precheck_report() {
    local report_file="/tmp/snapd_migrate_precheck_${TIMESTAMP}.txt"
    cat > "$report_file" <<EOF
snapd 迁移预检报告
==================
生成时间: $(date)
主机名: $(hostname)
健康评分: $HEALTH_SCORE/100

检查项目:
---------
- snapd 服务状态: $(systemctl is-active snapd 2>/dev/null || echo "unknown")
- snapd 数据大小: $(du -sh "$SNAP_OLD" 2>/dev/null | cut -f1 || echo "unknown")
- snapd 文件数量: $(find "$SNAP_OLD" -type f 2>/dev/null | wc -l || echo "0")
- 目标路径父目录: $(dirname "${SNAP_NEW:-$REMOTE_DEST}" 2>/dev/null || echo "N/A")
- 目标可用空间: $(df -h "$(dirname "${SNAP_NEW:-$REMOTE_DEST}" 2>/dev/null)" 2>/dev/null | tail -1 | awk '{print $4}' || echo "N/A")
- 系统内存: $(free -h 2>/dev/null | awk '/^Mem:/{print $2}' || echo "unknown")
- CPU 核心数: $(nproc 2>/dev/null || echo "unknown")

迁移配置:
---------
- 迁移模式: $([ -n "$REMOTE_DEST" ] && echo "远程迁移" || echo "本地迁移")
- 排除缓存: $EXCLUDE_CACHE
- 低内存模式: $LOW_MEMORY_MODE
- 并行迁移: $USE_PARALLEL_RSYNC

EOF
    log_info "预检报告已生成: $report_file"
}

# ============ 迁移前后对比报告 ============
generate_comparison_report() {
    local report_file="/tmp/snapd_migrate_comparison_${TIMESTAMP}.txt"
    local after_health=$(health_score_check_quick)
    
    cat > "$report_file" <<EOF
迁移前后对比报告
================
生成时间: $(date)
主机名: $(hostname)

健康评分对比:
-------------
- 迁移前健康评分: $HEALTH_SCORE/100
- 迁移后健康评分: ${after_health}/100

性能对比:
---------
- 迁移前 snap 响应: ${OLD_SNAP_RESPONSE:-未测试}
- 迁移后 snap 响应: ${NEW_SNAP_RESPONSE:-未测试}

磁盘使用:
---------
- 旧位置备份: $(du -sh "$BACKUP_DIR" 2>/dev/null | cut -f1 || echo "N/A")
- 新位置数据: $(du -sh "$SNAP_NEW" 2>/dev/null | cut -f1 || echo "N/A")

迁移信息:
---------
- 迁移耗时: $(($(date +%s) - MIGRATION_START_TIME)) 秒
- 迁移时间: $(date -d "@$MIGRATION_START_TIME" '+%Y-%m-%d %H:%M:%S')
- 完成时间: $(date '+%Y-%m-%d %H:%M:%S')

EOF
    log_info "对比报告已生成: $report_file"
}

# ============ 并发检测（带超时机制） ============
check_no_concurrent_migration() {
    if [ -f "$PID_FILE" ]; then
        local old_pid
        old_pid=$(cat "$PID_FILE")
        local pid_age=0
        if [ -f "$PID_FILE" ]; then
            pid_age=$(($(date +%s) - $(stat -c %Y "$PID_FILE" 2>/dev/null || echo 0)))
        fi
        
        if [ $pid_age -gt 3600 ]; then
            log_warning "检测到 ${pid_age} 秒前的旧锁文件，自动清理"
            rm -f "$PID_FILE"
        elif kill -0 "$old_pid" 2>/dev/null; then
            log_error "已有迁移进程运行 (PID: $old_pid)"
            exit 1
        else
            log_warning "发现残留锁文件，自动清理"
            rm -f "$PID_FILE"
        fi
    fi
    echo $$ > "$PID_FILE"
    trap 'rm -f "$PID_FILE"' EXIT
}

# ============ 状态管理 ============
save_state() {
    cat > "$STATE_FILE" <<EOF
STATE=$1
TIMESTAMP=$TIMESTAMP
SNAP_OLD=$SNAP_OLD
SNAP_NEW=$SNAP_NEW
BACKUP_DIR=$BACKUP_DIR
REMOTE_DEST=$REMOTE_DEST
HEALTH_SCORE=$HEALTH_SCORE
EOF
}

save_progress() {
    local progress_percent=$1
    echo "$(date +%s):$progress_percent:$SNAP_NEW:${TEMP_MIGRATE_DIR:-}" > "$PROGRESS_FILE"
}

load_state() {
    if [ -f "$STATE_FILE" ]; then
        local state_content
        state_content=$(cat "$STATE_FILE") || return 1
        
        STATE=$(echo "$state_content" | grep '^STATE=' | cut -d'=' -f2- | head -1)
        TIMESTAMP=$(echo "$state_content" | grep '^TIMESTAMP=' | cut -d'=' -f2- | head -1)
        SNAP_OLD=$(echo "$state_content" | grep '^SNAP_OLD=' | cut -d'=' -f2- | head -1)
        SNAP_NEW=$(echo "$state_content" | grep '^SNAP_NEW=' | cut -d'=' -f2- | head -1)
        BACKUP_DIR=$(echo "$state_content" | grep '^BACKUP_DIR=' | cut -d'=' -f2- | head -1)
        REMOTE_DEST=$(echo "$state_content" | grep '^REMOTE_DEST=' | cut -d'=' -f2- | head -1)
        
        log_info "从保存状态恢复: $STATE"
        return 0
    fi
    return 1
}

clear_state() { rm -f "$STATE_FILE" "$PROGRESS_FILE"; }

# ============ 资源检查 ============
check_system_resources() {
    log_info "检查系统资源..."
    
    local mem_total
    mem_total=$(free -g | awk '/^Mem:/{print $2}')
    if [ "${mem_total:-0}" -lt 2 ] 2>/dev/null; then
        log_warning "内存较小 (${mem_total:-0}GB)，迁移可能较慢"
        if [ "${mem_total:-0}" -lt 1 ]; then
            LOW_MEMORY_MODE=true
            log_info "自动启用低内存模式"
        fi
    fi
    
    local load_avg
    load_avg=$(uptime | awk -F 'load average:' '{print $2}' | cut -d, -f1 | sed 's/ //g' | cut -d. -f1)
    local cpu_cores
    cpu_cores=$(nproc)
    
    if [ -n "$load_avg" ] && [ "$load_avg" -gt "$cpu_cores" ] 2>/dev/null; then
        log_warning "系统负载较高 ($load_avg / $cpu_cores 核)"
        if [ "$AUTO_YES" = false ]; then
            read -p "是否继续? (y/N): " -n 1 -r
            echo
            [[ ! $REPLY =~ ^[Yy]$ ]] && exit 1
        fi
    fi
    
    log_success "资源检查通过"
}

# ============ snapd 健康检查 ============
check_snapd_health() {
    log_info "检查 snapd 健康状态..."
    
    local failed_services=0
    if systemctl list-units --all --state=failed --no-legend 2>/dev/null | grep -q "snap-"; then
        failed_services=$(systemctl list-units --all --state=failed --no-legend 2>/dev/null | grep -c "snap-" || true)
    fi
    
    if [ "$failed_services" -gt 0 ]; then
        log_warning "发现 $failed_services 个失败的 snap 服务"
        if [ "$AUTO_YES" = false ]; then
            read -p "是否继续? (y/N): " -n 1 -r
            echo
            [[ ! $REPLY =~ ^[Yy]$ ]] && exit 1
        fi
    fi
    
    # 检查 snapd socket
    if ! systemctl is-active snapd.socket &>/dev/null; then
        log_warning "snapd.socket 未运行"
    fi
    
    log_success "snapd 健康检查通过"
}

# ============ 容器运行时检查 ============
check_container_runtimes() {
    log_info "检查容器运行时环境..."
    
    if command -v docker &>/dev/null; then
        local containers_using_snap=0
        if docker ps -q --filter "volume=/var/lib/snapd" &>/dev/null; then
            containers_using_snap=$(docker ps -q --filter "volume=/var/lib/snapd" 2>/dev/null | wc -l)
        fi
        if [ "$containers_using_snap" -gt 0 ]; then
            log_warning "检测到 $containers_using_snap 个容器使用 snapd 卷"
            if [ "$AUTO_YES" = false ]; then
                read -p "继续迁移可能导致这些容器失败，是否继续? (y/N): " -n 1 -r
                echo
                [[ ! $REPLY =~ ^[Yy]$ ]] && exit 1
            fi
        fi
    fi
    
    if command -v ctr &>/dev/null; then
        if ctr namespace ls 2>/dev/null | grep -q "moby"; then
            log_info "检测到 containerd 运行环境"
        fi
    fi
    
    log_success "容器运行时检查通过"
}

# ============ 迁移前检查 ============
pre_migration_check() {
    log_info "执行迁移前健康检查..."
    
    # 如果是远程迁移，检查 SSH 连接
    if [[ "$REMOTE_DEST" != "" ]]; then
        log_info "远程迁移模式，检查 SSH 连接..."
        local remote_host
        remote_host=$(echo "$REMOTE_DEST" | cut -d':' -f1)
        if ! ssh -o ConnectTimeout=5 -o BatchMode=yes "$remote_host" "echo ok" &>/dev/null; then
            log_error "无法连接到远程服务器: $remote_host"
            log_info "请确保:"
            log_info "  1. SSH 服务正在运行"
            log_info "  2. SSH 密钥已配置或密码认证已启用"
            log_info "  3. 防火墙允许 SSH 连接"
            exit 1
        fi
        log_success "SSH 连接正常"
        return 0
    fi
    
    local parent_dir
    parent_dir=$(dirname "$SNAP_NEW")
    if [ ! -d "$parent_dir" ]; then
        log_error "目标路径的父目录不存在: $parent_dir"
        exit 1
    fi
    
    local fstype
    fstype=$(df -T "$parent_dir" 2>/dev/null | awk 'NR==2 {print $2}')
    if [[ "$fstype" =~ ^(tmpfs|ramfs|devtmpfs)$ ]]; then
        log_error "目标路径位于临时文件系统 ($fstype)，迁移将不会持久化"
        exit 1
    fi
    log_info "目标文件系统类型: $fstype"
    
    local need_inodes=0
    if [ -d "$SNAP_OLD" ]; then
        need_inodes=$(find "$SNAP_OLD" -type f 2>/dev/null | wc -l)
    fi
    need_inodes=${need_inodes:-0}
    need_inodes=$((need_inodes + 10000))
    
    local avail_inodes
    avail_inodes=$(df -i "$parent_dir" 2>/dev/null | awk 'NR==2 {print $4}')
    if [ -n "${avail_inodes:-}" ] && [ "${avail_inodes:-0}" -lt "$need_inodes" ] 2>/dev/null; then
        log_error "目标路径 inode 不足 (可用: ${avail_inodes:-0}, 需要: ~$need_inodes)"
        exit 1
    fi
    
    local avail_space
    avail_space=$(df -BG "$parent_dir" 2>/dev/null | awk 'NR==2 {print $4}' | sed 's/G//')
    local need_space
    need_space=$(du -sg "$SNAP_OLD" 2>/dev/null | cut -f1)
    need_space=${need_space:-0}
    need_space=$((need_space + 1))
    
    if [ "${avail_space:-0}" -lt "${need_space:-0}" ] 2>/dev/null; then
        log_error "目标路径空间不足 (可用: ${avail_space:-0}GB, 需要: ~${need_space}GB)"
        exit 1
    fi
    
    log_success "健康检查通过"
}

# ============ 符号链接检查 ============
check_symlinks() {
    log_info "检查符号链接兼容性..."
    
    local broken_links=0
    while IFS= read -r link; do
        local target
        target=$(readlink "$link" 2>/dev/null || echo "")
        if [[ "$target" =~ ^/ ]] && [ ! -e "$target" ]; then
            log_warning "可能的损坏符号链接: $link -> $target"
            broken_links=$((broken_links + 1))
        fi
    done < <(find "$SNAP_OLD" -type l 2>/dev/null)
    
    if [ $broken_links -gt 0 ]; then
        log_warning "发现 $broken_links 个可能损坏的符号链接"
    else
        log_info "符号链接检查通过"
    fi
}

# ============ 快照功能 ============
create_pre_migration_snapshot() {
    if [ "$DRY_RUN" = true ]; then
        log_info "[DRY_RUN] 将创建文件系统快照"
        return 0
    fi
    
    if command -v btrfs &>/dev/null && btrfs subvolume show "$SNAP_OLD" &>/dev/null 2>&1; then
        log_info "检测到 Btrfs，创建只读快照..."
        SNAP_PRE_SNAPSHOT="${SNAP_OLD}_pre_migrate_${TIMESTAMP}"
        if btrfs subvolume snapshot -r "$SNAP_OLD" "$SNAP_PRE_SNAPSHOT" 2>/dev/null; then
            log_success "Btrfs 快照已创建: $SNAP_PRE_SNAPSHOT"
        else
            log_warning "Btrfs 快照创建失败，继续迁移"
            SNAP_PRE_SNAPSHOT=""
        fi
    fi
    
    # LVM 快照支持
    if command -v lvm &>/dev/null && lvs &>/dev/null; then
        local lv_path
        lv_path=$(df --output=source "$SNAP_OLD" 2>/dev/null | tail -1)
        if [[ "$lv_path" =~ /dev/mapper/ ]]; then
            log_info "检测到 LVM，尝试创建快照..."
            local snap_name="snapd_pre_migrate_${TIMESTAMP}"
            if lvcreate -L 5G -s -n "$snap_name" "$lv_path" 2>/dev/null; then
                log_success "LVM 快照已创建: $snap_name"
            fi
        fi
    fi
}

# ============ 挂载状态备份 ============
backup_mount_state() {
    log_info "备份当前挂载状态..."
    local backup_file="/tmp/snapd_mounts_before_${TIMESTAMP}.txt"
    mount | grep -E "(snap|loop)" > "$backup_file" 2>/dev/null || true
}

# ============ 停止 snapd 并解除挂载 ============
stop_snapd_and_umount() {
    if [ "$DRY_RUN" = true ]; then
        log_info "[DRY_RUN] 将停止 snapd 并解除挂载"
        return 0
    fi
    
    log_info "停止 snapd 服务..."
    systemctl stop snapd snapd.socket 2>/dev/null || true
    sleep 2
    
    pkill -f "snap" 2>/dev/null || true
    
    log_info "解除所有 snap 相关挂载..."
    mount | grep -E "(snap|loop)" | awk '{print $3}' | sort -r | while read mnt; do
        umount -l "$mnt" 2>/dev/null || true
    done
    
    losetup -l | grep snap | awk '{print $1}' | while read loop; do
        losetup -d "$loop" 2>/dev/null || true
    done
    
    sleep 2
    log_success "snapd 已停止，所有挂载已解除"
}

# ============ 并行 rsync 迁移 ============
parallel_rsync_migrate() {
    local temp_dir="$TEMP_MIGRATE_DIR"
    mkdir -p "$temp_dir"
    
    local top_dirs
    top_dirs=$(find "$SNAP_OLD" -maxdepth 1 -type d -not -path "$SNAP_OLD" 2>/dev/null)
    local dir_count
    dir_count=$(echo "$top_dirs" | wc -l)
    
    if [ "$dir_count" -gt 1 ] && command -v parallel &>/dev/null; then
        log_info "使用 GNU parallel 并行迁移 $dir_count 个目录"
        local failed=0
        echo "$top_dirs" | parallel -j4 "rsync -a --info=progress2 {}/ '$temp_dir/{/}/' 2>&1 | logger -t snapd-migrate-rsync" || failed=$?
        return $failed
    fi
    return 1
}

# ============ 优化 rsync 内存使用 ============
optimize_rsync_memory() {
    local rsync_opts="-avxHAX --progress --acls --xattrs --partial --partial-dir=.rsync-partial"
    
    if [ "$LOW_MEMORY_MODE" = true ]; then
        log_info "启用低内存模式，限制 IO 和并发"
        rsync_opts="$rsync_opts --bwlimit=50000 --whole-file"
        # 仅在 Linux 系统上设置 ulimit
        if [[ "$OSTYPE" == "linux-gnu"* ]]; then
            ulimit -d 1048576 2>/dev/null || true  # 1GB data segment
            ulimit -m 2097152 2>/dev/null || true  # 2GB resident set
        fi
    fi
    
    # 针对大量小文件优化
    local file_count=0
    if [ -d "$SNAP_OLD" ]; then
        file_count=$(find "$SNAP_OLD" -type f 2>/dev/null | wc -l || echo 0)
    fi
    if [ "$file_count" -gt 100000 ]; then
        log_info "检测到大量小文件 ($file_count 个)，启用优化模式"
        rsync_opts="$rsync_opts --delete-delay --delay-updates"
    fi
    
    if [ "$EXCLUDE_CACHE" = true ]; then
        rsync_opts="$rsync_opts --exclude=*/cache/* --exclude=*/tmp/* --exclude=*.cache"
        log_info "已启用排除缓存目录"
    fi
    
    echo "$rsync_opts"
}

# ============ 原子性数据迁移 ============
migrate_data() {
    log_info "开始迁移数据: $SNAP_OLD -> $SNAP_NEW"
    
    if [ "$DRY_RUN" = true ]; then
        log_info "[DRY_RUN] 将迁移 $(du -sh "$SNAP_OLD" 2>/dev/null | cut -f1) 数据"
        return 0
    fi
    
    save_progress 0
    
    # 远程迁移
    if [[ "$REMOTE_DEST" != "" ]]; then
        log_info "执行远程迁移到: $REMOTE_DEST"
        
        # 创建本地临时挂载点
        LOCAL_MOUNT_POINT="/mnt/snapd_remote_${TIMESTAMP}"
        mkdir -p "$LOCAL_MOUNT_POINT"
        
        # 检查是否安装 sshfs
        if ! command -v sshfs &>/dev/null; then
            log_error "远程迁移需要安装 sshfs: apt install sshfs 或 yum install fuse-sshfs"
            return 1
        fi
        
        # 挂载远程目录
        log_info "挂载远程目录到本地: $LOCAL_MOUNT_POINT"
        if ! sshfs -o reconnect,ServerAliveInterval=15,ServerAliveCountMax=3 "$REMOTE_DEST" "$LOCAL_MOUNT_POINT"; then
            log_error "无法挂载远程目录"
            return 1
        fi
        
        # 更新目标路径为本地挂载点
        local remote_target="$SNAP_NEW"
        SNAP_NEW="$LOCAL_MOUNT_POINT"
        
        # 执行本地迁移到挂载点
        local rsync_opts
        rsync_opts=$(optimize_rsync_memory)
        
        local max_retries=3
        local retry=0
        while [ $retry -lt $max_retries ]; do
            log_info "复制数据到远程挂载点，尝试 $((retry + 1))/$max_retries..."
            # shellcheck disable=SC2086
            if rsync $rsync_opts "$SNAP_OLD/" "$SNAP_NEW/"; then
                log_success "远程迁移完成"
                # 保存原始远程路径用于记录
                SNAP_NEW="$remote_target"
                save_progress 100
                return 0
            fi
            retry=$((retry + 1))
            if [ $retry -lt $max_retries ]; then
                log_warning "远程迁移失败，重试 $retry/$max_retries..."
                sleep 5
            fi
        done
        
        # 清理挂载点
        fusermount -u "$LOCAL_MOUNT_POINT" 2>/dev/null || true
        rmdir "$LOCAL_MOUNT_POINT" 2>/dev/null || true
        
        log_error "远程迁移失败，已重试 $max_retries 次"
        return 1
    fi
    
    # 本地迁移
    TEMP_MIGRATE_DIR="${SNAP_NEW}.tmp.${TIMESTAMP}"
    mkdir -p "$TEMP_MIGRATE_DIR"
    
    local size
    size=$(du -sh "$SNAP_OLD" 2>/dev/null | cut -f1)
    log_info "待迁移数据大小: $size"
    estimate_migration_time
    
    if [ "$AUTO_YES" = false ]; then
        read -p "确认迁移 ${size} 数据到 $SNAP_NEW? (y/N): " -n 1 -r
        echo
        [[ ! $REPLY =~ ^[Yy]$ ]] && { log_error "用户取消"; exit 1; }
    fi
    
    local rsync_success=false
    local max_retries=3
    local retry=0
    
    # 尝试并行迁移
    if [ "$USE_PARALLEL_RSYNC" = true ]; then
        if parallel_rsync_migrate; then
            rsync_success=true
            save_progress 50
        else
            log_warning "并行迁移失败，回退到普通 rsync"
        fi
    fi
    
    # 普通 rsync 或回退
    if [ "$rsync_success" = false ]; then
        local rsync_opts
        rsync_opts=$(optimize_rsync_memory)
        
        # 使用 pv 显示进度
        if [ "$USE_PV" = true ] && command -v pv &>/dev/null; then
            log_info "使用 pv 显示迁移进度..."
            local total_size_bytes
            total_size_bytes=$(du -sb "$SNAP_OLD" | cut -f1)
            
            # 启用管道错误检测
            set -o pipefail
            if (cd "$SNAP_OLD" && tar cf - .) 2>/dev/null | \
                pv -s "$total_size_bytes" -p -e -r -a -b | \
                (cd "$TEMP_MIGRATE_DIR" && tar xf -) 2>/dev/null; then
                rsync_success=true
                save_progress 50
            else
                local tar_exit=${PIPESTATUS[0]}
                local pv_exit=${PIPESTATUS[1]}
                local untar_exit=${PIPESTATUS[2]}
                log_error "tar 管道失败: tar=$tar_exit, pv=$pv_exit, untar=$untar_exit"
            fi
            set +o pipefail
        else
            while [ $retry -lt $max_retries ]; do
                log_info "复制数据中，尝试 $((retry + 1))/$max_retries..."
                # shellcheck disable=SC2086
                if rsync $rsync_opts "$SNAP_OLD/" "$TEMP_MIGRATE_DIR/"; then
                    rsync_success=true
                    save_progress 50
                    break
                fi
                retry=$((retry + 1))
                if [ $retry -lt $max_retries ]; then
                    log_warning "rsync 失败，重试 $retry/$max_retries..."
                    sleep 5
                fi
            done
        fi
    fi
    
    if [ "$rsync_success" = false ]; then
        log_error "数据复制失败，已重试 $max_retries 次"
        rm -rf "$TEMP_MIGRATE_DIR"
        return 1
    fi
    
    save_progress 75
    
    # 原子切换
    if [ -e "$SNAP_NEW" ]; then
        rm -rf "$SNAP_NEW"
    fi
    mv "$TEMP_MIGRATE_DIR" "$SNAP_NEW"
    TEMP_MIGRATE_DIR=""
    
    BACKUP_DIR="${SNAP_OLD}.bak.${TIMESTAMP}"
    mv "$SNAP_OLD" "$BACKUP_DIR"
    mkdir -p "$SNAP_OLD"
    
    # 创建备份目录并移动旧备份
    local backup_base="/var/backups/snapd"
    mkdir -p "$backup_base"
    if [ -d "$BACKUP_DIR" ]; then
        mv "$BACKUP_DIR" "$backup_base/" 2>/dev/null || true
        BACKUP_DIR="$backup_base/$(basename "$BACKUP_DIR")"
    fi
    
    save_progress 100
    log_success "数据迁移完成"
}

# ============ 远程挂载自动配置 ============
setup_remote_mount() {
    if [[ "$REMOTE_DEST" != "" ]]; then
        log_info "配置远程存储自动挂载..."
        
        local remote_path="$REMOTE_DEST"
        local fstype="nfs4"
        local mount_options="rw,noatime,hard,intr"
        
        # 检测远程存储类型
        if [[ "$remote_path" == *":"* ]]; then
            # NFS 类型
            fstype="nfs4"
            mount_options="rw,noatime,vers=4.2,hard,intr"
        elif [[ "$remote_path" =~ ^// ]]; then
            # CIFS/SMB 类型
            fstype="cifs"
            if [ -f "/etc/samba/credentials" ]; then
                mount_options="rw,noatime,credentials=/etc/samba/credentials"
            else
                mount_options="rw,noatime,guest"
            fi
        elif [[ "$remote_path" =~ ^sshfs:// ]]; then
            # SSHFS 类型
            fstype="fuse.sshfs"
            mount_options="reconnect,ServerAliveInterval=15"
            remote_path=$(echo "$remote_path" | sed 's/^sshfs:\/\///')
        fi
        
        # 生成 systemd mount unit
        local mount_escaped
        mount_escaped=$(systemd-escape -p --suffix=mount "$SNAP_OLD")
        local mount_unit_file="/etc/systemd/system/${mount_escaped}"
        
        cat > "$mount_unit_file" <<EOF
[Unit]
Description=Remote snapd data mount
After=network-online.target
Wants=network-online.target

[Mount]
What=$remote_path
Where=$SNAP_OLD
Type=$fstype
Options=$mount_options

[Install]
WantedBy=multi-user.target
EOF
        
        # 创建自动挂载单元（可选）
        local automount_escaped
        automount_escaped=$(systemd-escape -p --suffix=automount "$SNAP_OLD")
        local automount_unit_file="/etc/systemd/system/${automount_escaped}"
        
        cat > "$automount_unit_file" <<EOF
[Unit]
Description=Auto-mount for remote snapd data
After=network-online.target
Wants=network-online.target

[Automount]
Where=$SNAP_OLD
TimeoutIdleSec=300

[Install]
WantedBy=multi-user.target
EOF
        
        systemctl daemon-reload
        systemctl enable "${mount_escaped}" 2>/dev/null || true
        
        log_success "已创建 systemd mount unit: $mount_unit_file"
        log_info "可以使用以下命令测试: systemctl start ${mount_escaped}"
    fi
}

# ============ Bind Mount 配置 ============
setup_bind_mount() {
    # 远程迁移处理
    if [[ "$REMOTE_DEST" != "" ]]; then
        log_info "远程迁移模式..."
        
        if [ -n "$LOCAL_MOUNT_POINT" ] && mountpoint -q "$LOCAL_MOUNT_POINT"; then
            log_info "卸载临时远程挂载点..."
            fusermount -u "$LOCAL_MOUNT_POINT" 2>/dev/null || true
            rmdir "$LOCAL_MOUNT_POINT" 2>/dev/null || true
        fi
        
        log_info "远程迁移完成，数据已存储在: $REMOTE_DEST"
        
        # 配置自动挂载
        setup_remote_mount
        
        if [ "$AUTO_YES" = false ]; then
            read -p "是否立即挂载远程存储? (y/N): " -n 1 -r
            echo
            if [[ $REPLY =~ ^[Yy]$ ]]; then
                local mount_escaped
                mount_escaped=$(systemd-escape -p --suffix=mount "$SNAP_OLD")
                systemctl start "${mount_escaped}"
            fi
        fi
        return 0
    fi
    
    log_info "配置 bind mount..."
    
    if [ "$DRY_RUN" = true ]; then
        log_info "[DRY_RUN] 将配置 bind mount 和 fstab"
        return 0
    fi
    
    if systemctl list-units --full --all --no-legend 2>/dev/null | grep -q "var-lib-snapd.mount"; then
        systemctl stop var-lib-snapd.mount 2>/dev/null || true
        systemctl disable var-lib-snapd.mount 2>/dev/null || true
    fi
    
    if ! mount --bind "$SNAP_NEW" "$SNAP_OLD"; then
        log_error "bind mount 失败"
        return 1
    fi
    
    local test_file="$SNAP_OLD/.test_mount_$$"
    if ! touch "$test_file" 2>/dev/null; then
        log_error "bind mount 验证失败：无法写入挂载点"
        umount "$SNAP_OLD" 2>/dev/null
        return 1
    fi
    rm -f "$test_file"
    
    cp /etc/fstab "/etc/fstab.bak.${TIMESTAMP}"
    
    if grep -q "^[^#].*$SNAP_OLD.*bind" /etc/fstab; then
        log_warning "fstab 中已存在 bind 配置，跳过"
    else
        echo "# Added by snapd migration script on $(date)" >> /etc/fstab
        echo "$SNAP_NEW $SNAP_OLD none bind 0 0" >> /etc/fstab
        log_info "已添加到 /etc/fstab"
    fi
    
    log_success "bind mount 配置完成"
}

# ============ SELinux 上下文修复 ============
fix_selinux_contexts() {
    if command -v restorecon &>/dev/null; then
        log_info "修复 SELinux 上下文..."
        restorecon -R "$SNAP_NEW" 2>/dev/null || log_warning "SELinux 恢复失败"
        restorecon "$SNAP_OLD" 2>/dev/null || true
    fi
    
    if command -v semanage &>/dev/null; then
        semanage fcontext -a -t snapd_var_lib_t "$SNAP_NEW(/.*)?" 2>/dev/null || true
        restorecon -R "$SNAP_NEW" 2>/dev/null || true
    fi
}

# ============ AppArmor 配置重载 ============
reload_apparmor_profiles() {
    if command -v apparmor_parser &>/dev/null; then
        log_info "重新加载 AppArmor 配置..."
        if [ -d "/var/lib/snapd/apparmor/profiles" ]; then
            for profile in /var/lib/snapd/apparmor/profiles/*; do
                if [ -f "$profile" ]; then
                    apparmor_parser -r "$profile" 2>/dev/null || true
                fi
            done
        fi
        systemctl restart apparmor 2>/dev/null || true
        log_success "AppArmor 配置已重载"
    fi
}

# ============ 修复 systemd 服务依赖 ============
fix_service_dependencies() {
    log_info "修复 systemd 服务依赖..."
    
    if [ "$DRY_RUN" = true ]; then
        log_info "[DRY_RUN] 将修复服务依赖"
        return 0
    fi
    
    # 停止所有 snap mount units
    systemctl list-units --all --full --no-legend 2>/dev/null | \
        grep -E "snap-.*\.mount" | awk '{print $1}' | while read unit; do
        systemctl stop "$unit" 2>/dev/null || true
        systemctl reset-failed "$unit" 2>/dev/null || true
    done
    
    # 停止 snap 服务
    systemctl list-units --all --full --no-legend 2>/dev/null | \
        grep -E "snap-.*\.service" | awk '{print $1}' | while read unit; do
        systemctl stop "$unit" 2>/dev/null || true
    done
    
    # 清理挂载单元文件
    rm -f /etc/systemd/system/snap-*.mount 2>/dev/null || true
    rm -f /etc/systemd/system/snap-*.service 2>/dev/null || true
    rm -f /run/systemd/generator/snap-*.mount 2>/dev/null || true
    
    # 重建依赖关系
    if command -v snap &>/dev/null; then
        # 中止挂起的更改
        snap changes | grep -E "(Install|Refresh|Enable|Disable)" | \
            awk '{print $1}' | while read change_id; do
            snap abort "$change_id" 2>/dev/null || true
        done
    fi
    
    systemctl daemon-reload
    
    log_success "systemd 服务依赖已修复"
}

# ============ 重启 snapd ============
restart_snapd() {
    log_info "重启 snapd 服务..."
    
    if [ "$DRY_RUN" = true ]; then
        log_info "[DRY_RUN] 将重启 snapd"
        return 0
    fi
    
    # 先修复依赖
    fix_service_dependencies
    
    if ! systemctl start snapd; then
        log_error "snapd 启动失败"
        journalctl -u snapd -n 20 --no-pager
        return 1
    fi
    
    sleep 5
    
    local max_wait=120
    local waited=0
    while [ $waited -lt $max_wait ]; do
        if mount | grep -q "/snap/"; then
            log_success "检测到 snap 挂载已重建"
            break
        fi
        sleep 2
        waited=$((waited + 2))
        echo -n "."
    done
    echo
    
    # 重新生成 snap mount units
    log_info "重新生成 snap mount units..."
    if command -v snap &>/dev/null; then
        for snap_name in $(snap list 2>/dev/null | awk 'NR>1 {print $1}'); do
            snap disconnect "$snap_name" 2>/dev/null || true
            snap connect "$snap_name" 2>/dev/null || true
        done
    fi
    systemctl daemon-reload
    
    # 重新启动所有 snap 服务
    sleep 3
    systemctl list-units --all --full --no-legend 2>/dev/null | \
        grep -E "snap-.*\.service" | awk '{print $1}' | while read unit; do
        systemctl start "$unit" 2>/dev/null || true
    done
    
    # 重载 AppArmor
    reload_apparmor_profiles
    
    log_success "snapd 服务已启动"
}

# ============ 检查 snap 刷新状态 ============
check_snap_refresh_status() {
    log_info "检查 snap 刷新状态..."
    
    if [ "$DRY_RUN" = true ]; then
        return 0
    fi
    
    # 检查是否有卡住的刷新
    local pending_changes
    pending_changes=$(snap changes 2>/dev/null | grep -E "(Doing|Undoing)" | wc -l || echo 0)
    
    if [ "$pending_changes" -gt 0 ]; then
        log_warning "发现 $pending_changes 个进行中的 snap 操作"
        snap changes 2>/dev/null | head -5
    else
        log_success "无待处理的 snap 操作"
    fi
    
    # 检查是否有需要刷新的 snap
    local outdated_snaps
    outdated_snaps=$(snap list 2>/dev/null | awk 'NR>1 && $5!="-"' | awk '{print $1}' | head -5)
    if [ -n "$outdated_snaps" ]; then
        log_info "以下 snap 可能需要刷新: $outdated_snaps"
    fi
}

# ============ 性能基准测试 ============
performance_benchmark() {
    if [ "$SKIP_PERF_TEST" = true ] || [ "$DRY_RUN" = true ]; then
        return 0
    fi
    
    log_info "执行性能基准测试..."
    
    # 测试写入性能
    local test_file="$SNAP_NEW/io_test_$$.tmp"
    log_info "测试写入性能..."
    local write_time
    write_time=$( (time dd if=/dev/zero of="$test_file" bs=1M count=100 2>&1) 2>&1 | grep real | awk '{print $2}')
    rm -f "$test_file"
    log_info "写入测试完成: $write_time"
    
    # 测试读取性能（改进版）
    local read_time="N/A"
    local first_snap_file
    first_snap_file=$(ls "$SNAP_OLD/snaps/"* 2>/dev/null | head -1)
    if [ -n "$first_snap_file" ] && [ -f "$first_snap_file" ]; then
        log_info "测试读取性能..."
        read_time=$( (time dd if="$first_snap_file" of=/dev/null bs=1M count=100 2>&1) 2>&1 | grep real | awk '{print $2}' | head -1)
        log_info "读取测试完成: $read_time"
    else
        log_warning "无法找到测试文件，跳过读取性能测试"
    fi
    
    # 测试 snap 命令响应时间
    if command -v snap &>/dev/null; then
        log_info "测试 snap 命令响应时间..."
        local snap_start_time
        local snap_end_time
        snap_start_time=$(date +%s%N)
        snap list &>/dev/null
        snap_end_time=$(date +%s%N)
        NEW_SNAP_RESPONSE=$(( (snap_end_time - snap_start_time) / 1000000 ))
        log_info "snap list 响应时间: ${NEW_SNAP_RESPONSE}ms"
        
        if [ ${NEW_SNAP_RESPONSE} -gt 5000 ]; then
            log_warning "snap 命令响应较慢 (${NEW_SNAP_RESPONSE}ms)，可能需要优化"
        else
            log_success "snap 命令响应正常"
        fi
    fi
    
    log_success "性能基准测试完成"
}

# ============ 深度验证 ============
deep_verify_migration() {
    log_info "执行深度验证..."
    
    if [ "$DRY_RUN" = true ]; then
        log_info "[DRY_RUN] 将验证迁移结果"
        return 0
    fi
    
    local test_snap="core"
    if snap list 2>/dev/null | grep -q "^$test_snap "; then
        if ! snap run --shell "$test_snap" -c "echo test" &>/dev/null; then
            log_warning "$test_snap 运行测试失败"
            return 1
        fi
    fi
    
    local mount_count
    mount_count=$(mount | grep -c "/snap/")
    if [ "${mount_count:-0}" -lt 5 ]; then
        log_warning "snap 挂载点数量较少 (${mount_count:-0})"
    else
        log_info "检测到 ${mount_count} 个 snap 挂载点"
    fi
    
    log_success "深度验证通过"
    return 0
}

# ============ 综合验证 ============
comprehensive_verification() {
    log_info "执行综合验证..."
    
    local checks_passed=0
    local total_checks=6
    
    # 1. 检查 snapd socket
    if systemctl is-active snapd.socket &>/dev/null; then
        log_success "✓ snapd.socket 运行正常"
        ((checks_passed++))
    else
        log_warning "✗ snapd.socket 未运行"
    fi
    
    # 2. 检查关键 snap 应用
    for critical_snap in core core20 core22; do
        if snap list 2>/dev/null | grep -q "^$critical_snap "; then
            log_success "✓ $critical_snap 已安装"
            ((checks_passed++))
            break
        fi
    done
    
    # 3. 验证 snap 命令可用
    if snap version &>/dev/null; then
        log_success "✓ snap 命令可用"
        ((checks_passed++))
    else
        log_warning "✗ snap 命令异常"
    fi
    
    # 4. 检查 seccomp 过滤
    if [ -f "/proc/self/status" ] && grep -q "Seccomp:" /proc/self/status 2>/dev/null; then
        log_success "✓ seccomp 支持正常"
        ((checks_passed++))
    else
        log_warning "✗ seccomp 可能未启用"
    fi
    
    # 5. 验证 cgroup 支持
    if [ -d "/sys/fs/cgroup/systemd" ] || [ -d "/sys/fs/cgroup/unified" ] || [ -f "/sys/fs/cgroup/cgroup.controllers" ]; then
        log_success "✓ cgroup 支持正常"
        ((checks_passed++))
    else
        log_warning "✗ cgroup 可能未正确挂载"
    fi
    
    # 6. 检查 bind mount 是否正确
    if mountpoint -q "$SNAP_OLD" 2>/dev/null; then
        local mount_source
        mount_source=$(findmnt -n -o SOURCE "$SNAP_OLD" 2>/dev/null)
        if [ -n "$mount_source" ]; then
            log_success "✓ bind mount 已配置: $mount_source -> $SNAP_OLD"
            ((checks_passed++))
        fi
    else
        log_warning "✗ $SNAP_OLD 不是挂载点"
    fi
    
    log_info "验证通过率: $checks_passed/$total_checks"
    
    if [ $checks_passed -ge 4 ]; then
        log_success "综合验证通过"
        return 0
    else
        log_warning "综合验证部分失败，请检查"
        return 1
    fi
}

# ============ 数据完整性校验 ============
verify_integrity() {
    log_info "验证文件完整性..."
    
    if [ "$DRY_RUN" = true ]; then
        log_info "跳过完整性校验（试运行）"
        return 0
    fi
    
    if [[ "$REMOTE_DEST" != "" ]]; then
        log_info "跳过完整性校验（远程迁移）"
        return 0
    fi
    
    local before_manifest="/tmp/snapd_manifest_before_${TIMESTAMP}.txt"
    local after_manifest="/tmp/snapd_manifest_after_${TIMESTAMP}.txt"
    
    # 生成迁移前的清单（关键文件）
    if [ -d "$BACKUP_DIR" ]; then
        find "$BACKUP_DIR/meta" "$BACKUP_DIR/snaps" -type f 2>/dev/null | head -100 | while read file; do
            sha256sum "$file" 2>/dev/null
        done | sort > "$before_manifest"
    fi
    
    # 生成迁移后的清单
    find "$SNAP_NEW/meta" "$SNAP_NEW/snaps" -type f 2>/dev/null | head -100 | while read file; do
        sha256sum "$file" 2>/dev/null
    done | sort > "$after_manifest"
    
    # 对比
    if [ -f "$before_manifest" ] && [ -f "$after_manifest" ]; then
        if diff -q "$before_manifest" "$after_manifest" &>/dev/null; then
            log_success "关键文件完整性验证通过"
        else
            log_warning "关键文件有差异，请检查"
        fi
    fi
    
    rm -f "$before_manifest" "$after_manifest" 2>/dev/null || true
}

# ============ 验证迁移 ============
verify_migration() {
    log_info "验证迁移结果..."
    
    echo -e "\n${BLUE}当前 snap 相关挂载:${NC}"
    mount | grep -E "(snap|loop)" || echo "无 snap 挂载"
    
    echo -e "\n${BLUE}已安装的 snap 应用:${NC}"
    snap list 2>/dev/null | head -10 || true
    
    deep_verify_migration
    verify_integrity
    comprehensive_verification
    check_snap_refresh_status
    performance_benchmark
    
    echo -e "\n${BLUE}新位置磁盘使用:${NC}"
    df -h "$SNAP_NEW" 2>/dev/null || true
}

# ============ 回滚验证 ============
verify_rollback() {
    if [ ! -d "$SNAP_OLD/snaps" ] && [ ! -d "$SNAP_OLD/meta" ]; then
        log_error "回滚后目录结构异常！请手动检查: $SNAP_OLD"
        return 1
    fi
    
    if snap list &>/dev/null; then
        log_success "snap 命令正常工作"
    else
        log_warning "snap 命令异常，可能需要重启"
    fi
    return 0
}

# ============ 回滚函数 ============
rollback() {
    trap '' ERR
    
    if [ "$ROLLBACK_EXECUTED" = true ]; then
        log_warning "回滚已执行过，跳过"
        return
    fi
    
    log_error "迁移失败，开始执行回滚操作..."
    ROLLBACK_EXECUTED=true
    save_state "ROLLBACKING"
    
    systemctl stop snapd snapd.socket 2>/dev/null || true
    
    mount | grep -E "(snap|loop)" | awk '{print $3}' | sort -r | while read mnt; do
        umount -l "$mnt" 2>/dev/null || true
    done
    
    if mountpoint -q "$SNAP_OLD" 2>/dev/null; then
        umount -l "$SNAP_OLD" 2>/dev/null || true
    fi
    
    # 清理远程挂载点
    if [ -n "$LOCAL_MOUNT_POINT" ] && mountpoint -q "$LOCAL_MOUNT_POINT" 2>/dev/null; then
        fusermount -u "$LOCAL_MOUNT_POINT" 2>/dev/null || true
        rmdir "$LOCAL_MOUNT_POINT" 2>/dev/null || true
    fi
    
    if [ -n "$TEMP_MIGRATE_DIR" ] && [ -d "$TEMP_MIGRATE_DIR" ]; then
        rm -rf "$TEMP_MIGRATE_DIR"
    fi
    
    if [ -d "$BACKUP_DIR" ]; then
        rm -rf "$SNAP_OLD" 2>/dev/null || true
        mv "$BACKUP_DIR" "$SNAP_OLD"
    fi
    
    if [ -f "/etc/fstab.bak.${TIMESTAMP}" ]; then
        mv "/etc/fstab.bak.${TIMESTAMP}" /etc/fstab
    fi
    
    systemctl daemon-reload
    systemctl start snapd 2>/dev/null || true
    
    sleep 3
    verify_rollback
    
    clear_state
    send_notification "snapd迁移" "回滚完成" "ROLLBACK"
    log_success "回滚完成"
    
    trap 'handle_error $? $LINENO' ERR
}

# ============ 清理函数 ============
cleanup() {
    if [ "$CLEANUP_DONE" = true ]; then
        return
    fi
    CLEANUP_DONE=true
    
    # 清理远程挂载点
    if [ -n "$LOCAL_MOUNT_POINT" ] && mountpoint -q "$LOCAL_MOUNT_POINT" 2>/dev/null; then
        fusermount -u "$LOCAL_MOUNT_POINT" 2>/dev/null || true
        rmdir "$LOCAL_MOUNT_POINT" 2>/dev/null || true
    fi
    
    if [ "$ROLLBACK_EXECUTED" = false ] && [ -n "$BACKUP_DIR" ] && [ -d "$BACKUP_DIR" ]; then
        if [ "$KEEP_BACKUP" = false ]; then
            log_info "删除备份: $BACKUP_DIR"
            rm -rf "$BACKUP_DIR"
        else
            log_info "保留备份: $BACKUP_DIR"
            # 清理过期备份
            cleanup_old_backups
        fi
    fi
    
    clear_state
    rm -f "$PID_FILE"
}

# ============ 错误处理 ============
handle_error() {
    local exit_code=$1
    local line_no=$2
    
    if [ "$ROLLBACK_EXECUTED" = false ]; then
        log_error "脚本在第 $line_no 行失败，退出码: $exit_code"
        rollback
    fi
    cleanup
    exit "$exit_code"
}

# ============ 总结输出 ============
print_summary() {
    local duration
    duration=$(($(date +%s) - MIGRATION_START_TIME))
    
    echo -e "\n${GREEN}========================================${NC}"
    echo -e "${GREEN}迁移总结:${NC}"
    echo -e "  状态: ${GREEN}成功${NC}"
    echo -e "  原路径: $SNAP_OLD (bind mount)"
    echo -e "  实际路径: $SNAP_NEW"
    echo -e "  耗时: ${duration} 秒"
    echo -e "  健康评分: $HEALTH_SCORE/100"
    [ -n "$BACKUP_DIR" ] && echo -e "  备份位置: $BACKUP_DIR"
    [ -n "$SNAP_PRE_SNAPSHOT" ] && echo -e "  快照位置: $SNAP_PRE_SNAPSHOT"
    echo -e "  日志文件: $LOG_FILE"
    echo -e ""
    echo -e "${YELLOW}后续操作建议:${NC}"
    echo -e "  1. 确认 snap 应用正常: ${BLUE}snap list${NC}"
    echo -e "  2. 确认磁盘使用正常: ${BLUE}df -h $SNAP_NEW${NC}"
    echo -e "  3. 测试重启后是否正常: ${BLUE}sudo reboot${NC}"
    echo -e "  4. 检查服务状态: ${BLUE}systemctl status snapd${NC}"
    if [ "$KEEP_BACKUP" = true ] && [ -n "$BACKUP_DIR" ]; then
        echo -e "  5. 备份将保留 ${KEEP_BACKUP_DAYS} 天后自动清理"
    fi
    if [ -n "$SNAP_PRE_SNAPSHOT" ]; then
        echo -e "  6. 确认无误后删除快照: ${BLUE}sudo btrfs subvolume delete $SNAP_PRE_SNAPSHOT${NC}"
    fi
    if [[ "$REMOTE_DEST" != "" ]]; then
        echo -e "  7. 远程存储已配置 systemd mount unit，测试挂载: ${BLUE}systemctl start $(systemd-escape -p --suffix=mount "$SNAP_OLD")${NC}"
    fi
    echo -e "${GREEN}========================================${NC}"
}

# ============ 主函数 ============
main() {
    echo -e "${GREEN}========================================${NC}"
    echo -e "${GREEN}  snapd 数据目录迁移脚本 v$VERSION${NC}"
    echo -e "${GREEN}  企业级终极增强版${NC}"
    echo -e "${GREEN}========================================${NC}\n"
    
    trap 'handle_error $? $LINENO' ERR
    trap 'log_error "脚本被中断"; rollback; exit 1' INT TERM
    
    if [ "$EUID" -ne 0 ]; then
        log_error "请使用 root 权限运行: sudo $0"
        exit 1
    fi
    
    # 检查 parallel 依赖
    if [ "$USE_PARALLEL_RSYNC" = true ] && ! command -v parallel &>/dev/null; then
        log_warning "未安装 GNU parallel，将使用普通模式"
        log_info "安装方法: apt install parallel 或 yum install parallel"
        USE_PARALLEL_RSYNC=false
    fi
    
    # 测试迁移前 snap 响应时间
    if [ "$SKIP_PERF_TEST" = false ] && command -v snap &>/dev/null; then
        local snap_start_time
        local snap_end_time
        snap_start_time=$(date +%s%N)
        snap list &>/dev/null
        snap_end_time=$(date +%s%N)
        OLD_SNAP_RESPONSE=$(( (snap_end_time - snap_start_time) / 1000000 ))
        log_info "迁移前 snap 响应时间: ${OLD_SNAP_RESPONSE}ms"
    fi
    
    # 并发检测
    check_no_concurrent_migration
    
    TIMESTAMP=$(date +%Y%m%d_%H%M%S)
    LOG_FILE="/var/log/snapd_migrate_${TIMESTAMP}.log"
    MIGRATION_START_TIME=$(date +%s)
    
    # 清理旧日志（保留最近 5 个）
    ls -t /var/log/snapd_migrate_*.log 2>/dev/null | tail -n +6 | xargs -r rm -f
    rotate_logs
    
    # 检查未完成的状态
    if load_state; then
        log_warning "检测到未完成的迁移 (状态: $STATE)"
        if [ "$AUTO_YES" = false ]; then
            read -p "是否继续/回滚? (c=继续/r=回滚/q=退出): " -n 1 -r
            echo
            case $REPLY in
                c|C) log_info "继续迁移..." ;;
                r|R) rollback; exit 0 ;;
                *) exit 0 ;;
            esac
        fi
    fi
    
    # 获取目标路径（非远程模式）
    if [[ "$REMOTE_DEST" == "" ]] && [ -z "$SNAP_NEW" ]; then
        echo -e "${YELLOW}当前 snapd 数据目录: $SNAP_OLD${NC}"
        echo -e "${YELLOW}当前占用空间: $(du -sh $SNAP_OLD 2>/dev/null | cut -f1)${NC}\n"
        read -p "请输入目标路径 (例如: /mnt/newdisk/snapd): " SNAP_NEW
        SNAP_NEW=$(realpath -m "$SNAP_NEW")
    fi
    
    echo -e "\n${BLUE}迁移配置:${NC}"
    echo "  源路径: $SNAP_OLD"
    if [[ "$REMOTE_DEST" != "" ]]; then
        echo "  远程目标: $REMOTE_DEST"
    else
        echo "  目标路径: $SNAP_NEW"
    fi
    echo "  日志文件: $LOG_FILE"
    echo "  试运行: $DRY_RUN"
    echo "  排除缓存: $EXCLUDE_CACHE"
    echo "  低内存模式: $LOW_MEMORY_MODE"
    echo "  使用 PV: $USE_PV"
    echo "  跳过性能测试: $SKIP_PERF_TEST"
    echo "  并行 rsync: $USE_PARALLEL_RSYNC"
    echo "  备份保留天数: $KEEP_BACKUP_DAYS"
    echo ""
    
    if [ "$AUTO_YES" = false ] && [ "$DRY_RUN" = false ]; then
        read -p "确认执行迁移? (y/N): " -n 1 -r
        echo
        [[ ! $REPLY =~ ^[Yy]$ ]] && exit 0
    fi
    
    save_state "STARTED"
    health_score_check
    generate_precheck_report
    check_system_resources
    check_snapd_health
    check_container_runtimes
    pre_migration_check
    check_symlinks
    create_pre_migration_snapshot
    backup_mount_state
    stop_snapd_and_umount
    migrate_data || rollback
    setup_bind_mount || rollback
    fix_selinux_contexts
    restart_snapd || rollback
    verify_migration
    
    # 生成对比报告
    generate_comparison_report
    
    clear_state
    trap - ERR INT TERM
    print_summary
    cleanup
    
    send_notification "snapd迁移" "迁移成功到 ${SNAP_NEW}${REMOTE_DEST}" "SUCCESS"
}

# ============ 参数解析 ============
while [[ $# -gt 0 ]]; do
    case $1 in
        -h|--help) show_help; exit 0 ;;
        -v|--version) echo "snapd-migrate v$VERSION"; exit 0 ;;
        -y|--yes) AUTO_YES=true ;;
        -d|--dest) SNAP_NEW="$2"; shift ;;
        --no-backup) KEEP_BACKUP=false ;;
        --dry-run) DRY_RUN=true ;;
        --exclude-cache) EXCLUDE_CACHE=true ;;
        --remote) REMOTE_DEST="$2"; shift ;;
        --use-pv) USE_PV=true ;;
        --low-memory) LOW_MEMORY_MODE=true ;;
        --skip-perf-test) SKIP_PERF_TEST=true ;;
        --use-parallel) USE_PARALLEL_RSYNC=true ;;
        --keep-backup-days) KEEP_BACKUP_DAYS="$2"; shift ;;
        *) log_error "未知参数: $1"; show_help; exit 1 ;;
    esac
    shift
done

main "$@"
