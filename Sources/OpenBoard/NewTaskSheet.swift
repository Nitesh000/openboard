import OpenBoardCore
import SwiftUI

/// The work item sheet: title, description, and a row of property pickers. It creates a new work item,
/// or edits one opened from the task panel (Save and Cancel instead of Create).
struct NewTaskSheet: View {
    let model: AppModel
    @ViewState private var draft: TaskDraft
    @ViewState private var createsMore = false
    @FocusState private var focused: Field?

    enum Field { case title }
    @Environment(\.dismiss) private var dismiss

    init(model: AppModel, draft: TaskDraft) {
        self.model = model
        _draft = State(initialValue: draft)
    }

    private var lanes: [Lane] { model.lanes(forProject: draft.projectID) }
    private var labels: [TaskLabel] { model.labels(forProject: draft.projectID) }
    private var modules: [Module] { model.modules(forProject: draft.projectID) }

    private var canCreate: Bool {
        !draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var isEditing: Bool { draft.editingTaskID != nil }

    private var titleCount: Int { TaskTitles.split(draft.title).count }

    private var heading: String {
        guard let id = draft.editingTaskID, let task = model.tasks.first(where: { $0.id == id }) else { return "New work item" }
        return model.identifier(of: task)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // The work item goes on the board you're on; its project shows here, not as a choice.
            HStack(spacing: 6) {
                if let project = model.project(withID: draft.projectID) {
                    ProjectTile(icon: project.icon, size: 18)
                    Text(project.name).foregroundStyle(.secondary)
                    Image(systemName: "chevron.right")
                        .font(.zoomedSystem(size: 9, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                Text(heading)
            }
            .font(.zoomed(.headline))
            // Return in the title creates the work item; the description takes new lines. A pasted
            // list, or lines typed with ⌥↩, make one work item per line.
            TextField("Title", text: $draft.title, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.zoomed(.title2).weight(.semibold))
                .focused($focused, equals: .title)
                .lineLimit(1...8)
                .onSubmit(finish)
            if titleCount > 1 && !isEditing {
                Label("Creates \(titleCount) work items, one per line, each with the properties below.",
                      systemImage: "list.bullet")
                    .font(.zoomed(.callout))
                    .foregroundStyle(.secondary)
            }
            MarkdownEditor(text: $draft.notes, placeholder: "Add a description…", minHeight: 220)
                .frame(maxHeight: 460)

            FlowLayout(spacing: 6) {
                let lane = lanes.first { $0.id == draft.laneID }
                PropertyMenu(title: lane?.name ?? "Status") {
                    Picker("Status", selection: $draft.laneID) {
                        ForEach(lanes, id: \.id) { Label($0.name, systemImage: $0.status.symbol).tag($0.id) }
                    }
                    .pickerStyle(.inline)
                } icon: {
                    StatusIcon(status: lane?.status ?? .todo)
                }
                PropertyMenu(title: draft.kind.title) {
                    Picker("Type", selection: $draft.kind) {
                        ForEach(TaskKind.all, id: \.self) { Label($0.title, systemImage: $0.symbol).tag($0) }
                    }
                    .pickerStyle(.inline)
                } icon: {
                    KindIcon(kind: draft.kind, size: 15)
                }
                PropertyMenu(title: draft.priority == .noPriority ? "Priority" : draft.priority.title) {
                    Picker("Priority", selection: $draft.priority) {
                        ForEach(Priority.all, id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.inline)
                } icon: {
                    PriorityIcon(priority: draft.priority)
                }
                PropertyMenu(title: labelSummary) {
                    if labels.isEmpty {
                        Text("No labels in this project")
                    }
                    ForEach(labels, id: \.id) { label in
                        Toggle(label.name, isOn: Binding(
                            get: { draft.labelIDs.contains(label.id) },
                            set: { if $0 { draft.labelIDs.insert(label.id) } else { draft.labelIDs.remove(label.id) } }
                        ))
                    }
                } icon: {
                    let chosen = labels.filter { draft.labelIDs.contains($0.id) }
                    if chosen.isEmpty {
                        Image(systemName: "tag").foregroundStyle(.secondary)
                    } else {
                        LabelDots(labels: chosen)
                    }
                }
                DueDateButton(day: $draft.dueDate, time: $draft.dueTime, placeholder: "Due date", showsIcon: true,
                              arrowEdge: .top)
                if !modules.isEmpty {
                    PropertyMenu(title: modules.first { $0.id == draft.moduleID }?.name ?? "Module") {
                        Picker("Module", selection: $draft.moduleID) {
                            Text("No module").tag(String?.none)
                            ForEach(modules, id: \.id) { Text($0.name).tag(Optional($0.id)) }
                        }
                        .pickerStyle(.inline)
                    } icon: {
                        Image(systemName: "shippingbox").foregroundStyle(.secondary)
                    }
                }
            }

            Divider()
            HStack {
                if !isEditing {
                    Toggle("Create more", isOn: $createsMore)
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .glassButton()
                Button(isEditing ? "Save" : titleCount > 1 ? "Create \(titleCount)" : "Create", action: finish)
                    .keyboardShortcut(.return, modifiers: .command)
                    .glassButton(prominent: true)
                    .disabled(!canCreate)
                    .help(isEditing ? "Save (⌘↩)" : "Create (⌘↩)")
            }
        }
        .padding(20)
        .frame(width: 820)
        .onAppear { focused = .title }
    }

    private var labelSummary: String {
        let chosen = labels.filter { draft.labelIDs.contains($0.id) }
        switch chosen.count {
        case 0: return "Labels"
        case 1: return chosen[0].name
        default: return "\(chosen.count) labels"
        }
    }

    /// Return in the title and ⌘↩: create the new work item, or save the one being edited.
    private func finish() {
        guard canCreate else { return }
        if isEditing {
            if model.apply(draft) { dismiss() }
            return
        }
        guard model.create(draft) else { return }
        if createsMore {
            draft.title = ""
            draft.notes = ""
            focused = .title
        } else {
            dismiss()
        }
    }
}

/// A glass chip that opens a menu of one property's values.
private struct PropertyMenu<Content: View, Icon: View>: View {
    let title: String
    @ViewBuilder let content: Content
    /// The value's colored icon, as cards show it.
    @ViewBuilder let icon: Icon

    var body: some View {
        Menu {
            content
        } label: {
            ValueLabel(title: title) { icon }
        }
        .glassMenu()
        .controlSize(.small)
    }
}
