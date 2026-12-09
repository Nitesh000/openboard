import OpenBoardCore
import SwiftUI

/// How much the calendar layout shows at once.
enum CalendarSpan: String, CaseIterable, Identifiable {
    case month, week

    var id: Self { self }

    var title: String {
        switch self {
        case .month: "Month"
        case .week: "Week"
        }
    }
}

/// The work items on their due dates, a month or a week at a time, with the undated ones in a tray
/// beside it. Click a work item to open it in the task panel, double-click for the large editor,
/// right-click for its menu. Drag one to another day to move its due date (its time stays), onto the
/// tray to clear it, or from the tray onto a day to schedule it. A day's + adds a work item due then.
/// The board's filters apply.
struct CalendarLayoutView: View {
    @Bindable var model: AppModel
    @AppStorage(SettingKey.calendarSpan) private var span: CalendarSpan = .month

    private var calendar: Calendar { .current }

    /// The days on screen: whole weeks covering the month, or the anchor's week.
    private var days: [Date] {
        let anchor = calendar.startOfDay(for: model.calendarAnchor)
        let first: Date
        let count: Int
        switch span {
        case .week:
            first = calendar.dateInterval(of: .weekOfYear, for: anchor)?.start ?? anchor
            count = 7
        case .month:
            let month = calendar.startOfMonth(for: anchor)
            first = calendar.dateInterval(of: .weekOfYear, for: month)?.start ?? month
            let end = calendar.date(byAdding: .month, value: 1, to: month) ?? month
            let span = calendar.dateComponents([.day], from: first, to: end).day ?? 35
            count = Int((Double(span) / 7).rounded(.up)) * 7
        }
        return (0..<count).compactMap { calendar.date(byAdding: .day, value: $0, to: first) }
    }

    /// The work items that pass the filters, by due day, timed ones in time order before the rest.
    private var byDay: [String: [TaskItem]] {
        Dictionary(grouping: model.tasks.filter { $0.dueDate != nil && model.matchesFilters($0) }, by: { $0.dueDate ?? "" })
            .mapValues { $0.sorted(by: TaskSort.due.areInIncreasingOrder) }
    }

    private var undated: [TaskItem] {
        model.tasks
            .filter { $0.dueDate == nil && $0.status != .done && model.matchesFilters($0) }
            .sorted(by: TaskSort.priority.areInIncreasingOrder)
    }

