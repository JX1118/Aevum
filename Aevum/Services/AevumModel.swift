import ActivityKit
import Foundation
import Observation
import UserNotifications
import WidgetKit

@MainActor @Observable
final class AevumModel {
    private(set) var data = AevumData()
    private(set) var ready = false
    private(set) var startupFailed = false
    private(set) var widgetStatus = "尚未刷新"
    private(set) var lastWidgetWrite: Date?
    private(set) var isRefreshingWidget = false
    private(set) var activeClassActivity: Activity<ClassActivityAttributes>?
    private(set) var isChangingClassActivity = false
    private(set) var nextReminder: Date?
    private(set) var reminderWarning: String?
    struct CompletedAction {
        let id = UUID()
        let key: String
        let previous: TaskProgress?
        let saved: TaskProgress
    }
    private(set) var completionUndo: CompletedAction?
    private(set) var latestDeletion: DeletedItem?
    private(set) var lastTestNotification: Date?
    private(set) var checkpointDate: Date?
    var error: String?
    var notificationStatus = UNAuthorizationStatus.notDetermined
    private let reminders = ReminderService()
    private var repository: LocalRepository?
    private var refreshTask: Task<Void, Never>?
    private var classActivityExpiryTask: Task<Void, Never>?
    private var classActivityObservation: Task<Void, Never>?
    private var opening = false
    private var checklistSave: Task<Void, Never>?
    private var checklistBase: [String: TaskProgress]?


    func open() async {
        guard !ready, !opening else { return }
        opening = true
        startupFailed = false
        defer { opening = false }
        do {
            let (coordinator, loadedData) = try await LocalRepository.prepare()
            repository = LocalRepository(coordinator: coordinator)
            data = loadedData
            ScheduleEngine.assignCourseColors(&data)
            ready = true
            checkpointDate = (try? Self.readCheckpoint())?.savedAt
            activate()
        } catch {
            startupFailed = true
            self.error = "无法打开本地数据。\(error.localizedDescription)"
        }
    }

    func recoverStartup(from url: URL) async {
        do {
            let archive = try await Task.detached(priority: .userInitiated) {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                return try SchedulePayload.validatedArchive(Data(contentsOf: url))
            }.value
            try await LocalRepository.recover(archive.schedule)
            await open()
        } catch {
            self.error = "无法从备份恢复。\(error.localizedDescription)"
        }
    }

