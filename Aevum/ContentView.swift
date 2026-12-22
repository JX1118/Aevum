import SwiftUI
import UniformTypeIdentifiers

enum AevumSheet: Identifiable {
    case calendar, search, share, course(UUID, String, String?, tint: CourseTint? = nil), courseEdit(Course), task(TaskOccurrence, Date)
    case courses([CourseDetailEntry]), tasks([TaskOccurrence], Date)
    case taskEdit(StudentTask), term(Term, Bool), change(Course, String, CourseChange?)
    case importPDF(URL?), sharedTerm(URL)

    var id: String {
        switch self {
        case .calendar: "calendar"
        case .share: "share"
        case .sharedTerm(let url): "term-file-" + url.absoluteString
        case .search: "search"
        case .importPDF(let url): "pdf-\(url?.absoluteString ?? "")"
        case .course(let id, let date, _, _): "course-\(id)-\(date)"
        case .courses(let entries): "courses-" + entries.map(\.id).joined(separator: ",")
        case .courseEdit(let course): "edit-\(course.id)"
        case .task(let occurrence, _): "task-\(occurrence.id)"
        case .tasks(let entries, _): "tasks-" + entries.map(\.id).joined(separator: ",")
        case .taskEdit(let task): "edit-\(task.id)"
        case .term(let term, _): "term-\(term.id)"
        case .change(let course, let day, _): "change-\(course.id)-\(day)"

        }
    }

    var isSchedulePanel: Bool {
        switch self {
        case .calendar, .search, .course, .courses, .task, .tasks: true
        default: false
        }
    }


}

private enum ScheduleHeaderAction {
    case search, calendar

    var title: String {
        switch self {
        case .search: "搜索日程"
        case .calendar: "选择日期"
        }
    }

    var destination: AevumSheet {
        switch self {
        case .search: .search
        case .calendar: .calendar
        }
    }

    var symbol: String {
        switch self {
        case .search: "magnifyingglass"
        case .calendar: "calendar"
        }
    }
}

private struct ScheduleWeekDates: View {
    let days: [Date]
    let selectedDay: Date
    let selectDate: (Date) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var displayedDays: [Date] = []
    @State private var rolling = false

    private let rollDuration = 0.28

    var body: some View {
        let selected = SchoolCalendar.weekday(selectedDay) - 1
        let visibleDays = displayedDays.isEmpty ? days : displayedDays
        let rollsDates = !reduceMotion && (rolling || visibleDays != days)

        Picker("日期", selection: Binding(
            get: { selected },
            set: { selectDate(days[$0]) }
        )) {
            ForEach(days.indices, id: \.self) { index in
                let day = days[index]
                Text(rollsDates ? "\u{2007}\u{2007}" : day.chinese("d"))
                    .tag(index)
                    .accessibilityLabel(day.chinese("M月d日 EEEE"))
            }
        }
        .pickerStyle(.segmented)
        // The native picker owns its labels while resting or moving the glass selection.
        .animation(nil, value: days)
        .animation(nil, value: rollsDates)
        .overlay {
            HStack(spacing: 0) {
                ForEach(visibleDays.indices, id: \.self) { index in
                    let day = visibleDays[index]
                    Text(day.chinese("d"))
                        .font(.system(size: 13, weight: index == selected ? .semibold : .regular))
                        .contentTransition(reduceMotion ? .identity : .numericText(value: day.timeIntervalSinceReferenceDate))
                        .frame(maxWidth: .infinity)
                }
            }
            .opacity(rollsDates ? 1 : 0)
            .animation(nil, value: rollsDates)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .overlay(alignment: .bottom) {
            HStack(spacing: 0) {
                ForEach(days.indices, id: \.self) { index in
                    Circle().fill(Color.primary).frame(width: 4, height: 4)
                        .opacity(Calendar.current.isDateInToday(days[index]) ? 1 : 0)
                        .frame(maxWidth: .infinity)
                }
            }.offset(y: 5).allowsHitTesting(false).accessibilityHidden(true)
        }
        .task(id: days) {
            guard !reduceMotion, !displayedDays.isEmpty, displayedDays != days else {
                displayedDays = days
                rolling = false
                return
            }
            rolling = true
            withAnimation(.easeInOut(duration: rollDuration)) {
                displayedDays = days
            }
            do { try await Task.sleep(for: .seconds(rollDuration)) }
            catch { return }
            rolling = false
        }
    }
}

private struct RollingScheduleTitle: View {
    struct Value: Equatable {
        let text: String
        let date: Date
    }

    let value: Value
    let font: Font
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var presented: Value?

    var body: some View {
        let visible = presented ?? value
        Text(visible.text)
            .font(font)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .contentTransition(reduceMotion ? .identity : .numericText(value: visible.date.timeIntervalSinceReferenceDate))
            .onChange(of: value, initial: true) { _, next in
                // This view owns the transition inside the native tab's hosting controller.
                withAnimation(reduceMotion || presented == nil ? nil : .smooth(duration: 0.28)) {
                    presented = next
                }
            }
    }
}

struct ContentView: View {
    @Bindable var model: AevumModel
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var page = AppTab.courses
    @State private var settingsPath: [SettingsDestination] = []
    @State private var date = SchoolCalendar.day(.now)
    @State private var headerDate = SchoolCalendar.day(.now)
    @State private var weekly = false
    @State private var sheet: AevumSheet?
    @State private var nextSheet: AevumSheet?
    @State private var adding = false
    @State private var addSource: CGPoint?
    @State private var sheetTouches = ScheduleSheetTouches()
    @State private var jumpAfterDismiss: Date?
    @State private var dateSpotlight: Date?
    @State private var savedAfterDismiss: SavedScheduleCard?
    @State private var savedNotice: SavedScheduleCard?
    @State private var savedSpotlight: SavedScheduleCard?
    @State private var recovering = false
    @State private var pendingLink: URL?
    @State private var lastToday = SchoolCalendar.day(.now)
    private struct CourseFocus: Equatable {
        let occurrence: CourseOccurrence
        let preposition: Bool

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.occurrence.id == rhs.occurrence.id && lhs.preposition == rhs.preposition
        }
    }

