import Foundation

struct ZipEntry {
    let name: String
    let isDirectory: Bool
    let compressedSize: UInt64
    let uncompressedSize: UInt64
    let compressionMethod: UInt16
    let crc32: UInt32
    let modificationDate: Date?
    let isEncrypted: Bool
}

struct ZipArchive {
    let entries: [ZipEntry]
    let comment: String
    let isZip64: Bool
    let totalUncompressedSize: UInt64
    let totalCompressedSize: UInt64
}

enum ZipParserError: Error, LocalizedError, Equatable {
    case fileTooSmall
    case eocdNotFound
    case truncatedCentralDirectory
    case centralDirectoryTooLarge
    case readFailed(String)

    var errorDescription: String? {
        switch self {
        case .fileTooSmall: return "File is too small to be a ZIP archive"
        case .eocdNotFound: return "End-of-central-directory record not found"
        case .truncatedCentralDirectory: return "Central directory is truncated"
        case .centralDirectoryTooLarge: return "Central directory exceeds size limit"
        case .readFailed(let msg): return "Read failed: \(msg)"
        }
    }
}

final class ZipParser {

    // Signatures
    private static let eocdSignature: UInt32 = 0x06054b50
    private static let zip64EocdLocatorSignature: UInt32 = 0x07064b50
    private static let zip64EocdSignature: UInt32 = 0x06064b50
    private static let centralDirSignature: UInt32 = 0x02014b50

    private static let maxEocdSearch: Int = 65557  // 22 + 65535
    private static let maxCentralDirectorySize: UInt64 = 50 * 1024 * 1024  // 50 MB

    private static let cp437Encoding: String.Encoding = {
        let cfEnc = CFStringEncoding(CFStringEncodings.dosLatinUS.rawValue)
        let nsEnc = CFStringConvertEncodingToNSStringEncoding(cfEnc)
        return String.Encoding(rawValue: nsEnc)
    }()

