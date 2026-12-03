import SwiftUI

struct SavedConfig: Codable {
    var apiKey = ""
    var proxy = ""
    var domain = ""
    var reuseMailboxID = ""
    var inviteCode = "UWO35X"
    var senderContains = ""
    var subjectContains = ""
    var otpTimeout = 180
    var firstName = "三郎"
    var lastName = "近藤"
    var dateOfBirth = ""
    var region = "Japan"
    var autoRetry = 3

    enum CodingKeys: String, CodingKey {
        case apiKey, proxy, domain, reuseMailboxID, inviteCode, senderContains
        case subjectContains, otpTimeout, firstName, lastName, dateOfBirth
        case region, autoRetry
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        apiKey = try c.decodeIfPresent(String.self, forKey: .apiKey) ?? ""
        proxy = try c.decodeIfPresent(String.self, forKey: .proxy) ?? ""
        domain = try c.decodeIfPresent(String.self, forKey: .domain) ?? ""
        reuseMailboxID = try c.decodeIfPresent(String.self, forKey: .reuseMailboxID) ?? ""
        inviteCode = try c.decodeIfPresent(String.self, forKey: .inviteCode) ?? "UWO35X"
        senderContains = try c.decodeIfPresent(String.self, forKey: .senderContains) ?? ""
        subjectContains = try c.decodeIfPresent(String.self, forKey: .subjectContains) ?? ""
        otpTimeout = try c.decodeIfPresent(Int.self, forKey: .otpTimeout) ?? 180
        firstName = try c.decodeIfPresent(String.self, forKey: .firstName) ?? "三郎"
        lastName = try c.decodeIfPresent(String.self, forKey: .lastName) ?? "近藤"
        dateOfBirth = try c.decodeIfPresent(String.self, forKey: .dateOfBirth) ?? ""
        region = try c.decodeIfPresent(String.self, forKey: .region) ?? "Japan"
        autoRetry = try c.decodeIfPresent(Int.self, forKey: .autoRetry) ?? 3
    }
}

@MainActor
final class AppModel: ObservableObject {
    @Published var cfg = SavedConfig()
    @Published var logs: [String] = []
    @Published var running = false
    @Published var result: RegisterResult?
    @Published var errorMessage = ""

    private let storeKey = "muse_ios_config_v2"

    init() {
        if let data = UserDefaults.standard.data(forKey: storeKey),
           let saved = try? JSONDecoder().decode(SavedConfig.self, from: data) {
            cfg = saved
        } else if let old = UserDefaults.standard.data(forKey: "muse_ios_config_v1"),
                  let saved = try? JSONDecoder().decode(SavedConfig.self, from: old) {
            cfg = saved
        }
    }

    func save() {
        if let data = try? JSONEncoder().encode(cfg) {
            UserDefaults.standard.set(data, forKey: storeKey)
        }
    }

    func appendLog(_ line: String) {
        logs.append(line)
    }

    func start() {
        guard !running else { return }
        running = true
        logs = []
        result = nil
        errorMessage = ""
        save()

        let config = RegisterConfig(proxy: cfg.proxy, apiKey: cfg.apiKey, domain: cfg.domain,
                                    reuseMailboxID: cfg.reuseMailboxID, inviteCode: cfg.inviteCode,
                                    senderContains: cfg.senderContains, subjectContains: cfg.subjectContains,
                                    otpTimeout: cfg.otpTimeout, firstName: cfg.firstName,
                                    lastName: cfg.lastName, dateOfBirth: cfg.dateOfBirth,
                                    region: cfg.region, autoRetry: cfg.autoRetry)

        Task { [weak self] in
            guard let self = self else { return }
            do {
                let client = MuseClient(proxy: config.proxy, region: config.region)
                let res = try await client.run(config: config) { line in
                    Task { @MainActor [weak self] in self?.appendLog(line) }
                }
                self.result = res
                self.running = false
            } catch {
                let message = error.localizedDescription
                self.errorMessage = message
                self.appendLog("失败: \(message)")
                self.running = false
            }
        }
    }
}

@MainActor
struct ContentView: View {
    @StateObject private var model = AppModel()
    @State private var mailURL = "https://chat-tempmail.com/en/mail"
    @State private var mailRefresh = 0
    @State private var proxyURL = "https://shifter.io/cn/web-proxy"
    @State private var proxyRefresh = 0

    var body: some View {
        TabView {
            homeView
                .tabItem { Label("注册", systemImage: "bolt.fill") }
            mailView
                .tabItem { Label("邮箱", systemImage: "envelope.fill") }
            proxyView
                .tabItem { Label("代理", systemImage: "globe") }
        }
    }

