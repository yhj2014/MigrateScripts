# Data Directory Migration Toolkit

[中文](README.md)

An enterprise-grade data directory migration toolkit containing migration scripts for snapd and Docker data directories, supporting local and remote migration with comprehensive backup, verification, and rollback capabilities.

## Table of Contents

- [Snapd Data Directory Migration](#snapd-data-directory-migration)
- [Docker Data Directory Migration](#docker-data-directory-migration)

---

## Snapd Data Directory Migration

An enterprise-grade snapd data directory migration script with support for local and remote migration, offering comprehensive backup, verification, and rollback capabilities.

### Features

- **Safe Migration**: Automatic backup, health checks, data integrity verification
- **Flexible Migration**: Support for local and remote migration (NFS, SMB, SSHFS)
- **Performance Optimization**: Parallel rsync, low memory mode, progress display
- **Smart Guidance**: Health scoring system, migration time estimation, verification reports
- **Automated Management**: Automatic cleanup of expired backups, systemd configuration management
- **Full Rollback**: Automatic rollback to pre-migration state on failure

### Prerequisites

- Linux system
- snapd installed
- Root privileges
- rsync (required)
- pv (optional, for progress display)
- sshfs (optional, for remote migration)
- GNU parallel (optional, for parallel migration)

### Basic Usage

```bash
# Interactive migration
sudo ./migrate_snapd.sh

# Directly specify target path
sudo ./migrate_snapd.sh -d /mnt/ssd/snapd

# Auto-confirm and exclude cache directories
sudo ./migrate_snapd.sh -y -d /mnt/ssd/snapd --exclude-cache
```

### Snapd Parameters

| Parameter | Description |
|-----------|-------------|
| `-h, --help` | Show help information |
| `-v, --version` | Show version information |
| `-y, --yes` | Auto-confirm all prompts |
| `-d, --dest PATH` | Directly specify target path |
| `--no-backup` | Do not keep backup after successful migration |
| `--dry-run` | Dry run, do not perform actual migration |
| `--exclude-cache` | Exclude cache directories |
| `--remote USER@HOST:PATH` | Remote migration to a remote server |
| `--use-pv` | Use pv for progress display |
| `--low-memory` | Low memory mode |
| `--skip-perf-test` | Skip performance benchmark testing |
| `--use-parallel` | Use parallel rsync to accelerate migration of many small files |
| `--keep-backup-days N` | Keep backup for N days (default: 30 days) |

### Snapd Usage Examples

#### 1. Migrate to Local SSD

```bash
sudo ./migrate_snapd.sh -d /mnt/ssd/snapd -y
```

#### 2. Remote Migration to NFS Server

```bash
sudo ./migrate_snapd.sh --remote user@server:/path/to/snapd
```

#### 3. Low Memory Mode (for memory constrained environments)

```bash
sudo ./migrate_snapd.sh -d /mnt/ssd/snapd --low-memory
```

#### 4. Parallel Migration (for many small files scenarios)

```bash
sudo ./migrate_snapd.sh -d /mnt/ssd/snapd --use-parallel
```

#### 5. Dry Run (Test Configuration)

```bash
sudo ./migrate_snapd.sh -d /mnt/ssd/snapd --dry-run
```

### Snapd Migration Process

1. **Health Check**: System resources, snapd status, disk health
2. **Pre-check Report**: Generate pre-migration check report
3. **Backup**: Create source data backup
4. **Data Migration**: Safely migrate data to target location
5. **Configuration Update**: Update bind mount and fstab
6. **Verification**: Comprehensive verification of migration results
7. **Performance Test**: Post-migration performance benchmark
8. **Cleanup**: Keep or remove backup

### Snapd Security Features

- **Atomic Operations**: Temporary directory + atomic switch
- **Complete Backup**: Automatic retention of source data backup
- **Health Scoring**: System health assessment before migration
- **Automatic Rollback**: Automatic recovery to original state on failure
- **SELinux/AppArmor**: Automatic security context repair

---

## Docker Data Directory Migration

An enterprise-grade Docker data directory migration script that supports migrating the Docker default data directory to other locations (such as larger capacity disks), offering comprehensive backup, verification, and rollback capabilities.

### Features

- **Safe Migration**: Automatic backup, health checks, data integrity verification
- **Configuration Update**: Automatic update of Docker daemon.json configuration
- **Flexible Migration**: Support for local and remote migration (NFS, SMB, SSHFS)
- **Performance Optimization**: Parallel rsync, low memory mode, progress display
- **Smart Guidance**: Health scoring system, migration time estimation, verification reports
- **Automated Management**: Automatic cleanup of expired backups, systemd configuration management
- **Full Rollback**: Automatic rollback to pre-migration state on failure

### Prerequisites

- Linux system
- Docker installed
- Root privileges
- rsync (required)
- pv (optional, for progress display)
- sshfs (optional, for remote migration)
- GNU parallel (optional, for parallel migration)
- Python3 (optional, for safely updating JSON configuration)

### Basic Usage

```bash
# Interactive migration
sudo ./migrate_docker.sh

# Directly specify target path
sudo ./migrate_docker.sh -d /mnt/ssd/docker

# Auto-confirm and exclude cache directories
sudo ./migrate_docker.sh -y -d /mnt/ssd/docker --exclude-cache
```

### Docker Parameters

| Parameter | Description |
|-----------|-------------|
| `-h, --help` | Show help information |
| `-v, --version` | Show version information |
| `-y, --yes` | Auto-confirm all prompts |
| `-d, --dest PATH` | Directly specify target path |
| `--no-backup` | Do not keep backup after successful migration |
| `--dry-run` | Dry run, do not perform actual migration |
| `--exclude-cache` | Exclude cache directories |
| `--remote USER@HOST:PATH` | Remote migration to a remote server |
| `--use-pv` | Use pv for progress display |
| `--low-memory` | Low memory mode |
| `--skip-perf-test` | Skip performance benchmark testing |
| `--use-parallel` | Use parallel rsync to accelerate migration of many small files |
| `--keep-backup-days N` | Keep backup for N days (default: 30 days) |

### Docker Usage Examples

#### 1. Migrate to Local SSD

```bash
sudo ./migrate_docker.sh -d /mnt/ssd/docker -y
```

#### 2. Remote Migration to NFS Server

```bash
sudo ./migrate_docker.sh --remote user@server:/path/to/docker
```

#### 3. Low Memory Mode (for memory constrained environments)

```bash
sudo ./migrate_docker.sh -d /mnt/ssd/docker --low-memory
```

#### 4. Parallel Migration (for many small files scenarios)

```bash
sudo ./migrate_docker.sh -d /mnt/ssd/docker --use-parallel
```

#### 5. Dry Run (Test Configuration)

```bash
sudo ./migrate_docker.sh -d /mnt/ssd/docker --dry-run
```

### Docker Migration Process

1. **Health Check**: System resources, Docker status, disk health
2. **Container Stop**: Automatically stop all running containers
3. **Pre-check Report**: Generate pre-migration check report
4. **Backup**: Create source data backup
5. **Data Migration**: Safely migrate data to target location
6. **Configuration Update**: Update Docker daemon.json data-root configuration
7. **Service Restart**: Restart Docker service
8. **Verification**: Comprehensive verification of migration results
9. **Performance Test**: Post-migration performance benchmark
10. **Cleanup**: Keep or remove backup

### Docker Security Features

- **Atomic Operations**: Temporary directory + atomic switch
- **Complete Backup**: Automatic retention of source data backup
- **Health Scoring**: System health assessment before migration
- **Automatic Rollback**: Automatic recovery to original state and configuration on failure
- **SELinux/AppArmor**: Automatic security context repair

---

## FAQ

### snapd fails to start after migration?

Check systemd mount unit and fstab configuration, ensure bind mount is working correctly:
```bash
systemctl status snapd
findmnt /var/lib/snapd
```

### Docker fails to start after migration?

Check Docker daemon.json configuration and disk permissions:
```bash
systemctl status docker
cat /etc/docker/daemon.json
journalctl -u docker -n 50
```

### How to manually rollback Snapd?

The script automatically rolls back, for manual operations:
```bash
systemctl stop snapd
umount /var/lib/snapd
mv /var/backups/snapd/snapd.bak.* /var/lib/snapd
systemctl start snapd
```

### How to manually rollback Docker?

The script automatically rolls back, for manual operations:
```bash
systemctl stop docker
mv /var/backups/docker/docker.bak.* /var/lib/docker
systemctl start docker
```

### How long are backups kept automatically?

Default retention is 30 days, adjustable via `--keep-backup-days N`.

## License

MIT License - see [LICENSE](LICENSE) file

---

*This toolkit is developed by Yang Houjiang, version 3.5.0*
