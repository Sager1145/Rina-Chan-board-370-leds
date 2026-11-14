import SwiftUI
import RinaCore

/// Rename, reorder, gap, and membership editor for one `BoardGroup`
/// (BOARD_GROUP_SPEC.md §3). Playing is the Text tab's job; this page only
/// points the control target at the group and goes there.
struct BoardGroupEditorView: View {
    let groupID: UUID
    /// Set by the Control Center, whose sheets would otherwise stay up over
    /// the Text tab: closes every one of them, which `dismiss` cannot.
    var onPlayed: (() -> Void)?
    /// Duo Settings replaces its detail page in place to retain both columns.
    var onReturn: (() -> Void)?

    @Environment(BoardGroupStore.self) private var store
    @Environment(BoardGroupCoordinator.self) private var coordinator
    @Environment(BoardSessionStore.self) private var sessions
    @Environment(AppRouter.self) private var router
    @Environment(\.editMode) private var editMode
    @Environment(\.duoWorkspace) private var duoWorkspace
    @Environment(\.foldedDuo) private var foldedDuo
    @Environment(\.dismiss) private var dismiss
    @Environment(BoardSelectionStore.self) private var selectionStore
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var nameDraft = ""
    @State private var isIdentifying = false
    /// App state, so the add-board list outlives a rebuild of this view.
    /// Keyed by this editor instance: another editor of the same group, or its
    /// binding writing `false`, must not close this one's list.
    @State private var generatedInstanceID = UUID()
    /// Lets a test know which editor's add-board list it opens.
    @Environment(\.groupEditorInstanceOverride) private var instanceIDOverride
    private var editorInstanceID: UUID { instanceIDOverride ?? generatedInstanceID }
    private var isPresentingAddSheet: Bool {
        get { router.addingMember?.editor == editorInstanceID }
        nonmutating set {
            if newValue {
                router.addingMember = .init(editor: editorInstanceID, group: groupID)
            } else if router.addingMember?.editor == editorInstanceID {
                router.addingMember = nil
            }
        }
    }
    @State private var errorMessage: String?
    private var keepsActionsInMenu: Bool { duoWorkspace || foldedDuo || onReturn != nil }

    private var group: BoardGroup? {
        store.groups.first { $0.id == groupID }
    }

    /// True while this group owns playback (or is starting it), during which
    /// layout edits (mode, reorder, gaps, membership) must be blocked — after
    /// they'd bump `layoutRevision`, the coordinator's pause/resume/step/
    /// speed/resync calls silently no-op while the boards keep the old
    /// layout (BOARD_GROUP_SPEC.md §3). Renaming and identify stay allowed.
    private func isLocked(_ group: BoardGroup) -> Bool {
        coordinator.isLayoutLocked(group: group)
    }

    var body: some View {
        Group {
            if let group {
                editor(for: group)
            } else {
                ContentUnavailableView("多板组已删除", systemImage: "square.stack.3d.up.slash")
            }
        }
        .navigationTitle(group?.name ?? String(localized: "多板组"))
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(keepsActionsInMenu)
        .errorAlert($errorMessage)
        // On the editor's own container, not on its lazy list.
        .sheet(isPresented: Binding(get: { isPresentingAddSheet && group != nil }, set: { isPresentingAddSheet = $0 })) {
            NavigationStack {
                if let group { addMemberSheet(group: group) }
            }
        }
        .onAppear {
            if let group { nameDraft = group.name }
        }
        .onDisappear {
            commitName()
            guard isIdentifying else { return }
            isIdentifying = false
            // N4: the loop must stop even if the group was deleted out from
            // under this screen while it was open — `stopIdentifyLoop()`
            // cancels the polling task unconditionally, with no group needed.
            if let group {
                coordinator.stopIdentifyLoop(for: group)
            } else {
                coordinator.stopIdentifyLoop()
            }
        }
    }

