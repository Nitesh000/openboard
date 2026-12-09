import Foundation
import OpenBoardCore

/// Which of a task's dates a date filter looks at.
enum DateField: String, CaseIterable, Identifiable {
    case due, updated, created, completed

    var id: Self { self }

    var title: String {
        switch self {
        case .due: "Due"
        case .updated: "Updated"
        case .created: "Created"
        case .completed: "Completed"
        }
    }

    var symbol: String {
        switch self {
        case .due: "calendar"
        case .updated: "pencil.circle"
        case .created: "plus.circle"
        case .completed: "checkmark.circle"
        }
    }
}

/// Work items narrowed to a range of days on one of their dates. Days are local `YYYY-MM-DD`, and a
/// range takes in both of its ends, like the agents' `updated_from` and `due_to` (`agent.rs`).
struct DateFilter: Equatable {
    var field: DateField
    var from: String?
    var to: String?
    /// Only tasks without a due date (`field` is `.due`).
    var withoutDate = false
    /// Leave out finished tasks: "overdue" means still open.
    var openOnly = false
    /// The quick pick this came from, for its checkmark and its name in the header; `nil` for a custom range.
    var preset: Preset?

    enum Preset: String, CaseIterable, Identifiable {
        case overdue, dueToday, dueThisWeek, dueNext30, noDueDate
        case updatedToday, updatedWeek, updatedMonth
        case createdToday, createdWeek, createdMonth
        case completedWeek, completedMonth

        var id: Self { self }

        var field: DateField {
            switch self {
            case .overdue, .dueToday, .dueThisWeek, .dueNext30, .noDueDate: .due
            case .updatedToday, .updatedWeek, .updatedMonth: .updated
            case .createdToday, .createdWeek, .createdMonth: .created
            case .completedWeek, .completedMonth: .completed
            }
        }

        var title: String {
            switch self {
            case .overdue: "Overdue"
            case .dueToday: "Due today"
            case .dueThisWeek: "Due in the next 7 days"
            case .dueNext30: "Due in the next 30 days"
            case .noDueDate: "No due date"
            case .updatedToday: "Updated today"
            case .updatedWeek: "Updated in the last 7 days"
            case .updatedMonth: "Updated in the last 30 days"
            case .createdToday: "Created today"
            case .createdWeek: "Created in the last 7 days"
            case .createdMonth: "Created in the last 30 days"
            case .completedWeek: "Completed in the last 7 days"
            case .completedMonth: "Completed in the last 30 days"
            }
        }

        /// The menu's shorter name, under its field's heading.
        var shortTitle: String {
            switch self {
            case .overdue: "Overdue"
            case .dueToday, .updatedToday, .createdToday: "Today"
            case .dueThisWeek: "Next 7 days"
            case .dueNext30: "Next 30 days"
            case .noDueDate: "No due date"
            case .updatedWeek, .createdWeek, .completedWeek: "Last 7 days"
            case .updatedMonth, .createdMonth, .completedMonth: "Last 30 days"
            }
        }

        static func presets(for field: DateField) -> [Preset] {
            allCases.filter { $0.field == field }
        }

        var filter: DateFilter {
            let day = Day.string(daysFromToday:)
            var filter = DateFilter(field: field, preset: self)
            switch self {
            case .overdue: (filter.to, filter.openOnly) = (day(-1), true)
            case .dueToday: (filter.from, filter.to) = (day(0), day(0))
            case .dueThisWeek: (filter.from, filter.to) = (day(0), day(6))
            case .dueNext30: (filter.from, filter.to) = (day(0), day(29))
            case .noDueDate: filter.withoutDate = true
            case .updatedToday, .createdToday: filter.from = day(0)
            case .updatedWeek, .createdWeek, .completedWeek: filter.from = day(-6)
            case .updatedMonth, .createdMonth, .completedMonth: filter.from = day(-29)
            }
            return filter
        }
    }

    init(field: DateField, from: String? = nil, to: String? = nil, preset: Preset? = nil) {
        self.field = field
        self.from = from
        self.to = to
        self.preset = preset
    }

    /// A custom range; either end may be open.
    static func range(_ field: DateField, from: String?, to: String?) -> DateFilter {
        if let from, let to, to < from {
            return DateFilter(field: field, from: to, to: from)
        }
        return DateFilter(field: field, from: from, to: to)
    }

