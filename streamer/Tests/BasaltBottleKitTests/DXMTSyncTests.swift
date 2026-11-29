import XCTest
@testable import BasaltBottleKit

/// A launch brings an environment's DXMT files in line with the build, so a
/// DXMT fix reaches environments that an older build prepared.
final class DXMTSyncTests: XCTestCase {
    private var temporary: URL!
    private var root: URL { temporary.appendingPathComponent("data", isDirectory: true) }
    private var fork: URL { temporary.appendingPathComponent("runtime/build/dxmt/fork-install") }
    private let modules = ["d3d10core.dll", "d3d11.dll", "dxgi.dll", "winemetal.dll"]

    override func setUpWithError() throws {
        temporary = FileManager.default.temporaryDirectory.appendingPathComponent(
            "BasaltDXMTSync-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { [temporary] in try? FileManager.default.removeItem(at: temporary!) }
        // The pinned Wine that engine discovery finds, as in a built checkout.
        let provider = temporary.appendingPathComponent(
            "runtime/build/dxmt/toolchain/wine-11.10/Wine Devel.app/Contents/Resources/wine",
            isDirectory: true)
        for executable in ["bin/wine", "bin/wineserver"] {
            try write("#!/bin/sh\n", to: provider.appendingPathComponent(executable))
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o755],
                ofItemAtPath: provider.appendingPathComponent(executable).path)
        }
        try write("mac-driver", to: provider.appendingPathComponent("lib/wine/x86_64-unix/winemac.so"))
        try writeFork(version: "new")
    }

    func testReplacesOlderDXMTFilesAndLeavesTheSameOnesAlone() throws {
        let bottle = try makeBottle("gorn-2", engineID: BottleEngineDiscovery.pinnedDXMTEngineID,
                                    dxmtInstalled: true, installedVersion: "old")
        let manager = BottleManager(root: root, repoRoot: temporary)

        XCTAssertTrue(try manager.syncDXMT(in: "gorn-2"))
        for module in modules {
            XCTAssertEqual(try read(system32(bottle).appendingPathComponent(module)), "new-\(module)")
            XCTAssertEqual(try read(engineWindows(bottle).appendingPathComponent(module)), "new-\(module)")
        }
        XCTAssertEqual(try read(engineUnix(bottle)), "new-unix")

        // Already in line with the build: nothing is written.
        XCTAssertFalse(try manager.syncDXMT(in: "gorn-2"))
    }

    func testLeavesAnEnvironmentWithoutDXMTToPrepare() throws {
        let bottle = try makeBottle("fresh", engineID: BottleEngineDiscovery.pinnedDXMTEngineID,
                                    dxmtInstalled: false, installedVersion: "old")
        let manager = BottleManager(root: root, repoRoot: temporary)

        XCTAssertFalse(try manager.syncDXMT(in: "fresh"))
        XCTAssertEqual(try read(system32(bottle).appendingPathComponent("d3d11.dll")), "old-d3d11.dll")
    }

    func testLeavesAnEnvironmentOnAnotherEngineToPrepare() throws {
        // "Prepare" replaces such an engine; a launch must not copy files into it.
        let bottle = try makeBottle("legacy", engineID: "pinned-wine-8.17-dxmt-0.80",
                                    dxmtInstalled: true, installedVersion: "old")
        let manager = BottleManager(root: root, repoRoot: temporary)

        XCTAssertFalse(try manager.syncDXMT(in: "legacy"))
        XCTAssertEqual(try read(engineUnix(bottle)), "old-unix")
    }

    func testABuildWithoutTheDXMTForkChangesNothing() throws {
        let bottle = try makeBottle("gorn-2", engineID: BottleEngineDiscovery.pinnedDXMTEngineID,
                                    dxmtInstalled: true, installedVersion: "old")
        try FileManager.default.removeItem(
            at: fork.appendingPathComponent("x86_64-windows/dxgi.dll"))
        let manager = BottleManager(root: root, repoRoot: temporary)

        XCTAssertFalse(try manager.syncDXMT(in: "gorn-2"))
        XCTAssertEqual(try read(system32(bottle).appendingPathComponent("d3d11.dll")), "old-d3d11.dll")
    }

    // MARK: - Helpers

    private func writeFork(version: String) throws {
        for module in modules {
            try write("\(version)-\(module)", to: fork.appendingPathComponent("x86_64-windows/\(module)"))
        }
        try write("\(version)-unix", to: fork.appendingPathComponent("x86_64-unix/winemetal.so"))
    }

    private func makeBottle(_ name: String, engineID: String, dxmtInstalled: Bool,
                            installedVersion: String) throws -> ManagedBottle {
        let directory = root.appendingPathComponent("Bottles/\(name)", isDirectory: true)
        let engine = directory.appendingPathComponent("engine", isDirectory: true)
        let wine = engine.appendingPathComponent("bin/wine")
        let prefix = directory.appendingPathComponent("prefix", isDirectory: true)
        try write("#!/bin/sh\n", to: wine)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wine.path)
        try FileManager.default.createDirectory(at: prefix, withIntermediateDirectories: true)
        let provider = BottleEngine(
            id: engineID, kind: .pinned, wineBinary: wine,
            wineserverBinary: engine.appendingPathComponent("bin/wineserver"),
            root: engine, supportsBasaltDXMT: true)
        var bottle = ManagedBottle(name: name, engine: provider, prefix: prefix,
                                   engineRoot: engine, wineBinary: wine)
        bottle.dxmtInstalled = dxmtInstalled
        bottle.runtimeInstalled = true
        for module in modules {
            try write("\(installedVersion)-\(module)", to: system32(bottle).appendingPathComponent(module))
            try write("\(installedVersion)-\(module)", to: engineWindows(bottle).appendingPathComponent(module))
        }
        try write("\(installedVersion)-unix", to: engineUnix(bottle))
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(bottle).write(to: directory.appendingPathComponent("bottle.json"))
        return bottle
    }

    private func system32(_ bottle: ManagedBottle) -> URL {
        URL(fileURLWithPath: bottle.prefixPath).appendingPathComponent("drive_c/windows/system32")
    }

    private func engineWindows(_ bottle: ManagedBottle) -> URL {
        URL(fileURLWithPath: bottle.engineRootPath).appendingPathComponent("lib/wine/x86_64-windows")
    }

    private func engineUnix(_ bottle: ManagedBottle) -> URL {
        URL(fileURLWithPath: bottle.engineRootPath).appendingPathComponent("lib/wine/x86_64-unix/winemetal.so")
    }

    private func write(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func read(_ url: URL) throws -> String {
        try String(contentsOf: url, encoding: .utf8)
    }
}
