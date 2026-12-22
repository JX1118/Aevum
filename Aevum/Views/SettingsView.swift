import SwiftUI
import ActivityKit
import UserNotifications
import UniformTypeIdentifiers

enum SettingsDestination: Hashable {
    case schedule, tasks, appearance, widgets, data, support, updates, assistant, exams, privacy, about
    case terms, courses, allTasks, trash, backup, diagnostics
    case overrides(UUID), term(UUID), course(UUID)
}

private extension View {
    func settingsPage(_ title: String) -> some View {
        self
            .formStyle(.grouped)
            .listStyle(.insetGrouped)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.large)
    }
}

struct SettingsView: View {
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(AppAppearance.key) private var appearance = AppAppearance.light
    @AppStorage("aevum.haptics") private var haptics = true
    @Binding var path: [SettingsDestination]
    let model: AevumModel
    let editTerm: (Term, Bool) -> Void
    let editCourse: (Course) -> Void
    let editTask: (StudentTask) -> Void
    let editChange: (Course, String, CourseChange?) -> Void
    let importPDF: () -> Void
    let assistantRoute: (String, Date?) -> Void
    let showGuide: () -> Void

    @State private var pendingDeletion: DeletedItem?
    @State private var pendingTerm: Term?

    var body: some View {
        NavigationStack(path: $path) {
            Form {
                Section("日程") {
                    link("课表与学期", icon: "calendar", to: .schedule)
                    link("待办与提醒", icon: "checkmark.circle", to: .tasks)
                    link("考试倒计时", icon: "calendar.badge.clock", to: .exams)
                }
                Section("显示") {
                    link("外观", icon: "circle.lefthalf.filled", to: .appearance)
                    link("小组件", icon: "square.on.square", to: .widgets)
                }
                Section("工具与数据") {
                    link("数据管理", icon: "tray", to: .data)
                    link("智能助手", icon: "sparkles", to: .assistant)
                }
                Section {
                    link("开源项目", icon: "heart", to: .support)
                    link("检查更新", icon: "arrow.triangle.2.circlepath", to: .updates)
                    link("隐私政策", icon: "hand.raised", to: .privacy)
                    link("关于 Aevum", icon: "info.circle", to: .about)
                }
            }
            .settingsPage("设置")
            .background { SettingsTabBarTransition(hidden: false).accessibilityHidden(true) }
            .navigationDestination(for: SettingsDestination.self) { item in
                destination(item)
                    .background { SettingsTabBarTransition(hidden: true).accessibilityHidden(true) }
            }
        }
    }

    @ViewBuilder
    private func destination(_ destination: SettingsDestination) -> some View {
        switch destination {
        case .schedule: schedule
        case .tasks: tasks
        case .appearance: appearanceOptions
        case .widgets: widgets
        case .data: dataOptions
        case .support: SupportView()
        case .privacy: PrivacyPolicyView()
        case .about: AboutAevumView(showGuide: showGuide)
        case .exams: ExamCountdownView(model: model, edit: editTask)
        case .updates: UpdateView()
        case .assistant:
                StudyAssistant(model: model, navigate: { path.append($0) }, route: assistantRoute)
        case .terms: termList
        case .courses: CourseGroups(data: model.data)
        case .allTasks: taskList
        case .trash: trashList
        case .backup: BackupView(model: model)
        case .diagnostics: diagnostics
        case .overrides(let id): DayOverridesView(model: model, termID: id)
        case .term(let id):
            if let term = model.data.terms.first(where: { $0.id == id }) { termDetails(term) }
        case .course(let id):
            if let course = model.data.courses.first(where: { $0.id == id }) { courseDetails(course) }
        }
    }

    private func link(_ title: String, icon: String, to destination: SettingsDestination) -> some View {
        NavigationLink(value: destination) { Label(title, systemImage: icon) }
    }

    private var schedule: some View {
        Form {
            Section("学期") {
                Picker("当前学期", selection: Binding(
                    get: { model.data.activeTerm?.id },
                    set: { id in _ = model.update { $0.settings.activeTermID = id } }
                )) {
                    ForEach(model.data.terms.filter { $0.archived != true }) { term in
                        Text(term.name).tag(Optional(term.id))
                    }
                }
                if let term = model.data.activeTerm {
                    Button("编辑当前学期与节次", systemImage: "clock") { editTerm(term, false) }
                    link("节假日与补班", icon: "calendar.badge.clock", to: .overrides(term.id))
                }
                link("管理学期", icon: "archivebox", to: .terms)
            }
            Section("课表") {
                link("管理当前学期课程", icon: "book.closed", to: .courses)
                Button("导入课表", systemImage: "doc.badge.plus", action: importPDF)
            }
        }
        .settingsPage("课表与学期")
    }

