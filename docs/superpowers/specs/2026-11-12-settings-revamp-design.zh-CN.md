# 设置页改版设计（2026-11-12）

状态：设计稿，未实施。基线：`main` @ `98f799e` 加少量未提交的 UI 修改。

本文只基于读代码写成，没有构建或运行 App。凡是涉及 Mac Catalyst 实际渲染效果的结论，都是"代码 + 平台知识"的推断，实施前需要在 Mac 上亲眼确认（见 §2 和 §7）。

路径如无说明，均相对于 `ios/RinaBoard/`。行号已对照当前工作区核对；与原始审计不一致的地方见附录 A。

## 0. 前提：多板采用"同步"模型，不设主板

所有者的要求：**使用同步系统，而不是主板系统；不需要指定一块主板，只是让全部选中的板子同步。**

这条要求优先于本文其余任何内容。它对设置页的直接影响：

- 界面上不再出现"主控 / 主板"概念。今天成员列表里有"主控"徽标（`Features/Groups/GroupMemberStatusList.swift:67`、`:73`），改版后删除。
- 控制对象为多板组时，"当前璃奈板"不再悄悄指向某一块"主板"。凡是只能对单块板做的页面（面板信息、Wi-Fi、维护、调试），都要明确写出作用的是哪一块，并提供板子选择器；凡是可同步的操作（亮度、颜色、表情、间隔），写明"同步到 N 块"。
- 多板组编辑页不增加"设为主板"之类的入口；成员只有顺序（拼接槽位）和在线状态。
- 断开任意一块板子，不应导致"当前板"被切换到另一块（今天断开主控会触发提升并切换活动板）。

底层扇出逻辑（今天是"主板 + 从板"的 `primaryID` 结构）如何改成对等同步，属于多板逻辑的另一份设计，不在本文范围；本文只保证设置页的信息架构和文案不依赖"主板"。相关缺陷清单见审计材料 `multiboard-review/`（38 条已确认缺陷，其中多条正是"没有主板时控制失效"一类）。

## 1. 现状与问题

### 1.1 入口与布局

- 设置是第五个标签页。标签文字是"设定"（`App/RootTabView.swift:294`），导航标题却是"设置"（`Features/Settings/SettingsView.swift:170`）。
- 宽度低于 800 pt（`Features/Settings/SettingsCategory.swift:109` 的 `enterSplitWidth`）或紧凑尺寸类：一个 `Form` 分类列表，点击后入栈（`SettingsView.swift:141-184`）。
- 800 pt 及以上（Mac 窗口需至少 1024 pt，`Features/Shared/Components/MacWindowLayout.swift:9`）：左右等宽两栏，左分类、右页面（`SettingsView.swift:84-127`；`SettingsColumnPlacement` 在 `Features/Shared/Components/DuoBoardWorkspace.swift:193`）。
- Catalyst 构建是 iPad 习惯用法并缩放（App 目标 `TARGETED_DEVICE_FAMILY = "1,2"`）。全工程没有 `.commands`，也没有 `Settings` 场景，所以 Mac 上没有 ⌘, 也没有菜单栏入口。

### 1.2 分类清单

定义在 `Features/Settings/SettingsCategory.swift:6-56`，分组在 `:73-85`。

