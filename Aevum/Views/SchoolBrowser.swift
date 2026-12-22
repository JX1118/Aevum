import SwiftUI
import WebKit

enum SchoolEntry: String, Identifiable {
    case cellular, campus
    var id: String { rawValue }
    var title: String { self == .campus ? "校园网" : "蜂窝网络" }
    var url: URL {
        switch self {
        case .cellular:
            return URL(string: "https://yalvpn.sdutcm.edu.cn/http/webvpn36d820089a10c48829953715147f2f147626336de045310139e2308acc5be769/jwglxt/xtgl/index_initMenu.html?jsdm=xs&echarts=1")!
        case .campus:
            return URL(string: "http://jwgl8.sdutcm.edu.cn/jwglxt/xtgl/login_slogin.html")!
        }
    }

    func allows(_ url: URL?) -> Bool {
        guard let url else { return false }
        if url.scheme == "blob" {
            return allows(URL(string: String(url.absoluteString.dropFirst(5))))
        }
        guard let host = url.host?.lowercased() else { return false }
        if url.scheme == "http" {
            return self == .campus && host == "jwgl8.sdutcm.edu.cn"
        }
        return url.scheme == "https" && (host == "sdutcm.edu.cn" || host.hasSuffix(".sdutcm.edu.cn"))
    }
}

struct SchoolBrowser: View {
    @Environment(\.dismiss) private var dismiss
    @State private var browser: SchoolSession
    let picked: (URL) -> Void

    init(entry: SchoolEntry, picked: @escaping (URL) -> Void) {
        _browser = State(initialValue: SchoolSession(entry: entry))
        self.picked = picked
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Text(browser.status).font(.footnote).foregroundStyle(.secondary).padding(10)
                SchoolPage(session: browser)
            }
            .navigationTitle("教务系统 · " + browser.entry.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
                ToolbarItemGroup(placement: .primaryAction) {
                    Button("后退", systemImage: "chevron.left") { browser.web.goBack() }
                    Button("刷新", systemImage: "arrow.clockwise") { browser.reload() }
                }
            }
        }
        .alert("学校网页提示", isPresented: Binding(
            get: { browser.dialog != nil },
            set: { if !$0 { browser.dialog = nil } }
        )) {
            if browser.isConfirmation {
                Button("取消", role: .cancel) { browser.respond(false) }
            }
            Button("确定") { browser.respond(true) }
        } message: { Text(browser.dialog ?? "") }
        .onAppear { browser.picked = picked }
        .onDisappear { browser.stop() }
    }
}

private struct SchoolPage: UIViewRepresentable {
    let session: SchoolSession
    func makeUIView(context: Context) -> WKWebView { session.start(); return session.web }
    func updateUIView(_ view: WKWebView, context: Context) {}
}

@MainActor @Observable
private final class SchoolSession: NSObject, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
    let entry: SchoolEntry
    let web: WKWebView
    var picked: ((URL) -> Void)?
    var status = "登录后打开个人课表，选择导出 PDF。关闭后清除本次网页登录会话。"
    var dialog: String?
    var isConfirmation = false
    private var reply: ((Bool) -> Void)?
    private var download: WKDownload?
    private var file: URL?
    init(entry: SchoolEntry) {
        self.entry = entry
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        web = WKWebView(frame: .zero, configuration: config)
        super.init()
    }
    func start() {
        web.navigationDelegate = self
        web.uiDelegate = self
        web.allowsBackForwardNavigationGestures = true
        web.load(URLRequest(url: entry.url))
    }
    func reload() {
        if web.url == nil { start() } else { web.reload() }
    }
    func stop() {
        respond(false)
        picked = nil
        web.stopLoading()
        download?.cancel { _ in }
        download = nil
        clean()
    }
    func respond(_ accepted: Bool) {
        let handler = reply
        reply = nil
        dialog = nil
        handler?(accepted)
    }
    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        guard reply == nil, allowed(frame.request.url) else { completionHandler(); return }
        isConfirmation = false
        reply = { _ in completionHandler() }
        dialog = String(message.prefix(500))
    }
    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        guard reply == nil, allowed(frame.request.url) else { completionHandler(false); return }
        isConfirmation = true
        reply = completionHandler
        dialog = String(message.prefix(500))
    }
    private func clean() {
        if let file { try? FileManager.default.removeItem(at: file) }
        file = nil
    }
    private func allowed(_ url: URL?) -> Bool { entry.allows(url) }
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let url = action.request.url
        guard allowed(url) || url?.absoluteString == "about:blank" else {
            if action.targetFrame?.isMainFrame != false { status = "已拦截校外跳转。可返回使用本地 PDF 导入。" }
            decisionHandler(.cancel); return
        }
        decisionHandler(action.shouldPerformDownload || url?.scheme == "blob" ? .download : .allow)
    }
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if action.targetFrame == nil, allowed(action.request.url) { webView.load(action.request) }
        return nil
    }
    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        let content = response.response
        let pdf = content.mimeType == "application/pdf" || content.suggestedFilename?.lowercased().hasSuffix(".pdf") == true || content.mimeType == "application/octet-stream"
        guard (!response.isForMainFrame && !pdf) || allowed(content.url) || content.url?.absoluteString == "about:blank" else {
            status = "已拦截非学校域名的跳转。请改用本地 PDF 导入。"
            decisionHandler(.cancel); return
        }
        decisionHandler(pdf ? .download : .allow)
    }
    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) { receive(download) }
    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) { receive(download) }
    private func receive(_ incoming: WKDownload) {
        guard download == nil else { incoming.cancel { _ in }; return }
        status = "正在接收课表…"
        download = incoming
        incoming.delegate = self
    }
    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String, completionHandler: @escaping (URL?) -> Void) {
        guard self.download === download, picked != nil else { completionHandler(nil); return }
        let pdf = response.mimeType == "application/pdf" || suggestedFilename.lowercased().hasSuffix(".pdf")
        guard allowed(response.url), pdf, response.expectedContentLength <= Int64(TimetablePDF.maximumBytes) else {
            if !allowed(response.url) { status = "已拦截非学校来源文件，请改用本地 PDF 导入。" }
            else if !pdf { status = "只支持 PDF，请重新选择导出 PDF。" }
            else { status = "文件超过 25 MB，请只导出本学期的课表后重试。" }
            self.download = nil
            completionHandler(nil); return
        }
        file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        completionHandler(file)
    }
    func downloadDidFinish(_ download: WKDownload) {
        guard self.download === download else { return }
        self.download = nil
        guard let file, let picked, let handle = try? FileHandle(forReadingFrom: file) else {
            clean(); status = "未能读取下载文件，请重新导出。"; return
        }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd(), size <= UInt64(TimetablePDF.maximumBytes) else {
            clean(); status = "课表文件过大或无法读取，请重新导出 25 MB 以内的 PDF。"; return
        }
        guard (try? handle.seek(toOffset: 0)) != nil, (try? handle.read(upToCount: 5)) == Data("%PDF-".utf8) else {
            clean(); status = "未取得有效 PDF，请登录后重新导出。"; return
        }
        self.file = nil
        picked(file)
    }
    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        guard self.download === download else { return }
        self.download = nil
        clean()
        status = "下载失败，请重试或改用本地导入。"
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code != NSURLErrorCancelled { status = "加载失败。请确认已连接所选网络，或关闭后选择另一入口。" }
    }
}