    @ViewBuilder
    private func editor(for group: BoardGroup) -> some View {
        List {
            if keepsActionsInMenu {
                Section {
                    Button {
                        if let onReturn { onReturn() } else { dismiss() }
                    } label: { Label("多板组", systemImage: "chevron.left") }
                    EditButton().accessibilityIdentifier("groups.editMode")
                }
            }
            Section {
                TextField("组名称", text: $nameDraft)
                    .onSubmit { commitName(keepingRefusedDraft: true) }
            } header: {
                Text("名称")
            } footer: {
                if nameIsTaken {
                    Text(BoardGroupStore.message(for: .duplicateName))
                        .foregroundStyle(.red)
                        .accessibilityIdentifier("groups.name.error")
                }
            }

            Section("模式") {
                Picker("模式", selection: modeBinding(group)) {
                    Text("拼接").tag(BoardGroup.Mode.stitched)
                    Text("镜像").tag(BoardGroup.Mode.mirror)
                }
                .rinaSegmentedRow()
                .disabled(isLocked(group))
            }

            Section {
                if group.members.isEmpty {
                    Text("还没有面板。点击下方“添加板子”。")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(Array(group.members.enumerated()), id: \.element.physicalBoardID) { index, member in
                        memberRow(group: group, member: member, slot: index, locked: isLocked(group))
                    }
                    .onMove(perform: isLocked(group) ? nil : { offsets, destination in
                        moveMembers(group: group, offsets: offsets, destination: destination)
                    })
                }
            } header: {
                Text("面板（\(group.members.count)/\(BoardGroup.maxMembers)）")
            } footer: {
                if group.members.count >= BoardGroup.maxMembers {
                    Text("已达到 5 块面板上限。")
                } else if isLocked(group) {
                    Text("播放中不能修改布局，请先停止。")
                }
            }

            if group.mode == .stitched, group.members.count > 1 {
                Section {
                    ForEach(Array(group.gapsAfter.enumerated()), id: \.offset) { index, gap in
                        Stepper(
                            String(localized: "\(index + 1)–\(index + 2) 间隙：\(gap) 列"),
                            value: gapBinding(group: group, slot: index),
                            in: 0...BoardGroup.maxGap
                        )
                        .disabled(isLocked(group))
                    }
                } header: {
                    Text("间隔（拼接模式）")
                } footer: {
                    if isLocked(group) {
                        Text("播放中不能修改布局，请先停止。")
                    }
                }
            }

            Section {
                Button {
                    isPresentingAddSheet = true
                } label: {
                    Label("添加板子", systemImage: "plus.circle")
                }
                .disabled(group.members.count >= BoardGroup.maxMembers || isLocked(group))

                Button {
                    toggleIdentify(group: group)
                } label: {
                    SwapLabel(isIdentifying ? "停止识别编号" : "识别编号",
                              systemImage: isIdentifying ? "stop.circle" : "number.circle")
                }
                .disabled(group.members.isEmpty)

                // Playback lives on the Text tab, which already drives the
                // targeted group; this only points it at this group.
                Button {
                    selectionStore.target = .group(group.id)
                    router.selectedTab = .text
                    onPlayed?()
                } label: {
                    Label("在文字页播放此组", systemImage: "play.circle")
                }
                .disabled(group.members.isEmpty)
            }
        }
        .rinaTranslucentRows()
        .listSectionSpacing(.compact)
        .rinaScrollBackground()
        .toolbar {
            if !keepsActionsInMenu {
                MenuToolbarItem(placement: .primaryAction) {
                    EditButton().accessibilityIdentifier("groups.editMode")
                }
            }
        }
    }

    // MARK: - Member row

