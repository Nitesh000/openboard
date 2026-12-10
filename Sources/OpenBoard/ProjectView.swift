import OpenBoardCore
import SwiftUI

/// A project: header with its tabs, then Overview, Board, Modules, or Labels.
struct ProjectView: View {
    @Bindable var model: AppModel
    let project: Project

    var body: some View {
        VStack(spacing: 0) {
            ProjectHeader(model: model, project: project)
            Divider()
            Group {
                switch model.projectTab {
                case .overview: OverviewView(model: model, project: project)
                case .workItems: WorkItemsView(model: model)
                case .modules: ModulesView(model: model)
                case .labels: LabelsView(model: model)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct ProjectHeader: View {
    @Bindable var model: AppModel
    let project: Project

    var body: some View {
        HStack(spacing: 14) {
            ProjectTitle(model: model, project: project)
            Image(systemName: "chevron.right")
                .font(.zoomed(.caption).weight(.semibold))
                .foregroundStyle(.tertiary)
            Label(model.projectTab.title, systemImage: model.projectTab.symbol)
                .font(.zoomedSystem(size: 13))
                .foregroundStyle(.secondary)
            // On Overview the scope menus already name the module and dates.
            if model.projectTab == .workItems {
                ActiveScopeChips(model: model)
            }
            Spacer()
            TabActions(model: model, project: project)
        }
        .controlSize(.regular)
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
    }
}

/// The open tab's actions, on the right of the header: the board's layout, filters, display, and Add
/// work item; New Module; Edit Labels; Edit Project. (The project menu is a right-click on its name.)
private struct TabActions: View {
    @Bindable var model: AppModel
    let project: Project
    @AppStorage(SettingKey.workLayout) private var layout: WorkLayout = .kanban

    var body: some View {
        switch model.projectTab {
        case .overview:
            FlowLayout(spacing: 10) {
                ScopeControls(model: model)
                Button("Edit Project…") { model.projectBeingEdited = project }
                    .glassButton()
            }
        case .workItems:
            FlowLayout(spacing: 10) {
                Menu {
                    Picker("Layout", selection: $layout) {
                        ForEach(WorkLayout.allCases) { Label($0.title, systemImage: $0.symbol).tag($0) }
                    }
                    .pickerStyle(.inline)
                } label: {
                    Label(layout.title, systemImage: layout.symbol)
                }
                .glassMenu()
                .help("Layout")
                FilterControls(model: model)
                DisplayMenu(model: model)
                Button("Add work item") { model.beginNewTask() }
                    .glassButton(prominent: true)
                    .help("Add work item (⌘N)")
            }
        case .modules:
            Button("New Module") { model.isCreatingModule = true }
                .glassButton(prominent: true)
        case .labels:
            Button("Edit Labels") { model.projectBeingEdited = project }
                .glassButton(prominent: true)
        }
    }
}

/// The work items as a board or a list; their controls sit in the project header (`TabActions`).
struct WorkItemsView: View {
    @Bindable var model: AppModel
    @AppStorage(SettingKey.workLayout) private var layout: WorkLayout = .kanban

    var body: some View {
        switch layout {
        case .kanban: BoardView(model: model)
        case .list: ListLayoutView(model: model)
        case .timeline: TimelineLayoutView(model: model)
        }
    }
}

/// Shows the module or label the work items are narrowed to, with a button to clear it.
private struct ActiveScopeChips: View {
    let model: AppModel

    var body: some View {
        if let name = model.moduleScopeName {
            scope("shippingbox", name) { model.moduleFilter = nil }
        }
        if let filter = model.dateFilter {
            scope(filter.field.symbol, filter.title) { model.dateFilter = nil }
        }
    }

    private func scope(_ symbol: String, _ name: String, clear: @escaping () -> Void) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol)
            Text(name).lineLimit(1)
            Button(action: clear) {
                Image(systemName: "xmark.circle.fill")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Show all work items")
        }
        .font(.zoomed(.caption).weight(.medium))
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Capsule().fill(.quaternary.opacity(0.7)))
    }
}

private struct FilterControls: View {
    @Bindable var model: AppModel

    var body: some View {
        HStack(spacing: 0) {
            filter("Type", symbol: "square.grid.2x2", isActive: !model.kindFilter.isEmpty, clear: {
                model.kindFilter = []
            }) {
                ForEach(TaskKind.all, id: \.self) { kind in
                    Toggle(kind.title, isOn: membership(\.kindFilter, kind))
                }
            }
            separator
            filter("Priority", symbol: "cellularbars", isActive: !model.priorityFilter.isEmpty, clear: {
                model.priorityFilter = []
            }) {
                ForEach(Priority.all, id: \.self) { priority in
                    Toggle(priority.title, isOn: membership(\.priorityFilter, priority))
                }
            }
            separator
            filter("Labels", symbol: "tag", isActive: !model.labelFilter.isEmpty, clear: {
                model.labelFilter = []
            }) {
                ForEach(model.labels, id: \.id) { label in
                    Toggle(label.name, isOn: membership(\.labelFilter, label.id))
                }
            }
            .disabled(model.labels.isEmpty)
            separator
            filter("Module", symbol: "shippingbox", isActive: model.moduleFilter != nil, clear: {
                model.moduleFilter = nil
            }) {
                ModuleScopePicker(model: model)
            }
            .disabled(model.modules.isEmpty)
            separator
            filter("Date", symbol: "calendar", isActive: model.dateFilter != nil, clear: {
                model.dateFilter = nil
            }) {
                DateFilterOptions(model: model)
            }
        }
        .dateRangePopover(model: model)
        .padding(.horizontal, 3)
        .liquidGlass(in: Capsule(), interactive: true)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Filters")
    }

    private var separator: some View {
        Divider().frame(height: 14)
    }

    private func filter<Options: View>(
        _ title: String, symbol: String, isActive: Bool, clear: @escaping () -> Void,
        @ViewBuilder options: () -> Options
    ) -> some View {
        Menu {
            options()
            Divider()
            Button("Clear filter", action: clear)
                .disabled(!isActive)
        } label: {
            Image(systemName: symbol)
                .font(.zoomedSystem(size: 13, weight: .medium))
                .foregroundStyle(isActive ? Color.accentColor : Color.primary)
                .frame(width: 30 * WindowZoom.shared.zoom, height: 24 * WindowZoom.shared.zoom)
                .background(isActive ? Color.accentColor.opacity(0.15) : Color.clear, in: Capsule())
                .frame(height: 28 * WindowZoom.shared.zoom)
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .accessibilityLabel("\(title) filter")
        .help("Filter by \(title.lowercased())")
    }

    private func membership<Value: Hashable>(_ keyPath: ReferenceWritableKeyPath<AppModel, Set<Value>>, _ value: Value) -> Binding<Bool> {
        Binding(
            get: { model[keyPath: keyPath].contains(value) },
            set: { isOn in
                if isOn { model[keyPath: keyPath].insert(value) } else { model[keyPath: keyPath].remove(value) }
            }
        )
    }
}

/// The module filter's choices: all work items, those in no module, or one module's.
private struct ModuleScopePicker: View {
    @Bindable var model: AppModel

    var body: some View {
        Picker("Module", selection: $model.moduleFilter) {
            Text("Any").tag(String?.none)
            Text("No module").tag(Optional(AppModel.noModule))
            Divider()
            ForEach(model.modules, id: \.id) { Text($0.name).tag(Optional($0.id)) }
        }
        .pickerStyle(.inline)
    }
}

/// The Date filter's quick picks, by date, and Custom Range.
private struct DateFilterOptions: View {
    let model: AppModel

    var body: some View {
        ForEach(DateField.allCases) { field in
            Section(field.title) {
                ForEach(DateFilter.Preset.presets(for: field)) { preset in
                    Toggle(preset.shortTitle, isOn: Binding(
                        get: { model.dateFilter?.preset == preset },
                        set: { model.dateFilter = $0 ? preset.filter : nil }
                    ))
                }
            }
        }
        Divider()
        Button("Custom Range…") { model.isPickingDateRange = true }
    }
}

/// Overview's scope, the same module and date filters the board uses: every count, bar, and list on
/// the page covers only these work items.
private struct ScopeControls: View {
    @Bindable var model: AppModel

    var body: some View {
        HStack(spacing: 8) {
            Menu {
                ModuleScopePicker(model: model)
            } label: {
                Label(model.moduleScopeName ?? "All modules", systemImage: "shippingbox")
            }
            .glassMenu()
            .help("Show one module, or work items in none")
            .disabled(model.modules.isEmpty)
            Menu {
                DateFilterOptions(model: model)
                if model.dateFilter != nil {
                    Divider()
                    Button("Any Date") { model.dateFilter = nil }
                }
            } label: {
                Label(model.dateFilter?.title ?? "Any date", systemImage: "calendar")
            }
            .glassMenu()
            .help("Count only work items in a date range")
        }
        .dateRangePopover(model: model)
    }
}

extension View {
    /// The Date filter's Custom Range popover, below the view it's attached to.
    func dateRangePopover(model: AppModel) -> some View {
        appKitPopover(isPresented: Binding(
            get: { model.isPickingDateRange },
            set: { model.isPickingDateRange = $0 }
        ), arrowEdge: .bottom) {
            DateRangeForm(model: model)
        }
    }
}

/// Pick a date (due, updated, created, completed) and the days to show, either end optional.
private struct DateRangeForm: View {
    let model: AppModel
    @ViewState private var field: DateField = .due
    @ViewState private var from: String? = Day.string(daysFromToday: -6)
    @ViewState private var to: String? = Day.today

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Custom Range").font(.zoomed(.headline))
            Picker("Date", selection: $field) {
                ForEach(DateField.allCases) { Label($0.title, systemImage: $0.symbol).tag($0) }
            }
            .fixedSize()
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                row("From", day: $from)
                row("To", day: $to)
            }
            HStack {
                Button("Clear") {
                    model.dateFilter = nil
                    model.isPickingDateRange = false
                }
                .glassButton()
                Spacer()
                Button("Apply") {
                    model.dateFilter = .range(field, from: from, to: to)
                    model.isPickingDateRange = false
                }
                .glassButton(prominent: true)
                .keyboardShortcut(.defaultAction)
                .disabled(from == nil && to == nil)
            }
            .controlSize(.small)
        }
        .padding(14)
        .frame(width: 300)
        .onAppear {
            guard let filter = model.dateFilter else { return }
            (field, from, to) = (filter.field, filter.from, filter.to)
        }
    }

