import XCTest
@testable import masko

final class MascotOverlayPreferencesTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "MascotOverlayPreferencesTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        suiteName = nil
        super.tearDown()
    }

    func testSizeDefaultsToMediumWhenUnsetOrInvalid() {
        let preferences = MascotOverlayPreferences(defaults: defaults)

        XCTAssertEqual(preferences.sizePixels, OverlaySize.medium.rawValue)

        defaults.set(-1, forKey: "overlay_size")
        XCTAssertEqual(preferences.sizePixels, OverlaySize.medium.rawValue)
    }

    func testOverlayEnabledPersistsExplicitValue() {
        let preferences = MascotOverlayPreferences(defaults: defaults)

        preferences.isOverlayEnabled = false
        XCTAssertFalse(defaults.bool(forKey: "overlay_enabled"))
        XCTAssertFalse(preferences.isOverlayEnabled)

        preferences.isOverlayEnabled = true

        XCTAssertTrue(defaults.bool(forKey: "overlay_enabled"))
        XCTAssertTrue(preferences.isOverlayEnabled)
    }

    func testMascotActivationFlagDefaultsFalseAndCanBeMarked() {
        let preferences = MascotOverlayPreferences(defaults: defaults)

        XCTAssertFalse(preferences.hasActivatedMascot)

        preferences.markMascotActivated()

        XCTAssertTrue(defaults.bool(forKey: "hasActivatedMascot"))
        XCTAssertTrue(preferences.hasActivatedMascot)
    }

    func testOverlayConfigDataPersistsAndClearsData() {
        let preferences = MascotOverlayPreferences(defaults: defaults)
        let data = Data("config".utf8)

        preferences.overlayConfigData = data

        XCTAssertEqual(defaults.data(forKey: "overlay_config"), data)
        XCTAssertEqual(preferences.overlayConfigData, data)

        preferences.overlayConfigData = nil

        XCTAssertNil(defaults.data(forKey: "overlay_config"))
        XCTAssertNil(preferences.overlayConfigData)
    }

    func testClearOverlayRestoreStateRemovesConfig() {
        let preferences = MascotOverlayPreferences(defaults: defaults)
        preferences.overlayConfigData = Data("config".utf8)

        preferences.clearOverlayRestoreState()

        XCTAssertNil(defaults.data(forKey: "overlay_config"))
    }

    func testClearMascotRestoreStateRemovesRestoreAndActivationState() {
        let preferences = MascotOverlayPreferences(defaults: defaults)
        preferences.overlayConfigData = Data("config".utf8)
        preferences.markMascotActivated()

        preferences.clearMascotRestoreState()

        XCTAssertNil(defaults.data(forKey: "overlay_config"))
        XCTAssertFalse(preferences.hasActivatedMascot)
    }

    func testSizePersistsExplicitValue() {
        let preferences = MascotOverlayPreferences(defaults: defaults)

        preferences.sizePixels = 240

        XCTAssertEqual(defaults.integer(forKey: "overlay_size"), 240)
        XCTAssertEqual(preferences.sizePixels, 240)
    }

    func testSizeClampsToCustomBounds() {
        let preferences = MascotOverlayPreferences(defaults: defaults)

        preferences.sizePixels = 1
        XCTAssertEqual(defaults.integer(forKey: "overlay_size"), OverlaySize.minimumCustomPixels)
        XCTAssertEqual(preferences.sizePixels, OverlaySize.minimumCustomPixels)

        preferences.sizePixels = 900
        XCTAssertEqual(defaults.integer(forKey: "overlay_size"), OverlaySize.maximumCustomPixels)
        XCTAssertEqual(preferences.sizePixels, OverlaySize.maximumCustomPixels)
    }

    func testOpacityDefaultsToOneWhenUnsetOrInvalid() {
        let preferences = MascotOverlayPreferences(defaults: defaults)

        XCTAssertEqual(preferences.opacity, 1, accuracy: 0.001)

        defaults.set(0, forKey: "overlay_opacity")
        XCTAssertEqual(preferences.opacity, 1, accuracy: 0.001)
    }

    func testOpacityPersistsExplicitValue() {
        let preferences = MascotOverlayPreferences(defaults: defaults)

        preferences.opacity = 0.72

        XCTAssertEqual(defaults.double(forKey: "overlay_opacity"), 0.72, accuracy: 0.001)
        XCTAssertEqual(preferences.opacity, 0.72, accuracy: 0.001)
        XCTAssertEqual(preferences.storedOpacity, 0.72, accuracy: 0.001)
    }

    func testDialogScaleDefaultsToOneAndClampsPersistence() {
        let preferences = MascotOverlayPreferences(defaults: defaults)

        XCTAssertEqual(preferences.dialogScale, 1, accuracy: 0.001)

        preferences.dialogScale = 0.2
        XCTAssertEqual(defaults.double(forKey: "permission_panel_scale"), 0.8, accuracy: 0.001)
        XCTAssertEqual(preferences.dialogScale, 0.8, accuracy: 0.001)

        preferences.dialogScale = 3
        XCTAssertEqual(defaults.double(forKey: "permission_panel_scale"), 2.5, accuracy: 0.001)
        XCTAssertEqual(preferences.dialogScale, 2.5, accuracy: 0.001)
    }


    func testAutoHideDelayDefaultsToFifteenWhenUnsetOrNegative() {
        let preferences = MascotOverlayPreferences(defaults: defaults)

        XCTAssertEqual(preferences.autoHideDelay, 15, accuracy: 0.001)

        defaults.set(-1, forKey: "auto_hide_delay")
        XCTAssertEqual(preferences.autoHideDelay, 15, accuracy: 0.001)
    }

    func testAutoHideDelayPersistsExplicitValue() {
        let preferences = MascotOverlayPreferences(defaults: defaults)

        preferences.autoHideDelay = 30

        XCTAssertEqual(defaults.double(forKey: "auto_hide_delay"), 30, accuracy: 0.001)
        XCTAssertEqual(preferences.autoHideDelay, 30, accuracy: 0.001)
    }

    func testOriginDefaultsToZeroAndPersistsExactOrigin() {
        let preferences = MascotOverlayPreferences(defaults: defaults)

        XCTAssertEqual(preferences.savedOrigin, .zero)

        preferences.saveOrigin(CGPoint(x: 321, y: 123))

        XCTAssertEqual(defaults.double(forKey: "overlay_x"), 321, accuracy: 0.001)
        XCTAssertEqual(defaults.double(forKey: "overlay_y"), 123, accuracy: 0.001)
        XCTAssertEqual(preferences.savedOrigin, CGPoint(x: 321, y: 123))
    }

    func testSnoozeEndDatePersistsAndClearsTimestamp() {
        let preferences = MascotOverlayPreferences(defaults: defaults)
        let endDate = Date(timeIntervalSince1970: 1_000)

        XCTAssertNil(preferences.snoozeEndDate)

        preferences.snoozeEndDate = endDate

        XCTAssertEqual(defaults.double(forKey: "snooze_end_date"), 1_000, accuracy: 0.001)
        XCTAssertEqual(preferences.snoozeEndDate, endDate)

        preferences.snoozeEndDate = nil

        XCTAssertNil(preferences.snoozeEndDate)
        XCTAssertEqual(defaults.double(forKey: "snooze_end_date"), 0, accuracy: 0.001)
    }

    func testDisplayVisibilityDefaultsAndPersistence() {
        let preferences = MascotOverlayPreferences(defaults: defaults)

        XCTAssertFalse(preferences.isDebugVisible)
        XCTAssertTrue(preferences.isStatsVisible)

        preferences.isDebugVisible = true
        preferences.isStatsVisible = false

        XCTAssertTrue(defaults.bool(forKey: "overlay_show_debug"))
        XCTAssertFalse(defaults.bool(forKey: "overlay_show_stats"))
        XCTAssertTrue(preferences.isDebugVisible)
        XCTAssertFalse(preferences.isStatsVisible)
    }
}
