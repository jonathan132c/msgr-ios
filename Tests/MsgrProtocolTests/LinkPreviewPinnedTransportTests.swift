import Foundation
import MsgrCore
@testable import MsgrProtocol
import XCTest

final class LinkPreviewPinnedTransportTests: XCTestCase {
    func testNativeCancellationCompletesEvenWhileTheConnectionQueueIsBlocked() async throws {
        let queue = DispatchQueue(label: "link-preview.cancel-test")
        let blocked = expectation(description: "connection queue is occupied")
        let finished = expectation(description: "cancellation delivered independently of that queue")
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        queue.async { blocked.fulfill(); release.wait() }
        await fulfillment(of: [blocked], timeout: 5)
        let operation = try LinkPreviewTLS.Operation(
            url: XCTUnwrap(URL(string: "https://public.example/")), address: "8.8.8.8", cap: 1024, queue: queue
        )
        let waiting = Task {
            do {
                _ = try await operation.result.value()
                XCTFail("cancelled operation succeeded")
            } catch {
                XCTAssertTrue(error is CancellationError)
            }
            finished.fulfill()
        }
        operation.start()
        operation.cancel()
        await fulfillment(of: [finished], timeout: 2)
        release.signal()
        _ = await waiting.value
    }

    func testEarlyHintsAreIgnoredAndOnlyTheFinalResponseIsReturned() throws {
        let bytes = Data(("HTTP/1.1 103 Early Hints\r\nLink: <https://private.example/never-follow>\r\n\r\n"
                + "HTTP/1.1 200 OK\r\nContent-Length: 4\r\n\r\nbody").utf8)
        let response = try XCTUnwrap(LinkPreviewHTTP.decode(bytes, eof: true, cap: 8))
        XCTAssertEqual(response.status, 200)
        XCTAssertEqual(response.body, Data("body".utf8))
        XCTAssertNil(response.headers["link"], "informational metadata must not become final page metadata")
        let upgrade = Data("HTTP/1.1 101 Switching Protocols\r\n\r\n".utf8)
        XCTAssertThrowsError(try LinkPreviewHTTP.decode(upgrade, eof: true, cap: 8))
    }

    func testUnreachablePublicAddressFallsBackWithoutResolvingAgain() async throws {
        let calls = Calls()
        let transport = LinkPreviewPinnedTransport(
            resolve: { _ in ["2001:4860:4860::8888", "8.8.8.8"] },
            exchange: { _, address, _ in
                await calls.connect(address)
                if address.contains(":") {
                    throw LinkPreviewFetchFailure.network
                }
                return LinkPreviewHTTPResponse(
                    status: 200,
                    headers: [:],
                    body: Data("ok".utf8)
                )
            }
        )
        do {
            let response = try await transport.response(for: XCTUnwrap(URL(string: "https://public.example/")), cap: 8)
            XCTAssertEqual(response.body, Data("ok".utf8))
        } catch { XCTFail("a reachable validated address was never tried: \(error)") }
        let recorded = await calls.snapshot()
        XCTAssertEqual(recorded.1, ["2001:4860:4860::8888", "8.8.8.8"])
    }

    private actor Calls {
        var resolved: [String] = []
        var connected: [String] = []
        func resolve(_ host: String) -> [String] {
            resolved.append(host)
            return host == "private.example" ? ["127.0.0.1"] : ["8.8.8.8"]
        }

        func connect(_ address: String) {
            connected.append(address)
        }

        func snapshot() -> ([String], [String]) {
            (resolved, connected)
        }
    }

    func testPrivateDNSResultsNeverReachTheSocketExchange() async throws {
        for answer in [
            ["127.0.0.1"],
            ["10.0.0.1"],
            ["::ffff:7f00:1"],
            ["8.8.8.8", "192.168.1.1"],
            ["unparsed.example"],
        ] {
            let calls = Calls()
            let transport = LinkPreviewPinnedTransport(resolve: { _ in answer }, exchange: { _, address, _ in
                await calls.connect(address)
                return LinkPreviewHTTPResponse(status: 200, headers: [:], body: Data())
            })
            do {
                _ = try await transport.response(for: XCTUnwrap(URL(string: "https://public.example/")), cap: 1024)
                XCTFail("refused DNS result reached a response")
            } catch { XCTAssertEqual(error as? LinkPreviewFetchFailure, .refusedTarget) }
            let recorded = await calls.snapshot()
            XCTAssertEqual(recorded.1, [], "no socket exchange before validating every result")
        }
    }

