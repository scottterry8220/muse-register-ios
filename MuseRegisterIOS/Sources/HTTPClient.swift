import Foundation
import CFNetwork

struct HTTPResp {
    let status: Int
    let text: String
    let headers: [String: String]
}

enum HTTPError: Error, CustomStringConvertible {
    case message(String)
    var description: String {
        switch self { case .message(let m): return m }
    }
}

/// 基于 URLSession 的 HTTP 客户端。iOS 原生 TLS 栈（与 Safari 同栈），
/// 走 HTTP CONNECT 代理时由代理端解析 muse.ai，绕开本地 DNS 污染。
final class HTTPClient {
    private let session: URLSession
    private let baseHeaders: [String: String]

    init(proxy: String = "", timeout: Double = 20, extraHeaders: [String: String] = [:]) {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout
        config.httpCookieAcceptPolicy = .always
        config.httpShouldSetCookies = true
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.httpAdditionalHeaders = ["User-Agent": "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"]

        let p = proxy.trimmingCharacters(in: .whitespacesAndNewlines)
        if !p.isEmpty {
            if let dict = Self.proxyDictionary(from: p) {
                config.connectionProxyDictionary = dict
            }
        }
        self.session = URLSession(configuration: config)
        self.baseHeaders = extraHeaders
    }

    deinit { session.finishTasksAndInvalidate() }

    /// http://host:port → kCFProxyTypeHTTP；socks5h://host:port → SOCKS（由系统决定远程 DNS）
    static func proxyDictionary(from proxy: String) -> [AnyHashable: Any]? {
        guard let sep = proxy.range(of: "://") else { return nil }
        let scheme = String(proxy[..<sep.lowerBound]).lowercased()
        var rest = String(proxy[sep.upperBound...])
        var user = ""
        var pass = ""
        if let at = rest.lastIndex(of: "@") {
            let cred = String(rest[..<at])
            rest = String(rest[rest.index(after: at)...])
            if let colon = cred.firstIndex(of: ":") {
                user = String(cred[..<colon])
                pass = String(cred[cred.index(after: colon)...])
            } else {
                user = cred
            }
        }
        guard let colon = rest.lastIndex(of: ":") else { return nil }
        let host = String(rest[..<colon])
        guard let port = Int(rest[rest.index(after: colon)...]) else { return nil }

        var dict: [AnyHashable: Any] = [
            kCFProxyHostNameKey as String: host,
            kCFProxyPortNumberKey as String: NSNumber(value: port)
        ]
        if scheme == "http" || scheme == "https" {
            dict[kCFProxyTypeKey as String] = kCFProxyTypeHTTP
        } else if scheme == "socks5" || scheme == "socks5h" {
            dict[kCFProxyTypeKey as String] = kCFProxyTypeSOCKS
        } else {
            return nil
        }
        if !user.isEmpty { dict[kCFProxyUsernameKey as String] = user }
        if !pass.isEmpty { dict[kCFProxyPasswordKey as String] = pass }
        return dict
    }

    func request(_ method: String, _ urlString: String,
                 headers: [String: String]? = nil, body: String? = nil) async throws -> HTTPResp {
        guard let url = URL(string: urlString) else { throw HTTPError.message("URL 无效: \(urlString)") }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData

        var all = baseHeaders
        if let h = headers { for (k, v) in h { all[k] = v } }
        for (k, v) in all { req.setValue(v, forHTTPHeaderField: k) }
        if let b = body { req.httpBody = Data(b.utf8) }

        var lastError: Error?
        for attempt in 0..<3 {
            do {
                let (data, response) = try await session.data(for: req)
                guard let http = response as? HTTPURLResponse else {
                    throw HTTPError.message("非 HTTP 响应")
                }
                var hs: [String: String] = [:]
                for (k, v) in http.allHeaderFields {
                    if let key = k as? String, let value = v as? String { hs[key.lowercased()] = value }
                }
                return HTTPResp(status: http.statusCode,
                                text: String(data: data, encoding: .utf8) ?? "",
                                headers: hs)
            } catch {
                lastError = error
                if attempt < 2 {
                    try? await Task.sleep(nanoseconds: UInt64(2 + attempt * 2) * 1_000_000_000)
                }
            }
        }
        throw lastError ?? HTTPError.message("请求失败: \(urlString)")
    }

    /// 尽力而为的单次请求：不重试、短超时，用于首页预热这类非必需步骤。
    func getOnce(_ url: String, headers: [String: String]? = nil, timeout: Double = 6) async throws -> HTTPResp {
        guard let url = URL(string: url) else { throw HTTPError.message("URL 无效: \(url)") }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        req.timeoutInterval = timeout
        var all = baseHeaders
        if let h = headers { for (k, v) in h { all[k] = v } }
        for (k, v) in all { req.setValue(v, forHTTPHeaderField: k) }
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw HTTPError.message("非 HTTP 响应") }
        return HTTPResp(status: http.statusCode, text: String(data: data, encoding: .utf8) ?? "", headers: [:])
    }

    func get(_ url: String, headers: [String: String]? = nil) async throws -> HTTPResp {
        try await request("GET", url, headers: headers)
    }

    func post(_ url: String, headers: [String: String]? = nil, jsonBody: [String: Any]) async throws -> HTTPResp {
        let data = try JSONSerialization.data(withJSONObject: jsonBody, options: [])
        let text = String(data: data, encoding: .utf8) ?? "{}"
        return try await request("POST", url, headers: headers, body: text)
    }

    func post(_ url: String, headers: [String: String]? = nil, raw: String) async throws -> HTTPResp {
        try await request("POST", url, headers: headers, body: raw)
    }

    func cookie(_ name: String) -> String? {
        for c in session.configuration.httpCookieStorage?.cookies ?? [] {
            if c.name == name { return c.value }
        }
        return nil
    }
}
