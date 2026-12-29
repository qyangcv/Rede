# Commit Message 约定

提交信息约定格式为 `<type>(<platform>): <提交信息>`

## type

| type | 有序日志 |
| :--- | :--- |
| `feat` | 新增功能 |
| `improve` | 体验优化 |
| `fix` | 问题修复 |
| `chore` | 其他变更 |
| `clean` | 不进入发布日志 |
| `docs` | 不进入发布日志 |

## platform

- `(mac)`：仅影响 macOS
- `(ios)`：仅影响移动端（包含 iOS 和 iPadOS）
- 省略：跨平台或平台无关

## 各目标抽取范围

| `--target` | 收录的 Platform | 排除目录 |
| :--- | :--- | :--- |
| `mac` | 省略、`(mac)` | `Rede/Mobile`、`Rede/iOS`、`Rede/iPadOS` |
| `ios` | 省略、`(ios)` | `Rede/macOS` |
