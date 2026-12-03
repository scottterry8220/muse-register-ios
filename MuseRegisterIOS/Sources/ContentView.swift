import SwiftUI

struct SavedConfig: Codable {
    var apiKey = ""
    var proxy = ""
    var domain = ""
    var reuseMailboxID = ""
    var inviteCode = ""
    var senderContains = ""
    var subjectContains = ""
    var otpTimeout = 180
    var firstName = "三郎"
    var lastName = "近藤"
    var dateOfBirth = ""
}

@MainActor
final class AppModel: ObservableObject {
    @Published var cfg = SavedConfig()
    @Published var logs: [String] = []
    @Published var running = false
    @Published var result: RegisterResult?
    @Published var errorMessage = ""

    private let storeKey = "muse_ios_config_v1"

    init() {
        if let data = UserDefaults.standard.data(forKey: storeKey),
           let saved = try? JSONDecoder().decode(SavedConfig.self, from: data) {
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
                                    lastName: cfg.lastName, dateOfBirth: cfg.dateOfBirth)

        Task { [weak self] in
            guard let self = self else { return }
            do {
                let client = MuseClient(proxy: config.proxy)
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

    var body: some View {
        NavigationView {
            Form {
                Section("一键注册") {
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

                Section("账号信息") {
                    TextField("名 (first_name)", text: $model.cfg.firstName)
                    TextField("姓 (last_name)", text: $model.cfg.lastName)
                    TextField("生日 YYYY-MM-DD（留空随机生成）", text: $model.cfg.dateOfBirth)
                    TextField("邀请码（留空不兑换）", text: $model.cfg.inviteCode)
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
