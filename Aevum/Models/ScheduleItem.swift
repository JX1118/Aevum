import Foundation

enum SchoolCalendar {
    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.firstWeekday = 2
        calendar.minimumDaysInFirstWeek = 4
        return calendar
    }

    static func day(_ date: Date) -> Date { calendar.startOfDay(for: date) }
    static func add(_ days: Int, to date: Date) -> Date {
        calendar.date(byAdding: .day, value: days, to: day(date)) ?? date
    }
    static func distance(_ start: Date, _ end: Date) -> Int {
        calendar.dateComponents([.day], from: day(start), to: day(end)).day ?? 0
    }
    static func weekday(_ date: Date) -> Int { (calendar.component(.weekday, from: date) + 5) % 7 + 1 }
    static func monday(_ date: Date) -> Date { add(1 - weekday(date), to: date) }
    static func time(_ minutes: Int, on date: Date) -> Date {
        calendar.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: day(date)) ?? date
    }
    static func minutes(_ date: Date) -> Int {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
    }
    static func clock(_ minutes: Int) -> String { String(format: "%02d:%02d", minutes / 60, minutes % 60) }
    static func key(_ date: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
    static func date(_ key: String) -> Date? {
        guard key.utf8.count == 10 else { return nil }
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3,
              let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])),
              self.key(date) == key else { return nil }
        return date
    }
    static let weekdays = ["一", "二", "三", "四", "五", "六", "日"]
}

struct Period: Codable, Identifiable, Equatable {
    var number: Int
    var start: Int
    var end: Int
    var id: Int { number }

    static let standard = [
        (510, 555), (560, 605), (620, 665), (670, 715),
        (840, 885), (890, 935), (945, 990), (995, 1040),
        (1110, 1155), (1160, 1205)
    ].enumerated().map { Period(number: $0.offset + 1, start: $0.element.0, end: $0.element.1) }

    static let previousDefault = [
        (480, 525), (535, 580), (600, 645), (655, 700),
        (840, 885), (895, 940), (960, 1005), (1015, 1060),
        (1110, 1155), (1165, 1210), (1220, 1265), (1275, 1320)
    ].enumerated().map { Period(number: $0.offset + 1, start: $0.element.0, end: $0.element.1) }
}

struct Term: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var start: String
    var weeks = 18
    var periods = Period.standard
    var archived: Bool?
    var dayOverrides: [String: String]?

    var startDate: Date { SchoolCalendar.date(start) ?? SchoolCalendar.monday(.now) }
    func week(on date: Date) -> Int? {
        let offset = SchoolCalendar.distance(startDate, date)
        guard offset >= 0, offset < weeks * 7 else { return nil }
        return offset / 7 + 1
    }

    static func initial() -> Term {
        Term(name: "我的学期", start: SchoolCalendar.key(SchoolCalendar.monday(.now)))
    }
}

enum WeekPattern: String, CaseIterable, Codable, Identifiable {
    case every, odd, even, selected
    var id: Self { self }
    var title: String {
        switch self {
        case .every: "每周"
        case .odd: "单周"
        case .even: "双周"
        case .selected: "指定周次"
        }
    }

    func includes(_ week: Int, first: Int, last: Int, selection: Set<Int>) -> Bool {
        guard (first...max(first, last)).contains(week) else { return false }
        switch self {
        case .every: return true
        case .odd: return !week.isMultiple(of: 2)
        case .even: return week.isMultiple(of: 2)
        case .selected: return selection.contains(week)
        }
    }
}

struct CourseAttachment: Codable, Equatable {
    static let maximumBytes = 2_000_000
    let filename: String
    let data: Data
}

struct Course: Codable, Identifiable, Equatable {
    var id = UUID()
    var termID: UUID
    var name = ""
    var room = ""
    var teacher = ""
    var note = ""
    var resourceURL: String?
    var attachment: CourseAttachment?
    var tint = CourseTint.green
    var assignedTint: CourseTint?
    var automaticTint: Bool?
    var weekday = 1
    var firstPeriod = 1
    var lastPeriod = 2
    var pattern = WeekPattern.every
    var firstWeek = 1
    var lastWeek = 18
    var selectedWeeks: Set<Int> = []
    var removedOccurrences: Set<String>?
    var reminder: Int?
    var widgetFeatured: Bool?
}

enum CourseChangeKind: String, Codable, CaseIterable, Identifiable {
    case move, cancel, extra
    var id: Self { self }
    var title: String {
        switch self {
        case .move: "调课"
        case .cancel: "停课"
        case .extra: "补课"
        }
    }
}

struct CourseChange: Codable, Identifiable, Equatable {
    var id = UUID()
    var courseID: UUID
    var kind: CourseChangeKind
    var original: String
    var destination: String
    var firstPeriod: Int
    var lastPeriod: Int
    var room: String
}

enum TaskRepeat: String, Codable, CaseIterable, Identifiable {
    case none, daily, weekly, interval
    var id: Self { self }
    var title: String {
        switch self {
        case .none: "不重复"
        case .daily: "每天"
        case .weekly: "每周指定星期"
        case .interval: "每隔几天"
        }
    }
}

enum TaskPriority: Int, Codable, CaseIterable, Identifiable {
    case normal, medium, high
    var id: Self { self }
    var title: String {
        switch self {
        case .normal: "普通"
        case .medium: "中"
        case .high: "高"
        }
    }
}

