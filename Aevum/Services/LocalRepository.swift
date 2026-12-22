import CoreData
import CryptoKit
import Foundation

@MainActor
final class LocalRepository {
    private let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)

    init(coordinator: NSPersistentStoreCoordinator) {
        context.persistentStoreCoordinator = coordinator
    }

    nonisolated static func prepare() async throws -> (NSPersistentStoreCoordinator, AevumData) {
        try await Task.detached(priority: .userInitiated) {
            let coordinator = try makeCoordinator()
            let startupContext = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
            startupContext.persistentStoreCoordinator = coordinator
            let data = try startupContext.performAndWait {
                let object = try snapshot(in: startupContext)
                if let object {
                    guard let payload = object.value(forKey: "payload") as? Data else { throw DataValidation.invalid }
                    let saved = try LocalAttachments.read(payload, in: startupContext)
                    var migrated = saved.updatingDefaultPeriods()
                    ScheduleEngine.assignCourseColors(&migrated)
                    if migrated != saved { try write(migrated, to: object, in: startupContext) }
                    return migrated
                }
                let term = Term.initial()
                var initial = AevumData()
                initial.terms = [term]
                initial.settings.activeTermID = term.id
                try write(initial, to: nil, in: startupContext)
                return initial
            }
            return (coordinator, data)
        }.value
    }

    nonisolated static var scope: String {UserDefaults.standard.string(forKey:"accountScope") ?? ""}
    private nonisolated static var recoveryStoreKey:String {"aevum.recoveryStore"+scope}

    nonisolated static func recover(_ data: AevumData) async throws {
        let name = "Aevum-Recovered-\(UUID().uuidString).sqlite"
        try await Task.detached(priority: .userInitiated) {
            let coordinator = try makeCoordinator(recoveryName: name)
            let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
            context.persistentStoreCoordinator = coordinator
            try context.performAndWait { try write(data, to: nil, in: context) }
        }.value
        UserDefaults.standard.set(name, forKey: recoveryStoreKey)
    }

    private nonisolated static func makeCoordinator(recoveryName: String? = nil) throws -> NSPersistentStoreCoordinator {
        let payload = NSAttributeDescription()
        payload.name = "payload"
        payload.attributeType = .binaryDataAttributeType
        payload.isOptional = false
        payload.allowsExternalBinaryDataStorage = true
        let entity = NSEntityDescription()
        entity.name = "ScheduleDocument"
        entity.managedObjectClassName = NSStringFromClass(NSManagedObject.self)
        entity.properties = [payload]
        let model = NSManagedObjectModel()
        model.entities = [entity]
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)

        let folder = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                 appropriateFor: nil, create: true)
        let current = folder.appending(path: "Aevum"+scope+".sqlite")
        let legacy = folder.appending(path: "Dayline"+scope+".sqlite")
        let file = recoveryName ?? UserDefaults.standard.string(forKey: recoveryStoreKey)
        let url = file.map { folder.appending(path: $0) }
            ?? (FileManager.default.fileExists(atPath: legacy.path) ? legacy : current)
        _ = try coordinator.addPersistentStore(type: .sqlite, at: url)
        return coordinator
    }

    func save(_ data: AevumData) throws {
        let store = context
        try store.performAndWait {
            try Self.write(data, to: Self.snapshot(in: store), in: store)
        }
    }

    private nonisolated static func write(_ data: AevumData, to existing: NSManagedObject?,
                                          in context: NSManagedObjectContext) throws {
        let staged = try LocalAttachments.stage(data, in: context)
        let payload = staged.payload
        let object = existing ?? NSEntityDescription.insertNewObject(forEntityName: "ScheduleDocument", into: context)
        object.setValue(payload, forKey: "payload")
        do {
            try context.save()
            staged.collectUnused()
        } catch {
            context.rollback()
            throw error
        }
    }

    private nonisolated static func snapshot(in context: NSManagedObjectContext) throws -> NSManagedObject? {
        let request = NSFetchRequest<NSManagedObject>(entityName: "ScheduleDocument")
        request.fetchLimit = 1
        return try context.fetch(request).first
    }
}

// Local snapshots may reference immutable lecture files. Backups and restore
// points always go through SchedulePayload directly and remain self-contained.
private struct LocalAttachments {
    private static let header = Data("Aevum-local-1\n".utf8)
    let payload: Data
    let folder: URL
    let used: Set<String>