    func testPublicDNSIsResolvedOnceAndExchangeReceivesOnlyTheValidatedLiteral() async throws {
        let calls = Calls()
        let url = try XCTUnwrap(URL(string: "https://public.example/story?q=1"))
        let transport = LinkPreviewPinnedTransport(
            resolve: { await calls.resolve($0) },
            exchange: { actual, address, _ in
                XCTAssertEqual(actual, url, "original URL remains available for TLS hostname/Host/path")
                await calls.connect(address)
                return LinkPreviewHTTPResponse(status: 200, headers: [:], body: Data())
            }
        )
        _ = try await transport.response(for: url, cap: 1024)
        let recorded = await calls.snapshot()
        XCTAssertEqual(recorded.0, ["public.example"])
        XCTAssertEqual(recorded.1, ["8.8.8.8"])
    }

    func testRedirectAndImagePrivateDNSAreRefusedBeforeTheirExchange() async throws {
        for image in [false, true] {
            let calls = Calls()
            let transport = LinkPreviewPinnedTransport(
                resolve: { await calls.resolve($0) },
                exchange: { _, address, _ in
                    await calls.connect(address)
                    if image {
                        return LinkPreviewHTTPResponse(
                            status: 200,
                            headers: ["content-type": "text/html"],
                            body: Data(
                                "<title>Safe text</title><meta property='og:image' content='https://private.example/image'>"
                                    .utf8
                            )
                        )
                    }
                    return LinkPreviewHTTPResponse(
                        status: 302,
                        headers: ["location": "https://private.example/admin"],
                        body: Data()
                    )
                }
            )
            let fetcher = LinkPreviewFetcher(transport: transport)
            do {
                let result = try await fetcher.fetch(XCTUnwrap(URL(string: "https://public.example/")))
                XCTAssertTrue(image, "a private redirect must fail the whole fetch")
                XCTAssertEqual(result.title, "Safe text")
                XCTAssertNil(result.image)
            } catch { XCTAssertFalse(image); XCTAssertEqual(error as? LinkPreviewFetchFailure, .refusedTarget) }
            let recorded = await calls.snapshot()
            XCTAssertEqual(recorded.0, ["public.example", "private.example"])
            XCTAssertEqual(recorded.1, ["8.8.8.8"])
        }
    }

    func testDNSCancellationFinishesBeforeAnUnansweredResolverCompletes() async throws {
        let started = expectation(description: "resolver entered")
        let waiting = LinkPreviewAsyncResult<[String]>()
        let calls = Calls()
        let transport = LinkPreviewPinnedTransport(resolve: { _ in
            try await withTaskCancellationHandler {
                started.fulfill()
                return try await waiting.value()
            } onCancel: { waiting.finish(.failure(CancellationError())) }
        }, exchange: { _, address, _ in
            await calls.connect(address)
            return LinkPreviewHTTPResponse(status: 200, headers: [:], body: Data())
        })
        let task = Task {
            try await LinkPreviewFetcher(transport: transport).fetch(XCTUnwrap(URL(string: "https://public.example/")))
        }
        await fulfillment(of: [started], timeout: 5)
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("cancelled DNS produced a preview")
        } catch {
            XCTAssertEqual(error as? LinkPreviewFetchFailure, .cancelled)
        }
        let recorded = await calls.snapshot()
        XCTAssertEqual(recorded.1, [])
    }

    func testHTTPFramingRejectsAmbiguityCompressionTruncationAndOverBudgetBodies() throws {
        for response in [
            "HTTP/1.1 200 OK\r\nContent-Length: 1\r\nContent-Length: 1\r\n\r\nx",
            "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nContent-Length: 1\r\n\r\n0\r\n\r\n",
            "HTTP/1.1 200 OK\r\nContent-Encoding: gzip\r\n\r\nx",
            "HTTP/1.1 200 OK\r\nContent-Length: 4\r\n\r\nabc",
            "HTTP/1.1 200 OK\r\nContent-Length: 999\r\n\r\n",
            "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\nffff\r\n",
        ] {
            XCTAssertThrowsError(try LinkPreviewHTTP.decode(Data(response.utf8), eof: true, cap: 8))
        }
        let partial = Data("HTTP/1.1 200 OK\r\nContent-Length: 4\r\n\r\nab".utf8)
        XCTAssertNil(try LinkPreviewHTTP.decode(partial, eof: false, cap: 8))
        let complete = Data("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n3\r\nabc\r\n1\r\nd\r\n0\r\n\r\n".utf8)
        XCTAssertEqual(try LinkPreviewHTTP.decode(complete, eof: false, cap: 8)?.body, Data("abcd".utf8))
    }
}