    private func row(_ title: String, day: Binding<String?>) -> some View {
        GridRow {
            Toggle(title, isOn: Binding(
                get: { day.wrappedValue != nil },
                set: { day.wrappedValue = $0 ? Day.today : nil }
            ))
            DatePicker(title, selection: Binding(
                get: { Day.date(from: day.wrappedValue) ?? .now },
                set: { day.wrappedValue = Day.string(from: $0) }
            ), displayedComponents: .date)
            .labelsHidden()
            .datePickerStyle(.stepperField)
            .disabled(day.wrappedValue == nil)
        }
    }
}

struct DisplayMenu: View {
    let model: AppModel
    @AppStorage(SettingKey.taskSort) private var sort: TaskSort = .manual
    @AppStorage(SettingKey.density) private var density: CardDensity = .comfortable
    @AppStorage(SettingKey.doneWindow) private var doneWindow: DoneWindow = .month
    @AppStorage(SettingKey.showBacklogColumn) private var showsBacklog = true

    var body: some View {
        Menu {
            Picker("Sort by", selection: $sort) {
                ForEach(TaskSort.allCases) { Text($0.title).tag($0) }
            }
            Section("Show on cards") {
                CardPropertyToggles()
            }
            Toggle("Backlog column", isOn: $showsBacklog)
            Picker("Density", selection: $density) {
                ForEach(CardDensity.allCases) { Text($0.title).tag($0) }
            }
            Picker("Done lanes show", selection: $doneWindow) {
                ForEach(DoneWindow.allCases) { Text($0.title).tag($0) }
            }
        } label: {
            Image(systemName: "slider.horizontal.3")
        }
        .glassMenu(circle: true)
        .help("Display options")
    }
}

