import Foundation
import Testing
@testable import masko

@Suite("MascotCanvasInput")
struct MascotCanvasInputTests {
    @Test("behavior names keep their canvas input contract")
    func behaviorCanvasInputNames() {
        #expect(MascotBehaviorFamily.working.inputName == "behavior::working")
        #expect(MascotBehaviorFamily.rest.inputName == "behavior::rest")
        #expect(MascotBehaviorFamily.rhythm.inputName == "behavior::rhythm")
        #expect(MascotCanvasInput.Behavior.hasActive == "behavior::hasActive")
        #expect(MascotCanvasInput.Behavior.exclusive == "behavior::exclusive")
        #expect(MascotCanvasInput.Behavior.priority == "behavior::priority")
        #expect(MascotCanvasInput.Behavior.rawName(from: "behavior::working") == "working")
        #expect(MascotCanvasInput.Behavior.rawName(from: "working") == "working")
    }

    @Test("action names keep their input contract")
    func actionPayloadNames() {
        #expect(MascotCanvasInput.Action.inputName(for: "wave") == "action::wave")
        #expect(MascotCanvasInput.Action.inputName(for: "action::sipCoffee") == "action::sipCoffee")
        #expect(MascotCanvasInput.Action.rawName(from: "action::wave") == "wave")
        #expect(MascotCanvasInput.Action.rawName(from: "wave") == "wave")
    }

    @Test("graph input names are what moves listen to; a declaration alone does not count")
    func graphInputNames() throws {
        let config = try JSONDecoder().decode(
            MaskoAnimationConfig.self,
            from: Data(
                #"""
                {
                  "version": "1",
                  "name": "Test",
                  "initialNode": "idle",
                  "autoPlay": true,
                  "nodes": [],
                  "edges": [
                    {
                      "id": "edge",
                      "source": "*",
                      "target": "idle",
                      "isLoop": false,
                      "duration": 0,
                      "conditions": [{ "input": "action::wave", "value": true }],
                      "conditionGroups": [[{ "input": "action::boop", "value": true }]],
                      "videos": {}
                    }
                  ],
                  "inputs": [
                    { "name": "behavior::attention", "type": "boolean", "default": false }
                  ]
                }
                """#.utf8
            )
        )

        #expect(MascotCanvasInput.names(in: config) == Set([
            "action::boop",
            "action::wave"
        ]))
    }

    @Test("behavior metadata names are separate from typed behavior vocabulary")
    func behaviorMetadataInputNames() {
        #expect(MascotCanvasInput.Behavior.metadataInputNames == [
            "behavior::hasActive",
            "behavior::exclusive",
            "behavior::priority"
        ])
    }
}
