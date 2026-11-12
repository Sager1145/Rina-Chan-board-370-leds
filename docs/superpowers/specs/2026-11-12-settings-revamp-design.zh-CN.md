# 设置页改版设计（2026-11-12）

状态：设计稿，未实施。基线：`main` @ `98f799e` 加少量未提交的 UI 修改。所有者 2026-11-12 追加的四条要求（§0.1）与其后定下的分工要求 R-E（§0.2）已并入，优先于与之冲突的旧内容；§7 的决定 1、2、10、12 已定，13–14 待定，15 为新增待定项。

本文基于读代码写成，没有为它构建 App。唯一的例外是 §2.1："点不了的项"是哪一个，已在运行中的 Mac App 上看过并确认。其余涉及 Mac Catalyst 实际渲染效果的结论，仍是"代码 + 平台知识"的推断，实施前需要在 Mac 上亲眼确认（见 §2）。

路径如无说明，均相对于 `ios/RinaBoard/`。行号已对照当前工作区核对；与原始审计不一致的地方见附录 A。

## 0. 前提：多板采用"同步"模型，不设主板

所有者的要求：**使用同步系统，而不是主板系统；不需要指定一块主板，只是让全部选中的板子同步。**

这条要求优先于本文其余任何内容。它对设置页的直接影响：

- 界面上不再出现"主控 / 主板"概念。今天成员列表里有"主控"徽标（`Features/Groups/GroupMemberStatusList.swift:67`、`:73`），改版后删除。
- 设置页里"正在设置哪一块璃奈板"不再跟着控制对象走，更不会悄悄指向某一块"主板"。凡是只能对单块板做的页面（璃奈板信息、连接方式与网络、调试工具），都以设置页自己选定的那一块为对象，标题写出板名（§0.1、§3）。亮度、颜色、自动间隔、模式、表情这些**功能**不在设置页里：它们只在控制中心里做，作用于控制范围，写明"作用于：A、B、C"；只想改某一块板，就把控制范围切到那一块（§0.2，决定 12）。
- 多板组编辑页不增加"设为主板"之类的入口；成员只有顺序（拼接槽位）和在线状态。
- 断开任意一块板子，不应导致"当前板"被切换到另一块（今天断开主控会触发提升并切换活动板）。

底层扇出逻辑（今天是"主板 + 从板"的 `primaryID` 结构）如何改成对等同步，属于多板逻辑的另一份设计（`2026-11-12-global-multiboard-design.zh-CN.md`，下称"多板设计稿"），不在本文范围；本文只保证设置页的信息架构和文案不依赖"主板"。相关缺陷清单见审计材料 `multiboard-review/`（38 条已确认缺陷，其中多条正是"没有主板时控制失效"一类）。

### 0.1 所有者 2026-11-12 追加的四条要求

| 记号 | 要求 | 对设置页的影响 |
|---|---|---|
| R-A | 界面上有一个 master 切换板子 / 板子分组的功能，每个页面都有 | 设置页上也看得到主切换器（它决定**其他页面**控制谁）。它不是设置页的一部分，设置页不改它 |
| R-B | 手机上仍用弹出式控制中心实现；iPad 上仍用两栏实现 | iPhone：设置页底部照常有控制中心附件条（iOS 26+），iOS 17–25 是导航栏上的范围按钮 + sheet。iPad / Mac：设置页没有预览列，主切换器收成分类栏顶部的一行"控制范围"（§3.2） |
| R-C | 在某个页面切换到另一块板，只显示它的状态，不自动切换模式，换模式要用户手动确认 | 设置页不产生内容输出，所以没有"本页模式"。但设置里会打断板上输出的动作（调试输出、重启、固件升级、切换传输方式、改 Wi-Fi）必须是显式动作，并按多板设计稿表 3.4 处理：对正在拼接播放的成员走第 16 / 18 行的确认；调试输出对处于其他模式的板走第 26 行的模式切换确认；重启、固件升级对其他板走第 31 行（设置页自己的破坏性确认，写出板名与它正在做的事），切换传输方式、改 Wi-Fi 对非拼接的板不另行确认；进入某块板的设置页、在设置里换一块板来配置，都不向板发送任何会改变画面的东西 |
| R-D | 设置页要有对每块板分开的设置；设置页有一个单独的切换板子功能，与其他显示模式分开 | 本次改动的主体：按板分开的设置页 + 设置页自己的板选择器（下称"配置板选择器"），见 §3 |

两个选择器的关系，全文只有这一条规则：