| 分组 | 分类 | 作用范围 | 内容 |
|---|---|---|---|
| （无标题） | 面板控制中心 | 活动板或组 | 仅 iOS 17–25 单栏出现。状态、控制对象菜单、组控制、亮度、切换表情、间隔、颜色。 |
| 璃奈板 | 连接 | 全部板子 | "当前璃奈板"卡片（状态、重试/停止重试、连接方式、Wi-Fi 与热点链接、断开、添加璃奈板…）和带 ⋯ 菜单的板子列表（`Features/Connection/ConnectionView.swift`）。 |
| 璃奈板 | 添加璃奈板 | 全部板子 | 蓝牙扫描与筛选、家庭 Wi-Fi、热点直连（`Features/Connection/AddBoardView.swift`）。 |
| 璃奈板 | 多板组 | App 级 | 组列表与编辑页（`Features/Groups/`）。 |
| 当前璃奈板 | 面板 | 活动板 | 名称、设备/固件/构建/协议/RSSI/刷新时间、维护（`Features/Settings/BoardSettingsView.swift`）。 |
| 当前璃奈板 | Wi-Fi 与热点 | 活动板 | 模式与状态、加入家庭 Wi-Fi、热点名称密码、热点 IP（`Features/Connection/BoardNetworkSettingsView.swift`）。 |
| （无标题） | 应用 | App 级 | 四个开关和语言选择挤在一个 Section（`Features/Settings/ApplicationSettingsView.swift:14-27`）。 |
| （无标题） | 调试 | 活动板 + 部分 App 工具 | 五段分段控件：概览 / 日志 / 测试 / 原始数据 / 终端（`Features/Debug/DebugView.swift:57-63`）。 |
| （无标题） | 关于 | App 级 | 版本、链接、致谢。 |

### 1.3 问题

**重复入口**

- "添加璃奈板"和"Wi-Fi 与热点"既是侧栏分类，又是"连接"页里的按钮（`ConnectionView.swift:158`、`:167`），反向链接在 `BoardNetworkSettingsView.swift:275`。
- 重启和清空表情在"面板"（`BoardSettingsView.swift:76-85`）出现一次，在"调试 › 测试 › 危险操作"（`DebugView.swift:327-333`）又出现一次。
- 重试 / 停止重试出现在三处：连接卡片（`ConnectionView.swift:119-142`）、行 ⋯ 菜单（`:317-336`）、控制中心状态区。
- 设备和固件信息在"面板"、"调试 › 概览"、Wi-Fi 状态三处重复。

**作用范围不清**

- "当前璃奈板"既是侧栏分组标题，又是"连接"页内的 Section 标题（`ConnectionView.swift:170`）。
- "面板"和"调试"从不写明作用于哪块板；只有 Wi-Fi 页写了（`BoardNetworkSettingsView.swift:92`）。
- 控制对象是组时，"当前璃奈板"仍指活动会话，界面没有任何提示。按 §0 的同步模型，这一点必须修。
- "调试"把板子工具和纯 App 工具（启动动画，`DebugView.swift:308-323`）混在一起。

**顺序**：添加板子是"连接"的同级项而不是它的一个动作；应用 / 调试 / 关于没有分组标题，另两组有。

**嵌套过深**：调试的每个工作区是一个巨大的 `Section`，全文件共 11 个 `DisclosureGroup`。

**行样式不一致**

- 普通 `Button` 行与 `HStack` 里成对的 `.buttonStyle(.pill)` 并存（`DebugView.swift:176`、`:258`、`:368`、`:393`、`:426`；`Features/Debug/DebugSerialMonitor.swift:82`、`:143`）。
- 只有"应用"和"维护"的行带图标。
- 占位符有"—"、"未知"、"无"三种。
- `LabeledContent(value:)` 与手写 `.foregroundStyle(.secondary)` 并存。
- 三种确认方式：`confirmationDialog`、输入 CLEAR 的 alert、终端里的开关。
- 用词不统一：面板 / 璃奈板 / 板子。

**Mac 上的别扭之处**

- 八行分类占了半个窗口。
- 选中态是手写的 `Button` + `listRowBackground`（`SettingsView.swift:228-240`），不是 `List(selection:)`，所以没有方向键导航，也没有原生高亮。
- 右侧详情页没有标题（导航栏被隐藏，`hidesBar: true`，`SettingsView.swift:110-111`）。

## 2. "用小标题分隔"的问题定位与原生做法

所有者描述的现象是：菜单里有一个"点不了的项"，实际想要的是用小标题把两部分隔开。代码里有四类候选，按可能性排序。

### 2.1 候选一（最可能）：控制对象菜单

