<div align="center">

<img src=".asserts/icon.png" width="64" alt="Rede">

# Rede

一款好看、轻量的 iOS / iPadOS / macOS 电子书阅读器。

专为中文阅读设计，通过 iCloud 同步，支持 AI 功能。

[![Release](https://img.shields.io/github/v/release/qyangcv/Rede?label=Release)](https://github.com/qyangcv/Rede/releases/latest)
![macOS](https://img.shields.io/badge/macOS-26.0+-000?logo=apple&logoColor=white)
![iOS](https://img.shields.io/badge/iOS-26.0+-000?logo=apple&logoColor=white)
[![License: MITNC-1.0](https://img.shields.io/badge/License-MITNC--1.0-red)](LICENSE)
![AI: Assisted](https://img.shields.io/badge/AI-Assisted-0969da)

<!-- ![Supported Formats](https://img.shields.io/badge/Supported_Formats-EPUB%20%7C%20AZW3%20%7C%20MOBI%20%7C%20TXT-4c566a) -->

</div>

## 预览

![Rede 截图](.asserts/promo.png)
![Rede 截图](.asserts/chat-with-ai.png)

[查看更多预览图片](PREVIEW.md)

## 设计理念

开源、完全免费、本地化、轻量、UI 美观。

Rede 遵循 **简约** 的核心设计理念，每一处设计都由开发者（也是一个资深的阅读爱好者）研究、打磨而成。

相比于 **高度可定制** 的其他主流阅读器，Rede 提供精心预设的可选配置（三方字体、背景色、纸质模式）、必要的调节参数（分栏数、字号字重、行段间距）以及可一键启用的高级功能（iCloud 同步、AI），最大程度地避免繁琐的 **阅读配置操作** 影响 **阅读体验** 本身。

## 功能

- 书籍管理：导入和导出书籍（支持 `.epub`, `.azw3` ,`.mobi`, `.txt`）、批量管理书籍、查看书籍元信息
- 阅读样式：切换字体、调节行距/段距/页边距、切换单栏/双栏、深色模式/浅色模式、进度条
- 内容标注：搜索、书签、高亮、笔记功能
- AI：配置 API KEY 然后在阅读时使用 AI

## 安装 Rede

### macOS

> 需要 macOS 版本 >= 26.0

通过 Homebrew 安装（推荐）：

```bash
brew install --cask qyangcv/tap/rede
```

或手动安装：从 [Releases](https://github.com/qyangcv/Rede/releases/latest) 下载最新的 `Rede.dmg`

### iOS / iPadOS
> 需要 iOS / iPadOS 版本 >= 26.0

1. 在 App Store 安装 [TestFlight](https://apps.apple.com/app/testflight/id899247664)。
2. 通过 [TestFlight 链接](https://testflight.apple.com/join/UvDG6ykV) 安装 Rede 测试版。

## 卸载 Rede

仅卸载应用，保留本地数据：

```bash
brew uninstall --cask rede
```

卸载应用，并清除本机所有数据和缓存：

```
brew uninstall --zap --cask rede
```

## 数据与隐私

Rede 的云同步功能不会收集您的任何信息，包括：

- 无账号体系，书籍、分类、阅读进度和标注信息仅保存在设备本地与个人 iCloud 私有数据库
- 不包含任何数据统计、行为分析或遥测上报，不收集任何个人信息

## 已知局限

- 不支持 PDF、 DRM 加密书籍、固定版式书籍、漫画或画册
- 有限的繁体中文支持，不支持竖排文字，不支持竖向滚动翻页
- 不支持自定义书源、WebDAV、OPDS 和 Calibre
- 导入书籍时，Rede 会将 EPUB、AZW3、MOBI、TXT 统一转化为 EPUB 格式，导出书籍也统一为 EPUB 格式

## 开发记录

- [x] 支持 iPadOS (2026.12.22)
- [x] 支持 AI 功能（2026.12.13），[查看效果图](.asserts/ai-feature.png)。
- [x] 支持繁体中文转简体中文（2026.12.01），[查看效果图](.asserts/t2s.png)。
- [x] 支持 AZW3 / MOBI / TXT 格式（2026.11.28）

## 反馈与建议

Rede 在持续开发和完善中，如果您在使用过程中遇到问题，或是有任何想法和建议，欢迎通过 [GitHub Issues](https://github.com/qyangcv/Rede/issues) 反馈。

## 致谢

- [ReadiumCSS](https://github.com/readium/css)
- [ZIPFoundation](https://github.com/weichsel/ZIPFoundation)
- [Kanna](https://github.com/tid-kijyun/Kanna)
- [Sparkle](https://github.com/sparkle-project/Sparkle)
- [libmobi](https://github.com/bfabiszewski/libmobi)
- [uchardet](https://www.freedesktop.org/wiki/Software/uchardet/)
- [Legado](https://github.com/LegadoTeam/legado)
- [OpenCC](https://github.com/BYVoid/OpenCC)
- [Swift Async Algorithms](https://github.com/apple/swift-async-algorithms)
- [Textual](https://github.com/gonzalezreal/textual)

## 许可证

Rede 采用 [MIT + NO CLAUDE License (MITNC-1.0)](LICENSE)。