- **主切换器**的取值叫"控制范围"：表情、文字、嘴形、演出各页控制谁。存储 `boardSelection.v1`。
- **配置板选择器**的取值叫"配置板"：设置页正在显示、修改哪一块璃奈板的设置。存储 `settings.configBoard.v1`，只存一块板。
- 两者**互不写入**。在设置里换配置板，其他页面控制的对象不变、板上什么都不发生；用主切换器换控制范围，设置页正在配置的板不变。从控制中心通往设置页的只有明确标注的跳转链接——主切换器卡片菜单里的"在设定中配置此面板"，以及板未连接时卡片上的"在设定中连接 ›"：它们只改配置板并跳到设置页，不改控制范围（§0.2）。
- "当前璃奈板"这个说法停用（它暗示只有一个"当前"）。设置页里叫"此璃奈板"/"正在设置"，控制中心里叫"控制范围"。

### 0.2 控制中心与设置页的分工（R-E）

所有者 2026-11-12 定下："控制中心和设置页不要有太多重叠。设置页主要控制璃奈板的**连接**，控制中心主要控制璃奈板的**功能**。"下文记作 R-E。同一张表也写在多板设计稿 3.11，两处以此为准。

| | 控制中心（主切换器 + 共享控件） | 设置页 |
|---|---|---|
| 管什么 | 璃奈板的**功能**：让哪些板做什么 | 璃奈板的**连接**，以及 App 自己的偏好 |
| 对象 | 控制范围。范围只有一块板时，就是"只改这一块" | 配置板（按板的页面）或 App 级 |
| 内容 | 主切换器与控制范围；每块板的活动状态；亮度；颜色；模式（手动 / 自动）；自动间隔；切换表情（上一个 / 下一个）；播放传输（暂停 / 继续 / 停止）；拼接与同步动作（拼接、拆开、对齐、保存组合）；识别编号 | 发现、添加、忘记璃奈板；连接 / 断开 / 重试；传输方式（蓝牙 / Wi-Fi / 热点）与网络；璃奈板的身份与名称；维护（重启、清空表情、固件升级）；诊断（调试工具）与日志；应用偏好（通用、语言、关于） |
| 关于另一侧，只保留 | 每块板的连接**状态**（已连接 / 连接中 / 未连接、连接点、电量）和一条跳到设置页的链接。没有连接、断开、重试、切换传输方式、忘记的按钮 | 配置板选择器里的只读标记"控制中"；iPad / Mac 分类栏顶部的"控制范围"行（它就是主切换器本身，不是设置项，§3.2）。没有亮度、颜色、间隔、模式、表情控件 |

由此得到三条规则，本文其余部分都按它们写：

1. **同一个控件只出现在一侧。** 亮度、颜色、自动间隔不在设置页出现（决定 12）。连接、断开、重试不在控制中心出现：今天控制中心"连接状态"行里的"断开 / 取消"按钮（`Features/ControlCenter/BoardControlCenterView.swift:323-337`）和组成员行上的"连接"按钮移除，只留状态（多板设计稿 6.1、4.2；是否保留一个"重试"见该稿决定 29）。
2. **跨侧只用链接。** 控制中心 → 设置页："在设定中配置此面板"、板未连接时的"在设定中连接 ›"、控制范围为空时的"连接面板 ›"。设置页 → 控制中心：不需要专门入口，主切换器本来就在每个页面上（R-A）。
3. **设置页不是控制中心的第二个家。** "面板控制中心"这个设置分类随主切换器上线（多板设计稿步骤 6b）删除；在那之前它只是一个打开控制中心的链接，不往里加任何东西（§3）。

"多板组"分类目前仍在设置页（组的名称、成员、顺序、间距）；拼接、拆开、播放这些动作只在控制中心。它是否也该搬走见决定 15。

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
- 分组标题"璃奈板" / "当前璃奈板"被画成整行，看起来像点不了的列表项（已在 Mac 上确认，§2.1）。
- 选中态是手写的 `Button` + `listRowBackground`（`SettingsView.swift:228-240`），不是 `List(selection:)`，所以没有方向键导航，也没有原生高亮。
- 右侧详情页没有标题（导航栏被隐藏，`hidesBar: true`，`SettingsView.swift:110-111`）。

## 2. "用小标题分隔"的问题定位与原生做法

所有者描述的现象是：有一个"点不了的项"被拿来当分隔，实际想要的是用小标题把两部分隔开。**已在运行中的 Mac App 上确认：指的是设置分类列表**——它的分组标题"璃奈板" / "当前璃奈板"被画成和分类行一样的整行，看起来像点不了的列表项（§2.1）。不是控制对象菜单（§2.2）。§2.3、§2.4 是排查时顺带看过的另外两类。

### 2.1 已确认：设置分类列表的分组标题（Mac）

