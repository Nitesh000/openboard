import SwiftUI

/// A due date as a glass button that opens the due date panel: quick picks, a month, and a time.
struct DueDateButton: View {
    @Binding var day: String?
    @Binding var time: String?
    var placeholder = "None"
    /// A calendar before the text even without a date, like the property chips beside it.
    var showsIcon = false
    /// The panel opens to this side; the task panel's date sits at the window's right edge.
    var arrowEdge: Edge = .leading
    @ViewState private var isPicking = false

    var body: some View {
        Button {
            isPicking = true
        } label: {
            HStack(spacing: 5) {
                if day != nil || showsIcon {
                    Image(systemName: time == nil ? "calendar" : "calendar.badge.clock")
                }
                Text(day.map { Day.label(for: $0, time: time) } ?? placeholder)
                // Like the property chips beside it in the sheet, which have none.
                if !showsIcon {
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.zoomedSystem(size: 8, weight: .bold))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .glassButton()
        .controlSize(.small)
        .accessibilityLabel("Due date")
        .appKitPopover(isPresented: $isPicking, arrowEdge: arrowEdge) {
            DuePanel(day: $day, time: $time) { isPicking = false }
        }
    }
}

/// Quick picks above a month: one click sets a common date; the month takes any day, by mouse or
/// arrow keys. A time of day is optional.
struct DuePanel: View {
    @Binding var day: String?
    @Binding var time: String?
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(spacing: 1) {
                ForEach(QuickDue.allCases) { pick in
                    QuickPickRow(pick: pick, isSelected: day == pick.day) {
                        day = pick.day
                        close()
                    }
                }
            }
            Divider()
            MonthGrid(selection: $day)
            Divider()
            HStack(spacing: 8) {
                Toggle("Time", isOn: Binding(
                    get: { time != nil },
                    set: { isOn in
                        if isOn && day == nil { day = Day.today }
                        time = isOn ? (time ?? "09:00") : nil
                    }
                ))
                .toggleStyle(.switch)
                .controlSize(.mini)
                Spacer()
                DatePicker("Time", selection: Binding(
                    get: { Day.dateAndTime(day: day ?? Day.today, time: time ?? "09:00") ?? .now },
                    set: { time = Day.timeString(from: $0) }
                ), displayedComponents: .hourAndMinute)
                .labelsHidden()
                .datePickerStyle(.stepperField)
                .disabled(time == nil)
            }
            if day != nil {
                Button("Remove Due Date") {
                    day = nil
                    time = nil
                    close()
                }
                .glassButton()
                .controlSize(.small)
                .frame(maxWidth: .infinity)
            }
        }
        .padding(12)
        .frame(width: 264)
    }
}

/// The common due dates, worked out from today.
enum QuickDue: String, CaseIterable, Identifiable {
    case today, tomorrow, weekend, nextWeek, nextMonth

    var id: Self { self }

    var title: String {
        switch self {
        case .today: "Today"
        case .tomorrow: "Tomorrow"
        case .weekend: "This weekend"
        case .nextWeek: "Next week"
        case .nextMonth: "Next month"
        }
    }

    var symbol: String {
        switch self {
        case .today: "star"
        case .tomorrow: "sunrise"
        case .weekend: "sofa"
        case .nextWeek: "arrow.right.circle"
        case .nextMonth: "calendar"
        }
    }

    var date: Date {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: .now)
        let weekday = calendar.component(.weekday, from: today) // 1 Sunday … 7 Saturday
        switch self {
        case .today:
            return today
        case .tomorrow:
            return calendar.date(byAdding: .day, value: 1, to: today) ?? today
        case .weekend:
            // The coming Saturday, or today on a weekend.
            let ahead = weekday == 1 ? 0 : 7 - weekday
            return calendar.date(byAdding: .day, value: ahead, to: today) ?? today
        case .nextWeek:
            // The next Monday.
            let ahead = (9 - weekday) % 7 == 0 ? 7 : (9 - weekday) % 7
            return calendar.date(byAdding: .day, value: ahead, to: today) ?? today
        case .nextMonth:
            return calendar.date(byAdding: .month, value: 1, to: today) ?? today
        }
    }

    var day: String { Day.string(from: date) }

    /// "Wed", or "Mon, Dec 14" further out.
    var hint: String {
        switch self {
        case .today, .tomorrow: date.formatted(.dateTime.weekday(.abbreviated))
        default: date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
        }
    }
}

/// One quick pick: a row that highlights on hover, like a menu item. A tap target, not a `Button`,
/// so it carries no focus ring.
private struct QuickPickRow: View {
    let pick: QuickDue
    let isSelected: Bool
    let action: () -> Void
    @ViewState private var isHovered = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: pick.symbol)
                .frame(width: 16)
                .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
            Text(pick.title)
            Spacer()
            Text(pick.hint)
                .foregroundStyle(.secondary)
                .font(.zoomed(.caption))
        }
        .font(.zoomed(.callout))
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: Corner.row, style: .continuous)
                .fill(isHovered ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear))
        )
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onTapGesture(perform: action)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { action() }
    }
}

