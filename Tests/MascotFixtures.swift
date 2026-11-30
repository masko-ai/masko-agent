import Foundation
@testable import masko

/// Small saved mascots and owner deliveries for store and dial tests.
/// Their media URLs never resolve.
enum MascotFixtures {
    /// A small playable graph whose media URLs never resolve.
    static func config(
        name: String,
        inputs: [String] = [],
        declaredInputs: [String] = []
    ) -> MaskoAnimationConfig {
        let idleLoop = MaskoAnimationEdge(
            id: "idle-loop",
            source: "idle",
            target: "idle",
            isLoop: true,
            duration: 2,
            videos: MaskoAnimationVideos(webm: nil, hevc: "https://example.invalid/\(name)/idle.mov")
        )
        let reactionEdges = inputs.enumerated().map { index, input in
            MaskoAnimationEdge(
                id: "any-\(index)",
                source: "*",
                target: "pose-\(index)",
                isLoop: false,
                duration: 1,
                conditions: [MaskoAnimationCondition(input: input)],
                videos: MaskoAnimationVideos(webm: nil, hevc: "https://example.invalid/\(name)/to-\(index).mov"),
                priority: 10
            )
        }
        let declared = declaredInputs.map {
            MaskoAnimationInput(name: $0, type: "boolean", defaultValue: .bool(false), system: nil)
        }
        return MaskoAnimationConfig(
            version: "1",
            name: name,
            initialNode: "idle",
            autoPlay: true,
            nodes: [MaskoAnimationNode(id: "idle", name: "Idle", transparentThumbnailUrl: nil)]
                + inputs.indices.map { MaskoAnimationNode(id: "pose-\($0)", name: "Pose \($0)", transparentThumbnailUrl: nil) },
            edges: [idleLoop] + reactionEdges,
            inputs: declared.isEmpty ? nil : declared
        )
    }

    /// The smallest mascot: one idle loop, no media.
    static func idleOnly(name: String) -> MaskoAnimationConfig {
        MaskoAnimationConfig(
            version: "1.0",
            name: name,
            initialNode: "idle",
            autoPlay: true,
            nodes: [
                MaskoAnimationNode(id: "idle", name: "Idle", transparentThumbnailUrl: nil),
            ],
            edges: [
                MaskoAnimationEdge(
                    id: "idle-loop",
                    source: "idle",
                    target: "idle",
                    isLoop: true,
                    duration: 1.0,
                    videos: MaskoAnimationVideos(webm: nil, hevc: nil)
                ),
            ]
        )
    }

    /// A mascot with no clips at all.
    static func emptyConfig(name: String, presentation: MascotPresentationConfig? = nil) -> MaskoAnimationConfig {
        MaskoAnimationConfig(
            version: "1",
            name: name,
            initialNode: "idle",
            autoPlay: true,
            nodes: [MaskoAnimationNode(id: "idle", name: "Idle", transparentThumbnailUrl: nil)],
            edges: [],
            presentation: presentation
        )
    }

    /// A saved mascot with no clips; a listing id makes it a marketplace one.
    static func savedMascot(name: String, slug: String?, listingId: String? = nil) -> SavedMascot {
        SavedMascot(
            id: UUID(),
            name: name,
            config: emptyConfig(name: name),
            addedAt: Date(),
            templateSlug: slug,
            listingId: listingId,
            mascotVersion: listingId == nil ? nil : 7,
            marketplaceReleaseContentHash: listingId == nil ? nil : "hash",
            previewVideoUrl: listingId == nil ? nil : "https://example.com/preview.mp4"
        )
    }

    static func ownerMascot(
        name: String,
        resourceId: String,
        addedAt: Date = Date(timeIntervalSince1970: 1_700_000_000),
        sourceListingId: String? = nil,
        version: Int = 1
    ) -> SavedMascot {
        SavedMascot(
            id: UUID(),
            name: name,
            config: config(name: name),
            addedAt: addedAt,
            resourceKind: .mascot,
            resourceId: resourceId,
            resourceVersionNumber: version,
            runtimeBuildId: "build-\(resourceId)",
            runtimeContentHash: "hash-\(resourceId)",
            sourceListingId: sourceListingId
        )
    }

    static func marketplaceMascot(
        name: String,
        listingId: String,
        slug: String,
        addedAt: Date = Date(timeIntervalSince1970: 1_600_000_000)
    ) -> SavedMascot {
        SavedMascot(
            id: UUID(),
            name: name,
            config: config(name: name),
            addedAt: addedAt,
            templateSlug: slug,
            listingId: listingId,
            mascotVersion: 1,
            resourceKind: .marketplaceListing,
            resourceId: listingId
        )
    }

    static func ownerConfigResponse(
        resourceId: String,
        name: String,
        version: Int = 4,
        sourceListingId: String? = nil
    ) -> OwnerMascotConfigResponse {
        OwnerMascotConfigResponse(
            resourceKind: .mascot,
            resourceId: resourceId,
            resourceVersionNumber: version,
            runtimeBuildId: "build-\(resourceId)-\(version)",
            runtimeContentHash: "hash-\(resourceId)-\(version)",
            sourceListingId: sourceListingId,
            name: name,
            config: config(name: name),
            delivery: nil,
            accessReason: nil
        )
    }
}
