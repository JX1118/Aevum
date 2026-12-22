import Foundation
import UserNotifications

actor ReminderService {
    private lazy var center = UNUserNotificationCenter.current()
    private(set) var warning: String?
    private var pendingData: AevumData?
    private var reconciliation: Task<Void, Never>?

    func authorize() async throws -> Bool {
        try await center.requestAuthorization(options: [.alert, .badge, .sound])
    }

    func status() async -> UNAuthorizationStatus { await center.notificationSettings().authorizationStatus }

    func nextScheduled() async -> Date? {
        await center.pendingNotificationRequests().compactMap { request in
            guard request.identifier.hasPrefix("aevum/") else { return nil }
            return (request.trigger as? UNCalendarNotificationTrigger)?.nextTriggerDate()
        }.min()
    }

    func scheduleTest() async throws {
        if await status() == .notDetermined { _ = try await authorize() }
        guard [.authorized, .provisional, .ephemeral].contains(await status()) else {
            throw ScheduleIssue.message("请先在系统设置中允许 Aevum 发送通知。")
        }
        let content = UNMutableNotificationContent()
        content.title = "Aevum 测试通知"
        content.body = "如果你看到了这条通知，设备可以接收 Aevum 提醒。"
        content.sound = .default
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 5, repeats: false)
        try await center.add(UNNotificationRequest(identifier: "aevum-test", content: content, trigger: trigger))
    }

    func reconcile(_ data: AevumData) async {
        pendingData = data
        if reconciliation == nil {
            reconciliation = Task { await drainReconciliation() }
        }
        await reconciliation?.value
    }

    private func drainReconciliation() async {
        while let snapshot = pendingData {
            pendingData = nil
            await reconcileSnapshot(snapshot)
        }
        reconciliation = nil
    }

    private func reconcileSnapshot(_ data: AevumData) async {
        warning = nil
        guard [.authorized, .provisional, .ephemeral].contains(await status()) else { return }
        let now = Date.now
        let linkedDeadlines = ScheduleEngine.linkedDeadlines(in: data)
        var priority: [String: Int] = [:]
        var upcoming: [(Date, UNNotificationRequest)] = []
        let end = data.activeTerm.map { SchoolCalendar.add($0.weeks * 7 - 1, to: $0.startDate) } ?? now
        let horizon = min(365, max(45, SchoolCalendar.distance(now, end)))
        // Include isolated deadlines outside the normal rolling window without walking years of days.
        var days = Set((0...horizon).map { SchoolCalendar.add($0, to: now) })
        for task in data.tasks where task.notify {
            let key = TaskOccurrence.key(task.id, task.due)
            if let day = linkedDeadlines[task.id] ?? SchoolCalendar.date(data.progress[key]?.destination ?? task.due),
               day >= SchoolCalendar.day(now) { days.insert(SchoolCalendar.day(day)) }
        }
        for day in days.sorted() {
            if data.activeTerm?.archived != true {
                for event in ScheduleEngine.courses(on: day, in: data) {
                    guard let lead = event.course.reminder else { continue }
                    let time = event.startDate.addingTimeInterval(-Double(lead * 60))
                    let body = [SchoolCalendar.clock(event.start), event.room].filter { !$0.isEmpty }.joined(separator: " · ")
                    if time > now {
                        upcoming.append((time, request(id: "course/" + event.id, title: event.course.name,
                                                       body: body, at: time)))
                    }
                }
            }
            for event in ScheduleEngine.tasks(on: day, in: data, today: now, linkedDeadlines: linkedDeadlines) {
                guard event.task.notify, !event.progress.completed, let minutes = event.task.time else { continue }
                let time = SchoolCalendar.time(minutes, on: day)
                if time > now {
                    if event.task.isExam == true || event.task.important == true || event.task.priority == .high {
                        priority["aevum/task/" + event.id] = event.task.isExam == true ? 0 : 1
                    }
                    upcoming.append((time, request(id: "task/" + event.id, title: event.task.title,
                                                   body: event.task.isExam == true ? "考试开始" : "待办到期", at: time)))
                }
            }
        }
        var seen = Set<String>()
        let ordered = upcoming.sorted { ($0.0, $0.1.identifier) < ($1.0, $1.1.identifier) }
            .filter { seen.insert($0.1.identifier).inserted }.map(\.1)
        // Protect near-term alarms, reserving slots for exams and important tasks.
        let reserved = ordered.filter { priority[$0.identifier] != nil }.sorted {
            priority[$0.identifier, default: 2] < priority[$1.identifier, default: 2]
        }.prefix(12)
        let reservedIDs = Set(reserved.map(\.identifier))
        let wanted = Array(reserved) + ordered.filter { !reservedIDs.contains($0.identifier) }.prefix(60 - reserved.count)
        if ordered.count > wanted.count { warning = "已优先安排考试、重要待办和近期提醒。打开 Aevum 会继续补充后续提醒。" }
        let pending = await center.pendingNotificationRequests()
        guard pendingData == nil else { return }
        let wantedIDs = Set(wanted.map(\.identifier))
        let existing = Dictionary(uniqueKeysWithValues: pending.map { ($0.identifier, $0) })
        let stale = pending.map(\.identifier).filter {
            ($0.hasPrefix("aevum/") || $0.hasPrefix("dayline/")) && !wantedIDs.contains($0)
        }
        center.removePendingNotificationRequests(withIdentifiers: stale)
        for item in wanted {
            guard pendingData == nil else { return }
            if let old = existing[item.identifier], old.content == item.content, old.trigger == item.trigger { continue }
            do {
                try await center.add(item)
            } catch {
                warning = "部分提醒未能安排。请检查通知权限，重新打开 Aevum 后重试。"
                if existing[item.identifier] != nil {
                    center.removePendingNotificationRequests(withIdentifiers: [item.identifier])
                }
                NSLog("Aevum notification scheduling failed: %@", error.localizedDescription)
            }
        }
        guard pendingData == nil else { return }
        let installed = Set(await center.pendingNotificationRequests().map(\.identifier))
        if !wantedIDs.isSubset(of: installed) {
            warning = "部分提醒未成功写入，请检查通知权限并重新打开 Aevum。"
        }
    }

    private func request(id: String, title: String, body: String, at date: Date) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let components = SchoolCalendar.calendar.dateComponents([.calendar, .year, .month, .day, .hour, .minute], from: date)
        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
        return UNNotificationRequest(identifier: "aevum/" + id, content: content, trigger: trigger)
    }
}
