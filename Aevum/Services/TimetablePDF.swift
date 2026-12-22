import Foundation
import PDFKit

struct TimetablePDF: Identifiable {
    let id = UUID()
    let termName: String
    let records: [PDFCourseRecord]
    let warnings: [String]

    static let maximumBytes = 25_000_000
    private static let sizeError = ScheduleIssue.message("课表 PDF 超过 25 MB，请只导出需要的学期或压缩后重试。")

    private static func readBytes(_ url: URL) throws -> Data {
        guard url.isFileURL else {
            throw ScheduleIssue.message("只能导入 PDF 文件。请从教务系统导出 PDF 后重新选择。")
        }
        let metadata = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard metadata.isRegularFile != false else {
            throw ScheduleIssue.message("所选项目不是普通文件，请重新选择课表 PDF。")
        }
        if let size = metadata.fileSize, size > maximumBytes { throw sizeError }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let size = try handle.seekToEnd()
        guard size > 0 else { throw ScheduleIssue.message("所选 PDF 为空，请重新下载。") }
        guard size <= UInt64(maximumBytes) else { throw sizeError }
        try handle.seek(toOffset: 0)
        var bytes = Data()
        bytes.reserveCapacity(Int(size))
        // Bound the actual read too, in case a provider changes the file after inspection.
        while true {
            try Task.checkCancellation()
            let limit = min(256 * 1024, maximumBytes + 1 - bytes.count)
            guard let block = try handle.read(upToCount: limit), !block.isEmpty else { break }
            bytes.append(block)
            guard bytes.count <= maximumBytes else { throw sizeError }
            if bytes.count >= 5, !bytes.starts(with: "%PDF-".utf8) {
                throw ScheduleIssue.message("文件内容不是有效 PDF，请检查是否下载了登录页或其他格式。")
            }
        }
        guard bytes.count == Int(size), bytes.count >= 5 else {
            throw ScheduleIssue.message("PDF 不完整或正在同步，请等待下载完成后重试。")
        }
        return bytes
    }

    static func stagePaste(_ source: URL) throws -> URL {
        let data = try readBytes(source)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("课表-" + UUID().uuidString + ".pdf")
        try data.write(to: url, options: [.atomic, .completeFileProtection])
        return url
    }

    @concurrent static func load(_ url: URL) async throws -> TimetablePDF {
        try read(url)
    }

    static func read(_ url: URL) throws -> TimetablePDF {
        try Task.checkCancellation()
        let accessible = url.startAccessingSecurityScopedResource()
        defer { if accessible { url.stopAccessingSecurityScopedResource() } }
        let bytes: Data
        do {
            guard url.isFileURL else { throw ScheduleIssue.message("请选择本机或「文件」中的 PDF。") }
            var coordinationError: NSError?
            var result: Result<Data, Error>?
            NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &coordinationError) { resolved in
                result = Result { try readBytes(resolved) }
            }
            if let result {
                bytes = try result.get()
            } else {
                // Some local providers cannot coordinate but still grant a readable file URL.
                try Task.checkCancellation()
                bytes = try readBytes(url)
            }
        } catch let issue as ScheduleIssue {
            throw issue
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw ScheduleIssue.message("无法读取所选文件。请确认 PDF 已下载到「文件」App，再重新选择。")
        }
        try Task.checkCancellation()
        guard let document = PDFDocument(data: bytes) else {
            throw ScheduleIssue.message("无法打开此 PDF。请检查文件是否完整，或重新导出。")
        }
        guard !document.isLocked else {
            throw ScheduleIssue.message("此 PDF 设置了密码。请导出可直接打开的课表文件。")
        }
        guard (1...32).contains(document.pageCount) else {
            throw ScheduleIssue.message("请导出包含 1 至 32 页的单学期课表 PDF。")
        }
        guard let first = document.page(at: 0), let firstText = first.string, !firstText.cleaned.isEmpty else {
            throw ScheduleIssue.message("此 PDF 没有可读取的文字层，可能是扫描件。请选择教务系统直接导出的课表 PDF。")
        }
        let titles = SchoolCalendar.weekdays.map { "星期" + $0 }
        let headings = try titles.compactMap { title -> CGRect? in
            try Task.checkCancellation()
            let range = (firstText as NSString).range(of: title)
            guard range.location != NSNotFound else { return nil }
            return first.selection(for: range)?.bounds(for: first)
        }
        guard headings.count == 7, let head = headings.first, let tail = headings.last else {
            throw ScheduleIssue.message("没找到完整的星期一到星期日。请使用山中医教务系统导出的完整课表。")
        }
        let alongY = abs(tail.midY - head.midY) > abs(tail.midX - head.midX)
        let positions = headings.map { alongY ? $0.midY : $0.midX }
        let step = (positions[6] - positions[0]) / 6
        guard abs(step) > 20, positions.indices.allSatisfy({ abs(positions[$0] - positions[0] - CGFloat($0) * step) < abs(step) * 0.15 }) else {
            throw ScheduleIssue.message("PDF 的星期列无法对齐，请检查文件版式。")
        }
        let mediaBox = first.bounds(for: .mediaBox)
        var warnings: [String] = []
        var remainingText = 500_000
        let pages = try (0..<document.pageCount).compactMap { index -> PDFPage? in
            try Task.checkCancellation()
            guard let page = document.page(at: index), page.bounds(for: .mediaBox) == mediaBox,
                  page.rotation == first.rotation, !(page.string ?? "").cleaned.isEmpty else {
                warnings.append("第 \(index + 1) 页的尺寸、方向或文字层无法匹配，请对照原 PDF 手动补录该页。")
                return nil
            }
            remainingText -= page.numberOfCharacters
            guard remainingText >= 0 else {
                throw ScheduleIssue.message("PDF 文字过多，请单独导出课表页后重试。")
            }
            return page
        }