    @ViewBuilder
    private func memberRow(group: BoardGroup, member: BoardGroup.Member, slot: Int, locked: Bool) -> some View {
        let status = coordinator.status(for: member)
        let connection = coordinator.session(for: member)?.connection
        let nameAndStatus = VStack(alignment: .leading, spacing: 2) {
            Text("\(slot + 1). \(displayName(for: member))")
            HStack(spacing: 6) {
                Text(BoardGroupStatusFormatting.text(status))
                    .foregroundStyle(BoardGroupStatusFormatting.color(status))
                if let connection, connection.batteryReading != nil {
                    BoardBatteryLabel(reading: connection.batteryReading,
                                      charging: connection.isBatteryCharging,
                                      connectionState: connection.connectionState)
                        .foregroundStyle(.secondary)
                }
                BoardModeBadge(boardID: member.physicalBoardID)
            }
            .font(.caption)
        }
        let reorderButtons = HStack(spacing: 4) {
            Button {
                moveMember(group: group, slot: slot, delta: -1)
            } label: {
                Image(systemName: "chevron.up")
            }
            .disabled(locked || slot == 0)
            .accessibilityLabel("左移")
            Button {
                moveMember(group: group, slot: slot, delta: 1)
            } label: {
                Image(systemName: "chevron.down")
            }
            .disabled(locked || slot == group.members.count - 1)
            .accessibilityLabel("右移")
        }
        .buttonStyle(.borderless)

        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) {
                    nameAndStatus
                    reorderButtons
                }
            } else {
                HStack(spacing: 12) {
                    nameAndStatus
                    Spacer()
                    reorderButtons
                }
            }
        }
        .swipeActions {
            if !locked {
                Button(role: .destructive) {
                    store.removeMember(groupID: group.id, physicalBoardID: member.physicalBoardID)
                } label: {
                    Label("移除", systemImage: "trash")
                }
            }
        }
    }

    private func displayName(for member: BoardGroup.Member) -> String {
        coordinator.session(for: member)?.connection.deviceName ?? member.displayName
    }

    // MARK: - Add member sheet

    private var availableSessions: [BoardSession] {
        guard let group else { return [] }
        let existing = Set(group.members.map(\.physicalBoardID))
        return sessions.sessions.filter { session in
            guard let identity = session.connection.boardIdentity, !existing.contains(identity) else { return false }
            return session.connection.connectionState == .connected
        }
    }

    @ViewBuilder
    private func addMemberSheet(group: BoardGroup) -> some View {
        List {
            if group.members.count >= BoardGroup.maxMembers {
                Section {
                    Text("多板组最多支持 5 块面板，已达到上限。")
                        .foregroundStyle(.secondary)
                }
            } else if availableSessions.isEmpty {
                Section {
                    Text("没有可添加的已连接面板。先在连接设置里连接更多面板。")
                        .foregroundStyle(.secondary)
                }
            } else {
                Section {
                    ForEach(availableSessions) { session in
                        Button {
                            addMember(group: group, session: session)
                        } label: {
                            Text(session.connection.deviceName ?? session.name)
                        }
                    }
                }
            }
        }
        .navigationTitle("添加板子")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            MenuToolbarItem(placement: .cancellationAction) {
                Button("关闭窗口") { isPresentingAddSheet = false }
            }
        }
    }

    private func addMember(group: BoardGroup, session: BoardSession) {
        // A sheet opened before playback started can still be confirmed
        // after the layout lock engages.
        guard !isLocked(group), let identity = session.connection.boardIdentity else { return }
        let member = BoardGroup.Member(
            physicalBoardID: identity,
            displayName: session.connection.deviceName ?? session.name,
            // Snapshot every saved-board id this session is reachable by, so
            // `GroupAutoConnector` can dial it directly later without the
            // user having manually connected it first (user bug: "多板组同步
            // 功能没有生效").
            knownBoardIDs: session.knownIdentifiers
        )
        do {
            try store.addMember(groupID: group.id, member: member)
            isPresentingAddSheet = false
        } catch {
            errorMessage = String(localized: "添加失败：\(error.rinaUserMessage)")
        }
    }

    // MARK: - Bindings / actions

    /// The draft is another group's name (case- and whitespace-insensitive).
    private var nameIsTaken: Bool {
        let trimmed = nameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && store.isNameTaken(trimmed, excluding: groupID)
    }

    /// A taken name is refused: the message stays under the field while the
    /// draft is kept on submit, and the stored name is put back on leaving.
    private func commitName(keepingRefusedDraft: Bool = false) {
        guard let group = store.groups.first(where: { $0.id == groupID }) else { return }
        let trimmed = nameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            nameDraft = group.name
            return
        }
        if nameIsTaken {
            if !keepingRefusedDraft { nameDraft = group.name }
            return
        }
        nameDraft = trimmed
        if trimmed != group.name { try? store.rename(id: group.id, to: trimmed) }
    }

    private func modeBinding(_ group: BoardGroup) -> Binding<BoardGroup.Mode> {
        Binding(
            get: { group.mode },
            set: { store.setMode(id: group.id, mode: $0) }
        )
    }

    private func gapBinding(group: BoardGroup, slot: Int) -> Binding<Int> {
        Binding(
            get: { group.gapsAfter[safe: slot] ?? 0 },
            set: { newValue in
                do {
                    try store.setGap(groupID: group.id, afterSlot: slot, columns: newValue)
                } catch {
                    errorMessage = String(localized: "设置间隔失败：\(error.rinaUserMessage)")
                }
            }
        )
    }

    private func moveMembers(group: BoardGroup, offsets: IndexSet, destination: Int) {
        // `List.onMove` gives a batch move; a single-member drag is the only
        // shape the store's `moveMember(from:to:)` needs to handle here.
        guard let from = offsets.first else { return }
        let to = destination > from ? destination - 1 : destination
        guard from != to else { return }
        store.moveMember(groupID: group.id, from: from, to: to)
    }

    private func moveMember(group: BoardGroup, slot: Int, delta: Int) {
        let target = slot + delta
        guard group.members.indices.contains(target) else { return }
        store.moveMember(groupID: group.id, from: slot, to: target)
    }

    private func toggleIdentify(group: BoardGroup) {
        isIdentifying.toggle()
        if isIdentifying {
            coordinator.startIdentifyLoop(for: group)
        } else {
            coordinator.stopIdentifyLoop(for: group)
        }
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

#Preview {
    let store = BoardGroupStore()
    let group = store.create(name: "客厅拼接屏")
    let sessions = BoardSessionStore()
    let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)
    return NavigationStack {
        BoardGroupEditorView(groupID: group.id)
    }
    .environment(store)
    .environment(coordinator)
    .environment(sessions)
    .environment(BoardRuntimeStore(sessions: sessions, groups: store, coordinator: coordinator,
                                   isInSyncedAuto: { _ in false }))
    .environment(BoardSelectionStore(groups: store, sessions: sessions, boards: BoardStore(), lastBoardID: nil))
    .environment(AppRouter())
}

private struct GroupEditorInstanceOverrideKey: EnvironmentKey {
    static let defaultValue: UUID? = nil
}

extension EnvironmentValues {
    var groupEditorInstanceOverride: UUID? {
        get { self[GroupEditorInstanceOverrideKey.self] }
        set { self[GroupEditorInstanceOverrideKey.self] = newValue }
    }
}
