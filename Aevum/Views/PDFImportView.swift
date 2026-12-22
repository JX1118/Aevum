import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct PDFImportFlow: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var pendingLink: URL?
    let model: AevumModel
    let onImported: (Int, Int) -> Void
    @State private var schoolEntry: SchoolEntry?
    @State private var choosingNetwork = false
    @State private var download: URL?
    @State private var choosingFile = false
    @State private var pasteProgress: Progress?
    @State private var pasteID = UUID()
    @State private var selectedURL: URL?
    @State private var requestID = UUID()
    @State private var slowRead = false
    @State private var preview: TimetablePDF?
    @State private var error: String?
    @State private var lastURL: URL?

    init(model: AevumModel, initialURL: URL? = nil, pendingLink: Binding<URL?>, onImported: @escaping (Int, Int) -> Void) {
        _pendingLink = pendingLink
        self.model = model
        self.onImported = onImported
        _selectedURL = State(initialValue: initialURL)
    }

    var body: some View {
        Group {
            if let preview {
                PDFImportView(pdf: preview, model: model, onImported: onImported)
            } else {
                NavigationStack {
                    Form {
                        if pasteProgress != nil {
                            ProgressView("正在获取粘贴的 PDF…")
                            Button("取消读取", role: .cancel) { cancelPaste() }
                        } else if let selectedURL {
                            Section {
                                ProgressView("正在读取 \(selectedURL.lastPathComponent)…")
                                if slowRead {
                                    Text("文件可能仍在下载。可以取消后将 PDF 存到「我的 iPhone」，再重新选择。")
                                        .font(.footnote).foregroundStyle(.secondary)
                                }
                                Button("取消读取", role: .cancel) {
                                    requestID = UUID()
                                    self.selectedURL = nil
                                    error = "已取消读取，原课表未修改。"
                                }
                            }
                        } else {
                            Button("从山中医教务系统导入", systemImage: "graduationcap") {
                                clearDownload()
                                choosingNetwork = true
                            }
                            Section {
                                Button("选择 PDF 文件", systemImage: "doc.badge.plus") {
                                    choosingFile = true
                                }
                                HStack {
                                    Label("粘贴 PDF", systemImage: "doc.on.clipboard")
                                    Spacer()
                                    PasteButton(supportedContentTypes: [.pdf, .fileURL]) { providers in
                                        pastePDF(providers)
                                    }
                                    .labelStyle(.titleOnly)
                                    .buttonStyle(.bordered)
                                }
                            } footer: {
                                Text("请选择教务系统导出的 PDF（不超过 25 MB）。若点选无响应，在「文件」App 中长按 PDF 选择「复制」，再回到这里点「粘贴」。")
                            }
                        }
                        if let error, selectedURL == nil {
                            Section {
                                Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.secondary)
                                if let lastURL {
                                    Button("重试读取", systemImage: "arrow.clockwise") { beginRead(lastURL) }
                                }
                            }
                        }
                    }
                    .formStyle(.grouped)
                    .background(AppTheme().groupedCanvas.ignoresSafeArea())
                    .navigationTitle("导入 PDF 课表")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("取消") { dismiss() }
                        }
                    }
                }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .confirmationDialog("请选择当前网络", isPresented: $choosingNetwork, titleVisibility: .visible) {
            Button("校园网") { schoolEntry = .campus }
            Button("蜂窝网络") { schoolEntry = .cellular }
            Button("取消", role: .cancel) {}
        }
        .fullScreenCover(item: $schoolEntry, onDismiss: {
            if let download { beginRead(download) }
        }) { entry in
            SchoolBrowser(entry: entry) { url in
                download = url
                schoolEntry = nil
            }
        }
        .sheet(isPresented: $choosingFile) {
            // Use exactly the same copy-based picker as local course attachments.
            LocalDocumentPicker { url in
                choosingFile = false
                if let url {
                    clearDownload()
                    beginRead(url)
                }
            }
            .ignoresSafeArea()
        }
        .onChange(of: pendingLink, initial: true) { _, incoming in
            // Accept a Files share while the import menu is open, never discard a preview.
            guard let url = incoming, url.isFileURL, url.pathExtension.lowercased() == "pdf",
                  preview == nil, selectedURL == nil, pasteProgress == nil, schoolEntry == nil, !choosingFile, !choosingNetwork else { return }
            pendingLink = nil
            clearDownload()
            beginRead(url)
        }
        .task(id: requestID) {
            guard let url = selectedURL else { return }
            let request = requestID
            lastURL = url
            error = nil
            do {
                let document = try await TimetablePDF.load(url)
                guard !Task.isCancelled, requestID == request else { return }
                clearDownload()
                selectedURL = nil
                preview = document
            } catch {
                guard !Task.isCancelled, requestID == request else { return }
                self.error = error.localizedDescription + " 原课表未修改。"
                selectedURL = nil
            }
        }
        .task(id: requestID) {
            guard selectedURL != nil else { return }
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            if selectedURL != nil { slowRead = true }
        }
        .onDisappear {
            cancelPaste()
            clearDownload()
        }
    }

    private func cancelPaste() {
        pasteID = UUID()
        pasteProgress?.cancel()
        pasteProgress = nil
    }

    private func pastePDF(_ providers: [NSItemProvider]) {
        guard pasteProgress == nil, selectedURL == nil else { return }
        clearDownload()
        lastURL = nil
        error = nil
        let request = UUID()
        pasteID = request
        let hint = "未取得 PDF，请在「文件」中复制已下载的课表，或长按选择「共享」→ Aevum。"
        if let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.pdf.identifier) }) {
            pasteProgress = provider.loadFileRepresentation(forTypeIdentifier: UTType.pdf.identifier) { url, _ in
                // The provider's temporary file expires when this callback returns.
                let copy = Result<URL, Error> {
                    guard let url else { throw ScheduleIssue.message(hint) }
                    return try TimetablePDF.stagePaste(url)
                }
                Task { @MainActor in
                    guard pasteID == request else {
                        if let staged = try? copy.get() { try? FileManager.default.removeItem(at: staged) }
                        return
                    }
                    pasteProgress = nil
                    switch copy {
                    case .success(let staged):
                        download = staged
                        beginRead(staged)
                    case .failure(let issue):
                        error = (issue as? ScheduleIssue)?.localizedDescription ?? hint
                    }
                }
            }
        } else if let provider = providers.first(where: { $0.canLoadObject(ofClass: URL.self) }) {
            pasteProgress = provider.loadObject(ofClass: URL.self) { url, _ in
                Task { @MainActor in
                    guard pasteID == request else { return }
                    pasteProgress = nil
                    guard let url, url.isFileURL, url.pathExtension.lowercased() == "pdf" else {
                        error = hint
                        return
                    }
                    beginRead(url)
                }
            }
        } else {
            error = hint
        }
    }

    private func beginRead(_ url: URL) {
        slowRead = false
        error = nil
        selectedURL = url
        requestID = UUID()
    }

    private func clearDownload() {
        guard let download else { return }
        try? FileManager.default.removeItem(at: download)
        if lastURL == download { lastURL = nil }
        self.download = nil
    }
}

