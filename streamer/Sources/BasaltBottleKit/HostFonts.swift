import Foundation

/// Unity's built-in Arial font carries no glyphs of its own: on Windows, Unity
/// finds Arial by reading the files in the Windows Fonts folder, not through
/// the font registry. Wine registers the Mac's fonts in the registry only, so
/// a new bottle's `C:\windows\Fonts` is empty and text drawn with that font
/// is missing: VTOL VR shows its settings and several menus without labels.
///
/// Arial cannot ship with TrailBridge. It is part of macOS
/// (`/System/Library/Fonts/Supplemental`), so the Mac's own copy is copied
/// into the bottle under the Windows file names before a launch.
public enum HostFonts {
    public static let macFontsFolder = URL(
        fileURLWithPath: "/System/Library/Fonts/Supplemental", isDirectory: true)

    /// Each Arial style: its file name on macOS and on Windows.
    static let arial: [(mac: String, windows: String)] = [
        ("Arial.ttf", "arial.ttf"),
        ("Arial Bold.ttf", "arialbd.ttf"),
        ("Arial Italic.ttf", "ariali.ttf"),
        ("Arial Bold Italic.ttf", "arialbi.ttf"),
    ]

    /// Copies each Arial style missing from the prefix's Fonts folder and
    /// returns the Windows file names it copied. A style already there under
    /// either name, in any letter case, stays as it is; a style the Mac does
    /// not have is skipped. A prefix without `drive_c/windows` is left alone.
    public static func installArial(intoPrefix prefix: URL, from source: URL = macFontsFolder,
                                    fileManager: FileManager = .default) throws -> [String] {
        let prefix = prefix.standardizedFileURL
        let windows = prefix.appendingPathComponent("drive_c/windows", isDirectory: true)
        let fonts = windows.appendingPathComponent("Fonts", isDirectory: true)
        try requireNoLinks(below: prefix, upTo: fonts, fileManager: fileManager)
        guard isDirectory(windows) else { return [] }
        if !fileManager.fileExists(atPath: fonts.path) {
            try fileManager.createDirectory(at: fonts, withIntermediateDirectories: false)
        }
        guard isDirectory(fonts) else {
            throw BottleToolError("\(fonts.lastPathComponent) in the bottle is not a folder")
        }

        let present = Set(try fileManager.contentsOfDirectory(atPath: fonts.path).map { $0.lowercased() })
        var copied = [String]()
        for style in arial
        where !present.contains(style.windows) && !present.contains(style.mac.lowercased()) {
            let from = source.appendingPathComponent(style.mac)
            guard isRegularFile(from) else { continue }
            try fileManager.copyItem(at: from, to: fonts.appendingPathComponent(style.windows))
            copied.append(style.windows)
        }
        return copied
    }

    /// Refuses a symbolic link in any folder between `prefix` and `folder`,
    /// so fonts are written only inside the bottle. The prefix itself may be
    /// reached through a link.
    private static func requireNoLinks(below prefix: URL, upTo folder: URL,
                                       fileManager: FileManager) throws {
        var component = folder
        while component.path != prefix.path && component.path != "/" {
            if (try? fileManager.destinationOfSymbolicLink(atPath: component.path)) != nil {
                throw BottleToolError("The path to the bottle's Fonts folder must not contain symbolic links")
            }
            component.deleteLastPathComponent()
        }
    }

    private static func isDirectory(_ url: URL) -> Bool {
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        return values?.isDirectory == true && values?.isSymbolicLink != true
    }

    private static func isRegularFile(_ url: URL) -> Bool {
        let values = try? url.resourceValues(forKeys: [.isRegularFileKey])
        return values?.isRegularFile == true
    }
}