- 位置：`Features/ControlCenter/BoardControlCenterView.swift:490` 的 `Menu {}`，其中 `:494` `Section("单板")`、`:518` `Section("多板组")`。`:485` 的注释自己就说是 "two titled sections"，正好对应"两部分"。
- 出现位置：iOS 17–25 在 设置 › 面板控制中心；Mac 在预览栏。
- 渲染差异：
  - iPhone / iPad：`Section` 标题画成小号灰色说明文字，这就是系统原生的"小标题"，没有问题。
  - Mac Catalyst：`Menu` 被桥接成 AppKit 菜单，分组标题很可能显示为**正常字号的灰色禁用菜单项**，看起来就是"一个点不了的选项"。这与所有者的描述吻合，但我没有在 Mac 上运行确认。
  - 同一个桥接还可能丢掉副标题（"已连接"、"N 块 · 拼接 · x/y 在线"）。
- 推荐写法：iPhone / iPad 保留 `Menu` + `Section`；Catalyst 上（或为了外观统一在所有平台上）改用 popover 里的 `List`，用真正的 `Section` 标题。

```swift
// 控制对象：动态对象的选择用 popover 列表，不用 Menu。
Button { isPickingTarget = true } label: { controlTargetMenuLabel }
    .popover(isPresented: $isPickingTarget) {
        List {
            Section("单板") {
                ForEach(controlTargetBoardRows) { row in
                    TargetRow(title: row.preferredBoard.name,
                              subtitle: row.isConnected ? "已连接" : "未连接",
                              isSelected: target == .board(row.id)) { pick(.board(row.id)) }
                }
            }
            if !groupStore.groups.isEmpty {
                Section("多板组") {
                    ForEach(groupStore.groups) { group in
                        // 同步模型：副标题只写块数、模式、在线数，不标主板。
                        TargetRow(title: group.name,
                                  subtitle: "\(group.members.count) 块 · 同步 · \(online(group))/\(group.members.count) 在线",
                                  isSelected: target == .group(group.id)) { pick(.group(group.id)) }
                    }
                }
            }
            Section {
                Button("新建多板组…", systemImage: "plus") { createGroup() }
                Button("管理多板组…", systemImage: "list.bullet") { manageGroups() }
            }
        }
        .listStyle(.insetGrouped)
        .frame(minWidth: 300, minHeight: 320)
        .presentationCompactAdaptation(.popover)
    }
```

`TargetRow` 是一个带勾选标记的普通行（标题、副标题、`Image(systemName: "checkmark")`），并加 `.accessibilityAddTraits(isSelected ? .isSelected : [])`，保留现有的 `controlCenter.controlTargetSelector` 标识。

### 2.2 候选二：设置分类列表的分组标题

- 位置：标题"璃奈板" / "当前璃奈板"定义在 `SettingsCategory.swift:79-85`，渲染在 `SettingsView.swift:214-220`。
- 代码里把这个列表叫"菜单"（`usesDuoMenuRouting`、`settings.returnToMenu`），所有者也可能这样叫。
- 它们是真正的 `Section` 标题而不是行。如果所有者指的是这里，问题在样式：标题夹在自定义背景的按钮行之间，外加 12 pt 边距和紧凑间距，看起来像一行灰掉的条目。
- 推荐写法：分栏布局下换成侧栏样式的原生选择列表，第三组补上标题"应用"。

```swift
List(selection: $workspace.selection) {
    ForEach(SettingsCategorySection.allCases, id: \.self) { section in
        Section(section.title) {
            ForEach(categories.filter { $0.section == section }) { category in
                Label(category.title, systemImage: category.systemImage)
                    .badge(value(for: category).map(Text.init))
                    .tag(category)
                    .accessibilityIdentifier("settings.category.\(category.rawValue)")
            }
        }
    }
}
.listStyle(.sidebar)
```

### 2.3 候选三：菜单里确实点不了、但不是分隔符的项

- 位置：`ConnectionView.swift:335`，⋯ `Menu` 里的 `Text("自动重试已停止")`。它是一条状态文字，被画成禁用菜单项。
- 推荐写法：从菜单里删掉，把状态放到该行的副标题上；菜单只留动作。

