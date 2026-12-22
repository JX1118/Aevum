import SwiftUI

// Onboarding is opt-in for changing existing term data. Skipping never writes a schedule.
struct OnboardingView: View {
    let model: AevumModel
    let finish: (Bool) -> Void
    @State private var step = 0
    @State private var configure = false
    @State private var term: Term
    @State private var failure = false
    @State private var customTimes = false
    @State private var setupError = ""

    init(model: AevumModel, finish: @escaping (Bool) -> Void) {
        self.model = model
        self.finish = finish
        let current = model.data.activeTerm ?? Term.initial()
        _term = State(initialValue: current)
        _configure = State(initialValue: model.data.courses.isEmpty && model.data.tasks.isEmpty &&
                           current.name == "我的学期")
    }

    private var hasCourses: Bool { model.data.courses.contains { $0.termID == term.id } }

    private var pendingSetup: Bool { configure && !hasCourses }
    private var invalidSetup: Bool {
        pendingSetup && (term.name.cleaned.isEmpty || term.periods.contains { PeriodPresetButton.problem($0, in: term.periods) != nil })
    }

    private func complete(importSchedule: Bool) {
        guard !pendingSetup || saveSetup() else { return }
        finish(importSchedule)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        switch step {
                        case 0: welcome
                        case 1: setup
                        default: finalStep
                        }
                    }.padding(24).frame(maxWidth: 560).frame(maxWidth: .infinity)
                }
                .id(step)
                VStack(spacing: 12) {
                    HStack(spacing: 6) {
                        ForEach(0..<3) { index in
                            Capsule().fill(index == step ? Color.accentColor : Color.secondary.opacity(0.2))
                                .frame(width: index == step ? 24 : 7, height: 7)
                        }
                    }.accessibilityLabel("第 \(step + 1) 步，共 3 步")
                    Button(step == 2 ? (pendingSetup ? "保存并开始使用" : "开始使用") : "继续") {
                        if step < 2 { step += 1 }
                        else { complete(importSchedule: false) }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .frame(maxWidth: .infinity)
                    .disabled(step > 0 && invalidSetup)
                    if step == 2 {
                        Button(pendingSetup ? "保存并导入课表" : "导入教务课表 / PDF") { complete(importSchedule: true) }.buttonStyle(.borderless)
                    }
                }.padding(20)
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if step > 0 { Button("返回") { step -= 1 } }
                }
                ToolbarItem(placement: .confirmationAction) { Button(step > 0 && pendingSetup ? "跳过，不保存" : "跳过") { finish(false) } }
            }
            .alert("无法保存设置", isPresented: $failure) {
                Button("好", role: .cancel) { failure = false }
            } message: { Text(setupError) }
        }
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 22) {
            Image("AevumMark").resizable().scaledToFit().frame(width: 72, height: 72)
                .clipShape(.rect(cornerRadius: 16)).accessibilityHidden(true)
                .padding(.top, 20)
            Text("欢迎使用 Aevum").font(.largeTitle.bold())
            Text("让课程、待办和时间井然有序。").font(.title3).foregroundStyle(.secondary)
            feature("calendar", "课程与日程", "日视图与周课表随心切换，支持单双周、调课与提醒。")
            feature("calendar.badge.clock", "考试倒计时", "把重要考试和复习安排放在同一个日程里。")
            feature("square.on.square", "桌面与锁屏小组件", "无需打开 App，就能查看接下来的安排。")
            feature("hand.raised", "本地优先", "日程仅保存在本机，换机前请导出备份。")
            NavigationLink("查看隐私政策") { PrivacyPolicyView() }.font(.footnote)
        }
    }

    private var setup: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("设置你的学期").font(.largeTitle.bold())
            Text("选择第一教学周与节次时间。你可以随时在设置中修改。").foregroundStyle(.secondary)
            if hasCourses {
                Label("已有课表，首次引导不会修改现有学期。", systemImage: "checkmark.shield")
                    .font(.subheadline).foregroundStyle(.secondary)
                LabeledContent("当前学期", value: term.name)
            } else {
                Toggle("现在设置学期", isOn: $configure)
                if configure {
                    VStack(alignment: .leading, spacing: 14) {
                        TextField("学期名称（必填）", text: $term.name).textFieldStyle(.roundedBorder)
                        if term.name.cleaned.isEmpty { ValidationHint("请填写学期名称。") }
                        DatePicker("第一周起始日", selection: Binding(get: { term.startDate },
                            set: { term.start = SchoolCalendar.key(SchoolCalendar.monday($0)) }), displayedComponents: .date)
                        Stepper("教学周数：\(term.weeks) 周", value: $term.weeks, in: 1...52)
                        Divider()
                        PeriodPresetButton(periods: $term.periods)
                        if let issue = term.periods.compactMap({ PeriodPresetButton.problem($0, in: term.periods) }).first {
                            ValidationHint(issue)
                        }
                        DisclosureGroup("自定义节次与时间", isExpanded: $customTimes) {
                            ForEach($term.periods) { $period in
                                VStack(alignment: .leading, spacing: 8) {
                                    Text("第 \(period.number) 节").font(.subheadline.weight(.medium))
                                    DatePicker("上课", selection: Binding(get: { SchoolCalendar.time(period.start, on: .now) },
                                        set: { period.start = SchoolCalendar.minutes($0) }), displayedComponents: .hourAndMinute)
                                    DatePicker("下课", selection: Binding(get: { SchoolCalendar.time(period.end, on: .now) },
                                        set: { period.end = SchoolCalendar.minutes($0) }), displayedComponents: .hourAndMinute)
                                }.padding(.vertical, 6)
                            }
                            Button("添加节次", systemImage: "plus") {
                                guard let last = term.periods.last else { return }
                                let start = min(1438, last.end + 10)
                                term.periods.append(Period(number: last.number + 1, start: start, end: min(1439, start + 45)))
                            }.disabled(term.periods.count >= 24 || (term.periods.last?.end ?? 0) >= 1438)
                            Button("移除最后一节", role: .destructive) { term.periods.removeLast() }
                                .disabled(term.periods.count <= 1)
                        }
                        if !customTimes {
                            Text("\(term.periods.count) 节 · " + SchoolCalendar.clock(term.periods.first?.start ?? 0) + " – " + SchoolCalendar.clock(term.periods.last?.end ?? 0))
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    .padding(16)
                    .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 18))
                }
            }
        }
    }

    private var finalStep: some View {
        VStack(alignment: .leading, spacing: 22) {
            Text("准备好了").font(.largeTitle.bold())
            if pendingSetup {
                VStack(alignment: .leading, spacing: 6) {
                    Text(term.name.cleaned).font(.headline)
                    Text("\(term.startDate.chinese("yyyy年M月d日")) 开始 · \(term.weeks) 周 · 每天 \(term.periods.count) 节")
                    Text("请核对学期设置。可返回修改，跳过将放弃本次设置。").font(.footnote).foregroundStyle(.secondary)
                }.padding().frame(maxWidth: .infinity, alignment: .leading)
                    .background(.thinMaterial, in: .rect(cornerRadius: 16))
            }
            feature("doc.badge.plus", "导入课表", "支持山东中医药大学教务系统下载的 PDF 或本地 PDF，导入前可核对记录。")
            feature("plus.circle", "添加课程与待办", "点按加号添加日程，长按加号直接添加考试。")
            if let issue = WidgetSharing.current.issue {
                feature("square.on.square", issue.rawValue, "主程序可正常使用。请到设置 → 小组件查看解决办法。")
            } else {
                feature("square.on.square", "添加小组件", "在 iPhone 主屏幕长按空白处，从小组件列表搜索 Aevum。")
            }
            feature("externaldrive", "定期备份", "设置 → 数据管理 → 备份与恢复，可保存自己的日程副本。")
        }
    }

    private func feature(_ icon: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon).font(.title2).foregroundStyle(Color.accentColor)
                .frame(width: 35)
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.headline)
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }

    private func saveSetup() -> Bool {
        guard pendingSetup else { return true }
        guard !invalidSetup else { step = 1; return false }
        var edited = term
        edited.name = edited.name.trimmingCharacters(in: .whitespacesAndNewlines)
        edited.start = SchoolCalendar.key(SchoolCalendar.monday(edited.startDate))
        guard edited.periods.allSatisfy({ $0.start < $0.end }),
              zip(edited.periods, edited.periods.dropFirst()).allSatisfy({ $0.end <= $1.start }) else {
            setupError = "请确保每节课的下课时间晚于上课时间，且节次不重叠。"
            failure = true
            return false
        }
        if model.saveTerm(edited, select: true) { return true }
        setupError = model.error ?? "请检查学期设置后重试。"
        model.error = nil
        failure = true
        return false
    }
}

