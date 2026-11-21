import XCTest

#if targetEnvironment(simulator)
/// The iPhone menu walker. Opt-in: it does nothing unless `WALK_DIR`
/// (`TEST_RUNNER_WALK_DIR` on the xcodebuild command line) names a host
/// directory. It needs the five local protocol emulators
/// (`tools/run_simulator_group_boards.py`, ports 15370-15374).
///
/// It drives the real app with real taps and saves a PNG after every step as
/// `NNN-screen-state.png`, numbered across the whole run. A control it cannot
/// reach is recorded and the walk goes on; `index.md` in the same directory
/// lists every PNG with the step that produced it and every miss with why.
/// It opens menus, pickers, popovers, sheets and confirmation dialogs and
/// closes them again; it never confirms anything (only 取消 or a tap outside).
/// `WALK_TREE=1` also saves the accessibility tree per step under `trees/`.
///
/// Run: `tools/run_menu_walk.sh` (one command; see the script for options).
@MainActor
final class MenuWalkUITests: XCTestCase {
    private static var step = 0
    private static var entries: [(file: String, what: String)] = []
    private static var misses: [(state: String, what: String, why: String)] = []
    private static var started = false

    private var directory = ""
    private var app = XCUIApplication()
    /// The state the current steps run in, e.g. "2 boards, group target".
    private var state = ""
    private var stateTag = ""

    override func setUpWithError() throws {
        continueAfterFailure = true
        guard let directory = ProcessInfo.processInfo.environment["WALK_DIR"] else {
            throw XCTSkip("Opt-in: set TEST_RUNNER_WALK_DIR")
        }
        self.directory = directory
        if !Self.started {
            Self.started = true
            let manager = FileManager.default
            try manager.createDirectory(atPath: directory, withIntermediateDirectories: true)
            // A rerun replaces the previous walk.
            for name in (try? manager.contentsOfDirectory(atPath: directory)) ?? []
            where name.hasSuffix(".png") || name == "index.md" || name == "trees" {
                try? manager.removeItem(atPath: "\(directory)/\(name)")
            }
        }
    }

    override func tearDownWithError() throws {
        app.terminate()
        writeIndex()
    }

    // MARK: States (run in name order)

    /// Two boards connected, the 3-board group as the control target.
    func test1_TwoBoardsGroupTarget() throws {
        launch(boards: 2, tab: "control", state: "2 boards, group target", tag: "2b-group")
        walkControlPage()
        walkTextPage(preview: "group")
        walkLipSyncPage()
        walkPresetLivePage()
        openTab("control")
        walkCard()
        // 切回单板 left the group: the single-board pages.
        setState("2 boards, single-board target", tag: "2b-single")
        walkTextPage(preview: "single")
        openTab("control")
        shot("control", "single board target, Faces page")
        walkCardCollapsedAndFull()
        walkSettings()
    }

    /// One known board.
    func test2_OneBoard() throws {
        launch(boards: 1, tab: "control", state: "1 board", tag: "1b")
        for tab in ["control", "text", "lipSync", "presetLive", "settings"] {
            openTab(tab)
            shot(tab, "\(tabName(tab)) tab at rest")
        }
        openTab("control")
        walkCardCollapsedAndFull()
    }

    /// The 3-board stitched group playing: preview, transport, the stitch
    /// leave dialog.
    func test3_GroupPlaying() throws {
        launch(boards: 3, tab: "text", play: true, state: "3-board group playing", tag: "3b-playing")
        shot("text", "text tab, group playing")
        walkPreviewSource("text")
        scrollWalk("text")
        for tab in ["control", "lipSync", "presetLive"] {
            openTab(tab)
            shot(tab, "\(tabName(tab)) tab while the group plays")
            walkNotice(tab)
            // A mode switch from a playing stitch asks whether only these boards leave.
            let switchButton = element("board.stateCard.switch")
            if switchButton.waitForExistence(timeout: 3), switchButton.isEnabled {
                switchButton.tap()
                sleep(1)
                shot("\(tab)-leave-dialog", "\(tab): mode-switch confirmation over a playing stitch (leave dialog)")
                cancelDialog("\(tab) leave dialog")
            } else {
                miss("\(tab) mode-switch button", "absent or disabled while the group plays")
            }
        }
        // Transport last: pausing and restarting changes what the other pages offer.
        openTab("text")
        scrollToTop()
        // While the group plays the first transport button is pause.fill; after the tap it is play.fill.
        let playPause = app.buttons.matching(NSPredicate(format: "identifier IN %@", ["pause.fill", "play.fill"])).firstMatch
        if tap(playPause, "transport pause") { shot("text-transport-paused", "transport after the pause tap") }
        if tap(playPause, "transport play") { shot("text-transport-playing", "transport after the play tap") }
        openTab("control")
        walkCardCollapsedAndFull()
    }

    // MARK: Pages