    private var tasks: some View {
        Form {
            Section("待办") {
                link("管理全部待办", icon: "checklist", to: .allTasks)
                Toggle("显示已完成待办", isOn: Binding(
                    get: { model.data.settings.showCompleted },
                    set: { value in _ = model.update { $0.settings.showCompleted = value } }
                ))
            }
            Section("通知") {
                if let warning = model.reminderWarning {
                    Label(warning, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.secondary)
                }
                if model.notificationStatus == .denied || model.notificationStatus == .notDetermined {
                    Button(notificationLabel, systemImage: "bell") {
                        if model.notificationStatus == .denied,
                           let url = URL(string: UIApplication.openSettingsURLString) {
                            openURL(url)
                        } else {
                            model.authorizeNotifications()
                        }
                    }
                } else {
                    LabeledContent("通知权限", value: notificationLabel)
                }
                LabeledContent("下一条已安排的提醒", value: model.nextReminder?.chinese("M月d日 HH:mm") ?? "无")
                Button("发送测试通知", systemImage: "bell.badge") { model.testNotification() }
                if let time = model.lastTestNotification {
                    LabeledContent("测试已安排", value: time.chinese("HH:mm:ss") + " · 约 5 秒后")
                }
            }
        }
        .settingsPage("待办与提醒")
    }

    private var appearanceOptions: some View {
        Form {
            Section("App") {
                Toggle("操作触感", isOn: $haptics)
                Picker("显示模式", selection: $appearance) {
                    ForEach(AppAppearance.allCases, id: \.self) { Text($0.title).tag($0) }
                }
            }
            Section("周课表") {
                Picker("字号", selection: Binding(
                    get: { model.data.settings.readableWeek == true },
                    set: { value in _ = model.update { $0.settings.readableWeek = value } }
                )) {
                    Text("紧凑").tag(false)
                    Text("易读").tag(true)
                }
                Toggle("显示非本周课程", isOn: Binding(
                    get: { model.data.settings.showOtherWeeks == true },
                    set: { value in _ = model.update { $0.settings.showOtherWeeks = value } }
                ))
            }
        }
        .settingsPage("外观")
    }

    private var widgets: some View {
        Form {
            Section {
                Picker("外观", selection: Binding(
                    get: { model.data.settings.widgetAppearance ?? .light },
                    set: { value in _ = model.update { $0.settings.widgetAppearance = value } }
                )) {
                    ForEach(ThemeStyle.allCases) { Text($0.title).tag($0) }
                }
                Toggle("锁屏隐藏课程与待办名称", isOn: Binding(
                    get: { model.data.settings.privateLockScreen == true },
                    set: { value in _ = model.update { $0.settings.privateLockScreen = value } }
                ))
            } header: { Text("显示") } footer: {
                Text("开启隐藏后，将结束当前显示课程信息的实时活动。通知预览请在 iOS 设置中单独管理。")
            }
            Section("刷新与排查") {
                if let issue = WidgetSharing.current.issue {
                    Label(issue.rawValue, systemImage: "exclamationmark.triangle")
                    Text(issue.help).font(.footnote).foregroundStyle(.secondary)
                }
                Button(action: model.refreshWidget) {
                    Label {
                        Text(model.isRefreshingWidget ? "正在刷新小组件…" : "刷新小组件")
                    } icon: {
                        Image(systemName: "arrow.clockwise")
                            .symbolEffect(.rotate, options: .repeating, isActive: model.isRefreshingWidget && !reduceMotion)
                    }
                }
                .disabled(model.isRefreshingWidget)
                link("小组件状态与诊断", icon: "waveform.path", to: .diagnostics)
            }
        }
        .settingsPage("小组件")
    }

    private var dataOptions: some View {
        Form {
            Section {
                link("备份与恢复", icon: "externaldrive", to: .backup)
                NavigationLink(value: SettingsDestination.trash) {
                    LabeledContent {
                        if !model.data.trash.isEmpty { Text(model.data.trash.count.formatted()) }
                    } label: {
                        Label("最近删除", systemImage: "trash")
                    }
                }
            }
        }
        .settingsPage("数据管理")
    }

