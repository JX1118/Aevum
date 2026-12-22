import SwiftUI
import ActivityKit

private struct ScheduleDetailTitle: View {
    let title: String
    let tint: CourseTint?

    var body: some View {
        Text(title)
            .font(.title2.weight(.semibold))
            .foregroundStyle(tint?.appInk ?? AppTheme().ink)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, tint == nil ? 0 : 8)
            .padding(.horizontal, tint == nil ? 0 : 9)
            .background(tint?.appFill ?? .clear, in: RoundedRectangle(cornerRadius: 8))
    }
}

struct CourseDetailEntry: Identifiable {
    let courseID: UUID
    let day: String
    let occurrenceID: String?
    var tint: CourseTint?
    var isOtherWeek = false

    var id: String { occurrenceID ?? "\(courseID)/\(day)" }

    init(courseID: UUID, day: String, occurrenceID: String?, tint: CourseTint?) {
        self.courseID = courseID
        self.day = day
        self.occurrenceID = occurrenceID
        self.tint = tint
    }

    init(_ occurrence: CourseOccurrence, tint: CourseTint?, isOtherWeek: Bool = false) {
        self.init(courseID: occurrence.course.id, day: SchoolCalendar.key(occurrence.date),
                  occurrenceID: occurrence.id, tint: tint)
        self.isOtherWeek = isOtherWeek
    }
}

struct CourseDetailView: View {
    let model: AevumModel
    let entries: [CourseDetailEntry]
    let sheetTouches: ScheduleSheetTouches
    let onClose: () -> Void
    let route: (AevumSheet) -> Void

    var body: some View {
        let visible = entries.filter { entry in
            guard let course = model.data.courses.first(where: { $0.id == entry.courseID }) else { return false }
            guard let id = entry.occurrenceID else { return true }
            return course.removedOccurrences?.contains(id) != true
        }
        NavigationStack {
            Form {
                ForEach(visible) { entry in
                    if let course = model.data.courses.first(where: { $0.id == entry.courseID }) {
                        CourseDetailSections(model: model, course: course, day: entry.day,
                                             occurrenceID: entry.occurrenceID, cardTint: entry.tint,
                                             isOtherWeek: entry.isOtherWeek, grouped: entries.count > 1,
                                             route: route, close: { if visible.count == 1 { onClose() } })
                    }
                }
            }
            .formStyle(.grouped)
            .background(AppTheme().groupedCanvas.ignoresSafeArea())
            .navigationTitle("课程详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ScheduleSheetToolbarButton("完成", confirmation: true, sheetTouches: sheetTouches, action: onClose) }
        }
    }
}

private struct CourseDetailSections: View {
    let model: AevumModel
    let course: Course
    let day: String
    let occurrenceID: String?
    let cardTint: CourseTint?
    let isOtherWeek: Bool
    let grouped: Bool
    let route: (AevumSheet) -> Void
    let close: () -> Void
    @State private var attachmentURL: URL?
    @State private var attachmentError: String?

    private var occurrence: CourseOccurrence? {
        guard let occurrenceID, let date = SchoolCalendar.date(day) else { return nil }
        return ScheduleEngine.occurrence(of: course, on: date, id: occurrenceID, in: model.data)
    }

