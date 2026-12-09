import Foundation
import OpenBoardCore
import SwiftUI

extension TaskStatus {
    static let boardKinds: [TaskStatus] = [.todo, .doing, .done]

    var title: String {
        switch self {
        case .backlog: "Backlog"
        case .todo: "To Do"
        case .doing: "In Progress"
        case .done: "Done"
        }
    }

    var symbol: String {
        switch self {
        case .backlog: "circle.dashed"
        case .todo: "circle"
        case .doing: "circle.lefthalf.filled"
        case .done: "checkmark.circle.fill"
        }
    }

    var color: Color {
        switch self {
        case .backlog, .todo: .secondary
        case .doing: .orange
        case .done: .green
        }
    }
}

extension Error {
    var userMessage: String {
        guard let error = self as? CoreError else { return localizedDescription }
        return switch error {
        case .Storage(let message), .InvalidInput(let message), .Import(let message): message
        case .NotFound: "That item no longer exists."
        }
    }
}

/// Due dates cross into Rust as `YYYY-MM-DD` strings in the user's time zone.
enum Day {
    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    static var today: String {
        string(from: .now)
    }

    static func string(from date: Date) -> String {
        formatter.string(from: date)
    }

    static func date(from string: String?) -> Date? {
        string.flatMap(formatter.date(from:))
    }

    static func string(daysFromToday offset: Int) -> String {
        string(from: Calendar.current.date(byAdding: .day, value: offset, to: .now) ?? .now)
    }

    static func label(for day: String) -> String {
        switch day {
        case today: return "Today"
        case string(daysFromToday: 1): return "Tomorrow"
        case string(daysFromToday: -1): return "Yesterday"
        default:
            guard let date = date(from: day) else { return day }
            let sameYear = Calendar.current.isDate(date, equalTo: .now, toGranularity: .year)
            return sameYear
                ? date.formatted(.dateTime.month(.abbreviated).day())
                : date.formatted(.dateTime.month(.abbreviated).day().year())
        }
    }

    static func isOverdue(_ day: String) -> Bool {
        day < today
    }

    /// `day` moved by `days` (negative goes back).
    static func string(_ day: String, plusDays days: Int) -> String {
        guard let date = date(from: day), let moved = Calendar.current.date(byAdding: .day, value: days, to: date)
        else { return day }
        return string(from: moved)
    }

    /// Milliseconds at local midnight starting `day`.
    static func startMillis(of day: String) -> Int64? {
        date(from: day).map { Int64(Calendar.current.startOfDay(for: $0).timeIntervalSince1970 * 1000) }
    }

    /// A due date's label with its time, if it has one: "Today, 2:30 PM".
    static func label(for day: String, time: String?) -> String {
        guard let time, let shown = timeLabel(time) else { return label(for: day) }
        return "\(label(for: day)), \(shown)"
    }

    /// `14:30` in the user's clock style.
    static func timeLabel(_ time: String) -> String? {
        guard let date = dateAndTime(day: today, time: time) else { return nil }
        return date.formatted(date: .omitted, time: .shortened)
    }

    /// The moment `day` at `time` (`HH:MM`), local.
    static func dateAndTime(day: String, time: String?) -> Date? {
        guard let date = date(from: day) else { return nil }
        guard let time else { return date }
        let parts = time.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2 else { return nil }
        return Calendar.current.date(bySettingHour: parts[0], minute: parts[1], second: 0, of: date)
    }

    /// `HH:MM` for a moment's time of day.
    static func timeString(from date: Date) -> String {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    /// Past due: an earlier day, or today at a time that has gone by.
    static func isOverdue(_ day: String, time: String?) -> Bool {
        if day != today { return isOverdue(day) }
        guard let time, let moment = dateAndTime(day: day, time: time) else { return false }
        return moment < .now
    }
}

func counted(_ count: UInt32, _ noun: String) -> String {
    "\(count) \(noun)\(count == 1 ? "" : "s")"
}
