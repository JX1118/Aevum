import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct EditorConfirmation {
    let title: String
    let message: String
    let confirm: String
    var destructive = false
    var alternative: (title: String, save: () -> Bool)?

    static func conflict(_ message: String) -> Self {
        Self(title: "上课时间冲突", message: message, confirm: "仍然保存")
    }
}

struct EditorFrame<Content: View>: View {
    @Environment(\.dismiss) private var dismiss
    var model: AevumModel? = nil
    let title: String
    let valid: Bool
    var hasChanges = false
    var confirmBeforeSaving: (() -> EditorConfirmation?)? = nil
    let save: () -> Bool
    @State private var confirmation: EditorConfirmation?
    @State private var savingFailure: String?
    @State private var confirmingDiscard = false
    @ViewBuilder let content: Content

    var body: some View {
        NavigationStack {
            Form { content }
                .formStyle(.grouped)
                .scrollDismissesKeyboard(.interactively)
                .background(AppTheme().groupedCanvas.ignoresSafeArea())
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .alert(confirmation?.title ?? "", isPresented: Binding(
                    get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }
                ), presenting: confirmation) { prompt in
                    if let alternative = prompt.alternative {
                        Button(alternative.title) { saveAndClose(alternative.save) }
                    }
                    Button(prompt.confirm, role: prompt.destructive ? .destructive : nil) { saveAndClose(save) }
                    Button("继续编辑", role: .cancel) {}
                } message: { prompt in
                    Text(prompt.message)
                }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消", action: cancel)
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("保存") {
                            if let prompt = confirmBeforeSaving?() {
                                AppFeedback.warning()
                                confirmation = prompt
                            } else {
                                saveAndClose(save)
                            }
                        }
                        .fontWeight(.semibold)
                        .disabled(!valid)
                        .accessibilityIdentifier("save-editor")
                    }
                }
        }
        .alert("未能保存", isPresented: Binding(get: { savingFailure != nil }, set: { if !$0 { savingFailure = nil } })) {
            Button("继续编辑", role: .cancel) { savingFailure = nil }
        } message: {
            Text(savingFailure ?? "")
        }
        .confirmationDialog("放弃未保存的更改？", isPresented: $confirmingDiscard, titleVisibility: .visible) {
            Button("放弃更改", role: .destructive) { dismiss() }
            Button("继续编辑", role: .cancel) {}
        }
        .background(DraftDismissalGuard(isDirty: hasChanges, onAttempt: cancel).frame(width: 0, height: 0))
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }
    private func cancel() {
        if hasChanges { confirmingDiscard = true }
        else { dismiss() }
    }

    private func saveAndClose(_ action: () -> Bool) {
        guard valid else { return }
        if action() { dismiss() }
        else {
            savingFailure = model?.error ?? "内容已保留，请检查设置后重试。"
            model?.error = nil
        }
    }
}

extension String {
    var cleaned: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

private func dayBinding(_ key: Binding<String>) -> Binding<Date> {
    Binding(get: { SchoolCalendar.date(key.wrappedValue) ?? .now },
            set: { key.wrappedValue = SchoolCalendar.key($0) })
}

private func timeBinding(_ minutes: Binding<Int>) -> Binding<Date> {
    Binding(get: { SchoolCalendar.time(minutes.wrappedValue, on: .now) },
            set: { minutes.wrappedValue = SchoolCalendar.minutes($0) })
}

private struct RequiredField: View {
    let title: String
    @Binding var text: String
    let identifier: String
    var showHint = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField(title, text: $text, prompt: Text(showHint ? "\(title)（必填）" : title).foregroundStyle(.secondary))
                .accessibilityIdentifier(identifier)
                .accessibilityHint("必填")
            if showHint && text.cleaned.isEmpty {
                ValidationHint(text.isEmpty ? "请填写\(title)。" : "\(title)不能只包含空格。")
            }
        }
    }
}

struct ValidationHint: View {
    let message: String

    init(_ message: String) { self.message = message }

    var body: some View {
        Label {
            Text(message).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
        }
        .font(.footnote)
    }
}

private struct EditorSegmentedPicker<Option: Hashable>: View {
    let title: String
    let options: [Option]
    @Binding var selection: Option
    let label: (Option) -> String

    var body: some View {
        HStack {
            Text(title)
            Spacer(minLength: 8)
            Picker(title, selection: $selection) {
                ForEach(options, id: \.self) { option in
                    Text(label(option)).tag(option)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 180)
        }
    }
}

private struct PeriodFields: View {
    @Binding var first: Int
    @Binding var last: Int
    let periods: [Period]