/// A month of days. Today is ringed, the chosen day filled with the accent. The arrow keys move the
/// choice a day or a week, Page Up and Page Down a month.
struct MonthGrid: View {
    @Binding var selection: String?
    @ViewState private var month = Calendar.current.startOfMonth(for: .now)
    @FocusState private var isFocused: Bool

    private var calendar: Calendar { .current }

    private var days: [Date?] {
        let first = month
        let leading = (calendar.component(.weekday, from: first) - calendar.firstWeekday + 7) % 7
        let count = calendar.range(of: .day, in: .month, for: first)?.count ?? 30
        let dates = (0..<count).compactMap { calendar.date(byAdding: .day, value: $0, to: first) }
        let cells: [Date?] = Array(repeating: nil, count: leading) + dates
        return cells + Array(repeating: nil, count: (7 - cells.count % 7) % 7)
    }

    private var weekdaySymbols: [String] {
        let symbols = calendar.veryShortStandaloneWeekdaySymbols
        let start = calendar.firstWeekday - 1
        return Array(symbols[start...] + symbols[..<start])
    }

    var body: some View {
        VStack(spacing: 6) {
            HStack {
                Text(month.formatted(.dateTime.month(.wide).year()))
                    .font(.zoomed(.callout).weight(.semibold))
                Spacer()
                Button { step(months: -1) } label: { Image(systemName: "chevron.left") }
                    .glassButton(circle: true)
                    .help("Previous month")
                Button { month = calendar.startOfMonth(for: .now) } label: { Image(systemName: "circle.fill").font(.zoomedSystem(size: 5)) }
                    .glassButton(circle: true)
                    .help("This month")
                Button { step(months: 1) } label: { Image(systemName: "chevron.right") }
                    .glassButton(circle: true)
                    .help("Next month")
            }
            .controlSize(.mini)
            let columns = Array(repeating: GridItem(.flexible(), spacing: 0), count: 7)
            LazyVGrid(columns: columns, spacing: 2) {
                ForEach(Array(weekdaySymbols.enumerated()), id: \.offset) { _, symbol in
                    Text(symbol)
                        .font(.zoomed(.caption2).weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .frame(height: 18)
                }
                ForEach(Array(days.enumerated()), id: \.offset) { _, date in
                    if let date {
                        DayCell(date: date, isSelected: selection == Day.string(from: date)) {
                            selection = Day.string(from: date)
                        }
                    } else {
                        Color.clear.frame(height: 28)
                    }
                }
            }
        }
        .focusable()
        .focusEffectDisabled()
        .focused($isFocused)
        .onKeyPress(.leftArrow) { move(days: -1) }
        .onKeyPress(.rightArrow) { move(days: 1) }
        .onKeyPress(.upArrow) { move(days: -7) }
        .onKeyPress(.downArrow) { move(days: 7) }
        .onKeyPress(.pageUp) { step(months: -1); return .handled }
        .onKeyPress(.pageDown) { step(months: 1); return .handled }
        .onAppear {
            if let selected = Day.date(from: selection) { month = calendar.startOfMonth(for: selected) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Calendar")
    }

    private func step(months: Int) {
        month = calendar.date(byAdding: .month, value: months, to: month).map(calendar.startOfMonth(for:)) ?? month
    }

    private func move(days: Int) -> KeyPress.Result {
        let from = Day.date(from: selection) ?? calendar.startOfDay(for: .now)
        guard let next = calendar.date(byAdding: .day, value: days, to: from) else { return .ignored }
        selection = Day.string(from: next)
        month = calendar.startOfMonth(for: next)
        return .handled
    }
}

private struct DayCell: View {
    let date: Date
    let isSelected: Bool
    let pick: () -> Void
    @ViewState private var isHovered = false

    private var isToday: Bool { Calendar.current.isDateInToday(date) }
    private var isPast: Bool { date < Calendar.current.startOfDay(for: .now) }

    var body: some View {
        Text(date.formatted(.dateTime.day()))
            .font(.zoomedSystem(size: 12, weight: isToday || isSelected ? .semibold : .regular).monospacedDigit())
            .foregroundStyle(isSelected ? AnyShapeStyle(.white) : isPast ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.primary))
            .frame(width: 28, height: 28)
            .background {
                if isSelected {
                    Circle().fill(.tint)
                } else if isHovered {
                    Circle().fill(.quaternary)
                }
            }
            .overlay {
                if isToday && !isSelected { Circle().strokeBorder(.tint, lineWidth: 1.5) }
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .onHover { isHovered = $0 }
            .onTapGesture(perform: pick)
            .accessibilityLabel(date.formatted(date: .complete, time: .omitted))
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { pick() }
    }
}

extension Calendar {
    func startOfMonth(for date: Date) -> Date {
        self.date(from: dateComponents([.year, .month], from: date)) ?? startOfDay(for: date)
    }
}
