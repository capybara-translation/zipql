import XCTest

final class ZipParserTests: XCTestCase {

    private func makeZip(_ files: [(name: String, content: String)]) throws -> URL {
        let zipPath = "/usr/bin/zip"
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: zipPath), "/usr/bin/zip not available")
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
        proc.executableURL = URL(fileURLWithPath: zipPath)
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

    func testEmptyZip() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let zipPath = "/usr/bin/zip"
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: zipPath), "/usr/bin/zip not available")

        let zipURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).zip")
        defer { try? FileManager.default.removeItem(at: zipURL) }

        // Create an empty zip by zipping an empty directory's contents with no matches
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: zipPath)
        proc.currentDirectoryURL = dir
        proc.arguments = ["-q", zipURL.path, "--no-dir-entries", "-r", "."]
        proc.standardError = FileHandle.nullDevice
        try proc.run()
        proc.waitUntilExit()

        // /usr/bin/zip exits 12 ("nothing to do") for empty dirs; build minimal empty zip manually
        // EOCD record only: signature + 18 zero bytes
        var eocd = Data([0x50, 0x4B, 0x05, 0x06])
        eocd.append(Data(repeating: 0, count: 18))
        try eocd.write(to: zipURL)

        let archive = try ZipParser().parse(contentsOf: zipURL)
        XCTAssertEqual(archive.entries.count, 0)
        XCTAssertEqual(archive.totalUncompressedSize, 0)
        XCTAssertEqual(archive.totalCompressedSize, 0)
        XCTAssertFalse(archive.isZip64)
    }

    func testTruncatedCentralDirectory() throws {
        // Build a ZIP where EOCD claims a CD of 100 bytes but the file is too short
        var data = Data()
        // Fake central directory (only 10 bytes instead of claimed 100)
        data.append(Data(repeating: 0xAA, count: 10))
        // EOCD
        data.append(contentsOf: [0x50, 0x4B, 0x05, 0x06])  // signature
        data.append(contentsOf: [0x00, 0x00])                // disk number
        data.append(contentsOf: [0x00, 0x00])                // disk with CD
        data.append(contentsOf: [0x01, 0x00])                // entries on disk
        data.append(contentsOf: [0x01, 0x00])                // total entries
        data.append(contentsOf: [0x64, 0x00, 0x00, 0x00])   // CD size = 100
        data.append(contentsOf: [0x00, 0x00, 0x00, 0x00])   // CD offset = 0
        data.append(contentsOf: [0x00, 0x00])                // comment length

        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).zip")
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        XCTAssertThrowsError(try ZipParser().parse(contentsOf: url)) { error in
            XCTAssertEqual((error as? ZipParserError), .truncatedCentralDirectory)
        }
    }

    func testFileNotFound() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("nonexistent-\(UUID().uuidString).zip")
        XCTAssertThrowsError(try ZipParser().parse(contentsOf: url)) { error in
            guard case ZipParserError.readFailed = error else {
                XCTFail("Expected readFailed, got \(error)")
                return
            }
        }
    }

    func testZipComment() throws {
        let zipPath = "/usr/bin/zip"
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: zipPath), "/usr/bin/zip not available")

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try "test".write(to: dir.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)

        let zipURL = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).zip")
        defer { try? FileManager.default.removeItem(at: zipURL) }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: zipPath)
        proc.currentDirectoryURL = dir
        proc.arguments = ["-q", "-z", zipURL.path, "a.txt"]
        let pipe = Pipe()
        pipe.fileHandleForWriting.write("Hello comment\n.\n".data(using: .utf8)!)
        pipe.fileHandleForWriting.closeFile()
        proc.standardInput = pipe
        try proc.run()
        proc.waitUntilExit()
        XCTAssertEqual(proc.terminationStatus, 0)

        let archive = try ZipParser().parse(contentsOf: zipURL)
        XCTAssertTrue(archive.comment.contains("Hello comment"))
    }
}
