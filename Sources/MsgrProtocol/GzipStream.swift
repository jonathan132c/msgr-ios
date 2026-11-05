import Compression
import Foundation

/// Why gzip data could not be produced or read. Payload-free.
public enum GzipError: Error, Equatable, Sendable {
    /// The system compressor could not be started or failed mid-stream.
    case compressorFailed
    /// The input is not a well-formed gzip member: bad header, broken DEFLATE data, or a CRC-32 / length trailer that
    /// does not match the inflated bytes.
    case malformed
}

/// Streaming gzip (RFC 1952) for the secure-backup archive (MSGR-9.4-IOS: "gzip of UTF-8 JSON lines").
///
/// Apple's Compression framework only produces raw DEFLATE (RFC 1951, `COMPRESSION_ZLIB`), so the 10-byte gzip header
/// and the CRC-32 / ISIZE trailer are written here. This is framing and a checksum, not cryptography. Working memory is
/// bounded: one `bufferSize` output buffer, whatever the input length; output is handed to `sink` as it is produced.
///
/// The bytes are NOT guaranteed identical across OS versions (the DEFLATE encoder may change), so a fixture is always
/// checked in the decode direction (`GzipStream.decompress`), never by re-encoding.
public final class GzipEncoder {
    /// The output buffer size: 64 KiB.
    public static let bufferSize = 64 * 1024

    private let stream: UnsafeMutablePointer<compression_stream>
    private let buffer: UnsafeMutablePointer<UInt8>
    private var crc = CRC32()
    private var length: UInt32 = 0
    private var startedHeader = false
    private var finished = false
    private var open = false

    public init() throws(GzipError) {
        stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: Self.bufferSize)
        guard compression_stream_init(stream, COMPRESSION_STREAM_ENCODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK
        else {
            stream.deallocate()
            buffer.deallocate()
            throw .compressorFailed
        }
        open = true
    }

    deinit {
        if open {
            compression_stream_destroy(stream)
        }
        stream.deallocate()
        buffer.deallocate()
    }

    /// Compresses `data`, handing whatever output is ready to `sink`.
    public func write<E: Error>(_ data: Data, to sink: (Data) throws(E) -> Void) throws(E) {
        try writeHeaderIfNeeded(to: sink)
        guard !data.isEmpty else { return }
        crc.update(data)
        length &+= UInt32(truncatingIfNeeded: data.count)
        try process(data, finalize: false, to: sink)
    }

    /// Flushes the compressor and writes the trailer. Nothing may be written afterwards.
    public func finish<E: Error>(to sink: (Data) throws(E) -> Void) throws(E) {
        guard !finished else { return }
        try writeHeaderIfNeeded(to: sink)
        try process(Data(), finalize: true, to: sink)
        finished = true
        var trailer = Data(capacity: 8)
        trailer.append(littleEndian: crc.value)
        trailer.append(littleEndian: length)
        try sink(trailer)
    }

    /// Whether the compressor failed: a failure is reported by `finish`'s caller as `GzipError.compressorFailed`.
    public private(set) var failed = false

    private func writeHeaderIfNeeded<E: Error>(to sink: (Data) throws(E) -> Void) throws(E) {
        guard !startedHeader else { return }
        startedHeader = true
        // ID1 ID2, CM = 8 (deflate), FLG = 0, MTIME = 0 (reproducible), XFL = 0, OS = 255 (unknown).
        try sink(Data([0x1F, 0x8B, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xFF]))
    }

    private func process<E: Error>(_ data: Data, finalize: Bool, to sink: (Data) throws(E) -> Void) throws(E) {
        guard !failed else { return }
        let flags = finalize ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0
        var pending: [Data] = []
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            let base = raw.bindMemory(to: UInt8.self).baseAddress
            stream.pointee.src_ptr = UnsafePointer(base ?? UnsafePointer(buffer))
            stream.pointee.src_size = raw.count
            repeat {
                stream.pointee.dst_ptr = buffer
                stream.pointee.dst_size = Self.bufferSize
                let status = compression_stream_process(stream, flags)
                let produced = Self.bufferSize - stream.pointee.dst_size
                if produced > 0 {
                    pending.append(Data(bytes: buffer, count: produced))
                }
                if status == COMPRESSION_STATUS_ERROR {
                    failed = true
                    return
                }
                if status == COMPRESSION_STATUS_END {
                    return
                }
                // Keep draining while input remains, the output buffer filled up, or (finalizing) the stream has not
                // reported its end yet.
                if stream.pointee.src_size == 0, produced < Self.bufferSize, !finalize {
                    return
                }
            } while true
        }
        for chunk in pending {
            try sink(chunk)
        }
    }
}

