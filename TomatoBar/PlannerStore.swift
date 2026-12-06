import AppKit
import Foundation
import SwiftUI

internal let plannerStore = TBPlannerStore()

class TBPlannerStore: ObservableObject {
    public let dataDirectoryURL: URL
    public let plannerJSONURL: URL

    private let ioQueue = DispatchQueue(label: "com.tomatobar.planner.io", qos: .utility)
    private let prettyEncoder: JSONEncoder = {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return enc
    }()

    private static let dismissedYesterdayKey = "TBDismissedYesterdayDate"

    private var isLoading = false
    private var pendingSaveWorkItem: DispatchWorkItem?
    private var pendingSaveSnapshot: TBPlannerData?

    // Derived O(1) in-memory indexes rebuilt on data changes
    private var taskByIdMap: [String: TBTask] = [:]
    private var eventByIdMap: [String: TBEventAnchor] = [:]
    private var tasksByDateMap: [String: [TBTask]] = [:]
    private var deadlinesByDateMap: [String: [TBTask]] = [:]
    private var sortedEvents: [TBEventAnchor] = []
    private var backlogAllCached: [TBTask] = []
    private var backlogByLabelMap: [String: [TBTask]] = [:]
    private var cachedYesterdayUnfinished: [TBTask] = []
    private var cachedUpcoming60: [TBUpcomingItem] = []

    @Published var tasks: [TBTask] = [] {
        didSet { if !isLoading { rebuildIndexes() } }
    }
    @Published var events: [TBEventAnchor] = [] {
        didSet { if !isLoading { rebuildIndexes() } }
    }
    @Published var activeTaskId: String? = nil
    @Published var labelOrder: [String] = TBTask.seedLabels
    @Published var todayDateStr: String = TBDateUtil.todayString() {
        didSet { if !isLoading && todayDateStr != oldValue { rebuildDateSensitiveCaches() } }
    }
    @Published var dismissedYesterdayDate: String? = UserDefaults.standard.string(forKey: "TBDismissedYesterdayDate") {
        didSet { if !isLoading && dismissedYesterdayDate != oldValue { rebuildDateSensitiveCaches() } }
    }

    var allLabels: [String] {
        labelOrder
    }

    private var dayChangeObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?

    init(directoryURL: URL? = nil) {
        if let dir = directoryURL {
            dataDirectoryURL = dir
        } else if let envDir = ProcessInfo.processInfo.environment["TOMATOBAR_DATA_DIR"], !envDir.isEmpty {
            dataDirectoryURL = URL(fileURLWithPath: envDir, isDirectory: true)
        } else {
            dataDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".tomatobar", isDirectory: true)
        }
        plannerJSONURL = dataDirectoryURL.appendingPathComponent("planner.json")

        load()

