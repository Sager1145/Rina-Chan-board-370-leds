import SwiftUI
import RinaCore

/// The "Show numbers" switch of a group, the same wherever it is offered.
/// On while the group's boards show their position numbers: it goes off by
/// itself after three seconds, or as soon as no board shows one.
struct GroupNumbersToggle: View {
    let group: BoardGroup
    /// The row is offered for the control target: the numbers end when the
    /// group stops being it.
    var whileTargeted = false

    @Environment(BoardGroupPlayback.self) private var playback

    var body: some View {
        let isOn = playback.isShowingNumbers(group.id)
        let refusal = playback.numbersRefusal(for: group)
        VStack(alignment: .leading, spacing: 4) {
            Toggle(isOn: Binding(
                get: { isOn },
                set: { wanted in
                    if wanted {
                        playback.showNumbers(for: group, whileTargeted: whileTargeted)
                    } else {
                        playback.hideNumbers(for: group.id)
                    }
                }
            )) {
                Label("识别编号", systemImage: "number.circle")
            }
            .disabled(!isOn && refusal != nil)
            .accessibilityIdentifier("group.showNumbers")
            if !isOn, let refusal {
                Text(Self.note(for: refusal))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("group.showNumbers.note")
            }
        }
    }

    static func note(for refusal: GroupNumberDirector.Refusal) -> String {
        switch refusal {
        case .playing: return String(localized: "文字播放中不能显示编号，请先停止。")
        case .noBoards: return String(localized: "没有可以显示编号的已连接面板。")
        }
    }
}
