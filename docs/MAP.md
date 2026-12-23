# SafariBridge 项目地图

[首页](../README.md) · [使用指南](GUIDE.md) · [架构与数据流](ARCHITECTURE.md) · [构建和测试](DEVELOPMENT.md) · [安全边界](../SECURITY.md)

## 数据如何流动

```mermaid
flowchart LR
    C[Chrome] -->|只读书签与历史| B[SafariBridge]
    S[Safari] -->|只读书签与历史| B
    B -->|新增访问| S
    B -->|新增、改名、移动、删除| X[辅助功能操作书签编辑器]
    X --> S
    B -->|其他书签改动| I[用户确认 HTML 导入]
    I --> S
    B <-->|本机文件与回执| H[Native Host]
    H <-->|标准输入输出| E[Chrome 扩展]
    E -->|书签与新增访问| C
    B -->|只读核对| V[汇总报告]
    C <-.->|账户设置| G[Google]
    S <-.->|账户设置| A[iCloud]
```

实线表示本机处理路径，虚线由浏览器自己的账户设置控制。单向模式只允许向箭头指定的浏览器写入。

## 按任务查找

| 要调整的内容 | 实现入口 | 验证入口 |
| --- | --- | --- |
| 菜单、状态、原生设置跳转 | [main.swift](../Mac/main.swift) · [Dashboard.swift](../Mac/Dashboard.swift) | [UI 预览](../Tests/UI/Preview.swift) |
| 拖动授权、自动同步、上传进度 | [PermissionGuide.swift](../Mac/PermissionGuide.swift) · [AutomaticBookmarks.swift](../Mac/AutomaticBookmarks.swift) · [SafariWriter.swift](../Mac/SafariWriter.swift) | [追加测试](../Tests/AutomationTests.swift) · [系统实测](DEVELOPMENT.md#核实云端传播) |
| 单项改名、两阶段移动、删除保护 | [BookmarkChanges.swift](../Mac/BookmarkChanges.swift) · [AutomaticBookmarks.swift](../Mac/AutomaticBookmarks.swift) | [变更与中断测试](../Tests/BookmarkChangeTests.swift) |
| 首次引导、方向切换和历史起点 | [Setup.swift](../Mac/Setup.swift) · [Sync.swift](../Mac/Sync.swift) | [方向测试](../Tests/DirectionTests.swift) |
| 首次备份、恢复与中断续作 | [Migration.swift](../Mac/Migration.swift) · [Support.swift](../Mac/Support.swift) | [迁移用例](../Tests/main.swift) |
| 书签树、层级、同名项、原生导入 | [Bookmarks.swift](../Mac/Bookmarks.swift) · [NativeLayout.swift](../Mac/NativeLayout.swift) · [NativeImport.swift](../Mac/NativeImport.swift) | [导入测试](../Tests/NativeTests.swift) |
| 时间换算、去重、待发队列 | [History.swift](../Mac/History.swift) · [Sync.swift](../Mac/Sync.swift) | [同步测试](../Tests/SyncTests.swift) · [规模测试](../Tests/Scale.swift) |
| Chrome 扩展和工具栏 | [manifest.json](../Extension/manifest.json) · [bridge.js](../Extension/bridge.js) · [popup.html](../Extension/popup.html) · [popup.css](../Extension/popup.css) · [popup.js](../Extension/popup.js) | [扩展用例](../Tests/extension.cjs) |
| 本机通信与绑定 | [Host/main.swift](../Host/main.swift) · [Protocol.swift](../Mac/Protocol.swift) · [Integration.swift](../Mac/Integration.swift) · [Identity.swift](../Mac/Identity.swift) | [Chrome 集成](../Tests/chromium.cjs) · [测试引擎](../Tests/Browser/main.swift) |
| 数据核对与本机 iCloud 缓存 | [Inventory.swift](../Mac/Inventory.swift) · [Verification.swift](../Mac/Verification.swift) · [RecordVerification.swift](../Mac/RecordVerification.swift) | [核对测试](../Tests/VerificationTests.swift) · [日志观察测试](../Tests/cloud_audit.py) |

## 构建与交付

- [工作区](../SafariBridge.code-workspace) 提供构建、检查、界面快照和浏览器测试任务。
- [应用配置](../Mac/Info.plist) 定义系统版本、包标识和应用版本。[构建脚本](../scripts/build-mac.sh) 生成[图标](../scripts/icon.swift)，编译、签名并校验应用和通信程序。
- [通用版 DMG](../scripts/package-dmg.sh) 使用[安装背景](../scripts/dmg/background.swift)和[窗口布局](../scripts/dmg/settings.py)。拖装后首次启动由 [Integration.swift](../Mac/Integration.swift) 准备扩展，[安装用例](../Tests/InstallationTests.swift)核对资源和数据边界。
- [安装脚本](../scripts/install-mac.sh) 安装到应用程序目录，更新登录启动项与扩展副本。[测试数据](../Tests/Fixtures.swift) 和构建目录均不进入安装包。
- 运行数据独立于代码。其位置、敏感程度和恢复办法见[安全与隐私](../SECURITY.md)与[恢复与停用](GUIDE.md#恢复与停用)。
