import SwiftUI
import UIKit
import ActivityKit
import WidgetKit

struct UpcomingCourse {
    let row: WidgetRow
    let starts: Date
    let ends: Date
}

private struct CourseSlot: Hashable {
    let start: String
    let end: String

    func overlaps(_ other: Self) -> Bool {
        start < other.end && other.start < end
    }
}

private extension WidgetRow {
    var courseSlot: CourseSlot? {
        guard !task, let time, let endTime, time < endTime else { return nil }
        return CourseSlot(start: time, end: endTime)
    }
}

struct AgendaEntry: TimelineEntry {
    enum CourseState {
        case ongoing, next, scheduled, ended
    }

    enum DeadlineState {
        case soon, overdue
    }

    private static let deadlineNotice: TimeInterval = 60 * 60

    let date: Date
    let day: WidgetDay?
    var upcoming: [UpcomingCourse] = []
    var ongoing: [UpcomingCourse] = []
    var ended: Set<String> = []
    var finishedToday = false
    var previewingTomorrow = false
    var dataError: String?
    var dataErrorHint: String?
    var calendar = Calendar(identifier: .gregorian)

    var completedCount: Int { day?.completedTasks ?? 0 }

    func state(for row: WidgetRow) -> CourseState {
        guard !row.task, !previewingTomorrow else { return .scheduled }
        if ongoing.contains(where: { $0.row.id == row.id }) { return .ongoing }
        if upcoming.contains(where: { $0.row.id == row.id }) { return .next }
        return ended.contains(row.id) ? .ended : .scheduled
    }

    func countdown(for row: WidgetRow) -> (label: String, target: Date)? {
        guard !previewingTomorrow else { return nil }
        if let active = ongoing.first(where: { $0.row.id == row.id }) {
            return ("剩余", active.ends)
        }
        if let next = upcoming.first(where: { $0.row.id == row.id }) {
            return ("距开始", next.starts)
        }
        return nil
    }

    func deadlineState(for row: WidgetRow) -> DeadlineState? {
        guard row.task, !previewingTomorrow, let day,
              let deadline = Self.deadline(for: row, on: day.date, calendar: calendar) else { return nil }
        let remaining = deadline.timeIntervalSince(date)
        if remaining <= 0 { return .overdue }
        return remaining <= Self.deadlineNotice ? .soon : nil
    }

    func visibleRows(limit: Int, onePerSlot: Bool = false) -> [WidgetRow] {
        guard let day, limit > 0 else { return [] }
        func rank(_ row: WidgetRow) -> Int {
            switch state(for: row) {
            case .ongoing: return row.featured == true ? 0 : 1
            case .next: return row.featured == true ? 2 : 3
            case .scheduled:
                if row.task && (deadlineState(for: row) != nil || (finishedToday && !previewingTomorrow)) { return 4 }
                return !row.task && row.featured == true ? 5 : 6
            case .ended: return row.featured == true ? 7 : 8
            }
        }
        let eligible = day.rows.enumerated().map { (row: $0.element, index: $0.offset, rank: rank($0.element)) }
        let ranked = eligible.sorted { ($0.rank, $0.index) < ($1.rank, $1.index) }
        var seen = Set<CourseSlot>()
        let selection = ranked.filter { candidate in
            guard onePerSlot, let slot = candidate.row.courseSlot else { return true }
            return seen.insert(slot).inserted
        }
        // Use the same priority for the first tap target and every widget size.
        return selection.prefix(limit).map(\.row)
    }

    func destination(for row: WidgetRow? = nil) -> URL {
        guard let day else { return WidgetBridge.coursesURL }
        return WidgetBridge.link(day: day.dateKey, occurrence: row?.id, task: row?.task == true)
    }

    private static func time(_ text: String?, on day: Date, calendar: Calendar) -> Date? {
        let parts = (text ?? "").split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2, (0..<24).contains(parts[0]), (0..<60).contains(parts[1]) else { return nil }
        return calendar.date(bySettingHour: parts[0], minute: parts[1], second: 0, of: day)
    }

