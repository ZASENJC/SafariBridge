<p align="center">
  <img src="Extension/icon.png" width="80" alt="">
</p>
<h1 align="center">SafariBridge</h1>
<p align="center">在 Safari 和 Chrome 之间同步书签与访问记录。</p>
<p align="center">
  <a href="docs/GUIDE.md">使用指南</a> ·
  <a href="docs/GUIDE.md#云同步设置">云同步</a> ·
  <a href="docs/MAP.md">项目地图</a> ·
  <a href="CHANGELOG.md">更新记录</a>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/active-dark.png">
    <img src="docs/assets/active-light.png" width="440" alt="SafariBridge 菜单栏面板，包含方向选择、同步计数和云设置入口">
  </picture>
</p>

## 选择方向

| 方向 | 书签 | 新增访问 |
| --- | --- | --- |
| Chrome → Safari | 可自动添加新书签，其他改动确认导入 | 保留访问时间 |
| Safari → Chrome | 由 Chrome 扩展更新 | 记录接收时间 |
| 双向 | 跟随改动，两边都改过时由你选择 | 自动同步，过滤重复写入 |

## 开始使用

在装有 Safari 和 Google Chrome 的 Mac 上从源码安装。需要 macOS 14 或更高版本、Xcode 命令行工具和 Apple Development 签名身份。[查看构建说明](docs/DEVELOPMENT.md)

```sh
git clone https://github.com/ZASENJC/SafariBridge.git
cd SafariBridge
./scripts/build-mac.sh
./scripts/install-mac.sh
```

1. 在菜单栏打开 SafariBridge，选择方向。
2. 按引导授权完全磁盘访问。需要写入 Chrome 时，[连接扩展](docs/GUIDE.md#连接-chrome-扩展)。
3. 点「开始同步」。默认保留两边原有历史，书签有差异时先选来源。完成后点「核对数据」。

**想省去每次导入？** 在[首次引导中开启自动添加](docs/GUIDE.md#自动添加书签)。把新网页收藏到 Chrome 已有文件夹末尾，Safari 会自动添加。开启 Safari 的 iCloud 同步后，面板会显示本批新增书签的核实进度。

## 数据留在哪里

同步在本机完成。iCloud 和 Google 按钮直达各自的同步设置。是否同步到其他设备，由你在对应账户中决定。SafariBridge 不读取密码，备份保存在本机。

[核对与恢复](docs/GUIDE.md#核对数据) · [安全与隐私](SECURITY.md) · [参与开发](CONTRIBUTING.md) · [MIT 许可](LICENSE) · [致谢](NOTICE.md)
