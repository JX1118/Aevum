import SwiftUI
import CryptoKit
import zlib

let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"

enum ServiceConfig {
    static let repository = "JX1118/Aevum"
    static let base = URL(string: "https://github.com/\(repository)")!
    static let manifest = URL(string: "https://api.github.com/repos/\(repository)/releases/latest")
}

struct SupportView: View {
    var body: some View {
        Form {
            Section {
                Link("查看源代码", destination: ServiceConfig.base)
                Link("反馈问题与建议", destination: ServiceConfig.base.appendingPathComponent("issues"))
                Link("查看版本记录", destination: ServiceConfig.base.appendingPathComponent("releases"))
            } footer: {
                Text("将在浏览器中打开 GitHub。公开反馈前，请遮挡姓名、学号、密钥和日程等个人信息。")
            }
            Section("开源许可") {
                Text("Copyright © 2026 吉祥 · GPL-3.0-only")
                Link("阅读许可全文", destination: ServiceConfig.base.appendingPathComponent("blob/main/LICENSE"))
            }
        }.navigationTitle("开源项目")
    }
}

final class NoServiceRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct VersionManifest: Decodable {
    let version: String
    let url: URL
    let notes: String?
    let build: Int?
    let size: Int?
    let sha256: String?

    static func valid(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && !(url.host ?? "").isEmpty && url.user == nil && url.password == nil
            && (url.port == nil || url.port == 443) && url.fragment == nil
    }

    static func components(_ value: String) -> [Int]? {
        guard value.range(of: #"^[1-9][0-9]{0,5}\.(0|[1-9][0-9]{0,5})\z"#, options: .regularExpression) != nil else { return nil }
        let parts = value.split(separator: ".").compactMap { Int($0) }
        return parts.count == 2 ? parts : nil
    }

    func newer(than installed: String, installedBuild: Int? = nil) -> Bool {
        guard let incoming = Self.components(version), let current = Self.components(installed) else { return false }
        if incoming == current, let build, let installedBuild { return build > installedBuild }
        return current.lexicographicallyPrecedes(incoming)
    }
}

private struct GitHubRelease: Decodable {
    struct Asset: Decodable {
        let name: String
        let browser_download_url: URL
        let size: Int
        let digest: String?
    }
    let tag_name: String
    let body: String?
    let draft: Bool
    let prerelease: Bool
    let assets: [Asset]

    func manifest() throws -> VersionManifest {
        let version = String(tag_name.dropFirst())
        guard !draft, !prerelease, tag_name.hasPrefix("v"),
              VersionManifest.components(version) != nil else { throw UpdateIssue.metadata }
        let prefix = "Aevum-\(version)-build"
        let suffix = "-iOS-Unsigned.ipa"
        let matches = assets.filter { $0.name.hasPrefix(prefix) && $0.name.hasSuffix(suffix) }
        guard matches.count == 1, let a = matches.first,
              let build = Int(a.name.dropFirst(prefix.count).dropLast(suffix.count)), build > 0,
              let digest = a.digest, digest.hasPrefix("sha256:") else { throw UpdateIssue.metadata }
        let result = VersionManifest(version: version, url: a.browser_download_url,
            notes: body.map { String($0.prefix(2000)) }, build: build, size: a.size,
            sha256: String(digest.dropFirst(7)))
        try result.validateDownload(from: ServiceConfig.base)
        return result
    }
}

private enum UpdateIssue: String, Error, LocalizedError {
    case source = "下载来源未经允许，已停止下载。请联系开发者核对发布地址。"
    case metadata = "新版缺少有效的大小或 SHA-256 校验信息，暂时无法下载。请稍后重新检查更新。"
    case size = "安装包大小与发布记录不符，或超过 20 MiB 上限。请重新检查更新。"
    case digest = "文件与发布时的 SHA-256 不一致，已阻止导出。请重新下载。"
    case archive = "安装包损坏或格式不受支持，请重新下载。"
    case identity = "安装包中的应用或小组件标识不属于 Aevum，已阻止导出。"
    case version = "主程序或小组件的版本、构建号与发布信息不一致，请联系开发者核对。"
    case binary = "主程序或小组件缺少完整的 iPhone 可执行文件，请联系开发者重新打包。"
    case storage = "无法读取或保存安装包，请检查剩余空间后重试。"

    var errorDescription: String? { rawValue }
}

private extension VersionManifest {
    static let limit = 20 * 1024 * 1024