    private var liveStatus: String {
        guard WidgetSharing.current.extensionAvailable else { return "扩展不可用" }
        guard Bundle.main.infoDictionary?["NSSupportsLiveActivities"] as? Bool == true else { return "安装包缺少配置" }
        return ActivityAuthorizationInfo().areActivitiesEnabled ? "已允许" : "系统未允许"
    }

    private var diagnostics: some View {
        let sharing = WidgetSharing.current
        return Form {
            Section {
                LabeledContent("小组件状态", value: model.widgetStatus)
                LabeledContent("App 最近写入", value: model.lastWidgetWrite?.chinese("M月d日 HH:mm:ss") ?? "本次未写入")
                if sharing.issue == nil {
                    TimelineView(.periodic(from: .now, by: 5)) { _ in
                        LabeledContent("扩展最近读取", value: WidgetBridge.lastRead()?.chinese("M月d日 HH:mm:ss") ?? "等待首次读取")
                    }
                    Button("刷新小组件", action: model.refreshWidget).disabled(model.isRefreshingWidget)
                }
            } footer: {
                if let issue = sharing.issue {
                    Text(issue.help + " 主程序仍可在本机保存日程。")
                } else {
                    Text("先添加桌面或锁屏小组件。读取时间表示扩展成功读到课表，屏幕更新由 iOS 调度。")
                }
            }
            Section {
                LabeledContent("小组件扩展", value: sharing.extensionAvailable ? "已保留" : "不可用")
                LabeledContent("共享容器", value: sharing.container == nil ? "不可用" : "可用")
                if let group = sharing.group {
                    LabeledContent("共享组", value: group).textSelection(.enabled)
                }
                LabeledContent("点击跳转", value: WidgetBridge.registeredScheme == nil ? "缺少链接配置" : "已配置")
                LabeledContent("实时活动", value: liveStatus)
                LabeledContent("通知", value: notificationLabel)
            } header: { Text("安装与权限") } footer: {
                if WidgetBridge.registeredScheme == nil {
                    Text("请在签名工具中保留原有 URL Schemes，才能从小组件跳转到日程。")
                }
            }
            Section {
                ShareLink(item: diagnostic, subject: Text("Aevum 诊断信息")) {
                    Label("分享本机诊断信息", systemImage: "square.and.arrow.up")
                }
            } footer: {
                Text("诊断信息不含课表内容、共享组标识或密钥。")
            }
        }
        .settingsPage("小组件状态与诊断")
    }

    private var diagnostic: String {
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
        return ["Aevum \(appVersion) (\(build))", "iOS \(UIDevice.current.systemVersion)",
                "共享配置：\(WidgetSharing.current.issue?.rawValue ?? "可用")",
                "点击跳转：\(WidgetBridge.registeredScheme == nil ? "缺少配置" : "已配置")",
                "实时活动：\(liveStatus)", "通知状态：\(notificationLabel)", "本地数据：\(model.ready ? "已打开" : "未打开")",
                "最近写入：\(model.lastWidgetWrite.map { $0.chinese("M月d日 HH:mm:ss") } ?? "本次未写入")",
                "扩展读取：\(WidgetBridge.lastRead()?.chinese("M月d日 HH:mm:ss") ?? "暂无记录")"]
            .joined(separator: "\n")
    }

    private var notificationLabel: String {
        switch model.notificationStatus {
        case .denied: "前往系统设置开启通知"
        case .authorized, .provisional, .ephemeral: "已开启"
        default: "开启通知权限"
        }
    }

    private func courseDetails(_ course: Course) -> some View {
        let changes = model.data.changes.filter { $0.courseID == course.id }.sorted { $0.original < $1.original }
        return Form {
            Section {
                Button("编辑课程", systemImage: "square.and.pencil") { editCourse(course) }
                Button("调课、停课或补课", systemImage: "calendar.badge.clock") {
                    editChange(course, SchoolCalendar.key(.now), nil)
                }
            }
            if !changes.isEmpty {
                Section("已有变更") {
                    ForEach(changes) { change in
                        Button { editChange(course, change.original, change) } label: {
                            LabeledContent(change.kind.title, value: change.kind == .cancel ? change.original : change.destination)
                        }
                    }
                }
            }
            Section {
                if let ids = course.removedOccurrences, !ids.isEmpty {
                    Button("恢复已删除的 \(ids.count) 次安排", systemImage: "arrow.uturn.backward") {
                        model.updateWithCheckpoint { data in
                            if let i = data.courses.firstIndex(where: { $0.id == course.id }) {
                                data.courses[i].removedOccurrences = nil
                            }
                        }
                    }
                }
                CourseRemoval(model: model, course: course, event: nil) {
                    if path.last == .course(course.id) { path.removeLast() }
                }
            }
        }
        .settingsPage(course.name)
    }