    /// For the header chip: "Overdue", or "Updated Dec 1 – Dec 9".
    var title: String {
        if let preset { return preset.title }
        switch (from, to) {
        case let (from?, to?) where from == to: return "\(field.title) \(Day.label(for: from))"
        case let (from?, to?): return "\(field.title) \(Day.label(for: from)) – \(Day.label(for: to))"
        case let (from?, nil): return "\(field.title) from \(Day.label(for: from))"
        case let (nil, to?): return "\(field.title) until \(Day.label(for: to))"
        case (nil, nil): return field.title
        }
    }

    /// Bounds in milliseconds for the time stamps, worked out once per filter, not per task.
    private var startMillis: Int64? { from.flatMap(Day.startMillis(of:)) }
    private var endMillis: Int64? { to.flatMap { Day.startMillis(of: Day.string($0, plusDays: 1)) } }

    func matcher() -> (TaskItem) -> Bool {
        let (from, to, start, end) = (from, to, startMillis, endMillis)
        let within: (Int64?) -> Bool = { at in
            guard start != nil || end != nil else { return true }
            guard let at else { return false }
            return (start.map { at >= $0 } ?? true) && (end.map { at < $0 } ?? true)
        }
        let field = field
        let withoutDate = withoutDate
        let openOnly = openOnly
        return { task in
            if openOnly && task.status == .done { return false }
            switch field {
            case .due:
                if withoutDate { return task.dueDate == nil }
                guard from != nil || to != nil else { return true }
                guard let due = task.dueDate else { return false }
                return (from.map { due >= $0 } ?? true) && (to.map { due <= $0 } ?? true)
            case .created: return within(task.createdAt)
            case .updated: return within(task.updatedAt)
            case .completed: return within(task.completedAt)
            }
        }
    }
}

/// How work items are ordered in each lane of the board and the list (Display menu).
enum TaskSort: String, CaseIterable, Identifiable {
    case manual, oldest, newest, updated, due, priority

    var id: Self { self }

    var title: String {
        switch self {
        case .manual: "Manual"
        case .oldest: "Oldest first"
        case .newest: "Newest first"
        case .updated: "Recently updated"
        case .due: "Due date"
        case .priority: "Priority"
        }
    }

    /// Whether `a` goes before `b`. Every order but manual breaks ties by number, so it's total and a
    /// dragged card's landing slot can be worked out exactly.
    func areInIncreasingOrder(_ a: TaskItem, _ b: TaskItem) -> Bool {
        switch self {
        case .manual:
            return a.sortOrder < b.sortOrder
        case .oldest:
            return (a.createdAt, a.number) < (b.createdAt, b.number)
        case .newest:
            return (a.createdAt, a.number) > (b.createdAt, b.number)
        case .updated:
            return (a.updatedAt, a.number) > (b.updatedAt, b.number)
        case .due:
            let key = { (task: TaskItem) in
                (task.dueDate == nil ? 1 : 0, task.dueDate ?? "", task.dueTime == nil ? 1 : 0, task.dueTime ?? "")
            }
            let (ka, kb) = (key(a), key(b))
            if ka != kb { return ka < kb }
            return a.number < b.number
        case .priority:
            let (ra, rb) = (a.priority.rank, b.priority.rank)
            return ra != rb ? ra < rb : a.number < b.number
        }
    }

    func sorted(_ tasks: [TaskItem]) -> [TaskItem] {
        self == .manual ? tasks : tasks.sorted(by: areInIncreasingOrder)
    }
}

private extension Priority {
    /// Urgent first.
    var rank: Int {
        switch self {
        case .urgent: 0
        case .high: 1
        case .medium: 2
        case .low: 3
        case .noPriority: 4
        }
    }
}

/// Several work items from one title field: each line of a pasted or typed list becomes its own item,
/// like Asana. Bullets (`-`, `*`, `•`, `1.`, `1)`, `- [ ]`) and blank lines are dropped.
enum TaskTitles {
    static func split(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline)
            .map { strip(String($0)) }
            .filter { !$0.isEmpty }
    }

    private static func strip(_ line: String) -> String {
        var line = line.trimmingCharacters(in: .whitespaces)
        for marker in ["- [ ] ", "- [x] ", "- [X] ", "* [ ] ", "[ ] ", "- ", "* ", "+ ", "• ", "– ", "— "]
        where line.hasPrefix(marker) {
            line.removeFirst(marker.count)
            break
        }
        // A numbered list: "1. ", "12) ".
        if let end = line.firstIndex(where: { !$0.isNumber }), end != line.startIndex,
           [".", ")"].contains(line[end]) {
            let after = line.index(after: end)
            if after == line.endIndex || line[after] == " " {
                line = String(line[after...])
            }
        }
        return line.trimmingCharacters(in: .whitespaces)
    }
}
