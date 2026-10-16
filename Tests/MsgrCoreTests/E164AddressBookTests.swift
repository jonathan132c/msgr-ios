import MsgrCore
import XCTest

/// MSGR-2.9-IOS contact discovery: address-book numbers normalise to E.164 or are refused, never guessed.
final class E164AddressBookTests: XCTestCase {
    private let us = CallingCode.unitedStates
    private var gb: CallingCode {
        get throws { try XCTUnwrap(CallingCode.forRegion("gb")) }
    }

    func testAnInternationalNumberIsKeptWhateverTheRegion() throws {
        XCTAssertEqual(E164(addressBook: "+44 20 7946 0958", defaultCallingCode: us)?.value, "+442079460958")
        XCTAssertEqual(try E164(addressBook: "+1 (555) 010-1234", defaultCallingCode: gb)?.value, "+15550101234")
    }

    func testTheDoubleZeroInternationalPrefixReadsAsPlus() {
        XCTAssertEqual(E164(addressBook: "0044 20 7946 0958", defaultCallingCode: us)?.value, "+442079460958")
    }

    func testANationalNumberTakesTheRegionsCodeAndDropsOneTrunkZero() throws {
        XCTAssertEqual(try E164(addressBook: "020 7946 0958", defaultCallingCode: gb)?.value, "+442079460958")
        XCTAssertEqual(E164(addressBook: "(555) 010-1234", defaultCallingCode: us)?.value, "+15550101234")
        XCTAssertEqual(E164(addressBook: "555.010.1234", defaultCallingCode: us)?.value, "+15550101234")
    }

    func testInvisibleDirectionMarksAreDropped() {
        XCTAssertEqual(
            E164(addressBook: "\u{202A}+1 555 010 1234\u{202C}", defaultCallingCode: us)?.value,
            "+15550101234"
        )
    }

    func testExtensionsLettersAndShortCodesAreRefused() {
        XCTAssertNil(E164(addressBook: "555 010 1234 ext. 9", defaultCallingCode: us))
        XCTAssertNil(E164(addressBook: "555-010-1234;12", defaultCallingCode: us))
        XCTAssertNil(E164(addressBook: "911", defaultCallingCode: us))
        XCTAssertNil(E164(addressBook: "", defaultCallingCode: us))
        XCTAssertNil(E164(addressBook: "0", defaultCallingCode: us))
    }

    func testARegionLookupIsCaseInsensitiveAndNilWhenUnknown() {
        XCTAssertEqual(CallingCode.forRegion("us")?.dialCode, "1")
        XCTAssertNil(CallingCode.forRegion("ZZ"))
    }
}