- 位置：标题"璃奈板" / "当前璃奈板"定义在 `SettingsCategory.swift:79-85`，渲染在 `SettingsView.swift:214-220`。
- 代码里把这个列表叫"菜单"（`usesDuoMenuRouting`、`settings.returnToMenu`），所有者说的"菜单"就是它。
- 现象（Mac 上已确认）：它们在代码里是 `Section` 的标题，但在 Mac 的分栏布局下被画成整行，和上下的分类行排在一起，只是点不了，于是像"一个灰掉的列表项被拿来当分隔"。
- 原因（读代码的推断）：分类行是手写的 `Button` + `listRowBackground`（`SettingsView.swift:228-240`），外加 12 pt 边距和紧凑间距，标题夹在这些行之间，失去了小标题的样子。另外今天只有两个分组有标题（`SettingsCategory.swift:81` 对"面板控制中心"和应用那一组返回 `nil`），更显得这两行是"多出来的条目"。
- 修法：
  1. 分栏布局下换成侧栏样式的原生选择列表（见下方代码）：分组标题是小号次要文字，不占整行、不带行底色、不可选中。
  2. 每个分组都有标题（§3：璃奈板 / 此璃奈板 / 应用 / 诊断），不再有的组有、有的组没有。
  3. 不用任何"点不了的行"充当分隔或标题：要分隔用 `Section` 标题，要说明用 footer（菜单同理，§4 菜单规则 3）。
  4. "此璃奈板"分组里的配置板选择器是该分组的**第一行**，一条可点的真行，不是分组标题本身（§3）。
- 验证：实施后在 Mac 上截图，与今天的样子对比；用方向键能在分类之间移动，且跳过标题。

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

### 2.2 不是所指：控制对象菜单

- 位置：`Features/ControlCenter/BoardControlCenterView.swift:490` 的 `Menu {}`，其中 `:494` `Section("单板")`、`:518` `Section("多板组")`。
- 旧稿曾把它当作最可能的候选。已确认不是它。
- iPhone / iPad 上 `Section` 标题画成小号灰色说明文字，没有问题。Mac Catalyst 上它是否把分组标题显示成禁用菜单项，没有确认，也不再需要确认：按多板设计稿，这个菜单被主切换器（面板栏）整体取代（该稿步骤 6b），届时删除。
- 因此旧稿在这里给出的过渡方案"控制对象改 popover 列表"**取消**，不属于设置页计划（决定 2）。旧稿里随它抽出的 `TargetRow` 改在配置板选择器里直接定义（§3）。

### 2.3 顺带发现：菜单里确实点不了、但不是分隔符的项

- 位置：`ConnectionView.swift:335`，⋯ `Menu` 里的 `Text("自动重试已停止")`。它是一条状态文字，被画成禁用菜单项。
- 推荐写法：从菜单里删掉，把状态放到该行的副标题上；菜单只留动作。

```swift
// 行副标题
Text(session.connection.isAutomaticReconnectEnabled ? stateText : "自动重试已停止")
    .font(.footnote).foregroundStyle(.secondary)
```

### 2.4 顺带看过：只有分隔线、没有标题

- `ConnectionView.swift:343`
- `Features/ControlCenter/BoardControlCenterAccessory.swift:488`
- `Features/PresetLive/PresetLiveView.swift:190`（在 `.menu` 样式的 Picker 里）
- `Features/Faces/FaceLibraryView.swift:351`

这些用法正常，不需要改。

### 2.5 原生构件对照

| 构件 | iOS 17 / 18 / 26 | Mac Catalyst | 用途 |
|---|---|---|---|
| `Menu { Section("标题") { … } }` | 分组上方的小号次要说明文字，即原生小标题 | 桥接为 AppKit 菜单，分组标题怎么显示未确认 | 保留；动态对象的选择不用它（§4 菜单规则 5） |
| `NSMenuItem.sectionHeader(title:)`（macOS 14+） | 不适用 | 仅 AppKit；Catalyst 代码不经 AppKit 桥接包无法构造 `NSMenuItem` | 不实际 |
| `Menu` 里带标签的 inline `Picker` | iOS 26 上标题丢失（见 `BoardControlCenterView.swift:491-493` 注释） | 同样走 AppKit 桥接 | 避免 |
| `Menu` 里的 `ControlGroup` | 一排紧凑图标按钮 | 被压平 | 不是标题 |
| `List`/`Form` 的 `Section { } header: { Text }` | 小号次要标题（iOS 18 及以前默认大写，可用 `.textCase(nil)`） | 相同，按比例缩放 | 列表里正确的小标题 |
| `.headerProminence(.increased)` | 大号粗体标题 | 相同 | 太大，不是小标题 |
| `.listSectionSpacing(.compact)` | 各页已在用 | 相同 | 保留 |
| `.listStyle(.sidebar)` + `List(selection:)` | 侧栏分组标题、原生选中 | 原生选中与键盘导航 | 分类栏（§2.1 的修法） |

## 3. 新的信息架构

