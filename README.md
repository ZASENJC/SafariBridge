<p align="center">
  <img src="Extension/icon.png" width="72" alt="">
</p>
<h1 align="center">SafariBridge</h1>
<p align="center">
  在 Mac 上同步 Safari 与 Chrome 的书签和新增浏览记录。<br>
  常驻菜单栏，支持单向和双向同步。
</p>
<p align="center">
  <a href="https://github.com/ZASENJC/SafariBridge/releases/download/v1.5.0/SafariBridge-1.5-universal.dmg"><img src="docs/assets/download.svg" width="292" alt="下载 SafariBridge 1.5 通用版 DMG"></a>
  <br>
  <sub>macOS 14+ · Apple 芯片与 Intel · 未经 Apple 公证 · <a href="https://github.com/ZASENJC/SafariBridge/releases/tag/v1.5.0">版本说明与校验值</a></sub>
</p>
<p align="center">
  <a href="#开始使用">安装与设置</a> ·
  <a href="docs/GUIDE.md">使用指南</a> ·
  <a href="docs/GUIDE.md#云同步设置">跨设备同步</a> ·
  <a href="CHANGELOG.md">更新记录</a>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/active-dark.png">
    <img src="docs/assets/active-light.png" width="370" alt="菜单栏面板，选中双向同步，可切换为到 Chrome 或到 Safari">
  </picture>
  &nbsp;
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/audit-dark.png">
    <img src="docs/assets/audit-light.png" width="328" alt="数据核对示例，两边各有 320 枚书签和 12 个文件夹，另有 1 次未配对访问">
  </picture>
</p>
<p align="center"><sub>点菜单栏的双箭头选择同步方向，再点「核对数据」查看书签是否一致、还有多少次访问未配对。</sub></p>

## 同步哪些内容

- **书签**　Chrome 的书签栏对应 Safari 的「个人收藏」。开启[辅助功能](docs/GUIDE.md#自动同步书签)后，Safari 可自动接收新书签，也能同步单枚书签的改名、移动和删除。冲突或复杂的批量改动会留待你确认。
- **浏览记录**　默认保留两边已有的历史，只同步今后的访问。写入 Safari 时保留原访问时间，写入 Chrome 时记录接收时间。
- **跨设备**　面板中的 iCloud 和 Google 按钮直达各自的同步设置。要在 iPhone 上看到书签，请在 Mac 和 iPhone 上使用同一 Apple 账户并开启 Safari 的 iCloud 同步。

## 开始使用

1. [下载 DMG](https://github.com/ZASENJC/SafariBridge/releases/download/v1.5.0/SafariBridge-1.5-universal.dmg)，双击打开，将 **SafariBridge** 拖入「应用程序」。
2. 从「应用程序」打开 SafariBridge，选择同步方向，按引导开启「完全磁盘访问权限」。
3. 自动更新 Safari 书签需开启辅助功能，写入 Chrome 需[连接扩展](docs/GUIDE.md#连接-chrome-扩展)。确认设置后点「开始同步」。

首次打开若提示无法验证开发者，请先[核对下载文件](https://github.com/ZASENJC/SafariBridge/releases/tag/v1.5.0)，确认可信后按 [Apple 指引](https://support.apple.com/zh-cn/102445)操作。也可[从源码构建](docs/DEVELOPMENT.md#从源码安装)。

<details>
<summary>图解 · 如何开启辅助功能</summary>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/accessibility-dark.png">
    <img src="docs/assets/accessibility-light.png" width="334" alt="授权引导，左侧的 SafariBridge 应用图标可以拖入系统设置的权限列表">
  </picture>
</p>

在引导中点「去开启」，进入系统设置的「设备控制和数据访问」或「辅助功能」。如果列表中没有 SafariBridge，先把引导左侧的应用图标拖进去。打开应用右侧的开关，按系统提示完成验证。

</details>

**隐私与备份**　SafariBridge 在本机处理数据，备份保存在 Mac 上，不读取或同步密码。开启浏览器的云同步后，书签删除也会同步到其他设备。

[恢复备份](docs/GUIDE.md#恢复与停用) · [安全与隐私](SECURITY.md) · [项目地图](docs/MAP.md) · [参与开发](CONTRIBUTING.md) · [MIT 许可](LICENSE) · [致谢](NOTICE.md)
