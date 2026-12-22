import Foundation

enum ScheduleEngine {
    enum TintKey: Hashable {
        case course(String), task(String)

        fileprivate var id: String {
            switch self {
            case .course(let id), .task(let id): id
            }
        }
    }

    static func courseTint(_ course: Course) -> CourseTint {
        guard course.automaticTint == true || course.tint == .graphite else { return course.tint }
        if let color = course.assignedTint { return color }
        let seed = course.id.uuidString.utf8.reduce(UInt32(0)) { ($0 &* 31) &+ UInt32($1) }
        return CourseTint.selectable[Int(seed) % CourseTint.selectable.count]
    }

    // Allocate once, preserving previous choices even when individual lessons move.
    static func assignCourseColors(_ data: inout AevumData) {
        var used: [UUID: [Int: Set<CourseTint>]] = [:]
        var pending: [Int] = []
        for (i, c) in data.courses.enumerated() {
            if (c.automaticTint == true || c.tint == .graphite) && c.assignedTint == nil {
                pending.append(i)
            } else {
                used[c.termID, default: [:]][c.weekday, default: []].insert(courseTint(c))
            }
        }
        for i in pending {
            let c = data.courses[i]
            let taken = used[c.termID]?[c.weekday] ?? []
            let preferred = courseTint(c)
            let chosen = taken.contains(preferred) ? CourseTint.selectable.first { !taken.contains($0) } ?? preferred : preferred
            data.courses[i].assignedTint = chosen
            used[c.termID, default: [:]][c.weekday, default: []].insert(chosen)
        }
    }

    static func automaticTints(courses: [CourseOccurrence], tasks: [TaskOccurrence]) -> [TintKey: CourseTint] {
        let slots = courses.map {
            (key: TintKey.course($0.id), minute: $0.start, fixed: Optional(courseTint($0.course)))
        } + tasks.map {
            (key: TintKey.task($0.id), minute: $0.task.time ?? 1440,
             fixed: $0.task.automaticTint == true || $0.task.tint == .graphite ? nil : $0.task.tint)
        }
        let ordered = slots.enumerated()
            .sorted { ($0.element.minute, $0.offset) < ($1.element.minute, $1.offset) }
            .map(\.element)
        let palette = CourseTint.selectable
        var used = Set(ordered.compactMap(\.fixed))
        var previous: CourseTint?
        var result: [TintKey: CourseTint] = [:]

        for (index, slot) in ordered.enumerated() {
            if let fixed = slot.fixed {
                result[slot.key] = fixed
                previous = fixed
                continue
            }

            let nextFixed = index + 1 < ordered.count ? ordered[index + 1].fixed : nil
            let unused = palette.filter { !used.contains($0) }
            let available = unused.isEmpty ? palette.filter { $0 != previous && $0 != nextFixed } : unused
            // Keep the choice varied but repeatable across the calendar and the widget.
            let seed = slot.key.id.utf8.reduce(UInt32(0)) { ($0 &* 31) &+ UInt32($1) }
            let start = Int(seed % UInt32(palette.count))
            let chosen = (palette[start...] + palette[..<start]).first { available.contains($0) } ?? available[0]
            result[slot.key] = chosen
            used.insert(chosen)
            previous = chosen
        }
        return result
    }

    static func courses(on date: Date, in data: AevumData) -> [CourseOccurrence] {
        guard let term = data.activeTerm else { return [] }
        let changes = Dictionary(grouping: data.changes, by: \.courseID)
        return data.courses.filter { $0.termID == term.id }.flatMap { course in
            effectiveOccurrences(of: course, term: term, on: date, edits: changes[course.id, default: []])
        }.sorted { ($0.start, $0.end, $0.course.name, $0.id) < ($1.start, $1.end, $1.course.name, $1.id) }
    }

    private static func effectiveOccurrences(of course: Course, term: Term, on date: Date,
                                             edits: [CourseChange]) -> [CourseOccurrence] {
        allOccurrences(of: course, term: term, on: date, edits: edits)
            .filter { course.removedOccurrences?.contains($0.id) != true }
    }