        dayChangeObserver = NotificationCenter.default.addObserver(
            forName: .NSCalendarDayChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refreshTodayDate()
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refreshTodayDate()
        }
    }

    deinit {
        flushPendingSave()
        if let obs = dayChangeObserver {
            NotificationCenter.default.removeObserver(obs)
        }
        if let obs = wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
        }
    }

    private func rebuildIndexes() {
        var idToTask: [String: TBTask] = [:]
        idToTask.reserveCapacity(tasks.count)
        var byDate: [String: [TBTask]] = [:]
        var byDeadline: [String: [TBTask]] = [:]
        var backlogAll: [TBTask] = []
        var backlogByLbl: [String: [TBTask]] = [:]

        for task in tasks {
            idToTask[task.id] = task
            if task.scheduledDates.isEmpty {
                if !task.isDone {
                    backlogAll.append(task)
                    backlogByLbl[task.label, default: []].append(task)
                }
            } else {
                for dateStr in task.scheduledDates {
                    byDate[dateStr, default: []].append(task)
                }
            }
            if let dl = task.deadline {
                byDeadline[dl, default: []].append(task)
            }
        }

        let daySort: (TBTask, TBTask) -> Bool = { a, b in
            if a.isDone != b.isDone { return !a.isDone }
            return a.order < b.order
        }
        for key in byDate.keys {
            byDate[key]?.sort(by: daySort)
        }
        for key in byDeadline.keys {
            byDeadline[key]?.sort(by: daySort)
        }
        backlogAll.sort { $0.order < $1.order }
        for key in backlogByLbl.keys {
            backlogByLbl[key]?.sort { $0.order < $1.order }
        }

        var idToEvent: [String: TBEventAnchor] = [:]
        idToEvent.reserveCapacity(events.count)
        for ev in events {
            idToEvent[ev.id] = ev
        }
        let orderedEvents = events.sorted { a, b in
            if a.startDate != b.startDate { return a.startDate < b.startDate }
            return a.title < b.title
        }

        taskByIdMap = idToTask
        eventByIdMap = idToEvent
        tasksByDateMap = byDate
        deadlinesByDateMap = byDeadline
        sortedEvents = orderedEvents
        backlogAllCached = backlogAll
        backlogByLabelMap = backlogByLbl

        rebuildDateSensitiveCaches()
    }

    private func rebuildDateSensitiveCaches() {
        cachedYesterdayUnfinished = computeYesterdayUnfinished(todayStr: todayDateStr)
        cachedUpcoming60 = computeUpcomingItems(base: todayDateStr, horizonDays: 60)
    }

    private func computeYesterdayUnfinished(todayStr: String) -> [TBTask] {
        if dismissedYesterdayDate == todayStr { return [] }
        let yesterday = TBDateUtil.addingDays(todayStr, -1)
        let yesterdayTasks = tasksByDateMap[yesterday] ?? []
        return yesterdayTasks.filter { !$0.isDone && !$0.scheduledDates.contains(where: { $0 >= todayStr }) }
    }

    private func computeUpcomingItems(base: String, horizonDays: Int) -> [TBUpcomingItem] {
        var result: [TBUpcomingItem] = []

        for task in tasks {
            guard let dl = task.deadline, !task.isDone else { continue }
            let diff = TBDateUtil.daysBetween(base, dl)
            if diff >= 0 && diff <= horizonDays {
                result.append(TBUpcomingItem(
                    id: "dl-\(task.id)",
                    kind: .deadline(taskId: task.id),
                    date: dl,
                    endDate: dl,
                    title: task.title,
                    daysAway: diff
                ))
            }
        }

        for ev in sortedEvents {
            let diffEnd = TBDateUtil.daysBetween(base, ev.endDate)
            let diffStart = TBDateUtil.daysBetween(base, ev.startDate)
            if diffEnd >= 0 && diffStart <= horizonDays {
                result.append(TBUpcomingItem(
                    id: "ev-\(ev.id)",
                    kind: .event(eventId: ev.id),
                    date: ev.startDate,
                    endDate: ev.endDate,
                    title: ev.title,
                    daysAway: max(0, diffStart)
                ))
            }
        }

        return result.sorted { a, b in
            if a.date != b.date { return a.date < b.date }
            return a.title < b.title
        }
    }

    func refreshTodayDate() {
        let current = TBDateUtil.todayString()
        if todayDateStr != current {
            todayDateStr = current
        }
    }

    // MARK: - Persistence

    func load() {
        isLoading = true
        defer {
            isLoading = false
            rebuildIndexes()
        }
        let fm = FileManager.default
        guard fm.fileExists(atPath: plannerJSONURL.path),
              let data = try? Data(contentsOf: plannerJSONURL),
              let decoded = try? JSONDecoder().decode(TBPlannerData.self, from: data) else {
            return
        }
        tasks = decoded.tasks
        events = decoded.events

        var resolvedOrder: [String]
        if let savedOrder = decoded.labelOrder, !savedOrder.isEmpty {
            resolvedOrder = savedOrder
        } else {
            let seedWithoutOther = TBTask.seedLabels.filter { $0 != TBTask.defaultLabel }
            let extra = (decoded.customLabels ?? []).filter { !TBTask.seedLabels.contains($0) }
            resolvedOrder = seedWithoutOther + extra + [TBTask.defaultLabel]
        }
        // Deduplicate while preserving order, ensure all task labels & "other" exist
        var seen = Set<String>()
        var cleanOrder: [String] = []
        for lbl in resolvedOrder {
            let trimmed = lbl.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && !seen.contains(trimmed) {
                seen.insert(trimmed)
                cleanOrder.append(trimmed)
            }
        }
        for t in tasks {
            if !t.label.isEmpty && !seen.contains(t.label) {
                seen.insert(t.label)
                if let otherIdx = cleanOrder.firstIndex(of: TBTask.defaultLabel) {
                    cleanOrder.insert(t.label, at: otherIdx)
                } else {
                    cleanOrder.append(t.label)
                }
            }
        }
        if !seen.contains(TBTask.defaultLabel) {
            cleanOrder.append(TBTask.defaultLabel)
        }
        labelOrder = cleanOrder

        if let aid = decoded.activeTaskId, tasks.contains(where: { $0.id == aid && !$0.isDone }) {
            activeTaskId = aid
        } else {
            activeTaskId = nil
        }
    }

    func save() {
        let payload = TBPlannerData(
            schemaVersion: 1,
            tasks: tasks,
            events: events,
            activeTaskId: activeTaskId,
            labelOrder: labelOrder,
            customLabels: nil
        )
        pendingSaveSnapshot = payload
        pendingSaveWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, let snapshot = self.pendingSaveSnapshot else { return }
            self.pendingSaveSnapshot = nil
            self.pendingSaveWorkItem = nil
            let dirURL = self.dataDirectoryURL
            let fileURL = self.plannerJSONURL
            self.ioQueue.async {
                Self.writeSnapshot(snapshot, directoryURL: dirURL, fileURL: fileURL)
            }
        }
        pendingSaveWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    func flushPendingSave() {
        pendingSaveWorkItem?.cancel()
        pendingSaveWorkItem = nil
        let snapshot = pendingSaveSnapshot
        pendingSaveSnapshot = nil
        let dirURL = dataDirectoryURL
        let fileURL = plannerJSONURL
        ioQueue.sync {
            if let snapshot = snapshot {
                Self.writeSnapshot(snapshot, directoryURL: dirURL, fileURL: fileURL)
            }
        }
    }

    private static func writeSnapshot(_ payload: TBPlannerData, directoryURL: URL, fileURL: URL) {
        let fm = FileManager.default
        if !fm.fileExists(atPath: directoryURL.path) {
            try? fm.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        }
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(payload) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    @discardableResult
    func addCustomLabel(_ raw: String) -> String? {
        let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }
        if !labelOrder.contains(clean) {
            if let otherIdx = labelOrder.firstIndex(of: TBTask.defaultLabel) {
                labelOrder.insert(clean, at: otherIdx)
            } else {
                labelOrder.append(clean)
            }
            save()
        }
        return clean
    }

    func reorderLabel(_ draggedLabel: String, relativeTo targetLabel: String, insertAfter: Bool) {
        guard draggedLabel != targetLabel,
              let fromIdx = labelOrder.firstIndex(of: draggedLabel),
              labelOrder.contains(targetLabel) else { return }
        var updated = labelOrder
        updated.remove(at: fromIdx)
        guard var toIdx = updated.firstIndex(of: targetLabel) else { return }
        if insertAfter { toIdx += 1 }
        updated.insert(draggedLabel, at: toIdx)
        labelOrder = updated
        save()
    }

    @discardableResult
    func renameLabel(from oldLabel: String, to newRaw: String) -> Bool {
        guard oldLabel != TBTask.defaultLabel else { return false }
        let newLabel = newRaw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !newLabel.isEmpty,
              newLabel != oldLabel,
              !labelOrder.contains(newLabel),
              let idx = labelOrder.firstIndex(of: oldLabel) else { return false }
        labelOrder[idx] = newLabel
        var updatedTasks = tasks
        for i in updatedTasks.indices where updatedTasks[i].label == oldLabel {
            updatedTasks[i].label = newLabel
        }
        tasks = updatedTasks
        save()
        return true
    }

    @discardableResult
    func deleteLabel(_ label: String) -> Bool {
        guard label != TBTask.defaultLabel else { return false }
        guard labelOrder.contains(label) else { return false }
        labelOrder.removeAll { $0 == label }
        var updatedTasks = tasks
        for i in updatedTasks.indices where updatedTasks[i].label == label {
            updatedTasks[i].label = TBTask.defaultLabel
        }
        tasks = updatedTasks
        save()
        return true
    }

    // MARK: - Queries

    var activeTask: TBTask? {
        guard let aid = activeTaskId else { return nil }
        return taskByIdMap[aid]
    }

    func task(byId id: String?) -> TBTask? {
        guard let id = id else { return nil }
        return taskByIdMap[id]
    }

    func event(byId id: String?) -> TBEventAnchor? {
        guard let id = id else { return nil }
        return eventByIdMap[id]
    }

    /// Undone tasks first in user order, completed tasks automatically at tail.
    func tasksForDate(_ dateStr: String) -> [TBTask] {
        tasksByDateMap[dateStr] ?? []
    }

    func backlogTasks() -> [TBTask] {
        backlogAllCached
    }

    func backlogTasks(forLabel label: String) -> [TBTask] {
        backlogByLabelMap[label] ?? []
    }

    func deadlinesForDate(_ dateStr: String) -> [TBTask] {
        deadlinesByDateMap[dateStr] ?? []
    }

    func eventsForDate(_ dateStr: String) -> [TBEventAnchor] {
        guard !sortedEvents.isEmpty else { return [] }
        return sortedEvents.filter { dateStr >= $0.startDate && dateStr <= $0.endDate }
    }

    func yesterdayUnfinished(today: String? = nil) -> [TBTask] {
        if today == nil || today == todayDateStr {
            return cachedYesterdayUnfinished
        }
        return computeYesterdayUnfinished(todayStr: today!)
    }

    func upcomingItems(from today: String? = nil, horizonDays: Int = 60) -> [TBUpcomingItem] {
        if (today == nil || today == todayDateStr) && horizonDays == 60 {
            return cachedUpcoming60
        }
        return computeUpcomingItems(base: today ?? todayDateStr, horizonDays: horizonDays)
    }

    func otherActiveTasks(excludingDate dateStr: String) -> [TBTask] {
        tasks
            .filter { !$0.isDone && !$0.scheduledDates.contains(dateStr) }
            .sorted { $0.order < $1.order }
    }

    // MARK: - Task Mutations

    @discardableResult
    func addTask(
        title: String,
        scheduledDates: [String] = [],
        deadline: String? = nil,
        label: String = TBTask.defaultLabel,
        link: String? = nil,
        note: String? = nil
    ) -> TBTask? {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }
        let nextOrder = (tasks.map(\.order).max() ?? 0) + 1
        let uniqueSortedDates = Array(Set(scheduledDates)).sorted()
        let cleanDeadline = (deadline?.isEmpty == false) ? deadline : nil
        let cleanLabel = normalizedLabel(label)
        let cleanLink = normalizedLink(link)
        let cleanNote = normalizedNote(note)
        let task = TBTask(
            id: UUID().uuidString,
            title: clean,
            isDone: false,
            scheduledDates: uniqueSortedDates,
            deadline: cleanDeadline,
            label: cleanLabel,
            link: cleanLink,
            note: cleanNote,
            order: nextOrder,
            createdAt: TBDateUtil.isoNow(),
            completedAt: nil
        )
        tasks.append(task)
        save()
        return task
    }

    func updateTask(
        id: String,
        title: String,
        scheduledDates: [String],
        deadline: String?,
        label: String? = nil,
        link: String?? = nil,
        note: String?? = nil
    ) {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, let idx = tasks.firstIndex(where: { $0.id == id }) else { return }
        tasks[idx].title = clean
        tasks[idx].scheduledDates = Array(Set(scheduledDates)).sorted()
        tasks[idx].deadline = (deadline?.isEmpty == false) ? deadline : nil
        if let label = label {
            tasks[idx].label = normalizedLabel(label)
        }
        if let linkOpt = link {
            tasks[idx].link = normalizedLink(linkOpt)
        }
        if let noteOpt = note {
            tasks[idx].note = normalizedNote(noteOpt)
        }
        save()
    }

    private func normalizedLabel(_ raw: String) -> String {
        let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return TBTask.defaultLabel }
        if !labelOrder.contains(clean) {
            if let otherIdx = labelOrder.firstIndex(of: TBTask.defaultLabel) {
                labelOrder.insert(clean, at: otherIdx)
            } else {
                labelOrder.append(clean)
            }
        }
        return clean
    }

    func setTaskLabel(taskId: String, label: String) {
        guard let idx = tasks.firstIndex(where: { $0.id == taskId }) else { return }
        let clean = normalizedLabel(label)
        guard tasks[idx].label != clean else { return }
        tasks[idx].label = clean
        save()
    }

    func reorderBacklogTask(moving draggedId: String, toLabel targetLabel: String, relativeTo targetTaskId: String?, insertAfter: Bool) {
        var updatedTasks = tasks
        guard let draggedIdx = updatedTasks.firstIndex(where: { $0.id == draggedId }) else { return }
        let cleanLabel = normalizedLabel(targetLabel)
        updatedTasks[draggedIdx].label = cleanLabel

        guard let targetId = targetTaskId, targetId != draggedId else {
            tasks = updatedTasks
            save()
            return
        }

        let groupTasks = updatedTasks
            .filter { $0.scheduledDates.isEmpty && !$0.isDone && $0.label == cleanLabel }
            .sorted { $0.order < $1.order }
        var ids = groupTasks.map(\.id)
        guard let fromIdx = ids.firstIndex(of: draggedId),
              ids.contains(targetId) else {
            tasks = updatedTasks
            save()
            return
        }
        ids.remove(at: fromIdx)
        guard var toIdx = ids.firstIndex(of: targetId) else {
            tasks = updatedTasks
            save()
            return
        }
        if insertAfter { toIdx += 1 }
        ids.insert(draggedId, at: toIdx)

        let existingOrders = groupTasks.map(\.order).sorted()
        let hasUniqueOrders = Set(existingOrders).count == ids.count
        let fallbackBase = (updatedTasks.map(\.order).max() ?? 0) + 1
        for (i, id) in ids.enumerated() {
            if let tIdx = updatedTasks.firstIndex(where: { $0.id == id }) {
                updatedTasks[tIdx].order = hasUniqueOrders ? existingOrders[i] : (fallbackBase + i)
            }
        }
        tasks = updatedTasks
        save()
    }

    private func normalizedLink(_ raw: String?) -> String? {
        guard let raw = raw else { return nil }
        let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? nil : clean
    }

    private func normalizedNote(_ raw: String?) -> String? {
        guard let raw = raw else { return nil }
        let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? nil : clean
    }

    func renameTask(id: String, title: String) {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, let idx = tasks.firstIndex(where: { $0.id == id }) else { return }
        tasks[idx].title = clean
        save()
    }

    func toggleTaskDone(id: String, timerIsIdle: Bool = true) {
        guard let idx = tasks.firstIndex(where: { $0.id == id }) else { return }
        tasks[idx].isDone.toggle()
        if tasks[idx].isDone {
            tasks[idx].completedAt = TBDateUtil.isoNow()
            if timerIsIdle && activeTaskId == id {
                activeTaskId = nil
            }
        } else {
            tasks[idx].completedAt = nil
        }
        save()
    }

    func deleteTask(id: String) {
        tasks.removeAll { $0.id == id }
        if activeTaskId == id {
            activeTaskId = nil
        }
        save()
    }

    func setActiveTask(id: String?) {
        if let id = id, tasks.contains(where: { $0.id == id && !$0.isDone }) {
            activeTaskId = id
        } else {
            activeTaskId = nil
        }
        save()
    }

    func clearActiveTaskIfDone() {
        if let active = activeTask, active.isDone {
            activeTaskId = nil
            save()
        }
    }

    func scheduleTaskToDate(taskId: String, dateStr: String) {
        guard let idx = tasks.firstIndex(where: { $0.id == taskId }) else { return }
        if !tasks[idx].scheduledDates.contains(dateStr) {
            tasks[idx].scheduledDates.append(dateStr)
            tasks[idx].scheduledDates.sort()
            save()
        }
    }

    func moveTaskOccurrence(taskId: String, from sourceDate: String, to targetDate: String) {
        guard sourceDate != targetDate, let idx = tasks.firstIndex(where: { $0.id == taskId }) else { return }
        var dates = tasks[idx].scheduledDates.filter { $0 != sourceDate }
        if !dates.contains(targetDate) {
            dates.append(targetDate)
        }
        tasks[idx].scheduledDates = dates.sorted()
        save()
    }

    func unscheduleTaskOccurrence(taskId: String, from sourceDate: String, newLabel: String? = nil) {
        guard let idx = tasks.firstIndex(where: { $0.id == taskId }) else { return }
        tasks[idx].scheduledDates.removeAll { $0 == sourceDate }
        if let lbl = newLabel {
            tasks[idx].label = normalizedLabel(lbl)
        }
        save()
    }

    func moveTaskToBacklog(taskId: String) {
        guard let idx = tasks.firstIndex(where: { $0.id == taskId }) else { return }
        tasks[idx].scheduledDates = []
        save()
    }

    func moveTaskDeadline(taskId: String, to targetDate: String) {
        guard let idx = tasks.firstIndex(where: { $0.id == taskId }) else { return }
        guard tasks[idx].deadline != targetDate else { return }
        tasks[idx].deadline = targetDate
        save()
    }

    func reorderUndoneTasks(on dateStr: String, moving draggedId: String, relativeTo targetId: String, insertAfter: Bool) {
        guard draggedId != targetId else { return }
        let undone = tasksForDate(dateStr).filter { !$0.isDone }
        var ids = undone.map(\.id)
        guard let fromIdx = ids.firstIndex(of: draggedId),
              ids.contains(targetId) else { return }

        ids.remove(at: fromIdx)
        guard var toIdx = ids.firstIndex(of: targetId) else { return }
        if insertAfter { toIdx += 1 }
        ids.insert(draggedId, at: toIdx)

        let existingOrders = undone.map(\.order).sorted()
        let hasUniqueOrders = Set(existingOrders).count == ids.count
        let fallbackBase = (tasks.map(\.order).max() ?? 0) + 1
        var updatedTasks = tasks
        for (i, id) in ids.enumerated() {
            if let taskIdx = updatedTasks.firstIndex(where: { $0.id == id }) {
                updatedTasks[taskIdx].order = hasUniqueOrders ? existingOrders[i] : (fallbackBase + i)
            }
        }
        tasks = updatedTasks
        save()
    }

    func dismissYesterdayBanner() {
        dismissedYesterdayDate = todayDateStr
        UserDefaults.standard.set(todayDateStr, forKey: Self.dismissedYesterdayKey)
    }

    // MARK: - Event Anchor Mutations

    @discardableResult
    func addEvent(title: String, startDate: String, endDate: String) -> TBEventAnchor? {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }
        let clampedEnd = endDate >= startDate ? endDate : startDate
        let ev = TBEventAnchor(
            id: UUID().uuidString,
            title: clean,
            startDate: startDate,
            endDate: clampedEnd
        )
        events.append(ev)
        save()
        return ev
    }

    func updateEvent(id: String, title: String, startDate: String, endDate: String) {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, let idx = events.firstIndex(where: { $0.id == id }) else { return }
        events[idx].title = clean
        events[idx].startDate = startDate
        events[idx].endDate = endDate >= startDate ? endDate : startDate
        save()
    }

    func renameEvent(id: String, title: String) {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, let idx = events.firstIndex(where: { $0.id == id }) else { return }
        events[idx].title = clean
        save()
    }

    func moveEvent(id: String, from sourceDate: String? = nil, to targetDate: String) {
        guard let idx = events.firstIndex(where: { $0.id == id }) else { return }
        let anchor = sourceDate ?? events[idx].startDate
        let delta = TBDateUtil.daysBetween(anchor, targetDate)
        guard delta != 0 else { return }
        events[idx].startDate = TBDateUtil.addingDays(events[idx].startDate, delta)
        events[idx].endDate = TBDateUtil.addingDays(events[idx].endDate, delta)
        save()
    }

    func deleteEvent(id: String) {
        events.removeAll { $0.id == id }
        save()
    }
}
