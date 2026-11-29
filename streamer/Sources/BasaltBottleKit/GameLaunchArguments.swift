import Foundation

enum GameLaunchArguments {
    static func additions(for executable: String, arguments: [String]) -> [String] {
        let filename = executable.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last
        guard filename?.lowercased() == "hlvr.exe" else { return [] }

        let existing = Set(arguments.map { $0.lowercased() })
        var required = ["-noasserts", "-nopassiveasserts"]
        if existing.isDisjoint(with: ["-vr", "-novr"]) {
            required.insert("-vr", at: 0)
        }
        return required.filter { !existing.contains($0) }
    }
}
