import Foundation

/// Tracks logical surfaces whose pixels have moved from their usual renderer
/// to another physical host. Rehosting changes neither identity nor arbiter
/// participation; it only prevents two renderers from drawing the same surface.
@Observable
@MainActor
final class MaskoSurfaceRehostingStore {
    private(set) var surfaceIDs: Set<String> = []

    nonisolated init() {}

    func setRehosted(_ rehosted: Bool, surfaceID: String) {
        if rehosted {
            surfaceIDs.insert(surfaceID)
        } else {
            surfaceIDs.remove(surfaceID)
        }
    }

    func contains(_ surfaceID: String) -> Bool {
        surfaceIDs.contains(surfaceID)
    }
}