    var body: some View {
        let byDay = byDay
        let days = days
        VStack(alignment: .leading, spacing: 10) {
            header
            HStack(alignment: .top, spacing: 12) {
                VStack(spacing: 0) {
                    weekdayHeader(days.prefix(7))
                    switch span {
                    case .month:
                        VStack(spacing: 1) {
                            ForEach(0..<(days.count / 7), id: \.self) { row in
                                HStack(spacing: 1) {
                                    ForEach(days[(row * 7)..<(row * 7 + 7)], id: \.self) { day in
                                        CalendarDay(model: model, day: day, tasks: byDay[Day.string(from: day)] ?? [],
                                                    isWeek: false)
                                    }
                                }
                            }
                        }
                    case .week:
                        HStack(spacing: 1) {
                            ForEach(days, id: \.self) { day in
                                CalendarDay(model: model, day: day, tasks: byDay[Day.string(from: day)] ?? [], isWeek: true)
                            }
                        }
                    }
                }
                .background(.separator.opacity(0.5))
                .clipShape(RoundedRectangle(cornerRadius: Board.laneCorner, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Board.laneCorner, style: .continuous).strokeBorder(.separator))
                UndatedTray(model: model, tasks: undated)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var header: some View {
        HStack(spacing: 10) {
            Text(title)
                .font(.title3.weight(.semibold))
                .monospacedDigit()
            Spacer()
            GlassTabs(selection: $span, options: CalendarSpan.allCases.map { ($0, $0.title) })
                .frame(width: 150)
            HStack(spacing: 6) {
                Button { model.moveCalendar(by: -1) } label: { Image(systemName: "chevron.left") }
                    .glassButton(circle: true)
                    .help("Previous \(span.title.lowercased()) (⌃⌘←)")
                Button("Today") { model.calendarAnchor = .now }
                    .glassButton()
                    .help("Go to today (⌃⌘T)")
                Button { model.moveCalendar(by: 1) } label: { Image(systemName: "chevron.right") }
                    .glassButton(circle: true)
                    .help("Next \(span.title.lowercased()) (⌃⌘→)")
            }
            .controlSize(.small)
        }
    }

    private var title: String {
        let anchor = model.calendarAnchor
        switch span {
        case .month:
            return anchor.formatted(.dateTime.month(.wide).year())
        case .week:
            guard let first = days.first, let last = days.last else { return "" }
            let sameMonth = calendar.isDate(first, equalTo: last, toGranularity: .month)
            let start = first.formatted(.dateTime.month(.abbreviated).day())
            let end = sameMonth ? last.formatted(.dateTime.day()) : last.formatted(.dateTime.month(.abbreviated).day())
            return "\(start) – \(end), \(last.formatted(.dateTime.year()))"
        }
    }

    private func weekdayHeader(_ week: ArraySlice<Date>) -> some View {
        HStack(spacing: 1) {
            ForEach(Array(week), id: \.self) { day in
                Text(day.formatted(.dateTime.weekday(.abbreviated)))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(.background)
            }
        }
        .padding(.bottom, 1)
    }
}

extension AppModel {
    /// Moves the calendar a month or a week (Display's span) forward or back.
    func moveCalendar(by step: Int) {
        let span = defaults.choice(SettingKey.calendarSpan, default: CalendarSpan.month)
        let unit: Calendar.Component = span == .month ? .month : .weekOfYear
        calendarAnchor = Calendar.current.date(byAdding: unit, value: step, to: calendarAnchor) ?? calendarAnchor
    }

    /// Gives the work items `day` as their due date, keeping a time they have; `nil` clears it.
    func setDueDate(_ day: String?, ofTasks ids: [String]) {
        for id in ids {
            guard var task = tasks.first(where: { $0.id == id }), task.dueDate != day else { continue }
            task.dueDate = day
            if day == nil { task.dueTime = nil }
            save(task)
        }
    }

    var isShowingCalendar: Bool {
        defaults.choice(SettingKey.workLayout, default: WorkLayout.kanban) == .calendar
    }
}

/// One day: its number, a + to add a work item due then, and its work items. A month's day shows the
/// first few and a count of the rest, which opens that week.
private struct CalendarDay: View {
    let model: AppModel
    let day: Date
    let tasks: [TaskItem]
    let isWeek: Bool
    @AppStorage(SettingKey.calendarSpan) private var span: CalendarSpan = .month
    @ViewState private var isHovered = false
    @ViewState private var isTargeted = false

    private var calendar: Calendar { .current }
    private var isToday: Bool { calendar.isDateInToday(day) }
    private var isOtherMonth: Bool {
        !isWeek && !calendar.isDate(day, equalTo: model.calendarAnchor, toGranularity: .month)
    }
    private var shownCount: Int { isWeek ? tasks.count : 3 }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Text(day.formatted(.dateTime.day()))
                    .font(.system(size: 12, weight: isToday ? .bold : .medium).monospacedDigit())
                    .foregroundStyle(isToday ? AnyShapeStyle(.white) : isOtherMonth ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.primary))
                    .frame(minWidth: 22, minHeight: 22)
                    .background { if isToday { Circle().fill(.tint) } }
                Spacer(minLength: 0)
                if isHovered {
                    Button {
                        model.beginNewTask(due: Day.string(from: day))
                    } label: {
                        Image(systemName: "plus")
                    }
                    .glassButton(circle: true)
                    .controlSize(.mini)
                    .help("Add a work item due \(day.formatted(date: .abbreviated, time: .omitted))")
                }
            }
            if isWeek {
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(tasks, id: \.id) { CalendarTask(model: model, task: $0, isLarge: true) }
                    }
                }
                .scrollIndicators(.never)
            } else {
                ForEach(tasks.prefix(shownCount), id: \.id) { CalendarTask(model: model, task: $0, isLarge: false) }
                if tasks.count > shownCount {
                    Text("\(tasks.count - shownCount) more")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.leading, 4)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            model.calendarAnchor = day
                            span = .week
                        }
                        .help("Show this week")
                }
                Spacer(minLength: 0)
            }
        }
        .padding(5)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(isTargeted ? AnyShapeStyle(.tint.opacity(0.15)) : isOtherMonth ? AnyShapeStyle(.background.opacity(0.6)) : AnyShapeStyle(.background))
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .dropDestination(for: String.self) { ids, _ in
            model.setDueDate(Day.string(from: day), ofTasks: ids)
            return true
        } isTargeted: { isTargeted = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(day.formatted(date: .complete, time: .omitted))
    }
}

