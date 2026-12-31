# 开发指引

## 克隆仓库

```bash
git clone https://github.com/qyangcv/Rede.git
```

## 环境准备

### 1. 基础依赖

需要 macOS 26.0+，Xcode 26+

### 2. CLI 依赖

```bash
brew install just fzf xcbeautify micro

# 为当前仓库配置 Git 编辑器（可选）
git config core.editor "micro -softwrap true"
```

- 仅在执行发布脚本时额外需要 `gum`（`brew install gum`）。

### 3. 签名、CloudKit

仓库默认采用无账号本地签名（`Config/Base.xcconfig`），无需 Apple Developer 账号即可构建和运行 Rede（默认关闭 iCloud 同步，所有本地功能均可用）。

如需调试**物理真机**或 **iCloud 同步功能**，需要创建本地配置：

```bash
cp Config/Local.xcconfig.example Config/Local.xcconfig
```

并将 `DEVELOPMENT_TEAM` 改为自己的 Team ID；如需使用自己的 CloudKit 容器，请修改 Bundle ID 与 `.entitlements` 中的 `iCloud.*` 标识。真机调试需先连接设备并开启开发者模式。

首次构建会自动解析远程 Swift Package 依赖。

## 快速开始

```bash
just target select             # 选择构建目标（Tab 多选，Enter 确认）
just                           # 编译并运行当前目标（等价于 just run）
```

## 基础命令

```bash
just target select             # 选择目标（Tab 多选，Enter 确认）
just target                    # 查看当前选中的目标

just                           # 编译并运行当前目标（等价于 just run）
just run --logs                # 单目标前台运行并实时输出 Rede 日志
just run --logs --filter Sync  # 按分类或关键词过滤日志
just run --logs --all          # 包含系统框架日志
just run --pick                # 临时选择目标运行一次
just run --config Release      # 指定构建配置（默认 Debug）

just build                     # 仅编译当前目标，不启动
just build --pick              # 临时选择目标仅编译
just build --config Release    # 指定配置仅编译
```

## 设置构建目标

- 选中状态保存在 `build/.dev-targets`；选中多台设备时 `just run` / `just build` 会并行执行。
- `DerivedData` 按设备 ID 隔离在 `build/DerivedData/<dest-id>`，支持 Mac、iPhone/iPad 真机与模拟器任意组合并行调试。

## EPUB Editor

`EditorWeb/` 的构建产物已随仓库提交，修改 `EditorWeb/src` 时需要 Node.js 重新构建：

```bash
cd EditorWeb
npm ci
npm run build                  # 打包前端资源
npm run typecheck              # TypeScript 类型检查
```

## 测试与发布

```bash
just test                                  # 运行全部测试
just test --platform mac --type ui         # 透传参数给 scripts/test.sh

just release                               # 交互式选择发布目标
just release --target mac --beta           # 透传参数给 scripts/release.sh
```

发布流程细节见 [RELEASING.md](RELEASING.md)。

## 清理与帮助

```bash
just clean                     # 清理 build/DerivedData 缓存
just --list                    # 列出所有可用命令
```
