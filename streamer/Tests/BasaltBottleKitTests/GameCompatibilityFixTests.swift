import XCTest
@testable import BasaltBottleKit

final class GameCompatibilityFixTests: XCTestCase {
    private let shipped = Data((
        "StereoRenderingMode: 1\r\n"
        + "InitializationType: 1\r\n"
        + "EditorAppKey: application.generated.unity.vtolvr.exe\r\n"
        + "ActionManifestFileRelativeFilePath: StreamingAssets\\SteamVR\\actions.json\r\n"
        + "MirrorView: 2\r\n").utf8)

    func testVTOLKeepsItsShippedSinglePass() throws {
        let root = try vtolFolder(settings: shipped)
        let settings = settingsURL(in: root)

        XCTAssertEqual(try GameCompatibilityFix.apply(inGameRoot: root), [],
                       "VTOL VR ships single-pass instanced, which its clouds need")
        XCTAssertEqual(try Data(contentsOf: settings), shipped)
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: settings.appendingPathExtension("basalt-original").path))
    }

    func testVTOLLeftInSeparateEyePassesGoesBackToSinglePass() throws {
        // An earlier TrailBridge switched VTOL VR to a separate pass per eye.
        let separate = Data(String(decoding: shipped, as: UTF8.self)
            .replacingOccurrences(of: "StereoRenderingMode: 1", with: "StereoRenderingMode: 0").utf8)
        let root = try vtolFolder(settings: separate)
        let settings = settingsURL(in: root)

        XCTAssertEqual(try GameCompatibilityFix.apply(inGameRoot: root), [.vtolVRSinglePass])
        XCTAssertEqual(try Data(contentsOf: settings), shipped,
                       "only the number changes; CRLF line endings and other lines stay")
        XCTAssertEqual(try Data(contentsOf: settings.appendingPathExtension("basalt-original")), separate)
        XCTAssertEqual(try GameCompatibilityFix.apply(inGameRoot: root), [],
                       "an applied fix is not applied again")
    }

    func testVTOLLaunchReportsArrayIndicesFromAnyShader() {
        XCTAssertEqual(GameCompatibilityFix.launchEnvironment(
            forWindowsExecutable: #"C:\Program Files (x86)\Steam\steamapps\common\VTOL VR\VTOLVR.exe"#),
            ["DXMT_BASALT_ARRAY_INDEX_FROM_ANY_SHADER": "1"])
        XCTAssertEqual(GameCompatibilityFix.launchEnvironment(forWindowsExecutable: #"C:\Games\vtolvr.EXE"#),
                       ["DXMT_BASALT_ARRAY_INDEX_FROM_ANY_SHADER": "1"], "Windows names ignore case")
        XCTAssertEqual(GameCompatibilityFix.launchEnvironment(forWindowsExecutable: #"C:\Games\GORN 2\GORN2.exe"#),
                       [:], "games kept in a separate pass per eye get nothing")
        XCTAssertEqual(GameCompatibilityFix.launchEnvironment(
            forWindowsExecutable: #"C:\Games\VTOL VR\UnityCrashHandler64.exe"#), [:])
    }

    func testTheLaunchCommandCarriesTheVariableUnlessTheProfileSetsIt() throws {
        let steam = try SteamPrefix(test: self)
        let manager = try steam.manager(bottleName: "Steam")
        let control = steam.root.appendingPathComponent("control")
        try Data("123 token".utf8).write(to: control)
        let variable = "DXMT_BASALT_ARRAY_INDEX_FROM_ANY_SHADER"

        try manager.saveProfile(LaunchProfile(
            name: "vtol", bottleName: "Steam", source: .direct,
            executable: #"C:\Games\VTOL VR\VTOLVR.exe"#))
        XCTAssertEqual(
            try manager.profileLaunchCommand("vtol", controlFile: control).environment[variable], "1")

        try manager.saveProfile(LaunchProfile(
            name: "vtol-own", bottleName: "Steam", source: .direct,
            executable: #"C:\Games\VTOL VR\VTOLVR.exe"#, environment: [variable: "0"]))
        XCTAssertEqual(
            try manager.profileLaunchCommand("vtol-own", controlFile: control).environment[variable], "0")

        try manager.saveProfile(LaunchProfile(
            name: "gorn", bottleName: "Steam", source: .direct,
            executable: #"C:\Games\GORN 2\GORN2.exe"#))
        XCTAssertNil(try manager.profileLaunchCommand("gorn", controlFile: control).environment[variable])
    }

    func testAGameUpdateThatRestoresTheFileIsFixedAgain() throws {
        let root = try temporaryDirectory()
        try writeUnityGame("GORN2", into: root, settings: gorn2Shipped)
        let settings = root.appendingPathComponent("GORN2_Data/StreamingAssets/SteamVR/OpenVRSettings.asset")
        _ = try GameCompatibilityFix.apply(inGameRoot: root)
        let updated = Data("StereoRenderingMode: 1\nMirrorView: 1\n".utf8)
        try updated.write(to: settings)

        XCTAssertEqual(try GameCompatibilityFix.apply(inGameRoot: root), [.gorn2SeparateEyePasses])
        XCTAssertEqual(try String(contentsOf: settings, encoding: .utf8),
                       "StereoRenderingMode: 0\nMirrorView: 1\n")
        XCTAssertEqual(try Data(contentsOf: settings.appendingPathExtension("basalt-original")),
                       updated, "the backup holds the file as the update left it")
    }

    func testOtherGamesAndUnexpectedSettingsAreLeftAlone() throws {
        let other = try temporaryDirectory()
        let settings = settingsURL(in: other)
        try FileManager.default.createDirectory(
            at: settings.deletingLastPathComponent(), withIntermediateDirectories: true)
        let separate = Data("StereoRenderingMode: 0\r\nMirrorView: 2\r\n".utf8)
        try separate.write(to: settings)
        XCTAssertEqual(try GameCompatibilityFix.apply(inGameRoot: other), [],
                       "without VTOLVR.exe this is some other game")
        XCTAssertEqual(try Data(contentsOf: settings), separate)

        for contents in ["StereoRenderingMode: 1\r\n", "MirrorView: 2\r\n",
                         "StereoRenderingMode: 0\nStereoRenderingMode: 0\n"] {
            let root = try vtolFolder(settings: Data(contents.utf8))
            XCTAssertEqual(try GameCompatibilityFix.apply(inGameRoot: root), [], contents)
            XCTAssertEqual(try String(contentsOf: settingsURL(in: root), encoding: .utf8), contents)
            XCTAssertFalse(FileManager.default.fileExists(
                atPath: settingsURL(in: root).appendingPathExtension("basalt-original").path))
        }

        let noSettings = try temporaryDirectory()
        try Data().write(to: noSettings.appendingPathComponent("VTOLVR.exe"))
        XCTAssertEqual(try GameCompatibilityFix.apply(inGameRoot: noSettings), [])
    }

    /// The settings GORN 2 ships with, as in its game folder.
    private let gorn2Shipped = Data((
        "StereoRenderingMode: 1\r\n"
        + "InitializationType: 1\r\n"
        + "EditorAppKey: application.generated.unity.gorn2.exe\r\n"
        + "ActionManifestFileRelativeFilePath: StreamingAssets\\SteamVR\\actions.json\r\n"
        + "MirrorView: 2\r\n").utf8)

    func testGORN2InASubfolderGetsSeparateEyePasses() throws {
        // A folder added from a download keeps the game one level down.
        let root = try temporaryDirectory()
        let game = root.appendingPathComponent("game", isDirectory: true)
        try writeUnityGame("GORN2", into: game, settings: gorn2Shipped)
        let settings = game.appendingPathComponent("GORN2_Data/StreamingAssets/SteamVR/OpenVRSettings.asset")

        XCTAssertEqual(try GameCompatibilityFix.apply(inGameRoot: root), [.gorn2SeparateEyePasses])
        let expected = String(decoding: gorn2Shipped, as: UTF8.self)
            .replacingOccurrences(of: "StereoRenderingMode: 1", with: "StereoRenderingMode: 0")
        XCTAssertEqual(try Data(contentsOf: settings), Data(expected.utf8))
        XCTAssertEqual(try Data(contentsOf: settings.appendingPathExtension("basalt-original")), gorn2Shipped)
        XCTAssertEqual(try GameCompatibilityFix.apply(inGameRoot: root), [],
                       "an applied fix is not applied again")
    }

    func testGORN2AtTheGameFolderRootGetsSeparateEyePasses() throws {
        let root = try temporaryDirectory()
        try writeUnityGame("GORN2", into: root, settings: gorn2Shipped)

        XCTAssertEqual(try GameCompatibilityFix.apply(inGameRoot: root), [.gorn2SeparateEyePasses])
        XCTAssertTrue(try String(contentsOf: root.appendingPathComponent(
            "GORN2_Data/StreamingAssets/SteamVR/OpenVRSettings.asset"), encoding: .utf8)
            .hasPrefix("StereoRenderingMode: 0\r\n"))
    }

    /// The settings The Thrill of the Fight ships with, as in its game folder.
    private let thrillShipped = Data((
        "StereoRenderingMode: 1\r\n"
        + "InitializationType: 1\r\n"
        + "EditorAppKey: application.generated.unity.thethrillofthefight.exe\r\n"
        + "ActionManifestFileRelativeFilePath: StreamingAssets\\SteamVR\\actions.json\r\n"
        + "MirrorView: 2\r\n").utf8)

    func testTheThrillOfTheFightGetsSeparateEyePasses() throws {
        // Its Unity player name has spaces: "The Thrill Of The Fight.exe".
        let root = try temporaryDirectory()
        try writeUnityGame("The Thrill Of The Fight", into: root, settings: thrillShipped)
        let executable = root.appendingPathComponent("The Thrill Of The Fight.exe")
        let settings = root.appendingPathComponent(
            "The Thrill Of The Fight_Data/StreamingAssets/SteamVR/OpenVRSettings.asset")

        XCTAssertEqual(try GameCompatibilityFix.apply(inGameRoot: root, executable: executable),
                       [.thrillOfTheFightSeparateEyePasses])
        let expected = String(decoding: thrillShipped, as: UTF8.self)
            .replacingOccurrences(of: "StereoRenderingMode: 1", with: "StereoRenderingMode: 0")
        XCTAssertEqual(try Data(contentsOf: settings), Data(expected.utf8))
        XCTAssertEqual(try Data(contentsOf: settings.appendingPathExtension("basalt-original")), thrillShipped)
        XCTAssertEqual(GameCompatibilityFix.thrillOfTheFightSeparateEyePasses.gameName, "The Thrill of the Fight")
        XCTAssertEqual(try GameCompatibilityFix.apply(inGameRoot: root, executable: executable), [],
                       "an applied fix is not applied again")
    }

    func testAGameTwoLevelsDownIsFound() throws {
        // Two levels below the game folder is as deep as a fix looks when the
        // launched program is not known.
        let root = try temporaryDirectory()
        let game = root.appendingPathComponent("a/b", isDirectory: true)
        try writeUnityGame("GORN2", into: game, settings: gorn2Shipped)

        XCTAssertEqual(try GameCompatibilityFix.apply(inGameRoot: root), [.gorn2SeparateEyePasses])
        XCTAssertTrue(try String(contentsOf: game.appendingPathComponent(
            "GORN2_Data/StreamingAssets/SteamVR/OpenVRSettings.asset"), encoding: .utf8)
            .hasPrefix("StereoRenderingMode: 0\r\n"))
    }

    func testTheGameIsLookedForOnlyTwoLevelsDownAndNotThroughLinks() throws {
        let root = try temporaryDirectory()
        let deep = root.appendingPathComponent("a/b/c", isDirectory: true)
        try writeUnityGame("GORN2", into: deep, settings: gorn2Shipped)
        XCTAssertEqual(try GameCompatibilityFix.apply(inGameRoot: root), [],
                       "three levels down is too deep")

        let elsewhere = try temporaryDirectory()
        try writeUnityGame("GORN2", into: elsewhere, settings: gorn2Shipped)
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("linked"), withDestinationURL: elsewhere)
        XCTAssertEqual(try GameCompatibilityFix.apply(inGameRoot: root), [],
                       "a linked folder is not followed")
        XCTAssertEqual(try Data(contentsOf: elsewhere.appendingPathComponent(
            "GORN2_Data/StreamingAssets/SteamVR/OpenVRSettings.asset")), gorn2Shipped)

        let folderNamedLikeTheGame = try temporaryDirectory()
        try writeUnityGame("GORN2", into: folderNamedLikeTheGame, settings: gorn2Shipped)
        let executable = folderNamedLikeTheGame.appendingPathComponent("GORN2.exe")
        try FileManager.default.removeItem(at: executable)
        try FileManager.default.createDirectory(at: executable, withIntermediateDirectories: false)
        XCTAssertEqual(try GameCompatibilityFix.apply(inGameRoot: folderNamedLikeTheGame), [],
                       "the game's executable must be a file")
    }

    func testALinkedDataFolderIsRefused() throws {
        let root = try temporaryDirectory()
        let elsewhere = try temporaryDirectory()
        try writeUnityGame("GORN2", into: elsewhere, settings: gorn2Shipped)
        try Data("MZ".utf8).write(to: root.appendingPathComponent("GORN2.exe"))
        try FileManager.default.createSymbolicLink(
            at: root.appendingPathComponent("GORN2_Data"),
            withDestinationURL: elsewhere.appendingPathComponent("GORN2_Data"))

        XCTAssertThrowsError(try GameCompatibilityFix.apply(inGameRoot: root))
        let settings = elsewhere.appendingPathComponent("GORN2_Data/StreamingAssets/SteamVR/OpenVRSettings.asset")
        XCTAssertEqual(try Data(contentsOf: settings), gorn2Shipped)
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: settings.appendingPathExtension("basalt-original").path))
    }

    func testALinkedBackupIsRefused() throws {
        let root = try temporaryDirectory()
        try writeUnityGame("GORN2", into: root, settings: gorn2Shipped)
        let settings = root.appendingPathComponent("GORN2_Data/StreamingAssets/SteamVR/OpenVRSettings.asset")
        let elsewhere = try temporaryDirectory().appendingPathComponent("kept")
        try Data("kept".utf8).write(to: elsewhere)
        try FileManager.default.createSymbolicLink(
            at: settings.appendingPathExtension("basalt-original"), withDestinationURL: elsewhere)

        XCTAssertThrowsError(try GameCompatibilityFix.apply(inGameRoot: root))
        XCTAssertEqual(try Data(contentsOf: settings), gorn2Shipped)
        XCTAssertEqual(try Data(contentsOf: elsewhere), Data("kept".utf8))
    }

    func testTheLaunchedExecutableDecidesWhichCopyIsFixed() throws {
        let root = try temporaryDirectory()
        let deep = root.appendingPathComponent("a/b/c", isDirectory: true)
        try writeUnityGame("GORN2", into: deep, settings: gorn2Shipped)
        let spare = root.appendingPathComponent("spare", isDirectory: true)
        try writeUnityGame("GORN2", into: spare, settings: gorn2Shipped)
        let deepSettings = deep.appendingPathComponent("GORN2_Data/StreamingAssets/SteamVR/OpenVRSettings.asset")
        let spareSettings = spare.appendingPathComponent("GORN2_Data/StreamingAssets/SteamVR/OpenVRSettings.asset")

        XCTAssertEqual(try GameCompatibilityFix.apply(
            inGameRoot: root, executable: deep.appendingPathComponent("GORN2.exe")),
            [.gorn2SeparateEyePasses], "the launched game is found at any depth")
        XCTAssertTrue(try String(contentsOf: deepSettings, encoding: .utf8).hasPrefix("StereoRenderingMode: 0"))
        XCTAssertEqual(try Data(contentsOf: spareSettings), gorn2Shipped, "a copy that is not launched stays")

        let other = root.appendingPathComponent("Launcher.exe")
        try Data("MZ".utf8).write(to: other)
        XCTAssertEqual(try GameCompatibilityFix.apply(inGameRoot: root, executable: other), [],
                       "another launched program means another game")
        XCTAssertEqual(try Data(contentsOf: spareSettings), gorn2Shipped)
    }

    func testOnlyTheFirstCopyIsFixedWhenTheLaunchedProgramIsUnknown() throws {
        let root = try temporaryDirectory()
        for folder in ["b", "a"] {
            try writeUnityGame("GORN2", into: root.appendingPathComponent(folder), settings: gorn2Shipped)
        }
        XCTAssertEqual(try GameCompatibilityFix.apply(inGameRoot: root), [.gorn2SeparateEyePasses])
        let settings = { (folder: String) in
            root.appendingPathComponent("\(folder)/GORN2_Data/StreamingAssets/SteamVR/OpenVRSettings.asset")
        }
        XCTAssertTrue(try String(contentsOf: settings("a"), encoding: .utf8).hasPrefix("StereoRenderingMode: 0"))
        XCTAssertEqual(try Data(contentsOf: settings("b")), gorn2Shipped)
    }

    func testEachGameNamesItselfInTheSessionLog() {
        XCTAssertEqual(GameCompatibilityFix.vtolVRSinglePass.gameName, "VTOL VR")
        XCTAssertEqual(GameCompatibilityFix.gorn2SeparateEyePasses.gameName, "GORN 2")
    }

    func testALinkedSettingsFileIsRefused() throws {
        let root = try vtolFolder(settings: shipped)
        let settings = settingsURL(in: root)
        let elsewhere = try temporaryDirectory().appendingPathComponent("OpenVRSettings.asset")
        try FileManager.default.moveItem(at: settings, to: elsewhere)
        try FileManager.default.createSymbolicLink(at: settings, withDestinationURL: elsewhere)

        XCTAssertThrowsError(try GameCompatibilityFix.apply(inGameRoot: root))
        XCTAssertEqual(try Data(contentsOf: elsewhere), shipped)
    }

    func testBottleManagerAppliesFixesForTheProfilesGameFolder() throws {
        let temporary = try temporaryDirectory()
        let root = temporary.appendingPathComponent("data", isDirectory: true)
        let directory = root.appendingPathComponent("Bottles/Test", isDirectory: true)
        let prefix = directory.appendingPathComponent("prefix", isDirectory: true)
        let engineRoot = directory.appendingPathComponent("engine", isDirectory: true)
        try FileManager.default.createDirectory(
            at: engineRoot.appendingPathComponent("bin"), withIntermediateDirectories: true)
        let engine = BottleEngine(
            id: "test-pinned", kind: .pinned,
            wineBinary: engineRoot.appendingPathComponent("bin/wine"),
            wineserverBinary: engineRoot.appendingPathComponent("bin/wineserver"),
            root: engineRoot, supportsBasaltDXMT: true)
        let bottle = ManagedBottle(
            name: "Test", engine: engine, prefix: prefix, engineRoot: engineRoot,
            wineBinary: engineRoot.appendingPathComponent("bin/wine"))
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(bottle).write(to: directory.appendingPathComponent("bottle.json"))
        let game = prefix.appendingPathComponent("drive_c/Games/VTOL VR", isDirectory: true)
        try writeVTOL(into: game, settings: Data("StereoRenderingMode: 0\r\nMirrorView: 2\r\n".utf8))

        let manager = BottleManager(root: root, repoRoot: temporary.appendingPathComponent("repo"))
        try manager.saveProfile(LaunchProfile(
            name: "vtol", bottleName: "Test", source: .direct,
            executable: #"C:\Games\VTOL VR\VTOLVR.exe"#, gameRoot: #"C:\Games\VTOL VR"#))
        try manager.saveProfile(LaunchProfile(
            name: "no-folder", bottleName: "Test", source: .direct,
            executable: #"C:\Games\VTOL VR\VTOLVR.exe"#))

        XCTAssertEqual(try manager.applyGameCompatibilityFixes(profileName: "vtol"),
                       [.vtolVRSinglePass])
        XCTAssertTrue(try String(contentsOf: settingsURL(in: game), encoding: .utf8)
            .hasPrefix("StereoRenderingMode: 1\r\n"))
        XCTAssertEqual(try manager.applyGameCompatibilityFixes(profileName: "no-folder"), [],
                       "a profile without a game folder has nothing to fix")
        XCTAssertEqual(try manager.openVRTargets(profileName: "vtol"), [],
                       "the shared folder lookup still serves OpenVR support")
        XCTAssertThrowsError(try manager.openVRTargets(profileName: "no-folder"))

        // A folder added by hand: the game one level below the copied folder.
        let gorn = prefix.appendingPathComponent("drive_c/Games/GORN 2/game", isDirectory: true)
        try writeUnityGame("GORN2", into: gorn, settings: gorn2Shipped)
        try manager.saveProfile(LaunchProfile(
            name: "gorn-crash-handler", bottleName: "Test", source: .direct,
            executable: #"C:\Games\GORN 2\game\UnityCrashHandler64.exe"#, gameRoot: #"C:\Games\GORN 2"#))
        XCTAssertEqual(try manager.applyGameCompatibilityFixes(profileName: "gorn-crash-handler"), [],
                       "a profile that starts another program does not touch the game")
        try manager.saveProfile(LaunchProfile(
            name: "gorn", bottleName: "Test", source: .direct,
            executable: #"C:\Games\GORN 2\game\GORN2.exe"#, gameRoot: #"C:\Games\GORN 2"#))
        XCTAssertEqual(try manager.applyGameCompatibilityFixes(profileName: "gorn"),
                       [.gorn2SeparateEyePasses])
        XCTAssertTrue(try String(contentsOf: gorn.appendingPathComponent(
            "GORN2_Data/StreamingAssets/SteamVR/OpenVRSettings.asset"), encoding: .utf8)
            .hasPrefix("StereoRenderingMode: 0\r\n"))
    }

    // MARK: - Fixtures

    private func settingsURL(in root: URL) -> URL {
        root.appendingPathComponent("VTOLVR_Data/StreamingAssets/SteamVR/OpenVRSettings.asset")
    }

    private func vtolFolder(settings: Data) throws -> URL {
        let root = try temporaryDirectory()
        try writeVTOL(into: root, settings: settings)
        return root
    }

    private func writeVTOL(into root: URL, settings: Data) throws {
        try writeUnityGame("VTOLVR", into: root, settings: settings)
    }

    /// A Unity player as Valve's OpenVR plugin expects it: `<name>.exe` and
    /// `<name>_Data/StreamingAssets/SteamVR/OpenVRSettings.asset`.
    private func writeUnityGame(_ name: String, into root: URL, settings: Data) throws {
        let file = root.appendingPathComponent("\(name)_Data/StreamingAssets/SteamVR/OpenVRSettings.asset")
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("MZ".utf8).write(to: root.appendingPathComponent("\(name).exe"))
        try settings.write(to: file)
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(
            "GameCompatibilityFixTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }
}