    func validateDownload(from base: URL?) throws {
        guard let base, let build, Self.valid(url),
              url.absoluteString == base.absoluteString + "/releases/download/v\(version)/Aevum-\(version)-build\(build)-iOS-Unsigned.ipa"
        else { throw UpdateIssue.source }
        guard Self.components(version) != nil, build > 0, let size, let sha256,
              sha256.range(of: #"^[0-9A-Fa-f]{64}\z"#, options: .regularExpression) != nil
        else { throw UpdateIssue.metadata }
        guard (22...Self.limit).contains(size) else { throw UpdateIssue.size }
    }

    func allowsRedirect(from origin: URL?, to next: URL?) -> Bool {
        guard let next, Self.valid(next), let host = next.host?.lowercased() else { return false }
        let assets = ["release-assets.githubusercontent.com", "objects.githubusercontent.com", "github-releases.githubusercontent.com"]
        guard let source = origin?.host?.lowercased(), (origin == url && source == "github.com") || assets.contains(source) else { return false }
        return assets.contains(host)
    }
}

// Read only bounded entries in memory. No archive path is extracted to disk.
private enum UpdatePackage {
    static func verify(_ data: Data, release: VersionManifest) throws {
        guard data.count == release.size, (22...VersionManifest.limit).contains(data.count) else { throw UpdateIssue.size }
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard hash == release.sha256?.lowercased() else { throw UpdateIssue.digest }
        let app = "Payload/Aevum.app/"
        let widget = app + "PlugIns/AevumWidgets.appex/"
        var entries = try directory(data)
        var programs = Set<Int>()
        var appBuild: String?
        for (folder, executable, id, type) in [(app, "Aevum", "com.dayline.student", "APPL"),
                                               (widget, "AevumWidgets", "com.dayline.student.widgets", "XPC!")] {
            guard let plist = entries.removeValue(forKey: folder + "Info.plist") else { throw UpdateIssue.archive }
            let content = try plist.read(from: data, maxBytes: 256 * 1024)
            guard let info = try? PropertyListSerialization.propertyList(from: content, format: nil) as? [String: Any],
                  info["CFBundleIdentifier"] as? String == id, info["CFBundlePackageType"] as? String == type
            else { throw UpdateIssue.identity }
            if folder == widget {
                guard let ext = info["NSExtension"] as? [String: Any],
                      ext["NSExtensionPointIdentifier"] as? String == "com.apple.widgetkit-extension"
                else { throw UpdateIssue.identity }
            }
            guard info["CFBundleShortVersionString"] as? String == release.version,
                  let build = info["CFBundleVersion"] as? String,
                  build.range(of: #"^[1-9][0-9]{0,9}\z"#, options: .regularExpression) != nil,
                  build == (appBuild ?? build), build == (release.build.map(String.init) ?? build)
            else { throw UpdateIssue.version }
            appBuild = build
            guard info["CFBundleExecutable"] as? String == executable,
                  let binary = entries.removeValue(forKey: folder + executable), binary.executable,
                  programs.insert(binary.checksum).inserted,
                  isDeviceExecutable(try binary.read(from: data, maxBytes: 64 * 1024 * 1024))
            else { throw UpdateIssue.binary }
        }
        // Also reject a corrupt resource even if its bad ZIP was hashed at publication.
        for entry in entries.values {
            if entry.length == 0 {
                guard entry.range.isEmpty, entry.checksum == 0 else { throw UpdateIssue.archive }
            } else {
                _ = try entry.read(from: data, maxBytes: 64 * 1024 * 1024)
            }
        }
    }

    private struct Entry {
        let range: Range<Int>
        let length: Int
        let method: Int
        let checksum: Int
        let executable: Bool

        func read(from archive: Data, maxBytes: Int) throws -> Data {
            guard (1...maxBytes).contains(length), !range.isEmpty else { throw UpdateIssue.archive }
            let content: Data
            if method == 0 {
                guard length == range.count else { throw UpdateIssue.archive }
                content = archive.subdata(in: range)
            } else {
                var result = Data(count: length)
                try archive.withUnsafeBytes { (source: UnsafeRawBufferPointer) in
                    try result.withUnsafeMutableBytes { (target: UnsafeMutableRawBufferPointer) in
                        var stream = z_stream()
                        guard inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK
                        else { throw UpdateIssue.archive }
                        defer { inflateEnd(&stream) }
                        stream.next_in = UnsafeMutablePointer(mutating: source.bindMemory(to: UInt8.self).baseAddress! + range.lowerBound)
                        stream.avail_in = uInt(range.count)
                        stream.next_out = target.bindMemory(to: UInt8.self).baseAddress
                        stream.avail_out = uInt(length)
                        guard inflate(&stream, Z_FINISH) == Z_STREAM_END, stream.avail_in == 0, stream.avail_out == 0
                        else { throw UpdateIssue.archive }
                    }
                }
                content = result
            }
            let actual = content.withUnsafeBytes { crc32(0, $0.bindMemory(to: UInt8.self).baseAddress, uInt(length)) }
            guard actual == checksum else { throw UpdateIssue.archive }
            return content
        }
    }

    private static func directory(_ data: Data) throws -> [String: Entry] {
        try data.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
            func u16(_ i: Int) -> Int { Int(b[i]) | (Int(b[i+1]) << 8) }
            func u32(_ i: Int) -> Int { u16(i) | (u16(i+2) << 16) }
            let end = b.count - 22
            guard u32(0) == 0x04034b50, u32(end) == 0x06054b50, u16(end+20) == 0,
                  u32(end+4) == 0 else { throw UpdateIssue.archive }
            let count = u16(end+10), start = u32(end+16)
            guard (1...4096).contains(count), count == u16(end+8), start + u32(end+12) == end
            else { throw UpdateIssue.archive }
            var entries = [String: Entry](), names = Set<String>()
            var pos = start, offset = 0, total = 0
            for _ in 0..<count {
                guard pos + 46 <= end, u32(pos) == 0x02014b50 else { throw UpdateIssue.archive }
                let n = u16(pos+28), next = pos + 46 + n + u16(pos+30) + u16(pos+32)
                let local = u32(pos+42), flags = u16(pos+8), method = u16(pos+10), mode = u16(pos+40)
                let length = u32(pos+24), compressed = u32(pos+20), crc = u32(pos+16)
                total += length
                guard next <= end, (1...1024).contains(n), total <= 128 * 1024 * 1024,
                      flags & ~0x806 == 0, method == 0 || method == 8, u16(pos+34) == 0,
                      [0, 0x4000, 0x8000].contains(mode & 0xf000),
                      let name = String(bytes: b[(pos+46)..<(pos+46+n)], encoding: .utf8),
                      name == "Payload/" || name.hasPrefix("Payload/Aevum.app/"),
                      !name.contains("\\"), !name.contains("\0"), !name.contains("//"),
                      !name.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }),
                      names.insert(name.lowercased()).inserted,
                      local == offset, local + 30 + n <= start, u32(local) == 0x04034b50,
                      u16(local+6) == flags, u16(local+8) == method, u32(local+14) == crc,
                      u32(local+18) == compressed, u32(local+22) == length, u16(local+26) == n,
                      b[(local+30)..<(local+30+n)].elementsEqual(b[(pos+46)..<(pos+46+n)])
                else { throw UpdateIssue.archive }
                let first = local + 30 + n + u16(local+28)
                offset = first + compressed
                guard offset <= start else { throw UpdateIssue.archive }
                entries[name] = Entry(range: first..<offset, length: length, method: method, checksum: crc,
                                      executable: mode & 0xf000 == 0x8000 && mode & 0o111 != 0)
                pos = next
            }
            guard pos == end, offset == start else { throw UpdateIssue.archive }
            return entries
        }
    }