        var records: [PDFCourseRecord] = []
        for (index, center) in positions.enumerated() {
            let heading = titles[index]
            let half = abs(step) / 2
            let rectangle = alongY
                ? CGRect(x: mediaBox.minX, y: center - half, width: mediaBox.width, height: abs(step))
                : CGRect(x: center - half, y: mediaBox.minY, width: abs(step), height: mediaBox.height)
            let column = try pages.enumerated().map { pageIndex, page in
                try Task.checkCancellation()
                let text = page.selection(for: rectangle)?.string ?? ""
                let afterHeader = pageIndex == 0 ? text.range(of: heading).map { String(text[$0.upperBound...]) } : nil
                return afterHeader ?? text
            }.joined()
            let parsed = try parseColumn(normalized(column), weekday: index + 1, limit: 500 - records.count)
            records.append(contentsOf: parsed.records)
            warnings.append(contentsOf: parsed.warnings)
        }
        guard !records.isEmpty else { throw ScheduleIssue.message("找到了课表网格，但没有读出可导入的排课记录。") }
        let normalizedHeader = normalized(firstText)
        let termName = normalizedHeader.firstMatch(of: #/([0-9]{4}-[0-9]{4})学年第([12])学期/#)
            .map { "\($0.1)学年第\($0.2)学期" } ?? "导入学期"
        return TimetablePDF(termName: termName, records: records, warnings: warnings)
    }