```swift
// 行副标题
Text(session.connection.isAutomaticReconnectEnabled ? stateText : "自动重试已停止")
    .font(.footnote).foregroundStyle(.secondary)
```

### 2.4 候选四：只有分隔线、没有标题

- `ConnectionView.swift:343`
- `Features/ControlCenter/BoardControlCenterAccessory.swift:488`
- `Features/PresetLive/PresetLiveView.swift:190`（在 `.menu` 样式的 Picker 里）
- `Features/Faces/FaceLibraryView.swift:351`

这些用法正常，不需要改。

### 2.5 原生构件对照

| 构件 | iOS 17 / 18 / 26 | Mac Catalyst | 用途 |
|---|---|---|---|
| `Menu { Section("标题") { … } }` | 分组上方的小号次要说明文字，即原生小标题 | 桥接为 AppKit 菜单，推断显示为禁用项 | iOS 保留 |
| `NSMenuItem.sectionHeader(title:)`（macOS 14+） | 不适用 | 仅 AppKit；Catalyst 代码不经 AppKit 桥接包无法构造 `NSMenuItem` | 不实际 |
| `Menu` 里带标签的 inline `Picker` | iOS 26 上标题丢失（见 `BoardControlCenterView.swift:491-493` 注释） | 同样走 AppKit 桥接 | 避免 |
| `Menu` 里的 `ControlGroup` | 一排紧凑图标按钮 | 被压平 | 不是标题 |
| `List`/`Form` 的 `Section { } header: { Text }` | 小号次要标题（iOS 18 及以前默认大写，可用 `.textCase(nil)`） | 相同，按比例缩放 | 列表里正确的小标题 |
| `.headerProminence(.increased)` | 大号粗体标题 | 相同 | 太大，不是小标题 |
| `.listSectionSpacing(.compact)` | 各页已在用 | 相同 | 保留 |
| `.listStyle(.sidebar)` + `List(selection:)` | 侧栏分组标题、原生选中 | 原生选中与键盘导航 | 分类栏 |

## 3. 新的信息架构

三个平台的分类和顺序完全一致，只是容器不同。

| 分组 | 分类 | 内容 |
|---|---|---|
| 璃奈板 | 连接 | 板子列表；"＋ 添加璃奈板"作为工具栏按钮或列表最后一行，推入或以 sheet 打开 `AddBoardView`。点一块板即选中它。 |
| 璃奈板 | 多板组 | 组列表与编辑页。按 §0：成员只有顺序和在线状态，没有主板；模式文案用"同步（镜像）/ 拼接"。 |
| 当前璃奈板 · ‹板名› | 面板 | 名称、信息，以及"维护"的唯一入口。 |
| 当前璃奈板 · ‹板名› | 连接方式与网络 | 从连接卡片移出的连接方式选择，与"Wi-Fi 与热点"合并。 |
| 应用 | 通用 | 现在的"应用"页，拆成 显示 / 行为 / 语言 三个 Section，各带脚注。 |
| 应用 | 关于 | 不变。 |
| 诊断 | 日志 | 新日志页（§5）。 |
| 诊断 | 调试工具 | 概览、测试、原始数据、终端改成真正的 Section 或子页面，不再用五段分段控件加折叠组。 |

"面板控制中心"仍只在 iOS 17–25 单栏下排第一。

**分组标题带板名。** "当前璃奈板 · ‹板名›"让作用范围一眼可见。控制对象是多板组时（§0）：

- 标题写成"当前璃奈板 · ‹板名›（‹组名› 的成员）"。
- "面板"和"连接方式与网络"页顶部放一个板子选择器，可在组内各板之间切换查看，切换不改变控制对象，也不改变同步关系。
- 没有任何一块板被标为主板。

### 3.1 iPhone

- 单栏 `Form` 分类列表，入栈导航，标题统一为"设置"。
- 日志从"诊断 › 日志"推入，全屏高度。
- 添加板子用 sheet（带"完成"），不再是分类。

### 3.2 iPad