    private var termList: some View {
        let terms = model.data.terms.sorted { $0.start > $1.start }
        return Form {
            Section {
                Button("新建学期", systemImage: "plus") { editTerm(Term.initial(), true) }
            }
            Section("使用中的学期") {
                ForEach(terms.filter { $0.archived != true }, content: termRow)
            }
            let archived = terms.filter { $0.archived == true }
            if !archived.isEmpty {
                Section("已归档") { ForEach(archived, content: termRow) }
            }
        }
        .settingsPage("学期管理")
    }

    private func termRow(_ term: Term) -> some View {
        NavigationLink(value: SettingsDestination.term(term.id)) {
            LabeledContent(term.name, value: model.data.activeTerm?.id == term.id ? "当前学期" : term.start)
        }
    }

    private func termDetails(_ term: Term) -> some View {
        Form {
            Section {
                LabeledContent("第一周开始", value: term.start)
                LabeledContent("学期周数", value: "\(term.weeks) 周")
                Button("编辑学期与节次", systemImage: "clock") { editTerm(term, false) }
            }
            Section {
                Button(term.archived == true ? "恢复为当前学期" : "归档学期",
                       systemImage: term.archived == true ? "tray.and.arrow.up" : "archivebox") {
                    _ = model.setArchived(term.archived != true, term: term)
                }
                Button("删除学期", systemImage: "trash", role: .destructive) { pendingTerm = term }
            }
        }
        .settingsPage(term.name)
        .alert("删除学期？", isPresented: Binding(
            get: { pendingTerm != nil },
            set: { if !$0 { pendingTerm = nil } }
        ), presenting: pendingTerm) { term in
            let ids = Set(model.data.courses.filter { $0.termID == term.id }.map(\.id))
            let linked = model.data.tasks.filter { task in task.courseLink.map { ids.contains($0.courseID) } == true }
            if !linked.isEmpty {
                Button("同时删除 \(linked.count) 个关联待办", role: .destructive) {
                    if model.delete(term, includingTasks: true), path.last == .term(term.id) { path.removeLast() }
                }
            }
            Button(linked.isEmpty ? "移到最近删除" : "删除学期，保留待办", role: .destructive) {
                if model.delete(term), path.last == .term(term.id) { path.removeLast() }
            }
            Button("取消", role: .cancel) {}
        } message: { term in
            let count = model.data.courses.filter { $0.termID == term.id }.count
            Text("「\(term.name)」及其 \(count) 条排课和调课记录将移到最近删除。选择保留的待办将按现有时间独立提醒。")
        }
    }

    private var taskList: some View {
        List {
            if model.data.tasks.isEmpty { ContentUnavailableView("还没有待办", systemImage: "checklist") }
            ForEach(model.data.tasks) { task in
                Button { editTask(task) } label: {
                    LabeledContent(task.title, value: ScheduleEngine.deadlineLabel(task, data: model.data))
                }
                .swipeActions {
                    Button("移到最近删除", systemImage: "trash", role: .destructive) { _ = model.delete(task) }
                }
            }
        }
        .settingsPage("待办管理")
    }

