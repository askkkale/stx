# stx — SillyTavern 多实例管理脚本

支持在同一台 Debian / Ubuntu 服务器上独立部署、管理最多 5 个 SillyTavern 实例（`st1` ~ `st5`），与单实例 `st` 脚本路径分离、互不干扰。

## 一键安装 / 更新

```bash
curl -fsSL https://raw.githubusercontent.com/askkkale/stx/main/stx.sh -o /usr/local/bin/stx && chmod +x /usr/local/bin/stx && stx
```

## 常用命令

- `stx` — 进入交互管理面板（单实例直进，多实例弹出选择器）
- `stx N` — 直接管理指定实例 `N`（`1` ~ `5`）
- `stx --cloud-backup N` — 静默执行实例 `N` 的云端备份与滚动留档（供 `cron` 定时调用）

## 目录与服务约定

- 实例目录：`/root/SillyTavern_N`
- 系统服务：`stN.service`
- 本地备份：`/root/stN_backups`