    var body: some View {
        Picker("开始节次", selection: $first) {
            ForEach(periods) { period in
                Text("第 \(period.number) 节 · \(SchoolCalendar.clock(period.start))").tag(period.number)
            }
        }
        .onChange(of: first) { last = max(first, last) }
        Picker("结束节次", selection: $last) {
            ForEach(periods.filter { $0.number >= first }) { period in
                Text("第 \(period.number) 节 · \(SchoolCalendar.clock(period.end))").tag(period.number)
            }
        }
    }
}

struct CourseEditor: View {
    let model: AevumModel
    let term: Term
    let onCreated: (Course) -> Void
    @State private var draft: Course
    @State private var baseline: Course
    @State private var pickingAttachment = false
    @State private var attachmentError: String?
    @State private var readingAttachment = false

    init(model: AevumModel, course: Course, term: Term, onCreated: @escaping (Course) -> Void = { _ in }) {
        self.model = model
        self.term = term
        self.onCreated = onCreated
        var initial = course
        initial.firstWeek = min(max(1, initial.firstWeek), term.weeks)
        initial.lastWeek = min(max(initial.firstWeek, initial.lastWeek), term.weeks)
        initial.firstPeriod = min(max(1, initial.firstPeriod), term.periods.count)
        initial.lastPeriod = min(max(initial.firstPeriod, initial.lastPeriod), term.periods.count)
        if initial.tint == .graphite { initial.tint = .green; initial.automaticTint = true }
        if initial.automaticTint == nil && !model.data.courses.contains(where: { $0.id == course.id }) {
            initial.automaticTint = true
        }
        _draft = State(initialValue: initial)
        _baseline = State(initialValue: initial)
    }

    var body: some View {
        let existing = model.data.courses.contains { $0.id == draft.id }
        let invalidLink = draft.resourceURL.map { CourseResourceLink.url($0) == nil } ?? false
        let proposed = courseToSave
        let count = ScheduleEngine.occurrences(of: proposed, in: model.data).count
        let matchesWeek = (1...term.weeks).contains {
            proposed.pattern.includes($0, first: proposed.firstWeek, last: proposed.lastWeek, selection: proposed.selectedWeeks)
        }
        EditorFrame(model: model, title: existing ? "编辑课程" : "添加课程",
                    valid: !readingAttachment && !invalidLink && !draft.name.cleaned.isEmpty && matchesWeek && count > 0,
                    hasChanges: draft != baseline || readingAttachment,
                    confirmBeforeSaving: { model.courseConflicts(proposed).map(EditorConfirmation.conflict) },
                    save: {
                        let course = courseToSave
                        guard model.saveCourse(course) else { return false }
                        if !existing { onCreated(course) }
                        return true
                    }) {
            Section("课程信息") {
                RequiredField(title: "课程名称", text: $draft.name, identifier: "course-name")
                TextField("教室", text: $draft.room)
                TextField("教师", text: $draft.teacher)
            }
            Section("上课时间") {
                Picker("星期", selection: $draft.weekday) {
                    ForEach(1...7, id: \.self) { index in Text("周" + SchoolCalendar.weekdays[index - 1]).tag(index) }
                }
                PeriodFields(first: $draft.firstPeriod, last: $draft.lastPeriod, periods: term.periods)
                Picker("上课周次", selection: $draft.pattern) {
                    ForEach(WeekPattern.allCases) { pattern in Text(pattern.title).tag(pattern) }
                }
                if draft.pattern == .selected {
                    NumberChoices(values: Array(1...term.weeks), selection: $draft.selectedWeeks, label: "选择上课周次")
                } else {
                    Stepper("从第 \(draft.firstWeek) 周开始", value: $draft.firstWeek, in: 1...term.weeks)
                        .onChange(of: draft.firstWeek) { draft.lastWeek = max(draft.firstWeek, draft.lastWeek) }
                    Stepper("到第 \(draft.lastWeek) 周结束", value: $draft.lastWeek, in: draft.firstWeek...term.weeks)
                }
                if !matchesWeek {
                    ValidationHint(draft.pattern == .selected ? "请至少选择一个上课周次。" : "范围内没有\(draft.pattern.title)课次，请调整起止周或上课周次。")
                } else if count == 0 {
                    ValidationHint("当前安排没有有效课次，请检查上课日期、停课或已移除的课次。")
                } else {
                    LabeledContent("实际课次", value: "\(count) 次")
                }
            }
            Section("提醒") {
                Picker("课前提醒", selection: $draft.reminder) {
                    Text("关闭").tag(Int?.none)
                    ForEach([0, 5, 10, 15, 30, 45, 60, 120], id: \.self) { minutes in
                        Text(minutes == 0 ? "上课时" : "提前 \(minutes) 分钟").tag(Optional(minutes))
                    }
                }
            }
            Section {
                Toggle("小组件重点显示", isOn: Binding(
                    get: { draft.widgetFeatured == true },
                    set: { draft.widgetFeatured = $0 ? true : nil }
                ))
            } footer: {
                Text("在课名旁显示星标。小组件空间不足时，同等情况下优先显示。")
            }
            Section("资料与外观") {
                TextField("课程资料链接", text: Binding(get: { draft.resourceURL ?? "" },
                                                     set: { draft.resourceURL = $0.cleaned.isEmpty ? nil : $0.cleaned }))
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                if invalidLink {
                    ValidationHint("请输入有效的网址，例如 https://example.com。")
                }
                Button(readingAttachment ? "正在读取附件…" : "添加本地讲义", systemImage: "paperclip") {
                    pickingAttachment = true
                }
                .disabled(readingAttachment)
                if let attachment = draft.attachment {
                    LabeledContent("当前附件", value: attachment.filename)
                    Button("移除附件", role: .destructive) { draft.attachment = nil }
                }
                if let attachmentError { ValidationHint(attachmentError) }
                TextField("备注", text: $draft.note, axis: .vertical).lineLimit(2...5)
                TintPicker(title: "课程颜色", selection: Binding(
                    get: { draft.tint }, set: { if let color = $0 { draft.tint = color } }
                ), automatic: $draft.automaticTint)
            }
        }
        .sheet(isPresented: $pickingAttachment) {
            LocalDocumentPicker { url in
                pickingAttachment = false
                if let url { importAttachment(url) }
            }
            .ignoresSafeArea()
        }
    }

