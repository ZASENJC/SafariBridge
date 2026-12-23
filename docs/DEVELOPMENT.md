# 开发与验证

[项目地图](MAP.md) · [架构](ARCHITECTURE.md) · [贡献指南](../CONTRIBUTING.md)

## 环境

- Mac、Safari、Google Chrome、带 macOS SDK 的 Xcode 命令行工具。构建脚本使用本机架构，最低部署版本取自 [Info.plist](../Mac/Info.plist)。系统版本达标仍需通过浏览器数据结构检查。
- 正式安装需要可用的 Apple Development 签名身份和对 `/Applications` 的写入权限。多个身份时用 `SIGN_IDENTITY` 指定。开发签名只用于本机构建，未做公开分发公证。
- 测试需要 Node.js、npm 和 Python 3。本次验证使用 Swift 6.4.2、Node.js 26 和 Python 3.14。日常运行无需这些工具。

在仓库根目录执行脚本，或打开 [SafariBridge.code-workspace](../SafariBridge.code-workspace) 运行对应任务。构建和测试均不会自动安装。

## 验证顺序

| 命令 | 覆盖范围 |
| --- | --- |
| `./scripts/test-mac.sh` | 在临时目录运行迁移、恢复、导入、方向和扩展逻辑用例 |
| `./scripts/check.sh` | 脚本语法、Swift 类型检查、上述用例、12 万条访问与 2,500 条书签、云日志过滤 |
| `./scripts/test-ui.sh` | 单独的预览应用，生成 8 种状态的浅色和深色快照并检查尺寸 |
| `./scripts/test-browser.sh` | 临时 Chrome 个人资料、真实扩展与本机通信程序、三种方向、暂停、重连及设置跳转 |
| `./scripts/build-mac.sh` | 编译签名并验证 `.build/SafariBridge.app` |

浏览器测试首次运行会在 `.build/e2e/` 安装 Playwright 和测试版 Chromium，需要网络与图形会话。预览文件在 `.build/screens/`。界面测试应检查文字截断、警告操作可见性和深浅色对比。测试不依赖真实浏览器资料。

### 手工验收

用隔离账户和虚构网址测试实际系统弹窗。自动化测试核对生成的 HTML 后，在临时 Safari 文件中模拟原生导入结果。系统验证和跨设备到达需另外确认。

1. 从空状态走完引导，确认默认不替换旧访问。对不同的两份书签，应先出现选择提示。
2. 在单向模式分别修改来源和目标。来源按方向传播，目标独立修改时应停止覆盖。重新开启一个方向后检查停用期间的访问未被补发。
3. 双向模式分开操作两个浏览器，检查书签顺序、重复网址、访问去重和断线重连。原生导入未完成时检查不存在回写 Chrome 的书签命令。
4. 打开 iCloud 和 Google 入口，核对目标设置页。只读核对后检查报告中没有原始网址和标题。
5. 在测试账户验证中断恢复与首次备份还原。不要用日常浏览器资料运行破坏性用例。

## 更新本机安装

先完成待处理的导入、写入或恢复。已安装用户沿用之前的签名身份。

```sh
./scripts/build-mac.sh
codesign --verify --deep --strict .build/SafariBridge.app
./scripts/install-mac.sh
launchctl print "gui/$(id -u)/local.stu.SafariBridge" | grep 'state ='
```

常规安装保留原始备份、方向和访问进度。安装程序更新应用、扩展副本和登录启动项。用 Chrome 扩展管理页重新加载 SafariBridge，点面板的「核对数据」。不要同时运行旧版同步程序。

> [!CAUTION]
> 安装参数 `--first-import` 是全新安装时请求用 Chrome 替换 Safari 原有历史的旧入口。普通安装、升级、重试和测试都无需使用。

## 核实云端传播

先在面板核对本机树和 Safari 缓存的[服务器版本标记](https://developer.apple.com/documentation/cloudkit/ckrecord/recordchangetag)。如需检查一次原生书签导入，提前开始观察，按 Control-C 可提前结束。

```sh
python3 scripts/cloud-observe.py --duration 300
```

工具只汇总书签同步时间、操作类型、数量和结果。也可传 `--start "YYYY-MM-DD HH:MM:SS"` 查询本机已有日志。核对同一次操作的写入成功、同步结果和待处理数量。只读拉取、准备写入或其他容器的成功事件无法证明这一批已上传。日志可能被系统清理，缺失时标为未验证。最后在另一台设备核对实际目录和条目。
