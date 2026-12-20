import Foundation
import zlib

/// Packages Word parts using the same ZIP format as VoxNotes and the system zlib.
enum DocxZipArchiveWriter {

    struct Entry {
        let path: String
        let data: Data
    }

    private struct PackedEntry {
        let pathData: Data
        let uncompressedSize: UInt32
        let compressedData: Data
        let crc32Value: UInt32
        let compressionMethod: UInt16
        let localHeaderOffset: UInt32
    }

    // 固定合法 DOS 时间戳（2026-01-01 00:00:00），确保打包输出确定可复现
    private static let fixedDosTime: UInt16 = 0x0000
    private static let fixedDosDate: UInt16 = ((2026 - 1980) << 9) | (1 << 5) | 1
    private static let utf8Flag: UInt16 = 0x0800
    private static let zipVersionNeeded: UInt16 = 20

    static func buildArchive(entries: [Entry]) throws -> Data {
        guard !entries.isEmpty else {
            throw CocoaError(.fileWriteUnknown)
        }

        var output = Data()
        var packedEntries: [PackedEntry] = []
        var seenPaths = Set<String>()

        for entry in entries {
            let cleanPath = entry.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !cleanPath.isEmpty, seenPaths.insert(cleanPath).inserted,
                  let pathData = cleanPath.data(using: .utf8),
                  pathData.count <= Int(UInt16.max),
                  entry.data.count <= Int(UInt32.max) else {
                throw CocoaError(.fileWriteUnknown)
            }

            let crc = computeCRC32(entry.data)
            let payload: Data
            let method: UInt16
            if let compressed = rawDeflate(entry.data), compressed.count < entry.data.count {
                payload = compressed
                method = 8
            } else {
                payload = entry.data
                method = 0
            }

            guard output.count <= Int(UInt32.max) else {
                throw CocoaError(.fileWriteUnknown)
            }
            let localOffset = UInt32(output.count)

            // Local file header (PK\x03\x04)
            output.appendUInt32LE(0x04034B50)
            output.appendUInt16LE(zipVersionNeeded)
            output.appendUInt16LE(utf8Flag)
            output.appendUInt16LE(method)
            output.appendUInt16LE(fixedDosTime)
            output.appendUInt16LE(fixedDosDate)
            output.appendUInt32LE(crc)
            output.appendUInt32LE(UInt32(payload.count))
            output.appendUInt32LE(UInt32(entry.data.count))
            output.appendUInt16LE(UInt16(pathData.count))
            output.appendUInt16LE(0) // extra field length
            output.append(pathData)
            output.append(payload)

            packedEntries.append(PackedEntry(
                pathData: pathData,
                uncompressedSize: UInt32(entry.data.count),
                compressedData: payload,
                crc32Value: crc,
                compressionMethod: method,
                localHeaderOffset: localOffset
            ))
        }

        guard output.count <= Int(UInt32.max), packedEntries.count <= Int(UInt16.max) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let centralDirectoryOffset = UInt32(output.count)

        for item in packedEntries {
            // Central directory file header (PK\x01\x02)
            output.appendUInt32LE(0x02014B50)
            output.appendUInt16LE(zipVersionNeeded) // version made by
            output.appendUInt16LE(zipVersionNeeded) // version needed
            output.appendUInt16LE(utf8Flag)
            output.appendUInt16LE(item.compressionMethod)
            output.appendUInt16LE(fixedDosTime)
            output.appendUInt16LE(fixedDosDate)
            output.appendUInt32LE(item.crc32Value)
            output.appendUInt32LE(UInt32(item.compressedData.count))
            output.appendUInt32LE(item.uncompressedSize)
            output.appendUInt16LE(UInt16(item.pathData.count))
            output.appendUInt16LE(0) // extra length
            output.appendUInt16LE(0) // comment length
            output.appendUInt16LE(0) // disk number start
            output.appendUInt16LE(0) // internal file attributes
            output.appendUInt32LE(0) // external file attributes
            output.appendUInt32LE(item.localHeaderOffset)
            output.append(item.pathData)
        }

        guard let end = UInt32(exactly: output.count) else { throw CocoaError(.fileWriteUnknown) }
        let centralDirectorySize = end - centralDirectoryOffset

        // End of central directory record (PK\x05\x06)
        output.appendUInt32LE(0x06054B50)
        output.appendUInt16LE(0) // number of this disk
        output.appendUInt16LE(0) // disk where central directory starts
        output.appendUInt16LE(UInt16(packedEntries.count))
        output.appendUInt16LE(UInt16(packedEntries.count))
        output.appendUInt32LE(centralDirectorySize)
        output.appendUInt32LE(centralDirectoryOffset)
        output.appendUInt16LE(0) // comment length

        return output
    }

    private static func computeCRC32(_ data: Data) -> UInt32 {
        let initial = crc32(0, nil, 0)
        guard !data.isEmpty else { return UInt32(initial) }
        return data.withUnsafeBytes { rawBuffer -> UInt32 in
            guard let base = rawBuffer.bindMemory(to: Bytef.self).baseAddress else {
                return UInt32(initial)
            }
            return UInt32(crc32(initial, base, uInt(data.count)))
        }
    }

    private static func rawDeflate(_ data: Data) -> Data? {
        guard !data.isEmpty else { return Data() }
        var stream = z_stream()
        let initStatus = deflateInit2_(
            &stream,
            Z_DEFAULT_COMPRESSION,
            Z_DEFLATED,
            -MAX_WBITS,
            8,
            Z_DEFAULT_STRATEGY,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initStatus == Z_OK else { return nil }
        defer { deflateEnd(&stream) }

        let bound = Int(deflateBound(&stream, uLong(data.count))) + 32
        guard let available = uInt(exactly: bound) else { return nil }
        var compressed = Data(count: bound)
        let status: Int32 = data.withUnsafeBytes { srcPtr in
            compressed.withUnsafeMutableBytes { dstPtr in
                guard let srcBase = srcPtr.bindMemory(to: Bytef.self).baseAddress,
                      let dstBase = dstPtr.bindMemory(to: Bytef.self).baseAddress else {
                    return Z_MEM_ERROR
                }
                stream.next_in = UnsafeMutablePointer<Bytef>(mutating: srcBase)
                stream.avail_in = uInt(data.count)
                stream.next_out = dstBase
                stream.avail_out = available
                return deflate(&stream, Z_FINISH)
            }
        }
        guard status == Z_STREAM_END else { return nil }
        compressed.count = Int(stream.total_out)
        return compressed
    }
}

private extension Data {
    mutating func appendUInt16LE(_ value: UInt16) {
        var le = value.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }

    mutating func appendUInt32LE(_ value: UInt32) {
        var le = value.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }
}