    private func importAttachment(_ url: URL) {
        readingAttachment = true
        attachmentError = nil
        Task {
            defer { readingAttachment = false }
            do {
                draft.attachment = try await Task.detached(priority: .userInitiated) {
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    let handle = try FileHandle(forReadingFrom: url)
                    defer { try? handle.close() }
                    let data = try handle.read(upToCount: CourseAttachment.maximumBytes + 1) ?? Data()
                    guard !data.isEmpty else { throw ScheduleIssue.message("讲义文件为空，请选择其他文件。") }
                    guard data.count <= CourseAttachment.maximumBytes else {
                        throw ScheduleIssue.message("请选择不超过 2 MB 的讲义。更大的文件可填写资料链接。")
                    }
                    return CourseAttachment(filename: url.lastPathComponent, data: data)
                }.value
            } catch { attachmentError = error.localizedDescription }
        }
    }

    private var courseToSave: Course {
        var course = draft
        course.name = course.name.cleaned
        course.room = course.room.cleaned
        course.teacher = course.teacher.cleaned
        course.resourceURL = CourseResourceLink.url(course.resourceURL ?? "")?.absoluteString
        if course.pattern == .selected {
            course.selectedWeeks = course.selectedWeeks.filter { (1...term.weeks).contains($0) }
            course.firstWeek = 1
            course.lastWeek = term.weeks
        } else {
            course.selectedWeeks = course.selectedWeeks.filter { (course.firstWeek...course.lastWeek).contains($0) }
        }
        return course
    }
}

private struct TintPicker: View {
    let title: String
    @Binding var selection: CourseTint?
    @Binding var automatic: Bool?
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            DisclosureGroup(isExpanded: $expanded) {
                Button {
                    automatic = true
                } label: {
                    Label("自动配色", systemImage: automatic == true ? "checkmark.circle.fill" : "paintpalette")
                        .font(.subheadline).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(automatic == true ? .isSelected : [])
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 44), spacing: 5)], spacing: 8) {
                    ForEach(CourseTint.selectable) { swatch($0) }
                }
            } label: {
                LabeledContent(title, value: automatic == true ? "自动配色" : (selection?.title ?? "自动配色"))
            }
        }
        .padding(.vertical, 4)
    }

    private func swatch(_ color: CourseTint) -> some View {
        let selected = automatic != true && (selection ?? .blue) == color
        return Button {
            selection = color
            automatic = false
        } label: {
            Circle()
                .fill(color.band)
                .frame(width: 31, height: 31)
                .overlay {
                    if selected {
                        Image(systemName: "checkmark").font(.caption.weight(.semibold)).foregroundStyle(.black)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(color.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct NumberChoices: View {
    let values: [Int]
    @Binding var selection: Set<Int>
    let label: String
    var weekday = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 44), spacing: 6)], spacing: 6) {
                ForEach(values, id: \.self) { value in
                    let selected = selection.contains(value)
                    Button {
                        if selection.remove(value) == nil { selection.insert(value) }
                    } label: {
                        Text(weekday ? SchoolCalendar.weekdays[value - 1] : "\(value)")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .foregroundStyle(selected ? Color(uiColor: .systemBackground) : .primary)
                            .background(selected ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary),
                                        in: RoundedRectangle(cornerRadius: 9))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(weekday ? "周" + SchoolCalendar.weekdays[value - 1] : "第 \(value) 周")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
        .padding(.vertical, 5)
    }
}

struct TaskEditor: View {
    let model: AevumModel
    let onCreated: (StudentTask) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var draft: StudentTask
    @State private var baseline: StudentTask
    @State private var exam: ExamDraft?
    @State private var originalExam: ExamDraft?

    private struct ExamDraft: Equatable {
        var day: String
        var start: Int
        var end: Int?
        var room: String
        var notify: Bool

        init(_ task: StudentTask, in data: AevumData) {
            let deadline = task.courseLink.flatMap { ScheduleEngine.linkedDeadline($0, in: data) }
            day = deadline.map(SchoolCalendar.key) ?? task.due
            start = deadline.map(SchoolCalendar.minutes) ?? task.time ?? 540
            end = task.examEnd.map(SchoolCalendar.minutes)
            room = task.examRoom ?? ""
            notify = task.notify
        }

        var valid: Bool { end.map { $0 > start } ?? true }

        func apply(to task: inout StudentTask) {
            task.isExam = true
            task.due = day
            task.time = start
            task.examEnd = end.flatMap { minute in SchoolCalendar.date(day).map { SchoolCalendar.time(minute, on: $0) } }
            task.examRoom = room.cleaned.isEmpty ? nil : room.cleaned
            task.notify = notify
            task.repeatRule = .none
            task.weekdays = []
            task.automaticCarry = false
            task.important = true
            task.courseLink?.originalDay = nil
            task.courseLink?.extraID = nil
        }
    }

    init(model: AevumModel, task: StudentTask, onCreated: @escaping (StudentTask) -> Void = { _ in }) {
        self.model = model
        self.onCreated = onCreated
        var initial = task
        if initial.tint == .graphite || initial.tint == nil { initial.tint = nil; initial.automaticTint = true }
        if initial.automaticTint == nil && !model.data.tasks.contains(where: { $0.id == task.id }) {
            initial.automaticTint = true
        }
        _draft = State(initialValue: initial)
        _baseline = State(initialValue: initial)
        let settings = task.isExam == true ? ExamDraft(initial, in: model.data) : nil
        _exam = State(initialValue: settings)
        _originalExam = State(initialValue: settings)
    }

    private var existing: Bool { model.data.tasks.contains { $0.id == draft.id } }
    private var createSeparateExam: Bool { existing && baseline.repeatRule != .none && exam != nil }
    private var converting: Bool { existing && baseline.isExam != true && exam != nil }
    private var scope: String {
        if createSeparateExam { return "将新增一场独立考试。原整组重复待办和完成记录都会保留。" }
        if converting { return "保存后，这条待办将转为一次性考试，停止自动顺延和跟随课程截止时间。保存前可切回待办，恢复原设置。" }
        if existing && baseline.repeatRule != .none { return "正在编辑整组重复待办，修改将应用到整组。" }
        return "考试只安排一次，使用固定的考试时间。"
    }

    var body: some View {
        let isExam = exam != nil
        let validSchedule = exam?.valid ?? (draft.repeatRule != .weekly || !draft.weekdays.isEmpty)
        EditorFrame(model: model, title: isExam ? (existing && !createSeparateExam ? "编辑考试" : "添加考试") : (existing ? "编辑待办" : "添加待办"),
                    valid: !draft.title.cleaned.isEmpty && validSchedule,
                    hasChanges: draft != baseline || exam != originalExam,
                    confirmBeforeSaving: {
                        guard converting || createSeparateExam else { return nil }
                        return EditorConfirmation(title: createSeparateExam ? "新增独立考试？" : "将这条待办转为考试？",
                                                  message: scope, confirm: createSeparateExam ? "新增考试" : "转为考试")
                    },
                    save: { save(notifyCreation: !existing || createSeparateExam) }) {
            Section {
                RequiredField(title: isExam ? "考试科目" : "待办标题", text: $draft.title, identifier: "task-title")
                if baseline.isExam != true {
                    Toggle("考试倒计时", isOn: Binding(get: { isExam }, set: { enabled in
                        exam = enabled ? ExamDraft(draft, in: model.data) : nil
                    }))
                }
                if !isExam {
                    Toggle("重要截止", isOn: Binding(get: { draft.important == true }, set: { draft.important = $0 }))
                }
            } header: {
                Text(isExam ? "考试信息" : "待办信息")
            } footer: {
                if isExam || (existing && baseline.repeatRule != .none) { Text(scope) }
            }
            if let exam = Binding($exam) {
                examFields(exam)
            } else {
                linkedCourse
                if draft.courseLink?.originalDay == nil { fixedDeadline }
            }
            Section(isExam ? "备考安排" : "子任务") {
                TextField(isExam ? "考试备注" : "备注", text: $draft.note, axis: .vertical).lineLimit(2...5)
                ForEach($draft.subtasks) { $step in
                    TextField(isExam ? "备考事项" : "子任务名称", text: $step.title)
                }
                .onDelete { draft.subtasks.remove(atOffsets: $0) }
                Button(isExam ? "添加备考事项" : "添加子任务", systemImage: "plus") { draft.subtasks.append(ChecklistItem()) }
            }
            Section {
                if !isExam {
                    EditorSegmentedPicker(title: "优先级", options: TaskPriority.allCases, selection: $draft.priority, label: \.title)
                }
                TintPicker(title: isExam ? "考试颜色" : "待办颜色", selection: $draft.tint, automatic: $draft.automaticTint)
            }
        }
    }

    private func examFields(_ values: Binding<ExamDraft>) -> some View {
        Section("考试时间与地点") {
            DatePicker("考试日期", selection: dayBinding(values.day), displayedComponents: .date)
            DatePicker("开始时间", selection: timeBinding(values.start), displayedComponents: .hourAndMinute)
            Toggle("设置结束时间", isOn: Binding(
                get: { values.wrappedValue.end != nil },
                set: { values.wrappedValue.end = $0 ? min(1439, values.wrappedValue.start + 120) : nil }
            ))
            if let end = Binding(values.end) {
                DatePicker("结束时间", selection: timeBinding(end), displayedComponents: .hourAndMinute)
                if !values.wrappedValue.valid { ValidationHint("结束时间须晚于当天的开始时间。") }
            }
            TextField("考试地点（选填）", text: values.room).accessibilityIdentifier("exam-room")
            if let id = draft.courseLink?.courseID, let course = model.data.courses.first(where: { $0.id == id }) {
                LabeledContent("关联课程", value: course.name)
            }
            Toggle("开考时提醒", isOn: values.notify)
        }
    }

    @ViewBuilder private var linkedCourse: some View {
        if let link = draft.courseLink {
            let course = model.data.courses.first { $0.id == link.courseID }
            let next = course.flatMap { ScheduleEngine.nextCourse($0, in: model.data) }
            Section {
                LabeledContent("关联课程", value: course?.name ?? "课程不可用")
                Toggle("下次上课前截止", isOn: Binding(
                    get: { draft.courseLink?.originalDay != nil },
                    set: { follow in
                        withAnimation(reduceMotion ? nil : .smooth(duration: 0.27)) {
                            changeFollowing(follow, next: next)
                        }
                    }
                ))
                .tint(AppTheme().accent)
                .disabled(next == nil && link.originalDay == nil)
                if link.originalDay != nil {
                    Picker("提前时间", selection: Binding(
                        get: { draft.courseLink?.leadMinutes ?? 15 },
                        set: { draft.courseLink?.leadMinutes = $0 }
                    )) {
                        Text("5 分钟").tag(5)
                        Text("15 分钟").tag(15)
                        Text("30 分钟").tag(30)
                        Text("1 小时").tag(60)
                        Text("1 天").tag(1440)
                    }
                    LabeledContent("预计截止", value: ScheduleEngine.linkedDeadline(link, in: model.data)?
                        .chinese("M月d日 HH:mm") ?? "暂无后续课次")
                    Toggle("到期提醒", isOn: $draft.notify).tint(AppTheme().accent)
                }
            } footer: {
                if link.originalDay != nil {
                    Text("调课后自动重算截止时间。停课时顺延到这门课的下一次安排。")
                }
            }
        }
    }

    private var fixedDeadline: some View {
        Section("截止日期") {
            DatePicker("日期", selection: dayBinding($draft.due), displayedComponents: .date)
            Toggle("指定时间", isOn: Binding(
                get: { draft.time != nil },
                set: { enabled in draft.time = enabled ? 1080 : nil; if !enabled { draft.notify = false } }
            ))
            .tint(AppTheme().accent)
            if draft.time != nil {
                DatePicker("时间", selection: timeBinding(Binding(
                    get: { draft.time ?? 1080 }, set: { draft.time = $0 }
                )), displayedComponents: .hourAndMinute)
                Toggle("到期提醒", isOn: $draft.notify).tint(AppTheme().accent)
            }
            Picker("重复", selection: $draft.repeatRule) {
                ForEach(TaskRepeat.allCases) { rule in Text(rule.title).tag(rule) }
            }
            .onChange(of: draft.repeatRule) {
                if draft.repeatRule == .weekly && draft.weekdays.isEmpty {
                    draft.weekdays = [SchoolCalendar.weekday(SchoolCalendar.date(draft.due) ?? .now)]
                }
            }
            if draft.repeatRule == .weekly {
                NumberChoices(values: Array(1...7), selection: $draft.weekdays, label: "重复日期", weekday: true)
                if draft.weekdays.isEmpty { ValidationHint("请至少选择一个重复日期。") }
            }
            if draft.repeatRule == .interval {
                Stepper("每隔 \(draft.interval) 天", value: $draft.interval, in: 1...365)
            }
            Toggle("未完成自动顺延", isOn: $draft.automaticCarry).tint(AppTheme().accent)
        }
    }

    private func changeFollowing(_ follow: Bool, next: CourseOccurrence?) {
        guard let current = draft.courseLink else { return }
        if follow, let next {
            draft.courseLink = ScheduleEngine.link(next)
            draft.courseLink?.leadMinutes = current.leadMinutes
            draft.repeatRule = .none
            draft.automaticCarry = false
        } else if !follow {
            if let deadline = ScheduleEngine.linkedDeadline(current, in: model.data) {
                draft.due = SchoolCalendar.key(deadline)
                draft.time = SchoolCalendar.minutes(deadline)
            }
            draft.courseLink?.originalDay = nil
            draft.courseLink?.extraID = nil
            if draft.time == nil { draft.notify = false }
        }
    }

    private func save(notifyCreation: Bool) -> Bool {
        var task = draft
        if let exam {
            guard exam.valid else { return false }
            if createSeparateExam { task.id = UUID() }
            exam.apply(to: &task)
        }
        task.title = task.title.cleaned
        task.subtasks = task.subtasks.compactMap {
            let title = $0.title.cleaned
            return title.isEmpty ? nil : ChecklistItem(id: $0.id, title: title)
        }
        guard model.saveTask(task) else { return false }
        if notifyCreation { onCreated(task) }
        return true
    }
}

struct PeriodPresetButton: View {
    @Binding var periods: [Period]
    var requiredCount = 1
    @State private var preview = false

    static func problem(_ period: Period, in periods: [Period]) -> String? {
        if period.start >= period.end { return "第 \(period.number) 节的下课时间须晚于上课时间。" }
        if let previous = periods.first(where: { $0.number == period.number - 1 }), previous.end > period.start {
            return "第 \(period.number) 节须在第 \(previous.number) 节下课后开始。"
        }
        return nil
    }

    private func range(_ period: Period?) -> String {
        guard let period else { return "无" }
        return SchoolCalendar.clock(period.start) + "–" + SchoolCalendar.clock(period.end)
    }

    var body: some View {
        Button {
            preview = true
        } label: {
            LabeledContent("山东中医药大学预设", value: periods == Period.standard ? "已应用" : "预览")
        }
        .disabled(periods == Period.standard)
        .sheet(isPresented: $preview) {
            NavigationStack {
                List {
                    Section {
                        ForEach(1...max(periods.count, Period.standard.count), id: \.self) { number in
                            let old = periods.first { $0.number == number }
                            let new = Period.standard.first { $0.number == number }
                            if old != new {
                                LabeledContent("第 \(number) 节", value: "\(range(old)) → \(range(new))")
                                    .monospacedDigit()
                            }
                        }
                    } header: {
                        Text("当前 \(periods.count) 节 → 预设 \(Period.standard.count) 节")
                    } footer: {
                        Text("只列出有变化的节次。应用后会替换当前草稿中的时间，保存学期后才会生效。")
                    }
                    if requiredCount > Period.standard.count {
                        ValidationHint("已有安排使用第 \(requiredCount) 节，请先调整相应的课程或调课。")
                    }
                }
                .navigationTitle("预览节次变化")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { preview = false } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("应用预设") { periods = Period.standard; preview = false }
                            .disabled(requiredCount > Period.standard.count)
                    }
                }
            }
        }
    }
}

