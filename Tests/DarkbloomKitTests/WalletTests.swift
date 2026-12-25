import XCTest
@testable import DarkbloomKit

final class WalletTests: XCTestCase {
    func testAccountAmounts() throws {
        let balance = try JSONDecoder().decode(WalletBalance.self, from: Data(#"{"balance_micro_usd":4750000,"withdrawable_micro_usd":1,"balance_usd":"999"}"#.utf8))
        XCTAssertEqual(WalletBalance.usd(balance.total), "$4.75")
        XCTAssertEqual(WalletBalance.usd(balance.withdrawable), "$0.000001")
        XCTAssertEqual(WalletBalance.usd(0), "$0.00")
        XCTAssertThrowsError(try JSONDecoder().decode(WalletBalance.self, from: Data(#"{"balance_micro_usd":0}"#.utf8)))
    }
    func testKeyConsoleAndSupportedCredentials() throws {
        XCTAssertEqual(WalletClient.consoleURL.absoluteString, "https://console.darkbloom.dev/api-console#api-keys")
        XCTAssertNoThrow(try WalletClient.request(key: "eigeninference-example"))
        for invalid in ["sk-db-", "eigeninference-", "dbx_sk_example", "local-example", "sk-db-encoded key"] {
            XCTAssertThrowsError(try WalletClient.request(key: invalid))
        }
    }

    func testRateLimitsUseServerDelayOrSafeDefault() throws {
        for (code, header, expected) in [(429, "180", 180.0), (503, "oops", 60.0),
                                           (429, "Thu, 01 Jan 1970 00:02:00 GMT", 120.0)] {
            let response = try XCTUnwrap(HTTPURLResponse(url: WalletClient.consoleURL, statusCode: code,
                                                         httpVersion: nil, headerFields: ["Retry-After": header]))
            XCTAssertThrowsError(try WalletClient.decode(Data(), response: response, now: Date(timeIntervalSince1970: 0))) { error in
                guard case WalletClient.Failure.retryAfter(let delay) = error else { return XCTFail() }
                XCTAssertEqual(delay, expected)
            }
        }
    }

    func testRequest() throws {
        let request = try WalletClient.request(key: "sk-db-example")
        XCTAssertEqual(request.url?.absoluteString, "https://api.darkbloom.dev/v1/payments/balance")
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer sk-db-example")
        XCTAssertThrowsError(try WalletClient.request(key: "sk-db-test\ninvalid"))
        XCTAssertThrowsError(try WalletClient.request(key: "provider"))
    }
}