    static func directory(_ context: NSManagedObjectContext) throws -> URL {
        guard let url = context.persistentStoreCoordinator?.persistentStores.first?.url else {
            throw DataValidation.invalid
        }
        return url.appendingPathExtension("lectures")
    }

    private static func key(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    private static func map(_ input: AevumData, _ transform: (Data) throws -> Data) rethrows -> AevumData {
        func process(_ course: inout Course) throws {
            if let file = course.attachment {
                course.attachment = CourseAttachment(filename: file.filename, data: try transform(file.data))
            }
        }
        var output = input
        for i in output.courses.indices { try process(&output.courses[i]) }
        for i in output.trash.indices {
            if var course = output.trash[i].course {
                try process(&course)
                output.trash[i].course = course
            }
            if let semester = output.trash[i].semester {
                var courses = semester.courses
                for j in courses.indices { try process(&courses[j]) }
                output.trash[i].semester = DeletedTerm(term: semester.term, courses: courses, changes: semester.changes)
            }
        }
        return output
    }

    static func stage(_ schedule: AevumData, in context: NSManagedObjectContext) throws -> Self {
        let folder = try directory(context)
        var used = Set<String>()
        let lightweight = try map(schedule) { bytes in
            guard bytes.count <= CourseAttachment.maximumBytes else { throw DataValidation.invalid }
            let name = key(bytes)
            if used.insert(name).inserted {
                let url = folder.appendingPathComponent(name)
                if !FileManager.default.fileExists(atPath: url.path) {
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    try bytes.write(to: url, options: .atomic)
                }
            }
            return Data(name.utf8)
        }
        let encoded = try SchedulePayload.encode(lightweight)
        return Self(payload: used.isEmpty ? encoded : header + encoded, folder: folder, used: used)
    }

    static func read(_ payload: Data, in context: NSManagedObjectContext) throws -> AevumData {
        guard payload.starts(with: header) else { return try SchedulePayload.decode(payload) }
        let folder = try directory(context)
        let compact = try SchedulePayload.decode(Data(payload.dropFirst(header.count)))
        let result = try map(compact) { token in
            guard token.count == 64, token.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
            else { throw DataValidation.invalid }
            let name = String(decoding: token, as: UTF8.self)
            let bytes = try Data(contentsOf: folder.appendingPathComponent(name), options: .mappedIfSafe)
            guard bytes.count <= CourseAttachment.maximumBytes, key(bytes) == name else { throw DataValidation.invalid }
            return bytes
        }
        try DataValidation.check(result)
        return result
    }

    // Delete obsolete files only after Core Data commits the new references.
    func collectUnused() {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return }
        for name in names where name.count == 64 && !used.contains(name) {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }
}

struct SchedulePayload: Codable {
    static let version = 3
    let format: Int
    let schedule: AevumData
    let savedAt: Date?
    let appVersion: String?

    static func encode(_ data: AevumData) throws -> Data {
        let encoder = JSONEncoder()
        let grouped = data.trash.contains { $0.relatedTasks != nil || $0.retainedTasks != nil }
        let format = grouped ? version : (data.trash.contains { $0.semester != nil } ? 2 : 1)
        return try encoder.encode(SchedulePayload(format: format, schedule: data, savedAt: .now,
                                                  appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String))
    }

    static func decode(_ payload: Data) throws -> AevumData {
        try validatedArchive(payload).schedule
    }

    static func validatedArchive(_ payload: Data) throws -> Self {
        let archive = try JSONDecoder().decode(Self.self, from: payload)
        guard (1...version).contains(archive.format) else { throw DataValidation.version }
        try DataValidation.check(archive.schedule)
        return archive
    }
}

enum DataValidation: LocalizedError {
    case invalid, version, periodsInUse

    var errorDescription: String? {
        switch self {
        case .invalid: "数据结构无效，无法读取。"
        case .version: "此数据格式需要更新版本的 Aevum。"
        case .periodsInUse: "仍有课程或调课使用这些节次。请先修改对应安排。"
        }
    }

