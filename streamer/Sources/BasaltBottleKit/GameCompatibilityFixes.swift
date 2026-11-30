import Foundation

/// Settings changes particular games need to show correctly through
/// TrailBridge. They run before every launch, because a game update or a
/// Steam file check puts the game's own files back. Before a fix changes a
/// file it keeps that file's current contents next to it as
/// `<name>.basalt-original`; when a game update has put the original back,
/// the next change replaces that copy with the file as the update left it.
public enum GameCompatibilityFix: String, CaseIterable, Sendable {
    /// VTOL VR (Unity 2020.3) draws both eyes in one pass through OpenVR.
    /// A separate pass per eye shows both eyes, but its volumetric clouds
    /// (OverCloud) then lose scene depth and draw over the cockpit in both
    /// eyes. VTOL VR therefore keeps single-pass instanced, and its launch
    /// asks the Direct3D 11 layer to report render-target array indices from
    /// any shader (`launchEnvironment(forWindowsExecutable:)`), which keeps
    /// the right eye drawn.
    case vtolVRSeparateEyePasses

    /// GORN 2 (Unity 2022.3) asks for the same single pass through OpenVR,
    /// and its right eye stays black through TrailBridge too. See
    /// `setStereoRenderingModeToMultiPass` for why.
    case gorn2SeparateEyePasses

    /// The Thrill of the Fight (Unity 2021.3) asks for the same single pass
    /// through OpenVR, and its right eye stays black through TrailBridge too.
    case thrillOfTheFightSeparateEyePasses

    /// The name of the game shown in the session log.
    public var gameName: String {
        switch self {
        case .vtolVRSeparateEyePasses: "VTOL VR"
        case .gorn2SeparateEyePasses: "GORN 2"
        case .thrillOfTheFightSeparateEyePasses: "The Thrill of the Fight"
        }
    }

    /// The name of the game's Unity player: `<name>.exe` starts it, and
    /// `<name>_Data` holds its data.
    private var unityPlayerName: String {
        switch self {
        case .vtolVRSeparateEyePasses: "VTOLVR"
        case .gorn2SeparateEyePasses: "GORN2"
        case .thrillOfTheFightSeparateEyePasses: "The Thrill Of The Fight"
        }
    }

    /// The `StereoRenderingMode` this fix writes: 0 is a separate pass per
    /// eye, 1 single-pass instanced.
    var stereoRenderingMode: Int {
        switch self {
        case .vtolVRSeparateEyePasses: 1
        case .gorn2SeparateEyePasses, .thrillOfTheFightSeparateEyePasses: 0
        }
    }

    /// Variables the launch of `windowsExecutable` adds for its game's fix,
    /// when the profile does not set them itself.
    public static func launchEnvironment(forWindowsExecutable windowsExecutable: String) -> [String: String] {
        let fileName = windowsExecutable.split(whereSeparator: { $0 == "\\" || $0 == "/" }).last
            .map(String.init)?.lowercased() ?? ""
        var environment = [String: String]()
        for fix in allCases where fix.stereoRenderingMode == 1
            && fileName == "\(fix.unityPlayerName).exe".lowercased() {
            environment["DXMT_BASALT_ARRAY_INDEX_FROM_ANY_SHADER"] = "1"
        }
        return environment
    }

    /// Applies every fix that matches the game in `gameRoot` and returns the
    /// ones that changed a file. A fix whose setting is already right
    /// changes nothing and is not returned.
    ///
    /// `executable` is the program the launch starts, when it is known. A
    /// fix then applies only to that program's own data; otherwise it looks
    /// for its game in `gameRoot` and the folders below it.
    public static func apply(inGameRoot gameRoot: URL, executable: URL? = nil,
                             fileManager: FileManager = .default) throws -> [GameCompatibilityFix] {
        try allCases.filter {
            try $0.apply(inGameRoot: gameRoot, executable: executable, fileManager: fileManager)
        }
    }

    static let originalSuffix = "basalt-original"

    /// How many folder levels below the game folder a fix looks for its
    /// game when the launched program is not known: a folder added by hand
    /// may keep the game one or two levels down, for example in `GORN 2/game`.
    static let searchDepth = 2

    private func apply(inGameRoot root: URL, executable: URL?, fileManager: FileManager) throws -> Bool {
        let root = root.standardizedFileURL
        guard let dataFolder = Self.unityDataFolder(
            named: unityPlayerName, in: root, executable: executable, fileManager: fileManager)
        else { return false }
        let settings = dataFolder.appendingPathComponent("StreamingAssets/SteamVR/OpenVRSettings.asset")
        guard fileManager.fileExists(atPath: settings.path) else { return false }
        try Self.requireNoLinks(below: root, upTo: settings, fileManager: fileManager)
        return try Self.setStereoRenderingMode(to: stereoRenderingMode, in: settings,
                                               fileManager: fileManager)
    }

