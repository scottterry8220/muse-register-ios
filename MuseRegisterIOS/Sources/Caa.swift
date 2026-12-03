import Foundation

/// caa-events 注册漏斗上报。与原生 Python 版字段逐项一致，沿用同一 waterfall_id。
final class Caa {
    private let wid = UUID().uuidString
    private let client: HTTPClient
    private let base = "https://muse.ai"

    init(client: HTTPClient) { self.client = client }

    private func ms() -> Int { Int(Date().timeIntervalSince1970 * 1000) }

    private func send(_ events: [[String: Any]]) async {
        guard !events.isEmpty else { return }
        let h: [String: String] = [
            "content-type": "application/json",
            "origin": base,
            "referer": base + "/",
            "accept-language": "ja",
            "priority": "u=4, i"
        ]
        _ = try? await client.post(base + "/api/auth/caa-events", headers: h, jsonBody: ["events": events])
    }

    private func event(_ table: String, _ name: String, _ category: String, _ flow: String,
                       _ step: String, extra: [String: String] = [:]) -> [String: Any] {
        let merged = extra.merging(["is_native": "1"]) { _, new in new }
        return [
            "table": table,
            "event_name": name,
            "event_category": category,
            "event_flow": flow,
            "event_step": step,
            "extra_client_data": merged,
            "waterfall_id": wid,
            "client_time_ms": ms()
        ]
    }

    func pageShown() async { await send([event("caa_login_client_events_rl", "contactpoint_page_shown", "contactpoint_page_interaction", "login_manual", "contactpoint")]) }
    func focus() async { await send([event("caa_login_client_events_rl", "contactpoint_focus", "contactpoint_page_interaction", "login_manual", "contactpoint")]) }
    func continueClicked() async { await send([event("caa_login_client_events_rl", "contactpoint_continue_clicked", "contactpoint_page_interaction", "login_manual", "contactpoint", extra: ["contact_point_type": "EMAIL_ADDRESS"])]) }

    func registrationStart() async {
        let a = event("caa_login_client_events_rl", "password_saving_start", "impression", "ntm", "otp", extra: ["is_checked": "1"])
        var b = event("caa_acquisition_client_events_rl", "registration_flow_state", "registration_funnel", "ntm", "contactpoint", extra: ["flow_source": "server", "contact_point_type": "EMAIL_ADDRESS"])
        b["state"] = "registration_start"
        b["entry_point"] = "login_home"
        var c = event("caa_acquisition_client_events_rl", "confirmation_flow_state", "confirmation_funnel", "ntm", "confirmation", extra: ["flow_source": "server", "contact_point_type": "EMAIL_ADDRESS"])
        c["state"] = "confirmation_start"
        c["entry_point"] = "login_home"
        await send([a, b, c])
    }

    func otpTyped() async {
        var e = event("caa_acquisition_client_events_rl", "confirmation_flow_state", "confirmation_funnel", "ntm", "confirmation", extra: ["flow_source": "server", "contact_point_type": "EMAIL_ADDRESS"])
        e["state"] = "confirmation_next"
        e["entry_point"] = "login_home"
        await send([e])
    }

    func otpSuccess() async {
        var e = event("caa_acquisition_client_events_rl", "confirmation_flow_state", "confirmation_funnel", "ntm", "confirmation", extra: ["flow_source": "server", "contact_point_type": "EMAIL_ADDRESS"])
        e["state"] = "confirmation_success"
        e["entry_point"] = "login_home"
        await send([e])
    }

    func birthdayStart() async {
        var e = event("caa_acquisition_client_events_rl", "registration_flow_state", "registration_funnel", "ntm", "birthday")
        e["state"] = "birthday_start"
        e["entry_point"] = "login_home"
        await send([e])
    }

    func birthdayNext() async {
        var a = event("caa_acquisition_client_events_rl", "registration_flow_state", "registration_funnel", "ntm", "birthday")
        a["state"] = "birthday_next"
        a["entry_point"] = "login_home"
        var b = event("caa_acquisition_client_events_rl", "registration_flow_state", "registration_funnel", "ntm", "account_creation", extra: ["contact_point_type": "EMAIL_ADDRESS"])
        b["state"] = "create_attempt"
        b["entry_point"] = "login_home"
        await send([a, b])
    }

    func createSuccess(_ userID: String) async {
        var e = event("caa_acquisition_client_events_rl", "registration_flow_state", "registration_funnel", "ntm", "account_creation", extra: ["contact_point_type": "EMAIL_ADDRESS"])
        e["state"] = "create_success"
        e["entry_point"] = "login_home"
        e["created_user_id"] = userID
        await send([e])
    }

    func loginSuccess(_ userID: String) async {
        var a = event("caa_login_client_events_rl", "login_success", "login_success", "ntm", "tos",
                      extra: ["login_source": "Registration", "login_credential_type": "new_account", "is_2fa": "false"])
        a["logged_in_identifier"] = userID
        let b = event("caa_login_client_events_rl", "password_saving_opt_in", "interaction", "ntm", "otp")
        await send([a, b])
    }
}
