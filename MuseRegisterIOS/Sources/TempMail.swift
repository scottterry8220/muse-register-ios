import Foundation

struct MailMessage: Decodable {
    let id: String?
    let received_at: Double?
    let from_address: String?
    let to_address: String?
    let subject: String?
}

struct MailList: Decodable {
    let messages: [MailMessage]?
}

struct MailDetail: Decodable {
    let message: DetailBody?
}

struct DetailBody: Decodable {
    let id: String?
    let from_address: String?
    let subject: String?
    let content: String?
    let html: String?
    let received_at: Double?
}

struct CreatedMailbox: Decodable {
    let id: String?
    let email: String?
}

enum TempMailError: Error, CustomStringConvertible {
    case status(Int, String)
    case invalid
    case timeout(Int)
    case rateLimited(reset: String, limit: Int)
    var description: String {
        switch self {
        case .status(let s, let t): return "HTTP \(s): \(t)"
        case .invalid: return "响应格式异常"
        case .timeout(let s): return "等待验证码超时(\(s)s)"
        case .rateLimited(let reset, let limit):
            return "邮箱 API 今日配额已用完（\(limit) 次/天），重置时间：\(reset)（北京时间）。\n到 chat-tempmail.com 注册/登录后台换一个新 API Key 填进 App 可立刻继续；或等到重置时间后再点一键注册。"
        }
    }

    /// 配额耗尽是 API Key 级别的全局限流，换邮箱/换会话都无效，必须立即停止重试。
    var isQuotaExhausted: Bool {
        if case .rateLimited = self { return true }
        return false
    }
}

final class TempMail {
    private let apiKey: String
    private let client: HTTPClient
    private let base = "https://chat-tempmail.com"

    init(apiKey: String) {
        self.apiKey = apiKey
        self.client = HTTPClient(timeout: 30, extraHeaders: ["X-API-Key": apiKey, "Accept": "application/json"])
    }

    private func req(_ method: String, _ path: String, body: [String: Any]? = nil) async throws -> Data {
        var headers: [String: String] = [:]
        var payload: String? = nil
        if let b = body {
            headers["Content-Type"] = "application/json"
            let data = try JSONSerialization.data(withJSONObject: b, options: [])
            payload = String(data: data, encoding: .utf8) ?? "{}"
        }
        let r = try await client.request(method, base + path, headers: headers, body: payload)
        if r.status == 429 {
            let (resetUTC, limit) = Self.parseQuota(r.text)
            throw TempMailError.rateLimited(reset: Self.beijingTime(resetUTC), limit: limit)
        }
        guard r.status < 400 else { throw TempMailError.status(r.status, String(r.text.prefix(160))) }
        return Data(r.text.utf8)
    }

    /// 解析 chat-tempmail 的 429 配额响应：
    /// {"errorCode":"api.errors.apiKey.rateLimitExceeded","remaining":0,
    ///  "resetTime":"2026-12-04T00:00:00.000Z","totalLimit":50}
    static func parseQuota(_ text: String) -> (String, Int) {
        guard let d = text.data(using: .utf8),
              let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else {
            return ("未返回重置时间", 0)
        }
        let reset = o["resetTime"] as? String ?? "未返回重置时间"
        let limit = (o["totalLimit"] as? Int) ?? (o["totalLimit"] as? NSNumber)?.intValue ?? 0
        return (reset, limit)
    }

    /// ISO8601 UTC → 北京时间字符串 yyyy-MM-dd HH:mm:ss
    static func beijingTime(_ utc: String) -> String {
        guard !utc.isEmpty, utc != "未返回重置时间" else { return utc }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let date = iso.date(from: utc) ?? ISO8601DateFormatter().date(from: utc)
        guard let d = date else { return utc + " (UTC)" }
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd HH:mm:ss"
        fmt.timeZone = TimeZone(secondsFromGMT: 8 * 3600)
        fmt.locale = Locale(identifier: "zh_CN")
        return fmt.string(from: d)
    }

    func domains() async throws -> [String] {
        let data = try await req("GET", "/api/email/domains")
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = obj["domains"] as? [String] else { return [] }
        return list
    }

