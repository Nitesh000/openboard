import Foundation
import OpenBoardCore
import SwiftUI

/// Work items, and export and import.
extension AppModel {
    // MARK: Tasks

    var newTasksGoOnTop: Bool {
        defaults.choice(SettingKey.newTaskPosition, default: NewTaskPosition.bottom) == .top
    }

    /// Opens the "New work item" sheet for `lane`, or the first To Do lane of the project on screen
    /// (from Home, the one whose page the sidebar shows).
    func beginNewTask(in lane: Lane? = nil) {
        let projectID = lane?.projectId ?? selectedProject?.id ?? spaceProject?.id ?? projects.first?.id
        guard let projectID else {
            beginNewProject()
            return
        }
        let projectLanes = lanes(forProject: projectID)
        let target = lane ?? projectLanes.first { $0.status == .todo } ?? projectLanes.first
        guard let target else { return }
        var draft = TaskDraft(projectID: projectID, laneID: target.id)
        if projectID == selectedProject?.id, moduleFilter != Self.noModule {
            draft.moduleID = moduleFilter
        }
        taskDraft = draft
    }

    /// Creates the task described by `draft`, or one per line when its title is a list (`TaskTitles`),
    /// each with the draft's other properties, in the list's order. Returns `false` and shows the
    /// error when the store refuses.
    @discardableResult
    func create(_ draft: TaskDraft) -> Bool {
        let titles = TaskTitles.split(draft.title)
        guard !titles.isEmpty else { return false }
        // On top, each new one goes above the last: add them bottom-up so the list reads in order.
        for title in newTasksGoOnTop ? titles.reversed() : titles {
            guard var task = attempt({ try store.createTask(laneId: draft.laneID, title: title, atTop: newTasksGoOnTop) })
            else { reloadTasks(); return false }
            task.notes = draft.notes
            task.kind = draft.kind
            task.priority = draft.priority
            task.dueDate = draft.dueDate
            task.dueTime = draft.dueDate == nil ? nil : draft.dueTime
            task.moduleId = draft.moduleID
            attempt { try store.updateTask(task: task) }
            if !draft.labelIDs.isEmpty {
                attempt { try store.setTaskLabels(taskId: task.id, labelIds: Array(draft.labelIDs)) }
            }
        }
        reloadTasks()
        return true
    }

    /// Opens a work item in the large sheet, the one New work item uses.
    func openInSheet(_ task: TaskItem) {
        taskDraft = TaskDraft(editing: task)
    }