    static func check(_ data: AevumData) throws {
        let terms = Dictionary(grouping: data.terms, by: \.id)
        let courses = Dictionary(grouping: data.courses, by: \.id)
        let tasks = Dictionary(grouping: data.tasks, by: \.id)
        guard !terms.isEmpty, terms.values.allSatisfy({ $0.count == 1 }),
              courses.values.allSatisfy({ $0.count == 1 }), tasks.values.allSatisfy({ $0.count == 1 }),
              data.settings.activeTermID.map({ terms[$0] != nil }) ?? true,
              Set(data.changes.map(\.id)).count == data.changes.count,
              Set(data.trash.map(\.id)).count == data.trash.count else { throw Self.invalid }
        for term in data.terms {
            guard !term.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let day = SchoolCalendar.date(term.start), SchoolCalendar.weekday(day) == 1,
                  (term.dayOverrides ?? [:]).allSatisfy({ key, source in
                      SchoolCalendar.date(key) != nil && (source.isEmpty || (source != key && SchoolCalendar.date(source) != nil))
                  }),
                  (1...52).contains(term.weeks), (1...24).contains(term.periods.count),
                  term.periods.enumerated().allSatisfy({ $0.offset + 1 == $0.element.number
                      && (0..<1440).contains($0.element.start) && (1..<1440).contains($0.element.end)
                      && $0.element.start < $0.element.end }),
                  zip(term.periods, term.periods.dropFirst()).allSatisfy({ $0.end <= $1.start })
            else { throw Self.invalid }
        }
        for course in data.courses {
            guard let term = terms[course.termID]?.first, !course.name.isEmpty,
                  (1...7).contains(course.weekday), course.firstPeriod >= 1,
                  course.lastPeriod >= course.firstPeriod, course.lastPeriod <= term.periods.count,
                  course.firstWeek >= 1, course.lastWeek >= course.firstWeek, course.lastWeek <= term.weeks,
                  course.selectedWeeks.allSatisfy({ (course.firstWeek...course.lastWeek).contains($0) }),
                  course.pattern != .selected || !course.selectedWeeks.isEmpty,
                  course.attachment.map({ !$0.filename.isEmpty && $0.data.count <= CourseAttachment.maximumBytes }) ?? true,
                  course.reminder.map({ (0...120).contains($0) }) ?? true
            else { throw Self.invalid }
        }
        var originals = Set<String>()
        for change in data.changes {
            guard let course = courses[change.courseID]?.first, let term = terms[course.termID]?.first,
                  change.firstPeriod >= 1, change.lastPeriod >= change.firstPeriod,
                  change.lastPeriod <= term.periods.count,
                  SchoolCalendar.date(change.original) != nil, SchoolCalendar.date(change.destination) != nil,
                  change.kind == .extra || originals.insert(TaskOccurrence.key(change.courseID, change.original)).inserted
            else { throw Self.invalid }
        }
        for task in data.tasks {
            guard !task.title.isEmpty, SchoolCalendar.date(task.due) != nil,
                  task.weekdays.allSatisfy({ (1...7).contains($0) }),
                  task.repeatRule != .weekly || !task.weekdays.isEmpty,
                  (1...365).contains(task.interval),
                  task.time.map({ (0..<1440).contains($0) }) ?? true,
                  !task.notify || task.time != nil || task.courseLink?.originalDay != nil,
                  task.courseLink.map({ link in
                      (1...1440).contains(link.leadMinutes) && (link.originalDay.map {
                          SchoolCalendar.date($0) != nil && task.repeatRule == .none && !task.automaticCarry
                      } ?? true)
                  }) ?? true,
                  Set(task.subtasks.map(\.id)).count == task.subtasks.count else { throw Self.invalid }
        }
        for (key, value) in data.progress {
            let parts = key.split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count == 2, let id = UUID(uuidString: String(parts[0])), tasks[id] != nil,
                  SchoolCalendar.date(String(parts[1])) != nil,
                  value.destination.map({ SchoolCalendar.date($0) != nil }) ?? true,
                  value.completionTime.map({ (0..<1440).contains($0) }) ?? true
            else { throw Self.invalid }
        }
        for item in data.trash {
            let kinds = [item.course != nil, item.task != nil, item.semester != nil].filter { $0 }
            guard kinds.count == 1 else { throw Self.invalid }
            if let related = item.relatedTasks {
                guard item.course != nil || item.semester != nil else { throw Self.invalid }
                try check(AevumData(terms: [Term.initial()], tasks: related, progress: item.progress))
            }
            if let semester = item.semester {
                try check(AevumData(terms: [semester.term], courses: semester.courses, changes: semester.changes))
            }
        }
    }
}