- 宽度 ≥ 800 pt：左分类、右页面；左栏用 `List(selection:)` + `.listStyle(.sidebar)`。
- 是否保留"左右等宽"见 §7 决定 8；推荐与 Mac 一致用窄侧栏，但 Duo/折叠工作区（`SettingsColumnPlacement` 的 `division`）保持现状，因为那里的分栏位置由折痕决定。
- 控制对象选择用 popover 列表。

### 3.3 Mac（Catalyst）

- 分类栏固定宽度约 260–300 pt，不再占半个窗口。
- `List(selection:)`，获得原生高亮和方向键导航。
- 右侧页面内显示页面标题（导航栏仍隐藏时，用页面顶部的大标题行）。
- 可选：`.commands` 里加 ⌘, 切到设置标签。

## 4. 菜单样式规范

**菜单**

1. `Menu` 里只放动作。
2. 只有两组及以上时才用带标题的 `Section`。
3. 菜单里不放 `Text`；状态写在行上。
4. 破坏性动作放最后，前面加 `Divider`。
5. 在动态对象（板子、组）之间做选择，用 popover 列表，不用菜单。

**行**

1. 事实用 `LabeledContent(value:)`，占位符只用"—"。
2. 动作用普通表单按钮。
3. `.pill` 只用于主要动作，一组里最多一个。
4. 破坏性动作一律走 `confirmationDialog`，对话框文字写出板名；作用于多块板时写出块数。
5. 图标：分类行有图标；页内行默认无图标，只有破坏性动作和外链带图标。

**用词**

- 设备统一叫"璃奈板"；"面板"只作为分类名保留或改名（见 §7 决定 9）；不再出现"板子"、"主板"、"主控"。
- 多板相关统一用"同步"，例如"同步到 3 块"。

## 5. 日志页设计

### 5.1 现状：一个 `DebugViewModel` 里有两份日志

**日志标签**（`DebugView.swift:210-265`）

- 控件：作为列表行的搜索框、来源分段控件、最低级别选择、暂停开关、固件订阅控件。
- 每行是 caption2 的 时间 / 来源 / 级别，加比例字体的 caption 消息，没有级别颜色。
- 清空 / 复制 / 分享在所有行的下面，要滚到底才够得到；筛选控件会随列表滚走。
- 缓冲 500 条，但只显示最新的 120 条匹配（`Features/Debug/DebugViewModel.swift:259`、`:346`）；更新每 75 ms 合并一次（`:382`）。

**终端标签"收发记录"**（`DebugSerialMonitor.swift:128-162`）

- 第二个 500 条的环形缓冲（`DebugViewModel.swift:311`），全量渲染、无筛选。
- 第二个"接收固件日志"开关（`DebugSerialMonitor.swift:129`）。
- 固件行被复制进来，写成"EV_LOG · …"（`DebugViewModel.swift:371`）。
- 只能复制，不能分享。

### 5.2 缺陷

- `ShareLink(item: vm.logShareText)`（`DebugView.swift:256`）在每次 body 求值时重建并正则脱敏最多 500 行（`DebugViewModel.swift:581-585`），流式接收时大约每秒 13 次。
- 固件 tag 被拼进消息（`DebugViewModel.swift:468-470`），所以无法按 tag 筛选。
- 日志条目不带板子身份，流只跟随活动连接，离开页面就停（`Features/Settings/SettingsWorkspace.swift:28`）。按 §0，多块板同步工作时这一点尤其不够用：看不出哪一块掉帧或报错。
- 条目 id 是随机 UUID（`DebugViewModel.swift:45`），列表最新在前，每次刷新所有行都位移。

### 5.3 新设计

**页面**

- 一个全高度的日志页：Mac 上是独立分类，手机上从"诊断"推入。
- 固定在顶部的工具栏，取代列表行：
  - `.searchable`
  - 级别筛选片：错误 / 警告 / 信息 / 详细
  - 来源与 tag 的 `Menu`，带标题分组（来源 / 标签），tag 从条目里收集
  - 板子选择器：会话多于一个时出现，默认"全部板子"
  - 暂停 / 继续，暂停期间显示"N 条新日志"徽标
  - 清空
  - 分享菜单：复制、导出 `.log` 文件，两者都脱敏