    func create(domain: String? = nil, expiry: Int = 3_600_000) async throws -> CreatedMailbox {
        var dom = domain ?? ""
        if dom.isEmpty { dom = (try await domains()).first ?? "" }
        guard !dom.isEmpty else { throw TempMailError.invalid }
        let alphabet = Array("abcdefghijklmnopqrstuvwxyz0123456789")
        var name = ""
        for _ in 0..<10 { name.append(alphabet.randomElement()!) }
        let data = try await req("POST", "/api/emails/generate",
                                 body: ["name": name, "expiryTime": expiry, "domain": dom])
        let box = try JSONDecoder().decode(CreatedMailbox.self, from: data)
        guard box.email != nil else { throw TempMailError.invalid }
        return box
    }

    func messages(_ emailID: String) async throws -> [MailMessage] {
        let data = try await req("GET", "/api/emails/\(emailID)")
        let list = try JSONDecoder().decode(MailList.self, from: data)
        return list.messages ?? []
    }

    /// GET /api/emails 的宽松解析：兼容 {"emails":[...]} / [...] / {"data":[...]}
    func listEmails() async throws -> [(id: String, email: String)] {
        let data = try await req("GET", "/api/emails")
        guard let obj = try? JSONSerialization.jsonObject(with: data) else { return [] }
        var arr: [[String: Any]] = []
        if let a = obj as? [[String: Any]] {
            arr = a
        } else if let d = obj as? [String: Any] {
            for key in ["emails", "items", "data", "results"] {
                if let a = d[key] as? [[String: Any]] { arr = a; break }
            }
        }
        return arr.compactMap { e in
            guard let id = e["id"] as? String, let em = e["email"] as? String, !em.isEmpty else { return nil }
            return (id, em)
        }
    }

    func findEmail(byID id: String) async -> String? {
        guard let all = try? await listEmails() else { return nil }
        return all.first(where: { $0.id == id })?.email
    }

    func detail(_ emailID: String, _ messageID: String) async throws -> DetailBody {
        let data = try await req("GET", "/api/emails/\(emailID)/\(messageID)")
        let d = try JSONDecoder().decode(MailDetail.self, from: data)
        guard let m = d.message else { throw TempMailError.invalid }
        return m
    }

    static let otpPatterns = [
        "(?:code|passcode|password|otp|pin|verify|verification|auth|認証|验证|驗證|認證|인증|확인|코드)[^0-9]{0,32}?([0-9]{4,8})",
        "\\b([0-9]{4,8})\\b"
    ]

    static func extractOTP(_ texts: String...) -> String? {
        for pattern in otpPatterns {
            guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else { continue }
            for text in texts {
                if text.isEmpty { continue }
                let range = NSRange(text.startIndex..., in: text)
                if let m = re.firstMatch(in: text, options: [], range: range), m.numberOfRanges > 1,
                   let r = Range(m.range(at: 1), in: text) {
                    return String(text[r])
                }
            }
        }
        return nil
    }

    func waitOTP(emailID: String, timeout: Int, sinceMS: Int64,
                 senderContains: String = "", subjectContains: String = "",
                 pollInterval: Double = 5, onPoll: (() -> Void)? = nil) async throws -> (String, DetailBody) {
        let deadline = Date().addingTimeInterval(Double(timeout))
        while Date() < deadline {
            onPoll?()
            let list = try await messages(emailID)
            for m in list {
                if let t = m.received_at, Int64(t) < sinceMS { continue }
                if !senderContains.isEmpty,
                   !(m.from_address ?? "").lowercased().contains(senderContains.lowercased()) { continue }
                if !subjectContains.isEmpty,
                   !(m.subject ?? "").lowercased().contains(subjectContains.lowercased()) { continue }
                guard let mid = m.id else { continue }
                let d = try await detail(emailID, mid)
                if let otp = TempMail.extractOTP(d.content ?? "", d.html ?? "", d.subject ?? "") {
                    return (otp, d)
                }
            }
            try await Task.sleep(nanoseconds: UInt64(pollInterval * 1_000_000_000))
        }
        throw TempMailError.timeout(timeout)
    }
}