    private static func deadline(for row: WidgetRow, on day: Date, calendar: Calendar) -> Date? {
        row.taskDeadline ?? time(row.time, on: day, calendar: calendar)
            ?? calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: day))
    }

    static func schedule(days: [WidgetDay], from now: Date, calendar: Calendar = Calendar(identifier: .gregorian)) -> [Self] {
        let today = calendar.startOfDay(for: now)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: today) ?? today
        let horizon = calendar.date(byAdding: .day, value: 1, to: tomorrow) ?? tomorrow
        let courses = days.filter { $0.date >= today && $0.date < horizon }.flatMap { day in
            day.rows.compactMap { row -> UpcomingCourse? in
                guard !row.task, let start = time(row.time, on: day.date, calendar: calendar) else { return nil }
                return UpcomingCourse(row: row, starts: start, ends: time(row.endTime, on: day.date, calendar: calendar) ?? start)
            }
        }.sorted { ($0.starts, $0.row.id) < ($1.starts, $1.row.id) }
        let taskBoundaries = days.filter { $0.date >= today && $0.date < horizon }.flatMap { day in
            day.rows.flatMap { row -> [Date] in
                guard row.task, let due = deadline(for: row, on: day.date, calendar: calendar) else { return [] }
                return [due.addingTimeInterval(-deadlineNotice), due]
            }
        }
        let boundaries = (courses.flatMap { [$0.starts, $0.ends] } + taskBoundaries).filter { $0 > now && $0 < horizon }
        return Set([now, tomorrow, horizon] + boundaries).sorted().map { date in
            // A delayed provider reload must never leave yesterday's buttons active.
            guard date < horizon, days.contains(where: { calendar.isDate($0.date, inSameDayAs: date) }) else {
                return Self(date: date, day: nil, dataError: WidgetBridge.refreshPrompt,
                            dataErrorHint: "打开 Aevum 更新日程", calendar: calendar)
            }
            let day = days.first { calendar.isDate($0.date, inSameDayAs: date) }
            let todayCourses = courses.filter { calendar.isDate($0.starts, inSameDayAs: date) }
            let allCoursesEnded = todayCourses.allSatisfy { $0.ends <= date }
            let hasTasks = day?.rows.contains(where: \.task) == true
            let nextDay = calendar.date(byAdding: .day, value: 1, to: date)
                .flatMap { nextDate in days.first { calendar.isDate($0.date, inSameDayAs: nextDate) } }
            let hasTodayRows = day?.rows.isEmpty == false || (day?.completedTasks ?? 0) > 0
            let preview = hasTodayRows && allCoursesEnded && !hasTasks && nextDay != nil
            let ongoing = todayCourses.filter { $0.starts <= date && date < $0.ends }
            let future = todayCourses.filter { $0.starts > date }
            let next = future.first.map { first in
                Array(future.prefix(while: { $0.starts == first.starts || $0.starts < first.ends }))
            } ?? []
            return Self(date: date, day: preview ? nextDay : day, upcoming: next, ongoing: ongoing,
                        ended: Set(todayCourses.filter { $0.ends <= date }.map(\.row.id)),
                        finishedToday: allCoursesEnded && (!todayCourses.isEmpty || preview),
                        previewingTomorrow: preview, calendar: calendar)
        }
    }
}

struct AgendaProvider: TimelineProvider {
    func placeholder(in context: Context) -> AgendaEntry {
        let now = Date.now
        let time = Date.FormatStyle().hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)
            .locale(Locale(identifier: "en_GB"))
        func sample(_ title: String, room: String, tint: CourseTint, first: Int,
                    start: Int, end: Int, featured: Bool? = nil,
                    change: WidgetRow.ScheduleChange? = nil, roomChanged: Bool? = nil) -> UpcomingCourse {
            let starts = now.addingTimeInterval(Double(start * 60))
            let ends = now.addingTimeInterval(Double(end * 60))
            let row = WidgetRow(id: title, title: title, subtitle: room,
                                time: starts.formatted(time), tint: tint.rawValue, task: false,
                                endTime: ends.formatted(time), firstPeriod: first, lastPeriod: first + 1,
                                featured: featured, scheduleChange: change, roomChanged: roomChanged)
            return UpcomingCourse(row: row, starts: starts, ends: ends)
        }
        let ended = sample("药用植物学", room: "教学楼 208", tint: .graphite, first: 1, start: -135, end: -40)
        let active = sample("分析化学实验", room: "实验楼 105", tint: .cyan, first: 3, start: -28, end: 36)
        let conflict = sample("生化实验", room: "科研实验楼 A 区 302", tint: .blue, first: 3,
                              start: -28, end: 36, roomChanged: true)
        let next = sample("习近平新时代中国特色社会主义思想概论", room: "长清校区教学楼 306", tint: .indigo, first: 5,
                          start: 68, end: 158, change: .moved)
        let featured = sample("中药化学实验", room: "实验楼 302", tint: .peach, first: 7,
                              start: 172, end: 262, featured: true)
        let due = now.addingTimeInterval(50 * 60)
        let task = WidgetRow(id: "task", title: "提交实验报告", subtitle: "", time: due.formatted(time),
                             tint: CourseTint.ochre.rawValue, task: true, taskDeadline: due)
        let rows = [ended.row, active.row, conflict.row, task, next.row, featured.row]
        let day = WidgetDay(date: now, dateKey: "", rows: rows, week: 12)
        return AgendaEntry(date: now, day: day, upcoming: [next], ongoing: [active, conflict], ended: [ended.row.id])
    }

    func getSnapshot(in context: Context, completion: @escaping (AgendaEntry) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : entries(from: .now)[0])
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<AgendaEntry>) -> Void) {
        let now = Date.now
        let timeline = entries(from: now)
        let available = timeline.first?.day != nil
        let refresh = now.addingTimeInterval(available ? 6 * 3600 : 15 * 60)
        completion(Timeline(entries: timeline, policy: .after(refresh)))
    }

    private func entries(from now: Date) -> [AgendaEntry] {
        do {
            return AgendaEntry.schedule(days: try WidgetBridge.read(), from: now)
        } catch {
            return [AgendaEntry(date: now, day: nil, dataError: WidgetBridge.readErrorText(error),
                                dataErrorHint: WidgetBridge.readErrorHint(error))]
        }
    }
}