/// The list layout: one section per lane, one row per work item.
struct ListLayoutView: View {
    @Bindable var model: AppModel
    @AppStorage(SettingKey.doneWindow) private var doneWindow: DoneWindow = .month
    @AppStorage(SettingKey.taskSort) private var sort: TaskSort = .manual

    var body: some View {
        List(selection: $model.selectedTaskID) {
            ForEach(model.lanes, id: \.id) { lane in
                let tasks = model.visibleTasks(in: lane, doneCutoff: doneWindow.cutoffMillis, sort: sort)
                Section {
                    ForEach(tasks, id: \.id) { task in
                        WorkItemRow(model: model, task: task)
                            .tag(task.id)
                            .contextMenu { TaskMenu(model: model, task: task) }
                    }
                } header: {
                    HStack(spacing: 8) {
                        StatusIcon(status: lane.status)
                        Text(lane.name)
                            .font(.zoomedSystem(size: 13, weight: .semibold))
                            .foregroundStyle(.primary)
                        Text("\(tasks.count)")
                            .font(.zoomed(.caption).weight(.semibold).monospacedDigit())
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button {
                            model.beginNewTask(in: lane)
                        } label: {
                            Image(systemName: "plus")
                        }
                        .glassButton(circle: true)
                        .controlSize(.small)
                        .help("Add a work item to \(lane.name)")
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .listStyle(.inset)
        .onDeleteCommand {
            if let task = model.selectedTask { model.requestDelete(task) }
        }
    }
}

struct WorkItemRow: View {
    let model: AppModel
    let task: TaskItem
    var showsProject = false
    /// For narrow cards: only the project icon and the due date next to the title.
    var isCompact = false

    var body: some View {
        if isCompact { compact } else { full }
    }

    private var compact: some View {
        HStack(spacing: 10) {
            KindIcon(kind: task.kind)
            Text(model.identifier(of: task))
                .font(.zoomedSystem(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(minWidth: 56, alignment: .leading)
            Text(task.title)
                .lineLimit(1)
                .foregroundStyle(task.status == .done ? .secondary : .primary)
            Spacer(minLength: 8)
            if task.priority == .urgent || task.priority == .high {
                PriorityIcon(priority: task.priority)
            }
            if let dueDate = task.dueDate {
                DueChip(dueDate: dueDate, dueTime: task.dueTime, isDone: task.status == .done)
            }
            if showsProject, let project = model.project(of: task) {
                ProjectTile(icon: project.icon, size: 16)
                    .help(project.name)
            }
        }
        .padding(.vertical, 3)
    }

    private var full: some View {
        HStack(spacing: 10) {
            KindIcon(kind: task.kind)
            Text(model.identifier(of: task))
                .font(.zoomedSystem(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(minWidth: 56, alignment: .leading)
            if model.renamingTaskID == task.id && !showsProject {
                TitleField(title: task.title, font: .zoomed(.body)) { title in
                    if let title { model.renameTask(task, to: title) } else { model.renamingTaskID = nil }
                }
            } else {
                Text(task.title)
                    .lineLimit(1)
                    .foregroundStyle(task.status == .done ? .secondary : .primary)
                    .simultaneousGesture(TapGesture(count: 2).onEnded {
                        if !showsProject { model.renamingTaskID = task.id }
                    })
            }
            Spacer(minLength: 8)
            if showsProject, let project = model.project(of: task) {
                HStack(spacing: 4) {
                    ProjectTile(icon: project.icon, size: 14)
                    Text(project.name).lineLimit(1)
                }
                .font(.zoomed(.caption))
                .foregroundStyle(.secondary)
            }
            if let module = model.module(of: task) {
                Chip {
                    Image(systemName: "shippingbox")
                    Text(module.name).lineLimit(1)
                }
                .foregroundStyle(.secondary)
            }
            ForEach(model.labels(of: task).prefix(2), id: \.id) { LabelChip(label: $0) }
            if let dueDate = task.dueDate {
                DueChip(dueDate: dueDate, dueTime: task.dueTime, isDone: task.status == .done)
            }
            if task.priority != .noPriority {
                Chip { PriorityIcon(priority: task.priority) }
            }
        }
        .padding(.vertical, 3)
    }
}

struct ProgressBar: View {
    let fraction: Double
    var tint: Color = .accentColor

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary.opacity(0.7))
                Capsule()
                    .fill(tint.gradient)
                    .frame(width: max(geometry.size.width * min(max(fraction, 0), 1), fraction > 0 ? 6 : 0))
            }
        }
        .frame(height: 6)
        .accessibilityValue("\(Int(fraction * 100)) percent")
    }
}

/// Done and total counts for a set of tasks.
struct TaskProgress {
    let done: Int
    let total: Int

    init(_ tasks: [TaskItem]) {
        done = tasks.filter { $0.status == .done }.count
        total = tasks.count
    }

    var fraction: Double {
        total == 0 ? 0 : Double(done) / Double(total)
    }

    var percent: String {
        "\(Int((fraction * 100).rounded()))%"
    }
}

/// The project's icon and name in the page breadcrumb. Rename (⌃⌘R, or a double-click) edits the name
/// in place; Return saves, Escape cancels. The icon opens the icon popover.
struct ProjectTitle: View {
    let model: AppModel
    let project: Project
    @ViewState private var name = ""
    @FocusState private var isFocused: Bool

    private var isRenaming: Bool {
        model.renamingProjectID == project.id
    }

    var body: some View {
        HStack(spacing: 8) {
            Button {
                model.iconEditorProjectID = project.id
            } label: {
                ProjectTile(icon: project.icon, size: 24)
            }
            .buttonStyle(.plain)
            .focusEffectDisabled()
            .help("Change Icon…")
            .appKitPopover(isPresented: isEditingIcon, arrowEdge: .bottom) {
                IconPicker(icon: saving(\.icon))
            }
            if isRenaming {
                TextField("Project name", text: $name)
                    .textFieldStyle(.plain)
                    .frame(minWidth: 140, maxWidth: 320)
                    .font(.zoomed(.title3).weight(.semibold))
                    .focused($isFocused)
                    .onSubmit(save)
                    .onExitCommand { model.renamingProjectID = nil }
                    .onChange(of: isFocused) { if !isFocused { save() } }
                    .task {
                        name = project.name
                        try? await Task.sleep(for: .milliseconds(60))
                        isFocused = true
                    }
            } else {
                Text(project.name)
                    .font(.zoomed(.title3).weight(.semibold))
                    .lineLimit(1)
                    .onTapGesture(count: 2) { model.beginRename(project) }
                    .help("Double-click to rename")
            }
        }
        .contextMenu { ProjectMenu(model: model, project: project) }
    }

    private var isEditingIcon: Binding<Bool> {
        Binding(
            get: { model.iconEditorProjectID == project.id },
            set: { if !$0 && model.iconEditorProjectID == project.id { model.iconEditorProjectID = nil } }
        )
    }

    /// Saves each pick right away, so the sidebar and bottom bar update while the popover is open.
    private func saving(_ keyPath: WritableKeyPath<Project, String>) -> Binding<String> {
        Binding(
            get: { model.project(withID: project.id)?[keyPath: keyPath] ?? project[keyPath: keyPath] },
            set: { value in
                guard var current = model.project(withID: project.id) else { return }
                current[keyPath: keyPath] = value
                model.updateProject(current)
            }
        )
    }

    private func save() {
        guard model.renamingProjectID == project.id else { return }
        model.renamingProjectID = nil
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty && trimmed != project.name {
            model.renameProject(project, to: trimmed)
        }
    }
}