private struct TermReduction {
    struct Impact: Identifiable {
        let course: Course
        let before: Int
        let after: Int
        var id: UUID { course.id }
    }

    let impacts: [Impact]
    let summary: String
    var blocked: Bool { impacts.contains { $0.after == 0 } }

    init(courses: [Course], old: Term, new: Term) {
        impacts = courses.compactMap { course in
            let weeks = (1...old.weeks).filter {
                course.pattern.includes($0, first: course.firstWeek, last: course.lastWeek, selection: course.selectedWeeks)
            }
            let remaining = weeks.filter { $0 <= new.weeks }.count
            guard weeks.count != remaining || remaining == 0 else { return nil }
            return Impact(course: course, before: weeks.count, after: remaining)
        }
        let lost = impacts.reduce(0) { $0 + $1.before - $1.after }
        summary = "学期将从 \(old.weeks) 周缩短至 \(new.weeks) 周，\(impacts.count) 门课合计减少 \(lost) 个常规上课周次。"
    }
}

struct TermEditor: View {
    let model: AevumModel
    let selectAfterSave: Bool
    @State private var draft: Term
    @State private var baseline: Term

    init(model: AevumModel, term: Term, selectAfterSave: Bool) {
        self.model = model
        self.selectAfterSave = selectAfterSave
        _draft = State(initialValue: term)
        _baseline = State(initialValue: term)
    }

