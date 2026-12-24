import Foundation
import zlib

struct ZipLimits: Sendable {
    var maxArchiveBytes = EffectPackageRules.maxArchiveBytes
    var maxExtractedBytes = EffectPackageRules.maxExtractedBytes
    var maxEntryCount = EffectPackageRules.maxEntries
    var maxSingleFileBytes = EffectPackageRules.maxSingleFileBytes
    var maxCompressionRatio = EffectPackageRules.maxCompressionRatio
}

struct ZipEntry: Sendable {
    let name: String
    let isDirectory: Bool
    let compressionMethod: UInt16
    let compressedSize: Int
    let uncompressedSize: Int
    let crc32: UInt32
    let localHeaderOffset: Int
    let dataOffset: Int
    let externalAttributes: UInt32
}

struct ZipReadError: LocalizedError, Sendable {
    let message: String
    var errorDescription: String? { message }
}

/// Minimal, strict, read-only ZIP reader. It accepts stored and deflated entries,
/// rejects multi-disk/encrypted/link entries and enforces caller supplied limits.
struct ZipReader: Sendable {
    private let data: Data
    let entries: [ZipEntry]
    let limits: ZipLimits

    init(data: Data, limits: ZipLimits = ZipLimits()) throws {
        guard data.count <= limits.maxArchiveBytes else {
            throw ZipReadError(message: "效果包超过 20MB 上限")
        }
        guard data.count >= 22 else {
            throw ZipReadError(message: "不是完整的 ZIP 文件")
        }
        self.data = data
        self.limits = limits

        guard let eocd = Self.findEndOfCentralDirectory(in: data) else {
            throw ZipReadError(message: "找不到 ZIP 目录结束记录")
        }
        let diskNumber = data.le16(eocd + 4)
        let directoryDisk = data.le16(eocd + 6)
        let entriesOnDisk = data.le16(eocd + 8)
        let entryCount = data.le16(eocd + 10)
        let directorySize = Int(data.le32(eocd + 12))
        let directoryOffset = Int(data.le32(eocd + 16))
        guard diskNumber == 0, directoryDisk == 0, entriesOnDisk == entryCount else {
            throw ZipReadError(message: "不支持分卷 ZIP")
        }
        guard Int(entryCount) <= limits.maxEntryCount else {
            throw ZipReadError(message: "ZIP 条目数量超过上限 \(limits.maxEntryCount)")
        }
        guard directoryOffset >= 0, directorySize >= 0,
              directoryOffset <= data.count, directorySize <= data.count - directoryOffset,
              directoryOffset + directorySize <= eocd else {
            throw ZipReadError(message: "ZIP 中央目录越界或损坏")
        }

        var result: [ZipEntry] = []
        var cursor = directoryOffset
        var totalUncompressed = 0

        for _ in 0..<Int(entryCount) {
            guard cursor + 46 <= data.count, data.le32(cursor) == 0x0201_4B50 else {
                throw ZipReadError(message: "ZIP 中央目录条目损坏")
            }
            let flags = data.le16(cursor + 8)
            let method = data.le16(cursor + 10)
            let crc = data.le32(cursor + 16)
            let compressed = Int(data.le32(cursor + 20))
            let uncompressed = Int(data.le32(cursor + 24))
            let nameLength = Int(data.le16(cursor + 28))
            let extraLength = Int(data.le16(cursor + 30))
            let commentLength = Int(data.le16(cursor + 32))
            let diskStart = data.le16(cursor + 34)
            let externalAttributes = data.le32(cursor + 38)
            let localOffset = Int(data.le32(cursor + 42))
            let nameStart = cursor + 46
            let next = nameStart + nameLength + extraLength + commentLength
            guard next <= data.count else {
                throw ZipReadError(message: "ZIP 中央目录名称越界")
            }
            guard diskStart == 0 else {
                throw ZipReadError(message: "不支持分卷 ZIP 条目")
            }
            guard flags & 0x0001 == 0, flags & 0x0040 == 0 else {
                throw ZipReadError(message: "不支持加密的 ZIP 条目")
            }
            guard method == 0 || method == 8 else {
                throw ZipReadError(message: "不支持的 ZIP 压缩方式")
            }
            guard compressed >= 0, uncompressed >= 0, uncompressed <= limits.maxSingleFileBytes else {
                throw ZipReadError(message: "单个条目解压后超过 32MB 上限")
            }
            guard compressed <= data.count else {
                throw ZipReadError(message: "ZIP 压缩数据长度不合法")
            }
            totalUncompressed += uncompressed
            guard totalUncompressed <= limits.maxExtractedBytes else {
                throw ZipReadError(message: "解压后总大小超过 80MB 上限")
            }
            if uncompressed > 0 {
                let ratio = Double(uncompressed) / Double(max(compressed, 1))
                guard ratio <= limits.maxCompressionRatio else {
                    throw ZipReadError(message: "ZIP 压缩比异常，已停止解压")
                }
            }
            guard let name = String(data: data.subdata(in: nameStart..<nameStart + nameLength), encoding: .utf8)
                    ?? String(data: data.subdata(in: nameStart..<nameStart + nameLength), encoding: .isoLatin1) else {
                throw ZipReadError(message: "ZIP 条目名称无法解码")
            }
            let isDirectory = name.hasSuffix("/")
            // Unix mode lives in the high 16 bits when the archive was made on Unix.
            let madeByUnix = (data.le16(cursor + 4) >> 8) == 3
            if madeByUnix {
                let fileType = (externalAttributes >> 16) & 0xF000
                if fileType == 0xA000 {
                    throw ZipReadError(message: "ZIP 含有不允许的符号链接")
                }
                if fileType != 0, fileType != 0x8000, fileType != 0x4000 {
                    throw ZipReadError(message: "ZIP 含有不允许的特殊文件")
                }
            }
            // Local header is needed to find the actual compressed bytes.
            guard localOffset >= 0, localOffset + 30 <= data.count, data.le32(localOffset) == 0x0403_4B50 else {
                throw ZipReadError(message: "ZIP 本地文件头损坏")
            }
            let localNameLength = Int(data.le16(localOffset + 26))
            let localExtraLength = Int(data.le16(localOffset + 28))
            let localNameStart = localOffset + 30
            let localDataStart = localNameStart + localNameLength + localExtraLength
            guard localNameStart + localNameLength <= data.count,
                  localDataStart <= data.count,
                  compressed <= data.count - localDataStart,
                  localDataStart + compressed <= directoryOffset else {
                throw ZipReadError(message: "ZIP 本地数据越界")
            }
            let localName = String(data: data.subdata(in: localNameStart..<localNameStart + localNameLength), encoding: .utf8)
                ?? String(data: data.subdata(in: localNameStart..<localNameStart + localNameLength), encoding: .isoLatin1)
            guard localName == name else {
                throw ZipReadError(message: "ZIP 本地文件头与中央目录名称不一致")
            }
            result.append(
                ZipEntry(
                    name: name, isDirectory: isDirectory, compressionMethod: method,
                    compressedSize: compressed, uncompressedSize: uncompressed, crc32: crc,
                    localHeaderOffset: localOffset, dataOffset: localDataStart,
                    externalAttributes: externalAttributes
                )
            )
            cursor = next
        }
        self.entries = result
    }

