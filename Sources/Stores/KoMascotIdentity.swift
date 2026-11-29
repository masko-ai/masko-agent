import Foundation

enum KoMascotIdentity {
    static let productionListingId = "444f32f6-0a1a-47d4-bd56-34573eaf6514"
    static let marketplaceSlug = "ko"
    /// Ko's canvas in production, whose public release new installs start with.
    static let productionPublicCanvasId = "f36efce1-1206-4ca0-b6e1-4fce21cfd095"

    static func matches(
        listingId: String?,
        slug: String?,
        visibleName: String? = nil,
        publicCanvasId: String? = nil
    ) -> Bool {
        if listingId == productionListingId || slug == marketplaceSlug
            || publicCanvasId == productionPublicCanvasId {
            return true
        }
        #if DEBUG
        return slug == "dev:\(marketplaceSlug)" || firstToken(in: visibleName) == marketplaceSlug
        #else
        return false
        #endif
    }

    private static func firstToken(in value: String?) -> String? {
        value?
            .lowercased()
            .split { !$0.isLetter && !$0.isNumber }
            .first
            .map(String.init)
    }
}
