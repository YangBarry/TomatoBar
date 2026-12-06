import AppKit
import Foundation
import SwiftUI

internal let plannerStore = TBPlannerStore()

class TBPlannerStore: ObservableObject {
    private struct FileSignature: Equatable {
        let size: UInt64
        let mtime: Date
    }

    @Published public private(set) var dataDirectoryURL: URL
    public var plannerJSONURL: URL {
        dataDirectoryURL.appendingPathComponent("planner.json")
    }

    private static let ioQueueKey = DispatchSpecificKey<UInt8>()
    private let ioQueue = DispatchQueue(label: "com.tomatobar.planner.io", qos: .utility)

    private static let dismissedYesterdayKey = "TBDismissedYesterdayDate"

    private var isLoading = false
    private var hasLoadedInitialState = false
    private var pendingSaveWorkItem: DispatchWorkItem?
    private var pendingSaveSnapshot: TBPlannerData?
    private var deletedTasks: [String: String] = [:]
    private var deletedEvents: [String: String] = [:]
    private var metadataUpdatedAt: String? = nil

    // Accessed strictly on ioQueue
    private var lastSyncedDiskData: Data? = nil
    private var lastCheckedDiskSignature: FileSignature? = nil
    private var dirWatchSource: DispatchSourceFileSystemObject?
    private var dirWatchDebounceItem: DispatchWorkItem?
    private var decodeRetryItem: DispatchWorkItem?
    private var activeDirectoryGeneration: UInt64 = 0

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
    private var becomeActiveObserver: NSObjectProtocol?