    func extract(_ entry: ZipEntry) throws -> Data {
        guard entry.compressedSize >= 0, entry.uncompressedSize >= 0,
              entry.dataOffset + entry.compressedSize <= data.count else {
            throw ZipReadError(message: "ZIP 数据范围无效")
        }
        if entry.isDirectory {
            return Data()
        }
        let compressed = data.subdata(in: entry.dataOffset..<entry.dataOffset + entry.compressedSize)
        let output: Data
        if entry.compressionMethod == 0 {
            guard compressed.count == entry.uncompressedSize else {
                throw ZipReadError(message: "ZIP 条目长度与声明不一致")
            }
            output = compressed
        } else {
            output = try Self.inflateRaw(compressed, expectedSize: entry.uncompressedSize)
        }
        guard output.count == entry.uncompressedSize, CRC32.checksum(output) == entry.crc32 else {
            throw ZipReadError(message: "ZIP 条目校验失败")
        }
        return output
    }

    private static func findEndOfCentralDirectory(in data: Data) -> Int? {
        guard data.count >= 22 else { return nil }
        let lower = max(0, data.count - 22 - 65_535)
        var index = data.count - 22
        while index >= lower {
            if data[index] == 0x50, data[index + 1] == 0x4B, data[index + 2] == 0x05, data[index + 3] == 0x06 {
                let commentLength = Int(data.le16(index + 20))
                if index + 22 + commentLength == data.count {
                    return index
                }
            }
            index -= 1
        }
        return nil
    }