    var body: some View {
        let validTimes = draft.periods.allSatisfy { $0.start < $0.end } &&
            zip(draft.periods, draft.periods.dropFirst()).allSatisfy { $0.end <= $1.start }
        let courses = model.data.courses.filter { $0.termID == draft.id }
        let ids = Set(courses.map(\.id))
        let lastChange = model.data.changes.filter { ids.contains($0.courseID) }.map(\.lastPeriod).max() ?? 1
        let requiredCount = max(lastChange, courses.map(\.lastPeriod).max() ?? 1)
        let reduction = draft.weeks < baseline.weeks && !selectAfterSave ?
            TermReduction(courses: courses, old: baseline, new: draft) : nil
        EditorFrame(model: model, title: selectAfterSave ? "新建学期" : "编辑学期",
                    valid: !draft.name.cleaned.isEmpty && validTimes && requiredCount <= draft.periods.count && reduction?.blocked != true,
                    hasChanges: draft != baseline, confirmBeforeSaving: {
                        guard let reduction else { return nil }
                        let note = courses.isEmpty ? "" : "保存前将自动创建还原点。"
                        return EditorConfirmation(title: "确认缩短学期？", message: reduction.summary + note,
                                                  confirm: "缩短并保存", destructive: true)
                    }, save: save) {
            Section {
                RequiredField(title: "学期名称", text: $draft.name, identifier: "term-name", showHint: true)
                DatePicker("第一周起始日期", selection: dayBinding($draft.start), displayedComponents: .date)
                Stepper("教学周数 · \(draft.weeks) 周", value: $draft.weeks, in: 1...52)
            } footer: {
                Text("第一周从所选日期所在周的周一开始。")
            }
            if let reduction {
                Section("缩短学期的影响") {
                    Text(reduction.summary)
                    ForEach(reduction.impacts) { item in
                        LabeledContent(item.course.name, value: "\(item.before) 周 → \(item.after) 周")
                        if item.after == 0 {
                            ValidationHint("「\(item.course.name)」将没有有效周次。请延长学期或先调整课程。")
                        }
                    }
                }
            }
            Section {
                PeriodPresetButton(periods: $draft.periods, requiredCount: requiredCount)
                ForEach($draft.periods) { $period in
                    DisclosureGroup("第 \(period.number) 节 · \(SchoolCalendar.clock(period.start))–\(SchoolCalendar.clock(period.end))") {
                        DatePicker("上课", selection: timeBinding($period.start), displayedComponents: .hourAndMinute)
                        DatePicker("下课", selection: timeBinding($period.end), displayedComponents: .hourAndMinute)
                    }
                    if let problem = PeriodPresetButton.problem(period, in: draft.periods) { ValidationHint(problem) }
                }
                Button("添加节次", systemImage: "plus") {
                    guard let previous = draft.periods.last else { return }
                    let start = min(1438, previous.end + 10)
                    draft.periods.append(Period(number: previous.number + 1, start: start, end: min(1439, start + 45)))
                }
                .disabled(draft.periods.count >= 24 || (draft.periods.last?.end ?? 0) >= 1438)
                Button("移除最后一节", role: .destructive) {
                    if draft.periods.count > 1 { draft.periods.removeLast() }
                }
                .disabled(draft.periods.count <= requiredCount)
                if draft.periods.count <= requiredCount && requiredCount > 1 {
                    ValidationHint("已有课程或调课使用第 \(requiredCount) 节，请先调整相应的安排。")
                }
            } header: {
                Text("上下课时间")

            }
        }
    }

