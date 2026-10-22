import Foundation

/// Bounded HTTP/1 response framing. No redirects, cookies, credentials, decompression, or cache.
enum LinkPreviewHTTP {
    private static let separator = Data("\r\n\r\n".utf8)
    private static let lineEnd = Data("\r\n".utf8)

    static func decode(_ bytes: Data, eof: Bool, cap: Int, informational: Int = 0) throws -> LinkPreviewHTTPResponse? {
        guard let boundary = bytes.range(of: separator) else {
            guard bytes.count <= 32 * 1024, !eof else { throw LinkPreviewFetchFailure.network }
            return nil
        }
        guard boundary.lowerBound <= 32 * 1024,
              let text = String(bytes: bytes[..<boundary.lowerBound], encoding: .isoLatin1)
        else {
            throw LinkPreviewFetchFailure.network
        }
        let lines = text.components(separatedBy: "\r\n")
        let statusLine = (lines.first ?? "").split(separator: " ")
        guard statusLine.count >= 2, ["HTTP/1.1", "HTTP/1.0"].contains(statusLine[0]),
              let status = Int(statusLine[1]), (100 ... 599).contains(status)
        else {
            throw LinkPreviewFetchFailure.network
        }
        let headers = try headers(Array(lines.dropFirst()))
        if status < 200 {
            guard status != 101, informational < 8 else { throw LinkPreviewFetchFailure.network }
            return try decode(Data(bytes[boundary.upperBound...]), eof: eof, cap: cap, informational: informational + 1)
        }
        if !(200 ..< 300).contains(status) {
            return LinkPreviewHTTPResponse(status: status, headers: headers, body: Data())
        }
        guard headers["content-encoding"].map({ $0.lowercased() == "identity" }) ?? true else {
            throw LinkPreviewFetchFailure.noMetadata
        }
        let raw = Data(bytes[boundary.upperBound...])
        return try body(raw, headers: headers, eof: eof, cap: cap).map {
            LinkPreviewHTTPResponse(status: status, headers: headers, body: $0)
        }
    }

    private static func body(
        _ raw: Data, headers: [String: String], eof: Bool, cap: Int
    ) throws -> Data? {
        if let transfer = headers["transfer-encoding"] {
            guard transfer.lowercased() == "chunked", headers["content-length"] == nil else {
                throw LinkPreviewFetchFailure.network
            }
            return try chunks(raw, eof: eof, cap: cap)
        } else if let length = headers["content-length"] {
            return try fixedBody(raw, length: length, eof: eof, cap: cap)
        } else {
            guard raw.count <= cap else { throw LinkPreviewFetchFailure.tooLarge }
            return eof ? raw : nil
        }
    }

    private static func fixedBody(_ raw: Data, length: String, eof: Bool, cap: Int) throws -> Data? {
        guard !length.isEmpty, length.allSatisfy(\.isNumber), let count = Int(length), count >= 0 else {
            throw LinkPreviewFetchFailure.network
        }
        guard count <= cap else { throw LinkPreviewFetchFailure.tooLarge }
        guard raw.count <= count, !eof || raw.count == count else { throw LinkPreviewFetchFailure.network }
        return raw.count == count ? raw : nil
    }

    private static func headers(_ lines: [String]) throws -> [String: String] {
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":"), colon != line.startIndex,
                  !line.hasPrefix(" "), !line.hasPrefix("\t") else { throw LinkPreviewFetchFailure.network }
            let name = line[..<colon].lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if headers[name] != nil, ["content-length", "transfer-encoding", "content-encoding"].contains(name) {
                throw LinkPreviewFetchFailure.network
            }
            headers[name] = value
        }
        return headers
    }

    private static func chunkSize(_ raw: Data, cursor: Int, end: Int) throws -> Int {
        guard end - cursor <= 128,
              let line = String(bytes: raw[cursor ..< end], encoding: .ascii),
              let digits = line.split(separator: ";", omittingEmptySubsequences: false).first,
              !digits.isEmpty, digits.allSatisfy(\.isHexDigit),
              let count = Int(digits, radix: 16) else { throw LinkPreviewFetchFailure.network }
        return count
    }

    private static func hasTrailers(_ raw: Data, cursor: Int, eof: Bool) throws -> Bool {
        if raw[cursor...].starts(with: lineEnd) {
            return true
        }
        if raw.range(of: separator, in: cursor ..< raw.endIndex) != nil {
            return true
        }
        guard !eof, raw.endIndex - cursor <= 16 * 1024 else { throw LinkPreviewFetchFailure.network }
        return false
    }

    private static func chunks(_ raw: Data, eof: Bool, cap: Int) throws -> Data? {
        var cursor = raw.startIndex
        var body = Data()
        while cursor < raw.endIndex {
            guard let end = raw.range(of: lineEnd, in: cursor ..< raw.endIndex) else {
                guard !eof else { throw LinkPreviewFetchFailure.network }
                return nil
            }
            let count = try chunkSize(raw, cursor: cursor, end: end.lowerBound)
            cursor = end.upperBound
            if count == 0 {
                if try hasTrailers(raw, cursor: cursor, eof: eof) {
                    return body
                }
                return nil
            }
            guard count <= cap - body.count else { throw LinkPreviewFetchFailure.tooLarge }
            guard raw.endIndex - cursor >= count + 2 else {
                guard !eof else { throw LinkPreviewFetchFailure.network }
                return nil
            }
            body.append(raw[cursor ..< cursor + count])
            cursor += count
            guard raw[cursor ..< cursor + 2] == lineEnd else { throw LinkPreviewFetchFailure.network }
            cursor += 2
        }
        guard !eof else { throw LinkPreviewFetchFailure.network }
        return nil
    }
}