- 行：等宽单行 `HH:mm:ss.SSS  L  板名  tag  消息`，左侧级别色条；展开后换行；上下文菜单可复制该行。
- 最旧在前，自动滚到底；用户向上滚动后停止自动滚动，出现"回到最新"按钮。

**模型**

```swift
struct DebugLogEntry: Identifiable, Sendable {
    let id: Int            // 单调递增，不再用 UUID
    let date: Date
    let source: DebugLogSource
    let level: DebugLogLevel
    let boardID: UUID?     // nil = App 自身
    let boardName: String?
    let tag: String?       // 固件 tag，不再拼进 message
    let message: String
}
```

- 环形缓冲提高到 2,000–5,000 条（推荐 2,000）。
- 筛选和脱敏移出主 actor；脱敏只在导出时做，通过 `Transferable` 文件：

```swift
struct RedactedLogFile: Transferable {
    let entries: [DebugLogEntry]
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .log) { file in
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("rina-\(Int(Date().timeIntervalSince1970)).log")
            try DebugLogExporter.redactedText(file.entries).write(to: url, atomically: true, encoding: .utf8)
            return SentTransferredFile(url)
        }
    }
}
```

- 渲染用 `ScrollView` + `LazyVStack`，或固定行高的 `List`。
- 终端只保留命令与回复的记录，去掉重复的固件开关和 EV_LOG 镜像。
- 订阅范围：每个已连接会话各自订阅固件日志，条目带 `boardID`。

## 6. 分步实施计划

每一步可单独合入、单独验证。当前有真机测试在跑，实施前先确认它们已结束。

| 步骤 | 内容 | 文件 |
|---|---|---|
| 1 | 小标题修复：控制对象改 popover 列表；删除菜单里的状态 `Text`；同时去掉"主控"徽标 | `Features/ControlCenter/BoardControlCenterView.swift:458-551`；`Features/Connection/ConnectionView.swift:335`；`Features/Groups/GroupMemberStatusList.swift:67-73` |
| 2 | 侧栏：新分类与分组、启动参数映射、`List(selection:)` | `Features/Settings/SettingsCategory.swift`；`Features/Settings/SettingsView.swift:84-127`、`:189-258`。保留 `settings.category.*` 标识；更新 `ios/RinaBoardUITests` 下的 `SettingsAdaptiveLayoutUITests.swift`、`DuoMenuStressUITests.swift` 等 |
| 3 | "添加"并入"连接"，连接方式选择移到"连接方式与网络" | `ConnectionView.swift`、`AddBoardView.swift`、`BoardNetworkSettingsView.swift`、`Features/Settings/SettingsWorkspace.swift`（`connectionErrorPage`，`:124-139`） |
| 4 | 维护去重：只留"面板"里的一处 | `Features/Debug/DebugView.swift:327-333`、`Features/Settings/BoardSettingsView.swift` |
| 5 | 日志 | `Features/Debug/DebugViewModel.swift`（条目模型、缓冲、导出）；新建 `Features/Debug/DebugLogView.swift`；`Features/Debug/DebugSerialMonitor.swift:128-162`；`DebugView.swift:210-265` |
| 6 | 调试工具重组、"应用"拆 Section | `DebugView.swift`、`Features/Settings/ApplicationSettingsView.swift` |
| 7 | Mac 栏宽与可选 ⌘, | `Features/Shared/Components/DuoBoardWorkspace.swift:193`、`App/RinaBoardApp.swift` |
| 8 | 四种语言的字符串 | `Resources/Localizable.xcstrings` |

兼容性注意：

