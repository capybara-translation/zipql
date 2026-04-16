import XCTest

final class ZipParserTests: XCTestCase {

    private func makeZip(_ files: [(name: String, content: String)]) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        for file in files {
            let target = dir.appendingPathComponent(file.name)
            let parent = target.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            try file.content.write(to: target, atomically: true, encoding: .utf8)
        }

        let zipURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).zip")
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        proc.currentDirectoryURL = dir
        proc.arguments = ["-r", "-q", zipURL.path, "."]
        try proc.run()
        proc.waitUntilExit()
        XCTAssertEqual(proc.terminationStatus, 0)
        return zipURL
    }

    func testSingleFile() throws {
        let url = try makeZip([("hello.txt", "Hello, World!")])
        defer { try? FileManager.default.removeItem(at: url) }

        let archive = try ZipParser().parse(contentsOf: url)
        let file = archive.entries.first { $0.name == "hello.txt" }
        XCTAssertNotNil(file)
        XCTAssertFalse(file!.isDirectory)
        XCTAssertEqual(file!.uncompressedSize, 13)
        XCTAssertFalse(file!.isEncrypted)
    }

    func testMultipleFiles() throws {
        let url = try makeZip([
            ("a.txt", "alpha"),
            ("b.txt", "beta"),
            ("c.txt", "gamma"),
        ])
        defer { try? FileManager.default.removeItem(at: url) }

        let archive = try ZipParser().parse(contentsOf: url)
        let fileEntries = archive.entries.filter { !$0.isDirectory }
        XCTAssertEqual(fileEntries.count, 3)
    }

    func testNestedDirectory() throws {
        let url = try makeZip([
            ("root.txt", "root"),
            ("sub/nested.txt", "nested"),
            ("sub/deep/leaf.txt", "leaf"),
        ])
        defer { try? FileManager.default.removeItem(at: url) }

        let archive = try ZipParser().parse(contentsOf: url)
        XCTAssertTrue(archive.entries.contains { $0.name.hasSuffix("sub/nested.txt") })
        XCTAssertTrue(archive.entries.contains { $0.name.hasSuffix("sub/deep/leaf.txt") })
    }

    func testUTF8Filename() throws {
        let url = try makeZip([("日本語.txt", "こんにちは")])
        defer { try? FileManager.default.removeItem(at: url) }

        let archive = try ZipParser().parse(contentsOf: url)
        XCTAssertTrue(archive.entries.contains { $0.name.contains("日本語.txt") })
    }

    func testLargerContentCompressed() throws {
        // Highly compressible content — should use Deflate (method 8)
        let content = String(repeating: "abcdefghij", count: 1000)
        let url = try makeZip([("big.txt", content)])
        defer { try? FileManager.default.removeItem(at: url) }

        let archive = try ZipParser().parse(contentsOf: url)
        let file = archive.entries.first { $0.name == "big.txt" }
        XCTAssertNotNil(file)
        XCTAssertEqual(file!.uncompressedSize, UInt64(content.utf8.count))
        XCTAssertLessThan(file!.compressedSize, file!.uncompressedSize)
        XCTAssertEqual(file!.compressionMethod, 8)
    }

    func testTotals() throws {
        let url = try makeZip([
            ("a.txt", "one"),
            ("b.txt", "two"),
        ])
        defer { try? FileManager.default.removeItem(at: url) }

        let archive = try ZipParser().parse(contentsOf: url)
        let files = archive.entries.filter { !$0.isDirectory }
        let expected = UInt64(files.reduce(0) { $0 + Int($1.uncompressedSize) })
        XCTAssertEqual(archive.totalUncompressedSize, expected)
    }

    func testNotAZipFile() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).zip")
        try "not a zip file".write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }

        XCTAssertThrowsError(try ZipParser().parse(contentsOf: url))
    }
}