struct LocalDocumentPicker: UIViewControllerRepresentable {
    var types: [UTType] = [.item]
    var asCopy = true
    let onFinish: (URL?) -> Void

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: asCopy)
        picker.allowsMultipleSelection = false
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ picker: UIDocumentPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onFinish: onFinish) }

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onFinish: (URL?) -> Void

        init(onFinish: @escaping (URL?) -> Void) { self.onFinish = onFinish }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            onFinish(urls.first)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            onFinish(nil)
        }
    }
}

struct PDFImportView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let pdf: TimetablePDF
    let model: AevumModel
    let onImported: (Int, Int) -> Void

    @State private var planner = PDFPreviewPlanner()
    @State private var preview: (input: PDFPreviewInput, plan: PDFImportPlan)?
    @State private var records: [PDFCourseRecord]
    @State private var choices: [UUID: PDFImportChoice] = [:]
    @State private var editing: PDFCourseRecord?
    @State private var reviewOnly = false
    @State private var batchEdit: PDFBatchEdit?
    @State private var destinationID: UUID?
    @State private var selected: Set<UUID>
    @State private var newTerm: Term
    @State private var startDate = SchoolCalendar.monday(.now)
    @State private var confirmedStart = false
    @State private var confirming = false
    @State private var error: String?

    init(pdf: TimetablePDF, model: AevumModel, onImported: @escaping (Int, Int) -> Void) {
        self.pdf = pdf
        self.model = model
        self.onImported = onImported
        let term = model.data.terms.first { $0.name == pdf.termName }
        _destinationID = State(initialValue: term?.id)
        _records = State(initialValue: pdf.records)
        _selected = State(initialValue: Set(pdf.records.map(\.id)))
        let weeks = max(18, pdf.records.compactMap { $0.weeks.max() }.max() ?? 0)
        _newTerm = State(initialValue: Term(name: pdf.termName, start: SchoolCalendar.key(SchoolCalendar.monday(.now)), weeks: weeks))
    }

    private var destination: Term {
        if let existing = model.data.terms.first(where: { $0.id == destinationID }) { return existing }
        var term = newTerm
        term.name = term.name.cleaned
        term.start = SchoolCalendar.key(SchoolCalendar.monday(startDate))
        term.weeks = max(term.weeks, records.filter { selected.contains($0.id) }.compactMap { $0.weeks.max() }.max() ?? 0)
        return term
    }

    private var previewInput: PDFPreviewInput {
        PDFPreviewInput(records: records, selection: selected, choices: choices, term: destination, data: model.data)
    }

    var body: some View {
        let input = previewInput
        Group {
            if let preview {
                form(term: input.term, plan: preview.plan, ready: preview.input == input)
            } else {
                VStack(spacing: 20) {
                    ProgressView("正在核对课程和时间冲突…")
                    Button("取消") { dismiss() }
                }
            }
        }
        .task(id: input) {
            do {
                let result = try await planner.plan(input)
                try Task.checkCancellation()
                preview = (input, result)
            } catch is CancellationError {
                return
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func form(term: Term, plan: PDFImportPlan, ready: Bool) -> some View {
        let reviewIDs = plan.incompatible.union(plan.unresolved).union(plan.conflicts.keys)
            .union(records.filter { $0.room.cleaned.isEmpty }.map(\.id))
        let visible = reviewOnly ? records.filter { reviewIDs.contains($0.id) } : records
        let batchIDs = Set(visible.map(\.id)).intersection(selected)
        let incompatible = plan.incompatible.intersection(selected).count
        let duplicates = plan.duplicates.intersection(selected).count
        let canImport = ready && plan.count > 0 && incompatible == 0 && plan.unresolved.isEmpty
            && (destinationID != nil || (confirmedStart && !term.name.isEmpty))
        return NavigationStack {
            Form {
                Section {
                    Picker("导入到", selection: $destinationID) {
                        Text("新建学期").tag(Optional<UUID>.none)
                        ForEach(model.data.terms) { option in Text(option.name).tag(Optional(option.id)) }
                    }
                    .onChange(of: destinationID) { choices.removeAll() }
                    if destinationID == nil {
                        TextField("学期名称", text: $newTerm.name)
                        DatePicker("第 1 周起始日期", selection: $startDate, displayedComponents: .date)
                            .onChange(of: startDate) { confirmedStart = false }
                        Toggle("已核对第 1 周日期", isOn: $confirmedStart).tint(AppTheme().accent)
                    } else {
                        LabeledContent("第 1 周开始", value: term.start)
                    }
                } header: {
                    Text("目标学期")
                } footer: {
                    if destinationID == nil {
                        Text("PDF 只标注学年学期和周次。请选择开学第一周的日期，课表将从该周周一开始计算。")
                    }
                }

                Section("导入预览") {
                    if !ready { ProgressView("正在更新冲突…") }
                    NavigationLink("查看周课表预览") {
                        PDFWeekPreview(term: term, plan: plan)
                    }
                    .disabled(!ready)
                    Button("手动补录一门课", systemImage: "plus") {
                        editing = PDFCourseRecord(title: "", weekday: 1, firstPeriod: 1, lastPeriod: 1,
                                                  weeks: [1], weekLabel: "第1周", campus: "", room: "",
                                                  teacher: "", category: "")
                    }
                    LabeledContent("新增", value: "\(plan.courses.count) 条")
                    LabeledContent("更新", value: "\(plan.updates.count) 条")
                    if duplicates > 0 { LabeledContent("已存在 · 跳过", value: "\(duplicates) 条") }
                    if !plan.unresolved.isEmpty {
                        Label("\(plan.unresolved.count) 条同名排课有变化，请选定导入方式。", systemImage: "arrow.trianglehead.clockwise")
                    }
                    if incompatible > 0 {
                        Label("\(incompatible) 条周次或节次需要修改。", systemImage: "exclamationmark.circle")
                    }
                    if !plan.conflicts.isEmpty {
                        Text("\(plan.conflicts.count) 条安排有重叠。请核对教室和周次，可取消勾选其中一条。")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(pdf.warnings, id: \.self) { warning in
                        Label(warning, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
                    }
                }

                Section("校对工具") {
                    Toggle("仅看待确认", isOn: $reviewOnly).tint(AppTheme().accent)
                    Button("批量修改教室或周次", systemImage: "square.and.pencil") {
                        batchEdit = PDFBatchEdit(ids: batchIDs)
                    }
                    .disabled(!ready || batchIDs.isEmpty)
                    if reviewOnly && visible.isEmpty {
                        Text("当前没有需要校对的条目。").foregroundStyle(.secondary)
                    }
                }
                ForEach(1...7, id: \.self) { weekday in
                    let dayRecords = visible.filter { $0.weekday == weekday }
                    if !dayRecords.isEmpty {
                        Section("周" + SchoolCalendar.weekdays[weekday - 1]) {
                            ForEach(dayRecords) { record in
                                VStack(alignment: .leading, spacing: 8) {
                                    Toggle(isOn: selectedBinding(record.id)) { recordLabel(record, plan: plan) }
                                        .tint(AppTheme().accent)
                                    HStack {
                                        Button("校对", systemImage: "pencil") { editing = record }
                                            .accessibilityLabel("校对" + record.title)
                                        if ready, let candidates = plan.candidates[record.id], !plan.duplicates.contains(record.id) {
                                            Spacer()
                                            choiceMenu(record, candidates: candidates, term: term)
                                        }
                                    }
                                    .font(.caption.weight(.medium))
                                    .buttonStyle(.glass)
                                    if case .update(let id) = choices[record.id],
                                       let existing = plan.candidates[record.id]?.first(where: { $0.id == id }) {
                                        Text("原排课 · " + schedule(existing, term: term))
                                            .font(.caption).foregroundStyle(.secondary)
                                        Text("新排课 · " + schedule(record.applying(to: existing, in: term), term: term))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                        let edits = model.data.changes.filter { $0.courseID == id }.count
                                        if edits > 0 {
                                            Text("保留 \(edits) 条已有课程变更")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .background(AppTheme().groupedCanvas.ignoresSafeArea())
            .navigationTitle("导入 PDF 课表")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("导入 \(plan.count) 条") { confirming = true }
                        .disabled(!canImport)
                }
            }
            .confirmationDialog("新增 \(plan.courses.count) 条，更新 \(plan.updates.count) 条？", isPresented: $confirming, titleVisibility: .visible) {
                Button("确认导入") { importCourses(into: term) }
                Button("返回核对", role: .cancel) {}
            } message: {
                if !plan.conflicts.isEmpty {
                    Text("所选课程中仍有 \(plan.conflicts.count) 条排课重叠。")
                } else {
                    Text("变更将保存到「\(term.name)」。")
                }
            }
            .alert("导入失败", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("重试导入") { importCourses(into: term) }.disabled(!canImport)
                Button("返回核对", role: .cancel) {}
            } message: {
                Text(error ?? "")
            }
            .sheet(item: $editing) { record in
                PDFRecordEditor(record: record, term: term) { edited in
                    withAnimation(reduceMotion ? nil : .smooth(duration: 0.28)) {
                        if let index = records.firstIndex(where: { $0.id == edited.id }) { records[index] = edited }
                        else {
                            records.append(edited)
                            selected.insert(edited.id)
                        }
                        choices[edited.id] = nil
                    }
                }
            }
            .sheet(item: $batchEdit) { batch in
                PDFBatchEditor(count: batch.ids.count, maximumWeek: min(52, destinationID == nil ? 52 : term.weeks)) { room, weeks in
                    for index in records.indices where batch.ids.contains(records[index].id) {
                        if let room { records[index].room = room }
                        if let weeks {
                            records[index].weeks = weeks
                            records[index].weekLabel = PDFCourseRecord.weekRanges(weeks)
                        }
                        choices[records[index].id] = nil
                    }
                    return true
                }
            }
        }
        .presentationDetents([.large])
    }

    private func selectedBinding(_ id: UUID) -> Binding<Bool> {
        Binding(get: { selected.contains(id) }, set: { enabled in
            withAnimation(reduceMotion ? nil : .smooth(duration: 0.26)) {
                if enabled { selected.insert(id) } else { selected.remove(id) }
            }
        })
    }

    private func recordLabel(_ record: PDFCourseRecord, plan: PDFImportPlan) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(record.title).font(.subheadline.weight(.semibold))
            let periods = record.firstPeriod == record.lastPeriod
                ? "第 \(record.firstPeriod) 节" : "第 \(record.firstPeriod)–\(record.lastPeriod) 节"
            let weeks = record.weeks.isEmpty ? "周次待校对" : "第 \(PDFCourseRecord.weekRanges(record.weeks)) 周"
            Text(periods + " · " + weeks).font(.caption).foregroundStyle(.secondary)
            let location = [record.campus, record.room.isEmpty ? "教室待核对" : record.room, record.teacher]
                .filter { !$0.isEmpty }.joined(separator: " · ")
            if !location.isEmpty { Text(location).font(.caption).foregroundStyle(.secondary) }
            if plan.incompatible.contains(record.id) {
                Label("周次或节次待修改", systemImage: "exclamationmark.circle").font(.caption.weight(.medium))
            } else if plan.duplicates.contains(record.id) {
                Text("已存在 · 本次跳过").font(.caption).foregroundStyle(.secondary)
            } else if plan.unresolved.contains(record.id) {
                Text("同名排课有变化").font(.caption.weight(.semibold))
            } else if let conflicts = plan.conflicts[record.id] {
                ForEach(conflicts.keys.sorted(), id: \.self) { label in
                    let weeks = (conflicts[label] ?? []).sorted().map(String.init).joined(separator: "、")
                    Text("与 \(label) 重叠 · 第 \(weeks) 周")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func choiceMenu(_ record: PDFCourseRecord, candidates: [Course], term: Term) -> some View {
        Menu {
            Button("新增为另一条排课", systemImage: "plus") { choose(.add, record: record) }
            Section("选择要更新的排课") {
                ForEach(candidates) { candidate in
                    Button(schedule(candidate, term: term), systemImage: "arrow.trianglehead.clockwise") {
                        choose(.update(candidate.id), record: record)
                    }
                }
            }
        } label: {
            switch choices[record.id] {
            case .add: Label("新增排课", systemImage: "chevron.down")
            case .update: Label("更新排课", systemImage: "chevron.down")
            case nil: Label("选择导入方式", systemImage: "chevron.down")
            }
        }
    }

    private func choose(_ choice: PDFImportChoice, record: PDFCourseRecord) {
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.28)) {
            choices[record.id] = choice
            selected.insert(record.id)
        }
    }

    private func schedule(_ course: Course, term: Term) -> String {
        let weeks = Set((1...term.weeks).filter {
            course.pattern.includes($0, first: course.firstWeek, last: course.lastWeek, selection: course.selectedWeeks)
        })
        return ["周" + SchoolCalendar.weekdays[course.weekday - 1],
                "第 \(course.firstPeriod)–\(course.lastPeriod) 节",
                "第 \(PDFCourseRecord.weekRanges(weeks)) 周", course.room, course.teacher]
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func importCourses(into term: Term) {
        guard let preview, preview.input == previewInput, preview.input.term == term else {
            error = "课表已变化，原课表未修改。请核对最新预览后重试。"
            return
        }
        do {
            let plan = try model.importPDF(records, selecting: selected, choices: choices, into: term,
                                           createTerm: destinationID == nil, prepared: preview.plan)
            dismiss()
            onImported(plan.courses.count, plan.updates.count)
        } catch {
            self.error = error.localizedDescription + " 已保留校对结果，可重试导入。"
        }
    }
}

private struct PDFRecordEditor: View {
    @State private var record: PDFCourseRecord
    @State private var baseline: PDFCourseRecord
    @State private var weekText: String
    let term: Term
    let onSave: (PDFCourseRecord) -> Void

    init(record: PDFCourseRecord, term: Term, onSave: @escaping (PDFCourseRecord) -> Void) {
        _record = State(initialValue: record)
        _baseline = State(initialValue: record)
        _weekText = State(initialValue: PDFCourseRecord.weekRanges(record.weeks))
        self.term = term
        self.onSave = onSave
    }

    private var weeks: Set<Int>? { pdfWeekInput(weekText) }

    var body: some View {
        EditorFrame(title: "校对排课", valid: !record.title.cleaned.isEmpty && weeks != nil,
                    hasChanges: record != baseline || weekText != PDFCourseRecord.weekRanges(baseline.weeks), save: save) {
            Section("课程信息") {
                TextField("课名", text: $record.title)
                TextField("教室", text: $record.room)
                TextField("教师", text: $record.teacher)
                TextField("校区", text: $record.campus)
            }
            Section {
                Picker("星期", selection: $record.weekday) {
                    ForEach(1...7, id: \.self) { Text("周" + SchoolCalendar.weekdays[$0 - 1]).tag($0) }
                }
                let limit = max(term.periods.count, record.lastPeriod)
                Picker("开始节次", selection: $record.firstPeriod) {
                    ForEach(1...limit, id: \.self) { Text("第 \($0) 节").tag($0) }
                }
                .onChange(of: record.firstPeriod) { record.lastPeriod = max(record.firstPeriod, record.lastPeriod) }
                Picker("结束节次", selection: $record.lastPeriod) {
                    ForEach(record.firstPeriod...max(record.firstPeriod, limit), id: \.self) { Text("第 \($0) 节").tag($0) }
                }
                TextField("周次，例如 1-4,6,8", text: $weekText)
                    .keyboardType(.numbersAndPunctuation)
                    .accessibilityIdentifier("pdf-week-edit")
            } header: {
                Text("星期、节次与周次")
            } footer: {
                if record.weeks.isEmpty { Text("PDF 原文：\(record.weekLabel)") }
                Text("可输入连续周次或单独周次，用逗号隔开。")
            }
        }
    }

    private func save() -> Bool {
        guard let weeks else { return false }
        record.title = record.title.cleaned
        record.room = record.room.cleaned
        record.teacher = record.teacher.cleaned
        record.campus = record.campus.cleaned
        record.weeks = weeks
        record.weekLabel = PDFCourseRecord.weekRanges(weeks)
        onSave(record)
        return true
    }
}

private struct PDFBatchEdit: Identifiable {
    let id = UUID()
    let ids: Set<UUID>
}

private func pdfWeekInput(_ text: String) -> Set<Int>? {
    let normalized = text.replacingOccurrences(of: "、", with: ",")
        .replacingOccurrences(of: "，", with: ",")
        .replacingOccurrences(of: "–", with: "-")
    let segments = normalized.components(separatedBy: ",").map { $0.cleaned + "周" }
    return TimetablePDF.parseWeeks(segments.joined(separator: ","))
}

private struct PDFBatchEditor: View {
    let count: Int
    let maximumWeek: Int
    let onSave: (String?, Set<Int>?) -> Bool
    @State private var changeRoom = false
    @State private var changeWeeks = false
    @State private var room = ""
    @State private var weekText = ""

    var body: some View {
        let weeks = changeWeeks ? pdfWeekInput(weekText) : nil
        let validWeeks = !changeWeeks || weeks?.allSatisfy { (1...maximumWeek).contains($0) } == true
        EditorFrame(title: "批量校对", valid: (changeRoom || changeWeeks) && validWeeks,
                    hasChanges: changeRoom || changeWeeks,
                    save: { onSave(changeRoom ? room.cleaned : nil, weeks) }) {
            Section {
                Toggle("修改教室", isOn: $changeRoom)
                if changeRoom { TextField("教室，留空可清除", text: $room) }
                Toggle("修改周次", isOn: $changeWeeks)
                if changeWeeks {
                    TextField("例如 1-4,6,8", text: $weekText)
                        .keyboardType(.numbersAndPunctuation)
                }
            } footer: {
                Text("应用到当前显示且勾选的 \(count) 条排课。可填第 1–\(maximumWeek) 周。")
            }
            .tint(AppTheme().accent)
        }
    }
}

private struct PDFWeekPreview: View {
    let term: Term
    let plan: PDFImportPlan
    @State private var week = 1

    var body: some View {
        let start = SchoolCalendar.add((week - 1) * 7, to: term.startDate)
        let days = (0..<7).map { SchoolCalendar.add($0, to: start) }
        let updated = Set(plan.updates.map(\.id))
        let added = Set(plan.courses.map(\.id))
        let events = days.map { plan.eventsByDate[$0] ?? [] }

        return VStack(spacing: 8) {
            Stepper("第 \(week) 周", value: $week, in: 1...term.weeks).padding(.horizontal)
            Text("深色边框是本次新增或更新的排课。").font(.caption).foregroundStyle(.secondary)
            ScrollView {
                Grid(alignment: .topLeading, horizontalSpacing: 2, verticalSpacing: 2) {
                    GridRow {
                        Text("节")
                        ForEach(SchoolCalendar.weekdays, id: \.self) { Text($0).fontWeight(.semibold) }
                    }
                    ForEach(term.periods) { period in
                        GridRow {
                            Text("\(period.number)").frame(width: 22)
                            ForEach(events.indices, id: \.self) { index in
                                VStack(alignment: .leading, spacing: 2) {
                                    ForEach(events[index].filter { $0.first.number <= period.number && period.number <= $0.last.number }) { event in
                                        let changed = added.contains(event.course.id) || updated.contains(event.course.id)
                                        Text(event.first.number == period.number ? event.course.name : "·")
                                            .fontWeight(changed ? .semibold : .regular).lineLimit(3)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .padding(3)
                                            .background(event.course.tint.appFill, in: .rect(cornerRadius: 4))
                                            .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(changed ? Color.primary : .clear, lineWidth: 1) }
                                    }
                                }
                                .frame(maxWidth: .infinity, minHeight: 30, alignment: .topLeading)
                                .background(AppTheme().selection)
                            }
                        }
                    }
                }
                .font(.system(size: 10))
                .padding(.horizontal, 8)
            }
        }
        .navigationTitle("周课表预览")
        .navigationBarTitleDisplayMode(.inline)
    }
}