- `SettingsCategory` 是 `Codable`，原始值就是路由。删掉 `addBoard` 后，已保存的 `addBoard` 路由和 `-initialTab add-board` 启动参数要映射到"连接"并自动弹出添加页。
- `debug` 路由拆成"日志"和"调试工具"后，`-initialTab debug` 映射到"调试工具"。
- 步骤 1 的"主控"徽标删除只是界面改动；底层 `primaryID` 的去除由多板同步设计负责，两者不要混在一个提交里。

## 7. 需要你决定的问题

| # | 问题 | 推荐 |
|---|---|---|
| 1 | 你说的"点不了的项"是哪一个：控制对象菜单（§2.1）还是设置分类列表的标题（§2.2）？ | 推测是控制对象菜单。请在 Mac 上截一张图确认；两处都值得修，先修 §2.1。 |
| 2 | 控制对象的 popover 列表：只在 Mac 上，还是所有平台？ | 所有平台。一套外观，副标题不会丢，也少一条平台分支。 |
| 3 | "添加璃奈板"是否不再作为分类？ | 是，改为"连接"页的动作。 |
| 4 | "Wi-Fi 与热点"是否与连接方式选择合并？ | 是，合并为"连接方式与网络"。 |
| 5 | "日志"是否独立成分类，发布版是否可见？ | 独立成分类，发布版可见（用户报问题时需要导出）；"调试工具"发布版保留但放最后。 |
| 6 | 日志按板区分还是继续只跟活动板？缓冲多大？ | 按板区分，默认显示全部板子并可筛选；缓冲 2,000 条。多板同步时必须能看出是哪一块出的问题。 |
| 7 | 离开页面后是否继续接收固件日志？ | 继续，直到用户手动关闭或 App 进入后台；工具栏上显示订阅状态。 |
| 8 | Mac / iPad：窄侧栏还是保持左右等宽？是否加 ⌘,？ | 窄侧栏（约 280 pt），Duo/折叠工作区保持现状；加 ⌘,。 |
| 9 | 用词："设定"还是"设置"；"面板"、"璃奈板"还是"板子"？ | "设置"；设备统一叫"璃奈板"，分类"面板"改名为"璃奈板信息"。 |
| 10 | 控制对象是多板组时，"当前璃奈板"分组显示哪一块？（§0 带来的新问题） | 显示最近一次在连接页或页内选择器里点选的那块，并在标题注明所属组；不引入主板概念。 |
| 11 | 多板组的模式文案是否把"镜像"改叫"同步"？ | 是。"同步"与"拼接"两种，贴合你的说法。 |

## 附录 A：核对审计时修正的行号与路径

| 审计原文 | 实际 |
|---|---|
| `Shared/Components/MacWindowLayout.swift:9`、`Shared/Components/DuoBoardWorkspace.swift:193` | 目录是 `Features/Shared/Components/`，行号正确 |
| 800 pt 阈值（未给位置） | `Features/Settings/SettingsCategory.swift:109` |
| `.pill`：`DebugView.swift:164`、`:253`；`DebugSerialMonitor.swift:137` | `DebugView.swift:176`、`:258`（另有 `:368`、`:393`、`:426`）；`DebugSerialMonitor.swift:143`（另有 `:82`） |
| 危险操作 `DebugView.swift:327-332` | `:327-333` |
| 重试 `ConnectionView.swift:121-138` | 整块在 `:119-142` |
| 只显示 120 条 `DebugViewModel.swift:342-346` | `.suffix(120)` 在 `:346` |
| tag 拼进消息 `DebugViewModel.swift:469-471` | `:468-470` |
| 分类标题渲染 `SettingsView.swift:216-220` | `Section` 在 `:214-220` |

其余引用（`RootTabView.swift:294`、`SettingsView.swift:170`、`:228-240`、`BoardControlCenterView.swift:485/490/494/518`、`ConnectionView.swift:158/167/170/335/343`、四处 `Divider`、`BoardSettingsView.swift:76-85`、`BoardNetworkSettingsView.swift:92/275`、`SettingsWorkspace.swift:28`、`DebugViewModel.swift:259/371/581`、`DebugSerialMonitor.swift:128-162`）核对无误。未核对：Mac Catalyst 上任何实际渲染效果。
