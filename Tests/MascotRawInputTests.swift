import Testing
@testable import masko

@Suite("MascotRawInput")
struct MascotRawInputTests {
    @Test("raw namespaces document pre-arbiter producers")
    func namespaces() {
        #expect(MascotRawInput.Namespace.activity == "activity")
        #expect(MascotRawInput.Namespace.app == "app")
        #expect(MascotRawInput.Namespace.clipboard == "clipboard")
        #expect(MascotRawInput.Namespace.claudeCode == "claudeCode")
        #expect(MascotRawInput.Namespace.display == "display")
        #expect(MascotRawInput.Namespace.env == "env")
        #expect(MascotRawInput.Namespace.hardware == "hardware")
        #expect(MascotRawInput.Namespace.interactive == "interactive")
        #expect(MascotRawInput.Namespace.network == "network")
        #expect(MascotRawInput.Namespace.node == "node")
        #expect(MascotRawInput.Namespace.physics == "physics")
        #expect(MascotRawInput.Namespace.session == "session")
        #expect(MascotRawInput.Namespace.system == "system")
        #expect(MascotRawInput.Namespace.time == "time")
        #expect(MascotRawInput.Namespace.other == "other")
        #expect(MascotRawInput.Namespace.claudeCodePrefix == "claudeCode::")
    }

    @Test("interactive raw input names are centralized")
    func interactiveNames() {
        #expect(MascotRawInput.Interactive.hovering == "interactive::hovering")
        #expect(MascotRawInput.Interactive.doubleClicked == "interactive::doubleClicked")
        #expect(MascotRawInput.Interactive.grabbing == "interactive::grabbing")
        #expect(MascotRawInput.Interactive.pickedUp == "interactive::pickedUp")
        #expect(MascotRawInput.Interactive.dropped == "interactive::dropped")
        #expect(MascotRawInput.Interactive.flung == "interactive::flung")
        #expect(MascotRawInput.Interactive.heldShaking == "interactive::heldShaking")
        #expect(MascotRawInput.Interactive.heldShakeIntensity == "interactive::heldShakeIntensity")
    }
}