    private func walkControlPage() {
        openTab("control")
        shot("control", "Faces tab at rest")
        walkNotice("control")
        walkPreviewSource("control")
        scrollWalk("control")
        // The button rows, each brought into view.
        for (id, name, what) in [("control.send", "send", "send / sync row"), ("control.savedFaces", "faces", "on-board faces / save row")] {
            if reveal(element(id)) { shot("control-row-\(name)", "control: \(what)") } else { miss(what, "\(id) not reachable") }
        }
        for (label, name) in [("实时预览", "live"), ("清空", "clear"), ("反转", "invert")] {
            let row = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch
            if reveal(row) { shot("control-row-\(name)", "control: row with \(label)") } else { miss("control row \(label)", "control not found") }
        }
        if tap(labelled("随机"), "control: 随机") { shot("control-random", "control: after 随机") }
        // Board Expressions sheet.
        if tap(element("control.savedFaces"), "on-board faces sheet") {
            sleep(1)
            shot("faces-sheet", "Board Expressions (板上表情) sheet")
            // The sheet's toolbar folds 更多 into its overflow menu (⋯ → 更多 ›).
            if tap(labelled("更多"), "faces sheet: overflow menu") {
                shot("faces-sheet-overflow-menu", "Board Expressions: overflow menu open")
                let inner = labelled("更多")
                if inner.exists, inner.isHittable {
                    inner.tap(); sleep(1)
                    shot("faces-sheet-more-menu", "Board Expressions: 更多 submenu open")
                }
                closeMenu()
            }
            let row = app.cells.matching(NSPredicate(format: "label CONTAINS %@", "face")).firstMatch
            let anyRow = row.exists ? row : app.sheets.firstMatch.cells.element(boundBy: 2)
            if anyRow.exists, anyRow.isHittable {
                anyRow.press(forDuration: 1.2)
                sleep(1)
                shot("faces-sheet-context-menu", "Board Expressions: row context menu")
                closeMenu()
            } else {
                miss("faces row context menu", "no hittable face row in the sheet")
            }
            dismissSheet("faces sheet")
            shot("control-after-faces-sheet", "control: faces sheet closed")
        }
        // Save sheet.
        if tap(element("control.save"), "save sheet") {
            sleep(1)
            dismissKeyboardTip()
            shot("save-sheet", "Save (保存) sheet")
            scrollWalk("save-sheet", maxPages: 3)
            dismissSheet("save sheet")
            shot("control-after-save-sheet", "control: save sheet closed")
        }
        scrollToTop()
    }