struct PrivacyPolicyView: View {
    var body: some View {
        List {
            Section {
                Text("Aevum 隐私政策").font(.title2.bold())
                Text("版本：\(appVersion) · 更新于 2026年12月21日").font(.caption).foregroundStyle(.secondary)
                Text("Aevum 由吉祥独立开发。无需注册，不含广告，不收集设备活跃记录。日程默认保存在本机，不会自动上传或跨设备同步。")
            }
            Section("本地数据与权限") {
                Text("课程、待办、考试、进度、附件、设置与导入的课表记录保存在设备本地；小组件读取本机共享组中的近期日程，记录最近读取时间。请使用 Aevum 专用共享组，同组的其他应用也可能读取这些数据。锁屏上可能显示课程和地点，可在小组件设置中启用隐私保护。还原点和最近删除也会保留数据副本。系统备份是否包含应用数据由设备设置决定。")
                Text("通知权限用于课程及到期提醒。智能助手的语音功能在使用时请求麦克风和语音识别权限，识别处理可能涉及 Apple 的服务。你可在 iOS 设置中撤回权限。")
            }
            Section("教务系统与 PDF") {
                Text("教务登录仅在学校网页内完成，使用非持久 WebKit 会话。Aevum 不主动读取或发送你的教务账号密码；关闭网页时结束本次会话。校园网入口使用学校提供的 HTTP 地址，传输本身不具有 HTTPS 的加密保护。PDF 课程解析在本地进行。")
            }
            Section("智能助手（可选）") {
                Text("助手需自行配置个人 DeepSeek API Key。密钥仅保存在本机钥匙串，仅用于向 DeepSeek 官方接口验证请求，不经过开发者服务器，也不包含在日程备份中。用量计入你的 DeepSeek 账户。发送指令时，DeepSeek 会收到本次和上次指令、上次的 AI 文本回复和本地结果数量、当前时间、学期起始日、周数和节次时间。语音转写后只发送文字。生成计划前可查看、修改或取消发送日程摘要。测试连接时只发送测试指令。第三方如何处理请求受其服务政策约束。你可以不使用助手或在助手设置中清除密钥。")
            }
            Section("网络与版本更新") {
                Text("本机课表、待办、提醒、小组件、本地文件导入和备份可离线使用。")
                Text("打开检查更新页面时会访问 GitHub 的版本接口，下载时会访问 GitHub 的文件服务。服务提供商可能处理 IP 地址等连接信息。")
            }
            Section("开源与反馈") {
                Text("打开开源项目链接将访问 GitHub。提交公开反馈前，请先移除个人信息。")
            }
            Section("分享、备份与删除") {
                Text("导出课表时可控制是否包含教师、教室、学期名称及私人待办。可导入的课表文件不含私人待办、考试、备注和讲义。手动备份和还原点包含完整日程、附件及最近删除的内容，导出的备份文件未加密。导出或分享时，文件会交给你选择的应用、文件位置或接收方。分享出去的文件不受本应用控制。")
                Text("你可以在应用中编辑、删除日程并管理最近删除、备份和恢复。卸载应用通常会移除本机应用数据；独立保存的备份、钥匙串数据及旧版云端记录需要分别处理。")
            }
            Section("旧版数据") {
                Text("旧版账号的云端副本不会随升级自动删除。请通过原服务的私密渠道处理旧记录，勿在公开讨论中提交账号资料。")
            }
        }
        .navigationTitle("隐私政策").navigationBarTitleDisplayMode(.inline)
    }
}