    private static func inflateRaw(_ input: Data, expectedSize: Int) throws -> Data {
        guard expectedSize >= 0 else { throw ZipReadError(message: "ZIP 解压尺寸无效") }
        if expectedSize == 0 { return Data() }
        var output = Data(count: expectedSize)
        var totalOut: UInt = 0
        let result: Int32 = input.withUnsafeBytes { inputRaw in
            output.withUnsafeMutableBytes { outputRaw in
                var stream = z_stream()
                let initStatus = inflateInit2_(
                    &stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)
                )
                guard initStatus == Z_OK else { return initStatus }
                defer { inflateEnd(&stream) }
                guard let inputBase = inputRaw.bindMemory(to: Bytef.self).baseAddress,
                      let outputBase = outputRaw.bindMemory(to: Bytef.self).baseAddress else {
                    return Int32(Z_STREAM_ERROR)
                }
                stream.next_in = UnsafeMutablePointer<Bytef>(mutating: inputBase)
                stream.avail_in = UInt32(inputRaw.count)
                stream.next_out = outputBase
                stream.avail_out = UInt32(expectedSize)
                let status = inflate(&stream, Z_FINISH)
                totalOut = stream.total_out
                return status
            }
        }
        guard result == Z_STREAM_END, totalOut == UInt(expectedSize) else {
            throw ZipReadError(message: "ZIP 解压失败或数据长度不符")
        }
        return output
    }
}

// MARK: - Writer (stored entries; every output is a valid standard ZIP)

struct ZipWriteError: LocalizedError, Sendable {
    let message: String
    var errorDescription: String? { message }
}

struct ZipWriter: Sendable {
    private struct WrittenEntry {
        let name: String
        let crc: UInt32
        let size: UInt32
        let offset: UInt32
        let dosTime: UInt16
        let dosDate: UInt16
    }

    private var payload = Data()
    private var written: [WrittenEntry] = []

    mutating func addFile(path: String, data: Data) throws {
        guard EffectPackageRules.isValidRelativeAssetPath(path) || EffectPackageRules.fixedFiles.contains(path) else {
            throw ZipWriteError(message: "导出路径不合法：\(path)")
        }
        guard written.count < EffectPackageRules.maxEntries else {
            throw ZipWriteError(message: "导出文件数量超过上限")
        }
        let nameData = Data(path.utf8)
        guard nameData.count <= Int(UInt16.max) else {
            throw ZipWriteError(message: "导出文件名过长")
        }
        let crc = CRC32.checksum(data)
        let size = UInt32(data.count)
        let offset = UInt32(payload.count)
        let (dosTime, dosDate) = Self.dosDateTime(Date())
        // Local file header
        payload.appendLE32(0x0403_4B50)
        payload.appendLE16(20)
        payload.appendLE16(0x0800) // UTF-8 names
        payload.appendLE16(0)      // stored
        payload.appendLE16(dosTime)
        payload.appendLE16(dosDate)
        payload.appendLE32(crc)
        payload.appendLE32(size)
        payload.appendLE32(size)
        payload.appendLE16(UInt16(nameData.count))
        payload.appendLE16(0)
        payload.append(nameData)
        payload.append(data)
        written.append(WrittenEntry(name: path, crc: crc, size: size, offset: offset, dosTime: dosTime, dosDate: dosDate))
    }

