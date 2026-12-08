import Foundation

/// MSGR-6.16-IOS: `performRaw` with a body cap, for an object whose size a third party picks (the group photo blob,
/// named by any group editor and served by the relay). Like every route, nothing here logs a body, a URL or a header.
extension MsgrClient {
    /// How much of a non-2xx body is kept for the error mapping.
    static let errorBodyCap = 65536

    /// A 2xx whose declared `Content-Length` passes `maxBytes` is refused before any body byte is read, and one that
    /// streams past it is cancelled the moment it does, both as `.transport(.dataLengthExceedsMaximum)` — so at most
    /// `maxBytes` are ever held. A non-2xx keeps at most `errorBodyCap` bytes of its body and maps like every route.
    func performRaw(_ request: URLRequest, maxBytes: Int) async throws(MsgrAPIError) -> Data {
        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (bytes, response) = try await streamRaw(request)
        } catch let error as URLError {
            throw .transport(error)
        } catch {
            throw .transport(URLError(.unknown))
        }
        guard let http = response as? HTTPURLResponse else {
            bytes.task.cancel()
            throw .transport(URLError(.badServerResponse))
        }
        let succeeded = (200 ..< 300).contains(http.statusCode)
        if succeeded, http.expectedContentLength > Int64(maxBytes) {
            bytes.task.cancel()
            throw .transport(URLError(.dataLengthExceedsMaximum))
        }
        let limit = succeeded ? maxBytes : Self.errorBodyCap
        let data = try await Self.collect(bytes, expected: http.expectedContentLength, limit: limit, refuse: succeeded)
        guard succeeded else {
            throw Self.error(
                status: http.statusCode,
                body: data,
                retryAfterHeader: http.value(forHTTPHeaderField: "Retry-After")
            )
        }
        return data
    }

    /// Reads `bytes` up to `limit`. One byte past it cancels the transfer and, when `refuse`, throws
    /// `.dataLengthExceedsMaximum`; otherwise the first `limit` bytes are kept.
    private static func collect(
        _ bytes: URLSession.AsyncBytes,
        expected: Int64,
        limit: Int,
        refuse: Bool
    ) async throws(MsgrAPIError) -> Data {
        var data = Data()
        if expected > 0 {
            data.reserveCapacity(Int(min(expected, Int64(limit))))
        }
        do {
            for try await byte in bytes {
                guard data.count < limit else {
                    bytes.task.cancel()
                    if refuse {
                        throw URLError(.dataLengthExceedsMaximum)
                    }
                    break
                }
                data.append(byte)
            }
        } catch let error as URLError {
            throw .transport(error)
        } catch {
            throw .transport(URLError(.unknown))
        }
        return data
    }
}