    // PDFKit may insert line breaks inside both names and field labels when a column wraps.
    private static func normalized(_ source: String) -> String {
        source.replacingOccurrences(of: #"\s+"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "（", with: "(")
            .replacingOccurrences(of: "）", with: ")")
            .replacingOccurrences(of: "：", with: ":")
            .replacingOccurrences(of: "，", with: ",")
            .replacingOccurrences(of: #"[-－–—]"#, with: "-", options: .regularExpression)
    }

    private static func parseColumn(_ text: String, weekday: Int, limit: Int) throws -> (records: [PDFCourseRecord], warnings: [String]) {
        let markers = Array(text.matches(of: #/\(([0-9]{1,2})(?:-([0-9]{1,2}))?节\)/#))
        var records: [PDFCourseRecord] = []
        var warnings: [String] = []
        let day = "周" + SchoolCalendar.weekdays[weekday - 1]
        guard markers.count <= limit else {
            throw ScheduleIssue.message("排课超过 500 条，请按学期或班级分开导入。")
        }
        for (index, marker) in markers.enumerated() {
            try Task.checkCancellation()
            let before = index == 0 ? text.startIndex : markers[index - 1].range.upperBound
            let after = index + 1 == markers.count ? text.endIndex : markers[index + 1].range.lowerBound
            let prefix = text[before..<marker.range.lowerBound]
            let credits = prefix.matches(of: #/学分:[0-9]+(?:\.[0-9]+)?/#).last
            let rawTitle = String(prefix[(credits?.range.upperBound ?? prefix.startIndex)...])
            let category = rawTitle.hasSuffix("★") ? "实验（实训）" : (rawTitle.hasSuffix("☆") ? "理论" : "")
            let title = rawTitle.trimmingCharacters(in: CharacterSet(charactersIn: "☆★"))
            let body = text[marker.range.upperBound..<after]
            guard (index == 0 || credits != nil), !title.isEmpty, title.count <= 100, !title.contains("/"),
                  let first = Int(marker.1), let last = Int(marker.2 ?? marker.1),
                  1...24 ~= first, first...24 ~= last,
                  let fields = body.prefixMatch(of: #/([^\/]+)\/校区:([^\/]*)\/场地:([^\/]*)\/教师:([^\/]*)(?:\/|$)/#) else {
                warnings.append("\(day)第 \(index + 1) 条排课记录无法完整读取。")
                continue
            }
            let weeks = parseWeeks(String(fields.1)) ?? []
            records.append(PDFCourseRecord(title: title, weekday: weekday, firstPeriod: first, lastPeriod: last,
                                           weeks: weeks, weekLabel: String(fields.1), campus: String(fields.2),
                                           room: String(fields.3), teacher: String(fields.4), category: category))
        }
        let campusCount = text.ranges(of: "/校区:").count
        if campusCount > markers.count { warnings.append("\(day)还有 \(campusCount - markers.count) 条节次格式未识别。") }
        return (records, warnings)
    }

    static func parseWeeks(_ source: String) -> Set<Int>? {
        var result = Set<Int>()
        let segments = source.split(separator: ",", omittingEmptySubsequences: false)
        for segment in segments {
            guard let match = segment.wholeMatch(of: #/第?([0-9]{1,2})(?:-([0-9]{1,2}))?周(?:\((单|双)(?:周)?\))?/#),
                  let first = Int(match.1), let last = Int(match.2 ?? match.1),
                  1...52 ~= first, first...52 ~= last else { return nil }
            let weeks = first...last
            switch match.3 {
            case "单": result.formUnion(weeks.filter { !$0.isMultiple(of: 2) })
            case "双": result.formUnion(weeks.filter { $0.isMultiple(of: 2) })
            default: result.formUnion(weeks)
            }
        }
        return result.isEmpty ? nil : result
    }
}

struct PDFCourseRecord: Identifiable, Equatable {
    let id = UUID()
    var title: String
    var weekday: Int
    var firstPeriod: Int
    var lastPeriod: Int
    var weeks: Set<Int>
    var weekLabel: String
    var campus: String
    var room: String
    var teacher: String
    let category: String

    func fits(_ term: Term) -> Bool {
        !title.cleaned.isEmpty && (1...7).contains(weekday) && firstPeriod > 0
            && firstPeriod <= lastPeriod && lastPeriod <= term.periods.count
            && !weeks.isEmpty && weeks.allSatisfy { $0 >= 1 && $0 <= term.weeks }
    }

    func course(in term: Term, tint: CourseTint) -> Course {
        let details = [campus.isEmpty ? "" : "校区：\(campus)", category].filter { !$0.isEmpty }
        return Course(id: id, termID: term.id, name: title, room: room, teacher: teacher,
                      note: details.joined(separator: "\n"), tint: tint, weekday: weekday,
                      firstPeriod: firstPeriod, lastPeriod: lastPeriod, pattern: .selected,
                      firstWeek: 1, lastWeek: term.weeks, selectedWeeks: weeks)
    }

    func applying(to existing: Course, in term: Term) -> Course {
        let imported = course(in: term, tint: existing.tint)
        var result = existing
        result.name = imported.name
        result.room = imported.room
        result.teacher = imported.teacher
        let notes = existing.note.split(separator: "\n").filter {
            !$0.hasPrefix("校区：") && $0 != "理论" && $0 != "实验（实训）"
        }
        result.note = ([imported.note] + notes.map(String.init)).filter { !$0.isEmpty }.joined(separator: "\n")
        result.weekday = imported.weekday
        result.firstPeriod = imported.firstPeriod
        result.lastPeriod = imported.lastPeriod
        result.pattern = imported.pattern
        result.firstWeek = imported.firstWeek
        result.lastWeek = imported.lastWeek
        result.selectedWeeks = imported.selectedWeeks
        return result
    }

    static func weekRanges(_ weeks: Set<Int>) -> String {
        var ranges: [ClosedRange<Int>] = []
        for week in weeks.sorted() {
            if let last = ranges.last, last.upperBound + 1 == week {
                ranges[ranges.count - 1] = last.lowerBound...week
            } else {
                ranges.append(week...week)
            }
        }
        return ranges.map { $0.count == 1 ? "\($0.lowerBound)" : "\($0.lowerBound)–\($0.upperBound)" }
            .joined(separator: "、")
    }

    static func sameSchedule(_ lhs: Course, _ rhs: Course, in term: Term) -> Bool {
        guard lhs.termID == rhs.termID, lhs.name == rhs.name, lhs.weekday == rhs.weekday,
              lhs.firstPeriod == rhs.firstPeriod, lhs.lastPeriod == rhs.lastPeriod,
              lhs.room == rhs.room, lhs.teacher == rhs.teacher else { return false }
        let leftCampus = lhs.note.split(separator: "\n").first { $0.hasPrefix("校区：") }
        let rightCampus = rhs.note.split(separator: "\n").first { $0.hasPrefix("校区：") }
        if let leftCampus, let rightCampus, leftCampus != rightCampus { return false }
        return (1...term.weeks).allSatisfy { week in
            lhs.pattern.includes(week, first: lhs.firstWeek, last: lhs.lastWeek, selection: lhs.selectedWeeks)
                == rhs.pattern.includes(week, first: rhs.firstWeek, last: rhs.lastWeek, selection: rhs.selectedWeeks)
        }
    }
}

enum PDFImportChoice: Hashable {
    case add
    case update(UUID)
}

struct PDFImportPlan {
    let courses: [Course]
    let updates: [Course]
    let duplicates: Set<UUID>
    let incompatible: Set<UUID>
    let unresolved: Set<UUID>
    let candidates: [UUID: [Course]]
    let conflicts: [UUID: [String: Set<Int>]]

    let eventsByDate: [Date: [CourseOccurrence]]
    var count: Int { courses.count + updates.count }

    init(records: [PDFCourseRecord], selecting selection: Set<UUID>, choices: [UUID: PDFImportChoice] = [:],
         destination term: Term, data: AevumData) {
        var cache = PDFConflictCache()
        self.init(records: records, selecting: selection, choices: choices, destination: term,
                  data: data, cache: &cache, check: {})
    }

    fileprivate init(records: [PDFCourseRecord], selecting selection: Set<UUID>, choices: [UUID: PDFImportChoice],
                     destination term: Term, data: AevumData, cache: inout PDFConflictCache,
                     check: () throws -> Void) rethrows {
        let existing = data.courses.filter { $0.termID == term.id }
        let existingByTitle = Dictionary(grouping: existing, by: \.name)
        var unchanged = Set<UUID>()
        var matches = Set<UUID>()
        for record in records where record.fits(term) {
            try check()
            let incoming = record.course(in: term, tint: .green)
            for course in existingByTitle[record.title, default: []]
                where PDFCourseRecord.sameSchedule(course, incoming, in: term) {
                matches.insert(record.id)
                if selection.contains(record.id) { unchanged.insert(course.id) }
            }
        }
        var incomingByTitle: [String: [Course]] = [:]
        var accepted: [Course] = []
        var updatesByRecord: [UUID: Course] = [:]
        var updatedIDs = Set<UUID>()
        var duplicateIDs = Set<UUID>()
        var incompatibleIDs = Set<UUID>()
        var unresolvedIDs = Set<UUID>()
        var candidatesByRecord: [UUID: [Course]] = [:]
        for record in records {
            try check()
            guard record.fits(term) else {
                incompatibleIDs.insert(record.id)
                continue
            }
            var course = record.course(in: term, tint: .green)
            course.automaticTint = true
            let sameTitle = existingByTitle[record.title, default: []]
            if matches.contains(record.id) || incomingByTitle[record.title, default: []].contains(where: {
                PDFCourseRecord.sameSchedule($0, course, in: term)
            }) {
                duplicateIDs.insert(record.id)
                continue
            }
            let candidates = sameTitle.filter { !unchanged.contains($0.id) }
            if !candidates.isEmpty { candidatesByRecord[record.id] = candidates }
            guard selection.contains(record.id) else { continue }
            switch choices[record.id] {
            case .update(let id):
                if let previous = candidates.first(where: { $0.id == id }), updatedIDs.insert(id).inserted {
                    updatesByRecord[record.id] = record.applying(to: previous, in: term)
                } else {
                    unresolvedIDs.insert(record.id)
                }
            case .add:
                accepted.append(course)
            case nil:
                if candidates.isEmpty { accepted.append(course) }
                else { unresolvedIDs.insert(record.id) }
            }
            if !unresolvedIDs.contains(record.id) {
                incomingByTitle[record.title, default: []].append(course)
            }
        }

        let recordsByCourse = Dictionary(uniqueKeysWithValues: accepted.map { ($0.id, $0.id) }
                                         + updatesByRecord.map { ($0.value.id, $0.key) })
        let proposed = existing.filter { !updatedIDs.contains($0.id) } + accepted + updatesByRecord.values
        try cache.refresh(term: term, courses: proposed, changes: data.changes,
                          records: recordsByCourse, check: check)
        eventsByDate = cache.days
        courses = accepted
        updates = records.compactMap { updatesByRecord[$0.id] }
        duplicates = duplicateIDs
        incompatible = incompatibleIDs
        candidates = candidatesByRecord
        unresolved = unresolvedIDs
        conflicts = cache.overlaps
    }
}

struct PDFPreviewInput: Equatable {
    let records: [PDFCourseRecord]
    let selection: Set<UUID>
    let choices: [UUID: PDFImportChoice]
    let term: Term
    let data: AevumData

    init(records: [PDFCourseRecord], selection: Set<UUID>, choices: [UUID: PDFImportChoice],
         term: Term, data: AevumData) {
        self.records = records
        self.selection = selection
        self.choices = choices
        self.term = term
        self.data = AevumData(courses: data.courses, changes: data.changes)
    }
}

actor PDFPreviewPlanner {
    private var cache = PDFConflictCache()

    func plan(_ input: PDFPreviewInput) throws -> PDFImportPlan {
        try Task.checkCancellation()
        // Publish the new cache atomically so a cancelled edit cannot leave stale conflicts.
        var next = cache
        let result = try PDFImportPlan(records: input.records, selecting: input.selection, choices: input.choices,
                                       destination: input.term, data: input.data, cache: &next,
                                       check: { try Task.checkCancellation() })
        try Task.checkCancellation()
        cache = next
        return result
    }
}

private struct PDFConflictCache {
    private struct Source: Equatable {
        let course: Course
        let changes: [CourseChange]
        let record: UUID?
    }
    private var term: Term?
    private var sources: [UUID: Source] = [:]
    private var dates: [UUID: Set<Date>] = [:]
    private(set) var days: [Date: [CourseOccurrence]] = [:]
    private var dayConflicts: [Date: [UUID: Set<String>]] = [:]
    private(set) var overlaps: [UUID: [String: Set<Int>]] = [:]

    mutating func refresh(term target: Term, courses: [Course], changes: [CourseChange],
                          records: [UUID: UUID], check: () throws -> Void) rethrows {
        var calendar = target
        calendar.name = ""
        if term != calendar {
            self = PDFConflictCache()
            term = calendar
        }
        let edits = Dictionary(grouping: changes, by: \.courseID)
        var next: [UUID: Source] = [:]
        for course in courses {
            next[course.id] = Source(course: course, changes: edits[course.id] ?? [], record: records[course.id])
        }
        let changed = Set(sources.keys).union(next.keys).filter { sources[$0] != next[$0] }
        guard !changed.isEmpty else { return }
        var affected = Set<Date>()
        for id in changed { affected.formUnion(dates.removeValue(forKey: id) ?? []) }
        for date in affected { days[date]?.removeAll { changed.contains($0.course.id) } }
        for id in changed {
            try check()
            guard let source = next[id] else { continue }
            let data = AevumData(terms: [target], courses: [source.course], changes: source.changes)
            for event in ScheduleEngine.occurrences(of: source.course, in: data) {
                dates[id, default: []].insert(event.date)
                days[event.date, default: []].append(event)
                affected.insert(event.date)
            }
        }
        sources = next
        // A change can affect both participants, even after a course moves to a different date.
        for date in affected {
            try check()
            dayConflicts[date] = nil
            guard var events = days[date], !events.isEmpty else { days[date] = nil; continue }
            events.sort { ($0.start, $0.end, $0.course.name, $0.id) < ($1.start, $1.end, $1.course.name, $1.id) }
            days[date] = events
            for index in events.indices {
                try check()
                let event = events[index]
                for other in events.dropFirst(index + 1) {
                    if other.start >= event.end { break }
                    if let id = records[event.course.id] {
                        dayConflicts[date, default: [:]][id, default: []].insert(Self.label(other))
                    }
                    if let id = records[other.course.id] {
                        dayConflicts[date, default: [:]][id, default: []].insert(Self.label(event))
                    }
                }
            }
        }
        overlaps.removeAll(keepingCapacity: true)
        for (date, conflicts) in dayConflicts {
            guard let week = target.week(on: date) else { continue }
            for (id, names) in conflicts {
                for name in names { overlaps[id, default: [:]][name, default: []].insert(week) }
            }
        }
    }

    private static func label(_ event: CourseOccurrence) -> String {
        event.course.name + (event.room.isEmpty ? "" : " · " + event.room)
    }
}
