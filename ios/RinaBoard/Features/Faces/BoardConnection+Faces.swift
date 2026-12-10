import Foundation
import RinaCore

/// Faces-tab-only helpers layered on `BoardConnection` (FEATURE_INVENTORY §B).
/// Kept separate from the shared service so ownership stays with this feature.
extension BoardConnection {
    /// `apply_saved_face{index}` (B10): `index` is the position of the face in
    /// the firmware-sorted (order, array-index) face list. Unsafe once another
    /// client may have reordered the board's saved-faces list since it was
    /// last read — prefer `applySavedFace(id:expectedGen:)` when the board
    /// supports `.facesGen`.
    @discardableResult
    public func applySavedFace(index: Int) async throws -> CommandReply {
        try await command(.applySavedFace(index: index, reason: nil, playback: nil))
    }

    /// `apply_saved_face{id, expectedGen?, expectedBootId?}` (RinaLink v1.3):
    /// resolves the face by its stable id rather than a cached list position,
    /// so a concurrent reorder by another client can't select the wrong face.
    /// `expectedGen` makes the apply conditional — the board replies 409
    /// `faces_conflict` (or `boot_mismatch`) with no side effects if its
    /// current saved-faces generation/boot doesn't match. Throws on firmware
    /// that doesn't report `.facesGen`: old firmware ignores an unknown `id`
    /// field and silently applies whatever `index` happens to mean to it
    /// (0 when omitted), so an id-only command must never reach it.
    @discardableResult
    public func applySavedFace(id: String, expectedGen: Int?) async throws -> CommandReply {
        guard supports(.facesGen) else {
            throw RinaTransportError.underlying("board does not support apply by id")
        }
        // Never send `expectedGen` without `expectedBootId`: a bare
        // generation number means nothing across a board reboot (the
        // sequence restarts), so an apply conditioned on it alone could pass
        // the firmware's check against the wrong boot.
        let sendExpectedGen = bootId != nil ? expectedGen : nil
        return try await command(.applySavedFace(index: nil, id: id, reason: nil, playback: nil,
                                                  expectedGen: sendExpectedGen,
                                                  expectedBootId: sendExpectedGen != nil ? bootId : nil))
    }

    /// Loads the on-board face library (B10), falling back to the bundled
    /// default set when the board can't be reached.
    public func loadFaceDocument(bundle: Bundle = .main) async -> FaceDocument {
        if let data = try? await getFaces(), let doc = try? FaceDocument(jsonData: data) {
            return doc
        }
        return (try? RinaResources.defaultFaces(bundle: bundle)) ?? FaceDocument()
    }
}
