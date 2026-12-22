import Foundation

/// Resolve the same group in both processes. A provisioning profile can allow
/// more groups than the signer actually requested. Only iOS grants access.
struct WidgetSharing {
    enum Issue: String {
        case missingExtension = "未安装小组件扩展"
        case invalidExtension = "扩展标识或版本不匹配"
        case missingAppGroup = "主程序缺少共享权限"
        case missingWidgetGroup = "小组件缺少共享权限"
        case mismatch = "双方共享组不一致"
        case ambiguous = "无法确定使用哪个共享组"
        case inaccessible = "共享容器不可用"

        var help: String {
            switch self {
            case .missingExtension:
                "请用完整 IPA 重新签名，保留小组件扩展，关闭“移除插件”。"
            case .invalidExtension:
                "请同时签名主程序和原版扩展，保留相同版本，扩展标识应以主程序标识和一个点开头。"
            case .ambiguous:
                "签名时请仅为主程序和小组件共同勾选一个 Aevum 专用的 App Group。"
            default:
                "请用同一开发团队签名主程序和小组件，并为两者授权同一个 Aevum 专用的 App Group。"
            }
        }
    }

    var issue: Issue?
    var group: String?
    var container: URL?
    var folder: URL?
    var extensionAvailable: Bool { issue != .missingExtension && issue != .invalidExtension }

    static let current = inspect(Bundle.main.bundleURL) {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0)
    }

    static func inspect(_ bundle: URL, lookup: (String) -> URL?) -> Self {
        let host = bundle.pathExtension == "appex" ? bundle.deletingLastPathComponent().deletingLastPathComponent() : bundle
        let plugins = host.appendingPathComponent("PlugIns", isDirectory: true)
        let standard = plugins.appendingPathComponent("AevumWidgets.appex", isDirectory: true)
        let widgetURL: URL?
        if bundle.pathExtension == "appex" {
            widgetURL = bundle
        } else if FileManager.default.fileExists(atPath: standard.path) {
            widgetURL = standard
        } else {
            let files = (try? FileManager.default.contentsOfDirectory(at: plugins, includingPropertiesForKeys: nil)) ?? []
            widgetURL = files.first { $0.pathExtension == "appex" && info($0)?["CFBundleExecutable"] as? String == "AevumWidgets" }
        }
        guard let widget = widgetURL,
              let appInfo = info(host), let ext = info(widget),
              let point = ext["NSExtension"] as? [String: Any],
              point["NSExtensionPointIdentifier"] as? String == "com.apple.widgetkit-extension",
              let appURL = executable(host, appInfo), let extURL = executable(widget, ext)
        else { return Self(issue: .missingExtension) }
        guard let id = appInfo["CFBundleIdentifier"] as? String, !id.isEmpty,
              let extID = ext["CFBundleIdentifier"] as? String, extID.hasPrefix(id + "."),
              ["CFBundleShortVersionString", "CFBundleVersion"].allSatisfy({ key in
                  guard let version = appInfo[key] as? String else { return false }
                  return ext[key] as? String == version
              }) else { return Self(issue: .invalidExtension) }

        func groups(_ executable: URL, in root: URL) -> Set<String>? {
            if let signed = GroupHints.signedGroups(executable) { return signed }
            let allowed = GroupHints.profileGroups(root.appendingPathComponent("embedded.mobileprovision"))
            return allowed.isEmpty ? nil : allowed
        }
        let app = groups(appURL, in: host)
        let widgetGroups = groups(extURL, in: widget)
        let hints = [appInfo["AevumAppGroup"] as? String, ext["AevumAppGroup"] as? String, "group." + id]
            .compactMap { $0 }
        return resolve(app: app, widget: widgetGroups, hints: Set(hints), id: id, lookup: lookup)
    }

    private static func resolve(app: Set<String>?, widget: Set<String>?, hints: Set<String>,
                                id: String, lookup: (String) -> URL?) -> Self {
        if app?.isEmpty == true { return Self(issue: .missingAppGroup) }
        if widget?.isEmpty == true { return Self(issue: .missingWidgetGroup) }
        let candidates: Set<String>
        if let app, let widget {
            candidates = app.intersection(widget)
            if candidates.isEmpty { return Self(issue: .mismatch) }
        } else {
            candidates = app ?? widget ?? hints
        }
        let groups = candidates.filter(GroupHints.valid)
        // Never rely on entitlement ordering or write to all authorized groups.
        let preferred = hints.intersection(groups)
        let choices = preferred.isEmpty ? groups : preferred
        let group: String
        let root: URL
        if choices.count == 1, let selected = choices.first {
            guard let url = lookup(selected) else { return Self(issue: .inaccessible) }
            group = selected
            root = url
        } else if app == nil && widget == nil {
            // Neither bundle exposes metadata. Only try explicitly declared or
            // bundle-derived names and require exactly one accessible container.
            let accessible = choices.compactMap { name in lookup(name).map { (name, $0) } }
            guard let match = accessible.first else { return Self(issue: .inaccessible) }
            guard accessible.count == 1 else { return Self(issue: .ambiguous) }
            (group, root) = match
        } else {
            return Self(issue: .ambiguous)
        }

        // Keep the original install's queue. Separate differently identified
        // copies if a signing utility puts them in the same group.
        var folder = root.appendingPathComponent("AevumWidget", isDirectory: true)
        if id != "com.dayline.student" {
            folder = folder.appendingPathComponent(id, isDirectory: true)
        } else if group == "group.com.dayline.student" {
            folder = root
        }
        return Self(group: group, container: root, folder: folder)
    }

    private static func info(_ url: URL) -> [String: Any]? {
        guard let bytes = try? Data(contentsOf: url.appendingPathComponent("Info.plist")) else { return nil }
        return try? PropertyListSerialization.propertyList(from: bytes, format: nil) as? [String: Any]
    }

    private static func executable(_ root: URL, _ info: [String: Any]) -> URL? {
        guard let name = info["CFBundleExecutable"] as? String, !name.isEmpty, !name.contains("/") else { return nil }
        let url = root.appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
}