    private func walkTextPage(preview: String) {
        openTab("text")
        shot("text-\(preview)", "text tab at rest, \(preview) preview")
        walkNotice("text")
        walkPreviewSource("text")
        let members = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "group.preview.member."))
        if preview == "group" {
            if members.firstMatch.waitForExistence(timeout: 3) { shot("text-group-preview", "text: group preview, \(members.count) members") } else { miss("text group preview", "no group.preview.member cells") }
        }
        if reveal(element("play.fill")) { shot("text-transport", "text: transport row") } else { miss("text transport", "play.fill not reachable") }
        let speed = app.sliders["请求速度"]
        if reveal(speed) {
            speed.adjust(toNormalizedSliderPosition: 0.4)
            sleep(1)
            shot("text-speed", "text: speed slider moved")
        } else {
            miss("text speed slider", "请求速度 not reachable")
        }
        // The mode switch asks first: shot, then cancelled.
        if preview == "group", tap(element("board.stateCard.switch"), "text mode switch") {
            sleep(1)
            shot("text-switch-confirmation", "text: mode-switch confirmation dialog")
            cancelDialog("text mode switch")
        }
        // Static text is sent only with the single-board target, so the group
        // states later in the walk start from a scrolling page.
        walkStaticText(preview: preview, send: preview == "single")
        scrollWalk("text-\(preview)")
        scrollToTop()
    }

    /// The Scrolling / Static selector: Static, its send pill and four moves
    /// (after a send, if `send`), then back to Scrolling.
    private func walkStaticText(preview: String, send: Bool) {
        let staticOption = element("text.displayMode.static")
        guard reveal(staticOption) else { miss("text Scrolling / Static selector", "text.displayMode.static not reachable"); return }
        shot("text-mode-selector-\(preview)", "text: Scrolling / Static selector")
        guard tap(staticOption, "text: Static") else { return }
        shot("text-static-\(preview)", "text: Static selected, static transport row")
        if send, tap(element("text.static.send"), "text: static send") {
            sleep(2)
            if app.alerts.count + app.sheets.count > 0 {
                shot("text-static-send-dialog", "text: static send confirmation (cancelled)")
                cancelDialog("static send")
            } else {
                shot("text-static-sent", "text: after the static send")
            }
        }
        for (label, name) in [("后退一个字", "char-back"), ("前进一个字", "char-forward"), ("上一帧", "frame-back"), ("下一帧", "frame-forward")] {
            if tap(app.buttons[label].firstMatch, "text: static \(label)") { shot("text-static-\(name)", "text: static after \(label)") }
        }
        if tap(element("text.displayMode.scrolling"), "text: back to Scrolling") {
            shot("text-scrolling-again-\(preview)", "text: Scrolling selected again")
        }
    }

    private func walkLipSyncPage() {
        openTab("lipSync")
        shot("lipsync", "lip sync tab at rest")
        walkNotice("lipSync")
        walkPreviewSource("lipSync")
        let picker = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "识别模型")).firstMatch
        if tap(picker, "lip sync: 识别模型 picker", at: Self.pickerValue) {
            shot("lipsync-model-picker", "lip sync: 识别模型 picker open")
            closeMenu()
        }
        let mapping = labelled("口型与造型")
        if tap(mapping, "lip sync: 口型与造型") {
            sleep(1)
            shot("lipsync-mouth-mapping", "lip sync: 口型与造型 page")
            scrollWalk("lipsync-mouth-mapping", maxPages: 4)
            goBack()
        }
        scrollWalk("lipsync")
        scrollToTop()
    }

    private func walkPresetLivePage() {
        openTab("presetLive")
        shot("presetlive", "preset live tab at rest")
        walkNotice("presetLive")
        walkPreviewSource("presetLive")
        let song = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "歌曲")).firstMatch
        if tap(song, "preset live: 歌曲 picker", at: Self.pickerValue) {
            shot("presetlive-song-picker", "preset live: 歌曲 picker open")
            closeMenu()
        }
        scrollWalk("presetlive")
        if tap(app.buttons["视频"].firstMatch, "preset live: 视频 segment") {
            sleep(1)
            shot("presetlive-video", "preset live: 视频 mode")
            for (label, name) in [("画面缩放", "fit"), ("转换方式", "quantize"), ("帧率", "fps")] {
                let control = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch
                if tap(control, "video: \(label) picker", at: Self.pickerValue) {
                    shot("video-picker-\(name)", "video: \(label) picker open")
                    closeMenu()
                }
            }
            scrollWalk("presetlive-video")
            if tap(app.buttons["演出"].firstMatch, "preset live: back to 演出") { shot("presetlive-performance", "preset live: 演出 mode again") }
        }
        scrollToTop()
    }

    /// The notice strip of a page whose board is in another mode, and its
    /// details popover.
    private func walkNotice(_ page: String) {
        let details = element("board.notice.details")
        guard details.waitForExistence(timeout: 2) else {
            miss("\(page) notice strip", "no notice (board.notice.details) on this page in this state")
            return
        }
        shot("\(page)-notice", "\(page): notice strip")
        if tap(details, "\(page) notice details") {
            sleep(1)
            shot("\(page)-notice-details", "\(page): notice details popover")
            closeMenu()
        }
    }

    /// The 板上 / 草稿 switch, both states, left as it was.
    private func walkPreviewSource(_ page: String) {
        let control = app.segmentedControls["board.previewSource"]
        guard reveal(control) else {
            miss("\(page) On Board / Draft switch", "board.previewSource not on this page")
            return
        }
        let onBoard = control.buttons["板上"], draft = control.buttons["草稿"]
        let wasDraft = draft.isSelected
        onBoard.tap(); sleep(1)
        shot("\(page)-preview-onboard", "\(page): preview on 板上")
        draft.tap(); sleep(1)
        shot("\(page)-preview-draft", "\(page): preview on 草稿")
        if !wasDraft { onBoard.tap(); sleep(1) }
        scrollToTop()
    }

    // MARK: Control centre sheet

    private var handle: XCUIElement { app.buttons["controlCenter.card.handle"] }

    /// The sheet's three stops, as its handle says them.
    private enum SheetStop: String {
        case collapsed = "已收起", half = "半屏", full = "全屏"
        var rank: Int { self == .collapsed ? 0 : self == .half ? 1 : 2 }
    }

    private var sheetStop: SheetStop? { (handle.value as? String).flatMap(SheetStop.init(rawValue:)) }

    /// Drags the handle until the sheet rests on `target`. A pull down from the
    /// top of the list lowers the sheet, so every scroll below checks the stop.
    private func setStop(_ target: SheetStop) {
        for _ in 0..<4 {
            guard handle.waitForExistence(timeout: 3), let now = sheetStop, now != target else { return }
            let up = target.rank > now.rank
            drag(handle, by: up ? (target == .full ? -700 : -220) : (target == .collapsed ? 900 : 300))
        }
    }

    /// The bottom of the list: the tab bar's top edge.
    private var listBottom: CGFloat {
        app.tabBars.firstMatch.exists ? app.tabBars.firstMatch.frame.minY : app.windows.firstMatch.frame.maxY
    }

    /// `target` is on screen in the sheet's list, under its row of buttons and
    /// above the tab bar.
    private func inSheetList(_ target: XCUIElement) -> Bool {
        target.exists && target.isHittable && target.frame.minY > handle.frame.maxY + 52 && target.frame.maxY < listBottom
    }

    /// Scrolls the sheet's list to its first row without pulling the sheet down:
    /// the first row (the 控制对象 menu) is the stop signal.
    private func sheetScrollToTop() {
        setStop(.full)
        for _ in 0..<10 {
            if inSheetList(element("controlCenter.controlTargetSelector")) { return }
            dragScreen(from: 0.45, to: 0.72)
            setStop(.full)
        }
    }

    /// Brings `target` into the sheet's list at the full stop, scrolling inside
    /// the sheet only.
    @discardableResult
    private func revealInSheet(_ target: XCUIElement) -> Bool {
        setStop(.full)
        if target.waitForExistence(timeout: 2), inSheetList(target) { return true }
        for _ in 0..<8 {
            dragScreen(from: 0.7, to: 0.4)
            setStop(.full)
            if inSheetList(target) { return true }
        }
        sheetScrollToTop()
        for _ in 0..<8 {
            if inSheetList(target) { return true }
            dragScreen(from: 0.7, to: 0.4)
            setStop(.full)
        }
        return inSheetList(target)
    }

    @discardableResult
    private func tapInSheet(_ target: XCUIElement, _ what: String, at dx: CGFloat = 0.5) -> Bool {
        guard revealInSheet(target) else { miss(what, "not reachable in the sheet at the full stop"); return false }
        guard target.isEnabled else { miss(what, "disabled in this state"); return false }
        target.coordinate(withNormalizedOffset: CGVector(dx: dx, dy: 0.5)).tap()
        sleep(1)
        return true
    }

    /// A line of an open menu, by the start of its label.
    private func menuLine(_ prefix: String) -> XCUIElement {
        let predicate = NSPredicate(format: "label BEGINSWITH %@", prefix)
        for query in [app.buttons, app.switches, app.menuItems] {
            let match = query.matching(predicate).firstMatch
            if match.exists { return match }
        }
        return app.buttons.matching(predicate).firstMatch
    }

    /// The round board-switch button's popup: open, pick another target, pick
    /// the first one back, a picture each time.
    private func walkBoardSwitch(back: String, other: String, at stop: String) {
        guard tap(element("controlCenter.boardSwitch"), "sheet \(stop): board-switch button") else { return }
        shot("card-switch-list-\(stop)", "sheet \(stop): board-switch list open")
        let another = menuLine(other)
        if another.exists, another.isHittable {
            another.tap(); sleep(3)
            shot("card-switch-other-\(stop)", "sheet \(stop): after picking \(other)")
            if tap(element("controlCenter.boardSwitch"), "sheet \(stop): board-switch button again") {
                shot("card-switch-list-other-\(stop)", "sheet \(stop): board-switch list with \(other) checked")
                let original = menuLine(back)
                if original.exists, original.isHittable {
                    original.tap(); sleep(3)
                    shot("card-switch-back-\(stop)", "sheet \(stop): after picking \(back) again")
                } else {
                    closeMenu()
                    miss("sheet \(stop): pick \(back) back", "no menu line starting with it")
                }
            }
        } else {
            closeMenu()
            miss("sheet \(stop): pick \(other)", "no menu line starting with it")
        }
    }

    private func walkCardCollapsedAndFull() {
        guard handle.waitForExistence(timeout: 5) else { miss("card", "no card handle"); return }
        setStop(.collapsed)
        shot("card-collapsed", "sheet collapsed")
        setStop(.half)
        shot("card-half", "sheet at the half stop")
        setStop(.full)
        shot("card-full", "sheet full")
        sheetScrollToTop()
        scrollWalk("card", maxPages: 6)
        setStop(.collapsed)
    }

    /// The sheet at all three stops with a group as the control target: the
    /// toolbar, the board-switch popup, the target menu and every control of
    /// the list, each opened where it can be reached.
    private func walkCard() {
        guard handle.waitForExistence(timeout: 5) else { miss("card", "no card handle"); return }
        setStop(.collapsed)
        shot("card-collapsed", "sheet collapsed (row of buttons)")
        if tap(element("controlCenter.toolbar.color"), "sheet toolbar colour") {
            sleep(1)
            shot("card-toolbar-color", "sheet toolbar: colour menu/popover")
            closeMenu()
        }
        if tap(element("controlCenter.toolbar.mode"), "sheet toolbar auto mode") {
            sleep(1)
            shot("card-toolbar-mode", "sheet toolbar: after auto-mode tap")
            if app.alerts.count + app.sheets.count > 0 { cancelDialog("auto mode") } else if element("controlCenter.toolbar.mode").isHittable {
                element("controlCenter.toolbar.mode").tap(); sleep(1)
                shot("card-toolbar-mode-back", "sheet toolbar: auto mode back off")
            }
        }
        // The popup lists every saved board and group; from a group, pick a
        // board and then the group again.
        walkBoardSwitch(back: "Test · 3 boards", other: "Test board 2", at: "collapsed")

        setStop(.half)
        shot("card-half", "sheet at the half stop")
        if tap(element("controlCenter.controlTargetSelector"), "sheet half: control target menu") {
            sleep(1)
            shot("card-target-menu-half", "sheet half: control target menu open")
            closeMenu()
        }

        setStop(.full)
        shot("card-full", "sheet at the full stop")
        walkBoardSwitch(back: "Test · 3 boards", other: "Test board 2", at: "full")
        setStop(.full)
        sheetScrollToTop()
        if tap(element("controlCenter.controlTargetSelector"), "sheet full: control target menu") {
            sleep(1)
            shot("card-target-menu", "sheet full: control target menu open (one line per board and group)")
            closeMenu()
        }
        scrollWalk("card", maxPages: 6)

        // Every control, one at a time.
        if revealInSheet(element("controlCenter.groupStatus")) { shot("card-group-row", "sheet: group row") } else { miss("sheet group row", "controlCenter.groupStatus not reachable") }
        // Show numbers (识别编号) is a switch; it turns itself off after 3 s.
        if tapInSheet(app.switches["group.showNumbers"].firstMatch, "sheet: 识别编号 (Show numbers) switch", at: 0.92) {
            shot("card-show-numbers", "sheet: right after switching Show numbers on")
            sleep(4)
            shot("card-show-numbers-later", "sheet: 4 s later, Show numbers off by itself")
        }
        if tapInSheet(element("controlCenter.editGroup"), "sheet: 编辑组") {
            sleep(1)
            shot("card-edit-group-sheet", "sheet: group editor sheet")
            scrollWalk("card-edit-group-sheet", maxPages: 3)
            dismissSheet("group editor sheet")
            setStop(.full)
            shot("card-after-edit-group", "sheet: group editor closed")
        }
        walkSheetSettingsControls()
        // Add board is not a control of the sheet: the target menu offers 新建/管理 only.
        sheetScrollToTop()
        if tap(element("controlCenter.controlTargetSelector"), "sheet: target menu for add board") {
            sleep(1)
            let addBoard = labelled("添加璃奈板…")
            if addBoard.exists, addBoard.isHittable {
                addBoard.tap(); sleep(2)
                shot("card-add-board-sheet", "sheet: add-board sheet")
                dismissSheet("add-board sheet")
            } else {
                closeMenu()
                miss("sheet add-board sheet", "the sheet and its target menu offer no 添加璃奈板… (it is on Settings)")
            }
        }
        setStop(.full)
        // 多板播放 goes to the Text tab.
        if tapInSheet(element("controlCenter.playOnGroup"), "sheet: 多板播放") {
            sleep(2)
            shot("card-group-play", "after 多板播放: Text tab")
            openTab("control")
            setStop(.full)
        }
        if tapInSheet(element("controlCenter.backToSingle"), "sheet: 切回单板") {
            sleep(2)
            shot("card-single", "sheet: after 切回单板")
            sheetScrollToTop()
            scrollWalk("card-single", maxPages: 6)
        }
        setStop(.collapsed)
        shot("card-collapsed-again", "sheet collapsed again")
    }

    /// Brightness, colour, pickers and the auto-switch interval.
    private func walkSheetSettingsControls() {
        let brightness = app.sliders["controlCenter.brightness"]
        if revealInSheet(brightness) {
            brightness.adjust(toNormalizedSliderPosition: 0.5)
            sleep(1)
            shot("card-brightness", "sheet: brightness slider moved")
        } else { miss("sheet brightness", "controlCenter.brightness not reachable") }
        if tapInSheet(element("controlCenter.colorWell"), "sheet: colour well", at: 0.95) {
            sleep(1)
            shot("card-color-picker", "sheet: system colour picker")
            dismissSheet("colour picker", quiet: true)
            setStop(.full)
        }
        for (id, name) in [("controlCenter.palettePicker", "palette"), ("controlCenter.colorPicker", "color")] {
            if tapInSheet(element(id), "sheet: \(name) picker", at: Self.pickerValue) {
                shot("card-picker-\(name)", "sheet: \(name) picker open")
                closeMenu()
                setStop(.full)
            }
        }
        let interval = app.sliders["controlCenter.autoInterval"]
        if revealInSheet(interval) { shot("card-mode-section", "sheet: mode section, auto-switch interval") } else { miss("sheet mode section", "controlCenter.autoInterval not reachable") }
    }

    /// A row picker opens from its trailing value, not its title.
    private static let pickerValue: CGFloat = 0.85

    // MARK: Settings

    private func walkSettings() {
        openTab("settings")
        shot("settings", "settings at rest")
        scrollWalk("settings")
        scrollToTop()
        if tap(element("settings.configBoardPicker"), "settings: board picker") {
            sleep(1)
            shot("settings-board-picker", "settings: which-board picker")
            closeMenu()
        }
        category("connection") {
            let more = self.app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "connection.boardMore.")).firstMatch
            if self.tap(more, "connection: board ⋯ menu") {
                self.shot("connection-board-menu", "connection: board row menu")
                let forget = self.app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "忘记")).firstMatch
                if forget.exists, forget.isHittable {
                    forget.tap(); sleep(1)
                    self.shot("connection-forget-dialog", "connection: forget confirmation (cancelled)")
                    self.cancelDialog("forget board")
                } else { self.closeMenu() }
            }
            let add = self.labelled("添加璃奈板…")
            if self.tap(add, "connection: 添加璃奈板…") {
                sleep(2)
                self.shot("connection-add-board", "connection: add-board sheet")
                self.scrollWalk("connection-add-board", maxPages: 4)
                self.dismissSheet("add-board sheet")
            }
        }
        category("groups") {
            let row = self.app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Test · 3 boards")).firstMatch
            let cell = row.exists ? row : self.app.cells.matching(NSPredicate(format: "label CONTAINS %@", "Test · 3 boards")).firstMatch
            if self.tap(cell, "groups: Test · 3 boards") {
                sleep(1)
                self.shot("groups-editor", "group editor")
                // 模式 is a segmented 拼接 / 镜像 control, shown above; tapping it would change the group.
                let more = self.app.buttons.matching(NSPredicate(format: "label IN %@", ["更多", "More"])).firstMatch
                if more.exists, more.isHittable {
                    more.tap(); sleep(1)
                    self.shot("groups-editor-more", "group editor: actions menu")
                    self.closeMenu()
                }
                if self.tap(self.labelled("添加板子"), "group editor: 添加板子") {
                    sleep(1)
                    self.shot("groups-editor-add", "group editor: add-board sheet")
                    self.dismissSheet("group add board")
                }
                self.scrollWalk("groups-editor", maxPages: 4)
                self.goBack()
            }
            if self.tap(self.element("groups.create"), "groups: create") {
                sleep(1)
                self.dismissKeyboardTip()
                self.shot("groups-create", "groups: new-group row (cancelled)")
                let cancel = self.app.buttons["取消"].firstMatch
                if cancel.exists, cancel.isHittable { cancel.tap(); sleep(1) } else { self.dismissSheet("create group") }
            }
        }
        category("board") {
            let field = self.app.textFields["璃奈板名称"]
            if self.reveal(field) {
                self.shot("board-rename-field", "board info: rename field")
                field.tap(); sleep(1)
                self.dismissKeyboardTip()
                self.shot("board-rename-editing", "board info: rename field focused (nothing typed)")
                self.dismissKeyboard()
            } else { self.miss("board rename field", "璃奈板名称 text field not reachable") }
            let reboot = self.app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "重启")).firstMatch
            if self.tap(reboot, "board info: 重启") {
                sleep(1)
                self.shot("board-reboot-dialog", "board info: reboot confirmation (cancelled)")
                self.cancelDialog("reboot")
            }
            let clear = self.app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "清空")).firstMatch
            if self.tap(clear, "board info: 清空用户表情") {
                sleep(1)
                self.shot("board-clear-faces-dialog", "board info: clear faces confirmation (cancelled, never confirmed)")
                self.cancelDialog("clear faces")
            }
        }
        category("network") {
            let transport = self.app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "连接方式")).firstMatch
            if self.tap(transport, "network: 连接方式 picker", at: Self.pickerValue) {
                self.shot("network-transport-picker", "network: 连接方式 picker open")
                self.closeMenu()
            }
            let mode = self.element("network.mode")
            let modeButton = mode.exists && mode.elementType == .button ? mode
                : self.app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "模式")).firstMatch
            if self.tap(modeButton, "network: 模式 picker", at: Self.pickerValue) {
                self.shot("network-mode-picker", "network: Wi-Fi 模式 picker open")
                self.closeMenu()
            }
        }
        category("debug") {
            let workspace = self.app.segmentedControls["debug.workspace"]
            if workspace.waitForExistence(timeout: 3) {
                for (label, name) in [("概览", "overview"), ("测试", "test"), ("原始数据", "raw"), ("终端", "terminal")] {
                    let segment = workspace.buttons[label]
                    if segment.exists { segment.tap(); sleep(1)
                        self.shot("debug-\(name)", "debug tools: \(label) tab")
                        if label == "测试" {
                            let pattern = self.app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "图案")).firstMatch
                            if self.tap(pattern, "debug: 图案 picker", at: Self.pickerValue) { self.shot("debug-pattern-picker", "debug: 图案 picker open"); self.closeMenu() }
                        }
                        self.scrollWalk("debug-\(name)", maxPages: 4)
                        self.scrollToTop()
                    } else { self.miss("debug tab \(label)", "segment not found") }
                }
                workspace.buttons["概览"].tap()
            } else { self.miss("debug tabs", "debug.workspace not found") }
        }
        category("application") {
            let language = self.app.buttons.matching(NSPredicate(format: "label CONTAINS %@ OR label CONTAINS %@", "语言", "Language")).firstMatch
            if self.tap(language, "general: language picker", at: Self.pickerValue) {
                self.shot("general-language-picker", "general: language picker open")
                self.closeMenu()
            }
        }
        category("about") {}
        category("log") {
            for (id, what) in [("debugLog.filter", "filter menu"), ("debugLog.share", "share menu"), ("debugLog.board", "board picker")] {
                if self.tap(self.element(id), "logs: \(what)") {
                    sleep(1)
                    self.shot("log-\(id.split(separator: ".").last!)", "logs: \(what) open")
                    self.closeMenu()
                    self.dismissSheet("logs \(what)", quiet: true)
                }
            }
            let row = self.element("debugLog.row")
            if row.waitForExistence(timeout: 3) {
                row.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 1.2); sleep(1)
                self.shot("log-row-context-menu", "logs: row context menu")
                self.closeMenu()
            } else { self.miss("log row context menu", "no debugLog.row") }
        }
    }

    /// Opens a Settings category, shoots it at rest and every scroll
    /// position, runs `extra`, and goes back to the list.
    private func category(_ id: String, _ extra: () -> Void) {
        openTab("settings")
        let button = element("settings.category.\(id)")
        guard tap(button, "settings category \(id)") else { return }
        sleep(1)
        shot("settings-\(id)", "settings: \(id) page")
        extra()
        scrollToTop()
        scrollWalk("settings-\(id)", maxPages: 6)
        goBack()
    }

    // MARK: Primitives

    private func launch(boards: Int, tab: String, play: Bool = false, state: String, tag: String) {
        setState(state, tag: tag)
        app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN", "-initialTab", tab,
                               "-disableStarAnimation", "YES", "-seedTestGroups", "YES", "-connectTestBoards", "YES",
                               "-saveTestBoards", "YES", "-testBoardPort", "15370", "-testBoardCount", "\(boards)", "-testGroupName", "Test · 3 boards",
                               "-playTestGroup", play ? "YES" : "NO"]
        app.launch()
        addUIInterruptionMonitor(withDescription: "system alert") { [self] alert in
            shot("system-alert", "system permission alert (declined)")
            for label in ["不允许", "Don’t Allow", "Don't Allow"] where alert.buttons[label].exists {
                alert.buttons[label].tap()
                return true
            }
            return false
        }
        if !element("app.content").waitForExistence(timeout: 30) { miss("launch", "no first page in 30 s") }
        let boot = element("boot.loader")
        _ = boot.waitForNonExistence(timeout: 20)
        sleep(play ? 8 : 5)
    }

    private func setState(_ state: String, tag: String) {
        self.state = state
        self.stateTag = tag
    }

    /// The tab's name in descriptions: the first tab (`tab.control`) is "Faces".
    private func tabName(_ id: String) -> String { id == "control" ? "Faces" : id }

    private func element(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }

    /// A button whose label starts with `label` (chips read "清空、清空").
    private func labelled(_ label: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch
    }

    private func shot(_ name: String, _ what: String) {
        Self.step += 1
        let safe = "\(name)-\(stateTag)".map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" }
        let file = String(format: "%03d-", Self.step) + String(safe) + ".png"
        let data = XCUIScreen.main.screenshot().pngRepresentation
        do {
            try data.write(to: URL(fileURLWithPath: "\(directory)/\(file)"))
            Self.entries.append((file, "\(state): \(what)"))
        } catch {
            miss("screenshot \(file)", "\(error)")
        }
        if ProcessInfo.processInfo.environment["WALK_TREE"] == "1" {
            try? FileManager.default.createDirectory(atPath: "\(directory)/trees", withIntermediateDirectories: true)
            try? app.debugDescription.write(toFile: "\(directory)/trees/\(file).txt", atomically: true, encoding: .utf8)
        }
    }

    private func miss(_ what: String, _ why: String) {
        Self.misses.append((state, what, why))
    }

    private func openTab(_ id: String) {
        let button = element("tab.\(id)")
        if button.waitForExistence(timeout: 15) { button.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() } else { miss("tab \(id)", "tab button not found") }
        sleep(1)
    }

    /// Scrolls `target` into view (up, then down) unless it is hittable.
    @discardableResult
    private func reveal(_ target: XCUIElement, swipes: Int = 8) -> Bool {
        if target.waitForExistence(timeout: 2), target.isHittable, !underCard(target) { return true }
        for _ in 0..<swipes {
            dragScreen(from: 0.62, to: 0.32)
            if target.exists, target.isHittable, !underCard(target) { return true }
        }
        for _ in 0..<(swipes * 2) {
            dragScreen(from: 0.3, to: 0.6)
            if target.exists, target.isHittable, !underCard(target) { return true }
        }
        return target.exists && target.isHittable
    }

    /// The collapsed card covers the bottom of the page.
    private func underCard(_ target: XCUIElement) -> Bool {
        guard handle.exists, handle.value as? String == "已收起" else { return false }
        return target.frame.maxY > handle.frame.minY && !target.identifier.hasPrefix("controlCenter.")
    }

    /// Taps `target` after revealing it; records a miss and returns false
    /// if it is not there, not hittable or disabled.
    @discardableResult
    private func tap(_ target: XCUIElement, _ what: String, at dx: CGFloat = 0.5) -> Bool {
        // Rows of a lazy list exist only once scrolled to: reveal before giving up.
        guard target.waitForExistence(timeout: 2) || reveal(target) else { miss(what, "not found"); return false }
        if !reveal(target) {
            // Exists on screen but reports not hittable (a small button inside
            // a larger control): tap its centre if that is visible and clear of the card.
            let window = app.windows.firstMatch.frame
            guard target.exists, window.contains(CGPoint(x: target.frame.midX, y: target.frame.midY)), !underCard(target) else {
                miss(what, "found but not hittable"); return false
            }
        }
        guard target.isEnabled else { miss(what, "disabled in this state"); return false }
        target.coordinate(withNormalizedOffset: CGVector(dx: dx, dy: 0.5)).tap()
        sleep(1)
        return true
    }

    private func dragScreen(from: CGFloat, to: CGFloat) {
        let window = app.windows.firstMatch
        let start = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: from))
        start.press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: to)),
                    withVelocity: .fast, thenHoldForDuration: 0.1)
    }

    private func drag(_ handle: XCUIElement, by distance: CGFloat) {
        let start = handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 0, dy: distance)),
                    withVelocity: .slow, thenHoldForDuration: 0.2)
        sleep(1)
    }

    /// What is on screen, to tell when a scroll stopped moving.
    private func signature() -> String {
        guard let root = try? app.snapshot() else { return UUID().uuidString }
        var parts: [String] = []
        var stack = [root]
        while let node = stack.popLast() {
            if node.elementType == .staticText || node.elementType == .button {
                parts.append("\(node.label)@\(Int(node.frame.minY))")
            }
            stack.append(contentsOf: node.children)
        }
        return parts.joined(separator: "|")
    }

    /// One shot per screenful down to the bottom of the page.
    private func scrollWalk(_ name: String, maxPages: Int = 8) {
        var last = signature()
        for page in 1...maxPages {
            dragScreen(from: 0.66, to: 0.26)
            sleep(1)
            let now = signature()
            if now == last {
                shot("\(name)-bottom", "\(name): scrolled to the bottom")
                return
            }
            shot("\(name)-scroll\(page)", "\(name): scrolled \(page) screenful(s)")
            last = now
        }
        shot("\(name)-bottom", "\(name): scrolled \(maxPages) screenfuls (page longer)")
    }

    private func scrollToTop() {
        for _ in 0..<10 { dragScreen(from: 0.3, to: 0.75) }
    }

    /// Closes an open menu or popover without choosing anything.
    private func closeMenu() {
        for region in [app.otherElements["PopoverDismissRegion"].firstMatch, app.buttons["PopoverDismissRegion"].firstMatch]
        where region.exists && region.isHittable {
            region.tap(); sleep(1); return
        }
        // A menu without a dismiss region closes on a tap outside it: the
        // window's 3 pt left margin, outside every list row, card and menu.
        app.windows.firstMatch.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 3, dy: app.windows.firstMatch.frame.height * 0.55)).tap()
        sleep(1)
    }

    /// Cancels a confirmation dialog or alert; never confirms.
    private func cancelDialog(_ what: String) {
        let cancel = NSPredicate(format: "label IN %@", ["取消", "Cancel"])
        for container in [app.alerts.firstMatch, app.sheets.firstMatch] where container.exists {
            let button = container.buttons.matching(cancel).firstMatch
            if button.exists { button.tap(); sleep(1); return }
        }
        let button = app.buttons.matching(cancel).firstMatch
        if button.exists, button.isHittable { button.tap(); sleep(1); return }
        closeMenu()
        if app.alerts.count > 0 { miss("\(what) dialog", "no 取消 button; left by tapping outside") }
    }

    /// Closes a sheet with its own close/cancel button, else by swiping it down.
    private func dismissSheet(_ what: String, quiet: Bool = false) {
        let labels = ["取消", "完成", "关闭", "Cancel", "Done", "Close"]
        for bar in app.navigationBars.allElementsBoundByIndex.reversed() {
            let button = bar.buttons.matching(NSPredicate(format: "label IN %@", labels)).firstMatch
            if button.exists, button.isHittable { button.tap(); sleep(1); return }
        }
        if quiet { return }
        // A panel sheet (保存表情) carries its own 取消 below the form.
        let cancel = app.buttons["取消"].firstMatch
        if cancel.exists, cancel.isHittable { cancel.tap(); sleep(1); return }
        let start = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12))
        start.press(forDuration: 0.05, thenDragTo: app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98)),
                    withVelocity: .fast, thenHoldForDuration: 0)
        sleep(1)
    }

    /// The simulator's first-keyboard tip ("Speed up your typing…") covers
    /// the keyboard once: shot, then closed with its Continue button.
    private func dismissKeyboardTip() {
        let tip = app.buttons.matching(NSPredicate(format: "label IN %@", ["Continue", "继续"])).firstMatch
        if tip.waitForExistence(timeout: 1), tip.isHittable {
            shot("keyboard-tip", "system keyboard tip (closed with Continue)")
            tip.tap(); sleep(1)
        }
    }

    private func dismissKeyboard() {
        guard app.keyboards.firstMatch.exists else { return }
        // Tap a neutral spot: the navigation bar title area.
        app.navigationBars.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        sleep(1)
        if app.keyboards.firstMatch.exists { miss("keyboard", "still up after tapping the title") }
    }

    private func goBack() {
        let bar = app.navigationBars.firstMatch
        let back = bar.buttons.element(boundBy: 0)
        if back.exists, back.isHittable { back.tap(); sleep(1) } else { miss("back", "no back button in \(bar.identifier)") }
    }

    // MARK: Index

    private func writeIndex() {
        var text = "# iPhone menu walk\n\nEach PNG, in order, with the step that produced it.\n\n"
        text += "| PNG | Step |\n|---|---|\n"
        for entry in Self.entries { text += "| [\(entry.file)](\(entry.file)) | \(entry.what) |\n" }
        text += "\n## Could not reach\n\n"
        if Self.misses.isEmpty { text += "Nothing.\n" }
        for item in Self.misses { text += "- \(item.state): \(item.what): \(item.why)\n" }
        try? text.write(toFile: "\(directory)/index.md", atomically: true, encoding: .utf8)
    }
}
#endif
