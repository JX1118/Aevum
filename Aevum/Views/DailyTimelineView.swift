import SwiftUI
import UIKit

private enum AgendaLayout {
    static let cardRadius: CGFloat = 12
    static let tileRadius: CGFloat = 6
    static let spacing: CGFloat = 10
    static let title = Font.body.weight(.semibold)
    static let timeWidth: CGFloat = 52
}

private struct CurrentTimeRule: View {
    let theme: AppTheme

    var body: some View {
        HStack(spacing: 0) {
            Circle().frame(width: 6, height: 6)
            Rectangle().frame(height: 1.5)
        }
        .foregroundStyle(theme.ink)
        .shadow(color: theme.canvas, radius: 1)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct DailyTimelineView: View, Equatable {
    private enum Entry: Identifiable {
        case course(CourseOccurrence)
        case task(TaskOccurrence)

        var id: String {
            switch self {
            case .course(let item): "c-" + item.id
            case .task(let item): "t-" + item.id
            }
        }
        var minute: Int? {
            switch self {
            case .course(let item): item.start
            case .task(let item): item.task.time
            }
        }
    }

    let date: Date
    let model: AevumModel
    let theme: AppTheme
    let sheetTouches: ScheduleSheetTouches
    let highlightedCourse: String?
    let highlightedTask: String?
    let openCourse: (CourseOccurrence, CourseTint) -> Void
    let openTask: (TaskOccurrence) -> Void
    let add: () -> Void
    let route: (AevumSheet) -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.date == rhs.date && lhs.model === rhs.model && lhs.highlightedCourse == rhs.highlightedCourse && lhs.highlightedTask == rhs.highlightedTask
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showAllDayTasks = false
    @State private var completingTasks: Set<String> = []

    var body: some View {
        TimelineView(.everyMinute) { timeline(now: $0.date) }
    }

    private func timeline(now: Date) -> some View {
        let courses = ScheduleEngine.courses(on: date, in: model.data)
        let cards = courses + ScheduleEngine.cancelledCourses(on: date, in: model.data)
        let tasks = ScheduleEngine.tasks(on: date, in: model.data, today: now)
        let colors = ScheduleEngine.automaticTints(courses: courses, tasks: tasks)
        let visibleTasks = tasks.filter {
            !$0.progress.completed || model.data.settings.showCompleted || completingTasks.contains($0.id)
        }.sorted {
            let firstCompleted = $0.progress.completed && !completingTasks.contains($0.id)
            let secondCompleted = $1.progress.completed && !completingTasks.contains($1.id)
            return (firstCompleted ? 1 : 0, $0.task.time ?? 1440, -$0.task.priority.rawValue, $0.task.title, $0.id)
                < (secondCompleted ? 1 : 0, $1.task.time ?? 1440, -$1.task.priority.rawValue, $1.task.title, $1.id)
        }
        let allDay = visibleTasks.filter { $0.task.time == nil }
        let rows = (cards.map(Entry.course) + visibleTasks.filter { $0.task.time != nil }.map(Entry.task)).enumerated().sorted {
            ($0.element.minute ?? 1440, $0.offset) < ($1.element.minute ?? 1440, $1.offset)
        }.map(\.element)
        let today = SchoolCalendar.day(now)
        let isToday = SchoolCalendar.day(date) == today
        let past = date < today
        let minute = SchoolCalendar.minutes(now)
        let activeCourses = isToday ? courses.filter { $0.start <= minute && minute < $0.end } : []
        let nextCourse = isToday && activeCourses.isEmpty ? courses.first(where: { $0.start > minute }) : nil
        let finished = isToday && !courses.isEmpty && courses.allSatisfy { $0.end <= minute }
        let empty = rows.isEmpty && allDay.isEmpty
        return VStack(alignment: .leading, spacing: 12) {
            if empty {
                HStack {
                    Text("这天没有安排")
                        .font(.body)
                        .foregroundStyle(theme.muted)
                    Spacer()
                    Button("添加安排", systemImage: "plus", action: add)
                        .font(.subheadline.weight(.semibold))
                        .buttonStyle(.glass)
                        .buttonBorderShape(.capsule)
                        .controlSize(.large)
                }
                .padding(.vertical, 12)
                .transition(.opacity)
            } else {
                HStack(alignment: .firstTextBaseline) {
                    Text("课程与待办")
                        .font(.title3.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    let unfinished = tasks.filter { !$0.progress.completed }.count
                    Text(finished ? "课程已结束 · \(unfinished) 项待办" : "\(courses.count) 门课 · \(unfinished) 项待办")
                        .font(.subheadline)
                        .foregroundStyle(theme.muted)
                }
            }
            if !allDay.isEmpty {
                let expandable = !rows.isEmpty && allDay.count > 2
                let expanded = showAllDayTasks || allDay.contains { $0.id == highlightedTask }
                VStack(alignment: .leading, spacing: AgendaLayout.spacing) {
                    HStack {
                        Text("全天待办").accessibilityAddTraits(.isHeader)
                        Spacer()
                        if expandable {
                            Button {
                                withAnimation(reduceMotion ? nil : .smooth(duration: 0.22)) {
                                    showAllDayTasks.toggle()
                                }
                            } label: {
                                Label(expanded ? "收起" : "还有 \(allDay.count - 2) 项",
                                      systemImage: expanded ? "chevron.up" : "chevron.down")
                                    .frame(minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(theme.muted)
                    ForEach(allDay.prefix(expandable && !expanded ? 2 : allDay.count)) { task in
                        taskRow(task, tint: colors[.task(task.id)] ?? task.task.tint)
                            .id("t-" + task.id)
                            .transition(taskTransition)
                    }
                }
            }
            if !rows.isEmpty {
                VStack(spacing: AgendaLayout.spacing) {
                    let currentMarker = rows.first { ($0.minute ?? 1440) >= minute }?.id
                    ForEach(rows) { row in
                        if isToday && row.id == currentMarker {
                            currentTime(minute)
                        }
                        HStack(alignment: .top, spacing: 9) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(row.minute.map(SchoolCalendar.clock) ?? "全天")
                                    .font(.system(.subheadline, design: .monospaced, weight: .semibold))
                                    .foregroundStyle(theme.ink)
                                if case .course(let course) = row {
                                    Rectangle().fill(theme.line).frame(width: 1, height: 11)
                                        .accessibilityHidden(true)
                                    Text(SchoolCalendar.clock(course.end))
                                        .font(.system(.caption, design: .monospaced))
                                        .foregroundStyle(theme.muted)
                                }
                            }
                            .frame(width: AgendaLayout.timeWidth, alignment: .center)
                            .padding(.top, 10)
                            switch row {
                            case .course(let course):
                                let status = activeCourses.contains(where: { $0.id == course.id }) ? "进行中"
                                    : (nextCourse?.id == course.id ? "下一节" : nil)
                                courseRow(course, tint: colors[.course(course.id)] ?? course.course.tint,
                                          status: status, ended: past || (isToday && course.end <= minute))
                            case .task(let task):
                                taskRow(task, tint: colors[.task(task.id)] ?? task.task.tint)
                            }
                        }
                        .id(row.id)
                        .transition(row.id.hasPrefix("t-") ? taskTransition : .opacity)
                    }
                    if isToday && currentMarker == nil { currentTime(minute) }
                }
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.23), value: activeCourses.map(\.id))
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.23), value: finished)
    }

    private func currentTime(_ minute: Int) -> some View {
        HStack(spacing: 9) {
            Text(SchoolCalendar.clock(minute))
                .font(.caption.monospacedDigit().weight(.semibold))
                .frame(width: AgendaLayout.timeWidth)
            CurrentTimeRule(theme: theme)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("当前时间 \(SchoolCalendar.clock(minute))")
    }

    private func courseRow(_ item: CourseOccurrence, tint: CourseTint, status: String?, ended: Bool) -> some View {
        let periods = item.first.number == item.last.number
            ? "第 \(item.first.number) 节"
            : "第 \(item.first.number)–\(item.last.number) 节"
        let cancelled = item.change?.kind == .cancel
        let subdued = cancelled || ended
        let location = [item.room, item.course.teacher].filter { !$0.isEmpty }.joined(separator: " · ")
        return Button {
            openCourse(item, tint)
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(item.course.name)
                        .font(AgendaLayout.title)
                        .strikethrough(cancelled)
                        .lineLimit(2)
                    Spacer(minLength: 0)
                    if let status {
                        Text(status).font(.caption.weight(.semibold)).fixedSize()
                    }
                }
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if let change = item.displayChange {
                        Text(change.title).fontWeight(.semibold).fixedSize()
                    }
                    Text(periods).fixedSize()
                    if !location.isEmpty { Text(location).lineLimit(2) }
                }
                .font(.footnote)
            }
            .padding(.vertical, 12)
            .padding(.leading, 15)
            .padding(.trailing, 10)
            .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
            .foregroundStyle(subdued ? theme.muted : tint.appInk)
            .background(subdued ? theme.surface : tint.appFill)
            .overlay(alignment: .leading) {
                Rectangle().fill(cancelled ? theme.line : status == nil ? tint.band : theme.ink)
                    .frame(width: 4)
            }
            .overlay {
                let highlighted = highlightedCourse == item.id
                RoundedRectangle(cornerRadius: AgendaLayout.cardRadius)
                    .fill(tint.band.opacity(highlighted && !reduceMotion ? 0.34 : 0))
                    .overlay {
                        RoundedRectangle(cornerRadius: AgendaLayout.cardRadius)
                            .strokeBorder(highlighted ? theme.ink : subdued ? theme.line : .clear,
                                          lineWidth: highlighted ? 2 : 1)
                    }
                    .allowsHitTesting(false)
            }
            .clipShape(RoundedRectangle(cornerRadius: AgendaLayout.cardRadius))
            .contentShape(RoundedRectangle(cornerRadius: AgendaLayout.cardRadius))
        }
        .buttonStyle(ScheduleTileTapStyle())
        .contextMenu { CourseQuickActions(model: model, event: item, route: route) }
        .accessibilityIdentifier("course-\(item.course.name)")
        .background {
            ScheduleSheetTapTarget(touches: sheetTouches) { openCourse(item, tint) }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private func taskRow(_ item: TaskOccurrence, tint: CourseTint?) -> some View {
        let days = SchoolCalendar.distance(.now, date)
        let importantDeadline = days > 0 ? "重要截止 · 还有 \(days) 天" : "重要截止"
        return HStack(spacing: 1) {
            Button {
                toggleTask(item)
            } label: {
                Image(systemName: item.progress.completed ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 20, weight: .medium))
                    .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                    .foregroundStyle(item.progress.completed ? theme.muted : (tint?.appInk ?? theme.ink))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(ScheduleTileTapStyle())
            .disabled(completingTasks.contains(item.id))
            .accessibilityLabel(item.progress.completed ? "取消完成\(item.task.title)" : "完成\(item.task.title)")
            Button {
                openTask(item)
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.task.title)
                        .font(AgendaLayout.title)
                        .lineLimit(2)
                        .strikethrough(item.progress.completed)
                        .foregroundStyle(item.progress.completed ? theme.muted : (tint?.appInk ?? theme.ink))
                    let total = item.task.subtasks.count
                    let checked = item.task.subtasks.filter { item.progress.checked.contains($0.id) }.count
                    let details: [String] = [
                        item.task.priority == .normal || item.task.important == true || item.task.isExam == true ? "" : "\(item.task.priority.title)优先级",
                        item.carried && item.task.isExam != true ? "已顺延" : "",
                        item.task.isExam == true ? (item.task.examRoom ?? "") : "",
                        item.task.isExam == true ? ExamCountdown.label(day: date, time: item.task.time, end: item.task.examEnd) : item.task.important == true ? importantDeadline : "",
                        item.task.courseLink.flatMap { link in model.data.courses.first { $0.id == link.courseID }?.name } ?? "",
                        total > 0 ? "子任务 \(checked)/\(total)" : ""
                    ].filter { !$0.isEmpty }
                    if !details.isEmpty {
                        Text(details.joined(separator: " · "))
                            .font(.footnote)
                            .lineLimit(2)
                            .foregroundStyle(theme.muted)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                .padding(.vertical, 8)
                .padding(.trailing, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(ScheduleTileTapStyle())
            .background {
                ScheduleSheetTapTarget(touches: sheetTouches) { openTask(item) }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .background(tint?.appFill ?? theme.surface, in: RoundedRectangle(cornerRadius: AgendaLayout.cardRadius))
        .overlay {
            let highlighted = highlightedTask == item.id
            RoundedRectangle(cornerRadius: AgendaLayout.cardRadius)
                .strokeBorder(highlighted ? theme.ink : theme.line, lineWidth: highlighted ? 2 : 1)
                .allowsHitTesting(false)
        }
    }

    private var taskTransition: AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96, anchor: .top))
    }

    private func toggleTask(_ item: TaskOccurrence) {
        let stagesCompletion = !reduceMotion && !item.progress.completed
        if stagesCompletion { completingTasks.insert(item.id) }
        let saved = withAnimation(reduceMotion ? nil : .easeOut(duration: 0.17)) { model.toggle(item, on: date) }
        if saved && item.progress.completed { AppFeedback.selection() }
        guard stagesCompletion else { return }
        guard saved else {
            completingTasks.remove(item.id)
            return
        }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(170))
            withAnimation(.smooth(duration: 0.24, extraBounce: 0)) { _ = completingTasks.remove(item.id) }
        }
    }
}

struct WeekGridHeadings: View {
    static let height: CGFloat = 54

    let date: Date
    let theme: AppTheme
    let selectDate: (Date) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var presentedDate: Date?

    var body: some View {
        let visible = presentedDate ?? date
        let monday = SchoolCalendar.monday(visible)
        let today = SchoolCalendar.day(.now)

        GeometryReader { geometry in
            let columnWidth = max(1, (geometry.size.width - WeekGridView.railWidth) / 7)
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    Text(visible.chinese("M月"))
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(theme.muted)
                        .contentTransition(reduceMotion ? .identity : .numericText(value: monday.timeIntervalSinceReferenceDate))
                        .frame(width: WeekGridView.railWidth, height: Self.height - 1)
                        .accessibilityLabel(visible.chinese("yyyy年M月"))
                    ForEach(SchoolCalendar.weekdays.indices, id: \.self) { index in
                        let day = SchoolCalendar.add(index, to: monday)
                        let selected = day == SchoolCalendar.day(visible)
                        Button { selectDate(SchoolCalendar.add(index, to: SchoolCalendar.monday(date))) } label: {
                            VStack(spacing: 3) {
                                Text(SchoolCalendar.weekdays[index])
                                    .font(.footnote.weight(.semibold))
                                Text(day.chinese("d"))
                                    .font(.footnote.monospacedDigit().weight(.medium))
                                    .contentTransition(reduceMotion ? .identity : .numericText(value: day.timeIntervalSinceReferenceDate))
                                    .frame(minWidth: 28, minHeight: 20)
                                    .foregroundStyle(selected ? theme.canvas : theme.muted)
                                    .background(selected ? theme.ink : .clear, in: Capsule())
                                Circle()
                                    .fill(day == today ? theme.ink : .clear)
                                    .frame(width: 4, height: 4)
                                    .accessibilityHidden(true)
                            }
                            .frame(width: columnWidth, height: Self.height - 1)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(ScheduleTileTapStyle())
                        .accessibilityLabel(day.chinese("M月d日 EEEE") + (day == today ? "，今天" : ""))
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                Rectangle().fill(theme.line).frame(height: 1)
            }
        }
        .frame(height: Self.height)
        .background(theme.canvas)
        .onChange(of: date, initial: true) { _, next in
            withAnimation(reduceMotion || presentedDate == nil ? nil : .easeInOut(duration: 0.28)) {
                presentedDate = next
            }
        }
    }
}

struct WeekGridView: View, Equatable {
    let bottomInset: CGFloat
    let dates: [Date]
    let model: AevumModel
    let theme: AppTheme
    let sheetTouches: ScheduleSheetTouches
    let openCourse: (CourseOccurrence, CourseTint) -> Void
    let canOpen: () -> Bool
    let highlightedDate: Date?
    let highlightedItem: String?
    let openTask: (TaskOccurrence, Date) -> Void
    let addCourse: (Date, ClosedRange<Int>) -> Void
    let periodSelectionChanged: (Bool) -> Void
    let highlightToday: Bool
    let route: (AevumSheet) -> Void
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.bottomInset == rhs.bottomInset && lhs.dates == rhs.dates && lhs.model === rhs.model && lhs.highlightToday == rhs.highlightToday
            && lhs.highlightedDate == rhs.highlightedDate && lhs.highlightedItem == rhs.highlightedItem
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showAllTasks = false
    @State private var periodSelection: PeriodSelection?

    static let railWidth: CGFloat = 42
    private var readable: Bool { model.data.settings.readableWeek == true }
    private var taskHeight: CGFloat { readable ? 48 : 44 }
    private let taskSpacing: CGFloat = 3
    private let collapsedTaskLimit = 2

    var body: some View {
        let today = Date.now
        let deadlines = ScheduleEngine.linkedDeadlines(in: model.data)
        let courses = dates.map { ScheduleEngine.weeklyCourses(on: $0, in: model.data) }
        let allTasks = dates.map {
            ScheduleEngine.tasks(on: $0, in: model.data, today: today, linkedDeadlines: deadlines)
        }
        let colors = zip(courses, allTasks).map { scheduled, tasks in
            ScheduleEngine.automaticTints(courses: scheduled.filter { !$0.isOtherWeek && !$0.isCancelled }.map(\.occurrence),
                                          tasks: tasks)
        }
        let tasks = allTasks.map { day in
            day.filter { !$0.progress.completed || model.data.settings.showCompleted }
        }
        let maxCount = tasks.map(\.count).max() ?? 0
        let revealSavedTask = tasks.contains { day in day.contains { "t-" + $0.id == highlightedItem } }
        let visible = showAllTasks || revealSavedTask ? maxCount : min(maxCount, collapsedTaskLimit)
        let taskBand = maxCount == 0 ? 0 : CGFloat(visible) * (taskHeight + taskSpacing) + 5
        let expansionHeight: CGFloat = maxCount > collapsedTaskLimit ? 44 : 0

        GeometryReader { viewport in
            if let term = model.data.activeTerm, !term.periods.isEmpty {
                let columnWidth = max(1, (viewport.size.width - Self.railWidth) / 7)
                let gridHeight = viewport.size.height - taskBand - expansionHeight
                let rowHeight = max(readable ? 56 : 44, floor(gridHeight / CGFloat(term.periods.count)))
                ScrollViewReader { proxy in
                    ScrollView(.vertical) {
                        VStack(spacing: 0) {
                            if maxCount > 0 {
                                weeklyTasks(tasks, colors: colors, width: columnWidth, visible: visible)
                                if maxCount > collapsedTaskLimit {
                                    Button {
                                        withAnimation(reduceMotion ? nil : .smooth(duration: 0.24)) {
                                            showAllTasks.toggle()
                                        }
                                    } label: {
                                        Label(showAllTasks ? "收起待办" : "展开全部待办",
                                              systemImage: showAllTasks ? "chevron.up" : "chevron.down")
                                            .font(.footnote.weight(.medium))
                                            .foregroundStyle(theme.muted)
                                            .frame(maxWidth: .infinity, minHeight: 44)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(GlassPressStyle())
                                }
                                Rectangle().fill(theme.line).frame(height: 1)
                            }
                            grid(term: term, courses: courses, colors: colors, columnWidth: columnWidth, rowHeight: rowHeight)
                        }
                    }
                    .contentMargins(.bottom, bottomInset, for: .scrollContent)
                    .scrollIndicators(.hidden)
                    .onChange(of: revealSavedTask, initial: true) {
                        if revealSavedTask { showAllTasks = true }
                    }
                    .task(id: highlightedItem) {
                        guard let highlightedItem else { return }
                        await Task.yield()
                        guard !Task.isCancelled else { return }
                        withAnimation(reduceMotion ? nil : .smooth(duration: 0.26)) {
                            proxy.scrollTo(highlightedItem, anchor: .center)
                        }
                    }
                }
            }
        }
        .accessibilityIdentifier("weekly-timetable")
    }

    private func weeklyTasks(_ tasks: [[TaskOccurrence]], colors: [[ScheduleEngine.TintKey: CourseTint]],
                             width: CGFloat, visible: Int) -> some View {
        HStack(alignment: .top, spacing: 0) {
            Text("待办")
                .font(.caption.weight(.semibold))
                .foregroundStyle(theme.muted)
                .frame(width: Self.railWidth, height: taskHeight)
                .accessibilityAddTraits(.isHeader)
            ForEach(dates.indices, id: \.self) { index in
                VStack(spacing: taskSpacing) {
                    ForEach(tasks[index].prefix(visible)) { task in
                        weeklyTask(task, on: dates[index], tint: colors[index][.task(task.id)] ?? task.task.tint, width: width)
                            .id("t-" + task.id)
                    }
                }
                .frame(width: width)
            }
        }
        .padding(.vertical, 4)
    }

    private func weeklyTask(_ item: TaskOccurrence, on day: Date, tint: CourseTint?, width: CGFloat) -> some View {
        let completed = item.progress.completed
        let clock = item.task.time.map(SchoolCalendar.clock)
        return Button { openTask(item, day) } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    if completed || item.task.important == true || item.task.isExam == true {
                        Image(systemName: completed ? "checkmark" : item.task.isExam == true ? "pencil" : "flag.fill")
                            .font(.system(size: 9, weight: .semibold))
                            .accessibilityHidden(true)
                    }
                    Text(item.task.title)
                        .font(.system(size: readable ? 13 : 12, weight: .semibold))
                        .lineLimit(clock == nil ? 2 : 1)
                        .strikethrough(completed)
                }
                if let clock {
                    Text(clock)
                        .font(.system(size: 10, design: .monospaced))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            }
            .padding(.horizontal, 3)
            .frame(width: max(1, width - 2), height: taskHeight, alignment: .leading)
            .foregroundStyle(completed ? theme.muted : (tint?.appInk ?? theme.ink))
            .background(tint?.appFill ?? theme.selection, in: RoundedRectangle(cornerRadius: AgendaLayout.tileRadius))
            .overlay {
                if highlightedItem == "t-" + item.id {
                    RoundedRectangle(cornerRadius: AgendaLayout.tileRadius).strokeBorder(theme.ink, lineWidth: 2).allowsHitTesting(false)
                }
            }
            .frame(width: width)
            .contentShape(Rectangle())
        }
        .buttonStyle(ScheduleTileTapStyle())
        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.90, anchor: .top)))
        .contextMenu {
            Button(completed ? "标记为未完成" : "标记为完成", systemImage: completed ? "circle" : "checkmark.circle") {
                if withAnimation(reduceMotion ? nil : .smooth(duration: 0.24), { model.toggle(item, on: day) }) {
                    if completed { AppFeedback.selection() }
                }
            }
        }
        .accessibilityLabel("待办，\(item.task.title)，\(day.chinese("M月d日 EEEE"))，\(clock ?? "全天")，\(completed ? "已完成" : "未完成")")
        .background {
            ScheduleSheetTapTarget(touches: sheetTouches) { openTask(item, day) }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private func grid(term: Term, courses: [[ScheduleEngine.WeeklyCourse]], colors: [[ScheduleEngine.TintKey: CourseTint]],
                      columnWidth: CGFloat, rowHeight: CGFloat) -> some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(spacing: 0) {
                ForEach(term.periods) { period in
                    VStack(spacing: 1) {
                        Text("\(period.number)")
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .foregroundStyle(theme.ink)
                        Text(SchoolCalendar.clock(period.start))
                        Text(SchoolCalendar.clock(period.end))
                    }
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(theme.muted)
                    .frame(width: Self.railWidth, height: rowHeight)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("第 \(period.number) 节，从 \(SchoolCalendar.clock(period.start)) 到 \(SchoolCalendar.clock(period.end))")
                }
            }

            HStack(alignment: .top, spacing: 0) {
                ForEach(dates.indices, id: \.self) { index in
                    dayColumn(dates[index], term: term, courses: courses[index], colors: colors[index],
                              width: columnWidth, rowHeight: rowHeight)
                }
            }
            .background {
                Canvas { context, size in
                    var dividers = Path()
                    for index in 1...term.periods.count {
                        let y = CGFloat(index) * rowHeight - 0.4
                        dividers.move(to: CGPoint(x: 0, y: y))
                        dividers.addLine(to: CGPoint(x: size.width, y: y))
                    }
                    context.stroke(dividers, with: .color(theme.line), style: StrokeStyle(lineWidth: 0.7, dash: [2, 3]))
                }
                .accessibilityHidden(true)
            }
        }
    }

    private func dayColumn(_ day: Date, term: Term, courses: [ScheduleEngine.WeeklyCourse],
                           colors: [ScheduleEngine.TintKey: CourseTint], width: CGFloat, rowHeight: CGFloat) -> some View {
        let ranges = Set(courses.map(\.periods)).sorted {
            ($0.lowerBound, $0.upperBound) < ($1.lowerBound, $1.upperBound)
        }
        let placements = columns(ranges, width: width)
        let height = CGFloat(term.periods.count) * rowHeight

        return ZStack(alignment: .topLeading) {
            Rectangle().fill(.clear)
                .contentShape(Rectangle())
                .gesture(WeekLongPress { state, touch in
                    updateSelection(state, touch: touch, day: day, rowHeight: rowHeight, count: term.periods.count)
                })
                .accessibilityHidden(true)
            ForEach(placements) { placed in
                let matching = courses.filter { placed.ranges.contains($0.periods) }
                let laneWidth = width / CGFloat(placed.laneCount)
                if let main = matching.first(where: { !$0.isOtherWeek && !$0.isCancelled }) ?? matching.first {
                    let tint = colors[.course(main.id)] ?? ScheduleEngine.courseTint(main.occurrence.course)
                    let targetID = matching.first { "c-" + $0.id == highlightedItem }.map { "c-" + $0.id }
                    let open = {
                        guard canOpen() else { return }
                        if matching.count > 1 {
                            route(.courses(matching.map { row in
                                CourseDetailEntry(row.occurrence, tint: row.isOtherWeek ? nil : colors[.course(row.id)] ?? ScheduleEngine.courseTint(row.occurrence.course),
                                                  isOtherWeek: row.isOtherWeek)
                            }))
                        } else {
                            openCourse(main.occurrence, tint)
                        }
                    }
                    Button(action: open) {
                        courseTile(main, tint: tint, count: matching.count, width: max(1, laneWidth - 2),
                                   height: CGFloat(placed.periods.count) * rowHeight - 3, focused: targetID != nil,
                                   grouped: placed.ranges.count > 1)
                            .overlay(alignment: .topTrailing) {
                                if matching.count > 1 { overlapCount(matching.count) }
                            }
                            .frame(width: laneWidth, height: CGFloat(placed.periods.count) * rowHeight)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(ScheduleTileTapStyle())
                    .contextMenu {
                        if !main.isOtherWeek && !main.isCancelled {
                            CourseQuickActions(model: model, event: main.occurrence, route: route)
                        }
                    }
                    .accessibilityLabel(matching.count > 1
                                        ? "查看此时段的 \(matching.count) 门课，第 \(placed.periods.lowerBound) 到 \(placed.periods.upperBound) 节"
                                        : "\(main.occurrence.course.name)\(main.status.map { "，" + $0 } ?? "")，第 \(placed.periods.lowerBound) 到 \(placed.periods.upperBound) 节")
                    .background {
                        ScheduleSheetTapTarget(touches: sheetTouches, action: open)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                    .offset(x: CGFloat(placed.lane) * laneWidth,
                            y: CGFloat(placed.periods.lowerBound - 1) * rowHeight)
                    .id(targetID ?? "c-" + main.id)
                }
            }
            if let selection = periodSelection, selection.day == day, !selection.cancelled {
                selectionTile(selection, width: width, rowHeight: rowHeight)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .transition(.opacity)
            }
        }
        .frame(width: width, height: height, alignment: .topLeading)
        .background {
            if day == highlightedDate || day == SchoolCalendar.day(.now) {
                RoundedRectangle(cornerRadius: AgendaLayout.tileRadius)
                    .fill(theme.ink.opacity(day == highlightedDate ? 0.09 : highlightToday ? 0.055 : 0.023))
                    .padding(.horizontal, 1)
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .topLeading) {
            if day == SchoolCalendar.day(.now) {
                TimelineView(.everyMinute) { tick in
                    let minute = SchoolCalendar.minutes(tick.date)
                    if let row = Self.currentRow(minute, in: term.periods), day == SchoolCalendar.day(tick.date) {
                        CurrentTimeRule(theme: theme)
                            .offset(y: max(0, min(height - 6, row * rowHeight - 3)))
                    }
                }
                .allowsHitTesting(false)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: highlightedDate)
    }

    // Breaks occupy no space in the period grid. Pin the rule to the shared edge.
    static func currentRow(_ minute: Int, in periods: [Period]) -> CGFloat? {
        guard let first = periods.first, let last = periods.last,
              minute >= first.start, minute <= last.end else { return nil }
        for (index, period) in periods.enumerated() where minute <= period.end {
            let fraction = CGFloat(max(0, minute - period.start)) / CGFloat(max(1, period.end - period.start))
            return CGFloat(index) + fraction
        }
        return nil
    }

    private func overlapCount(_ count: Int) -> some View {
        Text("+\(count - 1)")
            .font(.system(size: 10, weight: .bold).monospacedDigit())
            .foregroundStyle(theme.badgeText)
            .padding(.horizontal, 3)
            .frame(minWidth: 20, minHeight: 16)
            .background(theme.badgeBackground, in: Capsule())
            .overlay { Capsule().strokeBorder(theme.badgeBorder, lineWidth: 1) }
            .accessibilityHidden(true)
    }

    private struct PeriodSelection {
        let day: Date
        let anchor: Int
        let start: CGPoint
        var end: Int
        var fingerY: CGFloat
        var cancelled = false
        var range: ClosedRange<Int> { min(anchor, end)...max(anchor, end) }
    }

    private func updateSelection(_ state: UIGestureRecognizer.State, touch: CGPoint, day: Date,
                                 rowHeight: CGFloat, count: Int) {
        let slot = Int(min(CGFloat(count - 1), max(0, floor(touch.y / rowHeight)))) + 1
        switch state {
        case .began:
            AppFeedback.selection()
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) {
                periodSelection = PeriodSelection(day: day, anchor: slot, start: touch, end: slot, fingerY: touch.y)
            }
            periodSelectionChanged(true)
        case .changed, .ended:
            guard var selection = periodSelection, selection.day == day else { return }
            let dx = abs(touch.x - selection.start.x)
            let dy = abs(touch.y - selection.start.y)
            if dx > max(24, 1.35 * dy) { selection.cancelled = true }
            if state == .changed && !selection.cancelled && slot != selection.end {
                AppFeedback.selection()
            }
            selection.end = slot
            selection.fingerY = min(CGFloat(count) * rowHeight, max(0, touch.y))
            if state == .changed {
                periodSelection = selection
            } else {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { periodSelection = nil }
                periodSelectionChanged(false)
                if !selection.cancelled { addCourse(day, selection.range) }
            }
        case .cancelled, .failed:
            if periodSelection?.day == day {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { periodSelection = nil }
                periodSelectionChanged(false)
            }
        default:
            break
        }
    }

    private func selectionTile(_ selection: PeriodSelection, width: CGFloat, rowHeight: CGFloat) -> some View {
        let range = selection.range
        let label = range.count == 1 ? "\(range.lowerBound)" : "\(range.lowerBound)–\(range.upperBound)"
        let top = min(CGFloat(selection.anchor - 1) * rowHeight, selection.fingerY)
        let bottom = max(CGFloat(selection.anchor) * rowHeight, selection.fingerY)
        return RoundedRectangle(cornerRadius: AgendaLayout.tileRadius)
            .fill(theme.ink.opacity(0.12))
            .overlay { RoundedRectangle(cornerRadius: AgendaLayout.tileRadius).strokeBorder(theme.ink.opacity(0.8), lineWidth: 1.5) }
            .overlay(alignment: .top) {
                Text(label)
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .contentTransition(reduceMotion ? .identity : .numericText(value: Double(selection.end)))
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: selection.end)
                    .padding(.top, 7)
            }
            .frame(width: max(1, width - 2), height: bottom - top - 2)
            .offset(x: 1, y: top + 1)
    }

    private func courseTile(_ entry: ScheduleEngine.WeeklyCourse, tint: CourseTint, count: Int,
                            width: CGFloat, height: CGFloat, focused: Bool, grouped: Bool) -> some View {
        let item = entry.occurrence
        let muted = entry.isOtherWeek || entry.isCancelled
        let top: CGFloat = entry.status != nil || count > 1 ? 18 : 6
        let usableHeight = max(1, height - top - 3)
        let titleSize: CGFloat = readable ? 14 : 12
        let titleLineHeight = ceil(titleSize * 1.25)
        let periodText = item.first.number == item.last.number
            ? "第\(item.first.number)节" : "\(item.first.number)–\(item.last.number)节"
        let detail = grouped ? periodText : item.room
        let showDetail = !detail.isEmpty && usableHeight >= titleLineHeight + 15
        let availableLines = Int((usableHeight - (showDetail ? 15 : 0)) / titleLineHeight)
        return VStack(alignment: .leading, spacing: 2) {
            Text(item.course.name)
                .font(.system(size: titleSize, weight: .semibold))
                .lineLimit(min(3, max(1, availableLines)))
                .minimumScaleFactor(0.9)
                .fixedSize(horizontal: false, vertical: true)
            if showDetail {
                Text(detail)
                    .font(.system(size: readable ? 11 : 10, weight: .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
        }
        .padding(.horizontal, 3)
        .padding(.top, top)
        .padding(.bottom, 3)
        .frame(width: width, height: height, alignment: .topLeading)
        .foregroundStyle(muted ? theme.muted : tint.appInk)
        .background(muted ? theme.selection : tint.appFill)
        .overlay(alignment: .top) {
            if let status = entry.status {
                Text(status)
                    .font(.system(size: 10, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .foregroundStyle(theme.ink)
                    .frame(maxWidth: .infinity)
                    .padding(.trailing, count > 1 ? 20 : 0)
                    .frame(height: 16)
                    .background(theme.ink.opacity(0.08))
            } else {
                Rectangle().fill(tint.band).frame(height: 3)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: AgendaLayout.tileRadius))
        .overlay {
            if focused {
                RoundedRectangle(cornerRadius: AgendaLayout.tileRadius).strokeBorder(theme.ink, lineWidth: 2).allowsHitTesting(false)
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: AgendaLayout.tileRadius))
    }

    private struct Placement: Identifiable {
        let periods: ClosedRange<Int>
        let ranges: Set<ClosedRange<Int>>
        let lane: Int
        let laneCount: Int
        var id: ClosedRange<Int> { periods }
    }

    private func columns(_ ranges: [ClosedRange<Int>], width: CGFloat) -> [Placement] {
        var ends: [Int] = []
        var pending: [(ClosedRange<Int>, Int)] = []
        var placements: [Placement] = []
        // Keep a full tap target per lane. Narrow columns use one expandable stack.
        func flush() {
            guard let first = pending.first, let end = ends.max() else { return }
            if ends.count > 1 && width < CGFloat(ends.count) * 44 {
                placements.append(Placement(periods: first.0.lowerBound...end, ranges: Set(pending.map { $0.0 }),
                                            lane: 0, laneCount: 1))
            } else {
                placements += pending.map { Placement(periods: $0.0, ranges: [$0.0], lane: $0.1, laneCount: ends.count) }
            }
            pending.removeAll(keepingCapacity: true)
            ends.removeAll(keepingCapacity: true)
        }
        for periods in ranges {
            if let end = ends.max(), end < periods.lowerBound {
                flush()
            }
            let lane = ends.firstIndex { $0 < periods.lowerBound } ?? ends.count
            if lane == ends.count {
                ends.append(periods.upperBound)
            } else {
                ends[lane] = periods.upperBound
            }
            pending.append((periods, lane))
        }
        flush()
        return placements
    }
}

private struct WeekLongPress: UIGestureRecognizerRepresentable {
    let action: (UIGestureRecognizer.State, CGPoint) -> Void

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let gesture = UILongPressGestureRecognizer()
        gesture.minimumPressDuration = 0.35
        gesture.allowableMovement = 12
        return gesture
    }

    func handleUIGestureRecognizerAction(_ gesture: UILongPressGestureRecognizer, context: Context) {
        action(gesture.state, context.converter.localLocation)
    }
}


private final class SchedulePagingScrollView: UIScrollView {
    override func touchesShouldCancel(in view: UIView) -> Bool { true }
}

// Observe coalesced touch samples without competing with the scroll view's native pan.
private final class PagingTouchSample: UIGestureRecognizer {
    private weak var finger: UITouch?
    private var start = CGPoint.zero
    private var latest = CGPoint.zero
    private var startedAt: TimeInterval = 0
    private var sampledAt: TimeInterval = 0

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard finger == nil, let touch = touches.first else { return }
        finger = touch
        start = touch.location(in: nil)
        latest = start
        startedAt = touch.timestamp
        sampledAt = startedAt
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) { record(touches) }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        record(touches)
        finger = nil
        state = .failed
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        latest = start
        finger = nil
        state = .failed
    }

    private func record(_ touches: Set<UITouch>) {
        guard let finger, touches.contains(finger) else { return }
        latest = finger.location(in: nil)
        sampledAt = finger.timestamp
    }

    func quickDirection(width: CGFloat) -> Int? {
        let dx = latest.x - start.x
        let dy = latest.y - start.y
        guard sampledAt - startedAt <= 0.2, abs(dx) >= min(84, width * 0.24),
              abs(dx) > abs(dy) * 1.5 else { return nil }
        return dx < 0 ? 1 : -1
    }
}

struct SchedulePager<Page: View, Header: View>: UIViewControllerRepresentable {
    @Binding var date: Date
    let step: Int
    var jumpsImmediately = false
    var pageRevision: AnyHashable = 0
    let onPageSettling: (Date) -> Void
    var headerHeight: CGFloat = 0
    let header: Header
    @ViewBuilder let page: (Date, @escaping () -> Bool, @escaping (Bool) -> Void) -> Page

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeUIViewController(context: Context) -> Controller { Controller(pager: self) }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.update(pager: self)
    }

    final class Controller: UIViewController, UIScrollViewDelegate {
        private var pager: SchedulePager
        private let scrollView = SchedulePagingScrollView()
        private let touchSample = PagingTouchSample()
        private let headerHost: UIHostingController<Header>
        private var headerHeight: NSLayoutConstraint?
        private var hosts: [Int: UIHostingController<Page>] = [:]
        private var anchorDate: Date
        private var selectedDate: Date
        private var centerIndex: Int { 1024 }
        private var lastIndex: Int { 2048 }
        private var selectedIndex: Int { index(for: selectedDate) }
        private var observedDate: Date
        private var pendingDate: Date?
        private var programmaticDate: Date?
        private var flickOffset: CGFloat?
        private var needsPageRefresh = false
        private var neighborsTask: Task<Void, Never>?
        private var viewportSize = CGSize.zero
        private var swiping = false
        private var selectingPeriods = false

        init(pager: SchedulePager) {
            self.pager = pager
            anchorDate = pager.step == 7 ? SchoolCalendar.monday(pager.date) : SchoolCalendar.day(pager.date)
            selectedDate = pager.date
            observedDate = pager.date
            headerHost = UIHostingController(rootView: pager.header)
            super.init(nibName: nil, bundle: nil)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

        override func loadView() {
            let container = UIView()
            container.addSubview(scrollView)
            scrollView.frame = container.bounds
            scrollView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view = container
            scrollView.delegate = self
            scrollView.backgroundColor = .systemBackground
            scrollView.contentInsetAdjustmentBehavior = .never
            scrollView.isPagingEnabled = true
            scrollView.decelerationRate = .fast
            touchSample.cancelsTouchesInView = false
            touchSample.delaysTouchesEnded = false
            scrollView.addGestureRecognizer(touchSample)
            scrollView.isDirectionalLockEnabled = true
            scrollView.delaysContentTouches = false
            scrollView.canCancelContentTouches = true
            scrollView.showsHorizontalScrollIndicator = false
            scrollView.showsVerticalScrollIndicator = false
            scrollView.scrollsToTop = false

            headerHost.safeAreaRegions = []
            addChild(headerHost)
            let headerView = headerHost.view!
            headerView.backgroundColor = .clear
            headerView.translatesAutoresizingMaskIntoConstraints = false
            scrollView.addSubview(headerView)
            let frame = scrollView.frameLayoutGuide
            let height = headerView.heightAnchor.constraint(equalToConstant: pager.headerHeight)
            headerHeight = height
            NSLayoutConstraint.activate([
                headerView.leadingAnchor.constraint(equalTo: frame.leadingAnchor),
                headerView.trailingAnchor.constraint(equalTo: frame.trailingAnchor),
                headerView.topAnchor.constraint(equalTo: frame.topAnchor),
                height
            ])
            headerHost.didMove(toParent: self)
            headerView.clipsToBounds = true
            headerView.isHidden = pager.headerHeight == 0
            refreshPages(warmImmediately: false)
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            guard viewportSize != scrollView.bounds.size else { return }
            let widthChanged = viewportSize.width != scrollView.bounds.width
            viewportSize = scrollView.bounds.size
            if widthChanged, let target = programmaticDate {
                programmaticDate = nil
                select(target, moveOffset: true)
                applyPendingDate()
            } else {
                layoutPages(recenter: widthChanged)
            }
        }

        func update(pager: SchedulePager) {
            let refresh = self.pager.pageRevision != pager.pageRevision
            self.pager = pager
            guard isViewLoaded else {
                anchorDate = pageStart(pager.date)
                selectedDate = pager.date
                observedDate = pager.date
                return
            }
            headerHost.rootView = pager.header
            if headerHeight?.constant != pager.headerHeight {
                headerHeight?.constant = pager.headerHeight
                headerHost.view.isHidden = pager.headerHeight == 0
                layoutPages()
            }
            if refresh {
                if swiping || programmaticDate != nil { needsPageRefresh = true }
                else { refreshPages(refreshExisting: true) }
            }

            if observedDate != pager.date {
                observedDate = pager.date
                pendingDate = pager.date
                applyPendingDate()
            }
        }

        private func pageStart(_ day: Date) -> Date {
            pager.step == 7 ? SchoolCalendar.monday(day) : SchoolCalendar.day(day)
        }

        private func index(for date: Date) -> Int {
            centerIndex + SchoolCalendar.distance(anchorDate, pageStart(date)) / pager.step
        }

        private func pageIndex(at offset: CGFloat) -> Int {
            let width = scrollView.bounds.width
            guard width > 0 else { return selectedIndex }
            return Int(min(CGFloat(lastIndex), max(0, (offset / width).rounded())))
        }

        private func date(at index: Int) -> Date {
            let weekdayOffset = pager.step == 7 ? SchoolCalendar.weekday(selectedDate) - 1 : 0
            return SchoolCalendar.add((index - centerIndex) * pager.step + weekdayOffset, to: anchorDate)
        }

        private func prunePages(keeping range: ClosedRange<Int>) {
            for key in Array(hosts.keys) where !range.contains(key) {
                guard let host = hosts.removeValue(forKey: key) else { continue }
                host.willMove(toParent: nil)
                host.view.removeFromSuperview()
                host.removeFromParent()
            }
        }

        private func refreshPages(refreshExisting: Bool = false, warmImmediately: Bool = true) {
            let index = selectedIndex
            neighborsTask?.cancel()
            prunePages(keeping: (index - 2)...(index + 2))
            let existing = Set(hosts.keys)
            mountPages(around: index, radius: warmImmediately ? 2 : 1)
            if !warmImmediately {
                neighborsTask = Task { @MainActor [weak self] in
                    await Task.yield()
                    guard let self, !Task.isCancelled, !swiping, selectedIndex == index else { return }
                    mountPages(around: index, radius: 2)
                }
            }
            for (key, host) in hosts {
                if refreshExisting && existing.contains(key) { host.rootView = content(for: key) }
                host.view.accessibilityElementsHidden = key != index
            }
            layoutPages()
        }

        private func mountPages(around index: Int, radius: Int) {
            for key in max(0, index - radius)...min(lastIndex, index + radius) where hosts[key] == nil {
                let host = UIHostingController(rootView: content(for: key))
                // Page bounds and scroll margins already account for the tab controller.
                host.safeAreaRegions = []
                hosts[key] = host
                addChild(host)
                host.view.backgroundColor = .clear
                host.view.accessibilityElementsHidden = key != selectedIndex
                scrollView.insertSubview(host.view, belowSubview: headerHost.view)
                host.didMove(toParent: self)
                layoutPage(host.view, at: key)
            }
        }

        private func content(for index: Int) -> Page {
            let day = date(at: index)
            let start = pageStart(day)
            return pager.page(day,
                              { [weak self] in self?.canOpen(in: start) == true },
                              { [weak self] active in self?.setSelectingPeriods(active) })
        }

        private func layoutPage(_ page: UIView, at index: Int) {
            let size = scrollView.bounds.size
            let frame = CGRect(x: CGFloat(index) * size.width, y: pager.headerHeight, width: size.width,
                               height: max(0, size.height - pager.headerHeight))
            if page.frame != frame { page.frame = frame }
        }

        private func layoutPages(recenter: Bool = false) {
            let size = scrollView.bounds.size
            guard size.width > 0, size.height > 0 else { return }
            UIView.performWithoutAnimation {
                let contentSize = CGSize(width: size.width * CGFloat(lastIndex + 1), height: size.height)
                if scrollView.contentSize != contentSize { scrollView.contentSize = contentSize }
                for (index, host) in hosts { layoutPage(host.view, at: index) }
                if recenter { scrollView.setContentOffset(CGPoint(x: CGFloat(selectedIndex) * size.width, y: 0), animated: false) }
            }
        }

        private func canOpen(in start: Date) -> Bool {
            guard !scrollView.isDragging, !selectingPeriods else { return false }
            if swiping || programmaticDate != nil {
                let visibleIndex = pageIndex(at: scrollView.contentOffset.x)
                return start == pageStart(date(at: visibleIndex))
            }
            return start == pageStart(selectedDate)
        }

        private func setSelectingPeriods(_ active: Bool) {
            guard selectingPeriods != active else { return }
            selectingPeriods = active
            scrollView.isScrollEnabled = !active
            if !active { applyPendingDate() }
        }

        private func applyPendingDate() {
            guard let target = pendingDate, !swiping, !selectingPeriods, programmaticDate == nil else { return }
            pendingDate = nil
            guard target != selectedDate else { return }
            let index = index(for: target)
            if abs(index - selectedIndex) == 1, scrollView.bounds.width > 0, view.window != nil,
               !pager.reduceMotion, !pager.jumpsImmediately {
                mountPages(around: index, radius: 1)
                programmaticDate = target
                scrollView.setContentOffset(CGPoint(x: CGFloat(index) * scrollView.bounds.width, y: 0), animated: true)
            } else {
                select(target, moveOffset: index != selectedIndex)
            }
        }

        private func select(_ date: Date, moveOffset: Bool = false) {
            let weekdayChanged = pager.step == 7 && SchoolCalendar.weekday(date) != SchoolCalendar.weekday(selectedDate)
            let index = index(for: date)
            let reanchor = index < 3 || index > lastIndex - 3
            if reanchor {
                for host in hosts.values {
                    host.willMove(toParent: nil)
                    host.view.removeFromSuperview()
                    host.removeFromParent()
                }
                hosts.removeAll()
                anchorDate = pageStart(date)
            }
            selectedDate = date
            refreshPages(refreshExisting: weekdayChanged || needsPageRefresh, warmImmediately: moveOffset || reanchor)
            needsPageRefresh = false
            if moveOffset || reanchor { layoutPages(recenter: true) }
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            guard swiping, scrollView.bounds.width > 0 else { return }
            let offset = scrollView.contentOffset.x / scrollView.bounds.width
            let lower = Int(min(CGFloat(lastIndex), max(0, floor(offset))))
            let upper = min(lastIndex, lower + 1)
            if hosts[lower] == nil { mountPages(around: lower, radius: 0) }
            if hosts[upper] == nil { mountPages(around: upper, radius: 0) }
        }

        func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
            neighborsTask?.cancel()
            swiping = true
            programmaticDate = nil
            flickOffset = nil
        }

        func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint,
                                       targetContentOffset: UnsafeMutablePointer<CGPoint>) {
            let width = scrollView.bounds.width
            // A fast flick can end on the first drag sample, before UIKit moves the content.
            let index = pageIndex(at: scrollView.contentOffset.x)
            let center = CGFloat(index) * width
            if width > 0, abs(scrollView.contentOffset.x - center) < 1,
               abs(targetContentOffset.pointee.x - center) < 1 {
                let nativeDirection = abs(velocity.x) > 1.25 && abs(velocity.x) > abs(velocity.y) * 1.5
                    ? (velocity.x > 0 ? 1 : -1) : nil
                if let direction = touchSample.quickDirection(width: width) ?? nativeDirection {
                    let index = min(lastIndex, max(0, index + direction))
                    let destination = CGFloat(index) * width
                    targetContentOffset.pointee.x = destination
                    flickOffset = destination
                }
            }
            let destination = pageIndex(at: targetContentOffset.pointee.x)
            // A new drag can interrupt deceleration before finishSwipe gets to prune stale pages.
            // Keep both the visible pair and the next swipe ready without retaining every crossed page.
            let visible = pageIndex(at: scrollView.contentOffset.x)
            prunePages(keeping: (min(visible, destination) - 2)...(max(visible, destination) + 2))
            mountPages(around: destination, radius: 1)
            if pendingDate == nil { pager.onPageSettling(date(at: destination)) }
        }

        func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
            guard !decelerate else { return }
            if let offset = flickOffset, abs(scrollView.contentOffset.x - offset) >= 1 {
                // A coalesced flick without any movement has no native deceleration to interrupt.
                // Settle it in the same event instead of starting a second scroll animation.
                scrollView.setContentOffset(CGPoint(x: offset, y: 0), animated: false)
            }
            finishSwipe()
        }

        func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { finishSwipe() }

        func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
            if swiping {
                finishSwipe()
                return
            }
            guard let target = programmaticDate else { return }
            programmaticDate = nil
            select(target)
            applyPendingDate()
        }

        private func finishSwipe() {
            guard swiping else { return }
            swiping = false
            flickOffset = nil
            let target = date(at: pageIndex(at: scrollView.contentOffset.x))
            select(target)
            if pendingDate != nil {
                applyPendingDate()
            } else {
                pager.onPageSettling(target)
                if observedDate != target {
                    observedDate = target
                    pager.date = target
                }
            }
        }
    }
}


private struct ScheduleTileTapStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.13), value: configuration.isPressed)
            .contentShape(Rectangle())
    }
}