/// A work item in the calendar: type, time, title. Click selects, double-click opens the editor,
/// drag moves it to another day.
private struct CalendarTask: View {
    let model: AppModel
    let task: TaskItem
    let isLarge: Bool

    private var isSelected: Bool { model.selectedTaskID == task.id }
    private var isDone: Bool { task.status == .done }
    private var isOverdue: Bool { !isDone && task.dueDate.map { Day.isOverdue($0, time: task.dueTime) } == true }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            KindIcon(kind: task.kind, size: isLarge ? 14 : 12)
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 3 }
            if let time = task.dueTime.flatMap(Day.timeLabel) {
                Text(time)
                    .foregroundStyle(isOverdue ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                    .monospacedDigit()
            }
            Text(task.title)
                .strikethrough(isDone)
                .foregroundStyle(isDone ? .secondary : .primary)
                .lineLimit(isLarge ? 3 : 1)
            Spacer(minLength: 0)
        }
        .font(.system(size: isLarge ? 12 : 11, weight: .medium))
        .padding(.horizontal, 5)
        .padding(.vertical, isLarge ? 5 : 3)
        .background(
            RoundedRectangle(cornerRadius: Corner.chip, style: .continuous)
                .fill(isSelected ? AnyShapeStyle(.tint.opacity(0.25)) : AnyShapeStyle(task.kind.color.opacity(0.1)))
        )
        .overlay(alignment: .leading) {
            if isOverdue {
                RoundedRectangle(cornerRadius: 1).fill(.red).frame(width: 2).padding(.vertical, 2)
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: Corner.chip, style: .continuous))
        .onTapGesture(count: 2) { model.openInSheet(task) }
        .onTapGesture { model.selectedTaskID = task.id }
        .contextMenu { TaskMenu(model: model, task: task) }
        .draggable(task.id) {
            Text(task.title)
                .font(.system(size: 11, weight: .medium))
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(RoundedRectangle(cornerRadius: Corner.chip).fill(.background))
        }
        .help("\(model.identifier(of: task)) · \(task.title)")
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

/// The open work items with no due date. Drag one onto a day to schedule it; drag a scheduled one
/// here to clear its date.
private struct UndatedTray: View {
    let model: AppModel
    let tasks: [TaskItem]
    @ViewState private var isTargeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("No due date", systemImage: "calendar.badge.minus")
                    .font(.callout.weight(.semibold))
                Spacer()
                Text("\(tasks.count)")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            if tasks.isEmpty {
                Text("Everything open has a date.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(tasks, id: \.id) { CalendarTask(model: model, task: $0, isLarge: true) }
                }
            }
            .scrollIndicators(.never)
            Text("Drag onto a day to schedule.")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(10)
        .frame(width: 230)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(
            RoundedRectangle(cornerRadius: Board.laneCorner, style: .continuous)
                .fill(isTargeted ? AnyShapeStyle(.tint.opacity(0.15)) : AnyShapeStyle(.quaternary.opacity(0.5)))
        )
        .dropDestination(for: String.self) { ids, _ in
            model.setDueDate(nil, ofTasks: ids)
            return true
        } isTargeted: { isTargeted = $0 }
    }
}