    /// The data folder of the Unity player `<name>.exe`. A known executable
    /// inside the game folder decides alone: its own `<stem>_Data` when it
    /// is that player, nothing otherwise. Without one, the first
    /// `<name>.exe` found in `root` or the folders below it counts.
    static func unityDataFolder(named name: String, in root: URL, executable: URL?,
                                fileManager: FileManager) -> URL? {
        if let executable = executable?.standardizedFileURL,
           executable.path.hasPrefix(root.path + "/") {
            let fileName = executable.lastPathComponent
            guard fileName.lowercased() == "\(name).exe".lowercased(), isRegularFile(executable)
            else { return nil }
            let stem = String(fileName.dropLast(".exe".count))
            return executable.deletingLastPathComponent().appendingPathComponent("\(stem)_Data")
        }
        for folder in folders(in: root, depth: searchDepth, fileManager: fileManager)
        where isRegularFile(folder.appendingPathComponent("\(name).exe")) {
            return folder.appendingPathComponent("\(name)_Data")
        }
        return nil
    }

    /// `root` and the folders below it down to `depth` levels, shallowest
    /// first and in name order within a level. Hidden folders, symbolic
    /// links and Unity data folders are not entered.
    static func folders(in root: URL, depth: Int, fileManager: FileManager) -> [URL] {
        var result = [root]
        var level = [root]
        for _ in 0..<depth {
            var next = [URL]()
            for folder in level {
                let children = (try? fileManager.contentsOfDirectory(
                    at: folder, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                    options: [.skipsHiddenFiles])) ?? []
                next += children.filter { child in
                    let values = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                    return values?.isDirectory == true && values?.isSymbolicLink != true
                        && !child.lastPathComponent.hasSuffix("_Data")
                }.sorted { $0.lastPathComponent < $1.lastPathComponent }
            }
            result += next
            level = next
        }
        return result
    }

    private static func isRegularFile(_ url: URL) -> Bool {
        let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        return values?.isRegularFile == true && values?.isSymbolicLink != true
    }

    /// Refuses a file outside `root`, or one reached through a symbolic link
    /// in any folder between `root` and the file, so that a fix and its
    /// backup are written only inside the game folder.
    static func requireNoLinks(below root: URL, upTo file: URL, fileManager: FileManager) throws {
        let file = file.standardizedFileURL
        guard file.path.hasPrefix(root.path + "/") else {
            throw BottleToolError("\(file.lastPathComponent) is not inside the game folder")
        }
        var component = file
        while component.path != root.path && component.path != "/" {
            if (try? fileManager.destinationOfSymbolicLink(atPath: component.path)) != nil {
                throw BottleToolError("The path to \(file.lastPathComponent) must not contain symbolic links")
            }
            component.deleteLastPathComponent()
        }
    }

    /// Valve's Unity OpenVR plugin reads `StereoRenderingMode` from this
    /// file: 0 is a separate pass per eye, 1 single-pass instanced. Only the
    /// number on that one line changes; line endings and other lines stay.
    ///
    /// In single-pass instanced mode the plugin hands Unity one texture with
    /// a slice per eye and submits that texture for both eyes. Through
    /// TrailBridge the right eye of VTOL VR, GORN 2 and The Thrill of the
    /// Fight, all on Unity's built-in render pipeline, stays black in that
    /// mode, and a separate pass per eye shows both eyes. Which step loses
    /// the second slice is not confirmed: the Direct3D 11 layer reports that
    /// only a geometry shader can choose the render-target slice (DXMT fork
    /// patch 0004), which may turn Unity's single pass off, and OpenComposite
    /// may copy a slice of a multisampled texture that was never resolved.
    /// VTOL VR's right eye also stays black on Quest setups streamed by ALVR
    /// or Virtual Desktop. BRUTALISTICK VR, on Unity's Universal Render
    /// Pipeline, shows both eyes in single-pass mode.
    static func setStereoRenderingModeToMultiPass(in settings: URL,
                                                  fileManager: FileManager) throws -> Bool {
        try setStereoRenderingMode(to: 0, in: settings, fileManager: fileManager)
    }

    /// Writes `mode` on the `StereoRenderingMode` line; see
    /// `setStereoRenderingModeToMultiPass`.
    static func setStereoRenderingMode(to mode: Int, in settings: URL,
                                       fileManager: FileManager) throws -> Bool {
        let values = try settings.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey])
        guard values.isSymbolicLink != true, values.isRegularFile == true else {
            throw BottleToolError("\(settings.lastPathComponent) is not a regular file")
        }
        let backup = settings.appendingPathExtension(originalSuffix)
        if (try? fileManager.destinationOfSymbolicLink(atPath: backup.path)) != nil
            || (fileManager.fileExists(atPath: backup.path)
                && (try? backup.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile != true) {
            throw BottleToolError("\(backup.lastPathComponent) is not a regular file")
        }
        let original = try Data(contentsOf: settings)
        guard let text = String(data: original, encoding: .utf8) else { return false }
        let pattern = try NSRegularExpression(
            pattern: #"(?m)^(StereoRenderingMode:[ \t]*)([0-9]+)"#)
        let range = NSRange(text.startIndex..., in: text)
        let matches = pattern.matches(in: text, range: range)
        guard matches.count == 1, let match = matches.first,
              let valueRange = Range(match.range(at: 2), in: text) else { return false }
        guard text[valueRange] != String(mode) else { return false }

        var changed = text
        changed.replaceSubrange(valueRange, with: String(mode))
        try original.write(to: backup, options: .atomic)
        try Data(changed.utf8).write(to: settings, options: .atomic)
        return true
    }
}