struct AboutAevumView: View {
    let showGuide: () -> Void
    var body: some View {
        Form {
            Section {
                VStack(spacing: 10) {
                    Image("AevumMark").resizable().scaledToFit()
                        .frame(width: 92, height: 92)
                        .clipShape(.rect(cornerRadius: 21)).accessibilityHidden(true)
                    Text("Aevum").font(.system(size: 30, weight: .semibold))
                    Text("版本 \(appVersion)").font(.subheadline).foregroundStyle(.secondary)
                    Text("把时间留给真正重要的事。").font(.subheadline)
                }.frame(maxWidth: .infinity).padding(.vertical, 14)
            }
            Section("关于开发者") {
                HStack(spacing: 14) {
                    Image("AevumMark").resizable().scaledToFill()
                        .frame(width: 58, height: 58).clipShape(Circle())
                    VStack(alignment: .leading, spacing: 5) {
                        Text("吉祥").font(.headline)
                        Text("Aevum 独立开发者").font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                Text("我做 Aevum，起初只是想在赶去上课的路上，抬眼就能看清下一节课的时间和教室。")
                Text("我不喜欢广告打断思绪，也不喜欢为了一个简单的操作，在层层菜单里找路。于是，我把每天要看的放在眼前，把偶尔才用的收进细节里。")
                Text("我有一点完美主义。字与字的间距、滑动时的手感、日程展开的节奏，都值得反复推敲。希望你打开它时一目了然，合上它后，能安心去做眼前的事。")
            }
            Section {
                Button("使用引导", systemImage: "questionmark.circle", action: showGuide)
                NavigationLink("开源项目", destination: SupportView())
                NavigationLink("隐私政策", destination: PrivacyPolicyView())
            }
        }.navigationTitle("关于 Aevum")
    }
}

enum ExamCountdown {
    struct Entry: Identifiable {
        let task: StudentTask
        let date: Date
        let progress: TaskProgress
        var id: UUID { task.id }
        var completed: Bool { progress.completed }
        func phase(at now: Date) -> Phase {
            if completed { return .ended }
            return ExamCountdown.phase(day: date, time: task.time, end: task.examEnd, now: now)
        }
        func future(at now: Date) -> Bool { phase(at: now) != .ended }
        func label(at now: Date) -> String {
            completed ? "已完成" : ExamCountdown.label(day: date, time: task.time, end: task.examEnd, now: now)
        }
        var hours: String {
            guard let time = task.time else { return "时间待定" }
            return SchoolCalendar.clock(time) + (task.examEnd.map { "–" + SchoolCalendar.clock(SchoolCalendar.minutes($0)) } ?? "")
        }
        var occurrence: TaskOccurrence {
            TaskOccurrence(task: task, original: task.due, progress: progress, carried: SchoolCalendar.key(date) != task.due)
        }
    }

    static func entries(in data: AevumData) -> [Entry] {
        data.tasks.compactMap { task -> Entry? in
            guard task.isExam == true else { return nil }
            let progress = data.progress[TaskOccurrence.key(task.id, task.due)] ?? TaskProgress()
            guard let date = SchoolCalendar.date(progress.destination ?? task.due) else { return nil }
            return Entry(task: task, date: date, progress: progress)
        }.sorted {
            ($0.date, $0.task.time ?? 1440, $0.task.title, $0.id.uuidString) <
            ($1.date, $1.task.time ?? 1440, $1.task.title, $1.id.uuidString)
        }
    }

    enum Phase { case upcoming, ongoing, ended }

    static func phase(day: Date, time: Int?, end: Date?, now: Date) -> Phase {
        let distance = SchoolCalendar.distance(now, day)
        if distance < 0 { return .ended }
        guard distance == 0, let time, now >= SchoolCalendar.time(time, on: day) else { return .upcoming }
        if let end, now >= SchoolCalendar.time(SchoolCalendar.minutes(end), on: day) { return .ended }
        return .ongoing
    }

    static func label(day: Date, time: Int?, end: Date? = nil, now: Date = .now) -> String {
        switch phase(day: day, time: time, end: end, now: now) {
        case .ended: return "已结束"
        case .ongoing: return end == nil ? "已开考" : "考试中"
        case .upcoming:
            let distance = SchoolCalendar.distance(now, day)
            if distance > 1 { return "还有 \(distance) 天" }
            if distance == 1 { return "明天考试" }
            guard let time else { return "今天考试" }
            let minutes = Int(ceil(SchoolCalendar.time(time, on: day).timeIntervalSince(now) / 60))
            if minutes < 60 { return "还有 \(minutes) 分钟" }
            let rest = minutes % 60
            return "还有 \(minutes / 60) 小时" + (rest == 0 ? "" : " \(rest) 分钟")
        }
    }

    static func color(for entry: Entry, now: Date) -> Color {
        switch entry.phase(at: now) {
        case .ended: return .secondary
        case .ongoing: return .red
        case .upcoming:
            let days = SchoolCalendar.distance(now, entry.date)
            if days == 0 { return .red }
            if days <= 3 { return .orange }
            return .secondary
        }
    }
}

struct ExamCountdownBanner: View {
    let data: AevumData
    let open: () -> Void
    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            if let next = ExamCountdown.entries(in: data).first(where: { !$0.completed && $0.future(at: context.date) }) {
                Button(action: open) {
                    HStack(spacing: 9) {
                        Image(systemName: "calendar.badge.clock").foregroundStyle(Color.accentColor)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(next.task.title).lineLimit(1)
                            Text(next.hours + (next.task.examRoom.map { " · " + $0 } ?? ""))
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 6)
                        Text(next.label(at: context.date))
                            .font(.caption.weight(.semibold)).foregroundStyle(ExamCountdown.color(for: next, now: context.date))
                        Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                    }
                    .font(.subheadline.weight(.medium))
                    .padding(.vertical, 9).padding(.horizontal, 12)
                    .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 13))
                }.buttonStyle(.plain).padding(.bottom, 9)
            }
        }
    }
}

