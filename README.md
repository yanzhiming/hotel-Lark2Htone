# Feishu2HTone — Linux 飞书华通配置适配工具

将 Linux 版飞书（Feishu）的配置文件适配为**华通（HTone）**，包括 manifest、域名白名单、应用图标与桌面快捷方式。

## 项目结构

```
├── Feishu2htone.sh       # Shell 版脚本（推荐，支持本地 & 网络运行）
├── Icon/                 # 华通图标资源
│   ├── app_icon.png      # 应用图标
│   ├── tray.png          # 托盘图标
│   └── tray_notice.png   # 托盘通知图标
└── README.md
```

## 功能概述

| 命令 | 说明 |
|------|------|
| `apply` | 应用 HTone 配置（**默认操作**） |
| `backup` | 仅备份当前配置，不修改任何文件 |
| `restore` | 从备份恢复原始飞书配置 |
| `cleanup` | 卸载清理（恢复配置 + 删除备份 + 清理残留） |
| `status` | 查看当前配置状态 |

## 使用方式

> **注意**：需要 `root` 权限（`sudo`），安装目录默认位于 `/opt/bytedance/feishu/`。

### 🌐 网络运行（推荐，无需下载）

一行命令即可运行，脚本和图标资源自动从服务器获取：

```bash
# 应用 HTone 配置
curl -fsSL https://mmt.atour.life/script/Feishu2htone.sh | sudo bash -s -- apply

# 查看当前状态
curl -fsSL https://mmt.atour.life/script/Feishu2htone.sh | sudo bash -s -- status

# 恢复原始配置
curl -fsSL https://mmt.atour.life/script/Feishu2htone.sh | sudo bash -s -- restore

# 完整卸载清理
curl -fsSL https://mmt.atour.life/script/Feishu2htone.sh | sudo bash -s -- cleanup
```

> 网络运行时，HTone 图标会自动从服务器下载。如果下载失败，图标替换步骤会被跳过，不影响核心配置修改。

### 💻 本地运行

先将项目克隆或下载到本地，再从本地执行：

```bash
# 克隆项目
git clone https://github.com/your-repo/Feishu2htone.git
cd Feishu2htone

# 应用 HTone 配置
sudo ./Feishu2htone.sh apply

# 查看当前状态
sudo ./Feishu2htone.sh status

# 恢复原始配置
sudo ./Feishu2htone.sh restore

# 完整卸载清理
sudo ./Feishu2htone.sh cleanup
```

> 本地运行时，脚本会自动使用项目内的 `Icon/` 目录中的图标文件。

## 配置修改内容

`apply` 命令会对以下文件进行修改：

### 1. `manifest.json`

| 字段 | 原值 | 新值 |
|------|------|------|
| `channel` | `feishu` | `htone` |
| `appIdName` | `Feishu` | `Feishu-htone` |
| `isKA` | `false` | `true` |
| `userDataPath` | `LarkShell` | `LarkShell-ka-htone` |
| `oldDataDirectory` | `Lark` | `Lark-ka-htone` |
| `geo` | — | `cn`（新增） |

### 2. `lark_settings`

- 域名白名单新增：
  - `htone.feishu.cn`
  - `htone.feishu-pre.cn`

### 3. 应用图标

替换安装目录下的图标文件（`icon.ico`、`app/icon.ico`、托盘图标等）为 HTone 图标。

### 4. 桌面快捷方式

- `Name` → `HTone`
- `Name[zh_CN]` → `华通`
- `Icon` → 指向 HTone 应用图标

## 支持场景

- ✅ **原生安装**（`.deb` / `.rpm`）
- ✅ **Flatpak 安装**
- ✅ **多实例共存检测**（自动发现并交互式选择）
- ✅ **自动备份**（最多保留 10 份历史备份）
- ✅ **恢复验证**（apply 后自动校验配置一致性）
- ✅ **网络运行**（curl 一行命令，无需下载脚本）
- ✅ **本地运行**（clone 项目后本地执行）

## 依赖要求

### 网络运行
- `curl`（用于下载图标资源，缺失时跳过图标替换）

### 本地运行
- `jq`（JSON 处理）
- `ImageMagick`（`convert` 命令，用于生成 .ico 图标）
- Bash ≥ 4.3

## 适用版本

- 飞书版本 ≥ **7.60**（需要 `lark_settings` 文件）
- Linux x86_64

## 注意事项

1. 执行 `apply` 后请**重启飞书客户端**以使配置生效
2. 每次 `apply` 前会自动创建配置备份，可通过 `restore` 恢复
3. 修改桌面图标时，如果已存在 `bytedance-feishu.desktop` 文件，会先备份后再修改
4. **网络运行时**，图标文件从远程服务器下载；如果网络不通，图标替换将被跳过（不影响核心配置）
5. **本地运行时**，确保项目内的 `Icon/` 目录包含三个 PNG 文件