struct AgendaWidgetView: View {
    private struct RowGroup: Identifiable {
        enum ID: Hashable { case slot(CourseSlot), row(String) }
        let rows: [WidgetRow]
        var first: WidgetRow { rows[0] }
        var id: ID { first.courseSlot.map(ID.slot) ?? .row(first.id) }
        var sharedSlot: Bool { rows.count > 1 }
    }

    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let entry: AgendaEntry

    private var rows: [WidgetRow] { entry.day?.rows ?? [] }
    private var day: String { entry.day?.dateKey ?? "" }
    private let preferences = WidgetBridge.preferences()
    private var dark: Bool { preferences.appearance == "dark" || (preferences.appearance == "system" && colorScheme == .dark) }
    private var muted: Color { Color(white: dark ? 0.72 : 0.39) }
    private var ink: Color { dark ? .white : .black }
    private var hiddenTitle: String { "Aevum 日程" }
    private var compact: Bool { family == .systemSmall }
    private var large: Bool { family == .systemLarge }
    private var updateMotion: Animation? { reduceMotion ? nil : .easeInOut(duration: 0.22) }

    private var primary: WidgetRow? { entry.visibleRows(limit: 1).first }

    private var status: String {
        if entry.previewingTomorrow { return "明日" }
        guard let row = primary else { return emptyMessage }
        if row.task {
            switch entry.deadlineState(for: row) {
            case .overdue: return "逾期待办"
            case .soon: return "即将截止"
            case nil: return "待办"
            }
        }
        switch entry.state(for: row) {
        case .ongoing: return "正在上课"
        case .next: return "下一节"
        case .scheduled: return "课程"
        case .ended: return "已结束"
        }
    }

    private func lockTitle(_ row: WidgetRow) -> String {
        if preferences.hideDetails { return row.task ? "待办" : "课程" }
        return row.title
    }

    var body: some View {
        switch family {
        case .accessoryCircular, .accessoryInline, .accessoryRectangular:
            accessory
                .widgetURL(entry.destination(for: primary))
                .containerBackground(for: .widget) { AccessoryWidgetBackground() }
        default:
            agenda
                .containerBackground(for: .widget) { dark ? Color(white: 0.08) : .white }
        }
    }

    @ViewBuilder
    private var accessory: some View {
        let row = primary
        let countdown = row.flatMap { entry.countdown(for: $0) }
        switch family {
        case .accessoryCircular:
            VStack(spacing: 2) {
                if let countdown {
                    Text(countdown.label).font(.caption2)
                    RollingCountdown(start: entry.date, end: countdown.target)
                        .font(.system(size: 11, weight: .semibold))
                } else {
                    Image(systemName: entry.day == nil ? "arrow.clockwise" : (row?.task == true ? "checklist" : "calendar"))
                    Text(entry.day == nil ? "待刷新" : (entry.previewingTomorrow ? "明日 " : "") + "\(rows.count) 项")
                        .font(.system(size: 10, weight: .medium))
                }
            }
            .lineLimit(1).minimumScaleFactor(0.75)
        case .accessoryInline:
            if let row {
                let title = preferences.hideDetails && !entry.previewingTomorrow ? status : status + " · " + lockTitle(row)
                if let countdown {
                    Text("\(title) · \(countdownText(to: countdown.target))")
                } else {
                    Text(title + (row.time.map { " · " + $0 } ?? ""))
                }
            } else { Text(emptyMessage) }
        default:
            VStack(alignment: .leading, spacing: 2) {
                if let row {
                    HStack(spacing: 4) {
                        Text(status).fontWeight(.semibold)
                        Spacer(minLength: 0)
                        Text(timeLabel(row) ?? "全天").monospacedDigit()
                    }.font(.caption)
                    Text(lockTitle(row)).font(.subheadline.weight(.semibold))
                    if let countdown {
                        countdownLine(countdown, dense: true).font(.caption2)
                    } else if rows.count > 1 {
                        Text("另有 \(rows.count - 1) 项安排").font(.caption2)
                    }
                } else {
                    Text(emptyMessage).font(.caption)
                    if let hint = entry.dataErrorHint { Text(hint).font(.caption2) }
                }
            }
            .lineLimit(1).minimumScaleFactor(0.8)
        }
    }

    private var emptyMessage: String {
        if let error = entry.dataError { return error }
        if entry.day == nil { return "课表待刷新" }
        if entry.day?.termEnded == true && !entry.previewingTomorrow { return "学期已结束" }
        return entry.previewingTomorrow ? "明日暂无安排" : "今日暂无安排"
    }

    private var agenda: some View {
        GeometryReader { geometry in
            agendaContent(size: geometry.size)
        }
        .foregroundStyle(ink)
        .widgetURL(entry.destination(for: compact ? primary : nil))
    }