    private func save() -> Bool {
        var term = draft
        term.name = term.name.cleaned
        term.start = SchoolCalendar.key(SchoolCalendar.monday(term.startDate))
        return model.saveTerm(term, select: selectAfterSave)
    }
}

struct CourseChangeEditor: View {
    @Environment(\.dismiss) private var dismiss
    let model: AevumModel
    let course: Course
    let term: Term
    let initial: CourseChange?
    @State private var draft: CourseChange
    @State private var baseline: CourseChange

    init(model: AevumModel, course: Course, day: String, initial: CourseChange?, term: Term) {
        self.model = model
        self.course = course
        self.term = term
        self.initial = initial
        let date = SchoolCalendar.date(day) ?? .now
        let occurrence = ScheduleEngine.occurrences(of: course, in: model.data).first { $0.date == date }
        let original = Self.isScheduled(course, term: term, day: day, data: model.data)
        let starting = initial ?? CourseChange(courseID: course.id, kind: original ? .move : .extra,
                                                             original: day, destination: day,
                                                             firstPeriod: occurrence?.first.number ?? course.firstPeriod,
                                                             lastPeriod: occurrence?.last.number ?? course.lastPeriod,
                                                             room: occurrence?.room ?? course.room)
        _draft = State(initialValue: starting)
        _baseline = State(initialValue: starting)
    }

