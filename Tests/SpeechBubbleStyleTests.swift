import AppKit
import XCTest
@testable import masko

@MainActor
final class SpeechBubbleStyleTests: XCTestCase {
    func testOnlyTheGivenFieldsChange() throws {
        let base = SpeechBubbleStyle(theme: .dark, background: "#174C70", corners: .round)
        let style = try SpeechBubbleStyle.applying(["corners": "pill", "font": "rounded"], to: base).get()
        XCTAssertEqual(style.background, "#174C70")
        XCTAssertEqual(style.corners, .pill)
        XCTAssertEqual(style.font, .rounded)
    }

    func testHexWithoutHashIsKeptWithOne() throws {
        let style = try SpeechBubbleStyle.applying(["background": "F4E3C3", "text": "#174C70"], to: .masko).get()
        XCTAssertEqual(style.background, "#F4E3C3")
    }

    func testUnreadableTextIsRefused() {
        let result = SpeechBubbleStyle.applying(["background": "#FFFFFF", "text": "#F4E3C3"], to: .masko)
        guard case let .failure(error) = result else { return XCTFail("expected a refusal") }
        XCTAssertTrue(error.message.contains("hard to read"))
    }

    func testWrongValuesNameTheField() {
        for (arguments, field) in [
            (["corners": "star"], "corners"), (["border_width": 9], "border_width"),
            (["background": "blue"], "background"), (["font": "comic"], "font"), (["tail": "yes"], "tail"),
        ] as [([String: Any], String)] {
            guard case let .failure(error) = SpeechBubbleStyle.applying(arguments, to: .masko) else {
                return XCTFail("expected a refusal for \(field)")
            }
            XCTAssertTrue(error.message.hasPrefix(field), error.message)
        }
    }

    func testLightThemeDefaultsAreReadable() throws {
        let style = try SpeechBubbleStyle.applying(["theme": "light"], to: .masko).get()
        XCTAssertGreaterThan(style.contrast, 10)
    }

    func testStoreKeepsOneStylePerMascotAndForgetsMaskosOwn() {
        let defaults = UserDefaults(suiteName: "bubble-style-\(UUID().uuidString)")!
        let store = SpeechBubbleStyleStore(defaults: defaults)
        let chattie = SpeechBubbleStyle(background: "#F4E3C3", text: "#174C70")
        store.set(chattie, for: "chattie")
        store.activeMascotId = "chattie"
        XCTAssertEqual(store.current, chattie)
        store.activeMascotId = "ko"
        XCTAssertEqual(store.current, .masko)
        XCTAssertEqual(SpeechBubbleStyleStore(defaults: defaults).style(for: "chattie"), chattie)
        store.set(.masko, for: "chattie")
        XCTAssertTrue(store.styles.isEmpty)
    }

    func testToolRestylesAndResets() async throws {
        let toolbox = MaskoMCPToolbox(host: FakeMaskoMCPHost())
        let styledAnswer = await toolbox.call(name: "set_bubble_style", arguments: ["background": "#F4E3C3", "text": "#174C70", "corners": "pill"])
        let styled = try XCTUnwrap(styledAnswer)
        XCTAssertFalse(styled.isError, styled.text)
        XCTAssertTrue(styled.text.contains("\"corners\" : \"pill\""), styled.text)
        let resetAnswer = await toolbox.call(name: "set_bubble_style", arguments: ["reset": true])
        let reset = try XCTUnwrap(resetAnswer)
        XCTAssertTrue(reset.text.hasPrefix("The mascot's bubble is Masko's dark one again."), reset.text)
    }

    func testToolWithoutMascotFails() async throws {
        let host = FakeMaskoMCPHost()
        host.bubble = nil
        let answer = await MaskoMCPToolbox(host: host).call(name: "set_bubble_style", arguments: ["theme": "light"])
        let result = try XCTUnwrap(answer)
        XCTAssertTrue(result.isError)
    }
}
