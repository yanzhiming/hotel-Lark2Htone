# Feishu2HTone — 飞书 Linux → 华通(HTone) 定制工具

将 Linux 版飞书（Feishu）客户端**自动下载、安装并华通化**（HTone 白标定制）的一体化工具：
自动检测设备架构与包环境 → 下载对应版本 → 安装 → 完成华通化定制（manifest、域名白名单、桌面快捷方式、应用图标），支持一键更新与随时恢复。

## 特性

- 自动检测设备 CPU 架构（x86_64 / arm64 / mips64el）与包管理器（deb / rpm）
- 自动查询飞书官方最新版本并增量下载（md5 校验、断点续传、停滞检测、备用源降级）
- 已安装且已是最新版本时自动跳过，不做多余替换操作
- 华通化定制：manifest.json、lark_settings 域名白名单、桌面快捷方式、应用图标（含窗口/托盘 logo）
- 升级后自动重新华通化（`update` 与 `deploy` 均支持）
- 每次定制前自动备份（保留 10 份），支持 restore / cleanup
- 支持网络安装（一条命令完成）

## 网络安装（推荐）

一条命令完成，**不拉取整个项目**——使用部分克隆（`--filter=blob:none`）配合稀疏检出，
只获取脚本与图标两个必要部分：

```bash
git clone --depth 1 --filter=blob:none --sparse https://cnb.cool/yanzhiming/hotel/Lark2Htone.git /tmp/feishu2htone \
  && git -C /tmp/feishu2htone sparse-checkout add Icon \
  && sudo bash /tmp/feishu2htone/feishu2htone.sh deploy
```

说明：

- 仅下载脚本 `feishu2htone.sh` 与图标目录 `Icon/`，仓库其余文件不拉取（`blob:none` 按需获取）
- 网络模式下脚本会自动从仓库获取华通图标资源（`Icon/`），无需手动准备
- 脚本同样兼容 `curl ... | sudo bash -s -- deploy` 管道执行
  （cnb.cool 的 raw 文件需登录才能匿名访问；如需管道方式，可将脚本托管到支持匿名 raw 的站点，
  例如你的服务器或 GitHub：`curl -fsSL <脚本URL> | sudo bash -s -- deploy`）

## 本地使用

```bash
# 下载项目
git clone https://cnb.cool/yanzhiming/hotel/Lark2Htone.git
cd Lark2Htone

# 一键全流程（需 root）：自动检测本机架构/包管理器 → 下载对应版本 → 安装 → 华通化
sudo ./feishu2htone.sh deploy

# 检查并更新到最新版本（升级后自动重新华通化）
sudo ./feishu2htone.sh update

# 其他命令
./feishu2htone.sh status            # 查看华通化状态
./feishu2htone.sh latest            # 查询各平台最新版本
./feishu2htone.sh download x64 deb  # 下载指定平台安装包
sudo ./feishu2htone.sh restore      # 恢复原始飞书配置
```

## 命令一览

| 命令 | 说明 | 权限 |
|------|------|------|
| `deploy [过滤]` | 一体化：自动检测 → 下载 → 安装 → 华通化；已安装且已最新则跳过 | root |
| `update` | 检查并更新到最新版本（升级后自动重新华通化） | root |
| `latest` | 查询各平台最新版本号与 md5 | 无需 |
| `download [过滤]` | 下载安装包到 `packages/`（增量跳过 + md5 校验） | 无需 |
| `install <pkg...>` | 安装本地 .deb / .rpm | root |
| `apply` | 华通化定制已安装客户端 | root |
| `status` | 显示各项华通化状态（✓/✗） | 无需 |
| `backup` | 仅备份当前配置 | root |
| `restore` | 从最近备份恢复原始飞书配置 | root |
| `cleanup` | 恢复 + 删除全部备份 | root |

平台过滤关键字：`all` / `x64` / `arm64` / `mips64el` / `deb` / `rpm`，
多个条件取**交集**（如 `arm64 deb` 只匹配 arm64 的 deb 包）。

## 自动检测流程

`deploy`（不带参数）自动检测当前设备：

| 检测项 | 判断依据 | 结果 |
|--------|----------|------|
| CPU 架构 | `uname -m` | `x86_64` / `arm64` / `mips64el` |
| 包管理器 | `apt-get`/`dpkg` → deb；`dnf`/`yum`/`rpm` → rpm | 对应安装包格式 |
| 发行版 | `/etc/os-release` 的 `ID` | 仅日志提示 |

流程：

```
检测本机架构 + 包环境
    ↓
读取已安装版本 + 查询官方最新版本
    ↓
已是最新 → 跳过后续操作（未完成华通化则仅补 apply）
有新版 / 未安装 → 继续
    ↓
下载对应安装包（增量跳过 + md5 校验）
    ↓
安装（需 root）
    ↓
自动华通化（含配置备份）
```

## 华通化定制内容

1. **manifest.json**：`channel → htone`、`appIdName → Feishu-htone`、`isKA → true`、`userDataPath → LarkShell-ka-htone`、`oldDataDirectory → Lark-ka-htone`、`geo → cn`
2. **lark_settings**：域名白名单新增 `htone.feishu.cn`、`htone.feishu-pre.cn`
3. **桌面快捷方式**：`Name → HTone`、`Name[zh_CN] → 华通`、`Icon → 华通图标`（Exec / MimeType 保持不变）
4. **应用图标**：替换安装目录内 `product_logo_*.png`（窗口/任务栏/托盘实际 logo）+ 生成多尺寸 `htone.ico`

## 图标定制

`Icon/` 目录放置：

```
Icon/
├── app_icon.png        # 应用图标（≥256×256，必需）
└── tray_notice.png     # 托盘通知图标（可选）
```

- 图标缺失时自动跳过，不影响核心配置
- 图标处理优先使用 ImageMagick（`convert`），其次 python3-PIL；两者皆无时自动安装依赖
  （`imagemagick`，失败降级 `python3-pil`），安装仍失败则仅保留桌面图标 `htone.png`
- 桌面快捷方式指向 `htone.png`，不覆盖系统原有图标文件，`restore` 可完整还原

## 说明

- 飞书版本要求 ≥ 7.60（需要 lark_settings 文件）
- 安装目录默认 `/opt/bytedance/feishu`，可用 `--dir` 指定（如 Flatpak 安装路径）
- `apply` 后需**重启飞书客户端**生效
- 下载链接来自官方接口 `https://www.feishu.cn/api/package_info?platform=<ID>`，免登录可用，签名链接约 1 小时过期，请及时下载
- mips64el 架构官方更新较慢（当前仍为 7.22.x），属正常现象
- 备份目录 `/var/backups/feishu2htone/`，自动保留最近 10 份

## 依赖

| 功能 | 依赖 |
|------|------|
| 下载/查询 | `curl`，JSON 解析 `python3`（或 `jq`） |
| 安装 | `apt-get`/`dpkg`（deb）、`dnf`/`yum`/`rpm`（rpm） |
| 图标处理（缩放/ico） | ImageMagick `convert` 或 python3-PIL，任一可用即可；皆无时自动安装 |
| md5 校验 | `md5sum`（可选，缺失时跳过校验） |
