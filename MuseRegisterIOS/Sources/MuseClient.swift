import Foundation

enum RegisterError: Error, CustomStringConvertible {
    case step(String, Int, String)
    case message(String)
    var description: String {
        switch self {
        case .step(let name, let code, let body): return "\(name) \(code): \(String(body.prefix(200)))"
        case .message(let m): return m
        }
    }
}

struct RegisterConfig {
    var proxy: String
    var apiKey: String
    var domain: String
    var reuseMailboxID: String
    var inviteCode: String
    var senderContains: String
    var subjectContains: String
    var otpTimeout: Int
    var firstName: String
    var lastName: String
    var dateOfBirth: String
    var region: String
    var autoRetry: Int
}

struct RegisterResult {
    var accountID: String
    var email: String
    var otp: String
    var tosVersion: String
    var inviteStatus: String
    var vmID: String
    var redeem: String
    var myCode: String
    var sessionLength: Int
    var rounds: Int
    var logs: [String]
}

final class MuseClient {
    private let base = "https://muse.ai"
    private let client: HTTPClient
    private let region: String
    private var csrf: String?
    private var tosVersion: String
    private var accountID: String?
    private var waterfallID = UUID().uuidString
    private var passwordEncryption: [String: Any]?

    private var lang: String { region == "Japan" ? "ja" : "en" }

    private var hJSON: [String: String] {
        ["accept": "*/*", "content-type": "application/json",
         "origin": base, "referer": base + "/",
         "sec-fetch-site": "same-origin", "sec-fetch-mode": "cors",
         "sec-fetch-dest": "empty", "accept-language": lang]
    }
    private var hHTML: [String: String] {
        ["accept": "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
         "sec-fetch-site": "none", "sec-fetch-mode": "navigate",
         "sec-fetch-dest": "document", "accept-language": lang]
    }
    private let disclosureJA = "次に進むことで、Muse利用規約およびMetaのAI利用規約に同意するものとします。これには利用者の権利と責任に関する重要な情報が含まれています。プライバシーに関するMuseのアプローチについて詳しくはMuseプライバシーポリシーをご覧ください。"
    private let disclosureEN = "By continuing, you agree to the Muse Terms of Service and Meta AI Terms, including important information about your rights and responsibilities. See the Muse Privacy Policy for more about how Muse handles your privacy."

    init(proxy: String, region: String = "Japan") {
        self.region = region
        self.client = HTTPClient(proxy: proxy, timeout: 30)
        self.tosVersion = "ntm_create_account:default_v1_meta_account_v3+docs_v2"
    }

    private var disclosure: String { region == "Japan" ? disclosureJA : disclosureEN }

    private func authHeaders() -> [String: String] {
        var h = hJSON
        if let csrf = csrf {
            h["X-Hatch-CSRF-Token"] = csrf
            h["X-Hatch-Waterfall-Id"] = waterfallID
            h["X-Hatch-Caa-Reg-Entry-Point"] = "login_home"
        }
        return h
    }

