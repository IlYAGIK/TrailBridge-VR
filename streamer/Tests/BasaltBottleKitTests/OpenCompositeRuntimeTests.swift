import Foundation
import XCTest
@testable import BasaltBottleKit

final class OpenCompositeRuntimeTests: XCTestCase {
    func testRuntimeMigratesRepairsAndUninstallsForBothArchitectures() throws {
        for architecture in [OpenCompositeArchitecture.x64, .x86] {
            let fixture = try makeFixture(architecture)
            let (manager, prefix, target, artifact) = fixture
            let original = try Data(contentsOf: target)
            let extra = prefix.appendingPathComponent("drive_c/Games/Alyx/plugins/openvr_api.dll")
            try FileManager.default.createDirectory(at: extra.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try original.write(to: extra)
            let artifactBytes = try Data(contentsOf: artifact)
            let module = target.deletingLastPathComponent().appendingPathComponent("XRSDKOpenVR.dll")
            try makeOpenVRPE(architecture: architecture, imported: "VR_GetGenericInterface",
                             additionalImports: [
                                "VRHeadsetView", "VR_ShutdownInternal", "VR_InitInternal2", "VR_GetInitToken",
                                "VR_IsInterfaceVersionValid", "VR_GetVRInitErrorAsSymbol",
                             ]).write(to: module)
            for dll in [target, extra] {
                XCTAssertEqual(try manager.installOpenComposite(profileName: "alyx", artifact: artifact,
                                                                 targetDLL: dll), dll)
                XCTAssertEqual(try Data(contentsOf: dll), artifactBytes)
            }
            XCTAssertNil(try manager.loadProfile("alyx").openCompositeRuntimeArchitecture)

            let existingPath = vrPath(prefix, user: "steamuser")
            let otherUserPath = vrPath(prefix, user: "Jane Doe")
            let publicPath = vrPath(prefix, user: "Public")
            for url in [existingPath, otherUserPath, publicPath] {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                        withIntermediateDirectories: true)
            }
            let oldPath = Data(#"{"runtime":["C:\\SteamVR"]}"#.utf8)
            try oldPath.write(to: existingPath)
            try oldPath.write(to: publicPath)
            // The incompatible module can be beside a different target from the selected DLL.
            let incompatible = extra.deletingLastPathComponent().appendingPathComponent("vr.dll")
            try makeOpenVRPE(architecture: architecture, imported: "VRControlPanel", additionalImports: [
                "VR_GetGenericInterface", "VR_GetInitToken", "VR_GetVRInitErrorAsEnglishDescription",
                "VR_GetVRInitErrorAsSymbol", "VR_InitInternal2", "VR_IsInterfaceVersionValid", "VR_ShutdownInternal",
            ]).write(to: incompatible)
            let steamUpdate = original + Data("new Valve DLL".utf8)
            try steamUpdate.write(to: extra)

            let dllName = architecture == .x64 ? "vrclient_x64.dll" : "vrclient.dll"
            let dll = prefix.appendingPathComponent("drive_c/OpenComposite/bin/\(dllName)")
            let ini = dll.deletingLastPathComponent().appendingPathComponent("opencomposite.ini")
            let userBackup = existingPath.appendingPathExtension("basalt-original")
            let userMarker = existingPath.appendingPathExtension("basalt-managed")
            XCTAssertEqual(try manager.installOpenComposite(profileName: "alyx", artifact: artifact,
                                                             targetDLL: target), dll)
            XCTAssertEqual(try manager.loadProfile("alyx").openCompositeRuntimeArchitecture, architecture)
            XCTAssertTrue(try manager.isOpenCompositeRuntimeInstalled(profileName: "alyx"))
            XCTAssertEqual(try Data(contentsOf: target), original)
            XCTAssertEqual(try Data(contentsOf: extra), steamUpdate)
            for restored in [target, extra] {
                XCTAssertFalse(exists(restored.appendingPathExtension("basalt-original")))
                XCTAssertFalse(exists(restored.deletingLastPathComponent().appendingPathComponent("opencomposite.ini")))
            }

            let runtimePath = try Data(contentsOf: existingPath)
            let record = try XCTUnwrap(JSONSerialization.jsonObject(with: runtimePath) as? [String: Any])
            XCTAssertEqual(record["runtime"] as? [String], [#"C:\OpenComposite"#])
            XCTAssertEqual(record["config"] as? [String], [#"C:\OpenComposite\config"#])
            XCTAssertEqual(record["log"] as? [String], [#"C:\OpenComposite\logs"#])
            XCTAssertEqual(record["jsonid"] as? String, "vrpathreg")
            XCTAssertEqual(record["version"] as? Int, 1)
            XCTAssertTrue(record["external_drivers"] is NSNull)
            XCTAssertEqual(try Data(contentsOf: userBackup), oldPath)
            XCTAssertEqual(try Data(contentsOf: publicPath), oldPath)
            XCTAssertFalse(exists(publicPath.appendingPathExtension("basalt-managed")))
            XCTAssertEqual(try Data(contentsOf: otherUserPath), runtimePath)

            try Data("updated game DLL".utf8).write(to: target)
            try Data("replaced runtime DLL".utf8).write(to: dll)
            try FileManager.default.removeItem(at: ini)
            try oldPath.write(to: existingPath)
            try FileManager.default.removeItem(at: otherUserPath)
            XCTAssertFalse(try manager.isOpenCompositeRuntimeInstalled(profileName: "alyx"))
            XCTAssertTrue(try manager.repairOpenComposite(profileName: "alyx"))
            XCTAssertTrue(try manager.isOpenCompositeRuntimeInstalled(profileName: "alyx"))
            XCTAssertFalse(try manager.repairOpenComposite(profileName: "alyx"))
            XCTAssertEqual(try Data(contentsOf: dll), artifactBytes)
            XCTAssertEqual(try Data(contentsOf: target), Data("updated game DLL".utf8))
            XCTAssertTrue(try String(contentsOf: ini, encoding: .utf8).contains("initUsingVulkan=false"))

            try manager.uninstallOpenComposite(profileName: "alyx")
            XCTAssertNil(try manager.loadProfile("alyx").openCompositeRuntimeArchitecture)
            XCTAssertEqual(try Data(contentsOf: existingPath), oldPath)
            for removed in [dll, ini, userBackup, userMarker, otherUserPath,
                            otherUserPath.appendingPathExtension("basalt-managed")] {
                XCTAssertFalse(exists(removed), removed.lastPathComponent)
            }
        }
    }

    func testExportedInternalAccessorKeepsDLLReplacement() throws {
        let (manager, _, target, artifact) = try makeFixture(.x64)
        try makeOpenVRPE(architecture: .x64, imported: "VRControlPanel", additionalImports: ["VRHeadsetView"])
            .write(to: target.deletingLastPathComponent().appendingPathComponent("vr.dll"))
        let bytes = makeOpenVRPE(architecture: .x64, exported: "VRControlPanel")
            + Data("OCOVR OpenComposite".utf8)
        try bytes.write(to: artifact)
        XCTAssertEqual(try manager.installOpenComposite(profileName: "alyx", artifact: artifact, targetDLL: target),
                       target)
        XCTAssertNil(try manager.loadProfile("alyx").openCompositeRuntimeArchitecture)
    }

    func testRuntimePathsStayInstalledUntilLastProfileIsDeleted() throws {
        let (manager, prefix, target, artifact) = try makeFixture(.x64)
        let path = vrPath(prefix, user: "steamuser")
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        let original = Data(#"{"runtime":["C:\\SteamVR"]}"#.utf8)
        try original.write(to: path)
        try makeOpenVRPE(architecture: .x64, imported: "VRControlPanel")
            .write(to: target.deletingLastPathComponent().appendingPathComponent("vr.dll"))
        var otherProfile = try manager.loadProfile("alyx")
        otherProfile.name = "alyx-other"
        try manager.saveProfile(otherProfile)
        _ = try manager.installOpenComposite(profileName: "alyx", artifact: artifact, targetDLL: target)
        _ = try manager.installOpenComposite(profileName: "alyx-other", artifact: artifact, targetDLL: target)

        try manager.deleteProfile("alyx")
        XCTAssertThrowsError(try manager.loadProfile("alyx"))
        XCTAssertTrue(try manager.isOpenCompositeRuntimeInstalled(profileName: "alyx-other"))
        try manager.deleteProfile("alyx-other")
        XCTAssertEqual(try Data(contentsOf: path), original)
        XCTAssertFalse(exists(path.appendingPathExtension("basalt-original")))
        XCTAssertFalse(exists(path.appendingPathExtension("basalt-managed")))
        XCTAssertFalse(exists(prefix.appendingPathComponent("drive_c/OpenComposite/bin/vrclient_x64.dll")))
        XCTAssertFalse(exists(prefix.appendingPathComponent("drive_c/OpenComposite/bin/opencomposite.ini")))
        try manager.saveProfile(otherProfile)
        _ = try manager.installOpenComposite(profileName: otherProfile.name, artifact: artifact, targetDLL: target)
        XCTAssertTrue(try manager.isOpenCompositeRuntimeInstalled(profileName: otherProfile.name))
    }

    func testRuntimeSetupAdoptsOnlyOwnedLeftovers() throws {
        let (manager, prefix, target, artifact) = try makeFixture(.x64)
        try makeOpenVRPE(architecture: .x64, imported: "VRControlPanel")
            .write(to: target.deletingLastPathComponent().appendingPathComponent("vr.dll"))
        let path = vrPath(prefix, user: "steamuser")
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        let original = Data(#"{"runtime":["C:\SteamVR"]}"#.utf8)
        try original.write(to: path)
        let initialProfile = try manager.loadProfile("alyx")
        let dll = try manager.installOpenComposite(profileName: "alyx", artifact: artifact, targetDLL: target)
        let ini = dll.deletingLastPathComponent().appendingPathComponent("opencomposite.ini")
        let marker = path.appendingPathExtension("basalt-managed")
        let managedINI = try Data(contentsOf: ini)
        let managedMarker = try Data(contentsOf: marker)
        let artifactBytes = try Data(contentsOf: artifact)
        // Simulate a profile deletion by an earlier version.
        try manager.saveProfile(initialProfile)
        for (file, ownedBytes) in [(dll, artifactBytes), (ini, managedINI), (marker, managedMarker)] {
            try Data("unmanaged".utf8).write(to: file)
            XCTAssertThrowsError(try manager.installOpenComposite(
                profileName: "alyx", artifact: artifact, targetDLL: target))
            XCTAssertNil(try manager.loadProfile("alyx").openCompositeRuntimeArchitecture)
            try ownedBytes.write(to: file)
        }
        _ = try manager.installOpenComposite(profileName: "alyx", artifact: artifact, targetDLL: target)
        XCTAssertTrue(try manager.isOpenCompositeRuntimeInstalled(profileName: "alyx"))
        try manager.deleteProfile("alyx")
        XCTAssertEqual(try Data(contentsOf: path), original)
    }

    func testRuntimeRecoversCacheAndPreservesUserINI() throws {
        let (manager, _, target, artifact) = try makeFixture(.x64)
        try makeOpenVRPE(architecture: .x64, imported: "VRControlPanel")
            .write(to: target.deletingLastPathComponent().appendingPathComponent("vr.dll"))
        let dll = try manager.installOpenComposite(profileName: "alyx", artifact: artifact, targetDLL: target)
        let ini = dll.deletingLastPathComponent().appendingPathComponent("opencomposite.ini")
        let custom = Data("supersampleRatio=0.8".utf8)
        try custom.write(to: ini)
        let cache = manager.openCompositeCacheURL(for: .x64)
        let artifactBytes = try Data(contentsOf: artifact)
        try FileManager.default.removeItem(at: cache)
        for damaged in [false, true] {
            if damaged { try Data("invalid cache".utf8).write(to: cache) }
            XCTAssertTrue(try manager.isOpenCompositeRuntimeInstalled(profileName: "alyx"))
            XCTAssertTrue(try manager.repairOpenComposite(profileName: "alyx"))
            XCTAssertEqual(try Data(contentsOf: cache), artifactBytes)
            XCTAssertEqual(try Data(contentsOf: ini), custom)
            XCTAssertFalse(try manager.repairOpenComposite(profileName: "alyx"))
        }
        try FileManager.default.removeItem(at: cache)
        try (makeOpenVRPE(architecture: .x86) + Data("OCOVR OpenComposite".utf8)).write(to: dll)
        XCTAssertFalse(try manager.isOpenCompositeRuntimeInstalled(profileName: "alyx"))
        XCTAssertThrowsError(try manager.repairOpenComposite(profileName: "alyx"))
        try manager.uninstallOpenComposite(profileName: "alyx")
        XCTAssertEqual(try Data(contentsOf: ini), custom)
    }

    func testManagedPrefixAndCacheRootMayBeSymlinks() throws {
        let (manager, prefix, target, artifact) = try makeFixture(.x64)
        try makeOpenVRPE(architecture: .x64, imported: "VRControlPanel")
            .write(to: target.deletingLastPathComponent().appendingPathComponent("vr.dll"))
        for folder in [prefix, manager.paths.root] {
            let moved = folder.deletingLastPathComponent().appendingPathComponent(folder.lastPathComponent + "-real")
            try FileManager.default.moveItem(at: folder, to: moved)
            try FileManager.default.createSymbolicLink(at: folder, withDestinationURL: moved)
        }
        _ = try manager.installOpenComposite(profileName: "alyx", artifact: artifact, targetDLL: target)
        XCTAssertTrue(try manager.isOpenCompositeRuntimeInstalled(profileName: "alyx"))
        XCTAssertFalse(try manager.repairOpenComposite(profileName: "alyx"))
        try manager.uninstallOpenComposite(profileName: "alyx")
    }

    func testCLIProfileSavePreservesRuntimeArchitecture() throws {
        let (manager, _, target, artifact) = try makeFixture(.x64)
        try makeOpenVRPE(architecture: .x64, imported: "VRControlPanel")
            .write(to: target.deletingLastPathComponent().appendingPathComponent("vr.dll"))
        _ = try manager.installOpenComposite(profileName: "alyx", artifact: artifact, targetDLL: target)
        let process = Process()
        process.executableURL = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
            .appendingPathComponent("basaltctl")
        process.arguments = ["--root", manager.paths.root.path, "profile", "add", "alyx",
                             "--bottle", "Test", "--source", "direct", "--exe", "hlvr.exe",
                             "--title", "Updated title"]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        let saved = try manager.loadProfile("alyx")
        XCTAssertEqual(saved.title, "Updated title")
        XCTAssertEqual(saved.openCompositeRuntimeArchitecture, .x64)
    }

    func testRuntimePreflightsSymlinksWithoutChangingGameOrUserFiles() throws {
        let (manager, prefix, target, artifact) = try makeFixture(.x64)
        let original = try Data(contentsOf: target)
        try makeOpenVRPE(architecture: .x64, imported: "VRControlPanel")
            .write(to: target.deletingLastPathComponent().appendingPathComponent("vr.dll"))
        let file = vrPath(prefix, user: "steamuser")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: target)
        XCTAssertThrowsError(try manager.installOpenComposite(profileName: "alyx", artifact: artifact,
                                                               targetDLL: target)) {
            XCTAssertTrue($0.localizedDescription.contains("symbolic links"))
        }
        XCTAssertEqual(try Data(contentsOf: target), original)
        XCTAssertNil(try manager.loadProfile("alyx").openCompositeRuntimeArchitecture)
        XCTAssertFalse(exists(prefix.appendingPathComponent("drive_c/OpenComposite")))
    }

    func testAlyxLaunchCommandAddsArgumentsWithoutSavingThem() throws {
        let (manager, prefix, _, _) = try makeFixture(.x64)
        let control = prefix.appendingPathComponent("control")
        try Data().write(to: control)
        let command = try manager.profileLaunchCommand("alyx", controlFile: control)
        let flags = ["-vr", "-noasserts", "-nopassiveasserts"]
        XCTAssertEqual(command.addedAlyxArguments, flags)
        XCTAssertEqual(Array(command.arguments.dropFirst()), flags)
        XCTAssertEqual(try manager.loadProfile("alyx").arguments, [])
        let flat = try manager.profileLaunchCommand("alyx", controlFile: control, additionalArguments: ["-novr"])
        XCTAssertEqual(Array(flat.arguments.dropFirst()), ["-novr", "-noasserts", "-nopassiveasserts"])
    }

    private func vrPath(_ prefix: URL, user: String) -> URL {
        prefix.appendingPathComponent("drive_c/users/\(user)/AppData/Local/openvr/openvrpaths.vrpath")
    }

    private func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    private func makeFixture(_ architecture: OpenCompositeArchitecture) throws
        -> (BottleManager, URL, URL, URL) {
        let temporary = FileManager.default.temporaryDirectory
            .appendingPathComponent("BasaltOpenVR-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: temporary) }
        let root = temporary.appendingPathComponent("data")
        let directory = root.appendingPathComponent("Bottles/Test")
        let prefix = directory.appendingPathComponent("prefix")
        let engineRoot = directory.appendingPathComponent("engine")
        let wine = engineRoot.appendingPathComponent("bin/wine")
        let target = prefix.appendingPathComponent("drive_c/Games/Alyx/game/bin/win64/openvr_api.dll")
        for folder in [wine.deletingLastPathComponent(), target.deletingLastPathComponent()] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try Data("#!/bin/sh\n".utf8).write(to: wine)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wine.path)
        let engine = BottleEngine(id: "test", kind: .pinned, wineBinary: wine,
            wineserverBinary: engineRoot.appendingPathComponent("bin/wineserver"),
            root: engineRoot, supportsBasaltDXMT: true)
        var bottle = ManagedBottle(name: "Test", engine: engine, prefix: prefix,
                                   engineRoot: engineRoot, wineBinary: wine)
        bottle.dxmtInstalled = true
        bottle.runtimeInstalled = true
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(bottle).write(to: directory.appendingPathComponent("bottle.json"))
        let manager = BottleManager(root: root, repoRoot: temporary)
        try manager.saveProfile(LaunchProfile(name: "alyx", bottleName: "Test", source: .direct,
            executable: #"C:\Games\Alyx\game\bin\win64\hlvr.exe"#, gameRoot: #"C:\Games\Alyx"#))
        try makeOpenVRPE(architecture: architecture, exported: "VRControlPanel").write(to: target)
        let artifact = temporary.appendingPathComponent("openvr_api.dll")
        let bytes = makeOpenVRPE(architecture: architecture, exported: "VR_InitInternal")
            + Data("OCOVR OpenComposite".utf8)
        try bytes.write(to: artifact)
        return (manager, prefix, target, artifact)
    }
}