    private func agendaContent(size: CGSize) -> some View {
        let rowSpacing: CGFloat = large ? 5 : 3
        let headingHeight: CGFloat = (large ? 26 : 23) + (showFinished ? 18 : 0)
        let available = max(0, size.height - headingHeight)
        let minRowHeight: CGFloat = compact ? 25 : (large ? 24 : 16)
        let maxVisible = min(rows.count, Int(available / minRowHeight))
        let visible = (0...maxVisible).reversed().lazy.compactMap { limit -> [RowGroup]? in
            let groups = rowGroups(entry.visibleRows(limit: limit, onePerSlot: compact))
            let selectedCount = groups.reduce(0) { $0 + $1.rows.count }
            let contentHeight = groups.reduce(CGFloat.zero) { $0 + groupHeight($1, width: size.width) }
            let overflow: CGFloat = rows.count > selectedCount ? 16 + (groups.isEmpty ? 0 : rowSpacing) : 0
            let spacing = CGFloat(max(0, groups.count - 1)) * rowSpacing
            return contentHeight + spacing + overflow <= available ? groups : nil
        }.first ?? []
        let shown = visible.flatMap(\.rows)
        let shownIDs = Set(shown.map(\.id))
        let hidden = rows.filter { !shownIDs.contains($0.id) }
        let shownSlots = shown.compactMap(\.courseSlot)
        let hiddenConcurrent = hidden.filter { row in
            guard let slot = row.courseSlot else { return false }
            return shownSlots.contains(where: slot.overlaps)
        }.count

        return VStack(alignment: .leading, spacing: large ? 8 : 5) {
            if showFinished { finishedLabel.transition(.opacity) }
            HStack(spacing: 4) {
                Text(dateTitle(short: compact))
                    .font(.system(size: compact ? 13 : 15, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .contentTransition(reduceMotion ? .identity : .opacity)
                Spacer(minLength: 0)
                if entry.completedCount > 0 {
                    Image(systemName: "checkmark.circle").font(.caption)
                        .transition(.opacity)
                        .accessibilityLabel("已完成 \(entry.completedCount) 项待办")
                }
                if let week = entry.day?.week {
                    Text("第 \(week) 周")
                        .font(.system(size: compact ? 11 : 14, weight: .semibold))
                        .fixedSize()
                        .contentTransition(reduceMotion ? .identity : .numericText(value: Double(week)))
                }
            }
            if rows.isEmpty {
                Spacer(minLength: 0)
                VStack(alignment: .leading, spacing: 4) {
                    Text(emptyMessage).font(.system(size: 13, weight: entry.dataError == nil ? .regular : .semibold))
                    if let hint = entry.dataErrorHint { Text(hint).font(.system(size: 10)) }
                }
                .foregroundStyle(muted)
            } else {
                VStack(alignment: .leading, spacing: rowSpacing) {
                    ForEach(visible) { group in
                        Group {
                            if group.sharedSlot {
                                concurrentRows(group, width: size.width)
                            } else {
                                agendaRow(group.first, dense: !large, width: size.width)
                            }
                        }
                        .frame(height: groupHeight(group, width: size.width))
                        .transition(.opacity)
                    }
                    if !hidden.isEmpty { moreLabel(hidden.count, concurrent: hiddenConcurrent) }
                }
                .id(entry.previewingTomorrow)
                .transition(.asymmetric(insertion: .opacity.animation(reduceMotion ? nil : .easeOut(duration: 0.20).delay(0.08)),
                                        removal: .opacity))
                .animation(updateMotion, value: shown.map(\.id))
                .animation(updateMotion, value: entry.completedCount)
            }
            Spacer(minLength: 0)
        }
        .animation(updateMotion, value: entry.previewingTomorrow)
        .animation(updateMotion, value: entry.finishedToday)
    }

    private var showFinished: Bool {
        !compact && entry.finishedToday && !entry.previewingTomorrow && !rows.contains(where: \.task)
    }

    private var finishedLabel: some View {
        Label("今日课程已结束", systemImage: "checkmark.circle")
            .foregroundStyle(muted)
            .font(.system(size: compact ? 10 : 11, weight: .medium))
    }

    private func rowGroups(_ selected: [WidgetRow]) -> [RowGroup] {
        let courses = Dictionary(grouping: selected.filter { $0.courseSlot != nil }, by: \.courseSlot)
        return selected.compactMap { row in
            guard let slot = row.courseSlot, let group = courses[slot] else { return RowGroup(rows: [row]) }
            return group.first?.id == row.id ? RowGroup(rows: group) : nil
        }
    }

    private struct CourseRowLayout {
        let titleLines: Int
        let separateRoom: Bool
        let extraHeight: CGFloat
    }

    private func rowLayout(_ row: WidgetRow, width: CGFloat, grouped: Bool = false) -> CourseRowLayout {
        let insets: CGFloat = grouped ? (row.firstPeriod == nil ? 10 : 43)
            : (compact ? (row.firstPeriod == nil && !row.task ? 8 : 31)
                       : (row.firstPeriod == nil && !row.task ? 13 : 46))
        let available = max(1, width - insets)
        let fontSize: CGFloat = large ? 14 : 11
        let metadataSize: CGFloat = large ? 11 : 9
        let state = entry.state(for: row)
        let badges = changeLabels(row, state: state).reduce(CGFloat.zero) {
            $0 + textWidth($1, size: large ? 9 : 8, weight: .semibold) + 10
        }
        let titleWidth = textWidth(row.title, size: fontSize, weight: .bold)
        let nameWidth = max(1, available - badges - (row.featured == true ? fontSize + 2 : 0))
        let lines = titleWidth <= nameWidth ? 1 : (titleWidth <= nameWidth * 1.85 || compact ? 2 : 3)
        let showsRoom = !row.subtitle.isEmpty && (!compact || row.roomChanged == true)
        let timingWidth = textWidth(timeLabel(row) ?? "", size: metadataSize, weight: .regular) + 20
        let countdownWidth: CGFloat = entry.countdown(for: row) == nil ? 0 : (large ? 108 : 88)
        let roomWidth = textWidth(row.subtitle, size: metadataSize, weight: .semibold) + 18
        let separateRoom = showsRoom && (grouped || compact || timingWidth + countdownWidth + roomWidth > available)
        let extraHeight = CGFloat(lines - 1) * (large ? 18 : 14) + (separateRoom ? metadataSize + 4 : 0)
        return CourseRowLayout(titleLines: lines, separateRoom: separateRoom, extraHeight: extraHeight)
    }

    private func textWidth(_ text: String, size: CGFloat, weight: UIFont.Weight) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: size, weight: weight)]).width)
    }

    private func groupHeight(_ group: RowGroup, width: CGFloat) -> CGFloat {
        if group.sharedSlot {
            return group.rows.reduce(large ? 19.0 : 15.0) {
                $0 + (large ? 24 : 16) + rowLayout($1, width: width, grouped: true).extraHeight
            }
        }
        let row = group.first
        let base: CGFloat = compact ? 25 : (large ? 38 : 29)
        let countdown: CGFloat = compact && entry.countdown(for: row) != nil ? 11 : 0
        return base + countdown + rowLayout(row, width: width).extraHeight
    }

    private func countdownText(to target: Date) -> Text {
        Text(timerInterval: min(entry.date, target)...target, countsDown: true)
            .monospacedDigit()
    }

    private func moreLabel(_ count: Int, concurrent: Int) -> some View {
        HStack(spacing: 4) {
            Text(concurrent > 0 ? "同时间还有 \(concurrent) 门课" : "还有 \(count) 项安排")
            if !compact && concurrent > 0 && count > concurrent {
                Text("· 另有 \(count - concurrent) 项")
            }
            Image(systemName: "chevron.right").font(.system(size: 7, weight: .semibold))
        }
        .font(.system(size: large ? 13 : 11, weight: .medium))
        .foregroundStyle(muted)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .frame(maxWidth: .infinity, alignment: compact ? .leading : .center)
    }

    @ViewBuilder
    private func destinationLink<Content: View>(_ row: WidgetRow, @ViewBuilder content: () -> Content) -> some View {
        if compact { content() }
        else {
            Link(destination: entry.destination(for: row)) { content().contentShape(Rectangle()) }
                .buttonStyle(.plain)
        }
    }

    private func agendaRow(_ row: WidgetRow, dense: Bool, width: CGFloat) -> some View {
        let countdown = entry.countdown(for: row)
        let state = entry.state(for: row)

        return HStack(spacing: compact ? 4 : 8) {
            courseMarker(row, state: state, height: dense ? 18 : 35)
            if row.task {
                completeButton(row, size: dense ? 16 : 24)
            } else if let first = row.firstPeriod {
                periodStack(first: first, last: row.lastPeriod ?? first)
            }
            destinationLink(row) {
                rowContent(row, dense: dense, state: state, countdown: countdown, layout: rowLayout(row, width: width))
            }
        }
        .padding(.vertical, dense ? 1 : 2)
        .background { activeBackground(row, state: state) }
        .animation(updateMotion, value: state)
    }

    private func concurrentRows(_ group: RowGroup, width: CGFloat) -> some View {
        let first = group.first
        return HStack(spacing: 8) {
            if let period = first.firstPeriod {
                periodStack(first: period, last: first.lastPeriod ?? period)
            }
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    timingLine(first, countdown: entry.countdown(for: first))
                    Spacer(minLength: 2)
                    Label("\(group.rows.count) 门课", systemImage: "square.stack")
                        .font(.system(size: large ? 10 : 8, weight: .medium))
                        .foregroundStyle(muted)
                        .fixedSize()
                }
                .padding(.leading, 9)
                ForEach(group.rows) { row in
                    let state = entry.state(for: row)
                    let layout = rowLayout(row, width: width, grouped: true)
                    destinationLink(row) {
                        HStack(spacing: 5) {
                            courseMarker(row, state: state, height: large ? 15 : 11)
                            VStack(alignment: .leading, spacing: 1) {
                                courseHeading(row, state: state, size: large ? 14 : 11, lines: layout.titleLines)
                                if layout.separateRoom { roomLabel(row) }
                            }
                        }
                    }
                    .frame(height: (large ? 23 : 15) + layout.extraHeight)
                    .background { activeBackground(row, state: state) }
                    .animation(updateMotion, value: state)
                    .transition(.opacity)
                }
            }
        }
        .animation(updateMotion, value: entry.state(for: first))
    }

    private func courseMarker(_ row: WidgetRow, state: AgendaEntry.CourseState, height: CGFloat) -> some View {
        let tint = CourseTint(rawValue: row.tint)
        let marker = tint?.marker ?? Color(white: 0.70)
        let nextMarker = (dark ? tint?.marker : tint?.ink) ?? ink
        let width: CGFloat = large ? 4 : 3
        return Capsule()
            .fill(state == .next ? nextMarker : marker)
            .opacity(state == .ended ? 0.48 : 1)
            .frame(width: state == .next ? width + 1 : width, height: height)
            .frame(width: width + 1, alignment: .leading)
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private func activeBackground(_ row: WidgetRow, state: AgendaEntry.CourseState) -> some View {
        let marker = CourseTint(rawValue: row.tint)?.marker ?? Color(white: 0.70)
        RoundedRectangle(cornerRadius: 8)
            .fill(marker.opacity(state == .ongoing ? (dark ? 0.20 : 0.23) : 0))
            .padding(.horizontal, -4)
    }

    private func completeButton(_ row: WidgetRow, size: CGFloat) -> some View {
        Toggle(isOn: false, intent: CompleteAgendaTask(occurrence: row.id, displayDay: day, token: row.completionToken)) {
            Text("完成" + row.title)
        }
        .toggleStyle(AgendaTaskToggleStyle(size: size))
        .disabled(row.completionToken == nil || !preferences.writable)
        .accessibilityLabel("完成" + row.title)
    }

    private func periodStack(first: Int, last: Int) -> some View {
        VStack(spacing: 1) {
            if compact {
                Text(first.formatted(.number.precision(.integerLength(2))))
                if first != last { Text(last.formatted(.number.precision(.integerLength(2)))) }
            } else {
                Text(first.formatted(.number.precision(.integerLength(2))))
                if first != last {
                    Rectangle().fill(Color(white: 0.28)).frame(width: 1, height: large ? 6 : 3)
                    Text(last.formatted(.number.precision(.integerLength(2))))
                }
            }
        }
        .font(.system(size: large ? 14 : 11, weight: .semibold, design: .monospaced))
        .frame(width: compact ? 19 : 25)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(first == last ? "第 \(first) 节" : "第 \(first) 到 \(last) 节")
    }

    private func rowTitle(_ row: WidgetRow, size: CGFloat, state: AgendaEntry.CourseState,
                          standardWeight: Font.Weight, lines: Int = 1) -> some View {
        let weight: Font.Weight = switch state {
        case .ongoing: .bold
        case .next: .semibold
        case .scheduled, .ended: standardWeight
        }
        return HStack(spacing: 4) {
            Text(row.title)
                .font(.system(size: size, weight: weight))
                .lineLimit(lines)
                .minimumScaleFactor(lines > 1 ? 0.76 : 0.82)
            if row.featured == true && !row.task {
                Image(systemName: "star.fill")
                    .font(.system(size: size - 4, weight: .semibold))
                    .fixedSize()
                    .accessibilityLabel("重点课程")
            }
        }
        .opacity(state == .ended ? 0.57 : 1)
    }

    private func changeLabels(_ row: WidgetRow, state: AgendaEntry.CourseState) -> [String] {
        guard state != .ended else { return [] }
        let change = compact && row.roomChanged == true ? nil : row.scheduleChange?.label
        return [change, row.roomChanged == true ? "换教室" : nil].compactMap { $0 }
    }

    private func courseHeading(_ row: WidgetRow, state: AgendaEntry.CourseState, size: CGFloat,
                               lines: Int) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            rowTitle(row, size: size, state: state, standardWeight: row.task && large ? .semibold : .medium, lines: lines)
                .layoutPriority(1)
            ForEach(changeLabels(row, state: state), id: \.self) { changeBadge($0) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func roomLabel(_ row: WidgetRow) -> some View {
        HStack(spacing: 3) {
            Image(systemName: "location.circle").accessibilityHidden(true)
            Text(row.subtitle).lineLimit(1).minimumScaleFactor(0.76)
        }
        .font(.system(size: large ? 11 : 9, weight: row.roomChanged == true ? .semibold : .regular))
        .foregroundStyle(row.roomChanged == true ? ink : muted)
    }

    private func changeBadge(_ label: String) -> some View {
        Text(label)
            .font(.system(size: large ? 9 : 8, weight: .semibold))
            .foregroundStyle(ink)
            .padding(.horizontal, 3)
            .padding(.vertical, 1)
            .background(muted.opacity(0.13), in: RoundedRectangle(cornerRadius: 3))
            .fixedSize()
    }

    private func rowContent(_ row: WidgetRow, dense: Bool, state: AgendaEntry.CourseState,
                            countdown: (label: String, target: Date)?, layout: CourseRowLayout) -> some View {
        VStack(alignment: .leading, spacing: dense ? 1 : 2) {
            courseHeading(row, state: state, size: dense ? 11 : 14, lines: layout.titleLines)
            timingLine(row, countdown: compact ? nil : countdown,
                       showRoom: !compact && !layout.separateRoom)
            if let countdown, compact {
                countdownLine(countdown, dense: true)
                    .font(.system(size: 9))
                    .foregroundStyle(ink)
            }
            if layout.separateRoom { roomLabel(row) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func timingLine(_ row: WidgetRow, countdown: (label: String, target: Date)?, showRoom: Bool = false) -> some View {
        HStack(spacing: 4) {
            if let time = timeLabel(row) {
                clockIcon
                Text(time).monospacedDigit().fixedSize()
            } else if row.task && entry.deadlineState(for: row) != .soon {
                clockIcon
                Text("全天")
            }
            if let deadline = entry.deadlineState(for: row) {
                if deadline == .soon {
                    Text(row.time == nil ? "今日截止" : "截止").fontWeight(.semibold)
                } else {
                    Label("逾期", systemImage: "exclamationmark.circle").fontWeight(.semibold)
                }
            }
            if let countdown {
                Text("·").accessibilityHidden(true)
                countdownLine(countdown, dense: !large)
            }
            if showRoom && !row.subtitle.isEmpty { roomLabel(row) }
        }
        .font(.system(size: large ? 11 : 9))
        .foregroundStyle(muted)
        .lineLimit(1)
    }

    private func countdownLine(_ countdown: (label: String, target: Date), dense: Bool) -> some View {
        HStack(spacing: 3) {
            Text(countdown.label).fixedSize()
                .contentTransition(reduceMotion ? .identity : .opacity)
            RollingCountdown(start: entry.date, end: countdown.target)
                .frame(width: dense ? 48 : 58, alignment: .leading)
        }
        .animation(updateMotion, value: countdown.label)
        .transition(.opacity)
        .fontWeight(.semibold)
        .lineLimit(1)
    }

    private var clockIcon: some View {
        Image(systemName: "clock").accessibilityHidden(true)
    }

    private func timeLabel(_ row: WidgetRow) -> String? {
        guard let time = row.time else { return nil }
        return row.endTime.map { time + "–" + $0 } ?? time
    }

    private func dateTitle(short: Bool) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = short || entry.previewingTomorrow ? "M/d EEE" : "yyyy/M/d EEE"
        let date = formatter.string(from: entry.day?.date ?? entry.date)
        return entry.previewingTomorrow ? "明日 · " + date : date
    }
}

private struct AgendaTaskToggleStyle: ToggleStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let size: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            Image(systemName: configuration.isOn ? "checkmark.circle.fill" : "circle")
                .font(.system(size: size - 7, weight: .medium))
                .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                .frame(width: size, height: size)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: configuration.isOn)
    }
}

