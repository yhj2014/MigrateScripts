# snapd 数据目录迁移脚本

[English](README-en.md)

一个企业级的 snapd 数据目录迁移脚本，支持本地和远程迁移，提供完整的备份、验证和回滚功能。

## 功能特性

- **安全迁移**：自动备份、健康检查、数据完整性验证
- **灵活迁移**：支持本地迁移和远程迁移（NFS、SMB、SSHFS）
- **性能优化**：并行 rsync、低内存模式、进度显示
- **智能提示**：健康评分系统、迁移时间预估、验证报告
- **自动化管理**：自动清理过期备份、systemd 配置管理
- **通知集成**：支持 Webhook、钉钉机器人、Slack 通知
- **完整回滚**：失败时自动回滚到迁移前状态

## 快速开始

### 前置要求

- Linux 系统
- 已安装 snapd
- root 权限
- rsync（必需）
- pv（可选，用于进度显示）
- sshfs（可选，用于远程迁移）
- GNU parallel（可选，用于并行迁移）

### 基本用法

```bash
# 交互式迁移
sudo ./migrate_snapd.sh

# 直接指定目标路径
sudo ./migrate_snapd.sh -d /mnt/ssd/snapd

# 自动确认并排除缓存目录
sudo ./migrate_snapd.sh -y -d /mnt/ssd/snapd --exclude-cache
```

## 参数说明

| 参数 | 说明 |
|------|------|
| `-h, --help` | 显示帮助信息 |
| `-v, --version` | 显示版本信息 |
| `-y, --yes` | 自动确认所有提示 |
| `-d, --dest PATH` | 直接指定目标路径 |
| `--no-backup` | 迁移成功后不保留备份 |
| `--dry-run` | 试运行，不实际执行迁移 |
| `--exclude-cache` | 排除缓存目录 |
| `--remote USER@HOST:PATH` | 远程迁移到远程服务器 |
| `--use-pv` | 使用 pv 显示进度 |
| `--low-memory` | 低内存模式 |
| `--skip-perf-test` | 跳过性能基准测试 |
| `--use-parallel` | 使用并行 rsync 加速大量小文件迁移 |
| `--keep-backup-days N` | 保留备份天数（默认30天） |

## 环境变量

| 变量 | 说明 |
|------|------|
| `WEBHOOK_URL` | 通用 Webhook URL |
| `DINGTALK_WEBHOOK` | 钉钉机器人 Webhook |
| `SLACK_WEBHOOK` | Slack Webhook URL |

## 使用示例

### 1. 迁移到本地 SSD

```bash
sudo ./migrate_snapd.sh -d /mnt/ssd/snapd -y
```

### 2. 远程迁移到 NFS 服务器

```bash
sudo ./migrate_snapd.sh --remote user@server:/path/to/snapd
```

### 3. 低内存模式（适用于内存受限环境）

```bash
sudo ./migrate_snapd.sh -d /mnt/ssd/snapd --low-memory
```

### 4. 并行迁移（大量小文件场景）

```bash
sudo ./migrate_snapd.sh -d /mnt/ssd/snapd --use-parallel
```

### 5. 试运行（测试配置）

```bash
sudo ./migrate_snapd.sh -d /mnt/ssd/snapd --dry-run
```

## 迁移流程

1. **健康检查**：系统资源、snapd 状态、磁盘健康
2. **预检报告**：生成迁移前检查报告
3. **备份**：创建源数据备份
4. **数据迁移**：安全迁移数据到目标位置
5. **配置更新**：更新 bind mount 和 fstab
6. **验证**：综合验证迁移结果
7. **性能测试**：迁移后性能基准测试
8. **清理**：保留或删除备份

## 安全特性

- **原子性操作**：临时目录 + 原子切换
- **完整备份**：自动保留源数据备份
- **健康评分**：迁移前系统健康评估
- **自动回滚**：失败时自动恢复到原始状态
- **SELinux/AppArmor**：自动修复安全上下文

## 常见问题

### 迁移后 snapd 无法启动？

检查 systemd mount unit 和 fstab 配置，确保 bind mount 正常工作：
```bash
systemctl status snapd
findmnt /var/lib/snapd
```

### 如何手动回滚？

脚本会自动回滚，如需手动操作：
```bash
systemctl stop snapd
umount /var/lib/snapd
mv /var/backups/snapd/snapd.bak.* /var/lib/snapd
systemctl start snapd
```

### 备份会自动保留多久？

默认保留 30 天，可通过 `--keep-backup-days N` 调整。

## 许可证

MIT License - 详见 [LICENSE](LICENSE) 文件

---

*本脚本由 Yang Houjiang 开发，版本 3.5.0*
