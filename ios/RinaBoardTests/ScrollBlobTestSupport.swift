import Foundation

/// What a board answers to `BLOB_END` of a `scroll_bitmap` upload: the frames
/// it plays the text in (`width + virtualWidth + 1`) and the placement it
/// stored. Fake boards use it so an upload passes the app's frame-count check.
enum ScrollBlobReply {
    static func endPayload(forBegin begin: [String: Any]?) -> Data {
        var reply: [String: Any] = ["ok": true]
        if begin?["kind"] as? String == "scroll_bitmap",
           let width = begin?["width"] as? Int, let virtualWidth = begin?["virtualWidth"] as? Int {
            reply["frames"] = width + virtualWidth + 1
            reply["width"] = width
            reply["virtualWidth"] = virtualWidth
            reply["viewportX"] = begin?["viewportX"] as? Int ?? 0
        }
        return (try? JSONSerialization.data(withJSONObject: reply)) ?? Data()
    }
}