private struct RollingCountdown: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let start: Date
    let end: Date

    var body: some View {
        Text(timerInterval: min(start, end)...end, countsDown: true)
            .monospacedDigit()
            .lineLimit(1)
            .contentTransition(reduceMotion ? .identity : .numericText(countsDown: true))
            .transaction { transaction in
                if !reduceMotion && !transaction.disablesAnimations && transaction.animation == nil {
                    transaction.animation = .easeOut(duration: 0.18)
                }
            }
    }
}

@main
struct AevumWidgets: WidgetBundle {
    var body: some Widget {
        AgendaWidget()
        WeekOverviewWidget()
        ClassActivityWidget()
    }
}

struct AgendaWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetBridge.kind, provider: AgendaProvider()) { entry in
            AgendaWidgetView(entry: entry)
        }
        .configurationDisplayName("Aevum 课程与待办")
        .description("查看当天课程和待办，也可直接勾选待办。")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryCircular, .accessoryInline, .accessoryRectangular])
    }
}

private struct WeekOverviewEntry: TimelineEntry {
    let date: Date
    let days: [WidgetDay]
    var dataError: String?
}

private struct WeekOverviewProvider: TimelineProvider {
    func placeholder(in context: Context) -> WeekOverviewEntry {
        WeekOverviewEntry(date: .now, days: [])
    }