    var body: some View {
        let occurrence = occurrence
        let changes = model.data.changes.filter { $0.courseID == course.id }
        Section {
            ScheduleDetailTitle(title: course.name, tint: isOtherWeek ? nil : (cardTint ?? ScheduleEngine.courseTint(course)))
            if isOtherWeek {
                Label("非本周", systemImage: "calendar")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            if let change = occurrence?.displayChange {
                Label(change.title, systemImage: change.symbol)
                    .font(.subheadline.weight(.medium))
            }
            if let occurrence {
                LabeledContent("日期", value: occurrence.date.chinese("M月d日 EEEE"))
                LabeledContent("时间", value: "\(SchoolCalendar.clock(occurrence.start))–\(SchoolCalendar.clock(occurrence.end))")
                if !occurrence.room.isEmpty { LabeledContent("教室", value: occurrence.room) }
            } else if !course.room.isEmpty {
                LabeledContent("教室", value: course.room)
            }
            if !course.teacher.isEmpty { LabeledContent("教师", value: course.teacher) }
            if !course.note.isEmpty { Text(course.note).foregroundStyle(.secondary) }
            if let address = course.resourceURL {
                if let url = CourseResourceLink.url(address) {
                    Link(destination: url) { Label("打开课程资料", systemImage: "link") }
                } else {
                    Label("资料链接需要修改", systemImage: "exclamationmark.circle")
                        .foregroundStyle(.secondary)
                }
            }
            if let attachment = course.attachment {
                if let attachmentURL {
                    ShareLink(item: attachmentURL) { Label(attachment.filename, systemImage: "doc") }
                } else if let attachmentError { Text(attachmentError).font(.caption).foregroundStyle(.secondary) }
                else { ProgressView("正在准备课程讲义") }
            }
        }
        .task(id: course.attachment) { await prepareAttachment() }
        if grouped {
            Section {
                DisclosureGroup {
                    courseActions(occurrence)
                    existingChanges(changes)
                    deleteButton
                } label: {
                    Text("课程操作").accessibilityLabel("\(course.name)的操作")
                }
            }
        } else {
            Section { courseActions(occurrence) }
            if !changes.isEmpty { Section("已有变更") { existingChanges(changes) } }
            Section { deleteButton }
        }
    }

    @ViewBuilder
    private func courseActions(_ occurrence: CourseOccurrence?) -> some View {
        Button("添加课程待办", systemImage: "checkmark.circle") {
            let next = ScheduleEngine.nextCourse(course, in: model.data)
            let link = next.map(ScheduleEngine.link) ?? TaskCourseLink(courseID: course.id)
            let deadline = ScheduleEngine.linkedDeadline(link, in: model.data)
            route(.taskEdit(StudentTask(due: SchoolCalendar.key(deadline ?? .now),
                                        time: deadline.map(SchoolCalendar.minutes), courseLink: link)))
        }
        classActivityControls(for: occurrence)
        Button("编辑课程", systemImage: "square.and.pencil") { route(.courseEdit(course)) }
        if let change = occurrence?.change {
            Button("编辑\(change.kind.title)", systemImage: "calendar.badge.clock") {
                route(.change(course, day, change))
            }
        } else {
            Button("调课、停课或补课", systemImage: "calendar.badge.clock") {
                route(.change(course, day, nil))
            }
        }
    }

    private func existingChanges(_ changes: [CourseChange]) -> some View {
        ForEach(changes.sorted { $0.original < $1.original }) { change in
            Button {
                route(.change(course, change.original, change))
            } label: {
                LabeledContent(change.kind.title, value: change.kind == .cancel ? change.original : change.destination)
            }
        }
    }

    private var deleteButton: some View {
        CourseRemoval(model: model, course: course, event: occurrence, done: close)
    }

    @ViewBuilder
    private func classActivityControls(for occurrence: CourseOccurrence?) -> some View {
        if let activity = model.activeClassActivity, activity.attributes.occurrenceID == occurrenceID {
            LabeledContent("实时活动进行中") { ClassActivityCountdown(end: activity.content.state.end) }
            Button("结束上课实时活动", systemImage: "stop.circle", action: model.endClassActivity)
                .disabled(model.isChangingClassActivity)
        } else if let occurrence, occurrence.change?.kind != .cancel, occurrence.startDate <= .now,
                  SchoolCalendar.time(occurrence.end, on: occurrence.date) > .now {
            Button("开始上课实时活动", systemImage: "timer") { model.startClassActivity(occurrence) }
                .disabled(model.isChangingClassActivity)
        }
    }

    private func prepareAttachment() async {
        attachmentURL = nil
        attachmentError = nil
        guard let attachment = course.attachment else { return }
        let filename = URL(fileURLWithPath: attachment.filename).lastPathComponent
        guard !["", ".", "..", "/"].contains(filename) else {
            attachmentError = "无法打开讲义。"
            return
        }
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let url = directory.appending(path: filename)
        let bytes = attachment.data
        let write = Task.detached(priority: .utility) {
            try Task.checkCancellation()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try bytes.write(to: url, options: .atomic)
        }
        let result = await withTaskCancellationHandler {
            await write.result
        } onCancel: {
            write.cancel()
        }
        if Task.isCancelled {
            try? FileManager.default.removeItem(at: directory)
        } else if case .success = result {
            attachmentURL = url
        } else {
            try? FileManager.default.removeItem(at: directory)
            attachmentError = "无法打开讲义。"
        }
    }
}

private struct ClassActivityCountdown: View {
    let end: Date

    var body: some View {
        Text(timerInterval: end.addingTimeInterval(-86_400)...end, countsDown: true)
            .monospacedDigit()
            .lineLimit(1)
            .fixedSize()
            .accessibilityLabel("剩余时间")
    }
}

struct TaskDetailView: View {
    let model: AevumModel
    let entries: [TaskOccurrence]
    let day: Date
    let weekly: Bool
    let sheetTouches: ScheduleSheetTouches
    let onClose: () -> Void
    let route: (AevumSheet) -> Void

    var body: some View {
        let grouped = entries.count > 1
        let ids = Set(entries.map(\.id))
        let tasks = ScheduleEngine.tasks(on: day, in: model.data)
        let visible = grouped ? tasks.filter { ids.contains($0.id) } : entries
        let courses = weekly
            ? ScheduleEngine.weeklyCourses(on: day, in: model.data).filter { !$0.isOtherWeek && !$0.isCancelled }.map(\.occurrence)
            : ScheduleEngine.courses(on: day, in: model.data)
        let colors = ScheduleEngine.automaticTints(courses: courses, tasks: tasks)
        NavigationStack {
            Form {
                ForEach(visible) { entry in
                    TaskDetailSections(model: model, occurrence: entry, day: day,
                                       cardTint: colors[.task(entry.id)], grouped: grouped,
                                       route: route, close: { if visible.count == 1 { onClose() } })
                }
            }
            .formStyle(.grouped)
            .background(AppTheme().groupedCanvas.ignoresSafeArea())
            .navigationTitle("待办详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ScheduleSheetToolbarButton("完成", confirmation: true, sheetTouches: sheetTouches, action: onClose) }
        }
    }
}

private struct TaskDetailSections: View {
    let model: AevumModel
    let occurrence: TaskOccurrence
    let day: Date
    let cardTint: CourseTint?
    let grouped: Bool
    let route: (AevumSheet) -> Void
    let close: () -> Void
    @State private var showingPostpone = false
    @State private var newDate = SchoolCalendar.add(1, to: .now)

    private var item: TaskOccurrence {
        if grouped { return occurrence }
        return ScheduleEngine.tasks(on: day, in: model.data, only: occurrence.task.id).first(where: { $0.id == occurrence.id })
            ?? TaskOccurrence(task: occurrence.task, original: occurrence.original,
                              progress: model.data.progress[occurrence.id] ?? TaskProgress(), carried: occurrence.carried)
    }

