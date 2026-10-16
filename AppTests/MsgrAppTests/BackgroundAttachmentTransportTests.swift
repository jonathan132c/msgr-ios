import Foundation
import MsgrAPI
import XCTest

/// MSGR-5.5-IOS, app-hosted (the transport is iOS-only): the background attachment session is bounded, so an offline
/// or dead-network GET / PUT ends as `URLError.timedOut` instead of waiting days for connectivity — which would stall
/// every later download behind the sequential pass and leave a voice send stuck in `.sending`.
final class BackgroundAttachmentTransportTests: XCTestCase {
    func testTheBackgroundSessionHasABoundedResourceAndRequestTimeout() {
        let configuration = BackgroundAttachmentTransport.makeConfiguration()

        XCTAssertEqual(configuration.identifier, BackgroundAttachmentTransport.identifier)
        XCTAssertEqual(configuration.timeoutIntervalForResource, BackgroundAttachmentTransport.resourceTimeout)
        XCTAssertEqual(configuration.timeoutIntervalForRequest, BackgroundAttachmentTransport.requestTimeout)
        XCTAssertLessThanOrEqual(
            configuration.timeoutIntervalForResource,
            30 * 60,
            "a transfer may wait far longer than its presigned URL is useful"
        )
        XCTAssertLessThan(
            configuration.timeoutIntervalForResource,
            URLSessionConfiguration.default.timeoutIntervalForResource,
            "the resource timeout is still the 7-day default"
        )
        XCTAssertTrue(configuration.sessionSendsLaunchEvents)
        XCTAssertFalse(configuration.isDiscretionary)
        XCTAssertNil(configuration.urlCache)
    }
}