三个平台的分类和顺序完全一致，只是容器不同。"对象"一列写明每个分类作用于谁：**App 级**的不随任何选择器变化；**配置板**的随设置页自己的配置板选择器变化；没有任何分类随主切换器（控制范围）变化。

| 分组 | 分类 | 对象 | 内容 |
|---|---|---|---|
| 璃奈板 | 连接 | App 级 | 全部璃奈板的列表，每行写连接状态，带 连接 / 断开 / 重试（行按钮与 ⋯ 菜单；⋯ 里另有"忘记此璃奈板"）；"＋ 添加璃奈板"作为工具栏按钮或列表最后一行，推入或以 sheet 打开 `AddBoardView`。点一块板 = 把它设为配置板并打开它的"璃奈板信息"；不改变控制范围，不发送。连接、断开、重试只在设置页出现（R-E）。 |
| 璃奈板 | 多板组 | App 级 | 组列表与编辑页。按 §0：成员只有顺序和在线状态，没有主板；模式文案用"同步（镜像）/ 拼接"。 |
| 此璃奈板（第一行是配置板选择器） | 璃奈板信息 | 配置板 | 名称、设备 / 固件 / 构建 / 协议 / 信号 / 刷新时间，以及"维护"的唯一入口（重启、清空表情、固件升级）。 |
| 此璃奈板 | 连接方式与网络 | 配置板 | 这块板的连接状态与 连接 / 断开；从连接卡片移出的连接方式选择（蓝牙 / Wi-Fi / 热点），与"Wi-Fi 与热点"合并；自动连接开关；忘记此璃奈板。控制中心里的"在设定中连接 ›"落在这一页。 |
| 此璃奈板 | 调试工具 | 配置板 | 概览、测试、原始数据、终端改成真正的 Section 或子页面，不再用五段分段控件加折叠组。只保留针对板的工具（决定 13）。 |
| 应用 | 通用 | App 级 | 现在的"应用"页，拆成 显示 / 行为 / 语言 三个 Section，各带脚注；原来混在调试里的纯 App 工具（启动动画预览）移到这里的"开发"Section。 |
| 应用 | 关于 | App 级 | 不变。 |
| 诊断 | 日志 | App 级 | 新日志页（§5）。默认显示全部璃奈板，页内可按板筛选；筛选是日志页自己的，与两个选择器都无关。 |

表里没有亮度、颜色、自动间隔，也没有"面板控制中心"，两者都是 R-E 的结果：

- **亮度、颜色、自动间隔不在设置页（决定 12）。** 这三项是功能，只在控制中心的共享控件里，作用于控制范围，说明文字"作用于：A、B、C"，各板不一致时显示"多个值"（多板设计稿 3.6）。只想改一块板：在主切换器里点它的卡片，把控制范围切到这一块，此时写"作用于：‹板名›"。拼接成员不能单独成为范围，它的亮度和颜色随整组（多板设计稿 3.6）。设置页不给这三项第二个入口，也不显示它们的值。
- **"面板控制中心"分类取消。** 今天它只在 iOS 17–25 单栏下出现，是那里打开控制中心的唯一入口（`ControlCenterPlacement.settingsLink`）。多板设计稿步骤 6b 给 iOS 17–25 的每个页面（含设置页）在导航栏加了范围按钮，点开以 sheet 弹出控制中心（该稿 6.2），这个分类就不再需要，随 6b 一起删除。6b 落地之前它原样保留，但只是一个打开控制中心的链接：不往里加任何设置项，设置页别处也不重复它的控件。

**配置板选择器（R-D）。** "此璃奈板"分组的第一行就是选择器（一条可点的行，不是分组标题，§2.1）：`正在设置  ‹板名› ▾`。

- **列什么**：所有已知的璃奈板，一块一行，分"已连接""未连接"两段（两段都有标题，§4 规则 2）。不列多板组，也不列已存组合——组在"多板组"里配置。
- **行的内容**：板名；副标题写连接方式与电量；该板属于拼接组时副标题写"‹组名› · 第 2 块"；该板在控制范围内时行尾有一个小标记"控制中"（只读提示，点它没有作用）；选中的那一块带勾。
- **未连接的板**：照样可选。选中后各页显示最后一次读到的值（灰色、只读）和一行"‹板名› 未连接 · 连接"；不需要板在线的项（自动连接、连接方式偏好、忘记此璃奈板）仍可操作。配置板掉线不会自动换成别的板。
- **拼接成员**：逐块列出、逐块配置。名称、信息、网络、维护照常。对正在拼接播放的成员做重启、固件升级、切换传输方式、改 Wi-Fi、调试输出，先弹确认，文案写出板名与组名（多板设计稿表 3.4 第 16 / 18 行）。
- **脚注**（列表底部，一直显示）："这里只决定设置页显示哪一块璃奈板的设置，不改变其他页面控制的对象。"
- **最后一段**：`添加璃奈板…`。
- **默认值**：记住上一次的配置板（决定 14）。第一次进入：取升级前的"当前璃奈板"；没有则取第一块已知的板。配置板被"忘记"后回落到第一块已知的板；一块都没有时整个分组换成"还没有璃奈板 · 添加璃奈板…"。
- **实现**：popover 里的 `List`。行用 `TargetRow`：带勾选标记的普通行（标题、副标题、`Image(systemName: "checkmark")`），加 `.accessibilityAddTraits(isSelected ? .isSelected : [])`。紧凑宽度下用 `.presentationCompactAdaptation(.popover)`，行数多时退化为中等高度的 sheet。标识 `settings.configBoardPicker`。

