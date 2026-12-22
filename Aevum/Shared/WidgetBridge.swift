import Foundation
import AppIntents
import ActivityKit
import WidgetKit

struct WidgetRow: Codable, Identifiable {
    enum ScheduleChange: String, Codable {
        case moved, extra

        var label: String { self == .moved ? "调课" : "补课" }
    }

    var id: String
    var title: String
    var subtitle: String
    var time: String?
    var tint: String
    var task: Bool
    var endTime: String?
    var firstPeriod: Int?
    var lastPeriod: Int?
    var featured: Bool?
    var scheduleChange: ScheduleChange?
    var roomChanged: Bool?
    var taskDeadline: Date?
    var completionToken: String?
}

struct WidgetDay: Codable {
    var date: Date
    var dateKey: String
    var rows: [WidgetRow]
    var week: Int?
    var termEnded: Bool?
    var completedTasks: Int?
    var installation: UUID?
}

struct WidgetCompletion: Codable {
    var occurrence: String
    var displayDay: String
    var token: String?

    // This is attached by the consumer from the locked snapshot, never from the request file.
    fileprivate var source: WidgetRow?
    private enum CodingKeys: CodingKey { case occurrence, displayDay, token }

    func matches(_ row: WidgetRow) -> Bool {
        guard let token, !token.isEmpty else { return false }
        return row.task && row.id == occurrence && row.completionToken == token
    }

    func matchesTask(title: String, time: String?) -> Bool {
        guard let source else { return false }
        return source.title == title && source.time == time
    }
}

struct WidgetPreferences: Codable {
    var appearance: String? = nil
    var hideDetails = false
    var canCompleteUntil: Int?
    var weekAllowed: Bool?
    var writable: Bool { (canCompleteUntil ?? 0) > Int(Date.now.timeIntervalSince1970) }
}

struct ClassActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var end: Date
        var ended = false
    }

    var title: String
    var room: String
    var time: String
    var occurrenceID: String
    var start: Date?
}

enum WidgetBridge {
    static let weekKind = "AevumWeek"
    static let refreshPrompt = "轻点刷新课表"

    static func readErrorText(_ error: Error) -> String {
        switch error {
        case is MissingSharedContainer: WidgetSharing.current.issue?.rawValue ?? "共享容器不可用"
        case is MissingSnapshot: refreshPrompt
        default: "课表暂时无法读取"
        }
    }

    static func readErrorHint(_ error: Error) -> String {
        switch error {
        case is MissingSharedContainer: "请在设置中查看小组件诊断"
        default: "打开 Aevum 更新日程"
        }
    }

    static func preferences() -> WidgetPreferences {
        guard let url = widgetFolder?.appending(path: "preferences.json"),
              let data = try? Data(contentsOf: url),
              let preferences = try? JSONDecoder().decode(WidgetPreferences.self, from: data)
        else { return WidgetPreferences(hideDetails: true) }
        return preferences
    }

    static func writePreferences(_ preferences: WidgetPreferences) throws {
        guard let url = widgetFolder?.appending(path: "preferences.json") else { throw MissingSharedContainer() }
        try JSONEncoder().encode(preferences).write(to: url, options: .atomic)
    }

    // WidgetKit uses this identifier to reconnect widgets already on the Home Screen.
    static let kind = "DaylineAgenda"
    static var sharedContainer: URL? { WidgetSharing.current.container }
    private static var widgetFolder: URL? { WidgetSharing.current.folder }

    // Distinguish a successful extension read from merely requesting a reload.
    // A new installation or build must not inherit an old read confirmation.
    private static let installation: UUID = {
        let key = "aevum.widget.installation"
        if let stored = UserDefaults.standard.string(forKey: key), let id = UUID(uuidString: stored) { return id }
        let id = UUID()
        UserDefaults.standard.set(id.uuidString, forKey: key)
        return id
    }()

    private struct Receipt: Codable {
        let installation: UUID
        let build: String
        let date: Date
    }