/// Whole-buffer gzip helpers over `GzipEncoder` and the matching decoder (tests, fixtures, MSGR-9.6-IOS restore).
public enum GzipStream {
    /// `data` gzipped in memory.
    public static func compress(_ data: Data) throws(GzipError) -> Data {
        let encoder = try GzipEncoder()
        var output = Data()
        let append: (Data) -> Void = { output.append($0) }
        encoder.write(data, to: append)
        encoder.finish(to: append)
        guard !encoder.failed else { throw .compressorFailed }
        return output
    }

    /// The bytes of a single gzip member; throws `.malformed` unless the header, the DEFLATE data and the CRC-32 /
    /// ISIZE trailer all check out, and nothing follows the member.
    public static func decompress(_ data: Data) throws(GzipError) -> Data {
        let bytes = [UInt8](data)
        let start = try headerLength(bytes)
        guard bytes.count >= start + 8 else { throw .malformed }
        let body = Data(bytes[start ..< bytes.count - 8])
        let inflated = try inflate(body)
        var crc = CRC32()
        crc.update(inflated)
        let trailer = Array(bytes[(bytes.count - 8)...])
        let storedCRC = littleEndian(trailer[0 ..< 4])
        let storedLength = littleEndian(trailer[4 ..< 8])
        guard storedCRC == crc.value, storedLength == UInt32(truncatingIfNeeded: inflated.count) else {
            throw .malformed
        }
        return inflated
    }

    /// Four bytes as a little-endian UInt32.
    static func littleEndian(_ bytes: ArraySlice<UInt8>) -> UInt32 {
        bytes.reversed().reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    }

    /// The length of the gzip header at the start of `bytes` (with any FEXTRA / FNAME / FCOMMENT / FHCRC fields).
    static func headerLength(_ bytes: [UInt8]) throws(GzipError) -> Int {
        guard bytes.count >= 18, bytes[0] == 0x1F, bytes[1] == 0x8B, bytes[2] == 0x08 else { throw .malformed }
        let flags = bytes[3]
        guard flags & 0xE0 == 0 else { throw .malformed }
        var index = 10
        if flags & 0x04 != 0 {
            guard bytes.count >= index + 2 else { throw .malformed }
            index += 2 + (Int(bytes[index]) | Int(bytes[index + 1]) << 8)
        }
        for flag: UInt8 in [0x08, 0x10] where flags & flag != 0 {
            while index < bytes.count, bytes[index] != 0 {
                index += 1
            }
            index += 1
        }
        if flags & 0x02 != 0 {
            index += 2
        }
        guard index <= bytes.count else { throw .malformed }
        return index
    }

    /// Raw DEFLATE inflated through the system decoder, 64 KiB at a time.
    static func inflate(_ body: Data) throws(GzipError) -> Data {
        let stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { stream.deallocate() }
        guard compression_stream_init(stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK
        else { throw .compressorFailed }
        defer { compression_stream_destroy(stream) }
        let size = GzipEncoder.bufferSize
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: size)
        defer { buffer.deallocate() }
        var output = Data()
        var ended = false
        var failed = false
        body.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else {
                failed = true
                return
            }
            stream.pointee.src_ptr = base
            stream.pointee.src_size = raw.count
            while true {
                stream.pointee.dst_ptr = buffer
                stream.pointee.dst_size = size
                let status = compression_stream_process(stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                output.append(buffer, count: size - stream.pointee.dst_size)
                if status == COMPRESSION_STATUS_END {
                    ended = true
                    return
                }
                let stalled = stream.pointee.dst_size == size && stream.pointee.src_size == 0
                if status == COMPRESSION_STATUS_ERROR || stalled {
                    failed = true
                    return
                }
            }
        }
        guard ended, !failed, stream.pointee.src_size == 0 else { throw .malformed }
        return output
    }
}

/// CRC-32 (IEEE 802.3, reflected polynomial 0xEDB88320) as gzip's trailer uses it. A checksum, not a MAC.
struct CRC32 {
    private static let table: [UInt32] = (0 ..< 256).map { index in
        var value = UInt32(index)
        for _ in 0 ..< 8 {
            value = value & 1 == 1 ? 0xEDB8_8320 ^ (value >> 1) : value >> 1
        }
        return value
    }

    private var state: UInt32 = 0xFFFF_FFFF

    mutating func update(_ data: Data) {
        var crc = state
        for byte in data {
            crc = Self.table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
        }
        state = crc
    }

    var value: UInt32 {
        state ^ 0xFFFF_FFFF
    }
}

extension Data {
    mutating func append(littleEndian value: UInt32) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
}