```swift
// 配置板选择器：只读写 SettingsBoardStore，不碰控制范围。
Button { isPickingConfigBoard = true } label: {
    LabeledContent("正在设置", value: settingsBoard.current?.name ?? "—")
}
.popover(isPresented: $isPickingConfigBoard) {
    List {
        Section("已连接") { rows(settingsBoard.connected) }
        if !settingsBoard.offline.isEmpty { Section("未连接") { rows(settingsBoard.offline) } }
        Section { Button("添加璃奈板…", systemImage: "plus") { addBoard() } }
            footer: { Text("这里只决定设置页显示哪一块璃奈板的设置，不改变其他页面控制的对象。") }
    }
    .listStyle(.insetGrouped)
    .frame(minWidth: 300, minHeight: 320)
    .presentationCompactAdaptation(.popover)
}
// rows(_:)：TargetRow(title: 板名, subtitle: "Wi-Fi · 86%" / "舞台拼接 · 第 2 块" / "未连接",
//                     isSelected: id == settingsBoard.currentID) { settingsBoard.currentID = id }
//          行尾在 controlScope.contains(id) 时加只读标记 Text("控制中")
```

**按板分开的设置页。** "此璃奈板"下的每个页面：

- 页面标题带板名："璃奈板信息 · ‹板名›"。iPhone 上板名是导航栏里的一个标题菜单（同一个配置板选择器），不必退回上一级就能换一块板。
- 换配置板时，右侧 / 当前页面留在同一个分类上，只换内容（在"连接方式与网络"里换板，看到的还是"连接方式与网络"）。
- 所有读写都发给配置板的连接，不经过控制范围；作用于单块板的破坏性动作，对话框里写出板名（§4 行规则 4）。
- 没有任何一块板被标为主板。

**哪些是按板的、哪些是 App 级的**（汇总）：

| 按板（跟随配置板） | App 级（不跟随任何选择器） |
|---|---|
| 名称；设备 / 固件 / 协议 / 信号信息；维护（重启、清空表情、固件升级）；连接 / 断开、连接方式、Wi-Fi 与热点、自动连接、忘记此璃奈板；调试工具（概览、测试、原始数据、终端） | 璃奈板列表（含每块板的连接 / 断开 / 重试）与添加；多板组；通用（显示、行为、语言、开发）；关于；日志（全部板，可筛选） |

亮度、颜色、自动间隔、模式、表情不在这张表里：它们跟随控制范围，在控制中心（§0.2）。

### 3.1 iPhone

- 单栏 `Form` 分类列表，入栈导航，标题统一为"设置"。
- "此璃奈板"分组的第一行是配置板选择器；分组里各页的导航栏标题下带板名菜单。
- 主切换器不在列表里：iOS 26+ 是底部的控制中心附件条（收起时显示"‹控制范围› · ‹模式›"），与其他标签页相同；iOS 17–25 是导航栏右侧的范围按钮，点开 sheet（多板设计稿 6.2）；列表里没有"面板控制中心"一行（§3）。
- 日志从"诊断 › 日志"推入，全屏高度。
- 添加板子用 sheet（带"完成"），不再是分类。

```
设置（iPhone）                           [▒B ▾] ← 仅 iOS 17–25：范围按钮
┌──────────────────────────────────────────────┐
│ 璃奈板                                        │
│   连接                                 3 块 › │
│   多板组                                    › │
│ 此璃奈板                                      │
│   正在设置                         面板 D  ▾  │
│   璃奈板信息                                › │
│   连接方式与网络                            › │
│   调试工具                                  › │
│ 应用                                          │
│   通用                                      › │
│   关于                                      › │
│ 诊断                                          │
│   日志                                      › │
├──────────────────────────────────────────────┤
│ [▒B] 面板 B · 表情 ▾        自动  ◀  ▶  ●颜色 │ ← iOS 26+：控制中心附件条（主切换器）
└──────────────────────────────────────────────┘
上例：正在设置面板 D，其他页面控制的是面板 B。两者互不影响。面板 B 的亮度、颜色在控制中心里调，不在这张列表里。
```

