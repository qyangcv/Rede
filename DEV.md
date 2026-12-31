# 开发命令

使用 `just` 作为统一命令入口（定义见 [justfile](justfile)）。

## 环境准备

```bash
brew install just fzf xcbeautify micro

# 配置 Git 编辑器
git config core.editor "micro -softwrap true"
```

## 基础命令

```bash
just target select             # fzf 选择目标（Tab 多选，Enter 确认）
just target                    # 查看当前选中的目标

just                           # 编译并运行当前目标（等价于 just run）
just run --logs                # 单目标前台运行并实时输出日志
just run --pick                # 临时选择目标运行一次
just run --config Release      # 指定构建配置（默认 Debug）

just build                     # 仅编译当前目标，不启动
just build --pick              # 临时选择目标仅编译
just build --config Release    # 指定配置仅编译
```

## 设置构建目标

- 选中状态保存在 `build/.dev-targets`；选中多台设备时 `just run` / `just build` 会并行执行。
- `DerivedData` 按设备 ID 隔离在 `build/DerivedData/<dest-id>`，支持 Mac、iPhone/iPad 真机与模拟器任意组合并行调试。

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