    @State private var courseFocus: CourseFocus?
    @State private var revealedCourse: String?
    @State private var pulseCourse: String?
    @State private var widgetOpenedAt: Date?
    @State private var highlightToday = false
    @State private var importMessage: String?
    @State private var importedScheduleDate: Date?
    @AppStorage("aevum.onboarding.completed.v1") private var guideCompleted = false
    @State private var opening = true
    @State private var showGuide = false
    @State private var importAfterGuide = false

    private let theme = AppTheme()
    private var motion: Animation? { reduceMotion ? nil : .smooth(duration: 0.32) }
    private var pageTransition: AnyTransition {
        guard !reduceMotion else { return .identity }
        return .opacity
    }

    var body: some View {
        Group {
            if model.startupFailed {
                ContentUnavailableView {
                    Label("无法打开日程", systemImage: "calendar.badge.exclamationmark")
                } description: {
                    Text("请重试加载本地数据。")
                } actions: {
                    Button("重试") { Task { await model.open() } }
                        .buttonStyle(.borderedProminent)
                    Button("从文件备份恢复") { recovering = true }
                }
            } else {
                workspace
                    .allowsHitTesting(model.ready)
                    .accessibilityHidden(!model.ready || adding)
            }
        }
        .background((page == .settings && !model.startupFailed
                     ? theme.groupedCanvas : theme.canvas).ignoresSafeArea())
        .tint(theme.accent)
        .foregroundStyle(theme.ink)
        .overlay(alignment: .bottom) {
            let padding: CGFloat = page == .settings && !settingsPath.isEmpty ? 10 : 74
            if let savedNotice { savedCardNotice(savedNotice).padding(.bottom, padding) }
            else { deletionNotice(padding: padding) }
        }
        .overlay {
            QuickAdd(open: $adding, origin: addSource, canAddCourse: model.data.activeTerm != nil,
                     onAssistant: {
                         adding = false
                         settingsPath = [.assistant]
                         page = .settings
                     },
                     onCourse: { if let editor = newCourseEditor { showEditor(editor) } },
                     onTask: { showEditor(.taskEdit(StudentTask(due: SchoolCalendar.key(date)))) })
        }
        .animation(motion, value: model.completionUndo?.id)
        .task(id: model.completionUndo?.id) {
            guard let id = model.completionUndo?.id else { return }
            savedNotice = nil
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            model.clearCompletion(id)
        }
        .animation(motion, value: model.latestDeletion?.id)
        .task(id: model.latestDeletion?.id) {
            guard let id = model.latestDeletion?.id else { return }
            do {
                try await Task.sleep(for: .seconds(6))
                withAnimation(motion) { model.clearDeletionNotice(id) }
            } catch { }
        }
        .sheet(item: $sheet, onDismiss: finishSheet) { item in
            sheetContent(item)
                .overlay(alignment: .bottom) { deletionNotice(padding: 10) }
                .background {
                    if item.isSchedulePanel {
                        ScheduleSheetLifecycle(touches: sheetTouches) {
                            if sheet?.id == item.id { closeScheduleSheet() }
                        }
                            .frame(width: 0, height: 0)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
        }
        .task(id: dateSpotlight) {
            guard dateSpotlight != nil else { return }
            do { try await Task.sleep(for: .milliseconds(850)) } catch { return }
            withAnimation(motion) { dateSpotlight = nil }
        }
        .task(id: savedSpotlight) {
            guard savedSpotlight != nil else { return }
            do { try await Task.sleep(for: .seconds(1.5)) } catch { return }
            withAnimation(motion) { savedSpotlight = nil }
        }
        .task(id: savedNotice) {
            guard savedNotice != nil else { return }
            do { try await Task.sleep(for: .seconds(8)) } catch { return }
            withAnimation(motion) { savedNotice = nil }
        }
        .fileImporter(isPresented: $recovering, allowedContentTypes: [.json]) { result in
            if case .success(let url) = result { Task { await model.recoverStartup(from: url) } }
        }
        .alert("Aevum", isPresented: Binding(
            get: { model.error != nil },
            set: { if !$0 { model.error = nil } }
        )) {
            Button("好", role: .cancel) { model.error = nil }
        } message: {
            Text(model.error ?? "")
        }
        .alert("PDF 课表导入", isPresented: Binding(
            get: { importMessage != nil && sheet == nil },
            set: { if !$0 { importMessage = nil } }
        )) {
            if let importedScheduleDate {
                Button("查看课表") {
                    importMessage = nil
                    withAnimation(motion) {
                        date = importedScheduleDate
                        page = .courses
                        weekly = true
                    }
                }
            }
            Button("关闭", role: .cancel) { importMessage = nil }
        } message: {
            Text(importMessage ?? "")
        }
        .onChange(of: scenePhase, initial: true) {
            if scenePhase == .active { refreshDate() }
            else { model.flushChecklist() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
            refreshDate()
        }
        .overlay {
            if opening && !model.startupFailed {
                OpeningMark().transition(.opacity)
            }
        }
        .task {
            let clock = ContinuousClock()
            let start = clock.now
            await model.open()
            guard opening else { return }
            if !reduceMotion && !model.startupFailed && pendingLink == nil {
                try? await clock.sleep(until: start.advanced(by: .milliseconds(510)))
            }
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion || model.startupFailed ? nil : .easeInOut(duration: 0.24)) {
                opening = false
            }
        }
        .onChange(of: model.ready && !opening, initial: true) { _, ready in
            if ready && !guideCompleted { showGuide = true }
            else if ready { resumeLink() }
        }
        .fullScreenCover(isPresented: $showGuide, onDismiss: {
            if pendingLink != nil {
                importAfterGuide = false
                resumeLink()
            } else if importAfterGuide {
                importAfterGuide = false
                page = .courses
                sheet = .importPDF(nil)
            }
        }) {
            OnboardingView(model: model) { shouldImport in
                guideCompleted = true
                importAfterGuide = shouldImport
                showGuide = false
            }
            .interactiveDismissDisabled()
        }
        .onChange(of: date, initial: true) { _, next in updateHeader(for: next) }
        .task(id: pulseCourse) {
            guard pulseCourse != nil else { return }
            do { try await Task.sleep(for: .milliseconds(680)) }
            catch { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.22)) { pulseCourse = nil }
            courseFocus = nil
        }
        .task(id: widgetOpenedAt) {
            guard widgetOpenedAt != nil else { return }
            do {
                try await Task.sleep(for: .seconds(1.25))
                withAnimation(motion) { highlightToday = false }
            } catch {}
        }
        .onOpenURL(perform: openLink)
    }

    private var workspace: some View {
        AnimatedTabBar(selection: $page, sheetTouches: sheetTouches, adding: adding,
                       hidesTabBar: page == .settings && !settingsPath.isEmpty, onAdd: startAdding,
                       onExam: {
                           guard model.ready, !adding, sheet == nil, nextSheet == nil else { return }
                           AppFeedback.selection()
                           sheet = .taskEdit(StudentTask(due: SchoolCalendar.key(date), time: 540,
                                                         priority: .high, important: true, isExam: true))
                       },
                       courses: coursesPage.background(theme.canvas).tint(theme.accent),
                       settings: settingsPage.tint(theme.accent))
            // The native tab controller owns the system bars and its child insets.
            .ignoresSafeArea(.container, edges: .vertical)
    }

    private var settingsPage: some View {
        SettingsView(path: $settingsPath, model: model,
                     editTerm: { sheet = .term($0, $1) },
                     editCourse: { sheet = .courseEdit($0) },
                     editTask: { sheet = .taskEdit($0) },
                     editChange: { sheet = .change($0, $1, $2) },
                     importPDF: { sheet = .importPDF(nil) },
                     assistantRoute: { target, day in
                         switch target {
                         case "pdf": sheet = .importPDF(nil)
                         case "share": sheet = .share
                         case "search": sheet = .search
                         case "calendar": sheet = .calendar
                         case "day", "week":
                             settingsPath = []
                             page = .courses
                             weekly = target == "week"
                             selectDate(day ?? .now)
                         default: break
                         }
                     }, showGuide: { showGuide = true })
    }

    private var coursesPage: some View {
        GeometryReader { area in
            VStack(alignment: .leading, spacing: 0) {
                header
                    .padding(.horizontal, 18)
                    .padding(.bottom, weekly ? 7 : 12)
                if model.ready {
                    ExamCountdownBanner(data: model.data) {
                        settingsPath = [.exams]
                        page = .settings
                    }
                    .padding(.horizontal, 18)
                }
                schedulePages(bottomInset: area.safeAreaInsets.bottom)
                    .frame(maxHeight: .infinity)
            }
            .frame(maxWidth: 780)
            .frame(maxWidth: .infinity)
            // Extend the viewport, not the final scroll position, behind the tab bar.
            .ignoresSafeArea(.container, edges: .bottom)
        }
    }

    private func schedulePages(bottomInset: CGFloat) -> some View {
        ZStack(alignment: .top) {
            if weekly {
                let hasTerm = model.data.activeTerm != nil
                SchedulePager(date: $date, step: 7,
                              pageRevision: PageRevision(calendarDay: lastToday, bottomInset: bottomInset, today: highlightToday, day: dateSpotlight, saved: savedSpotlight),
                              onPageSettling: updateHeader,
                              headerHeight: hasTerm ? WeekGridHeadings.height : 0,
                              header: WeekGridHeadings(date: headerDate, theme: theme, selectDate: selectDay)
                                  .frame(height: hasTerm ? WeekGridHeadings.height : 0)
                                  .clipped().accessibilityHidden(!hasTerm)) { selection, canOpen, trackPeriods in
                    WeekGridView(bottomInset: bottomInset, dates: (0..<7).map { SchoolCalendar.add($0, to: SchoolCalendar.monday(selection)) },
                                 model: model, theme: theme, sheetTouches: sheetTouches,
                                 openCourse: { if canOpen() { openCourse($0, tint: $1) } },
                                 canOpen: canOpen,
                                 highlightedDate: dateSpotlight, highlightedItem: savedSpotlight?.id,
                                 openTask: { if canOpen() { openTask($0, on: $1) } },
                                 addCourse: addCourse, periodSelectionChanged: trackPeriods,
                                 highlightToday: highlightToday, route: { if canOpen() { sheet = $0 } })
                        .equatable()
                        .background(theme.canvas)
                }
                .transition(pageTransition)
            } else {
                VStack(spacing: 17) {
                    dayPicker.padding(.horizontal, 18)

                    SchedulePager(date: $date, step: 1,
                                  jumpsImmediately: courseFocus?.preposition == true || savedSpotlight != nil,
                                  pageRevision: PageRevision(calendarDay: lastToday, bottomInset: bottomInset, saved: savedSpotlight, course: pulseCourse,
                                                             focus: courseFocus?.occurrence.id, revealed: revealedCourse),
                                  onPageSettling: updateHeader, header: EmptyView()) { day, canOpen, _ in
                        dailyPage(day, bottomInset: bottomInset, canOpen: canOpen)
                    }
                }
                .transition(pageTransition)
            }
        }
    }

    private func dailyPage(_ day: Date, bottomInset: CGFloat, canOpen: @escaping () -> Bool) -> some View {
        let focus = courseFocus.flatMap { SchoolCalendar.day($0.occurrence.date) == day ? $0 : nil }
        let savedCourse = savedSpotlight?.id.hasPrefix("c-") == true ? savedSpotlight.map { String($0.id.dropFirst(2)) } : nil
        let savedTask = savedSpotlight?.id.hasPrefix("t-") == true ? savedSpotlight.map { String($0.id.dropFirst(2)) } : nil
        return ScrollViewReader { proxy in
            ScrollView {
                if model.ready {
                    DailyTimelineView(date: day, model: model, theme: theme, sheetTouches: sheetTouches,
                                      highlightedCourse: savedCourse ?? pulseCourse, highlightedTask: savedTask,
                                      openCourse: { if canOpen() { openCourse($0, tint: $1) } },
                                      openTask: { if canOpen() { openTask($0, on: day) } },
                                      add: { if canOpen() { startAdding() } },
                                      route: { if canOpen() { sheet = $0 } })
                        .equatable()
                        .padding(.horizontal, 18)
                        .transition(.opacity)
                }
            }
            .contentMargins(.bottom, bottomInset, for: .scrollContent)
            .scrollIndicators(.hidden)
            .background(theme.canvas)
            .task(id: savedSpotlight) {
                guard let savedSpotlight, savedSpotlight.date == day else { return }
                await Task.yield()
                guard !Task.isCancelled else { return }
                withAnimation(motion) { proxy.scrollTo(savedSpotlight.id, anchor: .center) }
            }
            .task(id: focus) {
                guard let focus, focus.preposition else { return }
                await Task.yield()
                guard !Task.isCancelled else { return }
                withAnimation(focus.preposition ? nil : motion) {
                    proxy.scrollTo("c-" + focus.occurrence.id, anchor: .center)
                }
            }
            .onChange(of: revealedCourse) { _, id in
                guard let focus, id == focus.occurrence.id, !focus.preposition else { return }
                withAnimation(motion) {
                    proxy.scrollTo("c-" + focus.occurrence.id, anchor: .center)
                } completion: {
                    guard courseFocus == focus else { return }
                    highlightCourse(focus.occurrence.id)
                }
            }
        }
    }

    private func updateHeader(for day: Date) {
        guard headerDate != day else { return }
        withAnimation(motion) { headerDate = day }
    }

    private func finishSheet() {
        let canReplay = nextSheet == nil && jumpAfterDismiss == nil && savedAfterDismiss == nil && courseFocus == nil
        if let target = jumpAfterDismiss {
            jumpAfterDismiss = nil
            selectDate(target)
            withAnimation(motion) { dateSpotlight = target }
        }
        if let saved = savedAfterDismiss {
            savedAfterDismiss = nil
            if SchoolCalendar.monday(saved.date) == SchoolCalendar.monday(date) {
                revealSavedCard(saved)
            } else {
                withAnimation(motion) { savedNotice = saved }
            }
        }
        finishSearchFocus()
        if let next = nextSheet {
            nextSheet = nil
            sheet = next
        }
        sheetTouches.finishDismissal(replayTap: canReplay && pendingLink == nil)
        if pendingLink != nil && sheet == nil { resumeLink() }
    }

    private func closeScheduleSheet() {
        guard let sheet, sheet.isSchedulePanel else { return }
        sheetTouches.beginDismissal(acceptsCoveredTargets: jumpAfterDismiss == nil)
        self.sheet = nil
    }

    private func switchSheet(to destination: AevumSheet) {
        guard sheet != nil, nextSheet == nil else { return }
        nextSheet = destination
        sheet = nil
    }

    private func prepareSavedCourse(_ course: Course) {
        let occurrences = ScheduleEngine.occurrences(of: course, in: model.data)
        guard let event = occurrences.first(where: { $0.date >= SchoolCalendar.day(date) }) ?? occurrences.last else { return }
        savedAfterDismiss = SavedScheduleCard(id: "c-" + event.id, date: SchoolCalendar.day(event.date),
                                            termID: course.termID, title: course.name)
    }

    private func prepareSavedTask(_ task: StudentTask) {
        guard let target = ScheduleEngine.effectiveDeadline(task, data: model.data) else { return }
        let day = SchoolCalendar.day(target)
        let displayed = ScheduleEngine.tasks(on: day, in: model.data).first { $0.task.id == task.id }
        let id = displayed?.id ?? TaskOccurrence.key(task.id, SchoolCalendar.key(day))
        savedAfterDismiss = SavedScheduleCard(id: "t-" + id, date: day, termID: nil, title: task.title)
    }

    private func revealSavedCard(_ card: SavedScheduleCard) {
        if let termID = card.termID, model.data.activeTerm?.id != termID {
            guard model.update({ $0.settings.activeTermID = termID }) else { return }
        }
        withAnimation(motion) {
            savedNotice = nil
            date = card.date
            headerDate = card.date
            page = .courses
            savedSpotlight = card
        }
    }

    private func savedCardNotice(_ card: SavedScheduleCard) -> some View {
        HStack(spacing: 10) {
            Label("已保存 · " + card.date.chinese("M月d日"), systemImage: "checkmark.circle")
                .accessibilityLabel("已保存 " + card.title + "，" + card.date.chinese("M月d日"))
                .font(.subheadline.weight(.medium))
            Button("查看") { revealSavedCard(card) }.buttonStyle(.glass)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 5)
        .glassEffect(.regular, in: .capsule)
        .transition(.opacity)
    }

    private func finishSearchFocus() {
        guard let focus = courseFocus else { return }
        if focus.preposition {
            highlightCourse(focus.occurrence.id)
        } else {
            revealedCourse = focus.occurrence.id
        }
    }

    private func highlightCourse(_ id: String) {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { pulseCourse = id }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 10) {
                weekMenu.frame(maxWidth: .infinity, alignment: .leading)
                GlassEffectContainer(spacing: 9) {
                    HStack(spacing: 9) {
                        if weekly { currentWeekShortcut }
                        modePicker
                        headerButton(.search)
                        headerButton(.calendar)
                    }
                }
            }
            if let term = model.data.activeTerm {
                semesterCaption(term.name)
            }
        }
        .foregroundStyle(theme.ink)
    }

    private var weekMenu: some View {
        Menu {
            Button("上一周", systemImage: "chevron.left") { advance(-7) }
            Button("下一周", systemImage: "chevron.right") { advance(7) }
            Button("回到今天", systemImage: "calendar") { selectDate(SchoolCalendar.day(.now)) }
            Button("分享课表", systemImage: "square.and.arrow.up") { sheet = .share }
            Button("考试倒计时", systemImage: "calendar.badge.clock") {
                settingsPath = [.exams]
                page = .settings
            }
            if let term = model.data.activeTerm {
                Section("教学周") {
                    ForEach(1...term.weeks, id: \.self) { number in
                        Button("第 \(number) 周") {
                            let offset = (number - 1) * 7 + SchoolCalendar.weekday(date) - 1
                            selectDate(SchoolCalendar.add(offset, to: term.startDate))
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                RollingScheduleTitle(value: .init(text: weekTitle, date: headerDate),
                                     font: .title2.weight(.semibold))
                Image(systemName: "chevron.down").font(.caption2.weight(.semibold))
            }
            .foregroundStyle(theme.ink)
            .frame(minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("选择周次，\(weekTitle)")
    }

    private static let headerControlHeight: CGFloat = 44
    private static let headerLabelSize: CGFloat = 13

    private var currentWeekShortcut: some View {
        let shows = SchoolCalendar.monday(headerDate) != SchoolCalendar.monday(.now)
        return ZStack {
            if shows {
                Button { selectDate(SchoolCalendar.day(.now)) } label: {
                    Text("本周")
                        .font(.system(size: Self.headerLabelSize, weight: .medium))
                        .padding(.horizontal, 3)
                        .padding(.vertical, 2)
                }
                .buttonStyle(.glass)
                .fixedSize()
                .transition(reduceMotion ? .identity : .opacity)
            }
        }
        .frame(width: 50, height: Self.headerControlHeight)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: shows)
    }

    private func semesterCaption(_ name: String) -> some View {
        Text(name)
            .font(.subheadline.weight(.medium))
            .lineLimit(2)
            .minimumScaleFactor(0.86)
            .foregroundStyle(theme.muted)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentTransition(reduceMotion ? .identity : .opacity)
            .animation(motion, value: name)
    }

    private func headerButton(_ action: ScheduleHeaderAction) -> some View {
        Button { openHeaderPanel(action) } label: {
            Image(systemName: action.symbol)
                .font(.system(size: 16, weight: .medium))
                .frame(width: Self.headerControlHeight, height: Self.headerControlHeight)
                .contentShape(Circle())
                .glassEffect(.regular.interactive(), in: .circle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(action.title)
        .background {
            ScheduleSheetTapTarget(touches: sheetTouches) { openHeaderPanel(action) }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private func openHeaderPanel(_ action: ScheduleHeaderAction) {
        guard model.ready, page == .courses, sheet == nil, nextSheet == nil else { return }
        sheet = action.destination
    }

    private var modePicker: some View {
        let height = Self.headerControlHeight
        let selection = Binding(
            get: { weekly },
            set: { value in switchScheduleMode(toWeek: value, day: date) }
        )
        return Picker("课表视图", selection: selection) {
            Text(verbatim: "\u{00A0}").tag(false)
            Text(verbatim: "\u{00A0}").tag(true)
        }
        .pickerStyle(.segmented)
        .controlSize(.large)
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: 110)
        .visualEffect { control, geometry in
            control.scaleEffect(height / max(1, geometry.size.height))
        }
        .frame(width: 96, height: height)
        // Keep the native slider's layout transform separate from the label font.
        .overlay {
            HStack(spacing: 0) {
                Text("日").frame(maxWidth: .infinity)
                Text("周").frame(maxWidth: .infinity)
            }
            .font(.system(size: Self.headerLabelSize + 1, weight: .medium))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .accessibilityRepresentation {
            Picker("课表视图", selection: selection) {
                Text("日").tag(false).accessibilityLabel("日视图")
                Text("周").tag(true).accessibilityLabel("周视图")
            }
            .pickerStyle(.segmented)
        }
    }

    private var weekTitle: String {
        if let number = model.data.activeTerm?.week(on: headerDate) {
            return "第 \(number) 周"
        }
        return headerDate.chinese("M月d日")
    }

    private var dayPicker: some View {
        let days = (0..<7).map { SchoolCalendar.add($0, to: SchoolCalendar.monday(headerDate)) }

        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                RollingScheduleTitle(value: .init(text: headerDate.chinese("M月d日 EEE"), date: headerDate),
                                     font: .title3.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if headerDate != SchoolCalendar.day(.now) {
                    Button("今天") { selectDate(SchoolCalendar.day(.now)) }
                        .font(.subheadline.weight(.medium))
                        .buttonStyle(.glass)
                        .transition(.opacity)
                }
            }
            HStack(spacing: 2) {
                arrow("chevron.left", label: "上一周", amount: -7)
                VStack(spacing: 3) {
                    HStack(spacing: 0) {
                        ForEach(SchoolCalendar.weekdays, id: \.self) { weekday in
                            Text(weekday)
                                .font(.caption2)
                                .foregroundStyle(theme.muted)
                                .frame(maxWidth: .infinity)
                        }
                    }
                    .accessibilityHidden(true)
                    ScheduleWeekDates(days: days, selectedDay: headerDate, selectDate: selectDate)
                }
                arrow("chevron.right", label: "下一周", amount: 7)
            }
        }
        .padding(.bottom, 9)
        .overlay(alignment: .bottom) { Rectangle().fill(theme.line).frame(height: 1) }
    }

    private func arrow(_ symbol: String, label: String, amount: Int) -> some View {
        Button { advance(amount) } label: {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(theme.ink)
                .frame(width: 35, height: 35)
                .glassEffect(.regular.interactive(), in: .circle)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(GlassPressStyle())
        .accessibilityLabel(label)
    }

    private func selectDate(_ value: Date) {
        let day = SchoolCalendar.day(value)
        withAnimation(motion) {
            headerDate = day
            date = day
        }
    }

    private func advance(_ amount: Int) { selectDate(SchoolCalendar.add(amount, to: date)) }

    private func selectDay(_ day: Date) {
        switchScheduleMode(toWeek: false, day: day)
    }

    private func switchScheduleMode(toWeek: Bool, day: Date) {
        guard weekly != toWeek else { return }
        let target = SchoolCalendar.day(day)
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.26)) {
            date = target
            headerDate = target
            weekly = toWeek
        }
    }

    private func addCourse(on day: Date, periods: ClosedRange<Int>) {
        guard sheet == nil, nextSheet == nil, let term = model.data.activeTerm else { return }
        sheet = .courseEdit(Course(termID: term.id, weekday: SchoolCalendar.weekday(day),
                                   firstPeriod: periods.lowerBound, lastPeriod: periods.upperBound,
                                   pattern: .selected, lastWeek: term.weeks, selectedWeeks: [term.defaultWeek(day)]))
    }

    private func openCourse(_ item: CourseOccurrence, tint: CourseTint) {
        guard sheet == nil, nextSheet == nil else { return }
        if !weekly {
            let day = item.date
            let scheduled = ScheduleEngine.courses(on: day, in: model.data)
            let matching = (scheduled + ScheduleEngine.cancelledCourses(on: day, in: model.data))
                .filter { $0.start < item.end && item.start < $0.end }
            if matching.count > 1 {
                let colors = ScheduleEngine.automaticTints(courses: scheduled, tasks: ScheduleEngine.tasks(on: day, in: model.data))
                sheet = .courses(matching.map { CourseDetailEntry($0, tint: colors[.course($0.id)] ?? $0.course.tint) })
                return
            }
        }
        sheet = .course(item.course.id, SchoolCalendar.key(item.date), item.id, tint: tint)
    }

    private func openTask(_ item: TaskOccurrence, on day: Date) {
        guard sheet == nil, nextSheet == nil else { return }
        if let time = item.task.time {
            let matching = ScheduleEngine.tasks(on: day, in: model.data).filter {
                $0.task.time == time && ($0.id == item.id || !$0.progress.completed || model.data.settings.showCompleted)
            }
            if matching.count > 1 {
                sheet = .tasks(matching, day)
                return
            }
        }
        sheet = .task(item, day)
    }

    private func startAdding() {
        guard model.ready, sheet == nil, nextSheet == nil else { return }
        addSource = sheetTouches.addCenter()
        adding.toggle()
    }

    private func showEditor(_ editor: AevumSheet) {
        guard adding, sheet == nil else { return }
        adding = false
        sheet = editor
    }

    private var newCourseEditor: AevumSheet? {
        guard let term = model.data.activeTerm else { return nil }
        return .courseEdit(Course(termID: term.id, weekday: SchoolCalendar.weekday(date),
                                 lastPeriod: min(2, term.periods.count), pattern: .selected, lastWeek: term.weeks, selectedWeeks: [term.defaultWeek(date)]))
    }

    private func refreshDate() {
        let today = SchoolCalendar.day(.now)
        if today != lastToday {
            if date == lastToday { selectDate(today) }
            lastToday = today
        }
        model.activate()
    }

    private func resumeLink() {
        guard let url = pendingLink else { return }
        pendingLink = nil
        openLink(url)
    }

    private func openLink(_ url: URL) {
        let host = url.host ?? ""
        guard url.isFileURL || ([WidgetBridge.urlScheme, WidgetBridge.legacyURLScheme].contains(url.scheme ?? "")
              && ["courses", "day", "course", "task"].contains(host)) else { return }
        // Keep the current editor and its dirty-state guard in charge of dismissal.
        guard model.ready, guideCompleted, !showGuide, sheet == nil, nextSheet == nil else {
            pendingLink = url
            return
        }
        adding = false
        if url.isFileURL {
            switch url.pathExtension.lowercased() {
            case "aevumcourse": sheet = .sharedTerm(url)
            case "pdf": sheet = .importPDF(url)
            default: model.error = "请选择 PDF 或 Aevum 课表文件。"
            }
            return
        }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let requested = query.first(where: { $0.name == "date" })?.value.flatMap(SchoolCalendar.date)
        let day = requested ?? SchoolCalendar.day(.now)
        withAnimation(motion) {
            date = day
            headerDate = day
            page = .courses
            weekly = host == "courses"
            highlightToday = Calendar.current.isDateInToday(day)
        }
        widgetOpenedAt = .now
        guard requested != nil, let id = query.first(where: { $0.name == "id" })?.value else { return }
        if host == "course", let event = ScheduleEngine.courses(on: day, in: model.data).first(where: { $0.id == id }) {
            sheet = .course(event.course.id, SchoolCalendar.key(day), event.id, tint: ScheduleEngine.courseTint(event.course))
        } else if host == "task", let item = ScheduleEngine.tasks(on: day, in: model.data).first(where: { $0.id == id }) {
            sheet = .task(item, day)
        }
    }

    @ViewBuilder
    private func sheetContent(_ item: AevumSheet) -> some View {
        switch item {
        case .importPDF(let url):
            PDFImportFlow(model: model, initialURL: url, pendingLink: $pendingLink) { added, updated in
                importedScheduleDate = model.importedScheduleDate()
                importMessage = "新增 \(added) 条，更新 \(updated) 条。当前学期已切换到导入目标。"
            }
        case .share:
            ScheduleShareView(data: model.data, date: date, weekly: weekly, onImport: { switchSheet(to: .sharedTerm($0)) })
        case .sharedTerm(let url):
            SharedTermImportView(model: model, url: url, onImported: { start in
                date = start
                headerDate = start
                weekly = true
                page = .courses
            })
        case .search:
            CourseSearchView(data: model.data, motion: motion, sheetTouches: sheetTouches, onClose: closeScheduleSheet) { task in
                switchSheet(to: .taskEdit(task))
            } select: { course, occurrence in
                if let term = model.data.terms.first(where: { $0.id == course.termID }), term.archived == true {
                    switchSheet(to: .course(course.id, SchoolCalendar.key(occurrence?.date ?? date), occurrence?.id))
                    return
                }
                if model.data.activeTerm?.id != course.termID { _ = model.update { $0.settings.activeTermID = course.termID } }
                if let occurrence {
                    let preposition = weekly || SchoolCalendar.day(occurrence.date) != date
                    courseFocus = CourseFocus(occurrence: occurrence, preposition: preposition)
                    revealedCourse = nil
                    pulseCourse = nil
                    var transaction = Transaction(animation: nil)
                    transaction.disablesAnimations = true
                    withTransaction(transaction) {
                        date = SchoolCalendar.day(occurrence.date)
                        page = .courses
                        weekly = false
                    }
                    sheet = nil
                } else {
                    switchSheet(to: .course(course.id, SchoolCalendar.key(date), nil))
                }
            }
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        case .calendar:
            DateJumpSheet(date: date, sheetTouches: sheetTouches, onClose: closeScheduleSheet) { target in
                jumpAfterDismiss = SchoolCalendar.day(target)
            }
            .agendaDetailPresentation()
        case .course, .task:
            detailSheet(item).agendaDetailPresentation()
        case .courses, .tasks:
            detailSheet(item).agendaDetailPresentation(initiallyExpanded: true)
        case .courseEdit, .taskEdit, .term, .change:
            editorSheet(item)
        }
    }

    @ViewBuilder
    private func detailSheet(_ item: AevumSheet) -> some View {
        AgendaSubsheet { open in
            switch item {
            case .course(let id, let day, let occurrence, let tint):
                CourseDetailView(model: model, entries: [CourseDetailEntry(courseID: id, day: day,
                                                                           occurrenceID: occurrence, tint: tint)],
                                 sheetTouches: sheetTouches, onClose: closeScheduleSheet, route: open)
            case .courses(let entries):
                CourseDetailView(model: model, entries: entries, sheetTouches: sheetTouches,
                                 onClose: closeScheduleSheet, route: open)
            case .task(let occurrence, let day):
                TaskDetailView(model: model, entries: [occurrence], day: day, weekly: weekly, sheetTouches: sheetTouches,
                               onClose: closeScheduleSheet, route: open)
            case .tasks(let entries, let day):
                TaskDetailView(model: model, entries: entries, day: day, weekly: weekly, sheetTouches: sheetTouches,
                               onClose: closeScheduleSheet, route: open)
            default:
                EmptyView()
            }
        } destination: { destination in
            editorSheet(destination)
        }
    }

    @ViewBuilder
    private func editorSheet(_ item: AevumSheet) -> some View {
        switch item {
        case .courseEdit(let course):
            if let term = model.data.terms.first(where: { $0.id == course.termID }) {
                CourseEditor(model: model, course: course, term: term, onCreated: prepareSavedCourse)
            }
        case .taskEdit(let task):
            TaskEditor(model: model, task: task, onCreated: prepareSavedTask)
        case .term(let term, let select):
            TermEditor(model: model, term: term, selectAfterSave: select)
        case .change(let course, let day, let change):
            if let term = model.data.terms.first(where: { $0.id == course.termID }) {
                CourseChangeEditor(model: model, course: course, day: day, initial: change, term: term)
            }
        default:
            EmptyView()
        }
    }

    @ViewBuilder
    private func deletionNotice(padding: CGFloat) -> some View {
        if let action = model.completionUndo, model.latestDeletion == nil {
            HStack(spacing: 12) {
                Label("已完成", systemImage: "checkmark.circle").font(.subheadline.weight(.medium))
                Button("撤销") { model.undoCompletion(action) }.buttonStyle(.glass).frame(minHeight: 44)
            }
            .padding(.horizontal, 14)
            .glassEffect(.regular, in: .capsule)
            .padding(.bottom, padding)
            .transition(.opacity)
        } else if let item = model.latestDeletion {
            HStack(spacing: 12) {
                Text("已移到最近删除").font(.subheadline.weight(.medium))
                Button("撤销") {
                    withAnimation(motion) {
                        if model.restore(item) { model.clearDeletionNotice(item.id) }
                    }
                }
                .buttonStyle(.glass)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 5)
            .glassEffect(.regular, in: .capsule)
            .padding(.bottom, padding)
            .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
        }
    }


}

private struct SavedScheduleCard: Hashable {
    let id: String
    let date: Date
    let termID: UUID?
    let title: String
}

private struct PageRevision: Hashable {
    var calendarDay: Date
    var bottomInset: CGFloat
    var today = false
    var day: Date?
    var saved: SavedScheduleCard?
    var course: String?
    var focus: String?
    var revealed: String?
}

private struct CourseSearchView: View {
    @State private var query = ""
    @State private var index: [SearchCourse] = []
    @State private var loaded = false
    let data: AevumData
    let motion: Animation?
    let sheetTouches: ScheduleSheetTouches
    let onClose: () -> Void
    let selectTask: (StudentTask) -> Void
    let select: (Course, CourseOccurrence?) -> Void

    private var matchingTasks: [StudentTask] {
        let keywords = query.split(whereSeparator: \.isWhitespace)
        guard !keywords.isEmpty else { return [] }
        return data.tasks.filter { task in
            keywords.allSatisfy { word in
                [task.title, task.note, task.examRoom ?? ""].contains { $0.localizedStandardContains(String(word)) }
            }
        }
    }

    private struct Result: Identifiable {
        let course: Course
        let occurrence: CourseOccurrence?
        var id: UUID { course.id }
    }

    private struct SearchCourse {
        let course: Course
        let events: [CourseOccurrence]
    }

    private var results: [Result] {
        let keywords = query.split(whereSeparator: \.isWhitespace).map(String.init)
        let now = Date.now
        return index.compactMap { entry in
            let course = entry.course
            let identity = [course.name, course.teacher, course.note, data.terms.first { $0.id == course.termID }?.name ?? ""]
            func matches(_ room: String) -> Bool {
                let fields = identity + [room]
                return keywords.allSatisfy { word in fields.contains { $0.localizedStandardContains(word) } }
            }
            let matching = entry.events.filter { matches($0.room) }
            let baseMatches = matches(course.room)
            guard baseMatches || !matching.isEmpty else { return nil }
            let relevant = baseMatches ? entry.events : matching
            let occurrence = relevant.first { $0.startDate >= now } ?? relevant.last
            return Result(course: course, occurrence: occurrence)
        }.sorted {
            let left = $0.occurrence?.startDate
            let right = $1.occurrence?.startDate
            return (left.flatMap { $0 >= now ? $0 : nil } ?? .distantFuture, $0.course.name)
                < (right.flatMap { $0 >= now ? $0 : nil } ?? .distantFuture, $1.course.name)
        }
    }

    var body: some View {
        let results = results
        NavigationStack {
            VStack(spacing: 4) {
                HStack(spacing: 9) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("课程、待办、教室或备注", text: $query)
                        .accessibilityIdentifier("course-search-field")
                    if !query.isEmpty {
                        Button("清除搜索", systemImage: "xmark.circle.fill") { query = "" }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.plain)
                            .foregroundStyle(.secondary)
                            .transition(.opacity)
                    }
                }
                .padding(.horizontal, 14)
                .frame(height: 44)
                .background(AppTheme().selection, in: Capsule())
                .padding(.horizontal, 18)
                .padding(.vertical, 6)
                if !loaded {
                    ProgressView().frame(maxHeight: .infinity)
                } else if results.isEmpty && matchingTasks.isEmpty {
                    ContentUnavailableView(query.cleaned.isEmpty ? "暂无课程" : "没有匹配的日程",
                                           systemImage: "magnifyingglass")
                        .transition(.opacity)
                } else {
                    List {
                        if !matchingTasks.isEmpty {
                            Section("待办") {
                                ForEach(matchingTasks) { task in
                                    Button { selectTask(task) } label: {
                                        LabeledContent(task.title, value: ScheduleEngine.deadlineLabel(task, data: data))
                                    }
                                }
                            }
                        }
                        ForEach(results) { result in
                            Button { select(result.course, result.occurrence) } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text(result.course.name).font(.headline)
                                        Text(detail(result)).font(.subheadline).foregroundStyle(.secondary)
                                        if !result.course.teacher.isEmpty {
                                            Text(result.course.teacher).font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                    Spacer(minLength: 4)
                                    Image(systemName: "chevron.right").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 3)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(GlassPressStyle())
                        }
                    }
                    .listStyle(.insetGrouped)
                    .scrollContentBackground(.hidden)
                    .scrollDismissesKeyboard(.interactively)
                    .transition(.opacity)
                }
            }
            .animation(motion, value: results.map(\.id))
            .background(AppTheme().groupedCanvas.ignoresSafeArea())
            .foregroundStyle(AppTheme().ink)
            .navigationTitle("搜索日程")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ScheduleSheetToolbarButton("完成", sheetTouches: sheetTouches, action: onClose)
            }
        }
        .task {
            let snapshot = data
            let buildIndex = Task.detached(priority: .userInitiated) {
                var entries: [SearchCourse] = []
                for course in snapshot.courses {
                    if Task.isCancelled { break }
                    entries.append(SearchCourse(course: course, events: ScheduleEngine.occurrences(of: course, in: snapshot)))
                }
                return entries
            }
            let indexed = await withTaskCancellationHandler {
                await buildIndex.value
            } onCancel: { buildIndex.cancel() }
            guard !Task.isCancelled else { return }
            withAnimation(motion) {
                index = indexed
                loaded = true
            }
        }
    }

    private func detail(_ result: Result) -> String {
        guard let occurrence = result.occurrence else {
            return ["暂无排课", result.course.room].filter { !$0.isEmpty }.joined(separator: " · ")
        }
        let term = data.terms.first { $0.id == result.course.termID }
        return [term?.archived == true ? "已归档" : term?.name ?? "", occurrence.startDate < .now ? "最近一次" : "下次",
                occurrence.date.chinese("M月d日 EEE"), SchoolCalendar.clock(occurrence.start), occurrence.room]
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

private struct AgendaSubsheet<Content: View, Destination: View>: View {
    @State private var child: AevumSheet?
    @ViewBuilder let content: (@escaping (AevumSheet) -> Void) -> Content
    @ViewBuilder let destination: (AevumSheet) -> Destination

    var body: some View {
        content { child = $0 }
            .sheet(item: $child, content: destination)
    }
}

private struct DateJumpSheet: View {
    @State private var draft: Date
    let sheetTouches: ScheduleSheetTouches
    let onClose: () -> Void
    let onJump: (Date) -> Void

    init(date: Date, sheetTouches: ScheduleSheetTouches, onClose: @escaping () -> Void, onJump: @escaping (Date) -> Void) {
        _draft = State(initialValue: date)
        self.sheetTouches = sheetTouches
        self.onClose = onClose
        self.onJump = onJump
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                DatePicker("选择日期", selection: $draft, displayedComponents: .date)
                    .datePickerStyle(.graphical)
                    .padding()
            }
            .background(AppTheme().groupedCanvas.ignoresSafeArea())
            .navigationTitle("跳转日期")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ScheduleSheetToolbarButton("取消", sheetTouches: sheetTouches, action: onClose)
                ScheduleSheetToolbarButton("跳转", confirmation: true) {
                    onJump(draft)
                    onClose()
                }
            }
        }
    }
}

// The same proportions as AevumMark, drawn in the active appearance.
private struct OpeningMark: View {
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorScheme) private var scheme
    @State private var formed = false

    var body: some View {
        ZStack {
            Color(uiColor: .systemBackground).ignoresSafeArea()
            HStack(alignment: .top, spacing: 10) {
                ForEach(0..<2) { index in
                    Capsule()
                        .frame(width: 10, height: 51)
                        .scaleEffect(x: 1, y: formed || reduced ? 1 : 0.24)
                        .opacity(formed || reduced ? 1 : 0)
                        .animation(reduced ? nil : .smooth(duration: 0.42).delay(Double(index) * 0.055), value: formed)
                }
                Circle()
                    .frame(width: 13, height: 13)
                    .offset(y: formed || reduced ? 2 : 13)
                    .opacity(formed || reduced ? 1 : 0)
                    .animation(reduced ? nil : .smooth(duration: 0.34).delay(0.14), value: formed)
            }
            .foregroundStyle(scheme == .dark ? Color.white : Color.black)
        }
        .accessibilityHidden(true)
        .onAppear { formed = true }
    }
}
