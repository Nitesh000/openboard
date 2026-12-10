import OpenBoardCore
import SwiftUI

/// Project name, key, look, and labels, as a sheet over the main window.
struct ProjectSettingsView: View {
    let model: AppModel
    @ViewState private var draft: Project
    @ViewState private var newLabelName = ""
    @ViewState private var newLabelColor = "blue"
    @Environment(\.dismiss) private var dismiss

    init(model: AppModel, project: Project) {
        self.model = model
        _draft = State(initialValue: project)
    }

    private var labels: [TaskLabel] {
        model.labels(forProject: draft.id)
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    HStack(spacing: 12) {
                        ProjectTile(icon: draft.icon, size: 40)
                        VStack(alignment: .leading, spacing: 2) {
                            TextField("Name", text: $draft.name)
                                .labelsHidden()
                                .textFieldStyle(.plain)
                                .font(.zoomed(.title3).weight(.semibold))
                            Text("Tasks show as \(draft.key.uppercased())-12")
                                .font(.zoomed(.caption))
                                .foregroundStyle(.secondary)
                        }
                    }
                    TextField("Key", text: $draft.key)
                        .help("1 to 5 letters or digits, starting with a letter")
                    TextField("Description", text: $draft.notes, prompt: Text("What this project is for"), axis: .vertical)
                        .lineLimit(2...4)
                }

                Section("Icon") {
                    IconPicker(icon: $draft.icon)
                        .padding(-12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                Section {
                    LabeledContent("Theme") {
                        Button("Edit Theme…") {
                            if model.updateProject(draft) {
                                dismiss()
                                model.editTheme(of: draft)
                            }
                        }
                    }
                } footer: {
                    Text("Opens beside the sidebar: colors, light or dark, intensity, and grain, shown live.")
                        .font(.zoomed(.caption))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                Section("Labels") {
                    ForEach(labels, id: \.id) { label in
                        LabelRow(model: model, label: label)
                    }
                    HStack(spacing: 8) {
                        ColorDotMenu(selection: $newLabelColor)
                        TextField("New label", text: $newLabelName, prompt: Text("New label"))
                            .labelsHidden()
                            .textFieldStyle(.plain)
                            .onSubmit(addLabel)
                        Button("Add", action: addLabel)
                            .disabled(newLabelName.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
            .formStyle(.grouped)

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    if model.updateProject(draft) { dismiss() }
                }
                .keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
        .frame(width: 520, height: 660)
    }

    private func addLabel() {
        guard !newLabelName.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        model.createLabel(named: newLabelName, color: newLabelColor, in: draft)
        newLabelName = ""
    }
}

private struct LabelRow: View {
    let model: AppModel
    let label: TaskLabel
    @ViewState private var name: String
    @ViewState private var color: String

    init(model: AppModel, label: TaskLabel) {
        self.model = model
        self.label = label
        _name = State(initialValue: label.name)
        _color = State(initialValue: label.color)
    }

    var body: some View {
        HStack(spacing: 8) {
            ColorDotMenu(selection: $color)
            TextField("Label", text: $name)
                .labelsHidden()
                .textFieldStyle(.plain)
                .onSubmit(save)
            Button(role: .destructive) {
                model.deleteLabel(label)
            } label: {
                Image(systemName: "trash")
            }
            .glassButton(circle: true)
            .controlSize(.small)
            .help("Delete label")
        }
        .onChange(of: color) { save() }
    }

    private func save() {
        var edited = label
        edited.name = name
        edited.color = color
        model.updateLabel(edited)
    }
}

struct ColorSwatches: View {
    @Binding var selection: String
    var body: some View {
        HStack(spacing: 8) {
            ForEach(Palette.tokens, id: \.self) { token in
                Button {
                    selection = token
                } label: {
                    Circle()
                        .fill(Palette.color(token).gradient)
                        .frame(width: 20, height: 20)
                        .overlay {
                            if selection == token {
                                Circle().strokeBorder(.primary.opacity(0.8), lineWidth: 2).padding(-3)
                            }
                        }
                }
                .buttonStyle(.plain)
                .help(token.capitalized)
            }
        }
        .padding(.vertical, 4)
    }
}

/// A color dot that opens the swatches in a popover. Menus on macOS drop custom shapes from their labels.
private struct ColorDotMenu: View {
    @Binding var selection: String
    @ViewState private var isPicking = false

    var body: some View {
        Button {
            isPicking = true
        } label: {
            Circle()
                .fill(Palette.color(selection).gradient)
                .frame(width: 14, height: 14)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help("Label color")
        .appKitPopover(isPresented: $isPicking, arrowEdge: .bottom) {
            ColorSwatches(selection: Binding(
                get: { selection },
                set: {
                    selection = $0
                    isPicking = false
                }
            ))
            .padding(12)
        }
    }
}