    private static func allOccurrences(of course: Course, term: Term, on date: Date,
                                       edits: [CourseChange]) -> [CourseOccurrence] {
        let key = SchoolCalendar.key(date)
        guard let source = term.dayOverrides?[key] else {
            return occurrences(of: course, term: term, on: date, edits: edits)
        }
        guard let sourceDay = SchoolCalendar.date(source) else { return [] }
        let adjusted = edits.filter { $0.kind != .cancel && $0.destination == key }
            .compactMap { occurrence(course, term: term, date: date, change: $0) }
        guard !edits.contains(where: { $0.kind != .extra && $0.original == key }) else { return adjusted }
        let borrowed = occurrences(of: course, term: term, on: sourceDay, edits: edits).filter { course.removedOccurrences?.contains($0.id) != true }.map { event in
            CourseOccurrence(course: course, date: date, first: event.first, last: event.last,
                             room: event.room, change: nil, substituteSourceID: event.id)
        }
        return adjusted + borrowed
    }

    private static func occurrences(of course: Course, term: Term, on date: Date,
                                    edits: [CourseChange]) -> [CourseOccurrence] {
        let day = SchoolCalendar.key(date)
        var result = edits.filter { $0.kind != .cancel && $0.destination == day }
            .compactMap { occurrence(course, term: term, date: date, change: $0) }
        if let week = term.week(on: date), course.weekday == SchoolCalendar.weekday(date),
           course.pattern.includes(week, first: course.firstWeek, last: course.lastWeek,
                                   selection: course.selectedWeeks),
           !edits.contains(where: { $0.kind != .extra && $0.original == day }),
           let regular = occurrence(course, term: term, date: date, change: nil) {
            result.append(regular)
        }
        return result
    }

    static func occurrences(of course: Course, in data: AevumData) -> [CourseOccurrence] {
        guard let term = data.terms.first(where: { $0.id == course.termID }) else { return [] }
        let changes = data.changes.filter { $0.courseID == course.id }
        guard course.firstWeek >= 1, course.lastWeek >= course.firstWeek, course.lastWeek <= 52 else { return [] }
        let regularDays = (course.firstWeek...course.lastWeek).map {
            SchoolCalendar.add(($0 - 1) * 7 + course.weekday - 1, to: term.startDate)
        }
        let adjustedDays = changes.filter { $0.kind != .cancel }.compactMap { SchoolCalendar.date($0.destination) }
        let overrideDays = (term.dayOverrides ?? [:]).keys.compactMap(SchoolCalendar.date)
        let dates = Set(regularDays + adjustedDays + overrideDays)
        return dates.sorted().flatMap { day in
            effectiveOccurrences(of: course, term: term, on: day, edits: changes)
                .sorted { ($0.start, $0.end, $0.id) < ($1.start, $1.end, $1.id) }
        }
    }

    static func occurrence(of course: Course, on date: Date, id: String, in data: AevumData) -> CourseOccurrence? {
        guard let term = data.terms.first(where: { $0.id == course.termID }) else { return nil }
        let edits = data.changes.filter { $0.courseID == course.id }
        if let event = effectiveOccurrences(of: course, term: term, on: date, edits: edits).first(where: { $0.id == id }) {
            return event
        }
        let day = SchoolCalendar.key(date)
        return edits.lazy.filter { $0.kind == .cancel && $0.original == day }
            .compactMap { cancelledOccurrence(of: course, term: term, on: date, change: $0) }
            .first { $0.id == id }
    }

    static func nextCourse(_ course: Course, in data: AevumData, from now: Date = .now) -> CourseOccurrence? {
        occurrences(of: course, in: data).first { $0.startDate >= now }
    }

    static func link(_ occurrence: CourseOccurrence) -> TaskCourseLink {
        let change = occurrence.change
        return TaskCourseLink(courseID: occurrence.course.id,
                              originalDay: change?.kind == .move ? change?.original : SchoolCalendar.key(occurrence.date),
                              extraID: change?.kind == .extra ? change?.id : nil)
    }

    static func linkedDeadline(_ link: TaskCourseLink, in data: AevumData) -> Date? {
        guard let key = link.originalDay, let originalDate = SchoolCalendar.date(key),
              let course = data.courses.first(where: { $0.id == link.courseID }) else { return nil }
        let events = occurrences(of: course, in: data)
        let exact = events.first { item in
            if let extraID = link.extraID { return item.change?.id == extraID }
            if let change = item.change { return change.kind == .move && change.original == key }
            return item.date == originalDate
        }
        let event = exact ?? events.first { $0.date >= originalDate }
        return event?.startDate.addingTimeInterval(-Double(link.leadMinutes * 60))
    }

