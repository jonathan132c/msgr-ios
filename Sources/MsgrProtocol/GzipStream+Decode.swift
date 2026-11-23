import Compression
import Foundation

/// Streaming gunzip (RFC 1952) for the secure-backup restore (MSGR-9.6-IOS): the decode twin of `GzipEncoder`.
///
/// Invariants:
/// - Working memory is bounded whatever the archive's length: one `GzipEncoder.bufferSize` output buffer, the header
///   bytes until the header is complete, and an 8-byte held-back tail. Output reaches `sink` as it is inflated.
/// - Exactly one gzip member, as `GzipStream.decompress` accepts: the last 8 bytes fed are the CRC-32 / ISIZE trailer
///   (so they are held back from the inflater), and `finish` throws `.malformed` unless the DEFLATE stream ended
///   exactly before them and both match what was inflated. Bytes after the DEFLATE end are `.malformed`.
/// - A failure is sticky: after the first throw every later call throws `.malformed`.
public final class GzipDecoder {
    private let stream: UnsafeMutablePointer<compression_stream>
    private let buffer: UnsafeMutablePointer<UInt8>
    private var header: [UInt8] = []
    private var headerDone = false
    private var tail = Data()
    private var crc = CRC32()
    private var length: UInt32 = 0
    private var ended = false
    private var failed = false
    private var open = false

    public init() throws(GzipError) {
        stream = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: GzipEncoder.bufferSize)
        guard compression_stream_init(stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK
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

    /// Feeds the next gzip bytes, handing whatever plaintext is ready to `sink`.
    public func write<E: Error>(_ data: Data, to sink: (Data) throws(E) -> Void) throws(GzipFeedError<E>) {
        guard !failed else { throw .gzip(.malformed) }
        var combined = tail
        combined.append(data)
        guard combined.count > 8 else {
            tail = combined
            return
        }
        tail = Data(combined.suffix(8))
        try feedBody(Data(combined.dropLast(8)), to: sink)
    }

    /// Ends the member: flushes the inflater and checks the trailer. Nothing may be written afterwards.
    public func finish<E: Error>(to sink: (Data) throws(E) -> Void) throws(GzipFeedError<E>) {
        guard !failed, headerDone, tail.count == 8 else {
            failed = true
            throw .gzip(.malformed)
        }
        if !ended {
            try inflate(Data(), finalize: true, to: sink)
        }
        let trailer = [UInt8](tail)
        // Nothing may follow a finished member, valid or not.
        failed = true
        guard ended,
              GzipStream.littleEndian(trailer[0 ..< 4]) == crc.value,
              GzipStream.littleEndian(trailer[4 ..< 8]) == length
        else { throw .gzip(.malformed) }
    }

    private func feedBody<E: Error>(_ body: Data, to sink: (Data) throws(E) -> Void) throws(GzipFeedError<E>) {
        guard !headerDone else { return try inflate(body, finalize: false, to: sink) }
        header.append(contentsOf: body)
        let parsed: Int?
        do {
            parsed = try Self.headerLength(header)
        } catch {
            failed = true
            throw .gzip(.malformed)
        }
        guard let parsed else { return }
        headerDone = true
        let rest = Data(header[parsed...])
        header = []
        try inflate(rest, finalize: false, to: sink)
    }

    /// Inflates `input`, handing each output buffer to `sink` as soon as it is produced (so a highly compressed chunk
    /// never accumulates in memory).
    private func inflate<E: Error>(
        _ input: Data, finalize: Bool, to sink: (Data) throws(E) -> Void
    ) throws(GzipFeedError<E>) {
        guard !input.isEmpty || finalize else { return }
        guard !ended else {
            // Bytes after the DEFLATE end: not a single member.
            failed = true
            throw .gzip(.malformed)
        }
        var broken = false
        var sinkError: E?
        input.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            let base = raw.bindMemory(to: UInt8.self).baseAddress
            stream.pointee.src_ptr = UnsafePointer(base ?? UnsafePointer(buffer))
            stream.pointee.src_size = raw.count
            broken = drain(finalize: finalize) { chunk in
                do throws(E) {
                    try sink(chunk)
                    return true
                } catch {
                    sinkError = error
                    return false
                }
            }
        }
        if let sinkError {
            failed = true
            throw .sink(sinkError)
        }
        if broken {
            failed = true
            throw .gzip(.malformed)
        }
    }

    /// Runs the inflater over the input already set on `stream`, one output buffer at a time, handing each to
    /// `deliver` (false stops). Returns true when the stream is broken: a DEFLATE error, bytes after its end, or —
    /// finalizing — a stream that cannot end.
    private func drain(finalize: Bool, deliver: (Data) -> Bool) -> Bool {
        let size = GzipEncoder.bufferSize
        let flags = finalize ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0
        while true {
            stream.pointee.dst_ptr = buffer
            stream.pointee.dst_size = size
            let status = compression_stream_process(stream, flags)
            let produced = size - stream.pointee.dst_size
            if produced > 0 {
                let chunk = Data(bytes: buffer, count: produced)
                crc.update(chunk)
                length &+= UInt32(truncatingIfNeeded: produced)
                guard deliver(chunk) else { return false }
            }
            if status == COMPRESSION_STATUS_ERROR {
                return true
            }
            if status == COMPRESSION_STATUS_END {
                ended = true
                return stream.pointee.src_size != 0
            }
            if stream.pointee.src_size == 0, produced < size {
                // Needs more input; when finalizing, a stream that cannot end is truncated.
                return finalize
            }
        }
    }

    /// The gzip header's length when `bytes` holds all of it, nil when more bytes are needed; `.malformed` when it is
    /// not a DEFLATE gzip header.
    static func headerLength(_ bytes: [UInt8]) throws(GzipError) -> Int? {
        guard bytes.count >= 10 else {
            let magic: [UInt8] = [0x1F, 0x8B, 0x08]
            guard Array(bytes.prefix(3)) == Array(magic.prefix(bytes.count)) else { throw .malformed }
            return nil
        }
        guard bytes[0] == 0x1F, bytes[1] == 0x8B, bytes[2] == 0x08, bytes[3] & 0xE0 == 0 else { throw .malformed }
        let flags = bytes[3]
        var index = 10
        if flags & 0x04 != 0 {
            guard bytes.count >= index + 2 else { return nil }
            index += 2 + (Int(bytes[index]) | Int(bytes[index + 1]) << 8)
        }
        for flag: UInt8 in [0x08, 0x10] where flags & flag != 0 {
            while index < bytes.count, bytes[index] != 0 {
                index += 1
            }
            guard index < bytes.count else { return nil }
            index += 1
        }
        if flags & 0x02 != 0 {
            index += 2
        }
        return index <= bytes.count ? index : nil
    }
}

/// Why feeding a `GzipDecoder` stopped: the gzip bytes were bad, or the caller's sink threw.
public enum GzipFeedError<Sink: Error>: Error {
    case gzip(GzipError)
    case sink(Sink)
}
