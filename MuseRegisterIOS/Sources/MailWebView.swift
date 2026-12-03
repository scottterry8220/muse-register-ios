import SwiftUI
import WebKit

/// 内嵌 chat-tempmail.com 邮箱网页。与注册用的 API 客户端分开，
/// WKWebView 走系统网络栈，用户登录自己的 chat-tempmail 账号后可直接查看收件箱。
struct MailWebView: UIViewRepresentable {
    let urlString: String
    let onURL: ((String) -> Void)?

    init(_ urlString: String, onURL: ((String) -> Void)? = nil) {
        self.urlString = urlString
        self.onURL = onURL
    }

    func makeCoordinator() -> Coordinator { Coordinator(onURL: onURL) }

    func makeUIView(context: Context) -> WKWebView {
        let web = WKWebView(frame: .zero)
        web.allowsBackForwardNavigationGestures = true
        web.navigationDelegate = context.coordinator
        if let url = URL(string: urlString) {
            web.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30))
        }
        return web
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        let onURL: ((String) -> Void)?
        init(onURL: ((String) -> Void)?) { self.onURL = onURL }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            onURL?(webView.url?.absoluteString ?? "")
        }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            onURL?("加载失败: \(error.localizedDescription)")
        }
    }
}
