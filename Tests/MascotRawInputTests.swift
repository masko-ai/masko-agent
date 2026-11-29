import Testing
@testable import masko

@Suite("MascotRawInput")
struct MascotRawInputTests {
    @Test("raw namespaces document pre-arbiter producers")
    func namespaces() {
        #expect(MascotRawInput.Namespace.activity == "activity")
        #expect(MascotRawInput.Namespace.agent == "agent")
        #expect(MascotRawInput.Namespace.app == "app")
        #expect(MascotRawInput.Namespace.clipboard == "clipboard")
        #expect(MascotRawInput.Namespace.claudeCode == "claudeCode")
        #expect(MascotRawInput.Namespace.display == "display")
        #expect(MascotRawInput.Namespace.env == "env")
        #expect(MascotRawInput.Namespace.hardware == "hardware")
        #expect(MascotRawInput.Namespace.interactive == "interactive")
        #expect(MascotRawInput.Namespace.motion == "motion")
        #expect(MascotRawInput.Namespace.network == "network")
        #expect(MascotRawInput.Namespace.node == "node")
        #expect(MascotRawInput.Namespace.notification == "notification")
        #expect(MascotRawInput.Namespace.physics == "physics")
        #expect(MascotRawInput.Namespace.session == "session")
        #expect(MascotRawInput.Namespace.system == "system")
        #expect(MascotRawInput.Namespace.time == "time")
        #expect(MascotRawInput.Namespace.other == "other")
    }

    @Test("source fanout preserves app-specific namespaces")
    func sourceFanoutNames() {
        #expect(MascotRawInput.sourceHasUnread("claudeCode") == "claudeCode::hasUnread")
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

    @Test("motion raw input names are centralized")
    func motionNames() {
        #expect(MascotRawInput.Motion.slapped == "motion::slapped")
        #expect(MascotRawInput.Motion.slapMagnitude == "motion::slapMagnitude")
        #expect(MascotRawInput.Motion.shaken == "motion::shaken")
        #expect(MascotRawInput.Motion.shakeIntensity == "motion::shakeIntensity")
        #expect(MascotRawInput.Motion.tiltX == "motion::tiltX")
        #expect(MascotRawInput.Motion.tiltY == "motion::tiltY")
        #expect(MascotRawInput.Motion.tilting == "motion::tilting")
        #expect(MascotRawInput.Motion.tiltIntensity == "motion::tiltIntensity")
    }
}