    init(directoryURL: URL? = nil) {
        ioQueue.setSpecific(key: Self.ioQueueKey, value: 1)
        dataDirectoryURL = TBStorageConfig.resolvedDataDirectoryURL(explicit: directoryURL)

        load()
        startDirectoryWatcher()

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
            guard let self = self else { return }
            self.refreshTodayDate()
            self.syncFromDiskIfNeeded()
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
                self?.syncFromDiskIfNeeded()
            }
        }
        becomeActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.syncFromDiskIfNeeded()
        }
    }

    deinit {
        flushPendingSave()
        stopDirectoryWatcherSync()
        if let obs = dayChangeObserver {
            NotificationCenter.default.removeObserver(obs)
        }
        if let obs = wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
        }
        if let obs = becomeActiveObserver {
            NotificationCenter.default.removeObserver(obs)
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

    // MARK: - Persistence & Multi-Device Sync

    private static func fileSignature(for url: URL) -> FileSignature? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? UInt64,
              let mtime = attrs[.modificationDate] as? Date else {
            return nil
        }
        return FileSignature(size: size, mtime: mtime)
    }

    private static func conflictFileURLs(in dirURL: URL) -> [URL] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dirURL.path) else {
            return []
        }
        return names
            .filter { TBStorageConfig.isConflictCopy(filename: $0, prefix: "planner", suffix: ".json") }
            .sorted()
            .map { dirURL.appendingPathComponent($0) }
    }

    private static func encodePlannerData(_ payload: TBPlannerData) -> Data? {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try? enc.encode(payload)
    }

    private static func ensureDirectoryExists(_ dirURL: URL) {
        let fm = FileManager.default
        if !fm.fileExists(atPath: dirURL.path) {
            try? fm.createDirectory(at: dirURL, withIntermediateDirectories: true)
        }
    }

    private func currentPlannerDataSnapshot() -> TBPlannerData {
        let prunedTaskTombstones = TBPlannerData.pruneTombstones(deletedTasks)
        let prunedEventTombstones = TBPlannerData.pruneTombstones(deletedEvents)
        return TBPlannerData(
            schemaVersion: 1,
            tasks: tasks,
            events: events,
            activeTaskId: activeTaskId,
            labelOrder: labelOrder,
            customLabels: nil,
            updatedAt: metadataUpdatedAt,
            deletedTasks: prunedTaskTombstones.isEmpty ? nil : prunedTaskTombstones,
            deletedEvents: prunedEventTombstones.isEmpty ? nil : prunedEventTombstones
        )
    }

    private func applyPlannerDataOnMain(_ decoded: TBPlannerData) {
        isLoading = true
        defer {
            isLoading = false
            rebuildIndexes()
        }
        tasks = decoded.tasks
        events = decoded.events
        labelOrder = TBPlannerData.normalizedLabelOrder(
            primary: decoded.labelOrder,
            legacyCustomLabels: decoded.customLabels,
            tasks: decoded.tasks
        )
        if let aid = decoded.activeTaskId, tasks.contains(where: { $0.id == aid && !$0.isDone }) {
            activeTaskId = aid
        } else {
            activeTaskId = nil
        }
        metadataUpdatedAt = decoded.updatedAt
        deletedTasks = decoded.deletedTasks ?? [:]
        deletedEvents = decoded.deletedEvents ?? [:]
        hasLoadedInitialState = true
    }

    private func startDirectoryWatcher() {
        let dirURL = dataDirectoryURL
        ioQueue.async { [weak self] in
            guard let self = self else { return }
            self.teardownDirectoryWatcherUnlocked()
            Self.ensureDirectoryExists(dirURL)
            let fd = open(dirURL.path, O_EVTONLY)
            guard fd >= 0 else { return }
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd,
                eventMask: [.write, .rename, .delete, .extend, .attrib],
                queue: self.ioQueue
            )
            source.setEventHandler { [weak self] in
                guard let self = self else { return }
                self.dirWatchDebounceItem?.cancel()
                let work = DispatchWorkItem { [weak self] in
                    self?.syncFromDiskIfNeeded()
                }
                self.dirWatchDebounceItem = work
                self.ioQueue.asyncAfter(deadline: .now() + 0.25, execute: work)
            }
            source.setCancelHandler {
                close(fd)
            }
            self.dirWatchSource = source
            source.resume()
        }
    }

    private func teardownDirectoryWatcherUnlocked() {
        dirWatchDebounceItem?.cancel()
        dirWatchDebounceItem = nil
        decodeRetryItem?.cancel()
        decodeRetryItem = nil
        if let source = dirWatchSource {
            dirWatchSource = nil
            source.cancel()
        }
    }

    private func onIOQueueSync<T>(_ work: () -> T) -> T {
        if DispatchQueue.getSpecific(key: Self.ioQueueKey) != nil {
            return work()
        }
        return ioQueue.sync(execute: work)
    }

    private func stopDirectoryWatcherSync() {
        onIOQueueSync {
            teardownDirectoryWatcherUnlocked()
        }
    }

    func load() {
        let dirURL = dataDirectoryURL
        let fileURL = plannerJSONURL
        Self.ensureDirectoryExists(dirURL)

        let decoder = JSONDecoder()
        let diskBytes = try? Data(contentsOf: fileURL)
        let primaryDecoded = diskBytes.flatMap { try? decoder.decode(TBPlannerData.self, from: $0) }
        let conflictURLs = Self.conflictFileURLs(in: dirURL)
        var decodedConflicts: [(URL, TBPlannerData)] = []
        for url in conflictURLs {
            if let data = try? Data(contentsOf: url),
               let parsed = try? decoder.decode(TBPlannerData.self, from: data) {
                decodedConflicts.append((url, parsed))
            }
        }

        if primaryDecoded == nil && decodedConflicts.isEmpty {
            ioQueue.sync {
                self.lastSyncedDiskData = diskBytes
                self.lastCheckedDiskSignature = Self.fileSignature(for: fileURL)
            }
            isLoading = true
            tasks = []
            events = []
            activeTaskId = nil
            labelOrder = TBTask.seedLabels
            metadataUpdatedAt = nil
            deletedTasks = [:]
            deletedEvents = [:]
            hasLoadedInitialState = false
            isLoading = false
            rebuildIndexes()
            return
        }

        var merged = primaryDecoded ?? decodedConflicts[0].1
        let conflictsToFold = primaryDecoded == nil ? Array(decodedConflicts.dropFirst()) : decodedConflicts
        for (_, conflictData) in conflictsToFold {
            merged = TBPlannerData.merged(local: merged, remote: conflictData)
        }

        var finalDiskBytes = diskBytes
        if !decodedConflicts.isEmpty || primaryDecoded == nil {
            if let encoded = Self.encodePlannerData(merged) {
                do {
                    try encoded.write(to: fileURL, options: .atomic)
                    finalDiskBytes = encoded
                    for (url, _) in decodedConflicts {
                        try? FileManager.default.removeItem(at: url)
                    }
                } catch {
                    // Keep conflict files intact if atomic write fails
                }
            }
        }

        let finalSig = Self.fileSignature(for: fileURL)
        ioQueue.sync {
            self.lastSyncedDiskData = finalDiskBytes
            self.lastCheckedDiskSignature = finalSig
        }

        applyPlannerDataOnMain(merged)
    }

    func syncFromDiskIfNeeded(completion: (() -> Void)? = nil) {
        let captureOnMain = { [weak self] in
            guard let self = self else {
                completion?()
                return
            }
            let localSnapshot = self.pendingSaveSnapshot ?? self.currentPlannerDataSnapshot()
            let hasLocalState = self.hasLoadedInitialState
                || !self.tasks.isEmpty
                || !self.events.isEmpty
                || !self.deletedTasks.isEmpty
                || !self.deletedEvents.isEmpty
            let dirURL = self.dataDirectoryURL
            let fileURL = self.plannerJSONURL

            self.ioQueue.async { [weak self] in
                guard let self = self else {
                    if let completion = completion {
                        DispatchQueue.main.async(execute: completion)
                    }
                    return
                }
                let gen = self.activeDirectoryGeneration
                let conflictURLs = Self.conflictFileURLs(in: dirURL)
                let currentSig = Self.fileSignature(for: fileURL)

                if conflictURLs.isEmpty && currentSig == self.lastCheckedDiskSignature {
                    if let completion = completion {
                        DispatchQueue.main.async(execute: completion)
                    }
                    return
                }

                let diskBytes = try? Data(contentsOf: fileURL)
                if conflictURLs.isEmpty && diskBytes == self.lastSyncedDiskData {
                    self.lastCheckedDiskSignature = currentSig
                    if let completion = completion {
                        DispatchQueue.main.async(execute: completion)
                    }
                    return
                }

                let decoder = JSONDecoder()
                var remoteData: TBPlannerData? = nil
                if let diskBytes = diskBytes, !diskBytes.isEmpty {
                    guard let decoded = try? decoder.decode(TBPlannerData.self, from: diskBytes) else {
                        // Transient mid-sync partial file: schedule one retry without clobbering memory
                        self.decodeRetryItem?.cancel()
                        let retry = DispatchWorkItem { [weak self] in
                            self?.syncFromDiskIfNeeded()
                        }
                        self.decodeRetryItem = retry
                        self.ioQueue.asyncAfter(deadline: .now() + 0.3, execute: retry)
                        if let completion = completion {
                            DispatchQueue.main.async(execute: completion)
                        }
                        return
                    }
                    remoteData = decoded
                }

                var decodedConflicts: [(URL, TBPlannerData)] = []
                for url in conflictURLs {
                    if let data = try? Data(contentsOf: url),
                       let parsed = try? decoder.decode(TBPlannerData.self, from: data) {
                        decodedConflicts.append((url, parsed))
                    }
                }

                guard remoteData != nil || !decodedConflicts.isEmpty else {
                    self.lastCheckedDiskSignature = currentSig
                    if let completion = completion {
                        DispatchQueue.main.async(execute: completion)
                    }
                    return
                }

                var merged: TBPlannerData
                if let remote = remoteData {
                    merged = hasLocalState ? TBPlannerData.merged(local: localSnapshot, remote: remote) : remote
                } else {
                    let firstConflict = decodedConflicts[0].1
                    merged = hasLocalState ? TBPlannerData.merged(local: localSnapshot, remote: firstConflict) : firstConflict
                }
                let remainingConflicts = remoteData != nil ? decodedConflicts : Array(decodedConflicts.dropFirst())
                for (_, conflictData) in remainingConflicts {
                    merged = TBPlannerData.merged(local: merged, remote: conflictData)
                }

                let needsWriteBack: Bool
                if !decodedConflicts.isEmpty || remoteData == nil {
                    needsWriteBack = true
                } else if let remote = remoteData {
                    needsWriteBack = !TBPlannerData.semanticallyEquivalent(merged, remote)
                } else {
                    needsWriteBack = false
                }

                if needsWriteBack {
                    if let encoded = Self.encodePlannerData(merged) {
                        do {
                            Self.ensureDirectoryExists(dirURL)
                            try encoded.write(to: fileURL, options: .atomic)
                            self.lastSyncedDiskData = encoded
                            self.lastCheckedDiskSignature = Self.fileSignature(for: fileURL)
                            for (url, _) in decodedConflicts {
                                try? FileManager.default.removeItem(at: url)
                            }
                        } catch {
                            // Preserve conflict files if atomic write fails
                        }
                    }
                } else {
                    self.lastSyncedDiskData = diskBytes
                    self.lastCheckedDiskSignature = currentSig
                }

                DispatchQueue.main.async { [weak self] in
                    guard let self = self else {
                        completion?()
                        return
                    }
                    let currentSnapshot = self.currentPlannerDataSnapshot()
                    let effectiveMerged = self.pendingSaveSnapshot != nil
                        ? TBPlannerData.merged(local: self.pendingSaveSnapshot!, remote: merged)
                        : merged
                    if self.pendingSaveSnapshot != nil {
                        self.pendingSaveSnapshot = effectiveMerged
                    }
                    if self.activeDirectoryGeneration == gen,
                       !TBPlannerData.semanticallyEquivalent(effectiveMerged, currentSnapshot) || !self.hasLoadedInitialState {
                        self.applyPlannerDataOnMain(effectiveMerged)
                    }
                    completion?()
                }
            }
        }

        if Thread.isMainThread {
            captureOnMain()
        } else {
            DispatchQueue.main.async(execute: captureOnMain)
        }
    }

    func switchDataDirectory(to newURL: URL, seedFromCurrentIfEmpty: Bool) {
        let standardized = newURL.standardizedFileURL
        flushPendingSave()
        stopDirectoryWatcherSync()

        ioQueue.sync {
            self.activeDirectoryGeneration &+= 1
            self.lastSyncedDiskData = nil
            self.lastCheckedDiskSignature = nil
        }

        dataDirectoryURL = standardized
        Self.ensureDirectoryExists(standardized)

        if seedFromCurrentIfEmpty {
            let hasContent = !tasks.isEmpty || !events.isEmpty || !deletedTasks.isEmpty || !deletedEvents.isEmpty
            if hasContent {
                let snapshot = currentPlannerDataSnapshot()
                let fileURL = plannerJSONURL
                let gen = ioQueue.sync { self.activeDirectoryGeneration }
                ioQueue.sync {
                    self.persistSnapshotMergingDisk(snapshot, directoryURL: standardized, fileURL: fileURL, generation: gen)
                }
                hasLoadedInitialState = true
            } else {
                load()
            }
        } else {
            pendingSaveWorkItem?.cancel()
            pendingSaveWorkItem = nil
            pendingSaveSnapshot = nil
            load()
        }

        startDirectoryWatcher()
    }

    func save() {
        hasLoadedInitialState = true
        let payload = currentPlannerDataSnapshot()
        pendingSaveSnapshot = payload
        pendingSaveWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, let snapshot = self.pendingSaveSnapshot else { return }
            self.pendingSaveSnapshot = nil
            self.pendingSaveWorkItem = nil
            let dirURL = self.dataDirectoryURL
            let fileURL = self.plannerJSONURL
            self.ioQueue.async {
                let gen = self.activeDirectoryGeneration
                self.persistSnapshotMergingDisk(snapshot, directoryURL: dirURL, fileURL: fileURL, generation: gen)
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
        onIOQueueSync {
            if let snapshot = snapshot {
                let gen = self.activeDirectoryGeneration
                self.persistSnapshotMergingDisk(snapshot, directoryURL: dirURL, fileURL: fileURL, generation: gen)
            }
        }
    }

    /// Runs strictly on ioQueue.
    private func persistSnapshotMergingDisk(_ snapshot: TBPlannerData, directoryURL: URL, fileURL: URL, generation: UInt64) {
        guard activeDirectoryGeneration == generation else { return }
        Self.ensureDirectoryExists(directoryURL)

        let decoder = JSONDecoder()
        let conflictURLs = Self.conflictFileURLs(in: directoryURL)
        let diskBytes = try? Data(contentsOf: fileURL)
        let diskChangedExternally = (diskBytes != nil && diskBytes != lastSyncedDiskData)

        var merged = snapshot
        var decodedConflicts: [(URL, TBPlannerData)] = []

        if diskChangedExternally, let diskBytes = diskBytes,
           let remoteData = try? decoder.decode(TBPlannerData.self, from: diskBytes) {
            merged = TBPlannerData.merged(local: merged, remote: remoteData)
        }
        for url in conflictURLs {
            if let data = try? Data(contentsOf: url),
               let parsed = try? decoder.decode(TBPlannerData.self, from: data) {
                decodedConflicts.append((url, parsed))
                merged = TBPlannerData.merged(local: merged, remote: parsed)
            }
        }

        // Ensure tombstones are pruned even on clean writes
        let prunedTaskDel = TBPlannerData.pruneTombstones(merged.deletedTasks ?? [:])
        let prunedEventDel = TBPlannerData.pruneTombstones(merged.deletedEvents ?? [:])
        merged.deletedTasks = prunedTaskDel.isEmpty ? nil : prunedTaskDel
        merged.deletedEvents = prunedEventDel.isEmpty ? nil : prunedEventDel

        guard let encoded = Self.encodePlannerData(merged) else { return }
        do {
            try encoded.write(to: fileURL, options: .atomic)
            self.lastSyncedDiskData = encoded
            self.lastCheckedDiskSignature = Self.fileSignature(for: fileURL)
            for (url, _) in decodedConflicts {
                try? FileManager.default.removeItem(at: url)
            }
        } catch {
            return
        }

        if !TBPlannerData.semanticallyEquivalent(merged, snapshot) {
            DispatchQueue.main.async { [weak self] in
                guard let self = self, self.activeDirectoryGeneration == generation else { return }
                let current = self.currentPlannerDataSnapshot()
                let reconciled = TBPlannerData.merged(local: current, remote: merged)
                if !TBPlannerData.semanticallyEquivalent(reconciled, current) {
                    self.applyPlannerDataOnMain(reconciled)
                }
            }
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
            metadataUpdatedAt = TBDateUtil.isoTimestampNow()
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
        metadataUpdatedAt = TBDateUtil.isoTimestampNow()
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
        let now = TBDateUtil.isoTimestampNow()
        labelOrder[idx] = newLabel
        var updatedTasks = tasks
        for i in updatedTasks.indices where updatedTasks[i].label == oldLabel {
            updatedTasks[i].label = newLabel
            updatedTasks[i].updatedAt = now
        }
        tasks = updatedTasks
        metadataUpdatedAt = now
        save()
        return true
    }

    @discardableResult
    func deleteLabel(_ label: String) -> Bool {
        guard label != TBTask.defaultLabel else { return false }
        guard labelOrder.contains(label) else { return false }
        let now = TBDateUtil.isoTimestampNow()
        labelOrder.removeAll { $0 == label }
        var updatedTasks = tasks
        for i in updatedTasks.indices where updatedTasks[i].label == label {
            updatedTasks[i].label = TBTask.defaultLabel
            updatedTasks[i].updatedAt = now
        }
        tasks = updatedTasks
        metadataUpdatedAt = now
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
        let now = TBDateUtil.isoTimestampNow()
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
            completedAt: nil,
            updatedAt: now
        )
        deletedTasks.removeValue(forKey: task.id)
        tasks.append(task)
        metadataUpdatedAt = now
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
        let now = TBDateUtil.isoTimestampNow()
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
        tasks[idx].updatedAt = now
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
            metadataUpdatedAt = TBDateUtil.isoTimestampNow()
        }
        return clean
    }

    func setTaskLabel(taskId: String, label: String) {
        guard let idx = tasks.firstIndex(where: { $0.id == taskId }) else { return }
        let clean = normalizedLabel(label)
        guard tasks[idx].label != clean else { return }
        tasks[idx].label = clean
        tasks[idx].updatedAt = TBDateUtil.isoTimestampNow()
        save()
    }

    func reorderBacklogTask(moving draggedId: String, toLabel targetLabel: String, relativeTo targetTaskId: String?, insertAfter: Bool) {
        var updatedTasks = tasks
        guard let draggedIdx = updatedTasks.firstIndex(where: { $0.id == draggedId }) else { return }
        let now = TBDateUtil.isoTimestampNow()
        let cleanLabel = normalizedLabel(targetLabel)
        if updatedTasks[draggedIdx].label != cleanLabel {
            updatedTasks[draggedIdx].label = cleanLabel
            updatedTasks[draggedIdx].updatedAt = now
        }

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
                let newOrder = hasUniqueOrders ? existingOrders[i] : (fallbackBase + i)
                if updatedTasks[tIdx].order != newOrder {
                    updatedTasks[tIdx].order = newOrder
                    updatedTasks[tIdx].updatedAt = now
                }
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
        tasks[idx].updatedAt = TBDateUtil.isoTimestampNow()
        save()
    }

    func toggleTaskDone(id: String, timerIsIdle: Bool = true) {
        guard let idx = tasks.firstIndex(where: { $0.id == id }) else { return }
        let now = TBDateUtil.isoTimestampNow()
        tasks[idx].isDone.toggle()
        if tasks[idx].isDone {
            tasks[idx].completedAt = TBDateUtil.isoNow()
            if timerIsIdle && activeTaskId == id {
                activeTaskId = nil
                metadataUpdatedAt = now
            }
        } else {
            tasks[idx].completedAt = nil
        }
        tasks[idx].updatedAt = now
        save()
    }

    func deleteTask(id: String) {
        let now = TBDateUtil.isoTimestampNow()
        tasks.removeAll { $0.id == id }
        deletedTasks[id] = now
        if activeTaskId == id {
            activeTaskId = nil
            metadataUpdatedAt = now
        }
        save()
    }

    func setActiveTask(id: String?) {
        if let id = id, tasks.contains(where: { $0.id == id && !$0.isDone }) {
            activeTaskId = id
        } else {
            activeTaskId = nil
        }
        metadataUpdatedAt = TBDateUtil.isoTimestampNow()
        save()
    }

    func clearActiveTaskIfDone() {
        if let active = activeTask, active.isDone {
            activeTaskId = nil
            metadataUpdatedAt = TBDateUtil.isoTimestampNow()
            save()
        }
    }

    func scheduleTaskToDate(taskId: String, dateStr: String) {
        guard let idx = tasks.firstIndex(where: { $0.id == taskId }) else { return }
        if !tasks[idx].scheduledDates.contains(dateStr) {
            tasks[idx].scheduledDates.append(dateStr)
            tasks[idx].scheduledDates.sort()
            tasks[idx].updatedAt = TBDateUtil.isoTimestampNow()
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
        tasks[idx].updatedAt = TBDateUtil.isoTimestampNow()
        save()
    }

    func unscheduleTaskOccurrence(taskId: String, from sourceDate: String, newLabel: String? = nil) {
        guard let idx = tasks.firstIndex(where: { $0.id == taskId }) else { return }
        tasks[idx].scheduledDates.removeAll { $0 == sourceDate }
        if let lbl = newLabel {
            tasks[idx].label = normalizedLabel(lbl)
        }
        tasks[idx].updatedAt = TBDateUtil.isoTimestampNow()
        save()
    }

    func moveTaskToBacklog(taskId: String) {
        guard let idx = tasks.firstIndex(where: { $0.id == taskId }) else { return }
        tasks[idx].scheduledDates = []
        tasks[idx].updatedAt = TBDateUtil.isoTimestampNow()
        save()
    }

    func moveTaskDeadline(taskId: String, to targetDate: String) {
        guard let idx = tasks.firstIndex(where: { $0.id == taskId }) else { return }
        guard tasks[idx].deadline != targetDate else { return }
        tasks[idx].deadline = targetDate
        tasks[idx].updatedAt = TBDateUtil.isoTimestampNow()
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
        let now = TBDateUtil.isoTimestampNow()
        var updatedTasks = tasks
        for (i, id) in ids.enumerated() {
            if let taskIdx = updatedTasks.firstIndex(where: { $0.id == id }) {
                let newOrder = hasUniqueOrders ? existingOrders[i] : (fallbackBase + i)
                if updatedTasks[taskIdx].order != newOrder {
                    updatedTasks[taskIdx].order = newOrder
                    updatedTasks[taskIdx].updatedAt = now
                }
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
        let now = TBDateUtil.isoTimestampNow()
        let ev = TBEventAnchor(
            id: UUID().uuidString,
            title: clean,
            startDate: startDate,
            endDate: clampedEnd,
            updatedAt: now
        )
        deletedEvents.removeValue(forKey: ev.id)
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
        events[idx].updatedAt = TBDateUtil.isoTimestampNow()
        save()
    }

    func renameEvent(id: String, title: String) {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, let idx = events.firstIndex(where: { $0.id == id }) else { return }
        events[idx].title = clean
        events[idx].updatedAt = TBDateUtil.isoTimestampNow()
        save()
    }

    func moveEvent(id: String, from sourceDate: String? = nil, to targetDate: String) {
        guard let idx = events.firstIndex(where: { $0.id == id }) else { return }
        let anchor = sourceDate ?? events[idx].startDate
        let delta = TBDateUtil.daysBetween(anchor, targetDate)
        guard delta != 0 else { return }
        events[idx].startDate = TBDateUtil.addingDays(events[idx].startDate, delta)
        events[idx].endDate = TBDateUtil.addingDays(events[idx].endDate, delta)
        events[idx].updatedAt = TBDateUtil.isoTimestampNow()
        save()
    }

    func deleteEvent(id: String) {
        events.removeAll { $0.id == id }
        deletedEvents[id] = TBDateUtil.isoTimestampNow()
        save()
    }
}