    // arm64 MH_EXECUTE for iOS, with bounded load commands, segments and entry point.
    private static func isDeviceExecutable(_ data: Data) -> Bool {
        data.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
            func u32(_ i: Int) -> Int { Int(UInt32(littleEndian: b.loadUnaligned(fromByteOffset: i, as: UInt32.self))) }
            func u64(_ i: Int) -> UInt64 { UInt64(littleEndian: b.loadUnaligned(fromByteOffset: i, as: UInt64.self)) }
            guard b.count >= 32, u32(0) == 0xfeedfacf, u32(4) == 0x0100000c, u32(12) == 2 else { return false }
            let end = 32 + u32(20)
            guard end <= b.count, (1...4096).contains(u32(16)) else { return false }
            var pos = 32, device = false, textSize: UInt64 = 0, entry: UInt64 = 0, last: UInt64 = 0
            for _ in 0..<u32(16) {
                guard pos + 8 <= end else { return false }
                let cmd = u32(pos), length = u32(pos+4)
                guard length >= 8, pos + length <= end else { return false }
                if cmd == 0x19 { // LC_SEGMENT_64
                    guard length >= 72 else { return false }
                    let offset = u64(pos+40), size = u64(pos+48)
                    guard offset <= b.count, size <= UInt64(b.count) - offset else { return false }
                    last = max(last, offset + size)
                    if offset == 0 && u32(pos+60) & 4 != 0 { textSize = size }
                } else if cmd == 0x32 && length >= 24 { device = u32(pos+8) == 2 }
                else if cmd == 0x80000028 && length >= 24 { entry = u64(pos+8) }
                pos += length
            }
            return pos == end && device && entry >= end && entry < textSize && last == b.count
        }
    }
}

