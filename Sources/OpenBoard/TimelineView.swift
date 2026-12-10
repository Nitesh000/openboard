import OpenBoardCore
import SwiftUI

/// How much time the timeline shows across its width.
enum TimelineScale: String, CaseIterable, Identifiable {
    case weeks, month, quarter

    var id: Self { self }

    var title: String {
        switch self {
        case .weeks: "2 Weeks"
        case .month: "Month"
        case .quarter: "Quarter"
        }
    }

    /// Days across the width, whole weeks.
    var dayCount: Int {
        switch self {
        case .weeks: 14
        case .month: 35
        case .quarter: 91
        }
    }

    /// Weeks shown before the anchor's week, so today isn't against the left edge.
    var leadWeeks: Int {
        switch self {
        case .weeks: 0
        case .month: 1
        case .quarter: 2
        }
    }

    /// Days ‹ and › move.
    var step: Int {
        switch self {
        case .weeks: 7
        case .month: 28
        case .quarter: 84
        }
    }
}

/// One day on the timeline, worked out once per draw.
struct TimelineDay {
    let date: Date
    let number: Int
    let weekday: String
    let isWeekend: Bool
    let isWeekStart: Bool

    var isMonthStart: Bool { number == 1 }
}

/// The days on screen. The views below only see day numbers counted from its first day.
struct TimelineWindow {
    let calendar: Calendar
    let start: Date
    let days: [TimelineDay]
    /// Today's place, when it is on screen.
    let today: Int?

    init(anchor: Date, scale: TimelineScale, calendar: Calendar = .current) {
        self.calendar = calendar
        let anchorDay = calendar.startOfDay(for: anchor)
        let week = calendar.dateInterval(of: .weekOfYear, for: anchorDay)?.start ?? anchorDay
        start = calendar.date(byAdding: .day, value: -7 * scale.leadWeeks, to: week) ?? week
        let symbols = calendar.shortWeekdaySymbols
        var days: [TimelineDay] = []
        days.reserveCapacity(scale.dayCount)
        for offset in 0..<scale.dayCount {
            guard let date = calendar.date(byAdding: .day, value: offset, to: start) else { break }
            let parts = calendar.dateComponents([.day, .weekday], from: date)
            let weekday = parts.weekday ?? 1
            days.append(TimelineDay(
                date: date, number: parts.day ?? 1, weekday: symbols[(weekday - 1) % symbols.count],
                isWeekend: calendar.isDateInWeekend(date), isWeekStart: weekday == calendar.firstWeekday
            ))
        }
        self.days = days
        let todayIndex = calendar.dateComponents([.day], from: start, to: calendar.startOfDay(for: .now)).day ?? -1
        today = days.indices.contains(todayIndex) ? todayIndex : nil
    }

    var count: Int { days.count }

    /// The day's place: 0 is the first day on screen; it can fall before or after the window.
    func index(of date: Date) -> Int {
        calendar.dateComponents([.day], from: start, to: calendar.startOfDay(for: date)).day ?? 0
    }

    func index(ofDay day: String) -> Int? {
        Day.date(from: day).map(index(of:))
    }

    var title: String {
        guard let first = days.first?.date, let last = days.last?.date else { return "" }
        let sameYear = calendar.isDate(first, equalTo: last, toGranularity: .year)
        let start = sameYear
            ? first.formatted(.dateTime.month(.abbreviated).day())
            : first.formatted(.dateTime.month(.abbreviated).day().year())
        return "\(start) – \(last.formatted(.dateTime.month(.abbreviated).day().year()))"
    }
}

/// A work item's bar, from the day it was made to its due date. Without a due date an open item
/// runs to today and a done one to the day it was done.
struct TimelineItem: Identifiable {
    let task: TaskItem
    let start: Int
    let end: Int
    let startDay: String
    /// The day the bar ends on, which dragging moves.
    let endDay: String
    let isOverdue: Bool

    var id: String { task.id }
    var hasDue: Bool { task.dueDate != nil }

    init(task: TaskItem, window: TimelineWindow) {
        self.task = task
        let created = Date(timeIntervalSince1970: Double(task.createdAt) / 1000)
        let endDay = task.dueDate
            ?? task.completedAt.map { Day.string(from: Date(timeIntervalSince1970: Double($0) / 1000)) }
            ?? Day.today
        let createdIndex = window.index(of: created)
        let end = window.index(ofDay: endDay) ?? createdIndex
        // A due date before the day it was made: the bar is that one day.
        start = min(createdIndex, end)
        self.end = end
        startDay = createdIndex <= end ? Day.string(from: created) : endDay
        self.endDay = endDay
        isOverdue = task.status != .done && task.dueDate.map { Day.isOverdue($0, time: task.dueTime) } == true
    }
}

