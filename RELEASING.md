统一入口脚本发布（支持 `--target mac|ios|both` 与 `--beta`）：

```bash
# 正式发布（仅限 main 分支）
bash scripts/release.sh --target mac
bash scripts/release.sh --target ios
bash scripts/release.sh --target both

# Beta 发布（允许在功能/beta 分支执行）
bash scripts/release.sh --target mac --beta
bash scripts/release.sh --target ios --beta
bash scripts/release.sh --target both --beta
```

- macOS 正式版会发布到 GitHub Release、更新 `gh-pages` 的 `appcast.xml`（stable 通道）并更新 Homebrew tap；`--beta` 发布为 GitHub Pre-release、仅更新 `appcast.xml` 的 `beta` 通道，不更新 Homebrew tap。
- iOS 正式版会提交到外部测试组并发起 Beta App Review；`--beta` 仅上传供内部测试组（「开发者」）自动分发。
- 脚本打开 CloudKit Console 并暂停时：在 `iCloud.dev.qyang.Rede` → Development → Deploy Schema Changes… 部署，回到终端选 Re-check；待部署项里有不想要的字段就选 Abort。
- 发布日志按 [COMMIT.md](COMMIT.md) 约定从提交记录自动抽取。
