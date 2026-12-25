import Foundation

/// Only the account API can supply these figures. Keep the integer units until display.
public struct WalletBalance: Decodable, Sendable, Equatable {
    public let total: Int64
    public let withdrawable: Int64
    enum CodingKeys: String, CodingKey {
        case total = "balance_micro_usd"
        case withdrawable = "withdrawable_micro_usd"
    }

    public static func usd(_ micro: Int64) -> String {
        let dollars = Decimal(micro) / 1_000_000
        return dollars.formatted(.currency(code: "USD").precision(.fractionLength(2...6))
            .locale(Locale(identifier: "en_US")))
    }
}

public enum WalletClient {
    public static let consoleURL = URL(string: "https://console.darkbloom.dev/api-console#api-keys")!
    public enum Failure: Error { case invalidKey, unavailable }

    public static func request(key: String) throws -> URLRequest {
        // Older inference keys retain the prefix from before the product rename.
        guard let prefix = ["sk-db-", "eigeninference-"].first(where: { key.hasPrefix($0) }),
              key.utf8.count > prefix.utf8.count, key.utf8.count <= 512,
              key.utf8.allSatisfy({ (33...126).contains($0) }) else { throw Failure.invalidKey }
        var request = URLRequest(url: URL(string: "https://api.darkbloom.dev/v1/payments/balance")!,
                                 cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        return request
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    public static func fetch(key: String) async throws -> WalletBalance {
        let request = try request(key: key)
        let config = URLSessionConfiguration.ephemeral
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.httpCookieStorage = nil
        let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(for: request)
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200: return try JSONDecoder().decode(WalletBalance.self, from: data)
        case 401, 403: throw Failure.invalidKey
        default: throw Failure.unavailable
        }
    }
}