### 3.2 iPad

- 宽度 ≥ 800 pt：左分类、右页面；左栏用 `List(selection:)` + `.listStyle(.sidebar)`。
- 左栏最上面固定一行"控制范围  ‹摘要› ▾"：这是主切换器在设置页上的形态（其他标签页的左列是预览 + 主切换器，设置页没有预览列）。点开是 popover，内容与其他页面左列的主切换器和共享控件相同——它就是控制中心本身，不是设置项（§0.2）。它与分类列表之间有分隔线，不参与分类选中（多板设计稿决定 26）。
- "此璃奈板"分组的第一行是配置板选择器，点开 popover 列表。
- 右侧页面标题写"‹分类› · ‹板名›"。
- 是否保留"左右等宽"见 §7 决定 8；推荐与 Mac 一致用窄侧栏，但 Duo/折叠工作区（`SettingsColumnPlacement` 的 `division`）保持现状，因为那里的分栏位置由折痕决定。

```
┌───────────────────────────┬──────────────────────────────────────┐
│ 控制范围  [▒B] 面板 B ▾   │ 璃奈板信息 · 面板 D                  │
│ ───────────────────────── │                                      │
│ 璃奈板                    │ 名称            面板 D               │
│   连接                    │ 固件            98f799e              │
│   多板组                  │ 信号            −52 dBm              │
│ 此璃奈板                  │ …                                    │
│  正在设置：面板 D ▾       │ 维护                                 │
│ ▌ 璃奈板信息              │   重启 面板 D…                       │
│   连接方式与网络          │   清空 面板 D 的表情…                │
│   调试工具                │                                      │
│ 应用                      │                                      │
│   通用    关于            │                                      │
│ 诊断                      │                                      │
│   日志                    │                                      │
└───────────────────────────┴──────────────────────────────────────┘
```

### 3.3 Mac（Catalyst）

- 分类栏固定宽度约 260–300 pt，不再占半个窗口。
- `List(selection:)`，获得原生高亮和方向键导航。
- 分类栏的结构与 iPad 相同：顶部"控制范围"行（主切换器），"此璃奈板"分组第一行的配置板选择器；分组标题按 §2.1 画成真正的小标题。Mac 上主切换器另有"面板"菜单、快捷键和窗口工具栏范围项（多板设计稿 6.4）；配置板选择器没有全局快捷键，避免与它们混淆。
- 右侧页面内显示页面标题"‹分类› · ‹板名›"（导航栏仍隐藏时，用页面顶部的大标题行，板名是一个弹出按钮，等同配置板选择器）。
- 可选：`.commands` 里加 ⌘, 切到设置标签。

## 4. 菜单样式规范

**菜单**

1. `Menu` 里只放动作。
2. 只有两组及以上时才用带标题的 `Section`。
3. 菜单里不放 `Text`；状态写在行上。
4. 破坏性动作放最后，前面加 `Divider`。
5. 在动态对象（板子、组）之间做选择，用 popover 列表，不用菜单。配置板选择器（§3）按这一条做；主切换器是面板栏，按多板设计稿 6.1 做。

**行**

1. 事实用 `LabeledContent(value:)`，占位符只用"—"。
2. 动作用普通表单按钮。
3. `.pill` 只用于主要动作，一组里最多一个。
4. 破坏性动作一律走 `confirmationDialog`，对话框文字写出板名；作用于多块板时写出块数。
5. 图标：分类行有图标；页内行默认无图标，只有破坏性动作和外链带图标。

**用词**

