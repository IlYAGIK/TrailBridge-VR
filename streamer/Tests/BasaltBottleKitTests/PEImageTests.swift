import Foundation
import XCTest
@testable import BasaltBottleKit

final class PEImageTests: XCTestCase {
    func testPE32AndPE32PlusReadNamedImportsAndExports() throws {
        for architecture in [OpenCompositeArchitecture.x86, .x64] {
            let bytes = makeOpenVRPE(architecture: architecture, imported: "VRControlPanel",
                                     exported: "VR_InitInternal", useImportAddressTable: architecture == .x86)
            let image = try XCTUnwrap(PEImage(bytes))
            XCTAssertEqual(image.importedNames(from: "openvr_api.dll"), ["VRControlPanel"])
            XCTAssertEqual(image.importedNames(from: "unrelated.dll"), [])
            XCTAssertEqual(image.exportedNames(), ["VR_InitInternal"])
        }
    }

    func testImportDescriptorsIgnoreDeclaredSizeAndSupportDataSlices() throws {
        var bytes = makeOpenVRPE(architecture: .x64, imported: "VRControlPanel",
                                 exported: "VR_InitInternal")
        for declaredSize: UInt8 in [0, 20] {
            bytes[0xd4] = declaredSize
            let padded = Data(repeating: 0xff, count: 15) + bytes
            let slice = padded.dropFirst(15)
            let image = try XCTUnwrap(PEImage(slice))
            XCTAssertEqual(image.importedNames(from: "openvr_api.dll"), ["VRControlPanel"])
            XCTAssertEqual(image.exportedNames(), ["VR_InitInternal"])
        }
        bytes[0xd0] = 0xec
        bytes[0xd1] = 0x13 // Descriptor table starts exactly 20 bytes before the section ends.
        bytes.replaceSubrange(0x5ec..<0x600, with: bytes[0x200..<0x214])
        XCTAssertNil(try XCTUnwrap(PEImage(bytes)).importedNames(from: "openvr_api.dll"))
    }

    func testOrdinalsAndStringsOutsideTablesDoNotCountAsImports() throws {
        let image = try XCTUnwrap(PEImage(makeOpenVRPE(architecture: .x64)))
        XCTAssertEqual(image.importedNames(from: "openvr_api.dll"), [])
        XCTAssertEqual(image.exportedNames(), [])
    }

    func testInvalidRVAsAndTruncationAreRejected() throws {
        let bytes = makeOpenVRPE(architecture: .x64, imported: "VRControlPanel", exported: "VR_InitInternal")
        XCTAssertNil(PEImage(bytes.prefix(63)))
        XCTAssertNil(PEImage(bytes.dropLast()))
        var badImport = bytes
        badImport[0x30c] = 0x20
        // The x64 thunk's high dword must be zero for a named import.
        XCTAssertNil(try XCTUnwrap(PEImage(badImport)).importedNames(from: "openvr_api.dll"))
        var badExport = bytes
        badExport[0x381] = 0x20 // Export name RVA now falls outside the section.
        XCTAssertNil(try XCTUnwrap(PEImage(badExport)).exportedNames())
    }
}

/// One file-backed section at RVA 0x1000, raw offset 0x200. The import table
/// includes an ordinal even when no by-name import is requested.
func makeOpenVRPE(architecture: OpenCompositeArchitecture, imported: String? = nil,
                  exported: String? = nil, useImportAddressTable: Bool = false,
                  additionalImports: [String] = []) -> Data {
    var bytes = Data(repeating: 0, count: 0x600)
    func put(_ offset: Int, _ value: UInt64, _ width: Int = 4) {
        for index in 0..<width {
            bytes[offset + index] = UInt8(truncatingIfNeeded: value >> (index * 8))
        }
    }
    func string(_ offset: Int, _ value: String) {
        bytes.replaceSubrange(offset..<(offset + value.utf8.count), with: value.utf8)
    }

    let is64 = architecture == .x64
    let optional = 0x58
    let directory = optional + (is64 ? 112 : 96)
    let section = directory + 16 * 8
    put(0, 0x5a4d, 2)
    put(0x3c, 0x40)
    put(0x40, 0x4550)
    put(0x44, is64 ? 0x8664 : 0x14c, 2)
    put(0x46, 1, 2)
    put(0x54, UInt64(section - optional), 2)
    put(0x56, 0x2000, 2)
    put(optional, is64 ? 0x20b : 0x10b, 2)
    put(optional + 60, 0x200)
    put(directory - 4, 16)
    put(section + 8, 0x500)
    put(section + 12, 0x1000)
    put(section + 16, 0x400)
    put(section + 20, 0x200)

    put(directory + 8, 0x1000)
    put(directory + 12, 40)
    put(0x200, useImportAddressTable ? 0 : 0x1100)
    put(0x20c, 0x10a0)
    put(0x210, 0x1100)
    string(0x2a0, "OpenVR_API.DLL")
    let thunkWidth = is64 ? 8 : 4
    put(0x300, (UInt64(1) << (thunkWidth * 8 - 1)) | 27, thunkWidth)
    if let imported {
        // The name sits past the additional names: with seven of them, the
        // 64-bit thunk array reaches 0x350 and would overwrite a name at 0x340.
        put(0x300 + thunkWidth, 0x13c0, thunkWidth)
        string(0x5c2, imported)
    } else {
        string(0x342, "VRControlPanel")
    }

    for (index, symbol) in additionalImports.enumerated() {
        let name = 0x400 + index * 0x30
        put(0x300 + (index + 2) * thunkWidth, UInt64(0x1000 + name - 0x200), thunkWidth)
        string(name + 2, symbol)
    }

    if let exported {
        put(directory, 0x1060)
        put(directory + 4, 40)
        put(0x260 + 24, 1)
        put(0x260 + 32, 0x1180)
        put(0x380, 0x11a0)
        string(0x3a0, exported)
    }
    return bytes
}