    @discardableResult
    func update(_ operation: (inout AevumData) throws -> Void) -> Bool {
        guard let repository else { return false }
        var next = data
        do {
            try operation(&next)
            try persist(next, using: repository)
            refresh()
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    private func persist(_ snapshot: AevumData, using repository: LocalRepository) throws {
        var next = snapshot
        if next.courses != data.courses { ScheduleEngine.assignCourseColors(&next) }
        guard next != data else { return }
        try DataValidation.check(next)
        do { try repository.save(next) }
        catch { throw ScheduleIssue.message("未能保存日程，请检查设备可用空间后重试。\(error.localizedDescription)") }
        // A committed full snapshot always includes any buffered checklist edits.
        checklistSave?.cancel()
        checklistSave = nil
        checklistBase = nil
        let privacyEnabled = next.settings.privateLockScreen == true && data.settings.privateLockScreen != true
        if let undo = completionUndo, next.progress[undo.key] != undo.saved { completionUndo = nil }
        data = next
        if let item = latestDeletion, !next.trash.contains(where: { $0.id == item.id }) { latestDeletion = nil }
        if privacyEnabled {
            // Activity attributes cannot be redacted in place. End any unredacted session.
            if activeClassActivity != nil { endClassActivity() }
            else { Task { await Self.finishClassActivities(exposingDetailsOnly: true) } }
        }
    }

    func activate() {
        guard ready else { return }
        refresh()
        Task {
            notificationStatus = await reminders.status()
            await Self.finishClassActivities(expiredOnly: true)
            guard !isChangingClassActivity else { return }
            trackClassActivity(Activity<ClassActivityAttributes>.activities.first {
                ($0.activityState == .active || $0.activityState == .stale) && $0.content.state.end > .now
            })
        }
    }

    func authorizeNotifications() {
        Task {
            do {
                _ = try await reminders.authorize()
                activate()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private static func checkpointURL() throws -> URL {
        try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                    appropriateFor: nil, create: true).appending(path: "Aevum-RestorePoint"+LocalRepository.scope+".json")
    }

    private static func readCheckpoint() throws -> SchedulePayload {
        try SchedulePayload.validatedArchive(Data(contentsOf: checkpointURL()))
    }

    private func saveCheckpoint() throws {
        try SchedulePayload.encode(data).write(to: Self.checkpointURL(), options: .atomic)
        checkpointDate = .now
    }

    func restoreCheckpoint() -> Bool {
        do {
            let saved = try Self.readCheckpoint()
            return restoreBackup(saved.schedule)
        } catch {
            self.error = "无法读取还原点。\(error.localizedDescription)"
            return false
        }
    }

    @discardableResult
    func updateWithCheckpoint(_ operation: (inout AevumData) throws -> Void) -> Bool {
        update { next in
            try operation(&next)
            if next != data { try saveCheckpoint() }
        }
    }

    func setArchived(_ archived: Bool, term: Term) -> Bool {
        update { next in
            guard let index = next.terms.firstIndex(where: { $0.id == term.id }) else { return }
            if archived && next.terms.filter({ $0.archived != true }).count <= 1 {
                throw ScheduleIssue.message("请先创建或恢复另一个学期，再归档当前学期。")
            }
            next.terms[index].archived = archived
            next.settings.activeTermID = archived ? next.activeTerm?.id : term.id
        }
    }

    func setDayOverride(term: Term, target: Date, source: Date?, remove: Bool = false) -> Bool {
        update { next in
            guard let index = next.terms.firstIndex(where: { $0.id == term.id }) else { return }
            let key = SchoolCalendar.key(target)
            var rules = next.terms[index].dayOverrides ?? [:]
            guard remove || !rules.values.contains(key) else {
                throw ScheduleIssue.message("该日期已用作补班来源，请先撤销对应补班。")
            }
            if remove { rules.removeValue(forKey: key) }
            else if let source {
                let sourceKey = SchoolCalendar.key(source)
                guard sourceKey != key, rules[sourceKey] == nil else {
                    throw ScheduleIssue.message("请选择不同的一天作为课表来源，该日期须使用原本的课表。")
                }
                rules[key] = sourceKey
            } else { rules[key] = "" }
            try saveCheckpoint()
            next.terms[index].dayOverrides = rules
        }
    }

    func skip(_ item: TaskOccurrence) -> Bool {
        update { next in
            var progress = next.progress[item.id] ?? TaskProgress()
            progress.skipped = true
            next.progress[item.id] = progress
        }
    }

    func testNotification() {
        Task {
            do {
                try await reminders.scheduleTest()
                lastTestNotification = .now
            } catch { self.error = error.localizedDescription }
            notificationStatus = await reminders.status()
        }
    }

    func restoreBackup(_ snapshot: AevumData) -> Bool {
        do { try saveCheckpoint() }
        catch { self.error = "无法保存还原点。\(error.localizedDescription)"; return false }
        guard update({ $0 = snapshot }) else { return false }
        try? WidgetBridge.invalidateSnapshot()
        completionUndo = nil
        return true
    }

    func saveCourse(_ course: Course) -> Bool {
        let result = update { next in
            var value = course
            if !next.courses.contains(where: { $0.id == course.id }) { value.assignedTint = nil }
            replace(value, in: &next.courses)
            guard !ScheduleEngine.occurrences(of: value, in: next).isEmpty else {
                throw ScheduleIssue.message("没有可上课的日期，请核对周次和停课安排。")
            }
        }
        if result { AppFeedback.success() }
        if result, course.reminder != nil, notificationStatus == .notDetermined { authorizeNotifications() }
        return result
    }

    func saveTask(_ task: StudentTask) -> Bool {
        let result = update { next in
            if task.isExam == true, let end = task.examEnd,
               task.time.map({ SchoolCalendar.minutes(end) <= $0 }) ?? true {
                throw ScheduleIssue.message("结束时间须晚于开考时间。")
            }
            if let previous = next.tasks.first(where: { $0.id == task.id }),
               previous.courseLink?.originalDay != nil || task.courseLink?.originalDay != nil ||
               (previous.repeatRule == .none && task.repeatRule == .none && previous.due != task.due) {
                let oldKey = TaskOccurrence.key(task.id, previous.due)
                let newKey = TaskOccurrence.key(task.id, task.due)
                if var progress = next.progress.removeValue(forKey: oldKey) {
                    if task.courseLink?.originalDay == nil {
                        progress.destination = nil
                        progress.completionTime = nil
                    } else if progress.completed && progress.destination == nil {
                        progress.destination = previous.due
                        progress.completionTime = previous.time
                    }
                    next.progress[newKey] = progress
                }
            }
            if task.isExam == true {
                let key = TaskOccurrence.key(task.id, task.due)
                if var progress = next.progress[key] {
                    progress.skipped = nil
                    progress.destination = nil
                    progress.completionTime = nil
                    next.progress[key] = progress
                }
            }
            replace(task, in: &next.tasks)
        }
        if result { AppFeedback.success() }
        if result, task.notify, notificationStatus == .notDetermined { authorizeNotifications() }
        return result
    }

    func saveTerm(_ term: Term, select: Bool) -> Bool {
        update { next in
            let previous = next.terms.first { $0.id == term.id }
            let courses = next.courses.filter { $0.termID == term.id }
            let ids = Set(courses.map(\.id))
            guard !courses.contains(where: { $0.lastPeriod > term.periods.count }),
                  !next.changes.contains(where: { ids.contains($0.courseID) && $0.lastPeriod > term.periods.count })
            else { throw DataValidation.periodsInUse }
            for index in next.courses.indices where next.courses[index].termID == term.id {
                var course = next.courses[index]
                if let previous, term.weeks < previous.weeks,
                   !(1...term.weeks).contains(where: {
                       course.pattern.includes($0, first: course.firstWeek, last: course.lastWeek, selection: course.selectedWeeks)
                   }) {
                    throw ScheduleIssue.message("缩短后「\(course.name)」没有有效周次，请先调整课程。")
                }
                course.lastWeek = min(course.lastWeek, term.weeks)
                course.selectedWeeks = course.selectedWeeks.filter { $0 <= term.weeks }
                if course.pattern == .selected && course.selectedWeeks.isEmpty {
                    throw ScheduleIssue.message("有指定周次的课程全部落在新学期范围之外。请先调整课程周次。")
                }
                next.courses[index] = course
            }
            if let previous, previous != term, !courses.isEmpty { try saveCheckpoint() }
            replace(term, in: &next.terms)
            if select { next.settings.activeTermID = term.id }
        }
    }

    func importSharedTerm(_ term: Term, courses: [Course], changes: [CourseChange]) -> Bool {
        let result = update { next in
            guard !courses.isEmpty, !next.terms.contains(where: { $0.id == term.id }),
                  courses.allSatisfy({ $0.termID == term.id && $0.attachment == nil && $0.resourceURL == nil }) else {
                throw ScheduleIssue.message("课表文件无效，请让对方重新分享。")
            }
            try DataValidation.check(AevumData(terms: [term], courses: courses, changes: changes))
            try saveCheckpoint()
            next.terms.append(term)
            next.courses += courses
            next.changes += changes
            next.settings.activeTermID = term.id
        }
        if result { AppFeedback.success() }
        return result
    }

    func importPDF(_ records: [PDFCourseRecord], selecting selection: Set<UUID>,
                   choices: [UUID: PDFImportChoice], into destination: Term, createTerm: Bool, prepared: PDFImportPlan? = nil) throws -> PDFImportPlan {
        guard let repository else { throw ScheduleIssue.message("请等待本地课表加载完成。") }
        var next = data
        let term: Term
        if createTerm {
            guard !next.terms.contains(where: { $0.name == destination.name }) else {
                throw ScheduleIssue.message("已存在同名学期。请选用现有学期，或给新学期一个不同名称。")
            }
            term = destination
        } else {
            guard let existing = next.terms.first(where: { $0.id == destination.id }) else {
                throw ScheduleIssue.message("找不到目标学期，请重新选择。")
            }
            term = existing
        }
        let plan = prepared ?? PDFImportPlan(records: records, selecting: selection, choices: choices, destination: term, data: next)
        guard plan.incompatible.isDisjoint(with: selection) else {
            throw ScheduleIssue.message("所选记录超出目标学期的周次或节次范围。")
        }
        guard plan.unresolved.isEmpty else {
            throw ScheduleIssue.message("请确认同名课程要新增还是更新。")
        }
        guard plan.count > 0 else {
            throw ScheduleIssue.message("没有可导入的课程变更。")
        }
        if createTerm { next.terms.append(term) }
        next.courses += plan.courses
        for course in plan.updates { replace(course, in: &next.courses) }
        next.settings.activeTermID = term.id
        if let index = next.terms.firstIndex(where: { $0.id == term.id }) { next.terms[index].archived = false }
        try DataValidation.check(next)
        try saveCheckpoint()
        try persist(next, using: repository)
        refresh()
        return plan
    }

    func courseConflicts(_ course: Course) -> String? {
        guard let term = data.terms.first(where: { $0.id == course.termID }) else { return nil }
        var proposed = data
        proposed.settings.activeTermID = term.id
        replace(course, in: &proposed.courses)
        let scheduledDates = (0..<term.weeks).map {
            SchoolCalendar.add($0 * 7 + course.weekday - 1, to: term.startDate)
        }
        let adjustedDates = proposed.changes.filter { $0.courseID == course.id && $0.kind != .cancel }
            .compactMap { SchoolCalendar.date($0.destination) }
        let overrideDates = (term.dayOverrides ?? [:]).keys.compactMap(SchoolCalendar.date)
        return ScheduleEngine.conflicts(for: course.id, in: proposed, dates: scheduledDates + adjustedDates + overrideDates)
    }

    func changeConflicts(_ change: CourseChange) -> String? {
        guard change.kind != .cancel, let destination = SchoolCalendar.date(change.destination),
              let course = data.courses.first(where: { $0.id == change.courseID }) else { return nil }
        var proposed = data
        proposed.settings.activeTermID = course.termID
        Self.apply(change, to: &proposed)
        return ScheduleEngine.conflicts(for: course.id, in: proposed, dates: [destination], changeID: change.id)
    }

    func saveChange(_ change: CourseChange) -> Bool {
        update { Self.apply(change, to: &$0) }
    }

    private static func apply(_ change: CourseChange, to data: inout AevumData) {
        if change.kind != .extra {
            data.changes.removeAll {
                $0.id != change.id && $0.courseID == change.courseID && $0.original == change.original && $0.kind != .extra
            }
        }
        replace(change, in: &data.changes)
    }

    func importedScheduleDate() -> Date? {
        guard let term = data.activeTerm else { return nil }
        let today = SchoolCalendar.day(.now)
        let courses = data.courses.filter { $0.termID == term.id }
        let dates = courses.flatMap { ScheduleEngine.occurrences(of: $0, in: data).map(\.date) }
        return dates.filter { $0 >= today }.min() ?? dates.max() ?? term.startDate
    }

    func clearDeletionNotice(_ id: UUID) {
        if latestDeletion?.id == id { latestDeletion = nil }
    }

    private func deleteWithNotice(_ operation: (inout AevumData) throws -> Void) -> Bool {
        let count = data.trash.count
        guard update(operation) else { return false }
        if data.trash.count > count { latestDeletion = data.trash.last; AppFeedback.destructive() }
        return true
    }

    // Freeze the actual due date before a course disappears. Keep the original
    // record for undo, but never overwrite a later edit when restoring.
    private static func handleLinks(_ ids: Set<UUID>, deleting: Bool, in next: inout AevumData, item: inout DeletedItem) {
        let tasks = next.tasks.filter { task in task.courseLink.map { ids.contains($0.courseID) } == true }
        guard !tasks.isEmpty else { return }
        if deleting { item.relatedTasks = tasks } else { item.retainedTasks = tasks }
        for task in tasks {
            if deleting {
                let records = next.progress.filter { $0.key.hasPrefix(task.id.uuidString + "/") }
                item.progress.merge(records) { _, new in new }
                for key in records.keys { next.progress.removeValue(forKey: key) }
                next.tasks.removeAll { $0.id == task.id }
            } else if let index = next.tasks.firstIndex(where: { $0.id == task.id }) {
                var fixed = task
                fixed.courseLink = nil
                if task.courseLink?.originalDay != nil, let deadline = ScheduleEngine.effectiveDeadline(task, data: next) {
                    fixed.time = SchoolCalendar.minutes(deadline)
                    let key = TaskOccurrence.key(task.id, task.due)
                    var record = next.progress[key] ?? TaskProgress()
                    record.destination = SchoolCalendar.key(deadline)
                    next.progress[key] = record
                }
                next.tasks[index] = fixed
            }
        }
    }

    func delete(_ course: Course, includingTasks: Bool = false) -> Bool {
        deleteWithNotice { next in
            guard next.courses.contains(where: { $0.id == course.id }) else { return }
            let changes = next.changes.filter { $0.courseID == course.id }
            if includingTasks { try saveCheckpoint() }
            var item = DeletedItem(course: course, changes: changes)
            Self.handleLinks([course.id], deleting: includingTasks, in: &next, item: &item)
            next.trash.append(item)
            next.courses.removeAll { $0.id == course.id }
            next.changes.removeAll { $0.courseID == course.id }
        }
    }

    func delete(_ task: StudentTask) -> Bool {
        deleteWithNotice { next in
            guard next.tasks.contains(where: { $0.id == task.id }) else { return }
            let progress = next.progress.filter { $0.key.hasPrefix(task.id.uuidString + "/") }
            next.trash.append(DeletedItem(task: task, progress: progress))
            next.tasks.removeAll { $0.id == task.id }
            for key in progress.keys { next.progress.removeValue(forKey: key) }
        }
    }

    func delete(_ term: Term, includingTasks: Bool = false) -> Bool {
        let count = data.trash.count
        let saved = update { next in
            guard let saved = next.terms.first(where: { $0.id == term.id }) else { return }
            let courses = next.courses.filter { $0.termID == term.id }
            let ids = Set(courses.map(\.id))
            let changes = next.changes.filter { ids.contains($0.courseID) }
            try saveCheckpoint()
            var item = DeletedItem(semester: DeletedTerm(term: saved, courses: courses, changes: changes))
            Self.handleLinks(ids, deleting: includingTasks, in: &next, item: &item)
            next.trash.append(item)
            next.changes.removeAll { ids.contains($0.courseID) }
            next.courses.removeAll { $0.termID == term.id }
            next.terms.removeAll { $0.id == term.id }
            if next.terms.allSatisfy({ $0.archived == true }) { next.terms.append(.initial()) }
            if next.settings.activeTermID == term.id { next.settings.activeTermID = next.activeTerm?.id }
        }
        if saved && data.trash.count > count { latestDeletion = data.trash.last; AppFeedback.destructive() }
        return saved
    }

    func deletePermanently(_ id: UUID) -> Bool {
        update { next in
            next.trash.removeAll { $0.id == id }
        }
    }

    func restore(_ item: DeletedItem) -> Bool {
        update { next in
            guard next.trash.contains(where: { $0.id == item.id }) else { return }
            if let semester = item.semester {
                guard !next.terms.contains(where: { $0.id == semester.term.id }) else {
                    throw ScheduleIssue.message("此学期已存在。")
                }
                next.terms.append(semester.term)
                next.courses += semester.courses
                next.changes += semester.changes
                next.settings.activeTermID = semester.term.id
            } else if var course = item.course, let term = next.terms.first(where: { $0.id == course.termID }) {
                course.firstWeek = min(course.firstWeek, term.weeks)
                course.lastWeek = min(course.lastWeek, term.weeks)
                course.selectedWeeks = course.selectedWeeks.filter { $0 <= term.weeks }
                guard course.lastPeriod <= term.periods.count,
                      item.changes.allSatisfy({ $0.lastPeriod <= term.periods.count }) else {
                    throw DataValidation.periodsInUse
                }
                if course.pattern == .selected && course.selectedWeeks.isEmpty {
                    throw ScheduleIssue.message("学期周数已缩短。请先恢复对应学期的周次，再恢复课程。")
                }
                replace(course, in: &next.courses)
                for change in item.changes { replace(change, in: &next.changes) }
            } else if let task = item.task {
                replace(task, in: &next.tasks)
                next.progress.merge(item.progress) { current, _ in current }
            } else {
                throw ScheduleIssue.message("找不到这门课程原来的学期。如果学期还在最近删除里，请先恢复学期。")
            }
            for task in item.relatedTasks ?? [] {
                guard !next.tasks.contains(where: { $0.id == task.id }) else { throw DataValidation.invalid }
                next.tasks.append(task)
            }
            if item.relatedTasks != nil { next.progress.merge(item.progress) { current, _ in current } }
            for original in item.retainedTasks ?? [] {
                guard let index = next.tasks.firstIndex(where: { $0.id == original.id }) else { continue }
                var frozen = original
                frozen.courseLink = nil
                let key = TaskOccurrence.key(original.id, original.due)
                if original.courseLink?.originalDay != nil,
                   let deadline = ScheduleEngine.effectiveDeadline(original, data: next) {
                    frozen.time = SchoolCalendar.minutes(deadline)
                    guard next.progress[key]?.destination == SchoolCalendar.key(deadline) else { continue }
                }
                guard next.tasks[index] == frozen else { continue }
                next.tasks[index] = original
                if original.courseLink?.originalDay != nil, next.progress[key]?.completed != true {
                    next.progress[key]?.destination = nil
                }
            }
            next.trash.removeAll { $0.id == item.id }
        }
    }

    @discardableResult
    func toggle(_ item: TaskOccurrence, on date: Date) -> Bool {
        let previous = data.progress[item.id]
        let saved = update { next in
            var progress = next.progress[item.id] ?? TaskProgress()
            progress.completed.toggle()
            if item.task.courseLink?.originalDay != nil {
                progress.destination = progress.completed ? SchoolCalendar.key(date) : nil
                progress.completionTime = progress.completed ? item.task.time : nil
            } else if item.carried { progress.destination = SchoolCalendar.key(date) }
            next.progress[item.id] = progress
        }
        if saved, let progress = data.progress[item.id], progress.completed {
            latestDeletion = nil
            completionUndo = CompletedAction(key: item.id, previous: previous, saved: progress)
            AppFeedback.completed()
        }
        return saved
    }

    func clearCompletion(_ id: UUID) {
        if completionUndo?.id == id { completionUndo = nil }
    }

    func undoCompletion(_ action: CompletedAction) {
        guard completionUndo?.id == action.id, data.progress[action.key] == action.saved else { return }
        if update({ $0.progress[action.key] = action.previous }) { completionUndo = nil }
    }

    func toggleStep(_ id: UUID, for item: TaskOccurrence) {
        guard data.tasks.contains(where: { $0.id == item.task.id && $0.subtasks.contains { $0.id == id } }) else { return }
        var progress = data.progress[item.id] ?? TaskProgress()
        if progress.checked.remove(id) == nil { progress.checked.insert(id) }
        if checklistBase == nil { checklistBase = data.progress }
        data.progress[item.id] = progress
        if completionUndo?.key == item.id { completionUndo = nil }
        checklistSave?.cancel()
        checklistSave = Task {
            do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
            flushChecklist()
        }
    }

    func flushChecklist() {
        guard let base = checklistBase, let repository else { return }
        checklistSave?.cancel()
        checklistSave = nil
        checklistBase = nil
        guard data.progress != base else { return }
        do {
            try DataValidation.check(data)
            try repository.save(data)
        } catch {
            data.progress = base
            self.error = "未能保存子任务，已恢复上次保存的状态。请检查设备可用空间后重试。"
        }
    }

    func postpone(_ item: TaskOccurrence, to date: Date) -> Bool {
        update { next in
            var progress = next.progress[item.id] ?? TaskProgress()
            guard !progress.completed, item.task.courseLink?.originalDay == nil else { return }
            if item.task.isExam == true {
                throw ScheduleIssue.message("请编辑考试日期，而不是顺延考试。")
            }
            let destination = SchoolCalendar.key(date)
            progress.destination = destination == item.original ? nil : destination
            next.progress[item.id] = progress
        }
    }

    func refreshWidget() {
        guard ready, !isRefreshingWidget else { return }
        isRefreshingWidget = true
        refresh()
    }

    private func refresh() {
        refreshTask?.cancel()
        refreshTask = Task {
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled, let repository else { return }
            do {
                let sharing = await Task.detached(priority: .utility) { WidgetSharing.current }.value
                guard !Task.isCancelled else { return }
                guard sharing.container != nil else { throw WidgetBridge.MissingSharedContainer() }
                let sourceProgress = data.progress
                let completed = WidgetBridge.pending()
                var next = data
                if !completed.isEmpty {
                    for (_, change) in completed {
                        guard let id = UUID(uuidString: String(change.occurrence.prefix(36))),
                              let origin = SchoolCalendar.date(String(change.occurrence.suffix(10))),
                              let day = SchoolCalendar.date(change.displayDay),
                              let task = next.tasks.first(where: { $0.id == id }) else { continue }
                        guard TaskOccurrence.key(id, SchoolCalendar.key(origin)) == change.occurrence,
                              let item = ScheduleEngine.tasks(on: day, in: next, today: day, only: id)
                                .first(where: { $0.id == change.occurrence && !$0.progress.completed }) else { continue }
                        guard item.progress.skipped != true,
                              change.matchesTask(title: item.task.title, time: item.task.time.map(SchoolCalendar.clock)) else { continue }
                        var progress = item.progress
                        if task.courseLink?.originalDay != nil {
                            progress.destination = change.displayDay
                            progress.completionTime = item.task.time
                        } else {
                            guard task.occurs(on: origin) else { continue }
                            if progress.destination == nil && origin != day { progress.destination = change.displayDay }
                        }
                        progress.completed = true
                        next.progress[change.occurrence] = progress
                    }
                }
                let snapshot = next
                let now = Date.now
                let days = await Task.detached(priority: .utility) {
                    Self.widgetDays(from: snapshot, now: now)
                }.value
                guard !Task.isCancelled else { return }
                if !completed.isEmpty && data.progress != sourceProgress {
                    refresh()
                    return
                }
                if !completed.isEmpty { try persist(next, using: repository) }
                try WidgetBridge.write(days, acknowledging: completed)
                try WidgetBridge.writePreferences(.init(appearance: snapshot.settings.widgetAppearance?.rawValue,
                    hideDetails: snapshot.settings.privateLockScreen == true,
                    canCompleteUntil: Int.max, weekAllowed: true))
                lastWidgetWrite = now
                widgetStatus = "已写入 · " + now.formatted(date: .omitted, time: .shortened)
                WidgetCenter.shared.reloadTimelines(ofKind: WidgetBridge.kind)
                WidgetCenter.shared.reloadTimelines(ofKind: WidgetBridge.weekKind)
            } catch is WidgetBridge.MissingSharedContainer {
                widgetStatus = WidgetSharing.current.issue?.rawValue ?? "共享容器不可用"
            } catch {
                widgetStatus = "刷新失败：\(error.localizedDescription)"
            }
            isRefreshingWidget = false
            await reminders.reconcile(data)
            guard !Task.isCancelled else { return }
            let date = await reminders.nextScheduled()
            let warning = await reminders.warning
            guard !Task.isCancelled else { return }
            nextReminder = date
            reminderWarning = warning
        }
    }
    private nonisolated static func widgetDays(from data: AevumData, now: Date) -> [WidgetDay] {
        let linkedDeadlines = ScheduleEngine.linkedDeadlines(in: data)
        return (-6..<9).map { offset in
            let day = SchoolCalendar.add(offset, to: now)
            let key = SchoolCalendar.key(day)
            let courses = ScheduleEngine.courses(on: day, in: data)
            let allTasks = ScheduleEngine.tasks(on: day, in: data, today: now, linkedDeadlines: linkedDeadlines)
            let colors = ScheduleEngine.automaticTints(courses: courses, tasks: allTasks)
            let classes = courses.map { item in
                let roomChanged = item.room != item.course.room && !item.room.isEmpty
                let scheduleChange: WidgetRow.ScheduleChange?
                if item.change?.kind == .extra {
                    scheduleChange = .extra
                } else if item.substituteSourceID != nil || (item.change?.kind == .move &&
                    (item.change?.original != key || item.first.number != item.course.firstPeriod ||
                     item.last.number != item.course.lastPeriod)) {
                    scheduleChange = .moved
                } else {
                    scheduleChange = nil
                }
                return WidgetRow(id: item.id, title: item.course.name, subtitle: item.room,
                          time: SchoolCalendar.clock(item.start),
                          tint: (colors[.course(item.id)] ?? item.course.tint).rawValue, task: false,
                          endTime: SchoolCalendar.clock(item.end), firstPeriod: item.first.number,
                          lastPeriod: item.last.number, featured: item.course.widgetFeatured,
                          scheduleChange: scheduleChange, roomChanged: roomChanged ? true : nil)
            }
            let tasks = allTasks.filter { !$0.progress.completed }.map { item in
                let dueDay = item.carried && item.progress.destination == nil
                    ? SchoolCalendar.date(item.original) ?? day : day
                let deadline = item.task.time.map { SchoolCalendar.time($0, on: dueDay) }
                    ?? SchoolCalendar.add(1, to: dueDay)
                return WidgetRow(id: item.id, title: item.task.title, subtitle: "", time: item.task.time.map(SchoolCalendar.clock),
                                 tint: (colors[.task(item.id)] ?? item.task.tint)?.rawValue ?? "", task: true,
                                 taskDeadline: deadline)
            }
            let rows = (classes + tasks).enumerated().sorted {
                ($0.element.time ?? "99:99", $0.offset) < ($1.element.time ?? "99:99", $1.offset)
            }.map(\.element)
            return WidgetDay(date: day, dateKey: key, rows: rows, week: data.activeTerm?.week(on: day),
                             termEnded: data.activeTerm.map { day >= SchoolCalendar.add($0.weeks * 7, to: $0.startDate) },
                             completedTasks: allTasks.filter(\.progress.completed).count)
        }
    }

}

private func replace<Item: Identifiable>(_ new: Item, in collection: inout [Item]) {
    if let index = collection.firstIndex(where: { $0.id == new.id }) {
        collection[index] = new
    } else {
        collection.append(new)
    }
}

enum ScheduleIssue: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self { case .message(let detail): detail }
    }
}

extension AevumModel {
    func startClassActivity(_ event: CourseOccurrence) {
        let end = SchoolCalendar.time(event.end, on: event.date)
        guard !isChangingClassActivity, event.startDate <= .now, .now < end else { return }
        guard WidgetSharing.current.extensionAvailable else {
            error = WidgetSharing.current.issue?.help
            return
        }
        guard Bundle.main.infoDictionary?["NSSupportsLiveActivities"] as? Bool == true else {
            error = "当前安装包缺少实时活动配置，请保留原版配置重新签名。"
            return
        }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            error = "请在系统设置中允许 Aevum 使用实时活动。"
            return
        }
        isChangingClassActivity = true
        Task {
            defer { isChangingClassActivity = false }
            trackClassActivity(nil)
            await Self.finishClassActivities()
            guard .now < end else { return }
            do {
                let hidden = data.settings.privateLockScreen == true
                let attributes = ClassActivityAttributes(title: hidden ? "正在上课" : event.course.name,
                                                         room: hidden ? "" : event.room,
                                                         time: SchoolCalendar.clock(event.start) + "–" + SchoolCalendar.clock(event.end),
                                                         occurrenceID: event.id, start: event.startDate)
                let state = ClassActivityAttributes.ContentState(end: end)
                let activity = try Activity.request(attributes: attributes,
                                                    content: ActivityContent(state: state, staleDate: end))
                trackClassActivity(activity)
            } catch {
                self.error = "无法开始上课实时活动。\(error.localizedDescription)"
            }
        }
    }

    func endClassActivity() {
        guard !isChangingClassActivity else { return }
        isChangingClassActivity = true
        Task {
            await Self.finishClassActivities()
            trackClassActivity(nil)
            isChangingClassActivity = false
        }
    }

    private func trackClassActivity(_ activity: Activity<ClassActivityAttributes>?) {
        guard activeClassActivity?.id != activity?.id else { return }
        classActivityExpiryTask?.cancel()
        classActivityObservation?.cancel()
        activeClassActivity = activity
        guard let activity else { return }
        let end = activity.content.state.end
        classActivityExpiryTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(max(0, end.timeIntervalSinceNow))) }
            catch { return }
            guard let self, !Task.isCancelled, activeClassActivity?.id == activity.id else { return }
            endClassActivity()
        }
        classActivityObservation = Task { [weak self] in
            for await state in activity.activityStateUpdates {
                guard let self, !Task.isCancelled, activeClassActivity?.id == activity.id else { return }
                if state == .ended || state == .dismissed {
                    trackClassActivity(nil)
                    return
                }
            }
        }
    }

    private static func finishClassActivities(expiredOnly: Bool = false, exposingDetailsOnly: Bool = false) async {
        for activity in Activity<ClassActivityAttributes>.activities {
            if exposingDetailsOnly && activity.attributes.title == "正在上课" && activity.attributes.room.isEmpty { continue }
            let end = activity.content.state.end
            guard !expiredOnly || end <= .now else { continue }
            await activity.end(ActivityContent(state: .init(end: end, ended: true), staleDate: nil), dismissalPolicy: .immediate)
        }
    }
}