- 设备统一叫"璃奈板"；"面板"只作为分类名保留或改名（见 §7 决定 9）；不再出现"板子"、"主板"、"主控"。
- 多板相关统一用"同步"，例如"同步到 3 块"。
- 两个选择器的名字固定：主切换器的取值叫"控制范围"，设置页的叫"正在设置 / 此璃奈板"。不再出现"当前璃奈板"。
- 多板设计稿示意图里的"面板 A / B"是示例板名；设备的通称仍按本节与决定 9。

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
  - 板子筛选：会话多于一个时出现，默认"全部板子"。它是日志页自己的筛选，不读也不写控制范围和配置板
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
| 1 | 小标题修复（Mac 上已确认的问题，§2.1）：分栏布局下分类列表改为 `List(selection:)` + `.listStyle(.sidebar)`，分组标题恢复成真正的小标题，每个分组都有标题；删除菜单里的状态 `Text`（§2.3）；同时去掉"主控"徽标。不改控制对象菜单（它在多板设计稿步骤 6b 被主切换器取代） | `Features/Settings/SettingsView.swift:84-127`、`:189-258`；`Features/Settings/SettingsCategory.swift:73-85`；`Features/Connection/ConnectionView.swift:335`；`Features/Groups/GroupMemberStatusList.swift:67-73` |
| 2 | 侧栏：新分类与分组（"此璃奈板"下的 璃奈板信息 / 连接方式与网络 / 调试工具；应用；诊断）、启动参数映射 | `Features/Settings/SettingsCategory.swift`；`Features/Settings/SettingsView.swift:189-258`。保留 `settings.category.*` 标识；更新 `ios/RinaBoardUITests` 下的 `SettingsAdaptiveLayoutUITests.swift`、`DuoMenuStressUITests.swift` 等 |
| 2b | **配置板与按板分开的设置页（R-D）**：新建 `SettingsBoardStore`（键 `settings.configBoard.v1`）与配置板选择器（含 `TargetRow`）；"此璃奈板"下各页改为从配置板取连接，不再读环境里的活动连接；页面标题带板名；未连接时只读；"连接"列表点一块板 = 设为配置板。不新增"显示"页（决定 12） | 新建 `Features/Settings/SettingsBoardStore.swift`、`Features/Settings/SettingsBoardPicker.swift`；改 `SettingsView.swift`、`BoardSettingsView.swift`（`:98` 的 `.task(id:)` 键改为配置板）、`Features/Connection/BoardNetworkSettingsView.swift`（`:36`）、`Features/Connection/ConnectionView.swift`、`Features/Debug/DebugView.swift`（`:74`）、`App/RinaBoardApp.swift` |
| 3 | "添加"并入"连接"，连接方式选择移到"连接方式与网络"；连接 / 断开 / 重试只留"连接"列表的行与"连接方式与网络"两处 | `ConnectionView.swift`、`AddBoardView.swift`、`BoardNetworkSettingsView.swift`、`Features/Settings/SettingsWorkspace.swift`（`connectionErrorPage`，`:124-139`） |
| 4 | 维护去重：只留"璃奈板信息"（原"面板"）里的一处，对象是配置板 | `Features/Debug/DebugView.swift:327-333`、`Features/Settings/BoardSettingsView.swift` |
| 5 | 日志 | `Features/Debug/DebugViewModel.swift`（条目模型、缓冲、导出）；新建 `Features/Debug/DebugLogView.swift`；`Features/Debug/DebugSerialMonitor.swift:128-162`；`DebugView.swift:210-265` |
| 6 | 调试工具重组并移入"此璃奈板"；纯 App 工具（启动动画预览，`DebugView.swift:308-323`）移到"通用 › 开发"；"应用"拆 Section | `DebugView.swift`、`Features/Settings/ApplicationSettingsView.swift` |
| 7 | Mac 栏宽与可选 ⌘,；iPad / Mac 分类栏顶部的"控制范围"行（主切换器在设置页的形态，随多板设计稿步骤 6b 一起落地）；同样随 6b：删除"面板控制中心"分类与 `ControlCenterPlacement.settingsLink`（R-E，§3） | `Features/Shared/Components/DuoBoardWorkspace.swift:193`、`App/RinaBoardApp.swift`、`Features/Settings/SettingsView.swift:84-127`、`:205-209`、`Features/Settings/SettingsCategory.swift:7-8`、`App/RootTabView.swift:485-512` |
| 8 | 四种语言的字符串 | `Resources/Localizable.xcstrings` |

兼容性注意：

- `SettingsCategory` 是 `Codable`，原始值就是路由。删掉 `addBoard` 后，已保存的 `addBoard` 路由和 `-initialTab add-board` 启动参数要映射到"连接"并自动弹出添加页。
- `debug` 路由拆成"日志"和"调试工具"后，`-initialTab debug` 映射到"调试工具"。
- 删掉 `controlCenter` 分类后（步骤 7），已保存的 `controlCenter` 路由回落到分类列表，不自动弹出控制中心。
- 控制中心一侧的改动——"连接状态"行去掉"断开 / 取消"、改成状态 + 链接——不在本文步骤里，由多板设计稿步骤 6b 负责；本文步骤 3 保证那条链接落到的"连接方式与网络"页上有 连接 / 断开。
- 步骤 1 的"主控"徽标删除只是界面改动；底层 `primaryID` 的去除由多板同步设计负责，两者不要混在一个提交里。
- `debug` 路由移入"此璃奈板"后原始值不变；`-initialTab debug` 仍映射到"调试工具"，对象是配置板。
- 步骤 2b 与多板设计稿的先后：2b 可以先做。在多板设计稿步骤 5 之前，换配置板**不得**调用 `BoardSessionStore.select()`——今天它会作废旧板的输出租约（`Services/BoardSessionStore.swift:316-322`），等于在设置里换板就打断了别的板，违反 R-D。2b 只按板的 id 取对应会话的连接。多板设计稿步骤 6b 删除 `sessions.active` 时，设置页已经不依赖它。
- 步骤 2b 的验证：UI 测试——在设置里换配置板前后，控制中心显示的控制对象不变、模拟传输层没有任何改变画面的写入；换控制对象前后，设置页的配置板不变；未连接的配置板各页只读；被忘记后回落；设置页任何一页都没有亮度、颜色、自动间隔控件。
- 设置页里会打断输出的动作（调试输出、重启、固件升级、切换传输方式、改 Wi-Fi）在多板设计稿步骤 6a / 7 落地后接入其确认流程（表 3.4 第 16 / 18 / 26 / 31 行）；在那之前沿用本文 §4 的 `confirmationDialog`，文字写出板名。

