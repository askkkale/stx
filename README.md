# stx — SillyTavern 多实例管理脚本 (v3.8)

支持在同一台 Debian / Ubuntu 服务器上独立部署、管理最多 5 个 SillyTavern 实例（`st1` ~ `st5`），与单实例 `st` 脚本路径分离、互不干扰。

## 一键安装 / 更新

```bash
curl -fsSL https://raw.githubusercontent.com/askkkale/stx/main/stx.sh -o /usr/local/bin/stx && chmod +x /usr/local/bin/stx && stx
```

## 常用命令

- `stx` — 进入交互管理面板（单实例直进，多实例弹出选择器）
- `stx N` — 直接管理指定实例 `N`（`1` ~ `5`）
- `stx --cloud-backup N` — 静默执行实例 `N` 的云端备份与滚动留档（供 `cron` 定时调用）

## 核心特性

- **多实例隔离运行**：每个实例拥有独立运行目录、端口、`systemd` 服务、Caddy 域名反代块与独立 `rclone` 网盘配置（支持 Google Drive / OneDrive 双网盘并存切换及超长多行 Token 无头授权）。
- **在线热备份防删包**：打包期间即使有人在线聊天实时写入触发 GNU `tar` 退出码 `1`，也会通过 `gzip -t` 校验完整归档而不会误删包，并记录 `cloud_backup.log` 可视化日志。
- **云端「近 7 日 + 每月 `07 / 17 / 27` 永久」留档**：定时云备份上传成功后，本地保留最近 7 天存档（如 31 号保留 `25~31` 号）；云端同步保留 **最近 7 天完整日常存档** 外加 **所有历史月份的 `07 / 17 / 27` 号定点存档**（不设上限，跨月后上月普通日自动滑出清理仅留 `07 / 17 / 27`，手动上传文件永不触碰）。
- **重装与升级防丢数据**：重装前强制无节流备份并支持一键无损迁回原 `data` 用户数据，更换端口自动同步 Caddyfile；支持从历史 Tag 游离状态无损切回 `release` / `staging` 分支。

## 目录与服务约定

- 实例目录：`/root/SillyTavern_N`
- 系统服务：`stN.service`
- 本地备份与云备日志：`/root/stN_backups`（日志：`cloud_backup.log`）