    static func effectiveDeadline(_ task: StudentTask, data: AevumData) -> Date? {
        let progress = data.progress[TaskOccurrence.key(task.id, task.due)]
        if let link = task.courseLink, link.originalDay != nil, progress?.completed != true,
           let actual = linkedDeadline(link, in: data) { return actual }
        guard let day = SchoolCalendar.date(progress?.destination ?? task.due) else { return nil }
        if task.automaticCarry, task.repeatRule == .none, progress?.destination == nil,
           progress?.completed != true, day < SchoolCalendar.day(.now) {
            return SchoolCalendar.time(task.time ?? 0, on: .now)
        }
        return SchoolCalendar.time(progress?.completionTime ?? task.time ?? 0, on: day)
    }

    static func deadlineLabel(_ task: StudentTask, data: AevumData) -> String {
        if task.repeatRule != .none {
            return task.repeatRule == .interval ? "每隔 \(task.interval) 天" : task.repeatRule.title
        }
        guard let day = effectiveDeadline(task, data: data) else { return "日期待确认" }
        let key = SchoolCalendar.key(day)
        let time = task.time != nil || task.courseLink?.originalDay != nil
        return time ? key + " " + SchoolCalendar.clock(SchoolCalendar.minutes(day)) : key
    }

    static func linkedDeadlines(in data: AevumData) -> [UUID: Date] {
        var deadlines: [UUID: Date] = [:]
        for task in data.tasks {
            guard let link = task.courseLink, link.originalDay != nil else { continue }
            deadlines[task.id] = linkedDeadline(link, in: data)
        }
        return deadlines
    }

    static func conflicts(for courseID: UUID, in data: AevumData, dates: [Date],
                          changeID: UUID? = nil) -> String? {
        guard let term = data.activeTerm else { return nil }
        var matches: [Conflict: Set<String>] = [:]
        for date in Set(dates.map(SchoolCalendar.day)).sorted() {
            let events = courses(on: date, in: data)
            for candidate in events where candidate.course.id == courseID {
                if let changeID, candidate.change?.id != changeID { continue }
                for other in events where other.id != candidate.id {
                    let first = max(candidate.first.number, other.first.number)
                    let last = min(candidate.last.number, other.last.number)
                    guard first <= last else { continue }
                    let key = Conflict(name: other.course.name, first: first, last: last)
                    let weekday = SchoolCalendar.weekdays[SchoolCalendar.weekday(date) - 1]
                    let when = term.week(on: date).map { "第 \($0) 周周\(weekday)" } ?? SchoolCalendar.key(date)
                    matches[key, default: []].insert(when)
                }
            }
        }
        guard !matches.isEmpty else { return nil }
        let rows = matches.sorted { ($0.key.name, $0.key.first, $0.key.last) < ($1.key.name, $1.key.first, $1.key.last) }
        let lines = rows.prefix(5).map { row in
            let when = row.value.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            let dates = when.prefix(6).joined(separator: "、") + (when.count > 6 ? "等 \(when.count) 次" : "")
            let range = row.key.first == row.key.last ? "\(row.key.first)" : "\(row.key.first)–\(row.key.last)"
            return "\(row.key.name) · 第 \(range) 节（\(dates)）"
        }
        return (lines + (rows.count > 5 ? ["还有 \(rows.count - 5) 组冲突。"] : [])).joined(separator: "\n")
    }

    struct WeeklyCourse: Identifiable {
        let occurrence: CourseOccurrence
        let isOtherWeek: Bool
        var id: String { occurrence.id }
        var isCancelled: Bool { occurrence.change?.kind == .cancel }
        var status: String? { isOtherWeek ? "非本周" : occurrence.displayChange?.title }
        var periods: ClosedRange<Int> { occurrence.first.number...occurrence.last.number }
    }