    static func lastRead() -> Date? {
        guard let url = widgetFolder?.appending(path: "widget-read.json"),
              let bytes = try? Data(contentsOf: url),
              let receipt = try? JSONDecoder().decode(Receipt.self, from: bytes),
              receipt.installation == installation,
              receipt.build == Bundle.main.infoDictionary?["CFBundleVersion"] as? String else { return nil }
        return receipt.date
    }

    private static var requests: URL? { widgetFolder?.appending(path: "Completed", directoryHint: .isDirectory) }

    private static func load(_ snapshot: URL) throws -> [WidgetDay] {
        let bytes: Data
        do {
            bytes = try Data(contentsOf: snapshot)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            throw MissingSnapshot()
        }
        return try JSONDecoder().decode([WidgetDay].self, from: bytes)
    }

    static func read() throws -> [WidgetDay] {
        try withSnapshot { url in
            let days = try load(url)
            if let id = days.first?.installation,
               let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String {
                let receipt = Receipt(installation: id, build: build, date: .now)
                let target = url.deletingLastPathComponent().appending(path: "widget-read.json")
                try? JSONEncoder().encode(receipt).write(to: target, options: .atomic)
            }
            let changes = validatedRequests(in: days).map(\.1)
            guard !changes.isEmpty else { return days }
            return days.map { day in
                let requests = changes.filter { $0.displayDay == day.dateKey }
                var result = day
                result.rows.removeAll { row in requests.contains { $0.matches(row) } }
                result.completedTasks = (day.completedTasks ?? 0) + day.rows.count - result.rows.count
                return result
            }
        }
    }

    static func write(_ days: [WidgetDay], acknowledging completed: [(URL, WidgetCompletion)] = []) throws {
        try withSnapshot { url in
            let old = (try? load(url)) ?? []
            let consumed = Set(completed.map { $0.1.occurrence })
            var snapshot = days
            if !snapshot.isEmpty { snapshot[0].installation = installation }
            for index in snapshot.indices {
                let day = days[index]
                let prior = old.first { $0.dateKey == day.dateKey }?.rows ?? []
                // Keep unchanged buttons usable across refreshes. Undo, moves and edits
                // invalidate an older rendered button, even if the occurrence ID survives.
                for (offset, row) in day.rows.enumerated() where row.task {
                    let previous = consumed.contains(row.id) ? nil : prior.first {
                        $0.task && $0.id == row.id && $0.taskDeadline == row.taskDeadline &&
                        $0.title == row.title && $0.time == row.time
                    }
                    snapshot[index].rows[offset].completionToken = previous?.completionToken ?? UUID().uuidString
                }
            }
            // Retire consumed tokens first. Even a crash before cleanup cannot replay them.
            try JSONEncoder().encode(snapshot).write(to: url, options: .atomic)
            if !completed.isEmpty { _ = validatedRequests(in: snapshot) }
        }
    }