    private var validOriginal: Bool { Self.isScheduled(course, term: term, day: draft.original, data: model.data) }

    private static func isScheduled(_ course: Course, term: Term, day: String, data: AevumData) -> Bool {
        if course.removedOccurrences?.contains(course.id.uuidString + "/" + day) == true { return false }
        if let source = term.dayOverrides?[day] {
            guard let sourceDate = SchoolCalendar.date(source) else { return false }
            return ScheduleEngine.occurrences(of: course, in: data).contains { $0.date == sourceDate }
        }
        guard let date = SchoolCalendar.date(day), let week = term.week(on: date) else { return false }
        return SchoolCalendar.weekday(date) == course.weekday &&
            course.pattern.includes(week, first: course.firstWeek, last: course.lastWeek, selection: course.selectedWeeks)
    }

    var body: some View {
        EditorFrame(model: model, title: "课程变更", valid: draft.kind == .extra || validOriginal, hasChanges: draft != baseline,
                    confirmBeforeSaving: { model.changeConflicts(draft).map(EditorConfirmation.conflict) },
                    save: { model.saveChange(draft) }) {
            Section {
                LabeledContent("课程", value: course.name)
                EditorSegmentedPicker(title: "变更类型", options: CourseChangeKind.allCases, selection: $draft.kind, label: \.title)
                if draft.kind != .extra {
                    DatePicker("原上课日期", selection: dayBinding($draft.original), displayedComponents: .date)
                }
            } footer: {
                if draft.kind != .extra && !validOriginal { Text("请选择这门课原本会上课的日期。") }
            }
            if draft.kind != .cancel {
                Section(draft.kind == .extra ? "补课安排" : "调整后安排") {
                    DatePicker("上课日期", selection: dayBinding($draft.destination), displayedComponents: .date)
                    PeriodFields(first: $draft.firstPeriod, last: $draft.lastPeriod, periods: term.periods)
                    TextField("教室", text: $draft.room)
                }
            }
            if let initial {
                Section {
                    Button("撤销这条变更", role: .destructive) {
                        if model.update({ $0.changes.removeAll { $0.id == initial.id } }) { dismiss() }
                    }
                }
            }
        }
    }
}