    mutating func finalize() throws -> Data {
        let directoryOffset = payload.count
        var directory = Data()
        for entry in written {
            let nameData = Data(entry.name.utf8)
            directory.appendLE32(0x0201_4B50)
            directory.appendLE16((3 << 8) | 20) // Unix, zip 2.0
            directory.appendLE16(20)
            directory.appendLE16(0x0800)
            directory.appendLE16(0)
            directory.appendLE16(entry.dosTime)
            directory.appendLE16(entry.dosDate)
            directory.appendLE32(entry.crc)
            directory.appendLE32(entry.size)
            directory.appendLE32(entry.size)
            directory.appendLE16(UInt16(nameData.count))
            directory.appendLE16(0)
            directory.appendLE16(0)
            directory.appendLE16(0)
            directory.appendLE16(0)
            directory.appendLE32(0x81A4_0000) // regular file 0644
            directory.appendLE32(entry.offset)
            directory.append(nameData)
        }
        payload.append(directory)
        payload.appendLE32(0x0605_4B50)
        payload.appendLE16(0)
        payload.appendLE16(0)
        payload.appendLE16(UInt16(written.count))
        payload.appendLE16(UInt16(written.count))
        payload.appendLE32(UInt32(directory.count))
        payload.appendLE32(UInt32(directoryOffset))
        payload.appendLE16(0)
        guard payload.count <= EffectPackageRules.maxArchiveBytes else {
            throw ZipWriteError(message: "导出效果包超过 20MB 上限")
        }
        return payload
    }

    private static func dosDateTime(_ date: Date) -> (UInt16, UInt16) {
        let calendar = Calendar(identifier: .gregorian)
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year = max(1980, min(2107, c.year ?? 2026))
        let month = max(1, min(12, c.month ?? 1))
        let day = max(1, min(31, c.day ?? 1))
        let hour = max(0, min(23, c.hour ?? 0))
        let minute = max(0, min(59, c.minute ?? 0))
        let second = max(0, min(59, c.second ?? 0))
        let time = UInt16((hour << 11) | (minute << 5) | (second / 2))
        let dosDate = UInt16(((year - 1980) << 9) | (month << 5) | day)
        return (time, dosDate)
    }
}

// MARK: - CRC32

enum CRC32 {
    private static let table: [UInt32] = {
        (0..<256).map { index -> UInt32 in
            var value = UInt32(index)
            for _ in 0..<8 {
                value = (value & 1) == 1 ? (0xEDB8_8320 ^ (value >> 1)) : (value >> 1)
            }
            return value
        }
    }()

    static func checksum(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
        }
        return crc ^ 0xFFFF_FFFF
    }
}

// MARK: - Little-endian helpers

private extension Data {
    func le16(_ offset: Int) -> UInt16 {
        UInt16(self[offset]) | (UInt16(self[offset + 1]) << 8)
    }

    func le32(_ offset: Int) -> UInt32 {
        UInt32(self[offset])
            | (UInt32(self[offset + 1]) << 8)
            | (UInt32(self[offset + 2]) << 16)
            | (UInt32(self[offset + 3]) << 24)
    }

    mutating func appendLE16(_ value: UInt16) {
        append(UInt8(value & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
    }

    mutating func appendLE32(_ value: UInt32) {
        append(UInt8(value & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
        append(UInt8((value >> 16) & 0xFF))
        append(UInt8((value >> 24) & 0xFF))
    }
}
