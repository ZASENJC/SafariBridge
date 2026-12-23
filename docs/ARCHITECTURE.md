# 架构与数据流

[项目地图](MAP.md) · [开发验证](DEVELOPMENT.md) · [使用指南](GUIDE.md)

## 进程职责

菜单栏应用接收操作，在串行工作队列调用 `SyncEngine.tick`，将状态摘要交给 SwiftUI 展示。它负责读取浏览器数据、保存进度、备份、生成导入文件和写入 Safari 访问记录。Safari 的书签由原生编辑器或导入器写入。

Chrome 启动随应用签名的 `SafariBridgeHost`。它只处理固定扩展来源的长度前缀消息，在标准输入输出与本机目录 `Channel/` 之间转交请求和回执。扩展负责调用 Chrome 的书签和历史 API。应用只读 Chrome 文件。

## 从启动到同步

```mermaid
stateDiagram-v2
    [*] --> Setup
    Setup --> Active: 已备份且书签一致
    Setup --> Review: 两份书签不同
    Active --> Review: 两边都修改或大量删除
    Review --> Import: 保留 Chrome
    Review --> Receipt: 保留 Safari
    Active --> Import: Chrome 修改书签
    Active --> Receipt: Safari 修改书签
    Import --> Active: Safari 树回读一致
    Receipt --> Active: 扩展回执通过
    Active --> Paused: 暂停
    Paused --> Active: 继续
    Active --> Restored: 恢复首次备份
    Restored --> [*]
```

图中分支以双向模式为例。单向模式在界面、引擎与本机通信程序分别检查允许的写入方向。

### 首次设置与恢复

默认先保存 Safari 原始文件、SQLite 一致性副本和 Chrome 来源快照，再记录两库的最后一行。启用前的访问留在原处。只有明确请求替换时才走首次迁移。若发现中断日志，先恢复迁移状态。已安装标记与进度不一致时停止，避免误触发首次覆盖。

### 书签

比较时保留路径、顺序、重复项、标题和完整网址。来源选择绑定确认时两侧的书签摘要。任一方随后发生修改，旧选择即失效。来源为空、目标端单独更改或大量删除时要求人工检查。

- **写入 Safari**　`NativePlan` 备份本批次并生成备用 HTML。等待期间禁止向 Chrome 回写书签。自动操作要求 Safari 仍匹配共同基线且只有 Chrome 改动。1.4 的旧批次只允许原有追加逻辑。明确选择来源的冲突处理和手动导入保持手动模式。
- **识别操作**　`BookmarkAppend` 检查同一目录末尾的追加。`BookmarkChange` 比对目录、位置、标题和唯一网址，重建预期树。仅当一个操作能解释整棵树的变化时才派发。文件夹变动、多个候选项和移动设备目录变更均不执行。
- **原生编辑**　`SafariWriter` 在独立 Safari 窗口定位书签与父文件夹，验证层级、兄弟项数量、标题和网址。改名使用标题字段的 `AXValue` 和 `AXConfirm`，删除使用唯一选中行及「编辑 → 删除」。执行前重读两端、方向、暂停和批次，并保存派发记录。失去焦点会停止操作。
- **两阶段移动**　先粘贴副本并记录 `copyOnly`。下一次读取到的整个中间树必须与计划一致，并且保有源 UUID 和一个不同的新 UUID，才能派发删除。重启后只允许推进已经核实的步骤。结果未确认时不会重复执行同一步。移动生成新的 Safari 记录，原添加时间可能变化。
- **核对与推进**　Safari 完整树匹配目标后才更新基线。若此时 Chrome 又有可单独识别的改动，先确认上批，再处理下一批。新增和移动目标排除旧服务器 ID、重复 ID 和过早的版本。改名要求同一记录 ID、版本变更和本批时间戳。删除只显示本机结果，云端删除另查系统日志。其他设备下载情况需要独立核实。
- **写入 Chrome**　比较绑定实例与当前树摘要。扩展依次创建、更新、移动和移除节点，回读目标树，返回摘要。引擎收到匹配回执后推进基线。

### 访问记录

Chrome 微秒时间换算到 Safari 使用的时间基准。写入 Safari 时使用 SQLite 事务，检查网址和时间是否重复。反向只选成功加载且在启用时间内的网页，发送前复查行号与指纹。Chrome 的 `history.addUrl` 记录接收时间，回执中的时间和网址摘要用于过滤写回。方向切换会更新对应进度和生效时间。未确认的写入会阻止切换。

### 核对

`compareStores` 分别核对书签树和访问记录，区分时间一致、同址异时和未配对访问，检查前后快照是否稳定。CloudKit 记录只从 Safari 本机缓存解码。远端版本数、实际上传回执和其他设备可见性属于三个不同的验证步骤。

## 持久化

所有路径相对 `~/Library/Application Support/SafariBridge/`。

| 位置 | 用途 |
| --- | --- |
| `Original/`、`Snapshots/` | 首次档案、按批次备份与核验信息 |
| `state.json`、`installed.json` | 方向、进度、扩展绑定、首次完成标记 |
| `migration.json` | 迁移中断恢复 |
| `NativeImport/`、`native-import.json` | 原生导入文件与待核对的批次 |
| `automatic-bookmarks.json`、`manual-bookmarks` | 最近一次派发记录与停用自动添加的标记 |
| `Channel/` | 扩展实例、心跳、命令和回执 |
| `status.json`、`verification.json`、`native-report.json` | 运行状态、只读核对与原生导入报告 |

不要提交这些文件。修改数据结构时，必须覆盖旧版读取、缺失字段和中断恢复测试。
