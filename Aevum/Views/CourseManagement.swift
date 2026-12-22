import SwiftUI

extension Term {
    func defaultWeek(_ date: Date) -> Int {
        week(on: date) ?? week(on: .now) ?? (date < startDate ? 1 : weeks)
    }
}

struct CourseGroups: View {
    let data: AevumData
    @State private var query = ""
    var body: some View {
        let termID = data.activeTerm?.id
        let rows = data.courses.filter { $0.termID == termID &&
            (query.isEmpty || [$0.name, $0.room, $0.teacher].contains { $0.localizedCaseInsensitiveContains(query) }) }
            .sorted { ($0.weekday, $0.firstPeriod, $0.name) < ($1.weekday, $1.firstPeriod, $1.name) }
        let groups = Dictionary(grouping: rows) { $0.name.trimmingCharacters(in: .whitespacesAndNewlines) }
        List {
            ForEach(groups.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }, id: \.self) { name in
                let group = groups[name] ?? []
                if group.count == 1, let course = group.first {
                    row(course, name: name)
                } else {
                    DisclosureGroup {
                        ForEach(group) { item in row(item, name: nil) }
                    } label: { LabeledContent(name, value: "\(group.count) 个安排") }
                }
            }
        }
        .overlay { if rows.isEmpty { ContentUnavailableView(query.isEmpty ? "当前学期还没有课程" : "没有匹配的课程", systemImage: "book.closed") } }
        .searchable(text: $query, prompt: "课程、教师或教室")
        .navigationTitle("课程管理")
    }

    private func row(_ course: Course, name: String?) -> some View {
        NavigationLink(value: SettingsDestination.course(course.id)) {
            VStack(alignment: .leading, spacing: 4) {
                if let name { Text(name) }
                Text("周\(SchoolCalendar.weekdays[course.weekday - 1]) · 第 \(course.firstPeriod)–\(course.lastPeriod) 节")
                    .font(.subheadline)
                let weeks = Set(ScheduleEngine.occurrences(of: course, in: data).compactMap { data.activeTerm?.week(on: $0.date) })
                Text(([weeks.isEmpty ? "暂无排课" : "第 \(PDFCourseRecord.weekRanges(weeks)) 周", course.teacher, course.room])
                    .filter { !$0.isEmpty }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

struct CourseRemoval: View {
    let model: AevumModel
    let course: Course
    let event: CourseOccurrence?
    let done: () -> Void
    @State private var choosing = false
    @State private var confirmAll = false
    @State private var picking = false
    @State private var marked = Set<String>()
    @State private var applySelection = false
    @State private var events: [CourseOccurrence] = []

    var body: some View {
        Button("删除课程", systemImage: "trash", role: .destructive) {
            events = ScheduleEngine.occurrences(of: course, in: model.data)
            choosing = true
        }
        .confirmationDialog("删除「\(course.name)」的哪些安排？", isPresented: $choosing, titleVisibility: .visible) {
            if let current = events.first(where: { $0.id == event?.id }) ?? (event == nil ? events.first { $0.startDate >= .now } : nil) {
                let date = current.date.chinese("M月d日") + " " + SchoolCalendar.clock(current.start)
                Button("仅 \(date)", role: .destructive) { remove([current]) }
                let future = events.filter { $0.startDate >= current.startDate }
                if future.count > 1 {
                    Button("从 \(date) 起的 \(future.count) 次", role: .destructive) { remove(future) }
                }
            }
            if !events.isEmpty {
                Button("选择具体日期…") {
                    marked = []
                    applySelection = false
                    picking = true
                }
            }
            Button("此安排的全部周次", role: .destructive) { confirmAll = true }
            Button("取消", role: .cancel) {}
        } message: {
            Text("不影响其他同名安排。单次及后续删除可在课程管理中恢复。")
        }
        .sheet(isPresented: $picking, onDismiss: {
            if applySelection {
                applySelection = false
                remove(events.filter { marked.contains($0.id) })
            }
        }) {
            NavigationStack {
                List(events, selection: $marked) { item in
                    let start = SchoolCalendar.clock(item.start)
                    Text(item.date.chinese("M月d日 EEEE") + " · " + start)
                }
                .environment(\.editMode, .constant(.active))
                .navigationTitle("选择删除日期")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { picking = false } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("删除 \(marked.count) 次", role: .destructive) {
                            applySelection = true
                            picking = false
                        }.disabled(marked.isEmpty)
                    }
                }
            }.presentationDetents([.large])
        }
        .alert("将此安排及其调课记录移到最近删除？", isPresented: $confirmAll) {
            let count = model.data.tasks.filter { $0.courseLink?.courseID == course.id }.count
            if count > 0 {
                Button("同时删除 \(count) 个关联待办", role: .destructive) {
                    if model.delete(course, includingTasks: true) { done() }
                }
            }
            Button(count > 0 ? "删除课程，保留待办" : "移到最近删除", role: .destructive) {
                if model.delete(course) { done() }
            }
            Button("取消", role: .cancel) {}
        } message: {
            if model.data.tasks.contains(where: { $0.courseLink?.courseID == course.id }) {
                Text("保留的待办会固定在当前截止时间。一起删除的待办可随课程恢复。")
            }
        }
    }

    private func remove(_ items: [CourseOccurrence]) {
        guard !items.isEmpty else { return }
        let ids = Set(items.map(\.id))
        if model.updateWithCheckpoint({ data in
            guard let index = data.courses.firstIndex(where: { $0.id == course.id }) else { return }
            data.courses[index].removedOccurrences = (data.courses[index].removedOccurrences ?? []).union(ids)
        }) { done() }
    }
}