enum GroupHints {
    static func valid(_ id: String) -> Bool {
        id.utf8.count <= 255 && id.range(of: #"^group\.[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)*\z"#, options: .regularExpression) != nil
    }

    private static func groups(_ dictionary: [String: Any]) -> Set<String> {
        Set((dictionary["com.apple.security.application-groups"] as? [String] ?? []).filter(valid))
    }

    // Profiles are only a compatibility hint. Never persist their contents.
    static func profileGroups(_ url: URL) -> Set<String> {
        guard let file = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? file.close() }
        guard let data = try? file.read(upToCount: 2 * 1024 * 1024),
              let start = data.range(of: Data("<plist".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.upperBound..<data.endIndex),
              let profile = try? PropertyListSerialization.propertyList(from: data[start.lowerBound..<end.upperBound],
                                                                         format: nil) as? [String: Any],
              let values = profile["Entitlements"] as? [String: Any] else { return [] }
        return groups(values)
    }

    // Read only the load commands and XML entitlement slot of our own two
    // thin arm64 executables. Unknown formats (including DER-only) return nil.
    // An explicitly empty entitlement list is distinct from an unknown format.
    static func signedGroups(_ url: URL) -> Set<String>? {
        guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        func read(_ offset: Int, _ size: Int) -> Data? {
            guard size > 0, size <= 1024 * 1024,
                  (try? file.seek(toOffset: UInt64(offset))) != nil,
                  let bytes = try? file.read(upToCount: size), bytes.count == size else { return nil }
            return bytes
        }
        guard let header = read(0, 32), header.word(0) == 0xfeedfacf,
              let commands = read(32, header.word(20)) else { return nil }
        var cursor = 0
        for _ in 0..<header.word(16) {
            guard cursor + 8 <= commands.count else { return nil }
            let size = commands.word(cursor + 4)
            guard size >= 8, cursor + size <= commands.count else { return nil }
            defer { cursor += size }
            guard commands.word(cursor) == 0x1d else { continue } // LC_CODE_SIGNATURE
            guard size >= 16, let blob = read(commands.word(cursor + 8), commands.word(cursor + 12)),
                  blob.count >= 12, blob.bigWord(0) == 0xfade0cc0 else { return nil }
            let length = blob.bigWord(4), count = blob.bigWord(8)
            guard length <= blob.count, 12 + count * 8 <= length else { return nil }
            for index in 0..<count where blob.bigWord(12 + index * 8) == 5 {
                let start = blob.bigWord(16 + index * 8)
                guard start >= 12 + count * 8, start + 8 <= length, blob.bigWord(start) == 0xfade7171 else { return nil }
                let end = start + blob.bigWord(start + 4)
                guard start + 8 < end, end <= length,
                      let values = try? PropertyListSerialization.propertyList(from: blob[(start + 8)..<end],
                                                                                format: nil) as? [String: Any] else { return nil }
                return groups(values)
            }
            return nil
        }
        return nil
    }
}

private extension Data {
    func word(_ offset: Int) -> Int {
        withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self))) }
    }
    func bigWord(_ offset: Int) -> Int {
        withUnsafeBytes { Int(UInt32(bigEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self))) }
    }
}