private struct TimelineSection: Identifiable {
    let lane: Lane
    let items: [TimelineItem]
    var id: String { lane.id }
}

/// The work items as bars over the days, one row each, by lane. Click a bar to open it in the task
/// panel, double-click for the large editor, right-click for its menu, drag it sideways to move its
/// due date (its time stays). Bars before or after the days on screen show at the edge; click one to
/// go to it. The board's filters, sort, and done window apply. Everything that depends on the date
/// is worked out once per draw, the grid and ruler are two `Canvas`es, and rows are lazy, so a long
/// project stays light.
struct TimelineLayoutView: View {
    let model: AppModel
    @AppStorage(SettingKey.timelineScale) private var scale: TimelineScale = .month
    @AppStorage(SettingKey.doneWindow) private var doneWindow: DoneWindow = .month
    @AppStorage(SettingKey.taskSort) private var sort: TaskSort = .manual

    var body: some View {
        let window = TimelineWindow(anchor: model.timelineAnchor, scale: scale)
        let sections = model.lanes.map { lane in
            TimelineSection(lane: lane, items: model.visibleTasks(in: lane, doneCutoff: doneWindow.cutoffMillis, sort: sort)
                .map { TimelineItem(task: $0, window: window) })
        }
        VStack(alignment: .leading, spacing: 10) {
            header(window)
            GeometryReader { geometry in
                let dayWidth = geometry.size.width / CGFloat(max(window.count, 1))
                VStack(spacing: 0) {
                    TimelineRuler(window: window, scale: scale, dayWidth: dayWidth)
                        .frame(height: 34 * WindowZoom.shared.zoom)
                    Divider()
                    if sections.allSatisfy(\.items.isEmpty) {
                        ContentUnavailableView("No Work Items", systemImage: "calendar.day.timeline.left",
                                               description: Text("Add a work item, or change the filters."))
                    } else {
                        ScrollView(.vertical) {
                            LazyVStack(alignment: .leading, spacing: 0) {
                                ForEach(sections) { section in
                                    TimelineLaneHeader(model: model, lane: section.lane, count: section.items.count)
                                    ForEach(section.items) { item in
                                        TimelineRow(model: model, item: item, dayCount: window.count, dayWidth: dayWidth)
                                    }
                                }
                            }
                            .padding(.bottom, 12)
                        }
                    }
                }
                .background { TimelineGrid(window: window, scale: scale, dayWidth: dayWidth) }
            }
            .clipShape(RoundedRectangle(cornerRadius: Board.laneCorner, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Board.laneCorner, style: .continuous).strokeBorder(.separator))
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func header(_ window: TimelineWindow) -> some View {
        HStack(spacing: 10) {
            Text(window.title)
                .font(.zoomed(.title3).weight(.semibold))
                .monospacedDigit()
            Spacer()
            GlassTabs(selection: $scale, options: TimelineScale.allCases.map { ($0, $0.title) })
                .frame(width: 240)
            HStack(spacing: 6) {
                Button { model.moveTimeline(by: -1) } label: { Image(systemName: "chevron.left") }
                    .glassButton(circle: true)
                    .help("Earlier (⌃⌘←)")
                Button("Today") { model.timelineAnchor = .now }
                    .glassButton()
                    .help("Go to today (⌃⌘T)")
                Button { model.moveTimeline(by: 1) } label: { Image(systemName: "chevron.right") }
                    .glassButton(circle: true)
                    .help("Later (⌃⌘→)")
            }
            .controlSize(.small)
        }
    }
}

extension AppModel {
    /// Moves the timeline by its scale's step (Display's scale), forward or back.
    func moveTimeline(by steps: Int) {
        let scale = defaults.choice(SettingKey.timelineScale, default: TimelineScale.month)
        timelineAnchor = Calendar.current.date(byAdding: .day, value: steps * scale.step, to: timelineAnchor) ?? timelineAnchor
    }

    /// Gives the work item `day` as its due date, keeping the time it has.
    func setDueDate(_ day: String, of id: String) {
        guard var task = tasks.first(where: { $0.id == id }), task.dueDate != day else { return }
        task.dueDate = day
        save(task)
    }

    var isShowingTimeline: Bool {
        defaults.choice(SettingKey.workLayout, default: WorkLayout.kanban) == .timeline
    }
}

/// Day columns, weekends, month lines, and today, behind the rows.
private struct TimelineGrid: View {
    let window: TimelineWindow
    let scale: TimelineScale
    let dayWidth: CGFloat

    var body: some View {
        Canvas { context, size in
            for (index, day) in window.days.enumerated() {
                let x = CGFloat(index) * dayWidth
                if day.isWeekend {
                    context.fill(Path(CGRect(x: x, y: 0, width: dayWidth, height: size.height)),
                                 with: .color(.primary.opacity(0.035)))
                }
                let hasLine = scale == .quarter ? day.isWeekStart || day.isMonthStart : true
                if index > 0, hasLine {
                    context.fill(Path(CGRect(x: x.rounded(), y: 0, width: 1, height: size.height)),
                                 with: .color(.primary.opacity(day.isMonthStart ? 0.14 : 0.06)))
                }
            }
            if let today = window.today {
                let x = (CGFloat(today) + 0.5) * dayWidth
                context.fill(Path(CGRect(x: x - 0.75, y: 0, width: 1.5, height: size.height)),
                             with: .color(.accentColor.opacity(0.7)))
            }
        }
        .allowsHitTesting(false)
    }
}

/// Months above, days below: every day, or each week's first in a quarter.
private struct TimelineRuler: View {
    let window: TimelineWindow
    let scale: TimelineScale
    let dayWidth: CGFloat

    var body: some View {
        // Sizes and places follow View › Zoom In, like the rest of the text.
        let zoom = WindowZoom.shared.zoom
        return Canvas { context, size in
            // The first day names its month unless a new month starts too close to leave room.
            let room = Int((70 / max(dayWidth, 1)).rounded(.up))
            let monthSoon = window.days.prefix(room).dropFirst().contains(where: \.isMonthStart)
            for (index, day) in window.days.enumerated() {
                let x = CGFloat(index) * dayWidth
                if day.isMonthStart || (index == 0 && !monthSoon) {
                    let month = Text(day.date.formatted(.dateTime.month(.abbreviated).year()))
                        .font(.system(size: 11 * zoom, weight: .semibold))
                        .foregroundStyle(Color.secondary)
                    let resolved = context.resolve(month)
                    // A month starting near the right edge stays inside it.
                    let left = min(x + 6, size.width - resolved.measure(in: size).width - 6)
                    context.draw(resolved, at: CGPoint(x: left, y: 10 * zoom), anchor: .leading)
                }
                let isToday = index == window.today
                if scale == .quarter {
                    if isToday {
                        context.fill(Path(ellipseIn: CGRect(x: x + dayWidth / 2 - 2.5 * zoom, y: 28 * zoom, width: 5 * zoom, height: 5 * zoom)),
                                     with: .color(.accentColor))
                    }
                    guard day.isWeekStart else { continue }
                    let number = Text("\(day.number)")
                        .font(.system(size: 10 * zoom, weight: .medium).monospacedDigit())
                        .foregroundStyle(Color.secondary)
                    context.draw(number, at: CGPoint(x: x + 4, y: 23 * zoom), anchor: .leading)
                    continue
                }
                let label = scale == .weeks ? "\(day.weekday) \(day.number)" : "\(day.number)"
                let center = CGPoint(x: x + dayWidth / 2, y: 24 * zoom)
                if isToday {
                    let width: CGFloat = (scale == .weeks ? 50 : 20) * zoom
                    context.fill(Path(roundedRect: CGRect(x: center.x - width / 2, y: center.y - 8 * zoom, width: width, height: 16 * zoom),
                                      cornerRadius: 8 * zoom),
                                 with: .color(.accentColor))
                }
                let text = Text(label)
                    .font(.system(size: 10.5 * zoom, weight: isToday ? .bold : .medium).monospacedDigit())
                    .foregroundStyle(isToday ? Color.white : day.isWeekend ? Color.secondary.opacity(0.6) : Color.secondary)
                context.draw(text, at: center, anchor: .center)
            }
        }
        .allowsHitTesting(false)
    }
}

private struct TimelineLaneHeader: View {
    let model: AppModel
    let lane: Lane
    let count: Int

    var body: some View {
        HStack(spacing: 8) {
            StatusIcon(status: lane.status)
            Text(lane.name)
                .font(.zoomedSystem(size: 12, weight: .semibold))
            Text("\(count)")
                .font(.zoomed(.caption).weight(.semibold).monospacedDigit())
                .foregroundStyle(.secondary)
            Button {
                model.beginNewTask(in: lane)
            } label: {
                Image(systemName: "plus")
            }
            .glassButton(circle: true)
            .controlSize(.mini)
            .help("Add a work item to \(lane.name)")
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.top, 10)
        .padding(.bottom, 4)
    }
}

/// One work item: its bar with type, id, and title, or, when the bar is off screen, its title at
/// that edge.
private struct TimelineRow: View {
    let model: AppModel
    let item: TimelineItem
    let dayCount: Int
    let dayWidth: CGFloat
    /// Days the end is dragged by, until the drag ends.
    @ViewState private var shift = 0
    /// The label's width, to put it after the bar when the bar is too short to hold it.
    @ViewState private var labelWidth: CGFloat = 0

    private var task: TaskItem { item.task }
    private var isDone: Bool { task.status == .done }

    var body: some View {
        let end = item.end + shift
        let start = min(item.start, end)
        let first = max(start, 0)
        let last = min(end, dayCount - 1)
        Group {
            if first <= last {
                bar(first: first, last: last, endsOnScreen: last == end)
            } else {
                offscreen(isBefore: end < 0)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 30 * WindowZoom.shared.zoom, maxHeight: 30 * WindowZoom.shared.zoom, alignment: .leading)
        .clipped()
        .contextMenu { TaskMenu(model: model, task: task) }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(model.identifier(of: task)) \(task.title), \(Day.label(for: item.startDay)) to \(Day.label(for: item.endDay))")
        .accessibilityAddTraits(.isButton)
    }

    private func bar(first: Int, last: Int, endsOnScreen: Bool) -> some View {
        let isSelected = model.selectedTaskID == task.id
        let tint: Color = isSelected ? .accentColor : isDone ? .secondary : item.isOverdue ? .red : task.kind.color
        let shape = RoundedRectangle(cornerRadius: Corner.chip, style: .continuous)
        let isOpen = !item.hasDue && !isDone
        let width = max(CGFloat(last - first + 1) * dayWidth - 4, 6)
        let fitsInside = labelWidth + 24 <= width
        return ZStack(alignment: .leading) {
            shape
                .fill(isOpen
                      ? AnyShapeStyle(LinearGradient(colors: [tint.opacity(0.18), tint.opacity(0.02)], startPoint: .leading, endPoint: .trailing))
                      : AnyShapeStyle(tint.opacity(isSelected ? 0.3 : 0.16)))
                .overlay {
                    shape.strokeBorder(tint.opacity(isOpen ? 0.3 : 0.45),
                                       style: StrokeStyle(lineWidth: 1, dash: isOpen ? [3, 3] : []))
                }
                .overlay(alignment: .trailing) {
                    if item.hasDue, endsOnScreen {
                        Rectangle()
                            .fill(tint)
                            .frame(width: 6, height: 6)
                            .rotationEffect(.degrees(45))
                            .padding(.trailing, 6)
                    }
                }
                .overlay(alignment: .trailing) {
                    if shift != 0 { dragLabel }
                }
                .frame(width: width, height: 22 * WindowZoom.shared.zoom)
            label
                .padding(.leading, fitsInside ? 6 : width + 6)
                .opacity(!fitsInside && shift != 0 ? 0 : 1)
        }
        .padding(.leading, CGFloat(first) * dayWidth + 2)
        .contentShape(Rectangle())
        .onTapGesture { model.selectedTaskID = task.id }
        .simultaneousGesture(TapGesture(count: 2).onEnded { model.openInSheet(task) })
        .gesture(
            DragGesture(minimumDistance: 3)
                .onChanged { shift = Int(($0.translation.width / max(dayWidth, 1)).rounded()) }
                .onEnded { _ in
                    if shift != 0 { model.setDueDate(Day.string(item.endDay, plusDays: shift), of: task.id) }
                    shift = 0
                }
        )
    }

    private var label: some View {
        HStack(spacing: 5) {
            KindIcon(kind: task.kind, size: 12)
            Text(model.identifier(of: task))
                .foregroundStyle(.secondary)
                .monospacedDigit()
            Text(task.title)
                .strikethrough(isDone)
                .foregroundStyle(isDone ? .secondary : .primary)
        }
        .font(.zoomedSystem(size: 11.5, weight: .medium))
        .lineLimit(1)
        .fixedSize()
        .onGeometryChange(for: CGFloat.self, of: \.size.width) { labelWidth = $0 }
    }

    /// The due date the drag would give, just past the end of the bar.
    private var dragLabel: some View {
        Text("Due \(Day.label(for: Day.string(item.endDay, plusDays: shift)))")
            .font(.zoomed(.caption).weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(.background))
            .overlay(Capsule().strokeBorder(.separator))
            .fixedSize()
            .alignmentGuide(.trailing) { $0[.leading] - 6 }
    }

    private func offscreen(isBefore: Bool) -> some View {
        HStack(spacing: 5) {
            if isBefore { Image(systemName: "chevron.left") }
            KindIcon(kind: task.kind, size: 12)
            Text(model.identifier(of: task)).monospacedDigit()
            Text(task.title)
            if !isBefore { Image(systemName: "chevron.right") }
        }
        .font(.zoomedSystem(size: 11.5, weight: .medium))
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, alignment: isBefore ? .leading : .trailing)
        .contentShape(Rectangle())
        .onTapGesture {
            model.selectedTaskID = task.id
            if let day = Day.date(from: isBefore ? item.endDay : item.startDay) { model.timelineAnchor = day }
        }
    }
}