## 7. 需要你决定的问题

| # | 问题 | 推荐 |
|---|---|---|
| 1 | 你说的"点不了的项"是哪一个：设置分类列表的标题（§2.1）还是控制对象菜单（§2.2）？ | **已确认（在运行中的 Mac App 上看过）**：是 Mac 上设置分类列表的分组标题"璃奈板" / "当前璃奈板"，它们被画成了像列表项的整行。不是控制对象菜单。按 §2.1 修，排在步骤 1。 |
| 2 | 控制对象的 popover 列表：只在 Mac 上，还是所有平台？ | **不做（随决定 1 定下）**。控制对象菜单不是所指，并且会被主切换器取代（多板设计稿步骤 6b）；这个过渡方案从设置页计划里删除。配置板选择器（§3）自己的 popover 列表不受影响。 |
| 3 | "添加璃奈板"是否不再作为分类？ | 是，改为"连接"页的动作。 |
| 4 | "Wi-Fi 与热点"是否与连接方式选择合并？ | 是，合并为"连接方式与网络"。 |
| 5 | "日志"是否独立成分类，发布版是否可见？ | 独立成分类，发布版可见（用户报问题时需要导出）；"调试工具"发布版保留但放最后。 |
| 6 | 日志按板区分还是继续只跟活动板？缓冲多大？ | 按板区分，默认显示全部板子并可筛选；缓冲 2,000 条。多板同步时必须能看出是哪一块出的问题。 |
| 7 | 离开页面后是否继续接收固件日志？ | 继续，直到用户手动关闭或 App 进入后台；工具栏上显示订阅状态。 |
| 8 | Mac / iPad：窄侧栏还是保持左右等宽？是否加 ⌘,？ | 窄侧栏（约 280 pt），Duo/折叠工作区保持现状；加 ⌘,。 |
| 9 | 用词："设定"还是"设置"；"面板"、"璃奈板"还是"板子"？ | "设置"；设备统一叫"璃奈板"，分类"面板"改名为"璃奈板信息"。 |
| 10 | 控制对象是多板组时，"当前璃奈板"分组显示哪一块？（§0 带来的新问题） | **已由所有者决定（R-D）**：设置页有自己的配置板选择器，按板分开设置，与主切换器 / 控制对象互不影响。分组改名"此璃奈板"，显示配置板；不引入主板概念（§0.1、§3）。 |
| 11 | 多板组的模式文案是否把"镜像"改叫"同步"？ | 是。"同步"与"拼接"两种，贴合你的说法。 |
| 12 | 亮度、颜色、自动间隔是否也放进按板的设置页（"此璃奈板 › 显示"）？它们今天只在控制中心里。 | **已由所有者决定（R-E）：不放。** 这三项是功能，只在控制中心里，作用于控制范围；范围只有一块板时就是按板设置。设置页没有"显示"页；按板分开的设置（R-D）只保留连接一侧的页面（§0.2、§3）。 |
| 13 | "调试工具"放在"此璃奈板"分组（按板），还是留在"诊断"分组？ | 放在"此璃奈板"。它的每一项都针对一块板；纯 App 工具移到"通用 › 开发"。"诊断"只剩"日志"。 |
| 14 | 每次进入设置页，配置板默认是哪一块？ | 记住上一次的配置板，不跟随控制范围。选择器里给在控制范围内的板标"控制中"，方便找到；要不要这个标记也由你定（推荐要）。 |
| 15 | "多板组"分类（组的名称、成员、顺序、间距）留在设置页，还是也搬到控制中心？按 R-E，拼接、拆开、播放这些动作已经只在控制中心。 | 留在设置页，只做"保存的布局"的管理（改名、删除、成员顺序与间距）；让板开始或停止拼接的按钮只在控制中心，组编辑页里今天的"在文字页播放此组"改成跳到控制中心的链接。若你认为排列本身就是功能，就整类搬到控制中心的拼接面板，设置页不再有"多板组"。 |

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