    var body: some View {
        let item = item
        Section {
            ScheduleDetailTitle(title: item.task.title, tint: cardTint ?? item.task.tint ?? .blue)
            let exam = item.task.isExam == true
            LabeledContent(exam ? "考试日期" : "截止日期", value: day.chinese("M月d日 EEEE"))
            if let time = item.task.time {
                let end = item.task.examEnd.map { "–" + SchoolCalendar.clock(SchoolCalendar.minutes($0)) } ?? ""
                LabeledContent(exam ? "考试时间" : "截止时间", value: SchoolCalendar.clock(time) + (exam ? end : ""))
            }
            if exam, let room = item.task.examRoom, !room.isEmpty { LabeledContent("考试地点", value: room) }
            if exam {
                TimelineView(.everyMinute) { context in
                    LabeledContent("考试状态", value: item.progress.completed ? "已完成" :
                        ExamCountdown.label(day: day, time: item.task.time, end: item.task.examEnd, now: context.date))
                }
            }
            if let link = item.task.courseLink {
                LabeledContent("关联课程", value: model.data.courses.first { $0.id == link.courseID }?.name ?? "课程不可用")
                if link.originalDay != nil { LabeledContent("截止规则", value: "上课前 \(link.leadMinutes) 分钟") }
            }
            LabeledContent("优先级", value: item.task.priority.title)
            if item.task.important == true && !exam {
                Label(item.task.isExam == true ? "考试" : "重要截止", systemImage: "flag.fill")
                let days = SchoolCalendar.distance(.now, day)
                if days >= 0 { LabeledContent("倒计时", value: days == 0 ? "今天" : "还有 \(days) 天") }
            }
            if !exam && item.task.repeatRule != .none { LabeledContent("重复", value: item.task.repeatRule.title) }
            if !item.task.note.isEmpty { Text(item.task.note).foregroundStyle(.secondary) }
        }
        if !item.task.subtasks.isEmpty {
            Section("子任务") {
                ForEach(item.task.subtasks) { step in
                    Button {
                        model.toggleStep(step.id, for: item)
                    } label: {
                        Label(step.title, systemImage: item.progress.checked.contains(step.id) ? "checkmark.circle.fill" : "circle")
                    }
                    .accessibilityAddTraits(item.progress.checked.contains(step.id) ? .isSelected : [])
                }
            }
        }
        Section {
            if grouped {
                DisclosureGroup {
                    taskActions(item)
                } label: {
                    Text(item.task.isExam == true ? "考试操作" : "待办操作").accessibilityLabel("\(item.task.title)的操作")
                }
            } else { taskActions(item) }
        }
        .sheet(isPresented: $showingPostpone) {
            EditorFrame(model: model, title: "顺延待办", valid: true, hasChanges: newDate != SchoolCalendar.add(1, to: max(day, SchoolCalendar.day(.now))),
                        save: {
                            let saved = model.postpone(item, to: newDate)
                            if grouped && saved { close() }
                            return saved
                        }) {
                DatePicker("新的截止日期", selection: $newDate,
                           in: SchoolCalendar.add(1, to: day)..., displayedComponents: .date)
            }
            .presentationDetents([.medium])
        }
    }

    @ViewBuilder
    private func taskActions(_ item: TaskOccurrence) -> some View {
        Button(item.progress.completed ? "标记为未完成" : "标记为完成",
                             systemImage: item.progress.completed ? "arrow.uturn.backward" : "checkmark.circle") {
            model.toggle(item, on: day)
        }
        if !item.progress.completed && item.task.isExam != true && item.task.courseLink?.originalDay == nil {
            Button("顺延到其他日期", systemImage: "calendar.badge.clock") {
                newDate = SchoolCalendar.add(1, to: max(day, SchoolCalendar.day(.now)))
                showingPostpone = true
            }
        }
        if !item.progress.completed && item.task.repeatRule != .none {
            Button("跳过本次", systemImage: "forward.end") {
                if model.skip(item) { close() }
            }
        }
        Button(item.task.isExam == true ? "编辑考试" : "编辑待办", systemImage: "square.and.pencil") {
            if let task = model.data.tasks.first(where: { $0.id == item.task.id }) { route(.taskEdit(task)) }
        }
        Button("移到最近删除", systemImage: "trash", role: .destructive) {
            if model.delete(item.task) { close() }
        }
    }
}

struct CourseQuickActions: View {
    let model: AevumModel
    let event: CourseOccurrence
    let route: (AevumSheet) -> Void

    var body: some View {
        Button("复制课程", systemImage: "plus.square.on.square") {
            var copy = event.course
            copy.id = UUID()
            route(.courseEdit(copy))
        }
        Button("编辑课程与教室", systemImage: "pencil") { route(.courseEdit(event.course)) }
        Button("调整这一次课", systemImage: "calendar.badge.clock") {
            route(.change(event.course, SchoolCalendar.key(event.date), event.change))
        }
        Button("添加课程待办", systemImage: "checkmark.circle") {
            let next = ScheduleEngine.nextCourse(event.course, in: model.data)
            let link = next.map(ScheduleEngine.link) ?? TaskCourseLink(courseID: event.course.id)
            let deadline = ScheduleEngine.linkedDeadline(link, in: model.data)
            route(.taskEdit(StudentTask(due: SchoolCalendar.key(deadline ?? event.date),
                                        time: deadline.map(SchoolCalendar.minutes), courseLink: link)))
        }
    }
}

import UniformTypeIdentifiers

struct ScheduleShareView: View {
    private enum RangeChoice: String, CaseIterable, Identifiable {
        case day = "所选当天", week = "所选周", nextWeek = "下一周", custom = "自选日期", term = "整学期"
        var id: Self { self }
    }
    private enum Layout: String, CaseIterable, Identifiable {
        case list = "日程列表", columns = "每周分栏"
        var id: Self { self }
    }
    private enum Palette: String, CaseIterable {
        case original = "原始", simple = "简约", mono = "黑白"
    }
    private enum Format: String, CaseIterable {
        case photo = "PNG", pdf = "PDF", text = "文本", exchange = "可导入"
    }
    private struct Options: Hashable {
        var range: RangeChoice
        var start: Date
        var end: Date
        var layout: Layout
        var showTerm = false
        var showRooms = false
        var showTeachers = false
        var showTasks = false
        var showEmptyDays = false
        var palette = Palette.original
        var format = Format.photo
    }
    private struct SharedEvent: Identifiable {
        let id: String
        let time: Int?
        let timeLabel: String
        let title: String
        let details: String
        let tint: CourseTint
    }
    private struct SharedDay: Identifiable {
        let date: Date
        let events: [SharedEvent]
        var id: Date { date }
    }

