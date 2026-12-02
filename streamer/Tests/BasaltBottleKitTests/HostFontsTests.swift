import XCTest
@testable import BasaltBottleKit

final class HostFontsTests: XCTestCase {
    func testMissingArialStylesAreCopiedUnderWindowsNames() throws {
        let source = try macFonts(["Arial.ttf", "Arial Bold.ttf", "Arial Italic.ttf", "Arial Bold Italic.ttf"])
        let prefix = try bottlePrefix()

        XCTAssertEqual(try HostFonts.installArial(intoPrefix: prefix, from: source),
                       ["arial.ttf", "arialbd.ttf", "ariali.ttf", "arialbi.ttf"])
        let fonts = prefix.appendingPathComponent("drive_c/windows/Fonts")
        XCTAssertEqual(try Data(contentsOf: fonts.appendingPathComponent("arialbd.ttf")),
                       Data("Arial Bold.ttf".utf8))
        XCTAssertEqual(try HostFonts.installArial(intoPrefix: prefix, from: source), [],
                       "copied fonts are not copied again")
    }

    func testAFontAlreadyInTheBottleStays() throws {
        let source = try macFonts(["Arial.ttf", "Arial Bold.ttf"])
        let prefix = try bottlePrefix()
        let fonts = prefix.appendingPathComponent("drive_c/windows/Fonts")
        try FileManager.default.createDirectory(at: fonts, withIntermediateDirectories: true)
        // Copied by hand under the Mac's name, or a font the user chose.
        try Data("user's own".utf8).write(to: fonts.appendingPathComponent("Arial.ttf"))
        try Data("user's own".utf8).write(to: fonts.appendingPathComponent("ARIALBD.TTF"))

        XCTAssertEqual(try HostFonts.installArial(intoPrefix: prefix, from: source), [])
        XCTAssertEqual(try Data(contentsOf: fonts.appendingPathComponent("Arial.ttf")), Data("user's own".utf8))
    }

    func testAStyleTheMacLacksIsSkipped() throws {
        let source = try macFonts(["Arial.ttf"])
        let prefix = try bottlePrefix()
        XCTAssertEqual(try HostFonts.installArial(intoPrefix: prefix, from: source), ["arial.ttf"])
    }

    func testAPrefixWithoutWindowsIsLeftAlone() throws {
        let source = try macFonts(["Arial.ttf"])
        let prefix = try temporaryDirectory()
        XCTAssertEqual(try HostFonts.installArial(intoPrefix: prefix, from: source), [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: prefix.appendingPathComponent("drive_c").path))
    }

    func testALinkedFontsFolderIsRefused() throws {
        let source = try macFonts(["Arial.ttf"])
        let prefix = try bottlePrefix()
        let elsewhere = try temporaryDirectory()
        try FileManager.default.createSymbolicLink(
            at: prefix.appendingPathComponent("drive_c/windows/Fonts"), withDestinationURL: elsewhere)

        XCTAssertThrowsError(try HostFonts.installArial(intoPrefix: prefix, from: source))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: elsewhere.path), [])
    }

    func testBottleManagerCopiesIntoTheProfilesBottle() throws {
        let temporary = try temporaryDirectory()
        let root = temporary.appendingPathComponent("data", isDirectory: true)
        let directory = root.appendingPathComponent("Bottles/Test", isDirectory: true)
        let prefix = directory.appendingPathComponent("prefix", isDirectory: true)
        let engineRoot = directory.appendingPathComponent("engine", isDirectory: true)
        try FileManager.default.createDirectory(
            at: engineRoot.appendingPathComponent("bin"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: prefix.appendingPathComponent("drive_c/windows"), withIntermediateDirectories: true)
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

        let manager = BottleManager(root: root, repoRoot: temporary.appendingPathComponent("repo"))
        try manager.saveProfile(LaunchProfile(
            name: "vtol", bottleName: "Test", source: .direct,
            executable: #"C:\Games\VTOL VR\VTOLVR.exe"#))

        XCTAssertEqual(try manager.installHostFonts(profileName: "vtol", from: try macFonts(["Arial.ttf"])),
                       ["arial.ttf"])
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: prefix.appendingPathComponent("drive_c/windows/Fonts/arial.ttf").path))
    }

    // MARK: - Fixtures

    /// A stand-in for the Mac's font folder: each file holds its own name.
    private func macFonts(_ names: [String]) throws -> URL {
        let folder = try temporaryDirectory()
        for name in names { try Data(name.utf8).write(to: folder.appendingPathComponent(name)) }
        return folder
    }

    /// A prefix as Wine creates it, with an empty `drive_c/windows`.
    private func bottlePrefix() throws -> URL {
        let prefix = try temporaryDirectory()
        try FileManager.default.createDirectory(
            at: prefix.appendingPathComponent("drive_c/windows"), withIntermediateDirectories: true)
        return prefix
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(
            "HostFontsTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }
}