    // App and extension run in different processes. Lock a stable sibling of
    // agenda.json because an atomic snapshot write replaces its inode.
    private static func withSnapshot<T>(_ body: (URL) throws -> T) throws -> T {
        guard let widgetFolder else { throw MissingSharedContainer() }
        try FileManager.default.createDirectory(at: widgetFolder, withIntermediateDirectories: true)
        let lock = open(widgetFolder.appending(path: ".agenda.lock").path, O_CREAT | O_RDWR, 0o600)
        guard lock >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(lock) }
        guard flock(lock, LOCK_EX) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { flock(lock, LOCK_UN) }
        return try body(widgetFolder.appending(path: "agenda.json"))
    }

    struct MissingSharedContainer: LocalizedError {
        var errorDescription: String? { "小组件缺少 App Groups 共享权限。" }
    }

    private struct MissingSnapshot: Error {}

    static func invalidateSnapshot() throws {
        try withSnapshot { url in
            if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
            _ = validatedRequests(in: [])
        }
    }

    static func pending() -> [(URL, WidgetCompletion)] {
        (try? withSnapshot { url in validatedRequests(in: try load(url)) }) ?? []
    }

    // Only call while holding the snapshot lock. Queue files may outlive the
    // snapshot that produced them (edits, restore, interrupted app writes).
    private static func validatedRequests(in days: [WidgetDay]) -> [(URL, WidgetCompletion)] {
        guard let requests, let files = try? FileManager.default.contentsOfDirectory(
            at: requests, includingPropertiesForKeys: nil, options: .skipsHiddenFiles
        ) else { return [] }
        var seen = Set<String>()
        return files.compactMap { url in
            guard url.pathExtension == "json", UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil,
                  let bytes = try? Data(contentsOf: url) else { return nil }
            guard var change = try? JSONDecoder().decode(WidgetCompletion.self, from: bytes),
                  let day = days.first(where: { $0.dateKey == change.displayDay }),
                  let row = day.rows.first(where: change.matches),
                  seen.insert(change.occurrence).inserted else {
                try? FileManager.default.removeItem(at: url)
                return nil
            }
            change.source = row
            return (url, change)
        }
    }

    static func complete(_ completion: WidgetCompletion, now: Date = .now) throws {
        guard preferences().writable else { return }
        guard let requests else { throw MissingSharedContainer() }
        try withSnapshot { url in
            let days = try load(url)
            let tomorrow = Calendar(identifier: .gregorian).date(byAdding: .day, value: 1, to: now) ?? now
            guard completion.displayDay == dateKey(now) || completion.displayDay == dateKey(tomorrow),
                  let day = days.first(where: { $0.dateKey == completion.displayDay }),
                  day.rows.contains(where: completion.matches),
                  !validatedRequests(in: days).contains(where: { $0.1.occurrence == completion.occurrence })
            else { return }
            try FileManager.default.createDirectory(at: requests, withIntermediateDirectories: true)
            let bytes = try JSONEncoder().encode(completion)
            try bytes.write(to: requests.appending(path: UUID().uuidString + ".json"), options: .atomic)
        }
    }

    static let urlScheme = "aevum"
    static let legacyURLScheme = "dayline"
    static let registeredScheme: String? = {
        let root = Bundle.main.bundleURL
        let host = root.pathExtension == "appex" ? root.deletingLastPathComponent().deletingLastPathComponent() : root
        guard let types = Bundle(url: host)?.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]]
        else { return nil }
        let schemes = types.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }.map { $0.lowercased() }
        return [urlScheme, legacyURLScheme].first(where: schemes.contains)
    }()
    private static let linkScheme = registeredScheme ?? urlScheme
    static let coursesURL = URL(string: "\(linkScheme)://courses")!

    static func dateKey(_ date: Date) -> String {
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    static func link(day: String, occurrence: String? = nil, task: Bool = false) -> URL {
        guard !day.isEmpty else { return coursesURL }
        var parts = URLComponents()
        parts.scheme = linkScheme
        parts.host = occurrence == nil ? "day" : (task ? "task" : "course")
        var items = [URLQueryItem(name: "date", value: day)]
        if let occurrence { items.append(URLQueryItem(name: "id", value: occurrence)) }
        parts.queryItems = items
        return parts.url ?? coursesURL
    }
}

struct CompleteAgendaTask: AppIntent {
    static let title: LocalizedStringResource = "完成待办"
    static var isDiscoverable: Bool { false }
    static let description = IntentDescription("将 Aevum 小组件中的待办标记为完成。")

    @Parameter(title: "待办") var occurrence: String
    @Parameter(title: "日期") var displayDay: String
    @Parameter(title: "待办版本") var token: String?

    init() {}

    init(occurrence: String, displayDay: String, token: String?) {
        self.occurrence = occurrence
        self.displayDay = displayDay
        self.token = token
    }

    func perform() async throws -> some IntentResult {
        defer {
            WidgetCenter.shared.reloadTimelines(ofKind: WidgetBridge.kind)
            WidgetCenter.shared.reloadTimelines(ofKind: WidgetBridge.weekKind)
        }
        try WidgetBridge.complete(WidgetCompletion(occurrence: occurrence, displayDay: displayDay, token: token))
        return .result()
    }
}