    private var homeView: some View {
        NavigationView {
            Form {
                Section("一键注册（按教程自动完成）") {
                    Button(action: { model.start() }) {
                        HStack {
                            Spacer()
                            if model.running {
                                ProgressView().tint(.white)
                            } else {
                                Image(systemName: "bolt.fill")
                            }
                            Text(model.running ? "注册进行中…" : "一键注册")
                                .fontWeight(.semibold)
                            Spacer()
                        }
                        .padding(.vertical, 8)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.running)
                    Text("教程流程：日本区 → 填邮箱收验证码 → 填资料 → 报错就自动换新邮箱重来 → 兑换邀请码")
                        .font(.caption).foregroundColor(.secondary)
                }

                Section("凭证与节点") {
                    SecureField("chat-tempmail API Key", text: $model.cfg.apiKey)
                        .textInputAutocapitalization(.never)
                    TextField("代理 (http://IP:PORT 或 socks5h://IP:PORT)", text: $model.cfg.proxy)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                    TextField("邮箱域名（留空自动）", text: $model.cfg.domain)
                        .textInputAutocapitalization(.never)
                    TextField("复用邮箱 ID（留空则新建）", text: $model.cfg.reuseMailboxID)
                        .textInputAutocapitalization(.never)
                }

                Section("教程选项") {
                    Picker("出口地区", selection: $model.cfg.region) {
                        Text("Japan（教程要求）").tag("Japan")
                        Text("Global").tag("Global")
                    }
                    Stepper("失败自动重试 \(model.cfg.autoRetry) 次", value: $model.cfg.autoRetry, in: 1...10)
                    Text("教程做法：填完资料报错就换邮箱重来。这里自动执行，重试时强制新建邮箱和新会话。")
                        .font(.caption).foregroundColor(.secondary)
                }

                Section("账号信息") {
                    TextField("名 (first_name)", text: $model.cfg.firstName)
                    TextField("姓 (last_name)", text: $model.cfg.lastName)
                    TextField("生日 YYYY-MM-DD（留空随机生成）", text: $model.cfg.dateOfBirth)
                    TextField("邀请码（教程码 UWO35X）", text: $model.cfg.inviteCode)
                        .textInputAutocapitalization(.never)
                }

                Section("验证码过滤（可选）") {
                    TextField("发件人包含", text: $model.cfg.senderContains)
                    TextField("主题包含", text: $model.cfg.subjectContains)
                    Stepper("超时 \(model.cfg.otpTimeout) 秒", value: $model.cfg.otpTimeout, in: 60...600, step: 30)
                }

                if let r = model.result {
                    Section("结果") {
                        LabelValue("account_id", r.accountID)
                        LabelValue("邮箱", r.email)
                        LabelValue("验证码", r.otp)
                        LabelValue("tos 版本", r.tosVersion)
                        LabelValue("会话状态", r.inviteStatus)
                        LabelValue("vm_id", r.vmID)
                        LabelValue("兑换结果", r.redeem)
                        if !r.myCode.isEmpty { LabelValue("自己的邀请码", r.myCode) }
                        LabelValue("hatch_sess 长度", "\(r.sessionLength)")
                        LabelValue("用了几轮", "\(r.rounds)")
                    }
                }

                if !model.errorMessage.isEmpty {
                    Section("错误") {
                        Text(model.errorMessage).foregroundColor(.red)
                    }
                }

                Section("实时日志 (\(model.logs.count))") {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(Array(model.logs.enumerated()), id: \.offset) { _, line in
                                Text(line)
                                    .font(.system(size: 11, design: .monospaced))
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                    .frame(height: 320)
                }
            }
            .navigationTitle("Muse 注册")
            .onDisappear { model.save() }
        }
    }

    private var mailView: some View {
        NavigationView {
            VStack(spacing: 0) {
                HStack {
                    TextField("邮箱网页地址", text: $mailURL)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        .textFieldStyle(.roundedBorder)
                    Button {
                        mailRefresh += 1
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(.bordered)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)

                MailWebView(mailURL)
                    .id(mailRefresh)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .navigationTitle("TempMail 邮箱")
            .navigationBarTitleDisplayMode(.inline)
        }
    }

    private var proxyView: some View {
        NavigationView {
            VStack(spacing: 0) {
                HStack {
                    TextField("网页代理地址", text: $proxyURL)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        .textFieldStyle(.roundedBorder)
                    Button {
                        proxyRefresh += 1
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(.bordered)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)

                MailWebView(proxyURL)
                    .id(proxyRefresh)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .navigationTitle("Web Proxy")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

private func LabelValue(_ key: String, _ value: String) -> some View {
    HStack(alignment: .top) {
        Text(key).foregroundColor(.secondary)
        Spacer()
        Text(value.isEmpty ? "—" : value)
            .multilineTextAlignment(.trailing)
            .textSelection(.enabled)
    }
}