enum CourseResourceLink {
    static func url(_ value: String) -> URL? {
        let address = value.cleaned
        guard !address.isEmpty, address.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { return nil }
        let candidate = address.contains("://") ? address : "https://" + address
        guard let parts = URLComponents(string: candidate),
              ["http", "https"].contains(parts.scheme?.lowercased() ?? ""),
              let host = parts.host, host.contains("."), !host.hasPrefix("."), !host.hasSuffix("."),
              parts.user == nil, parts.password == nil else { return nil }
        return parts.url
    }
}

private struct DraftDismissalGuard: UIViewControllerRepresentable {
    let isDirty: Bool
    let onAttempt: () -> Void

    func makeUIViewController(context: Context) -> GuardController { GuardController() }

    func updateUIViewController(_ controller: GuardController, context: Context) {
        controller.isDirty = isDirty
        controller.onAttempt = onAttempt
        controller.installWhenPresented()
    }

    final class GuardController: UIViewController, UIAdaptivePresentationControllerDelegate {
        var isDirty = false
        var onAttempt: (() -> Void)?
        private weak var installedOn: UIPresentationController?
        private weak var previousDelegate: (any UIAdaptivePresentationControllerDelegate)?

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            installWhenPresented()
        }

        func installWhenPresented() {
            guard viewIfLoaded?.window != nil else { return }
            var ancestor = parent
            while let current = ancestor {
                if let presentation = current.presentationController,
                   current.presentingViewController != nil, presentation.presentedViewController === current {
                    if installedOn !== presentation || presentation.delegate !== self {
                        previousDelegate = presentation.delegate
                        installedOn = presentation
                        presentation.delegate = self
                    }
                    return
                }
                ancestor = current.parent
            }
        }

        func presentationControllerShouldDismiss(_ presentationController: UIPresentationController) -> Bool {
            !isDirty && (previousDelegate?.presentationControllerShouldDismiss?(presentationController) ?? true)
        }

        func presentationControllerDidAttemptToDismiss(_ presentationController: UIPresentationController) {
            if isDirty { onAttempt?() }
            else { previousDelegate?.presentationControllerDidAttemptToDismiss?(presentationController) }
        }

        func presentationControllerWillDismiss(_ presentationController: UIPresentationController) {
            previousDelegate?.presentationControllerWillDismiss?(presentationController)
        }

        func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
            previousDelegate?.presentationControllerDidDismiss?(presentationController)
        }
    }
}