    func getSnapshot(in context: Context, completion: @escaping (WeekOverviewEntry) -> Void) {
        completion(entry())
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<WeekOverviewEntry>) -> Void) {
        let current = entry()
        let calendar = Calendar(identifier: .gregorian)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: current.date)) ?? current.date.addingTimeInterval(86400)
        let fallback = WeekOverviewEntry(date: tomorrow, days: [], dataError: WidgetBridge.refreshPrompt)
        let refresh = current.dataError == nil ? tomorrow : current.date.addingTimeInterval(15 * 60)
        completion(Timeline(entries: [current, fallback], policy: .after(refresh)))
    }

    private func entry() -> WeekOverviewEntry {
        let now = Date.now
        let settings = WidgetBridge.preferences()
        if settings.weekAllowed == false || (settings.canCompleteUntil != nil && !settings.writable) {
            return WeekOverviewEntry(date:now,days:[],dataError:"请在 Aevum 中查看授权")
        }
        do {
            let days = try WidgetBridge.read()
            guard days.contains(where: { $0.dateKey == WidgetBridge.dateKey(now) }) else {
                return WeekOverviewEntry(date: now, days: [], dataError: WidgetBridge.refreshPrompt)
            }
            return WeekOverviewEntry(date: now, days: days)
        } catch {
            return WeekOverviewEntry(date: now, days: [], dataError: WidgetBridge.readErrorText(error))
        }
    }
}

