import Foundation
import RinaCore

/// The identity a fake board reports. A board's only identity is the uuid in
/// its `get_info` reply (`BoardConnection` fails a handshake without one).
enum FakeBoardIdentity {
    /// A board UUID for a test label, in the canonical (uppercase) spelling
    /// `BoardConnection.boardIdentity` uses. Up to 12 hex digits end the
    /// UUID zero-padded (`uuid("A")` is `00000000-0000-0000-0000-00000000000A`);
    /// any other label maps to a stable hash of it (`…-0001-<hash>`).
    /// A label that already is a UUID is returned in canonical spelling, so
    /// a harness can map whatever its test passes.
    static func uuid(_ label: String) -> String {
        if let canonical = BoardUUID.canonical(label) { return canonical }
        if !label.isEmpty, label.count <= 12, label.allSatisfy(\.isHexDigit) {
            return "00000000-0000-0000-0000-" + String(repeating: "0", count: 12 - label.count) + label.uppercased()
        }
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in label.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3 }
        return "00000000-0000-0000-0001-" + String(format: "%012llX", hash & 0xFFFF_FFFF_FFFF)
    }

    /// `{"ok":true,"uuid":…}`: a reply every fake can give to any request; the
    /// extra key is read only from `get_info`.
    static func okReply(uuid: String) -> Data {
        try! JSONSerialization.data(withJSONObject: ["ok": true, "uuid": uuid])
    }
}