    private var trashList: some View {
        List {
            if model.data.trash.isEmpty { ContentUnavailableView("最近删除为空", systemImage: "trash") }
            ForEach(model.data.trash.sorted { $0.date > $1.date }) { item in
                HStack {
                    VStack(alignment: .leading) {
                        Text(item.title)
                        Text(item.semester.map { "学期 · \($0.courses.count) 条排课" }
                             ?? item.date.chinese("M月d日删除"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("恢复") { _ = model.restore(item) }
                        .buttonStyle(.bordered)
                    Button("永久删除", role: .destructive) { pendingDeletion = item }
                        .buttonStyle(.borderless)
                }
            }
        }
        .settingsPage("最近删除")
        .alert("永久删除", isPresented: Binding(
            get: { pendingDeletion != nil },
            set: { if !$0 { pendingDeletion = nil } }
        ), presenting: pendingDeletion) { item in
            Button("永久删除", role: .destructive) { _ = model.deletePermanently(item.id) }
            Button("取消", role: .cancel) {}
        } message: { item in
            Text("“\(item.title)”将永久删除，无法恢复。")
        }
    }

}

private struct BackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    let payload: Data

    init(snapshot: AevumData) throws {
        payload = try SchedulePayload.encode(snapshot)
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw DataValidation.invalid }
        payload = data
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: payload)
    }

    static func read(_ url: URL) throws -> SchedulePayload {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return try SchedulePayload.validatedArchive(Data(contentsOf: url))
    }
}

struct BackupView: View {
    let model: AevumModel
    @State private var backup: BackupDocument?
    @State private var exporting = false
    @State private var choosingBackup = false
    @State private var reading = false
    @State private var confirmRestore = false
    @State private var pendingRestore: SchedulePayload?
    @State private var confirmingCheckpoint = false
    @State private var status: String?

    var body: some View {
        Form {
            Section {
                Button("保存备份", systemImage: "square.and.arrow.up", action: exportBackup).disabled(reading)
                Button(reading ? "正在处理备份…" : "从备份恢复", systemImage: "square.and.arrow.down") {
                    choosingBackup = true
                }
                .disabled(reading)
                if let date = model.checkpointDate {
                    Button("恢复最近还原点", systemImage: "arrow.uturn.backward") { confirmingCheckpoint = true }
                    LabeledContent("还原点时间", value: date.chinese("M月d日 HH:mm"))
                }
                if let status {
                    Text(status).font(.subheadline).foregroundStyle(.secondary)
                        .accessibilityIdentifier("backup-status")
                }
            } footer: {
                Text("备份包含课程、讲义、待办和最近删除，文件未加密。换签名团队、改包名或卸载前，请先保存到 App 外。恢复后请检查通知权限，助手密钥需另行配置。")
            }
        }
        .settingsPage("备份与恢复")
        .fileExporter(isPresented: $exporting, document: backup, contentType: .json,
                      defaultFilename: "Aevum-\(SchoolCalendar.key(.now))") { result in
            switch result {
            case .success: status = "备份已保存。"
            case .failure(let error): status = "无法保存备份。\(error.localizedDescription)"
            }
        }
        .fileImporter(isPresented: $choosingBackup, allowedContentTypes: [.json], onCompletion: importBackup)
        .confirmationDialog("恢复最近还原点？", isPresented: $confirmingCheckpoint, titleVisibility: .visible) {
            Button("恢复还原点", role: .destructive) {
                if model.restoreCheckpoint() { status = "已恢复。操作前的状态已保存为新的还原点。" }
            }
        }
        .alert("恢复这份备份？", isPresented: $confirmRestore, presenting: pendingRestore) { snapshot in
            Button("取消", role: .cancel) { pendingRestore = nil }
            Button("恢复并替换", role: .destructive) {
                if model.restoreBackup(snapshot.schedule) {
                    status = "已恢复 \(snapshot.schedule.courses.count) 条排课和 \(snapshot.schedule.tasks.count) 项待办。"
                }
                pendingRestore = nil
            }
        } message: { snapshot in
            Text("备份时间：\(snapshot.savedAt?.chinese("yyyy年M月d日 HH:mm") ?? "旧版备份未记录") · 格式 \(snapshot.format)\n"
                 + "备份来源：\(snapshot.appVersion.map { "Aevum " + $0 } ?? "未记录版本")\n"
                 + "包含 \(snapshot.schedule.terms.count) 个学期、\(snapshot.schedule.courses.count) 条排课、\(snapshot.schedule.tasks.count) 项待办及其完成记录。\n"
                 + "同时包含课程讲义、最近删除和课表／小组件设置。App 的浅色／深色选择保留当前值。恢复前会保存还原点。")
        }
    }

    private func exportBackup() {
        guard !reading else { return }
        reading = true
        let snapshot = model.data
        Task {
            defer { reading = false }
            do {
                backup = try await Task.detached(priority: .userInitiated) {
                    try BackupDocument(snapshot: snapshot)
                }.value
                status = nil
                exporting = true
            } catch {
                status = "无法创建备份。请检查设备可用空间后重试。\(error.localizedDescription)"
            }
        }
    }