struct ChecklistItem: Codable, Identifiable, Equatable {
    var id = UUID()
    var title = ""
}

struct TaskCourseLink: Codable, Equatable {
    let courseID: UUID
    var originalDay: String?
    var extraID: UUID?
    var leadMinutes = 15
}

struct StudentTask: Codable, Identifiable, Equatable {
    var id = UUID()
    var title = ""
    var note = ""
    var due = SchoolCalendar.key(.now)
    var time: Int?
    var repeatRule = TaskRepeat.none
    var weekdays: Set<Int> = []
    var interval = 2
    var priority = TaskPriority.normal
    var important: Bool?
    var isExam: Bool?
    var examRoom: String?
    var examEnd: Date? = nil
    var tint: CourseTint?
    var automaticTint: Bool?
    var automaticCarry = false
    var notify = false
    var subtasks: [ChecklistItem] = []
    var courseLink: TaskCourseLink?

    func occurs(on day: Date) -> Bool {
        guard let start = SchoolCalendar.date(due) else { return false }
        let distance = SchoolCalendar.distance(start, day)
        guard distance >= 0 else { return false }
        if distance == 0 { return true }
        switch repeatRule {
        case .none: return false
        case .daily: return true
        case .weekly: return weekdays.contains(SchoolCalendar.weekday(day))
        case .interval: return distance.isMultiple(of: max(1, interval))
        }
    }
}

struct TaskProgress: Codable, Equatable {
    var completed = false
    var skipped: Bool?
    var destination: String?
    var checked: Set<UUID> = []
    var completionTime: Int?
}

enum ThemeStyle: String, Codable, CaseIterable, Identifiable {
    case system, light, dark
    var id: Self { self }
    var title: String {
        switch self {
        case .system: "跟随系统"
        case .light: "浅色"
        case .dark: "深色"
        }
    }
}

struct AevumSettings: Codable, Equatable {
    var activeTermID: UUID?
    var theme = ThemeStyle.system
    var tint = CourseTint.green
    var showCompleted = true
    var showOtherWeeks: Bool?
    var readableWeek: Bool?
    var widgetAppearance: ThemeStyle?
    var privateLockScreen: Bool?
}

struct DeletedTerm: Codable, Equatable {
    let term: Term
    let courses: [Course]
    let changes: [CourseChange]
}

struct DeletedItem: Codable, Identifiable, Equatable {
    var id = UUID()
    var date = Date.now
    var course: Course?
    var task: StudentTask?
    var changes: [CourseChange] = []
    var progress: [String: TaskProgress] = [:]
    var semester: DeletedTerm?
    var relatedTasks: [StudentTask]?
    var retainedTasks: [StudentTask]?
    var title: String { semester?.term.name ?? course?.name ?? task?.title ?? "项目" }
}

struct AevumData: Codable, Equatable {
    var terms: [Term] = []
    var courses: [Course] = []
    var changes: [CourseChange] = []
    var tasks: [StudentTask] = []
    var progress: [String: TaskProgress] = [:]
    var trash: [DeletedItem] = []
    var settings = AevumSettings()

    var activeTerm: Term? {
        terms.first { $0.id == settings.activeTermID && $0.archived != true }
            ?? terms.first { $0.archived != true }
    }

    func updatingDefaultPeriods() -> Self {
        var updated = self
        for index in terms.indices where terms[index].periods == Period.previousDefault {
            let termID = terms[index].id
            let termCourses = courses.filter { $0.termID == termID }
            let courseIDs = Set(termCourses.map(\.id))
            let activeEnd = termCourses.map(\.lastPeriod).max() ?? 0
            let changedEnd = changes.filter { courseIDs.contains($0.courseID) }.map(\.lastPeriod).max() ?? 0
            let deletedEnd = trash.compactMap { item -> Int? in
                guard let course = item.course, course.termID == termID else { return nil }
                return max(course.lastPeriod, item.changes.map(\.lastPeriod).max() ?? 0)
            }.max() ?? 0
            let count = max(Period.standard.count, activeEnd, changedEnd, deletedEnd)
            updated.terms[index].periods = Period.standard + Period.previousDefault
                .dropFirst(Period.standard.count)
                .prefix(count - Period.standard.count)
        }
        return updated
    }
}

struct CourseOccurrence: Identifiable {
    let course: Course
    let date: Date
    let first: Period
    let last: Period
    let room: String
    let change: CourseChange?
    var substituteSourceID: String? = nil
    var id: String { substituteSourceID.map { "\($0)/\(SchoolCalendar.key(date))" } ?? change?.id.uuidString ?? "\(course.id.uuidString)/\(SchoolCalendar.key(date))" }
    var start: Int { first.start }
    var end: Int { last.end }
    var displayChange: (title: String, symbol: String)? {
        if substituteSourceID != nil { return ("补班", "calendar.badge.clock") }
        switch change?.kind {
        case .move: return ("调课", "arrow.left.arrow.right")
        case .cancel: return ("停课", "nosign")
        case .extra: return ("补课", "plus.circle")
        case nil: return nil
        }
    }
    var startDate: Date { SchoolCalendar.time(start, on: date) }
}

struct TaskOccurrence: Identifiable {
    let task: StudentTask
    let original: String
    let progress: TaskProgress
    let carried: Bool
    var id: String { Self.key(task.id, original) }

    static func key(_ id: UUID, _ day: String) -> String { "\(id.uuidString)/\(day)" }
}