// Downloads are user initiated. Installation remains the signing app's responsibility.
private final class UpdateDownload: NSObject, ObservableObject, URLSessionDownloadDelegate, @unchecked Sendable {
    @Published private(set) var verifying = false
    @Published private(set) var downloading = false
    @Published private(set) var progress: Double?
    @Published private(set) var received: Int64 = 0
    @Published private(set) var file: URL?
    @Published private(set) var error = ""
    private var session: URLSession?
    private var task: URLSessionDownloadTask?
    private var directory: URL?
    private var release: VersionManifest?
    private var expectedURL: URL?

    deinit {
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    func start(_ release: VersionManifest) {
        guard !downloading else { return }
        reset()
        do { try release.validateDownload(from: ServiceConfig.base) }
        catch { self.error = error.localizedDescription; return }
        self.release = release
        expectedURL = release.url
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 180
        config.httpShouldSetCookies = false
        let newSession = URLSession(configuration: config, delegate: self, delegateQueue: .main)
        session = newSession
        downloading = true
        let newTask = newSession.downloadTask(with: release.url)
        task = newTask
        newTask.resume()
    }

    func cancel() {
        task?.cancel()
        session?.invalidateAndCancel()
        task = nil
        session = nil
        downloading = false
        verifying = false
        release = nil
        expectedURL = nil
        if file == nil, let directory {
            try? FileManager.default.removeItem(at: directory)
            self.directory = nil
        }
        progress = nil
        received = 0
        error = ""
    }

    func reset() {
        cancel()
        file = nil
        if let directory { try? FileManager.default.removeItem(at: directory) }
        directory = nil
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        guard self.task === task else { completionHandler(nil); return }
        guard response.url == expectedURL, release?.allowsRedirect(from: expectedURL, to: request.url) == true else {
            error = UpdateIssue.source.rawValue
            completionHandler(nil)
            return
        }
        expectedURL = request.url
        completionHandler(request)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard self.task === downloadTask, let size = release?.size, error.isEmpty else { return }
        guard (downloadTask.response as? HTTPURLResponse)?.statusCode == 200 else {
            cancel()
            error = "下载链接已失效或暂时不可用，请重新检查更新。"
            return
        }
        guard totalBytesWritten <= size, totalBytesExpectedToWrite <= 0 || totalBytesExpectedToWrite == size else {
            cancel()
            error = UpdateIssue.size.rawValue
            return
        }
        received = totalBytesWritten
        progress = min(1, Double(totalBytesWritten) / Double(size))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard self.task === downloadTask, let release, error.isEmpty else { return }
        guard let response = downloadTask.response as? HTTPURLResponse, response.statusCode == 200 else {
            error = "下载链接已失效或暂时不可用，请重新检查更新。"
            return
        }
        guard response.url == expectedURL else { error = UpdateIssue.source.rawValue; return }
        do {
            guard try location.resourceValues(forKeys: [.fileSizeKey]).fileSize == release.size else {
                error = UpdateIssue.size.rawValue
                return
            }
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("AevumUpdate-" + UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            directory = folder
            let destination = folder.appendingPathComponent("Aevum-\(release.version)-iOS-Unsigned.ipa")
            try FileManager.default.moveItem(at: location, to: destination)
        } catch { self.error = UpdateIssue.storage.rawValue }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError failure: Error?) {
        guard self.task === task else { return }
        self.task = nil
        self.session = nil
        session.finishTasksAndInvalidate()
        guard failure == nil, error.isEmpty, let directory, let release else {
            let message = error.isEmpty ? "下载失败，请检查网络后重试。" : error
            cancel()
            error = message
            return
        }
        let destination = directory.appendingPathComponent("Aevum-\(release.version)-iOS-Unsigned.ipa")
        verifying = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let issue: UpdateIssue?
            do {
                try UpdatePackage.verify(Data(contentsOf: destination, options: .mappedIfSafe), release: release)
                issue = nil
            } catch { issue = (error as? UpdateIssue) ?? .storage }
            DispatchQueue.main.async { [weak self] in
                // Cancellation or a new download invalidates this unique temporary directory.
                guard let self, self.directory == directory else { return }
                if let issue {
                    self.cancel()
                    self.error = issue.rawValue
                } else {
                    self.file = destination
                    self.verifying = false
                    self.downloading = false
                }
            }
        }
    }
}

struct UpdateView: View {
    @StateObject private var download = UpdateDownload()
    @State private var message = ""
    @State private var latest: VersionManifest?
    @State private var checking = false
    @State private var requestID = UUID()