    @Environment(\.dismiss) private var dismiss
    let data: AevumData
    let date: Date
    @State private var options: Options
    @State private var preview: UIImage?
    @State private var textPreview: String?
    @State private var file: URL?
    @State private var generatedText: String?
    @State private var error: String?
    @State private var working = false
    @State private var progress = 0.0
    @State private var job: Task<Void, Never>?
    @State private var pickingFile = false
    @State private var copied = false
    let onImport: (URL) -> Void

    init(data: AevumData, date: Date, weekly: Bool, onImport: @escaping (URL) -> Void) {
        self.onImport = onImport
        self.data = data
        self.date = SchoolCalendar.day(date)
        _options = State(initialValue: Options(range: weekly ? .week : .day,
            start: SchoolCalendar.day(date), end: SchoolCalendar.add(6, to: date),
            layout: weekly ? .columns : .list))
    }

    private var bounds: (Date, Date) {
        switch options.format == .exchange ? RangeChoice.term : options.range {
        case .day: return (date, date)
        case .week:
            let monday = SchoolCalendar.monday(date)
            return (monday, SchoolCalendar.add(6, to: monday))
        case .nextWeek:
            let monday = SchoolCalendar.add(7, to: SchoolCalendar.monday(date))
            return (monday, SchoolCalendar.add(6, to: monday))
        case .custom: return (SchoolCalendar.day(options.start), SchoolCalendar.day(options.end))
        case .term:
            guard let term = data.activeTerm else { return (date, date) }
            return (term.startDate, SchoolCalendar.add(term.weeks * 7 - 1, to: term.startDate))
        }
    }
    private var dayCount: Int { SchoolCalendar.distance(bounds.0, bounds.1) + 1 }
    private var validRange: Bool { (1...366).contains(dayCount) }
    private var rangeLabel: String {
        if dayCount == 1 { return bounds.0.chinese("yyyy年M月d日 EEEE") }
        return bounds.0.chinese("yyyy年M月d日") + " – " + bounds.1.chinese("yyyy年M月d日")
    }

