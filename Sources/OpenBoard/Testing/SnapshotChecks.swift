#if TEST_TOOLS
// Checks that pass or fail, unlike the shots, which a person looks at. A failed check logs a `FAILED`
// line at the end of the run and makes it exit 1, so `tools/snap.sh` and CI catch it.
import AppKit
import OpenBoardCore
import SwiftUI

extension SnapshotRunner {
    /// Checks that failed so far in this run.
    nonisolated(unsafe) static var failures: [String] = []

    /// Logs `line`, and records it as a failure unless `passed`.
    static func check(_ passed: Bool, _ line: String) {
        log(passed ? line : "\(line) [FAILED]")
        if !passed { failures.append(line) }
    }

    /// Drags one card from To Do to In Progress and straight back, again and again, on a board of a few
    /// hundred work items, the way the board's gesture drives the drag controller. Every drop has to
    /// finish at once and land where it was dropped: a drop waiting for a placeholder frame SwiftUI
    /// never sent, or a card whose frame went missing, left the board stuck until the view went away.
    /// Logs `PINGPONG` lines. (Real mouse events need a key window, which a run from a shell can't get.)
    static func checkDragPingPong(model: AppModel, window: NSWindow) async {
        guard let project = model.projects.first else { return }
        model.selectedTaskID = nil
        model.destination = .project(project.id)
        model.projectTab = .workItems
        model.clearFilters()
        model.defaults.set(WorkLayout.kanban.rawValue, forKey: SettingKey.workLayout)
        model.defaults.set(TaskSort.manual.rawValue, forKey: SettingKey.taskSort)
        let lanes = model.lanes
        guard let todo = lanes.first(where: { $0.status == .todo }),
              let doing = lanes.first(where: { $0.status == .doing })
        else {
            check(false, "PINGPONG no To Do or In Progress lane")
            return
        }
        var added: [String] = []
        for index in 0..<250 {
            if let task = try? model.store.createTask(
                laneId: lanes[index % lanes.count].id, title: "Busy board card \(index)", atTop: false
            ) { added.append(task.id) }
        }
        model.reloadTasks()
        try? await Task.sleep(for: .milliseconds(1200))
        let drag = model.boardDrag
        guard let first = model.tasks(in: todo).first else {
            check(false, "PINGPONG no card in To Do")
            return
        }
        log("PINGPONG \(model.tasks.count) work items on the board")
        var stuck = 0
        var slowest = 0.0
        for round in 0..<12 {
            let target = round.isMultiple(of: 2) ? doing : todo
            guard let task = model.tasks.first(where: { $0.id == first.id }),
                  let frame = drag.geometry.cards[task.id], let laneFrame = drag.geometry.lanes[target.id] else {
                check(false, "PINGPONG \(round): the card or its lane has no frame, so it can't be dragged")
                stuck += 1
                break
            }
            let start = CGPoint(x: frame.midX, y: frame.minY + 12)
            let end = CGPoint(x: laneFrame.midX, y: laneFrame.minY + 70)
            // A quick flick, about as fast as a hand moves a card, then release at once.
            for step in 1...8 {
                let t = CGFloat(step) / 8
                drag.update(task, location: CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t),
                            start: start, model: model)
                try? await Task.sleep(for: .milliseconds(16))
            }
            drag.end(task, model: model)
            let released = CACurrentMediaTime()
            var finished = false
            for _ in 0..<150 {
                if model.dragging == nil, drag.pointer.task == nil { finished = true; break }
                try? await Task.sleep(for: .milliseconds(5))
            }
            let elapsed = (CACurrentMediaTime() - released) * 1000
            slowest = max(slowest, elapsed)
            let lane = model.tasks.first { $0.id == task.id }.flatMap { moved in lanes.first { $0.id == moved.laneId } }
            let position = lane.flatMap { lane in model.visibleTasks(in: lane).firstIndex { $0.id == task.id } }
            let ok = finished && lane?.id == target.id && position == 0
            if !ok { stuck += 1 }
            check(ok, "PINGPONG \(round) -> \(target.name): finished \(finished) in \(Int(elapsed)) ms, "
                + "now in \(lane?.name ?? "-") at \(position.map(String.init) ?? "-")"
                + (finished ? "" : ", \(drag.testState)"))
            try? await Task.sleep(for: .milliseconds(30))
        }
        // The landing glide is 0.17 s; a drop that takes much longer is waiting on something.
        check(stuck == 0 && slowest < 600, "PINGPONG stuck \(stuck), slowest \(Int(slowest)) ms")
        for id in added { try? model.store.deleteTask(id: id) }
        model.reloadTasks()
        try? await Task.sleep(for: .milliseconds(300))
    }

    /// Scroll bars sit at the right edge of the page, not beside content capped in width, and the
    /// board's lanes have one, so a long lane shows how much more there is. Logs `SCROLLBAR` lines.
    static func checkScrollBars(model: AppModel, window: NSWindow) async {
        guard let project = model.projects.first, let content = window.contentView else { return }
        model.selectedTaskID = nil
        model.clearFilters()
        let width = content.bounds.width
        for (name, destination, tab) in [("home", Destination.home, ProjectTab.overview),
                                         ("overview", .project(project.id), .overview)] {
            model.destination = destination
            model.projectTab = tab
            try? await Task.sleep(for: .milliseconds(800))
            let page = scrollViews(in: content)
                .filter { $0.frame.height > 300 }
                .max { $0.convert($0.bounds, to: nil).width < $1.convert($1.bounds, to: nil).width }
            let frame = page.map { $0.convert($0.bounds, to: nil) } ?? .zero
            // The page card is inset from the window by the page frame, a few points.
            check(width - frame.maxX < 24 && page?.hasVerticalScroller == true,
                  "SCROLLBAR \(name): scroll view ends at \(Int(frame.maxX)) of \(Int(width)), "
                + "scroller \(page?.hasVerticalScroller == true)")
        }
        model.destination = .project(project.id)
        model.projectTab = .workItems
        model.defaults.set(WorkLayout.kanban.rawValue, forKey: SettingKey.workLayout)
        try? await Task.sleep(for: .milliseconds(800))
        // The lanes: tall, narrow scroll views on the board (the sidebar's, left of it, hides its bar).
        let board = model.boardDrag.testBoardFrame
        let lanes = scrollViews(in: content).filter {
            let frame = $0.convert($0.bounds, to: nil)
            return frame.height > 200 && frame.width < 420 && frame.minX >= board.minX
        }
        check(lanes.count >= 3 && lanes.allSatisfy(\.hasVerticalScroller),
              "SCROLLBAR board: \(lanes.count) lanes, with a scroller \(lanes.filter(\.hasVerticalScroller).count)")
    }

    /// Notes start at the top of their box, in the task panel and in the work item sheet, and the
    /// whole box is the editor. They sat in its middle when the editor was shorter than the box.
    /// Logs `NOTES` lines and saves `notes-empty-light.png`.
    static func checkNotesStartAtTop(model: AppModel, window: NSWindow, output: URL) async {
        guard let project = model.projects.first, let content = window.contentView else { return }
        model.destination = .project(project.id)
        model.projectTab = .workItems
        guard let lane = model.lanes.first(where: { $0.status == .todo }),
              let task = try? model.store.createTask(laneId: lane.id, title: "Notes alignment check", atTop: true)
        else { return }
        model.reloadTasks()
        model.selectedTaskID = task.id
        try? await Task.sleep(for: .milliseconds(900))
        NSApp.appearance = NSAppearance(named: .aqua)
        capture(window, to: output.appending(path: "notes-empty-light.png"))
        checkEditorFills(in: content, at: 150, "NOTES panel")
        model.openInSheet(task)
        try? await Task.sleep(for: .milliseconds(900))
        if let sheet = window.attachedSheet, let sheetContent = sheet.contentView {
            checkEditorFills(in: sheetContent, at: 220, "NOTES sheet")
        } else {
            check(false, "NOTES sheet didn't open")
        }
        model.taskDraft = nil
        try? await Task.sleep(for: .milliseconds(500))
        model.selectedTaskID = nil
        try? model.store.deleteTask(id: task.id)
        model.reloadTasks()
        try? await Task.sleep(for: .milliseconds(300))
    }

    /// The notes editor in `view` is at least `height` tall, and its text view fills it from the top.
    private static func checkEditorFills(in view: NSView, at height: CGFloat, _ name: String) {
        guard let editor = views(of: MarkdownTextView.self, in: view).first,
              let clip = editor.enclosingScrollView?.contentView else {
            check(false, "\(name): no notes editor")
            return
        }
        let box = clip.convert(clip.bounds, to: nil)
        let text = editor.convert(editor.bounds, to: nil)
        check(box.height >= height - 1 && abs(text.maxY - box.maxY) < 1 && text.height >= box.height - 1,
              "\(name): box \(Int(box.height)) pt, text view \(Int(text.height)) pt, top gap \(Int(box.maxY - text.maxY)) pt")
    }

    /// History entries can be deleted one at a time, and Task › Clear History… (⌃⌘H) asks, then
    /// clears all but where the work item was created. Logs `HISTORY` lines.
    static func checkHistoryDeletion(model: AppModel, window: NSWindow, output: URL) async {
        guard let project = model.projects.first else { return }
        model.destination = .project(project.id)
        model.projectTab = .workItems
        guard let lane = model.lanes.first(where: { $0.status == .todo }),
              let created = try? model.store.createTask(laneId: lane.id, title: "History check", atTop: true)
        else { return }
        var task = created
        task.priority = .high
        task = (try? model.store.updateTask(task: task)) ?? task
        task.kind = .bug
        task = (try? model.store.updateTask(task: task)) ?? task
        model.reloadTasks()
        model.selectedTaskID = task.id
        try? await Task.sleep(for: .milliseconds(500))
        let fields = { model.history(of: task).map(\.field) }
        let before = fields()
        if let priority = model.history(of: task).first(where: { $0.field == "priority" }) {
            model.deleteHistoryEntry(priority)
        }
        check(fields() == before.filter { $0 != "priority" } && before.contains("priority"),
              "HISTORY delete one: \(before) -> \(fields())")
        press("h", [.command, .control])
        try? await Task.sleep(for: .milliseconds(500))
        check(model.taskPendingHistoryClear?.id == task.id, "HISTORY ⌃⌘H asks to clear: \(model.taskPendingHistoryClear != nil)")
        if let pending = model.taskPendingHistoryClear { model.clearHistory(of: pending) }
        model.taskPendingHistoryClear = nil
        check(fields() == ["created"], "HISTORY clear -> \(fields())")
        model.selectedTaskID = nil
        try? model.store.deleteTask(id: task.id)
        model.reloadTasks()
        try? await Task.sleep(for: .milliseconds(300))
    }

    static func scrollViews(in view: NSView) -> [NSScrollView] {
        views(of: NSScrollView.self, in: view)
    }

    static func views<T: NSView>(of type: T.Type, in view: NSView) -> [T] {
        var found: [T] = []
        if let match = view as? T { found.append(match) }
        for subview in view.subviews { found += views(of: type, in: subview) }
        return found
    }
}
#endif