struct ExamCountdownView: View {
    let model: AevumModel
    let edit: (StudentTask) -> Void

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let entries = ExamCountdown.entries(in: model.data)
            let ongoing = entries.filter { $0.phase(at: context.date) == .ongoing }
            let upcoming = entries.filter { $0.phase(at: context.date) == .upcoming }
            let past = entries.filter { $0.completed || !$0.future(at: context.date) }.reversed()
            Form {
                if entries.isEmpty {
                    ContentUnavailableView("暂无考试", systemImage: "calendar.badge.clock", description: Text("添加考试科目和日期，即可在课表首页看到最近一场考试的倒计时。"))
                        .listRowBackground(Color.clear)
                }
                Section {
                    Button("添加考试", systemImage: "plus") {
                        edit(StudentTask(due: SchoolCalendar.key(.now), priority: .high, important: true, isExam: true))
                    }
                }
                if !ongoing.isEmpty {
                    Section("已开考") {
                        ForEach(ongoing) { entry in row(entry, now: context.date) }
                    }
                }
                if !upcoming.isEmpty {
                    Section("未开始") {
                        ForEach(upcoming) { entry in row(entry, now: context.date) }
                    }
                }
                if !past.isEmpty {
                    Section("已结束 / 已完成") {
                        ForEach(Array(past)) { entry in row(entry, now: context.date) }
                    }
                }
            }
        }
        .navigationTitle("考试倒计时")
    }

    private func row(_ entry: ExamCountdown.Entry, now: Date) -> some View {
        HStack(spacing: 12) {
            Button {
                _ = model.toggle(entry.occurrence, on: entry.date)
            } label: {
                Image(systemName: entry.completed ? "checkmark.circle.fill" : "circle")
                    .font(.title2).foregroundStyle(entry.completed ? Color.secondary : Color.accentColor)
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }.buttonStyle(.borderless).accessibilityLabel(entry.completed ? "取消完成" : "标记完成")
            Button {
                edit(entry.task)
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(entry.task.title).font(.headline)
                        Text(entry.date.chinese("yyyy年M月d日 EEEE") + " · " + entry.hours)
                            .font(.caption).foregroundStyle(.secondary)
                        if let room = entry.task.examRoom, !room.isEmpty {
                            Label(room, systemImage: "mappin").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Text(entry.label(at: now))
                        .font(.caption.weight(.semibold)).foregroundStyle(ExamCountdown.color(for: entry, now: now)).multilineTextAlignment(.trailing)
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }.buttonStyle(.plain)
        }
    }
}