    var body: some View {
        NavigationStack {
            Form {
                Group {
                    Section("格式") {
                        Picker("格式", selection: $options.format) {
                            ForEach(Format.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }.pickerStyle(.segmented)
                        if options.format == .exchange {
                            Text("分享当前学期全部课程、节次、周次、调停补课及特殊日期。对方在 Aevum 中确认后即可新建学期。")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    settings
                }.disabled(working)
                previewSection
                outputSection
                Section {
                    Button("从文件导入 Aevum 课表", systemImage: "folder") { pickingFile = true }
                        .disabled(working)
                }
            }
            .fileImporter(isPresented: $pickingFile, allowedContentTypes: [.data]) { result in
                do {
                    let url = try result.get()
                    guard url.pathExtension.lowercased() == "aevumcourse" else {
                        error = "请选取 .aevumcourse 文件。"
                        return
                    }
                    onImport(url)
                } catch let failure as CocoaError where failure.code == .userCancelled {
                    return
                } catch { self.error = "无法打开课表文件，请重新选择。\(error.localizedDescription)" }
            }
            .navigationTitle("分享课表")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
            .onDisappear { job?.cancel(); clearOutput() }
            .task(id: options) {
                clearOutput()
                preview = nil
                textPreview = nil
                guard validRange, options.format != .exchange else { return }
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled else { return }
                let days = sharedDays(from: bounds.0, count: min(7, dayCount))
                if options.format == .text {
                    textPreview = (textHeader + textLines(days)).joined(separator: "\n")
                    return
                }
                preview = image(for: days, scale: 1.5)
                if preview == nil { error = "无法生成预览，请缩短日期范围。" }
            }
            .alert("已复制课表文本", isPresented: $copied) { Button("好", role: .cancel) {} }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    @ViewBuilder private var settings: some View {
        Section("时间范围") {
            if options.format != .exchange {
                Picker("日期范围", selection: $options.range) {
                    ForEach(RangeChoice.allCases.filter { $0 != .term || data.activeTerm != nil }) { choice in
                        Text(choice.rawValue).tag(choice)
                    }
                }
                if options.range == .custom {
                    DatePicker("开始日期", selection: Binding(get: { options.start }, set: {
                        options.start = SchoolCalendar.day($0)
                        options.end = max(options.end, options.start)
                    }), displayedComponents: .date)
                    DatePicker("结束日期", selection: $options.end, in: options.start..., displayedComponents: .date)
                }
            }
            Text(rangeLabel).font(.subheadline).foregroundStyle(.secondary)
            if !validRange { Text("请选择不超过 366 天的有效时间范围。").font(.footnote).foregroundStyle(.red) }
        }
        if options.format == .photo || options.format == .pdf {
            Section("排版") {
                Picker("排版", selection: $options.layout) {
                    ForEach(Layout.allCases) { layout in Text(layout.rawValue).tag(layout) }
                }
                Picker("配色", selection: $options.palette) {
                    ForEach(Palette.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented)
            }
        }
        Section {
            Toggle("学期名称", isOn: $options.showTerm)
            Toggle("教室", isOn: $options.showRooms)
            Toggle("教师", isOn: $options.showTeachers)
            if options.format != .exchange {
                Toggle("显示空闲日期", isOn: $options.showEmptyDays)
                Toggle("包含私人待办与考试", isOn: $options.showTasks)
            }
        } header: {
            Text("内容与隐私")
        } footer: {
            Text(options.format == .exchange
                 ? "文件不含待办、考试、备注、附件、链接及提醒。请核对课程名称、教师和教室信息。"
                 : "默认只分享课程名称和上课时间。开启私人待办与考试后将公开未完成事项的名称和时间。")
        }
    }

    private var previewSection: some View {
        Section(options.format == .exchange || dayCount <= 7 ? "内容预览" : "前 7 天预览") {
            if options.format == .exchange {
                let courses = data.courses.filter { $0.termID == data.activeTerm?.id }
                if courses.isEmpty { Text("当前学期没有可分享的课程。") }
                if options.showTerm { Text(data.activeTerm?.name ?? "") }
                ForEach(courses) { course in
                    Text([course.name, options.showRooms ? course.room : "",
                          options.showTeachers ? course.teacher : ""].filter { !$0.isEmpty }.joined(separator: " · "))
                }
                if options.showRooms {
                    let ids = Set(courses.map(\.id))
                    ForEach(data.changes.filter { ids.contains($0.courseID) && !$0.room.isEmpty }) { change in
                        Text(change.kind.title + " · " + change.destination + " · " + change.room).font(.footnote)
                    }
                }
            } else if let textPreview {
                Text(textPreview).font(.footnote)
            } else if let preview {
                Image(uiImage: preview).resizable().scaledToFit().clipShape(.rect(cornerRadius: 10))
                    .accessibilityLabel("课表导出预览")
            } else if validRange && error == nil {
                ProgressView().frame(maxWidth: .infinity)
            }
        }
    }

    private var outputSection: some View {
        Section {
            if let error { Text(error).font(.footnote).foregroundStyle(.red) }
            if working {
                ProgressView("正在生成 · \(Int(progress * 100))%", value: progress)
                Button("取消生成", role: .cancel) { job?.cancel() }
            } else {
                Button(file != nil || generatedText != nil ? "重新生成" : "生成" + options.format.rawValue + "课表") {
                    clearOutput()
                    working = true
                    progress = 0
                    job = Task { await generate() }
                }.disabled(!validRange || (options.format == .photo && dayCount > 14)
                           || (options.format == .exchange && !data.courses.contains { $0.termID == data.activeTerm?.id }))
                if let file {
                    ShareLink(item: file) { Label("保存或分享课表", systemImage: "square.and.arrow.up") }
                }
                if let generatedText {
                    ShareLink(item: generatedText) { Label("分享文本", systemImage: "square.and.arrow.up") }
                    Button("复制文本", systemImage: "doc.on.doc") {
                        UIPasteboard.general.string = generatedText
                        copied = true
                    }
                    Text(generatedText).font(.caption).lineLimit(10).textSelection(.enabled)
                }
            }
        } footer: {
            if options.format == .photo { Text("图片最多 14 天。较长范围可选按周分页的 PDF。") }
        }
    }

    private func sharedDays(from start: Date, count: Int) -> [SharedDay] {
        let deadlines = options.showTasks ? ScheduleEngine.linkedDeadlines(in: data) : [:]
        return (0..<max(0, count)).map { offset in
            let day = SchoolCalendar.add(offset, to: start)
            let courses = ScheduleEngine.courses(on: day, in: data)
            var events = courses.map { event in
                let details = [options.showRooms ? event.room : "", options.showTeachers ? event.course.teacher : "",
                               event.displayChange?.title ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
                return SharedEvent(id: "c-" + event.id, time: event.start,
                    timeLabel: SchoolCalendar.clock(event.start) + "–" + SchoolCalendar.clock(event.end),
                    title: event.course.name, details: details, tint: ScheduleEngine.courseTint(event.course))
            }
            if options.showTasks {
                events += ScheduleEngine.tasks(on: day, in: data, linkedDeadlines: deadlines).filter { !$0.progress.completed }.map { occurrence in
                    let task = occurrence.task
                    return SharedEvent(id: "t-" + occurrence.id, time: task.time,
                        timeLabel: task.time.map(SchoolCalendar.clock) ?? "全天",
                        title: (task.isExam == true ? "考试 · " : "待办 · ") + task.title,
                        details: "", tint: task.tint ?? .graphite)
                }
            }
            events.sort { ($0.time ?? 1440, $0.title, $0.id) < ($1.time ?? 1440, $1.title, $1.id) }
            return SharedDay(date: day, events: events)
        }
    }

    private func poster(_ days: [SharedDay]) -> some View {
        let shown = days.filter { options.showEmptyDays || !$0.events.isEmpty }
        let width: CGFloat = options.layout == .columns ? 840 : 420
        let start = days.first?.date ?? bounds.0
        let end = days.last?.date ?? start
        return VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text(start.chinese("yyyy年M月d日") + (start == end ? "" : " – " + end.chinese("M月d日")))
                    .font(.headline)
                Spacer()
                if options.showTerm, let term = data.activeTerm {
                    Text(term.name).font(.subheadline).foregroundStyle(.gray)
                }
            }
            if shown.isEmpty {
                Text("该时间范围暂无安排").font(.subheadline).foregroundStyle(.gray).padding(.vertical, 18)
            } else if options.layout == .list {
                ForEach(shown) { day in listDay(day) }
            } else {
                // Preserve calendar-week grouping even if empty columns are omitted.
                let weekStarts = Array(Set(shown.map { SchoolCalendar.monday($0.date) })).sorted()
                ForEach(weekStarts, id: \.self) { monday in
                    let week = shown.filter { SchoolCalendar.monday($0.date) == monday }
                    weekGrid(week)
                }
            }
        }
        .foregroundStyle(Color.black)
        .padding(24)
        .frame(width: width, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background(Color.white)
        .environment(\.colorScheme, .light)
        .environment(\.dynamicTypeSize, .medium)
        .environment(\.locale, Locale(identifier: "zh_CN"))
    }

    private func listDay(_ day: SharedDay) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(day.date.chinese("M月d日 EEEE")).font(.headline)
            if day.events.isEmpty { Text("无安排").font(.caption).foregroundStyle(.gray) }
            ForEach(day.events) { event in
                HStack(alignment: .top, spacing: 10) {
                    Text(event.timeLabel).font(.caption.monospacedDigit())
                        .foregroundStyle(.gray).frame(width: 91, alignment: .leading)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(event.title).font(.subheadline.weight(.semibold)).foregroundStyle(ink(event))
                        if !event.details.isEmpty { Text(event.details).font(.caption).foregroundStyle(.gray) }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(10)
                .background(fill(event),
                            in: RoundedRectangle(cornerRadius: 9))
            }
        }
    }

    private func fill(_ event: SharedEvent) -> Color {
        switch options.palette {
        case .original: event.tint.band.opacity(0.64)
        case .simple: event.tint.fill
        case .mono: Color(white: 0.95)
        }
    }

    private func ink(_ event: SharedEvent) -> Color {
        options.palette == .mono ? .black : event.tint.ink
    }

    private func weekGrid(_ week: [SharedDay]) -> some View {
        let minutes = Set(week.flatMap { $0.events.map { $0.time ?? 1440 } }).sorted()
        let width = (792 - 7 * CGFloat(week.count - 1)) / CGFloat(max(week.count, 1))
        return Grid(alignment: .topLeading, horizontalSpacing: 7, verticalSpacing: 7) {
            GridRow {
                ForEach(week) { day in
                    Text(day.date.chinese("EEE  M/d")).font(.subheadline.weight(.semibold))
                        .frame(width: width, alignment: .leading)
                }
            }
            // A row grows to fit its tallest cell, keeping all subsequent starts aligned.
            ForEach(minutes, id: \.self) { minute in
                GridRow {
                    ForEach(week) { day in
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(day.events.filter { ($0.time ?? 1440) == minute }) { event in
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(event.timeLabel).font(.system(size: 11, weight: .medium, design: .monospaced))
                                    Text(event.title).font(.system(size: 14, weight: .semibold))
                                    if !event.details.isEmpty { Text(event.details).font(.system(size: 11)) }
                                }
                                .foregroundStyle(ink(event))
                                .padding(8)
                                .frame(width: width, alignment: .leading)
                                .fixedSize(horizontal: false, vertical: true)
                                .background(fill(event), in: RoundedRectangle(cornerRadius: 8))
                            }
                        }.frame(width: width, alignment: .topLeading)
                    }
                }
            }
        }
    }

    private func image(for days: [SharedDay], scale: CGFloat) -> UIImage? {
        let renderer = ImageRenderer(content: poster(days))
        renderer.scale = scale
        var safe = false
        renderer.render { size, _ in
            safe = size.height <= 12_000 && size.height * size.width <= 5_000_000
        }
        return safe ? renderer.uiImage : nil
    }

    private func clearOutput() {
        if let file { try? FileManager.default.removeItem(at: file) }
        file = nil
        generatedText = nil
        error = nil
        copied = false
    }

    private var textHeader: [String] {
        var parts = [rangeLabel]
        if options.showTerm, let term = data.activeTerm { parts.append(term.name) }
        return parts
    }

    private func textLines(_ days: [SharedDay]) -> [String] {
        var parts = [String]()
        for day in days {
            if day.events.isEmpty && !options.showEmptyDays { continue }
            parts.append("\n" + day.date.chinese("M月d日 EEEE"))
            if day.events.isEmpty { parts.append("无安排") }
            parts += day.events.map { [$0.timeLabel, $0.title, $0.details].filter { !$0.isEmpty }.joined(separator: "  ") }
        }
        return parts
    }

    private func generate() async {
        defer { working = false; job = nil }
        let ext: String
        switch options.format {
        case .photo: ext = "png"
        case .pdf: ext = "pdf"
        case .exchange: ext = "aevumcourse"
        case .text: ext = "txt"
        }
        let url = FileManager.default.temporaryDirectory.appending(path: "Aevum-\(UUID().uuidString).\(ext)")
        defer { if file != url { try? FileManager.default.removeItem(at: url) } }
        do {
            try await Task.sleep(for: .milliseconds(30))
            switch options.format {
            case .exchange:
                let exchange = try CourseExchange(data: data, showTerm: options.showTerm,
                                                  teachers: options.showTeachers, rooms: options.showRooms)
                _ = try exchange.unpack()
                let bytes = try JSONEncoder().encode(exchange)
                guard bytes.count <= CourseExchange.maxBytes else {
                    error = "课表文件超过 2 MB，请改用 PDF。"
                    return
                }
                try bytes.write(to: url, options: .atomic)
            case .photo:
                let days = sharedDays(from: bounds.0, count: dayCount)
                guard let output = image(for: days, scale: 2) else {
                    error = "图片过长，请缩短日期范围或改用 PDF。"
                    return
                }
                progress = 0.5
                let bytes = await Task.detached { output.pngData() }.value
                try Task.checkCancellation()
                guard let bytes else { throw DataValidation.invalid }
                try bytes.write(to: url, options: .atomic)
            case .pdf:
                let count = try await writePDF(url)
                guard let pdf = CGPDFDocument(url as CFURL), pdf.numberOfPages == count, count > 0
                else { throw DataValidation.invalid }
            case .text:
                var parts = textHeader
                for offset in stride(from: 0, to: dayCount, by: 7) {
                    try await Task.sleep(for: .milliseconds(5))
                    let days = sharedDays(from: SchoolCalendar.add(offset, to: bounds.0), count: min(7, dayCount - offset))
                    parts += textLines(days)
                    progress = min(1, Double(offset + 7) / Double(dayCount))
                }
                try Task.checkCancellation()
                generatedText = parts.joined(separator: "\n")
                return
            }
            try Task.checkCancellation()
            file = url
        } catch is CancellationError {
        } catch { self.error = "无法生成课表：" + error.localizedDescription }
    }

    private func writePDF(_ url: URL) async throws -> Int {
        var page = CGRect(x: 0, y: 0, width: 842, height: 595)
        guard let context = CGContext(url as CFURL, mediaBox: &page, nil) else { throw DataValidation.invalid }
        defer { context.closePDF() }
        var offset = 0
        var count = 0
        while offset < dayCount {
            try await Task.sleep(for: .milliseconds(10))
            let start = SchoolCalendar.add(offset, to: bounds.0)
            let length = min(8 - SchoolCalendar.weekday(start), dayCount - offset)
            var days = sharedDays(from: start, count: length)
            offset += length
            progress = Double(offset) / Double(dayCount)
            guard options.showEmptyDays || days.contains(where: { !$0.events.isEmpty })
                    || (count == 0 && offset == dayCount) else { continue }
            if !options.showEmptyDays && !days.contains(where: { !$0.events.isEmpty }) {
                days = [SharedDay(date: bounds.0, events: []), SharedDay(date: bounds.1, events: [])]
            }
            try autoreleasepool {
                var drawn = false
                let renderer = ImageRenderer(content: poster(days))
                renderer.render { size, draw in
                    guard size.height > 0, size.height <= 14_400 else { return }
                    var bounds = CGRect(origin: .zero, size: size)
                    let box = Data(bytes: &bounds, count: MemoryLayout<CGRect>.size)
                    context.beginPDFPage([kCGPDFContextMediaBox: box] as CFDictionary)
                    draw(context)
                    context.endPDFPage()
                    drawn = true
                }
                guard drawn else { throw DataValidation.invalid }
            }
            count += 1
        }
        return count
    }
}

// Only timetable fields cross this boundary. Local IDs are regenerated on every import.
private struct CourseExchange: Codable {
    struct Edit: Codable {
        let kind: CourseChangeKind
        let original, destination: String
        let firstPeriod, lastPeriod: Int
        let room: String?
        let omitted: [String]
    }
    struct Lesson: Codable {
        let name: String
        let teacher, room: String?
        let tint: CourseTint
        let weekday, firstPeriod, lastPeriod: Int
        let pattern: WeekPattern
        let firstWeek, lastWeek: Int
        let selectedWeeks: Set<Int>
        let omitted: [String]
        let edits: [Edit]
    }
    let version: Int
    let name: String?
    let start: String
    let weeks: Int
    let periods: [Period]
    let dayOverrides: [String: String]?
    let lessons: [Lesson]
    static let maxBytes = 2_000_000

    init(data: AevumData, showTerm: Bool, teachers: Bool, rooms: Bool) throws {
        guard let term = data.activeTerm else { throw DataValidation.invalid }
        version = 1
        name = showTerm ? term.name : nil
        start = term.start
        weeks = term.weeks
        periods = term.periods
        dayOverrides = term.dayOverrides
        let edits = Dictionary(grouping: data.changes, by: \.courseID)
        lessons = data.courses.filter { $0.termID == term.id }.map { course in
            func omitted(_ id: UUID) -> [String] {
                let prefix = id.uuidString
                return (course.removedOccurrences ?? []).compactMap { value in
                    guard value == prefix || value.hasPrefix(prefix + "/") else { return nil }
                    return String(value.dropFirst(prefix.count))
                }.sorted()
            }
            return Lesson(name: course.name, teacher: teachers ? course.teacher : nil,
                          room: rooms ? course.room : nil, tint: ScheduleEngine.courseTint(course),
                          weekday: course.weekday, firstPeriod: course.firstPeriod, lastPeriod: course.lastPeriod,
                          pattern: course.pattern, firstWeek: course.firstWeek, lastWeek: course.lastWeek,
                          selectedWeeks: course.selectedWeeks, omitted: omitted(course.id),
                          edits: edits[course.id, default: []].map {
                Edit(kind: $0.kind, original: $0.original, destination: $0.destination,
                     firstPeriod: $0.firstPeriod, lastPeriod: $0.lastPeriod,
                     room: rooms ? $0.room : nil, omitted: omitted($0.id))
            })
        }
    }

    func unpack() throws -> (term: Term, courses: [Course], changes: [CourseChange]) {
        guard version == 1 else { throw DataValidation.version }
        guard (1...500).contains(lessons.count), (name?.count ?? 0) <= 200,
              (dayOverrides?.count ?? 0) <= 730, lessons.reduce(0, { $0 + $1.edits.count }) <= 3000
        else { throw DataValidation.invalid }
        let term = Term(name: name ?? "分享的课表", start: start, weeks: weeks,
                        periods: periods, dayOverrides: dayOverrides)
        var courses = [Course](), changes = [CourseChange]()
        for lesson in lessons {
            guard lesson.name.count <= 300, (lesson.teacher?.count ?? 0) <= 300,
                  (lesson.room?.count ?? 0) <= 300 else { throw DataValidation.invalid }
            var course = Course(termID: term.id, name: lesson.name, room: lesson.room ?? "",
                                teacher: lesson.teacher ?? "", tint: lesson.tint, automaticTint: false,
                                weekday: lesson.weekday, firstPeriod: lesson.firstPeriod, lastPeriod: lesson.lastPeriod,
                                pattern: lesson.pattern, firstWeek: lesson.firstWeek, lastWeek: lesson.lastWeek,
                                selectedWeeks: lesson.selectedWeeks)
            var removed = Set<String>()
            func restore(_ omissions: [String], id: UUID, isEdit: Bool) throws {
                for suffix in omissions {
                    let pieces = suffix.split(separator: "/")
                    guard (isEdit ? 0...1 : 1...2).contains(pieces.count),
                          pieces.allSatisfy({ SchoolCalendar.date(String($0)) != nil }),
                          suffix == pieces.map({ "/" + $0 }).joined() else { throw DataValidation.invalid }
                    removed.insert(id.uuidString + suffix)
                }
            }
            try restore(lesson.omitted, id: course.id, isEdit: false)
            for edit in lesson.edits {
                guard (edit.room?.count ?? 0) <= 300 else { throw DataValidation.invalid }
                let change = CourseChange(courseID: course.id, kind: edit.kind, original: edit.original,
                                          destination: edit.destination, firstPeriod: edit.firstPeriod,
                                          lastPeriod: edit.lastPeriod, room: edit.room ?? "")
                try restore(edit.omitted, id: change.id, isEdit: true)
                changes.append(change)
            }
            if !removed.isEmpty { course.removedOccurrences = removed }
            courses.append(course)
        }
        try DataValidation.check(AevumData(terms: [term], courses: courses, changes: changes))
        return (term, courses, changes)
    }

    static func read(_ url: URL) throws -> CourseExchange {
        guard url.isFileURL else { throw DataValidation.invalid }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, let size = values.fileSize, (1...maxBytes).contains(size)
        else { throw DataValidation.invalid }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: maxBytes + 1) ?? Data()
        guard data.count <= maxBytes else { throw DataValidation.invalid }
        return try JSONDecoder().decode(Self.self, from: data)
    }
}

struct SharedTermImportView: View {
    let model: AevumModel
    let url: URL
    var onImported: (Date) -> Void = { _ in }
    @Environment(\.dismiss) private var dismiss
    @State private var draft: (term: Term, courses: [Course], changes: [CourseChange])?
    @State private var error: String?
    @State private var name = ""

    var body: some View {
        NavigationStack {
            Form {
                if let error { Text(error).foregroundStyle(.red) }
                if let draft {
                    Section {
                        TextField("新学期名称", text: $name)
                        LabeledContent("第一周周一", value: draft.term.start)
                        LabeledContent("教学周数", value: "\(draft.term.weeks) 周")
                        LabeledContent("调停补课", value: "\(draft.changes.count) 条")
                        LabeledContent("特殊日期", value: "\(draft.term.dayOverrides?.count ?? 0) 天")
                    } footer: {
                        Text("确认后将新建独立学期，保留已有学期和待办。")
                    }
                    Section("课程预览 · \(draft.courses.count) 条") {
                        ForEach(draft.courses) { course in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(course.name).font(.headline)
                                Text("周\(SchoolCalendar.weekdays[course.weekday - 1]) · 第 \(course.firstPeriod)–\(course.lastPeriod) 节 · \(course.pattern.title)")
                                Text(course.pattern == .selected
                                     ? "第 " + course.selectedWeeks.sorted().map(String.init).joined(separator: "、") + " 周"
                                     : "第 \(course.firstWeek)–\(course.lastWeek) 周")
                                if !course.room.isEmpty || !course.teacher.isEmpty {
                                    Text([course.room, course.teacher].filter { !$0.isEmpty }.joined(separator: " · "))
                                }
                            }.font(.subheadline)
                        }
                    }
                } else if error == nil { ProgressView("正在检查课表…") }
            }
            .navigationTitle("导入课表预览")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确认导入") {
                        guard var draft else { return }
                        draft.term.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        if model.importSharedTerm(draft.term, courses: draft.courses, changes: draft.changes) {
                            onImported(draft.term.startDate)
                            dismiss()
                        } else {
                            error = model.error ?? "未能保存学期，请检查后重试。"
                            model.error = nil
                        }
                    }.disabled(draft == nil || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .task(id: url) {
                draft = nil
                error = nil
                do {
                    let result = try await Task.detached { [url] in try CourseExchange.read(url).unpack() }.value
                    try Task.checkCancellation()
                    name = result.term.name
                    draft = result
                } catch is CancellationError {
                } catch {
                    self.error = "无法导入。请检查文件是否为有效的 Aevum 课表、版本是否兼容，以及文件大小是否不超过 2 MB。"
                }
            }
        }
    }
}