    static func cancelledCourses(on date: Date, in data: AevumData, termID: UUID? = nil) -> [CourseOccurrence] {
        guard let term = termID.flatMap({ id in data.terms.first { $0.id == id } }) ?? data.activeTerm else { return [] }
        let key = SchoolCalendar.key(date)
        let courses = Dictionary(uniqueKeysWithValues: data.courses.filter { $0.termID == term.id }.map { ($0.id, $0) })
        return data.changes.compactMap { change in
            guard change.kind == .cancel, change.original == key, let course = courses[change.courseID] else { return nil }
            return cancelledOccurrence(of: course, term: term, on: date, change: change)
        }
    }

    private static func cancelledOccurrence(of course: Course, term: Term, on date: Date,
                                            change: CourseChange) -> CourseOccurrence? {
        occurrence(course, term: term, date: date, change: nil).map {
            CourseOccurrence(course: course, date: date, first: $0.first, last: $0.last, room: $0.room, change: change)
        }
    }

    static func weeklyCourses(on date: Date, in data: AevumData) -> [WeeklyCourse] {
        let scheduled = courses(on: date, in: data)
        var items = (scheduled + cancelledCourses(on: date, in: data))
            .map { WeeklyCourse(occurrence: $0, isOtherWeek: false) }
        guard data.settings.showOtherWeeks == true, let term = data.activeTerm,
              term.dayOverrides?[SchoolCalendar.key(date)] == nil,
              let displayedWeek = term.week(on: date) else { return items }

        let changes = Dictionary(grouping: data.changes, by: \.courseID)
        let weekday = SchoolCalendar.weekday(date)
        let weekdayOffset = (weekday - SchoolCalendar.weekday(term.startDate) + 7) % 7
        let otherDates = (0..<term.weeks)
            .filter { $0 + 1 != displayedWeek }
            .sorted { (abs($0 + 1 - displayedWeek), $0) < (abs($1 + 1 - displayedWeek), $1) }
            .map { (week: $0 + 1, date: SchoolCalendar.add($0 * 7 + weekdayOffset, to: term.startDate)) }

        var seen = Set(items.map { WeeklySlot($0.occurrence) })
        for course in data.courses where course.termID == term.id {
            let edits = changes[course.id, default: []]
            if course.weekday == weekday,
               let alternative = otherDates.first(where: { candidate in
                   course.pattern.includes(candidate.week, first: course.firstWeek, last: course.lastWeek,
                                           selection: course.selectedWeeks)
                       && course.removedOccurrences?.contains(course.id.uuidString + "/" + SchoolCalendar.key(candidate.date)) != true
                       && !edits.contains { $0.kind != .extra && $0.original == SchoolCalendar.key(candidate.date) }
               }), let item = occurrence(course, term: term, date: alternative.date, change: nil),
               seen.insert(WeeklySlot(item)).inserted {
                items.append(WeeklyCourse(occurrence: item, isOtherWeek: true))
            }
            for change in edits where change.kind != .cancel && course.removedOccurrences?.contains(change.id.uuidString) != true {
                guard let otherDate = SchoolCalendar.date(change.destination),
                      let otherWeek = term.week(on: otherDate), otherWeek != displayedWeek,
                      SchoolCalendar.weekday(otherDate) == weekday,
                      let item = occurrence(course, term: term, date: otherDate, change: change),
                      seen.insert(WeeklySlot(item)).inserted else { continue }
                items.append(WeeklyCourse(occurrence: item, isOtherWeek: true))
            }
        }
        return items.sorted {
            ($0.periods.lowerBound, $0.periods.upperBound, $0.isOtherWeek ? 2 : $0.isCancelled ? 1 : 0, $0.occurrence.course.name, $0.id)
                < ($1.periods.lowerBound, $1.periods.upperBound, $1.isOtherWeek ? 2 : $1.isCancelled ? 1 : 0, $1.occurrence.course.name, $1.id)
        }
    }

    private struct WeeklySlot: Hashable {
        let course: UUID
        let first: Int
        let last: Int
        let room: String

        init(_ item: CourseOccurrence) {
            course = item.course.id
            first = item.first.number
            last = item.last.number
            room = item.room
        }
    }

    private struct Conflict: Hashable {
        let name: String
        let first: Int
        let last: Int
    }