    private var current: URL? { ServiceConfig.manifest }
    private var installedBuild: Int? {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String).flatMap(Int.init)
    }
    var body: some View {
        Form {
            Section {
                LabeledContent("当前版本", value: appVersion + (installedBuild.map { " (\($0))" } ?? ""))
                if !message.isEmpty { Text(message).foregroundStyle(.secondary) }
                Button { requestID = UUID() } label: {
                    HStack {
                        Spacer()
                        if checking { ProgressView() }
                        Text(checking ? "正在检查…" : "检查更新").bold()
                        Spacer()
                    }
                }.disabled(checking || current == nil || download.downloading)
            } footer: {
                Text("更新使用 GitHub Releases，国内部分网络可能无法检查或下载更新。可切换网络后重试。")
            }
            if let latest {
                Section {
                    if let notes = latest.notes, !notes.isEmpty { Text(notes) }
                    if download.downloading {
                        VStack(alignment: .leading, spacing: 10) {
                            if download.verifying {
                                ProgressView("正在校验安装包和小组件…")
                            } else if let progress = download.progress {
                                ProgressView(value: progress)
                                Text("正在下载 · \(Int(progress * 100))%").font(.caption).foregroundStyle(.secondary)
                            } else {
                                ProgressView()
                                Text("正在下载 · \(ByteCountFormatter.string(fromByteCount: download.received, countStyle: .file))").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Button(download.verifying ? "取消校验" : "取消下载", role: .cancel) { download.cancel() }
                    } else if let file = download.file {
                        Label("下载完成，校验通过", systemImage: "checkmark.circle")
                        ShareLink(item: file) {
                            Label("导出", systemImage: "square.and.arrow.up")
                        }
                        Button("重新下载") { download.start(latest) }
                    } else {
                        Button { download.start(latest) } label: {
                            Label("下载新版", systemImage: "arrow.down.circle")
                        }
                    }
                    if !download.error.isEmpty { Text(download.error).foregroundStyle(.red) }
                } header: { Text("更新内容") } footer: {
                    Text("导出后需自行签名。更新前请备份，沿用原团队、包名和共享组，保留小组件扩展及 URL Schemes。")
                }
            }
        }
        .navigationTitle("检查更新")
        .task(id: requestID) { await check() }
        .onDisappear { if download.downloading { download.cancel() } }
    }

    private func check() async {
        download.reset()
        latest = nil
        message = ""
        guard let url = current else { message = "暂时无法检查更新"; return }
        checking = true
        defer { checking = false }
        do {
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
            request.setValue("Aevum-iOS", forHTTPHeaderField: "User-Agent")
            request.httpShouldHandleCookies = false
            let (bytes, response) = try await URLSession.shared.bytes(for: request, delegate: NoServiceRedirect())
            defer { bytes.task.cancel() }
            guard (response as? HTTPURLResponse)?.statusCode == 200, response.url == url, response.expectedContentLength < 65536 else {
                message = "暂时无法检查更新，请稍后重试。"; return
            }
            var data = Data()
            for try await byte in bytes {
                guard data.count < 65535 else { throw UpdateIssue.metadata }
                data.append(byte)
            }
            try Task.checkCancellation()
            let release = try JSONDecoder().decode(GitHubRelease.self, from: data).manifest()
            guard VersionManifest.valid(release.url), VersionManifest.components(release.version) != nil else {
                message = "暂时无法获取新版信息。"; return
            }
            if release.newer(than: appVersion, installedBuild: installedBuild) {
                try release.validateDownload(from: ServiceConfig.base)
                latest = release
                message = "发现新版本 \(release.version)" + (release.build.map { " (\($0))" } ?? "")
            } else { message = "已是最新版本" }
        } catch let issue as UpdateIssue { message = issue.rawValue }
        catch is DecodingError { message = "版本信息不完整，请稍后重新检查更新。" }
        catch { message = "网络连接失败，请稍后重试。" }
    }
}
