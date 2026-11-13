import SwiftUI
import RinaCore

/// Where one board does not have the settings asked of it, on the row that
/// lists the board: a chip per setting ("亮度 30% ≠ 80%"), "对齐" to write
/// them again, and the last write the board refused.
struct BoardSettingDifferences: View {
    let boardID: String

    @Environment(PeerSettingsDispatcher.self) private var settings

    var body: some View {
        let differences = settings.differences(for: boardID)
        if !differences.isEmpty {
            HStack(spacing: 6) {
                ForEach(differences, id: \.field) { difference in
                    Text(PeerSettingText.difference(difference))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.orange)
                        .lineLimit(1)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(.orange.opacity(0.15), in: Capsule())
                }
                Spacer(minLength: 4)
                Button("对齐") { settings.align(boardID: boardID) }
                    .font(.caption)
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("board.settings.align")
            }
            .accessibilityIdentifier("board.settings.differences")
        }
        let failures = settings.failures[boardID] ?? [:]
        ForEach(PeerSettings.Field.allCases.filter { failures[$0] != nil }, id: \.self) { field in
            Text(failures[field] ?? "")
                .font(.caption2)
                .foregroundStyle(.red)
        }
    }
}

/// How a peer setting's values read in the interface.
@MainActor
enum PeerSettingText {
    static func value(_ value: PeerSettings.Value) -> String {
        switch value {
        case .brightness(let raw):
            return "\(BoardControlCenterModel.percent(forRaw: raw))%"
        case .color(let hex):
            return hex.lowercased()
        case .autoInterval(let ms):
            return String(format: "%.1fs", Double(ms) / 1000)
        }
    }

    /// "亮度 30% ≠ 80%": what the board has, then what was asked.
    static func difference(_ difference: PeerSettings.Difference) -> String {
        let format: String
        switch difference.field {
        case .brightness:
            format = NSLocalizedString("亮度 %@ ≠ %@", comment: "board differs: reported brightness, requested brightness")
        case .color:
            format = NSLocalizedString("颜色 %@ ≠ %@", comment: "board differs: reported colour, requested colour")
        case .autoInterval:
            format = NSLocalizedString("自动间隔 %@ ≠ %@", comment: "board differs: reported auto interval, requested auto interval")
        }
        return String(format: format, value(difference.reported), value(difference.desired))
    }

    /// Each board's value, in board order: "30% · 80%".
    static func list(_ values: [PeerSettings.Value]) -> String {
        values.map(value).joined(separator: " · ")
    }
}
