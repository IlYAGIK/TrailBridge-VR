import Foundation

/// The on-disk PE tables needed to compare named imports with DLL exports.
struct PEImage {
    private struct Section {
        let rva: Int
        let rawOffset: Int
        let rawSize: Int
    }

    private let bytes: Data
    private let sections: [Section]
    private let headerSize: Int
    private let directories: Int
    private let directoryCount: Int
    private let thunkSize: Int

    init?(_ bytes: Data) {
        func read(_ offset: Int, _ width: Int) -> Int? {
            Self.read(bytes, at: offset, width: width).map(Int.init)
        }
        guard read(0, 2) == 0x5a4d, let pe = read(60, 4), pe >= 64,
              read(pe, 4) == 0x4550, let sectionCount = read(pe + 6, 2),
              let optionalSize = read(pe + 20, 2) else { return nil }
        let optional = pe + 24
        let directoryOffset: Int
        switch read(optional, 2) {
        case 0x10b:
            directoryOffset = 96
            thunkSize = 4
        case 0x20b:
            directoryOffset = 112
            thunkSize = 8
        default: return nil
        }
        let table = optional + optionalSize
        guard optionalSize >= directoryOffset, table <= bytes.count,
              sectionCount <= (bytes.count - table) / 40,
              let headerSize = read(optional + 60, 4), headerSize <= bytes.count,
              let directoryCount = read(optional + directoryOffset - 4, 4),
              directoryCount <= (optionalSize - directoryOffset) / 8 else { return nil }
        var sections = [Section]()
        for index in 0..<sectionCount {
            let entry = table + index * 40
            guard let rva = read(entry + 12, 4), let rawSize = read(entry + 16, 4),
                  let rawOffset = read(entry + 20, 4), rawOffset <= bytes.count,
                  rawSize <= bytes.count - rawOffset else { return nil }
            sections.append(Section(rva: rva, rawOffset: rawOffset, rawSize: rawSize))
        }
        self.bytes = bytes
        self.sections = sections
        self.headerSize = headerSize
        self.directories = optional + directoryOffset
        self.directoryCount = directoryCount
    }

    private static func read(_ bytes: Data, at offset: Int, width: Int) -> UInt64? {
        guard offset >= 0, offset <= bytes.count - width else { return nil }
        return (0..<width).reduce(UInt64(0)) {
            $0 | (UInt64(bytes[bytes.startIndex + offset + $1]) << (8 * $1))
        }
    }

    private func read(_ offset: Int, _ width: Int = 4) -> Int? {
        Self.read(bytes, at: offset, width: width).map(Int.init)
    }

    private func fileRange(at rva: Int) -> Range<Int>? {
        guard rva > 0, rva <= UInt32.max else { return nil }
        if rva < headerSize { return rva..<headerSize }
        for section in sections where rva >= section.rva && rva - section.rva < section.rawSize {
            return (section.rawOffset + rva - section.rva)..<(section.rawOffset + section.rawSize)
        }
        return nil
    }

    private func name(at rva: Int) -> String? {
        guard let range = fileRange(at: rva) else { return nil }
        let start = bytes.startIndex + range.lowerBound
        let limit = bytes.startIndex + range.upperBound
        guard let end = bytes[start..<limit].firstIndex(of: 0), end > start else { return nil }
        return String(bytes: bytes[start..<end], encoding: .utf8)
    }

    private func directory(_ index: Int) -> (rva: Int, size: Int)? {
        let entry = directories + index * 8
        guard index < directoryCount, let rva = read(entry), let size = read(entry + 4),
              rva != 0 else { return nil }
        return (rva, size)
    }

    func exportedNames() -> Set<String>? {
        guard let directory = directory(0) else { return [] }
        guard directory.size >= 40, let header = fileRange(at: directory.rva), header.count >= 40,
              let count = read(header.lowerBound + 24),
              let namesRVA = read(header.lowerBound + 32) else { return nil }
        guard count > 0 else { return [] }
        guard let names = fileRange(at: namesRVA), count <= names.count / 4 else { return nil }
        var result = Set<String>()
        for index in 0..<count {
            guard let rva = read(names.lowerBound + index * 4),
                  let symbol = name(at: rva) else { return nil }
            result.insert(symbol)
        }
        return result
    }

    func importedNames(from library: String) -> Set<String>? {
        guard let directory = directory(1) else { return [] }
        guard let descriptors = fileRange(at: directory.rva) else { return nil }
        var result = Set<String>()
        // The Windows loader walks to the null descriptor even if the size excludes it.
        for index in 0..<(descriptors.count / 20) {
            let entry = descriptors.lowerBound + index * 20
            guard let lookup = read(entry), let nameRVA = read(entry + 12),
                  let address = read(entry + 16) else { return nil }
            if lookup == 0, nameRVA == 0, address == 0,
               read(entry + 4) == 0, read(entry + 8) == 0 { return result }
            guard let dll = name(at: nameRVA) else { return nil }
            guard dll.caseInsensitiveCompare(library) == .orderedSame else { continue }
            guard let names = thunkNames(at: lookup == 0 ? address : lookup) else { return nil }
            result.formUnion(names)
        }
        return nil
    }

    private func thunkNames(at rva: Int) -> Set<String>? {
        guard let thunks = fileRange(at: rva) else { return nil }
        let ordinalFlag = UInt64(1) << (thunkSize * 8 - 1)
        var result = Set<String>()
        for index in 0..<(thunks.count / thunkSize) {
            guard let thunk = Self.read(bytes, at: thunks.lowerBound + index * thunkSize,
                                        width: thunkSize) else { return nil }
            if thunk == 0 { return result }
            if thunk & ordinalFlag != 0 { continue }
            guard thunk <= UInt32.max - 2, let symbol = name(at: Int(thunk) + 2) else { return nil }
            result.insert(symbol)
        }
        return nil
    }
}
