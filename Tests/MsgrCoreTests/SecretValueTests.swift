import MsgrCore
import XCTest

final class SecretValueTests: XCTestCase {
    func testVerificationCodeIsExactlySixDigits() {
        XCTAssertEqual(VerificationCode("123456")?.value, "123456")
        XCTAssertEqual(VerificationCode(" 123456\n")?.value, "123456")
        XCTAssertNil(VerificationCode("12345"))
        XCTAssertNil(VerificationCode("1234567"))
        XCTAssertNil(VerificationCode("12345a"))
        XCTAssertNil(VerificationCode("123 456"))
        XCTAssertNil(VerificationCode("１２３４５６"), "full-width digits are not ASCII")
        XCTAssertEqual(VerificationCode.length, 6)
    }

    func testRegistrationLockPinIsSixOrMoreDigits() {
        XCTAssertEqual(RegistrationLockPin("123456")?.value, "123456")
        XCTAssertEqual(RegistrationLockPin("1234567890")?.value, "1234567890")
        XCTAssertNil(RegistrationLockPin("12345"))
        XCTAssertNil(RegistrationLockPin("12345a"))
        XCTAssertNil(RegistrationLockPin(" 123456"))
        XCTAssertNil(RegistrationLockPin(""))
        XCTAssertEqual(RegistrationLockPin.minLength, 6)
    }

    func testDescriptionsAreRedacted() throws {
        let code = try XCTUnwrap(VerificationCode("987654"))
        let pin = try XCTUnwrap(RegistrationLockPin("13579246"))
        XCTAssertFalse("\(code)".contains("987654"))
        XCTAssertFalse(String(reflecting: code).contains("987654"))
        XCTAssertFalse("\(pin)".contains("13579246"))
        XCTAssertFalse(String(reflecting: pin).contains("13579246"))
    }
}