    func parse(contentsOf url: URL) throws -> ZipArchive {
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: url)
        } catch {
            throw ZipParserError.readFailed(error.localizedDescription)
        }
        defer { try? handle.close() }

        let fileSize: UInt64
        do {
            fileSize = try handle.seekToEnd()
        } catch {
            throw ZipParserError.readFailed(error.localizedDescription)
        }

        guard fileSize >= 22 else { throw ZipParserError.fileTooSmall }

        // 1. Locate EOCD
        let searchLength = Int(min(UInt64(Self.maxEocdSearch), fileSize))
        let searchStart = fileSize - UInt64(searchLength)
        try handle.seek(toOffset: searchStart)
        let tail = handle.readData(ofLength: searchLength)
        guard tail.count >= 22 else { throw ZipParserError.eocdNotFound }

        guard let eocdRelative = findEOCD(in: tail) else {
            throw ZipParserError.eocdNotFound
        }

        let eocd = tail.subdata(in: eocdRelative..<tail.count)
        guard eocd.count >= 22 else { throw ZipParserError.eocdNotFound }

        var cdEntryCount = UInt64(eocd.readUInt16(at: 10))
        var cdSize = UInt64(eocd.readUInt32(at: 12))
        var cdOffset = UInt64(eocd.readUInt32(at: 16))
        let commentLen = Int(eocd.readUInt16(at: 20))
        let comment: String
        if eocd.count >= 22 + commentLen, commentLen > 0 {
            let commentData = eocd.subdata(in: 22..<(22 + commentLen))
            comment = String(data: commentData, encoding: .utf8)
                ?? String(data: commentData, encoding: .isoLatin1)
                ?? ""
        } else {
            comment = ""
        }

        // 2. ZIP64 detection — sentinel values 0xFFFFFFFF in classic EOCD fields
        var isZip64 = false
        if cdEntryCount == 0xFFFF || cdSize == 0xFFFFFFFF || cdOffset == 0xFFFFFFFF {
            isZip64 = true
            let eocdAbsolute = searchStart + UInt64(eocdRelative)
            if eocdAbsolute >= 20 {
                try handle.seek(toOffset: eocdAbsolute - 20)
                let locator = handle.readData(ofLength: 20)
                if locator.count == 20, locator.readUInt32(at: 0) == Self.zip64EocdLocatorSignature {
                    let zip64EocdOffset = locator.readUInt64(at: 8)
                    try handle.seek(toOffset: zip64EocdOffset)
                    let zip64Head = handle.readData(ofLength: 56)
                    if zip64Head.count >= 56, zip64Head.readUInt32(at: 0) == Self.zip64EocdSignature {
                        cdEntryCount = zip64Head.readUInt64(at: 32)
                        cdSize = zip64Head.readUInt64(at: 40)
                        cdOffset = zip64Head.readUInt64(at: 48)
                    }
                }
            }
        }

        // 3. Read central directory
        guard cdSize <= Self.maxCentralDirectorySize else {
            throw ZipParserError.centralDirectoryTooLarge
        }
        try handle.seek(toOffset: cdOffset)
        let cdData = handle.readData(ofLength: Int(cdSize))
        guard UInt64(cdData.count) == cdSize else {
            throw ZipParserError.truncatedCentralDirectory
        }

        var entries: [ZipEntry] = []
        entries.reserveCapacity(Int(cdEntryCount))

        var cursor = 0
        while cursor + 46 <= cdData.count {
            let signature = cdData.readUInt32(at: cursor)
            if signature != Self.centralDirSignature { break }

            let gpFlag = cdData.readUInt16(at: cursor + 8)
            let method = cdData.readUInt16(at: cursor + 10)
            let dosTime = cdData.readUInt16(at: cursor + 12)
            let dosDate = cdData.readUInt16(at: cursor + 14)
            let crc32 = cdData.readUInt32(at: cursor + 16)
            var compSize = UInt64(cdData.readUInt32(at: cursor + 20))
            var uncompSize = UInt64(cdData.readUInt32(at: cursor + 24))
            let nameLen = Int(cdData.readUInt16(at: cursor + 28))
            let extraLen = Int(cdData.readUInt16(at: cursor + 30))
            let commentLen = Int(cdData.readUInt16(at: cursor + 32))
            let externalAttrs = cdData.readUInt32(at: cursor + 38)

            let nameStart = cursor + 46
            let extraStart = nameStart + nameLen
            let commentStart = extraStart + extraLen
            let recordEnd = commentStart + commentLen
            if recordEnd > cdData.count { break }

            let nameData = cdData.subdata(in: nameStart..<extraStart)
            let utf8Flag = (gpFlag & 0x0800) != 0
            let name: String
            if utf8Flag {
                name = String(data: nameData, encoding: .utf8) ?? ""
            } else {
                name = String(data: nameData, encoding: .utf8)
                    ?? String(data: nameData, encoding: Self.cp437Encoding)
                    ?? String(data: nameData, encoding: .isoLatin1)
                    ?? ""
            }

            // ZIP64 extra field
            if compSize == 0xFFFFFFFF || uncompSize == 0xFFFFFFFF {
                let extraData = cdData.subdata(in: extraStart..<commentStart)
                var ex = 0
                while ex + 4 <= extraData.count {
                    let tag = extraData.readUInt16(at: ex)
                    let size = Int(extraData.readUInt16(at: ex + 2))
                    if tag == 0x0001, ex + 4 + size <= extraData.count {
                        var off = ex + 4
                        if uncompSize == 0xFFFFFFFF, off + 8 <= ex + 4 + size {
                            uncompSize = extraData.readUInt64(at: off); off += 8
                        }
                        if compSize == 0xFFFFFFFF, off + 8 <= ex + 4 + size {
                            compSize = extraData.readUInt64(at: off); off += 8
                        }
                        break
                    }
                    ex += 4 + size
                }
            }

            let isEncrypted = (gpFlag & 0x0001) != 0
            let isDirectory = name.hasSuffix("/") || (externalAttrs & 0x10) != 0
            let date = Self.dosDateTime(date: dosDate, time: dosTime)

            entries.append(ZipEntry(
                name: name,
                isDirectory: isDirectory,
                compressedSize: compSize,
                uncompressedSize: uncompSize,
                compressionMethod: method,
                crc32: crc32,
                modificationDate: date,
                isEncrypted: isEncrypted
            ))

            cursor = recordEnd
        }

        let totalU = entries.reduce(UInt64(0)) { $0 + $1.uncompressedSize }
        let totalC = entries.reduce(UInt64(0)) { $0 + $1.compressedSize }

        return ZipArchive(
            entries: entries,
            comment: comment,
            isZip64: isZip64,
            totalUncompressedSize: totalU,
            totalCompressedSize: totalC
        )
    }

    // MARK: - Helpers

    private func findEOCD(in data: Data) -> Int? {
        // Scan backwards for the EOCD signature
        guard data.count >= 22 else { return nil }
        var i = data.count - 22
        while i >= 0 {
            if data[i] == 0x50,
               data[i + 1] == 0x4b,
               data[i + 2] == 0x05,
               data[i + 3] == 0x06 {
                return i
            }
            i -= 1
        }
        return nil
    }

    private static func dosDateTime(date: UInt16, time: UInt16) -> Date? {
        if date == 0 && time == 0 { return nil }
        let day = Int(date & 0x1F)
        let month = Int((date >> 5) & 0x0F)
        let year = Int((date >> 9) & 0x7F) + 1980
        let second = Int((time & 0x1F) * 2)
        let minute = Int((time >> 5) & 0x3F)
        let hour = Int((time >> 11) & 0x1F)

        var comps = DateComponents()
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = hour
        comps.minute = minute
        comps.second = second
        return Calendar(identifier: .gregorian).date(from: comps)
    }
}

// MARK: - Data read helpers

private extension Data {
    func readUInt16(at offset: Int) -> UInt16 {
        guard offset + 2 <= count else { return 0 }
        let b0 = UInt16(self[startIndex + offset])
        let b1 = UInt16(self[startIndex + offset + 1])
        return b0 | (b1 << 8)
    }

    func readUInt32(at offset: Int) -> UInt32 {
        guard offset + 4 <= count else { return 0 }
        let b0 = UInt32(self[startIndex + offset])
        let b1 = UInt32(self[startIndex + offset + 1])
        let b2 = UInt32(self[startIndex + offset + 2])
        let b3 = UInt32(self[startIndex + offset + 3])
        return b0 | (b1 << 8) | (b2 << 16) | (b3 << 24)
    }

    func readUInt64(at offset: Int) -> UInt64 {
        guard offset + 8 <= count else { return 0 }
        var v: UInt64 = 0
        for i in 0..<8 {
            v |= UInt64(self[startIndex + offset + i]) << (8 * i)
        }
        return v
    }
}