    /// Saves the sheet's edits to the work item it opened. Returns `false` for an empty title.
    @discardableResult
    func apply(_ draft: TaskDraft) -> Bool {
        guard let id = draft.editingTaskID, let task = tasks.first(where: { $0.id == id }) else { return false }
        let title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return false }
        var edited = task
        edited.title = title
        edited.notes = draft.notes
        edited.kind = draft.kind
        edited.priority = draft.priority
        edited.dueDate = draft.dueDate
        edited.dueTime = draft.dueDate == nil ? nil : draft.dueTime
        edited.moduleId = draft.moduleID
        save(edited)
        if Set(task.labelIds) != draft.labelIDs {
            attempt { try store.setTaskLabels(taskId: id, labelIds: Array(draft.labelIDs)) }
        }
        if draft.laneID != task.laneId, let lane = lanes(forProject: task.projectId).first(where: { $0.id == draft.laneID }) {
            moveTask(id, to: lane, at: 0)
        }
        reloadTasks()
        return true
    }

    /// The board's quick add: one task, or one per line of a pasted or typed list (`TaskTitles`).
    @discardableResult
    func addTask(titled title: String, in lane: Lane) -> Bool {
        let titles = TaskTitles.split(title)
        guard !titles.isEmpty else { return false }
        let module = moduleFilter == Self.noModule ? nil : moduleFilter
        for title in newTasksGoOnTop ? titles.reversed() : titles {
            guard var task = attempt({ try store.createTask(laneId: lane.id, title: title, atTop: newTasksGoOnTop) })
            else { reloadTasks(); return false }
            if module != nil {
                task.moduleId = module
                attempt { try store.updateTask(task: task) }
            }
        }
        reloadTasks()
        return true
    }

    /// `index` counts the lane's tasks without the moved one.
    func moveTask(_ taskID: String, to lane: Lane, at index: Int) {
        attempt { try store.moveTask(id: taskID, laneId: lane.id, index: UInt32(max(index, 0))) }
        reloadTasks()
    }

    func canMove(_ task: TaskItem, byLanes offset: Int) -> Bool {
        let order = lanes(forProject: task.projectId)
        guard let index = order.firstIndex(where: { $0.id == task.laneId }) else { return false }
        return order.indices.contains(index + offset)
    }

    func move(_ task: TaskItem, byLanes offset: Int) {
        let order = lanes(forProject: task.projectId)
        guard let index = order.firstIndex(where: { $0.id == task.laneId }),
              order.indices.contains(index + offset)
        else { return }
        moveTask(task.id, to: order[index + offset], at: 0)
    }

    func setStatus(_ status: TaskStatus, of task: TaskItem) {
        attempt { try store.setTaskStatus(id: task.id, status: status) }
        reloadTasks()
    }

    func setPriority(_ priority: Priority, of task: TaskItem) {
        var edited = task
        edited.priority = priority
        save(edited)
    }

    /// Saves edits from the inspector without reloading, so nothing reorders while someone types.
    /// Saves a title edited in place. An empty title keeps the old one.
    func renameTask(_ task: TaskItem, to title: String) {
        renamingTaskID = nil
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != task.title else { return }
        var edited = task
        edited.title = trimmed
        save(edited)
    }

    /// Selects the task, or starts renaming it when it is already selected (like a name in Finder).
    func clickTitle(of task: TaskItem) {
        if selectedTaskID == task.id {
            renamingTaskID = task.id
        } else {
            selectedTaskID = task.id
        }
    }

    func save(_ task: TaskItem) {
        guard let index = tasks.firstIndex(where: { $0.id == task.id }),
              tasks[index] != task,
              !task.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let saved = attempt({ try store.updateTask(task: task) })
        else { return }
        replaceLocally(saved, at: index)
    }

    /// Marks a just-dropped task so its card skips the move animation while the board settles.
    func settle(_ taskID: String) {
        settlingTaskID = taskID
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            if self?.settlingTaskID == taskID { self?.settlingTaskID = nil }
        }
    }

    func endDrag() {
        dragging = nil
    }

    /// Deletes at once, or asks first when "Ask before deleting tasks" is on.
    func requestDelete(_ task: TaskItem) {
        if defaults.bool(forKey: SettingKey.confirmDeletes) {
            taskPendingDeletion = task
        } else {
            deleteTask(task)
        }
    }

    /// Takes one entry out of a work item's History, such as a change made by mistake. No undo.
    func deleteHistoryEntry(_ change: TaskChange) {
        attempt { try store.deleteTaskChange(taskId: change.taskId, seq: change.seq) }
        historyChanged()
    }

    /// Empties a work item's History but for where it was created. No undo, so it asks first.
    func clearHistory(of task: TaskItem) {
        attempt { try store.clearTaskHistory(taskId: task.id) }
        historyChanged()
    }

    /// Hides the task from the board; it waits in the project's archive until restored.
    func archiveTask(_ task: TaskItem) {
        if selectedTaskID == task.id { selectedTaskID = nil }
        attempt { try store.archiveTask(id: task.id) }
        reloadTasks()
        reloadPins()
    }

    func restoreTask(_ task: TaskItem) {
        attempt { try store.restoreTask(id: task.id) }
        reloadTasks()
    }

    func archivedTasks(forProject projectID: String) -> [TaskItem] {
        attempt { try store.archivedTasks(projectId: projectID) } ?? []
    }

    func deleteTask(_ task: TaskItem) {
        attempt { try store.deleteTask(id: task.id) }
        reloadTasks()
        reloadPins()
    }

    // MARK: Export and import

    func exportJSON() -> String? {
        attempt { try store.exportJson() }
    }

    func importJSON(_ json: String, mode: ImportMode) -> ImportSummary? {
        let summary = attempt { try store.importJson(json: json, mode: mode) }
        reload()
        return summary
    }
}