    private func importBackup(_ result: Result<URL, Error>) {
        reading = true
        status = nil
        Task {
            defer { reading = false }
            do {
                let url = try result.get()
                pendingRestore = try await Task.detached(priority: .userInitiated) {
                    try BackupDocument.read(url)
                }.value
                confirmRestore = true
            } catch let error as CocoaError where error.code == .userCancelled {
                return
            } catch {
                status = "无法读取这份 Aevum 备份。\(error.localizedDescription)"
            }
        }
    }
}

private struct DayOverridesView: View {
    let model: AevumModel
    let termID: UUID
    @State private var target = SchoolCalendar.day(.now)
    @State private var source = SchoolCalendar.add(-SchoolCalendar.weekday(.now) + 1, to: .now)
    @State private var copying = false
    @State private var confirming = false

    private func preview(_ term: Term) -> [CourseOccurrence] {
        var copy = model.data
        guard let index = copy.terms.firstIndex(where: { $0.id == term.id }) else { return [] }
        var rules = term.dayOverrides ?? [:]
        rules[SchoolCalendar.key(target)] = copying ? SchoolCalendar.key(source) : ""
        copy.terms[index].dayOverrides = rules
        copy.settings.activeTermID = term.id
        return ScheduleEngine.courses(on: target, in: copy)
    }

    var body: some View {
        if let term = model.data.terms.first(where: { $0.id == termID }) {
            let original = ScheduleEngine.courses(on: target, in: model.data)
            let borrowed = preview(term)
            let feedsAnotherDay = (term.dayOverrides ?? [:]).values.contains(SchoolCalendar.key(target))
            let ids = Set((original + borrowed).map(\.course.id))
            let linked = model.data.tasks.filter { $0.courseLink.map { ids.contains($0.courseID) } == true }
            Form {
                Section("设置日期安排") {
                    DatePicker("调整日期", selection: $target, displayedComponents: .date)
                    Toggle("按另一日的课表上课", isOn: $copying)
                    if copying { DatePicker("课表来源日期", selection: $source, displayedComponents: .date) }
                    LabeledContent("目标日原有", value: "\(original.count) 门课程")
                    LabeledContent("调整后", value: "\(borrowed.count) 门课程")
                    if !borrowed.isEmpty {
                        ForEach(borrowed) { Text($0.course.name + " · " + SchoolCalendar.clock($0.start)) }
                    }
                    if !linked.isEmpty {
                        LabeledContent("相关课程待办", value: linked.map(\.title).joined(separator: "、"))
                    }
                    Text(feedsAnotherDay ? "该日期正作为其他补班日的来源，请先撤销对应补班。" :
                         copying ? "来源日不变。目标日保留单独调入和补上的课程，停课记录仍生效。" : "全天停课将隐藏当天所有课程，包含调课和补课。撤销后恢复。")
                        .font(.footnote).foregroundStyle(.secondary)
                    Button("应用到这一天") { confirming = true }
                        .disabled(feedsAnotherDay || copying && (SchoolCalendar.day(target) == SchoolCalendar.day(source)
                                              || term.dayOverrides?[SchoolCalendar.key(source)] != nil))
                }
                Section("已有调整") {
                    let rules = term.dayOverrides ?? [:]
                    if rules.isEmpty { Text("暂无调整").foregroundStyle(.secondary) }
                    ForEach(rules.keys.sorted(), id: \.self) { key in
                        HStack {
                            LabeledContent(key, value: rules[key] == "" ? "全天停课" : "按 " + (rules[key] ?? "") + " 上课")
                            Button("撤销", systemImage: "arrow.uturn.backward") {
                                if let day = SchoolCalendar.date(key) {
                                    _ = model.setDayOverride(term: term, target: day, source: nil, remove: true)
                                }
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }
            }
            .settingsPage("节假日与补班")
            .confirmationDialog("应用日期调整？", isPresented: $confirming, titleVisibility: .visible) {
                Button("确认") { _ = model.setDayOverride(term: term, target: target, source: copying ? source : nil) }
            } message: {
                Text(copying ? "目标日将显示来源日期的课程，来源日期的安排保留。" : "当天所有课程将暂停，其他日期不受影响。")
            }
        }
    }
}