    private static func occurrence(_ course: Course, term: Term, date: Date,
                                   change: CourseChange?) -> CourseOccurrence? {
        guard let first = term.periods.first(where: { $0.number == (change?.firstPeriod ?? course.firstPeriod) }),
              let last = term.periods.first(where: { $0.number == (change?.lastPeriod ?? course.lastPeriod) }) else {
            return nil
        }
        return CourseOccurrence(course: course, date: date, first: first, last: last,
                                room: change?.room ?? course.room, change: change)
    }

    static func tasks(on date: Date, in data: AevumData, today: Date = .now,
                      linkedDeadlines deadlines: [UUID: Date]? = nil, only taskID: UUID? = nil) -> [TaskOccurrence] {
        let key = SchoolCalendar.key(date)
        let todayKey = SchoolCalendar.key(today)
        let taskKey = taskID?.uuidString
        let progressKeys = data.progress.keys.lazy.filter { key in taskKey.map { key.hasPrefix($0) } ?? true }
        let progressByTask = Dictionary(grouping: progressKeys) { String($0.prefix(36)) }
        var result: [TaskOccurrence] = []
        for task in data.tasks where taskID == nil || task.id == taskID {
            if let link = task.courseLink, link.originalDay != nil {
                let progress = data.progress[TaskOccurrence.key(task.id, task.due)] ?? TaskProgress()
                var timed = task
                if progress.completed, let completionDay = progress.destination {
                    timed.time = progress.completionTime ?? task.time
                    if key == completionDay {
                        result.append(TaskOccurrence(task: timed, original: task.due, progress: progress, carried: false))
                    }
                } else {
                    let deadline = (deadlines.map { $0[task.id] } ?? linkedDeadline(link, in: data))
                        ?? SchoolCalendar.date(task.due).map { SchoolCalendar.time(task.time ?? 0, on: $0) }
                    if let deadline, SchoolCalendar.key(deadline) == key {
                        timed.time = SchoolCalendar.minutes(deadline)
                        result.append(TaskOccurrence(task: timed, original: task.due, progress: progress, carried: false))
                    }
                }
                continue
            }
            let progress = progressByTask[task.id.uuidString, default: []]
            let current = data.progress[TaskOccurrence.key(task.id, key)] ?? TaskProgress()
            let occursToday = task.occurs(on: date)
            if occursToday, current.skipped != true, current.destination == nil || current.destination == key {
                result.append(TaskOccurrence(task: task, original: key, progress: current, carried: false))
            }
            for progressKey in progress {
                let origin = String(progressKey.suffix(10))
                guard origin != key, let source = SchoolCalendar.date(origin), task.occurs(on: source), let record = data.progress[progressKey], record.skipped != true, record.destination == key else { continue }
                result.append(TaskOccurrence(task: task, original: origin, progress: record, carried: true))
            }
            if task.automaticCarry, key == todayKey, !occursToday,
               let origin = previousOutstanding(task, before: date, progress: data.progress) {
                let record = data.progress[TaskOccurrence.key(task.id, origin)] ?? TaskProgress()
                result.append(TaskOccurrence(task: task, original: origin, progress: record, carried: true))
            }
        }
        return result.sorted {
            ($0.progress.completed ? 1 : 0, $0.task.time ?? 1440, -$0.task.priority.rawValue, $0.task.title, $0.id)
                < ($1.progress.completed ? 1 : 0, $1.task.time ?? 1440, -$1.task.priority.rawValue, $1.task.title, $1.id)
        }
    }

    private static func previousOutstanding(_ task: StudentTask, before date: Date,
                                            progress: [String: TaskProgress]) -> String? {
        guard let first = SchoolCalendar.date(task.due), first < SchoolCalendar.day(date) else { return nil }
        if task.repeatRule == .none {
            let record = progress[TaskOccurrence.key(task.id, task.due)]
            return record?.completed == true || record?.skipped == true || record?.destination != nil ? nil : task.due
        }
        let maxLookback = task.repeatRule == .interval ? max(1, task.interval) : 7
        for offset in 1...maxLookback {
            let candidate = SchoolCalendar.add(-offset, to: date)
            guard task.occurs(on: candidate) else { continue }
            let origin = SchoolCalendar.key(candidate)
            let record = progress[TaskOccurrence.key(task.id, origin)]
            return record?.completed == true || record?.skipped == true || record?.destination != nil ? nil : origin
        }
        return nil
    }
}
