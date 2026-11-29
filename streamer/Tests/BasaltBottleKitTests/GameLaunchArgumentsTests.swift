import XCTest
@testable import BasaltBottleKit

final class GameLaunchArgumentsTests: XCTestCase {
    func testAlyxAddsVRAndSuppressesAsserts() {
        XCTAssertEqual(GameLaunchArguments.additions(for: #"C:\Games\Alyx\game\bin\win64\HLVR.EXE"#,
            arguments: ["+map", "startup"]), ["-vr", "-noasserts", "-nopassiveasserts"])
    }

    func testAlyxRespectsExistingVRChoiceAndAddsOnlyMissingFlags() {
        for vr in ["-vr", "-NOVR"] {
            XCTAssertEqual(GameLaunchArguments.additions(for: "/Games/Alyx/hlvr.exe",
                arguments: [vr, "-NOASSERTS"]), ["-nopassiveasserts"])
        }
        XCTAssertTrue(GameLaunchArguments.additions(for: "hlvr.exe",
            arguments: ["-vr", "-noasserts", "-nopassiveasserts"]).isEmpty)
        XCTAssertTrue(GameLaunchArguments.additions(for: "game.exe", arguments: []).isEmpty)
    }
}
