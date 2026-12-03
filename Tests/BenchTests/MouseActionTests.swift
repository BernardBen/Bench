import Testing
@testable import Bench

struct MouseActionTests {
    @Test
    func testAbsentMappingsAreNativeForEverySupportedButton() {
        for button in MouseButtonID.allCases {
            #expect(MouseActionResolver.action(for: button, in: [:]) == .none)
            #expect(MouseActionResolver.action(forEventButton: button.eventButton, in: [:]) == MouseAction.none)
        }
    }

    @Test
    func testExplicitSpaceMappingsArePreserved() {
        let mappings = ["back": "spaceLeft", "forward": "spaceRight"]
        #expect(MouseActionResolver.action(for: .back, in: mappings) == .spaceLeft)
        #expect(MouseActionResolver.action(for: .forward, in: mappings) == .spaceRight)
        #expect(MouseActionResolver.action(forEventButton: 3, in: mappings) == .spaceLeft)
        #expect(MouseActionResolver.action(forEventButton: 4, in: mappings) == .spaceRight)
        #expect(mappings == ["back": "spaceLeft", "forward": "spaceRight"])
    }

    @Test
    func testNativeAndUnknownValuesDoNotAcquireHiddenMappings() {
        let mappings = ["back": "none", "forward": "futureAction", "middle": ""]
        for button in MouseButtonID.allCases {
            #expect(MouseActionResolver.action(for: button, in: mappings) == .none)
        }
        #expect(MouseActionResolver.action(forEventButton: 0, in: mappings) == nil)
        #expect(MouseActionResolver.action(forEventButton: 1, in: mappings) == nil)
        #expect(MouseActionResolver.action(forEventButton: 99, in: mappings) == nil)
        #expect(MouseAction.none.rawValue == "none")
    }

    @Test
    func testGestureResolutionUsesSameNativeFallback() {
        #expect(MouseActionResolver.action(for: .up, in: [:]) == .none)
        #expect(MouseActionResolver.action(for: .left, in: ["left": "invalid"]) == .none)
        #expect(MouseActionResolver.action(for: .right, in: ["right": "none"]) == .none)
        #expect(MouseActionResolver.action(for: .down, in: ["down": "copy"]) == .copy)
    }
}