struct WeekOverviewWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetBridge.weekKind, provider: WeekOverviewProvider()) { entry in
            let calendar = Calendar(identifier: .gregorian)
            let weekday = calendar.component(.weekday, from: entry.date)
            let monday = calendar.date(byAdding: .day, value: -((weekday + 5) % 7), to: entry.date) ?? entry.date
            WeekOverviewContent(entry: entry, monday: monday)
        }
        .configurationDisplayName("Aevum 本周概览")
        .description("查看一周每天的课程数量、首节课时间和待办。")
        .supportedFamilies([.systemLarge])
    }
}

private struct WeekOverviewContent: View {
    @Environment(\.colorScheme) private var scheme
    let entry: WeekOverviewEntry
    let monday: Date
    private let preferences = WidgetBridge.preferences()

    var body: some View {
        let dark = preferences.appearance == "dark" || (preferences.appearance == "system" && scheme == .dark)
        let calendar = Calendar(identifier: .gregorian)
        VStack(alignment: .leading, spacing: 8) {
            Text("本周概览").font(.headline)
            if let message = entry.dataError {
                Label(message, systemImage: "exclamationmark.circle").font(.subheadline)
            } else if entry.days.isEmpty {
                Label("打开 Aevum 刷新", systemImage: "arrow.clockwise").font(.subheadline)
            } else {
                ForEach(0..<7) { offset in
                    let date = calendar.date(byAdding: .day, value: offset, to: monday) ?? monday
                    let record = entry.days.first { calendar.isDate($0.date, inSameDayAs: date) }
                    let rows = record?.rows ?? []
                    let courses = rows.filter { !$0.task }
                    let tasks = rows.count - courses.count
                    Link(destination: WidgetBridge.link(day: WidgetBridge.dateKey(date))) {
                        HStack(spacing: 8) {
                            Text(["一", "二", "三", "四", "五", "六", "日"][offset])
                                .fontWeight(calendar.isDate(date, inSameDayAs: entry.date) ? .bold : .regular)
                                .frame(width: 25)
                            if let first = courses.first?.time { Text(first).monospacedDigit() }
                            Spacer()
                            Text(record == nil ? "当天数据未写入" : "\(courses.count) 门课 · \(tasks) 项待办")
                            if !courses.isEmpty {
                                Capsule().fill(Color.primary.opacity(0.4))
                                    .frame(width: CGFloat(min(48, courses.count * 7)), height: 4)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .font(.subheadline)
                }
            }
        }
        .foregroundStyle(dark ? Color.white : .black)
        .widgetURL(WidgetBridge.coursesURL)
        .containerBackground(for: .widget) { dark ? Color(white: 0.08) : .white }
    }
}

struct ClassActivityWidget: Widget {
    private typealias Context = ActivityViewContext<ClassActivityAttributes>

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: ClassActivityAttributes.self) { context in
            let hidden = hideDetails(context)
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title(context, hidden: hidden)).font(.headline).lineLimit(1)
                    Text([context.attributes.time, hidden ? "" : context.attributes.room]
                        .filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                if finished(context) { Text("已下课").font(.subheadline) }
                else { countdown(context, size: 18, width: 85) }
            }
            .padding()
            .widgetURL(destination(context))
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Text(finished(context) ? "已下课" : "距下课").font(.subheadline)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    countdown(context, size: 16, width: 74)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    Text(title(context, hidden: hideDetails(context)))
                        .font(.headline).lineLimit(1).minimumScaleFactor(0.8)
                }
            } compactLeading: {
                Image(systemName: finished(context) ? "checkmark.circle" : "clock")
            } compactTrailing: {
                countdown(context, size: 12, width: 52)
            } minimal: {
                Image(systemName: finished(context) ? "checkmark.circle" : "clock")
            }
            .widgetURL(destination(context))
        }
    }

    private func destination(_ context: Context) -> URL {
        let date = WidgetBridge.dateKey(context.attributes.start ?? context.state.end)
        return WidgetBridge.link(day: date, occurrence: context.attributes.occurrenceID)
    }

    private func finished(_ context: Context) -> Bool {
        context.isStale || context.state.ended || context.state.end <= .now
    }

    private func hideDetails(_ context: Context) -> Bool {
        // Activity attributes are also sanitized by the host, including builds
        // that have no shared App Group after signing.
        context.attributes.title == "正在上课" ||
            (WidgetBridge.sharedContainer != nil && WidgetBridge.preferences().hideDetails)
    }

    private func title(_ context: Context, hidden: Bool) -> String {
        if hidden { return finished(context) ? "课程已结束" : "正在上课" }
        return context.attributes.title
    }

    @ViewBuilder
    private func countdown(_ context: Context, size: CGFloat, width: CGFloat) -> some View {
        if finished(context) {
            Image(systemName: "checkmark").accessibilityLabel("已下课")
        } else {
            let end = context.state.end
            let start = min(context.attributes.start ?? .now, end)
            Text(timerInterval: start...end, countsDown: true)
                .monospacedDigit().lineLimit(1)
                .font(.system(size: size, weight: .medium))
                .minimumScaleFactor(0.75)
                .frame(width: width, alignment: .trailing)
                .contentTransition(.identity)
                .transaction { $0.disablesAnimations = true }
        }
    }
}
