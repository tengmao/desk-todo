import Foundation

struct SyncStamp: Codable, Comparable {
    let counter: Int64
    let deviceID: UUID

    static func < (left: Self, right: Self) -> Bool {
        if left.counter != right.counter { return left.counter < right.counter }
        return left.deviceID.uuidString < right.deviceID.uuidString
    }
}

struct SyncField<Value: Codable & Equatable>: Codable, Equatable {
    var value: Value
    var stamp: SyncStamp

    mutating func update(_ value: Value, at stamp: SyncStamp) {
        guard self.value != value else { return }
        self = SyncField(value: value, stamp: stamp)
    }

    mutating func merge(_ other: Self) {
        if stamp < other.stamp { self = other }
    }
}

struct LocalSyncTask {
    let title: String
    let createdAt: Date
    let completedAt: Date?
    let dueAt: Date?
    let position: Int
    let deletedAt: Date?
    let notes: String?
    let recurrence: RecurrenceRule?
    var events: [String: Date] = [:]
}

struct SyncedTask: Codable, Equatable {
    let createdAt: Date
    var title: SyncField<String>
    var completedAt: SyncField<Date?>
    // A missing field is an older sync file. A stamped nil is an explicit removal.
    var dueAt: SyncField<Date?>?
    // Independent from edits/completion so an offline edit cannot restore trash.
    var deletedAt: SyncField<Date?>?
    var notes: SyncField<String?>?
    var recurrence: SyncField<RecurrenceRule?>?
    var position: SyncField<Int>
    var events: [String: Date]

    init(_ task: LocalSyncTask, stamp: SyncStamp) {
        createdAt = task.createdAt
        title = SyncField(value: task.title, stamp: stamp)
        completedAt = SyncField(value: task.completedAt, stamp: stamp)
        dueAt = task.dueAt.map { SyncField(value: $0, stamp: stamp) }
        deletedAt = task.deletedAt.map { SyncField(value: $0, stamp: stamp) }
        notes = task.notes.map { SyncField(value: $0, stamp: stamp) }
        recurrence = task.recurrence.map { SyncField(value: $0, stamp: stamp) }
        position = SyncField(value: task.position, stamp: stamp)
        events = task.events
    }

    mutating func capture(_ task: LocalSyncTask, stamp: SyncStamp) {
        title.update(task.title, at: stamp)
        completedAt.update(task.completedAt, at: stamp)
        if dueAt != nil {
            dueAt?.update(task.dueAt, at: stamp)
        } else if let date = task.dueAt {
            dueAt = SyncField(value: date, stamp: stamp)
        }
        if deletedAt != nil {
            deletedAt?.update(task.deletedAt, at: stamp)
        } else if let date = task.deletedAt {
            deletedAt = SyncField(value: date, stamp: stamp)
        }
        if notes != nil {
            notes?.update(task.notes, at: stamp)
        } else if let text = task.notes {
            notes = SyncField(value: text, stamp: stamp)
        }
        if recurrence != nil {
            recurrence?.update(task.recurrence, at: stamp)
        } else if let rule = task.recurrence {
            recurrence = SyncField(value: rule, stamp: stamp)
        }
        position.update(task.position, at: stamp)
        events.merge(task.events, uniquingKeysWith: min)
    }

    mutating func merge(_ other: Self) {
        title.merge(other.title)
        completedAt.merge(other.completedAt)
        if let remoteDue = other.dueAt, dueAt.map({ $0.stamp < remoteDue.stamp }) ?? true {
            dueAt = remoteDue
        }
        if let remoteDeletion = other.deletedAt, deletedAt.map({ $0.stamp < remoteDeletion.stamp }) ?? true {
            deletedAt = remoteDeletion
        }
        if let remoteNotes = other.notes, notes.map({ $0.stamp < remoteNotes.stamp }) ?? true {
            notes = remoteNotes
        }
        if let remoteRecurrence = other.recurrence, recurrence.map({ $0.stamp < remoteRecurrence.stamp }) ?? true {
            recurrence = remoteRecurrence
        }
        position.merge(other.position)
        events.merge(other.events, uniquingKeysWith: min)
    }
}

enum SyncRecord: Codable, Equatable {
    case task(SyncedTask)
    // Automatic cleanup only removes this deletion generation; later restores can still arrive.
    case expired(SyncStamp)
    case deleted

    func merged(with other: Self) -> Self {
        switch (self, other) {
        case (.task(var task), .task(let otherTask)):
            task.merge(otherTask)
            return .task(task)
        case (.expired(let expiry), .task(let task)), (.task(let task), .expired(let expiry)):
            if let deletion = task.deletedAt, expiry < deletion.stamp {
                return .task(task)
            }
            return .expired(expiry)
        case (.expired(let left), .expired(let right)):
            return .expired(max(left, right))
        case (.deleted, _), (_, .deleted):
            return .deleted
        }
    }
}

struct SyncState: Codable, Equatable {
    var deviceID: UUID
    var clock: Int64 = 0
    var records: [String: SyncRecord] = [:]

    mutating func capture(_ tasks: [String: LocalSyncTask]) {
        let stamp = SyncStamp(counter: clock + 1, deviceID: deviceID)
        var updated = records
        for key in records.keys where tasks[key] == nil {
            if case .task? = records[key] { updated[key] = .deleted }
        }
        for (key, task) in tasks {
            switch records[key] {
            case .task(var stored):
                stored.capture(task, stamp: stamp)
                updated[key] = .task(stored)
            case .deleted, .expired:
                break
            case nil:
                updated[key] = .task(SyncedTask(task, stamp: stamp))
            }
        }
        guard updated != records else { return }
        clock = stamp.counter
        records = updated
    }

    mutating func merge(_ other: Self) {
        clock = max(clock, other.clock)
        records.merge(other.records) { $0.merged(with: $1) }
    }
}