    private func json(_ r: HTTPResp) -> [String: Any] {
        guard let d = r.text.data(using: .utf8),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return [:] }
        return o
    }

    func openHome() async throws {
        let r = try await client.getOnce(base + "/", headers: hHTML, timeout: 6)
        guard [200, 301, 302, 303, 307, 308].contains(r.status) else {
            throw RegisterError.step("open_home", r.status, r.text)
        }
    }

    func restart() async throws -> String {
        let r = try await client.post(base + "/api/auth/native/restart", headers: hJSON, jsonBody: ["resume": false])
        guard [200, 201].contains(r.status) else { throw RegisterError.step("restart", r.status, r.text) }
        let d = json(r)
        guard let token = d["csrf_token"] as? String, !token.isEmpty else {
            throw RegisterError.message("restart 无 csrf_token")
        }
        csrf = token
        if let tos = d["tos"] as? [String: Any], let v = tos["content_version"] as? String, !v.isEmpty {
            tosVersion = v
        }
        return token
    }

    func sendOTP(_ email: String) async throws {
        let r = try await client.post(base + "/api/auth/native/send-otp", headers: authHeaders(),
                                      jsonBody: ["contact_point": email])
        guard [200, 201].contains(r.status) else { throw RegisterError.step("send-otp", r.status, r.text) }
    }

    func confirmOTP(_ code: String) async throws -> String {
        let r = try await client.post(base + "/api/auth/native/confirm-otp", headers: authHeaders(),
                                      jsonBody: ["otp_code": code, "remember_device": true,
                                                 "supports_muse_link_transparency": true])
        guard r.status == 200 else { throw RegisterError.step("confirm-otp", r.status, r.text) }
        if let tos = (json(r)["tos"] as? [String: Any])?["content_version"] as? String, !tos.isEmpty {
            return tos
        }
        return tosVersion
    }

    func registerCompletion(dob: String, first: String, last: String, tos: String,
                            emit: @escaping (String) -> Void) async throws -> String {
        var candidates = [tos]
        if tosVersion != tos { candidates.append(tosVersion) }
        var lastResp: HTTPResp?
        for (idx, version) in candidates.enumerated() {
            let body: [String: Any] = [
                "date_of_birth": dob,
                "first_name": first,
                "last_name": last,
                "tos_content_version": version,
                "remember_device": true
            ]
            let r = try await client.post(base + "/api/auth/native/register-completion", headers: authHeaders(), jsonBody: body)
            if r.status == 200 {
                let d = json(r)
                if let meta = d["auth_meta_session"] as? [String: Any], let id = meta["frl_account_id"] as? String {
                    accountID = id
                } else if let id = d["account_id"] as? String {
                    accountID = id
                }
                return accountID ?? ""
            }
            lastResp = r
            emit("    [6a] tos 候选 \(idx + 1)/\(candidates.count) \(r.status): \(String(r.text.prefix(160)))")
            if idx < candidates.count - 1 { try await Task.sleep(nanoseconds: 1_000_000_000) }
        }
        let r = lastResp ?? HTTPResp(status: 0, text: "", headers: [:])
        throw RegisterError.step("register-completion", r.status, r.text)
    }

    func acceptTOS() async throws {
        _ = try await client.post(base + "/api/hatch/accept-tos", headers: hJSON, jsonBody: [
            "saw_meta_ai_tos": false,
            "client_request_timestamp": String(Int(Date().timeIntervalSince1970)),
            "entry_point": "web_onboarding_flow",
            "nux_type": "ROW",
            "disclosure_version": "HATCH_ROW_v0",
            "disclosure_text": disclosure
        ])
    }

    func isLive() async -> Bool {
        guard let r = try? await client.get(base + "/api/hatch/invite", headers: ["accept": "*/*", "referer": base + "/"]),
              r.status == 200 else { return false }
        return true
    }

    func wakeVM() async -> String? {
        guard let r = try? await client.get(base + "/?aymh_complete=1", headers: hHTML) else { return nil }
        let pattern = "vmId[\"\\\\]*:[\\\"\\\\]*([0-9a-fA-F-]{36})"
        guard let re = try? NSRegularExpression(pattern: pattern, options: []),
              let m = re.firstMatch(in: r.text, options: [], range: NSRange(r.text.startIndex..., in: r.text)),
              m.numberOfRanges > 1, let rg = Range(m.range(at: 1), in: r.text) else { return nil }
        let vm = String(r.text[rg])
        _ = try? await client.post(base + "/api/hatch/vm/wake", headers: hJSON, jsonBody: [
            "vm_id": vm, "retry_count": 0,
            "connect_attempt_id": UUID().uuidString, "wake_trigger": "resume"
        ])
        return vm
    }

    func statefulSharing() async {
        _ = try? await client.post(base + "/api/hatch/stateful-sharing", headers: hJSON, raw: "")
    }

    func redeem(_ code: String) async -> String {
        guard let r = try? await client.post(base + "/api/hatch/invite-code/redeem", headers: hJSON,
                                             jsonBody: ["code": code, "supportsRedemptionStatus": true]) else { return "网络失败" }
        if r.status == 200 && r.text.contains("\"success\":true") { return "redeemed" }
        let d = json(r)
        return (d["reason"] as? String) ?? "http-\(r.status)"
    }

    func scratchCode() async -> String? {
        guard let r = try? await client.post(base + "/api/hatch/invite", headers: hJSON, raw: ""), r.status == 200 else { return nil }
        return json(r)["code"] as? String
    }

    func sessionLength() -> Int { client.cookie("hatch_sess")?.count ?? 0 }

    /// 教程自动化主入口：按教程「报错就换邮箱重来」的逻辑自动重试。
    /// 每一轮都是全新的会话（新 csrf / 新 cookie），第 2 轮起强制新建邮箱。
    func run(config: RegisterConfig, log: @escaping (String) -> Void) async throws -> RegisterResult {
        var lines: [String] = []
        func emit(_ s: String) { lines.append(s); log(s) }

        let attempts = max(1, config.autoRetry)
        var lastError: Error?

        for attempt in 1...attempts {
            emit("[轮次 \(attempt)/\(attempts)] 出口地区 = \(config.region)")
            let fresh = MuseClient(proxy: config.proxy, region: config.region)
            do {
                let res = try await fresh.runOnce(config: config, attempt: attempt, emit: emit)
                return res
            } catch {
                lastError = error
                emit("    本轮失败: \(String(describing: error))")
                if let te = error as? TempMailError, te.isQuotaExhausted {
                    emit("    邮箱 API 配额是密钥级限流，换邮箱/换节点无效，立即停止重试")
                    throw error
                }
                if attempt < attempts {
                    emit("    按教程：换邮箱 + 新会话重试")
                    try await Task.sleep(nanoseconds: 2_000_000_000)
                }
            }
        }
        throw lastError ?? RegisterError.message("重试耗尽")
    }

    /// 单轮完整流程。attempt > 1 时忽略「复用邮箱 ID」，强制新建邮箱。
    private func runOnce(config: RegisterConfig, attempt: Int,
                         emit: @escaping (String) -> Void) async throws -> RegisterResult {
        emit("[0] 节点 = \(config.proxy.isEmpty ? "直连" : config.proxy)  地区 = \(region)")
        let tm = TempMail(apiKey: config.apiKey)
        let since = Int64(Date().timeIntervalSince1970 * 1000)

        emit("[1] 创建/复用临时邮箱")
        let email: String
        let mailboxID: String
        let reuse = attempt == 1 ? config.reuseMailboxID : ""
        if !reuse.isEmpty {
            mailboxID = reuse
            var resolved = (await tm.findEmail(byID: mailboxID)) ?? ""
            if resolved.isEmpty {
                let list = (try? await tm.messages(mailboxID)) ?? []
                resolved = list.first(where: { ($0.to_address ?? "").contains("@") })?.to_address ?? ""
            }
            email = resolved
            emit("    复用邮箱 = \(email) (id=\(mailboxID))")
        } else {
            let box = try await tm.create(domain: config.domain.isEmpty ? nil : config.domain)
            mailboxID = box.id ?? ""
            email = box.email ?? ""
            emit("    邮箱 = \(email) (id=\(mailboxID))")
        }
        guard !email.isEmpty else { throw RegisterError.message("邮箱地址为空") }

        emit("[2] 打开首页（预热，失败不阻断）")
        do { try await openHome(); emit("    首页预热 OK") }
        catch { emit("    首页预热跳过（不影响注册）") }

        emit("[2b] restart 取 csrf")
        let csrf = try await restart()
        emit("    csrf 长度 = \(csrf.count)  tos = \(tosVersion)")

        let funnel = Caa(client: client)
        await funnel.pageShown()
        try await Task.sleep(nanoseconds: 2_000_000_000)
        await funnel.focus()
        try await Task.sleep(nanoseconds: 500_000_000)
        await funnel.continueClicked()
        await funnel.registrationStart()

        emit("[3] 发送验证码")
        try await sendOTP(email)

        emit("[4] 等待验证码")
        let (otp, msg) = try await tm.waitOTP(emailID: mailboxID, timeout: config.otpTimeout, sinceMS: since,
                                              senderContains: config.senderContains,
                                              subjectContains: config.subjectContains,
                                              onPoll: { emit("    轮询收件箱…") })
        emit("    验证码 = \(otp)  来自 \(msg.from_address ?? "")")
        await funnel.otpTyped()

        emit("[5] 校验验证码")
        let confirmTos = try await confirmOTP(otp)
        emit("    confirm tos = \(confirmTos)")

        let last = config.lastName.isEmpty ? "近藤" : config.lastName
        let first = config.firstName.isEmpty ? "三郎" : config.firstName
        let dob: String
        if config.dateOfBirth.isEmpty {
            let y = 1970 + Int.random(in: 0...29)
            dob = String(format: "%04d-%02d-%02d", y, Int.random(in: 1...12), Int.random(in: 1...28))
        } else {
            dob = config.dateOfBirth
        }
        emit("[6] 完成注册 \(last) \(first) \(dob)")
        await funnel.otpSuccess()
        await funnel.birthdayStart()
        try await Task.sleep(nanoseconds: 3_000_000_000)
        await funnel.birthdayNext()
        let aid: String
        do {
            aid = try await registerCompletion(dob: dob, first: first, last: last, tos: confirmTos, emit: emit)
            emit("    account_id = \(aid)")
        } catch {
            emit("    完成注册失败详情: \(String(describing: error))")
            throw error
        }
        await funnel.createSuccess(aid)
        await funnel.loginSuccess(aid)

        emit("[7] 激活会话")
        for _ in 0..<2 {
            try? await acceptTOS()
            if await isLive() { break }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
        let live = await isLive()
        emit("    invite = \(live ? "200 活号" : "401/403 无权限")")

        emit("[8] 唤醒 VM")
        let vm = await wakeVM() ?? ""
        emit("    vm_id = \(vm)")
        await statefulSharing()

        var redeemText = "(未配置)"
        var myCode = ""
        if !config.inviteCode.isEmpty {
            emit("[9] 兑换邀请码 \(config.inviteCode)")
            redeemText = await redeem(config.inviteCode)
            emit("    redeem = \(redeemText)")
            if redeemText == "redeemed" {
                myCode = await scratchCode() ?? ""
                emit("[10] 自己的邀请码 = \(myCode)")
            }
        }

        let sessLen = sessionLength()
        emit("hatch_sess 长度 = \(sessLen)")
        return RegisterResult(accountID: aid, email: email, otp: otp, tosVersion: tosVersion,
                              inviteStatus: live ? "200 活号" : "401/403 无权限",
                              vmID: vm, redeem: redeemText, myCode: myCode,
                              sessionLength: sessLen, rounds: attempt, logs: [])
    }
}
