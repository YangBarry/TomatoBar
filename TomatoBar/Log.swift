import AppKit
import Foundation
import SwiftUI

protocol TBLogEvent: Encodable {
    var type: String { get }
    var timestamp: Date { get }
}

class TBLogEventAppStart: TBLogEvent {
    internal let type = "appstart"
    internal let timestamp: Date = Date()
}

class TBLogEventTransition: TBLogEvent {
    internal let type = "transition"
    internal let timestamp: Date = Date()

    private let event: String
    private let fromState: String
    private let toState: String

    init(fromContext ctx: TBStateMachine.Context) {
        event = "\(ctx.event!)"
        fromState = "\(ctx.fromState)"
        toState = "\(ctx.toState)"
    }
}

struct TBSessionRecord: Codable, Identifiable {
    let id: String
    let date: String              // YYYY-MM-DD (local timezone)
    let type: String              // "work" or "rest"
    let startTime: String         // ISO-8601 with local timezone offset
    let endTime: String           // ISO-8601 with local timezone offset
    let plannedSeconds: Int
    let actualSeconds: Int
    let overtimeSeconds: Int
    let actualMinutes: Double
    let completedTarget: Bool
    let audioMode: String
    let endReason: String         // "start_rest", "stopped", "screen_locked", "timer_finished", "rest_skipped", "aborted_screen_lock", "aborted_manual_stop"
    var taskId: String?           // Optional linked TBTask id (backward compatible)
    var taskTitle: String?        // Snapshot of task title at session time
    var taskLabel: String?        // Snapshot of task label at session time

    var isAbortedWork: Bool {
        type == "work" && (endReason.hasPrefix("aborted_") || (endReason == "stopped" && !completedTarget))
    }

    enum CodingKeys: String, CodingKey {
        case id
        case date
        case type
        case startTime = "start_time"
        case endTime = "end_time"
        case plannedSeconds = "planned_seconds"
        case actualSeconds = "actual_seconds"
        case overtimeSeconds = "overtime_seconds"
        case actualMinutes = "actual_minutes"
        case completedTarget = "completed_target"
        case audioMode = "audio_mode"
        case endReason = "end_reason"
        case taskId = "task_id"
        case taskTitle = "task_title"
        case taskLabel = "task_label"
    }
}

struct TBTaskDaySummary: Codable, Identifiable {
    var id: String { taskId ?? "__unassigned__" }
    let taskId: String?
    var taskTitle: String
    var taskLabel: String?
    var workSessions: Int
    var workSeconds: Int
    var workMinutes: Double

    enum CodingKeys: String, CodingKey {
        case taskId = "task_id"
        case taskTitle = "task_title"
        case taskLabel = "task_label"
        case workSessions = "work_sessions"
        case workSeconds = "work_seconds"
        case workMinutes = "work_minutes"
    }
}

struct TBTaskBreakdownRow: Identifiable {
    let id: String
    let taskId: String?
    let title: String
    let seconds: Int
    let count: Int
    let fraction: Double
    let isUnassigned: Bool
}

struct TBDailySummary: Codable, Identifiable {
    var id: String { date }
    let date: String
    var workSessions: Int
    var completedTargetSessions: Int
    var totalWorkSeconds: Int
    var totalWorkMinutes: Double
    var totalOvertimeSeconds: Int
    var totalRestSeconds: Int
    var abortedWorkSessions: Int
    var abortedWorkSeconds: Int
    var screenLockAborts: Int
    var manualStopAborts: Int
    var taskBreakdown: [TBTaskDaySummary]?

    enum CodingKeys: String, CodingKey {
        case date
        case workSessions = "work_sessions"
        case completedTargetSessions = "completed_target_sessions"
        case totalWorkSeconds = "total_work_seconds"
        case totalWorkMinutes = "total_work_minutes"
        case totalOvertimeSeconds = "total_overtime_seconds"
        case totalRestSeconds = "total_rest_seconds"
        case abortedWorkSessions = "aborted_work_sessions"
        case abortedWorkSeconds = "aborted_work_seconds"
        case screenLockAborts = "screen_lock_aborts"
        case manualStopAborts = "manual_stop_aborts"
        case taskBreakdown = "task_breakdown"
    }
}

private let lineEnd = "\n".data(using: .utf8)!
private let csvHeaderV3 = "id,date,type,start_time,end_time,planned_seconds,actual_seconds,overtime_seconds,actual_minutes,completed_target,audio_mode,end_reason,task_id,task_title,task_label\n"

internal let logger = TBLogger()

class TBLogger: ObservableObject {
    public let dataDirectoryURL: URL
    public let sessionsJSONLURL: URL
    public let sessionsCSVURL: URL
    public let dailySummaryJSONURL: URL
    public let eventsJSONLURL: URL

    private let ioQueue = DispatchQueue(label: "com.tomatobar.logger.io", qos: .utility)
    private let encoder = JSONEncoder()
    private let prettyEncoder = JSONEncoder()
    private let isoFormatter = ISO8601DateFormatter()
    private let isoParser = ISO8601DateFormatter()
    private let dateFormatter = DateFormatter()
    private let hmFormatter = DateFormatter()
    private var dayChangeObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?
    private var lastStatsDate: String = ""
    private var csvHeaderUpToDate: Bool = false

    // Derived O(1) in-memory query caches
    private var workSessionsByDate: [String: [TBSessionRecord]] = [:]
    private var validStatsByDate: [String: (seconds: Int, count: Int, overtimeSeconds: Int, abortedCount: Int)] = [:]
    private var taskTotalStatsById: [String: (seconds: Int, count: Int, days: Int)] = [:]
    private var taskDayStatsMap: [String: [String: (seconds: Int, count: Int)]] = [:]
    private var sessionTimeRangeCache: [String: String] = [:]

    @Published var allSessions: [TBSessionRecord] = []
    @Published var todayWorkSeconds: Int = 0
    @Published var todayOvertimeSeconds: Int = 0
    @Published var todayWorkCount: Int = 0
    @Published var todayAbortedCount: Int = 0
    @Published var todayAbortedSeconds: Int = 0
    @Published var todayRestSeconds: Int = 0
    @Published var recentDailySummaries: [TBDailySummary] = []

    init(directoryURL: URL? = nil) {
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601

        prettyEncoder.outputFormatting = [.prettyPrinted, .sortedKeys]

        isoFormatter.formatOptions = [.withInternetDateTime, .withTimeZone]
        isoFormatter.timeZone = TimeZone.current

        isoParser.formatOptions = [.withInternetDateTime]

        dateFormatter.calendar = Calendar(identifier: .gregorian)
        dateFormatter.locale = Locale(identifier: "en_US_POSIX")
        dateFormatter.dateFormat = "yyyy-MM-dd"
        dateFormatter.timeZone = TimeZone.current

        hmFormatter.calendar = Calendar(identifier: .gregorian)
        hmFormatter.locale = Locale(identifier: "en_US_POSIX")
        hmFormatter.dateFormat = "HH:mm"
        hmFormatter.timeZone = TimeZone.current

        if let dir = directoryURL {
            dataDirectoryURL = dir
        } else if let envDir = ProcessInfo.processInfo.environment["TOMATOBAR_DATA_DIR"], !envDir.isEmpty {
            dataDirectoryURL = URL(fileURLWithPath: envDir, isDirectory: true)
        } else {
            let homeDir = FileManager.default.homeDirectoryForCurrentUser
            dataDirectoryURL = homeDir.appendingPathComponent(".tomatobar", isDirectory: true)
        }
        sessionsJSONLURL = dataDirectoryURL.appendingPathComponent("sessions.jsonl")
        sessionsCSVURL = dataDirectoryURL.appendingPathComponent("sessions.csv")
        dailySummaryJSONURL = dataDirectoryURL.appendingPathComponent("daily_summary.json")
        eventsJSONLURL = dataDirectoryURL.appendingPathComponent("events.jsonl")

        ensureDataDirectoryAndFiles()
        loadExistingSessions()
        trimEventsLogIfNeededAsync()

        dayChangeObserver = NotificationCenter.default.addObserver(
            forName: .NSCalendarDayChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.recomputeStats()
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.recomputeStatsIfDayChanged()
        }
    }

    deinit {
        flush()
        if let obs = dayChangeObserver {
            NotificationCenter.default.removeObserver(obs)
        }
        if let obs = wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
        }
    }

    func flush() {
        ioQueue.sync {}
    }

    private func trimEventsLogIfNeededAsync() {
        let url = eventsJSONLURL
        ioQueue.async {
            let maxBytes: UInt64 = 512 * 1024
            let keepLines = 2500
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
                  let fileSize = attrs[.size] as? UInt64,
                  fileSize > maxBytes,
                  let content = try? String(contentsOf: url, encoding: .utf8) else {
                return
            }
            let lines = content.split(separator: "\n", omittingEmptySubsequences: true)
            guard lines.count > keepLines else { return }
            let trimmed = lines.suffix(keepLines).joined(separator: "\n") + "\n"
            try? trimmed.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    func recomputeStatsIfDayChanged() {
        let current = todayDateString()
        if current != lastStatsDate {
            recomputeStats()
        }
    }

    private func ensureDataDirectoryAndFiles() {
        let fm = FileManager.default
        if !fm.fileExists(atPath: dataDirectoryURL.path) {
            try? fm.createDirectory(at: dataDirectoryURL, withIntermediateDirectories: true)
        }
        if !fm.fileExists(atPath: sessionsJSONLURL.path) {
            fm.createFile(atPath: sessionsJSONLURL.path, contents: nil)
        }
        if !fm.fileExists(atPath: eventsJSONLURL.path) {
            fm.createFile(atPath: eventsJSONLURL.path, contents: nil)
        }
        if !fm.fileExists(atPath: sessionsCSVURL.path) {
            try? csvHeaderV3.write(to: sessionsCSVURL, atomically: true, encoding: .utf8)
        }
    }

    func todayDateString(for date: Date = Date()) -> String {
        dateFormatter.timeZone = TimeZone.current
        return dateFormatter.string(from: date)
    }

    func formatISO(_ date: Date) -> String {
        isoFormatter.timeZone = TimeZone.current
        return isoFormatter.string(from: date)
    }

    private func csvEscape(_ value: String) -> String {
        if value.contains(",") || value.contains("\"") || value.contains("\n") || value.contains("\r") {
            let escaped = value.replacingOccurrences(of: "\"", with: "\"\"")
            return "\"\(escaped)\""
        }
        return value
    }

    private func csvLine(for record: TBSessionRecord) -> String {
        let tid = csvEscape(record.taskId ?? "")
        let ttitle = csvEscape(record.taskTitle ?? "")
        let tlabel = csvEscape(record.taskLabel ?? "")
        return "\(record.id),\(record.date),\(record.type),\(record.startTime),\(record.endTime),\(record.plannedSeconds),\(record.actualSeconds),\(record.overtimeSeconds),\(String(format: "%.2f", record.actualMinutes)),\(record.completedTarget),\(record.audioMode),\(record.endReason),\(tid),\(ttitle),\(tlabel)\n"
    }

    private func csvNeedsHeaderUpgrade() -> Bool {
        if csvHeaderUpToDate {
            return false
        }
        guard let handle = try? FileHandle(forReadingFrom: sessionsCSVURL) else {
            return true
        }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 256),
              let prefix = String(data: data, encoding: .utf8),
              let firstLine = prefix.split(separator: "\n", maxSplits: 1).first else {
            return true
        }
        let ok = firstLine.contains("task_label")
        if ok {
            csvHeaderUpToDate = true
        }
        return !ok
    }

    private func rewriteAllSessionsJSONL(_ records: [TBSessionRecord]) {
        let dirURL = dataDirectoryURL
        let fileURL = sessionsJSONLURL
        ioQueue.async {
            Self.ensureDirExists(dirURL)
            let enc = JSONEncoder()
            enc.outputFormatting = [.sortedKeys]
            enc.dateEncodingStrategy = .iso8601
            var output = Data()
            for rec in records {
                if let data = try? enc.encode(rec) {
                    output.append(data)
                    output.append(lineEnd)
                }
            }
            try? output.write(to: fileURL, options: .atomic)
        }
    }

    private func rewriteAllSessionsCSV(_ records: [TBSessionRecord]) {
        let dirURL = dataDirectoryURL
        let fileURL = sessionsCSVURL
        var csv = csvHeaderV3
        for rec in records {
            csv.append(csvLine(for: rec))
        }
        csvHeaderUpToDate = true
        ioQueue.async {
            Self.ensureDirExists(dirURL)
            try? csv.write(to: fileURL, atomically: true, encoding: .utf8)
        }
    }

    private static func ensureDirExists(_ dirURL: URL) {
        let fm = FileManager.default
        if !fm.fileExists(atPath: dirURL.path) {
            try? fm.createDirectory(at: dirURL, withIntermediateDirectories: true)
        }
    }

    func append(event: TBLogEvent) {
        let dirURL = dataDirectoryURL
        let fileURL = eventsJSONLURL
        let jsonData: Data
        do {
            jsonData = try encoder.encode(event)
        } catch {
            print("cannot encode event log: \(error)")
            return
        }
        ioQueue.async {
            Self.ensureDirExists(dirURL)
            let fm = FileManager.default
            if !fm.fileExists(atPath: fileURL.path) {
                fm.createFile(atPath: fileURL.path, contents: nil)
            }
            if let handle = try? FileHandle(forWritingTo: fileURL) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: jsonData + lineEnd)
            }
        }
    }

    func recordSession(
        type: String,
        startTime: Date,
        endTime: Date = Date(),
        plannedSeconds: Int,
        audioMode: String,
        endReason: String,
        taskId: String? = nil,
        taskTitle: String? = nil,
        taskLabel: String? = nil
    ) {
        let actualSeconds = max(1, Int(endTime.timeIntervalSince(startTime).rounded()))
        // Ignore accidental clicks shorter than 5 seconds
        if actualSeconds < 5 {
            return
        }

        let overtimeSeconds = type == "work" ? max(0, actualSeconds - plannedSeconds) : 0
        let completedTarget = actualSeconds >= plannedSeconds
        let actualMinutes = (Double(actualSeconds) / 60.0 * 100).rounded() / 100.0
        let dateStr = todayDateString(for: startTime)

        let record = TBSessionRecord(
            id: UUID().uuidString,
            date: dateStr,
            type: type,
            startTime: formatISO(startTime),
            endTime: formatISO(endTime),
            plannedSeconds: plannedSeconds,
            actualSeconds: actualSeconds,
            overtimeSeconds: overtimeSeconds,
            actualMinutes: actualMinutes,
            completedTarget: completedTarget,
            audioMode: audioMode,
            endReason: endReason,
            taskId: type == "work" ? taskId : nil,
            taskTitle: type == "work" ? taskTitle : nil,
            taskLabel: type == "work" ? taskLabel : nil
        )

        ensureDataDirectoryAndFiles()

        let applyAndPersist = {
            self.allSessions.append(record)

            let jsonData = try? self.encoder.encode(record)
            let needsUpgrade = self.csvNeedsHeaderUpgrade()
            let csvRowData = needsUpgrade ? nil : self.csvLine(for: record).data(using: .utf8)
            let allSnapshot = needsUpgrade ? self.allSessions : nil
            let dirURL = self.dataDirectoryURL
            let jsonlURL = self.sessionsJSONLURL
            let csvURL = self.sessionsCSVURL

            if needsUpgrade, let snapshot = allSnapshot {
                self.rewriteAllSessionsCSV(snapshot)
            }

            self.ioQueue.async {
                Self.ensureDirExists(dirURL)
                let fm = FileManager.default
                if let jsonData = jsonData {
                    if !fm.fileExists(atPath: jsonlURL.path) {
                        fm.createFile(atPath: jsonlURL.path, contents: nil)
                    }
                    if let handle = try? FileHandle(forWritingTo: jsonlURL) {
                        defer { try? handle.close() }
                        _ = try? handle.seekToEnd()
                        try? handle.write(contentsOf: jsonData + lineEnd)
                    }
                }
                if let csvRowData = csvRowData {
                    if !fm.fileExists(atPath: csvURL.path) {
                        try? csvHeaderV3.write(to: csvURL, atomically: true, encoding: .utf8)
                    }
                    if let handle = try? FileHandle(forWritingTo: csvURL) {
                        defer { try? handle.close() }
                        _ = try? handle.seekToEnd()
                        try? handle.write(contentsOf: csvRowData)
                    }
                }
            }

            self.recomputeStats()
        }

        if Thread.isMainThread {
            applyAndPersist()
        } else {
            DispatchQueue.main.async(execute: applyAndPersist)
        }
    }

    func updateSessionTask(sessionId: String, taskId: String?, taskTitle: String?, taskLabel: String? = nil) {
        let apply = {
            guard let idx = self.allSessions.firstIndex(where: { $0.id == sessionId }) else { return }
            self.allSessions[idx].taskId = taskId
            self.allSessions[idx].taskTitle = taskTitle
            self.allSessions[idx].taskLabel = taskLabel
            self.rewriteAllSessionsJSONL(self.allSessions)
            self.rewriteAllSessionsCSV(self.allSessions)
            self.recomputeStats()
        }
        if Thread.isMainThread {
            apply()
        } else {
            DispatchQueue.main.async(execute: apply)
        }
    }

    func loadExistingSessions() {
        guard let content = try? String(contentsOf: sessionsJSONLURL, encoding: .utf8) else {
            return
        }
        let decoder = JSONDecoder()
        var loaded: [TBSessionRecord] = []
        for line in content.split(separator: "\n") {
            if let data = line.data(using: .utf8),
               let record = try? decoder.decode(TBSessionRecord.self, from: data) {
                loaded.append(record)
            }
        }
        allSessions = loaded
        recomputeStats()
    }

    func recomputeStats() {
        let today = todayDateString()
        lastStatsDate = today
        var todayWork = 0
        var todayOvertime = 0
        var todayCount = 0
        var todayAborted = 0
        var todayAbortedSecs = 0
        var todayRest = 0

        var byDate: [String: TBDailySummary] = [:]
        var tasksByDate: [String: [String: TBTaskDaySummary]] = [:]
        var newWorkByDate: [String: [TBSessionRecord]] = [:]
        var newValidStatsByDate: [String: (seconds: Int, count: Int, overtimeSeconds: Int, abortedCount: Int)] = [:]
        var newTaskTotals: [String: (seconds: Int, count: Int, days: Set<String>)] = [:]
        var newTaskDayStats: [String: [String: (seconds: Int, count: Int)]] = [:]

        for session in allSessions {
            var summary = byDate[session.date] ?? TBDailySummary(
                date: session.date,
                workSessions: 0,
                completedTargetSessions: 0,
                totalWorkSeconds: 0,
                totalWorkMinutes: 0,
                totalOvertimeSeconds: 0,
                totalRestSeconds: 0,
                abortedWorkSessions: 0,
                abortedWorkSeconds: 0,
                screenLockAborts: 0,
                manualStopAborts: 0,
                taskBreakdown: nil
            )

            if session.type == "work" {
                newWorkByDate[session.date, default: []].append(session)
                var daySt = newValidStatsByDate[session.date] ?? (0, 0, 0, 0)
                if session.isAbortedWork {
                    daySt.abortedCount += 1
                    summary.abortedWorkSessions += 1
                    summary.abortedWorkSeconds += session.actualSeconds
                    if session.endReason == "aborted_screen_lock" {
                        summary.screenLockAborts += 1
                    } else {
                        summary.manualStopAborts += 1
                    }

                    if session.date == today {
                        todayAborted += 1
                        todayAbortedSecs += session.actualSeconds
                    }
                } else {
                    daySt.seconds += session.actualSeconds
                    daySt.count += 1
                    daySt.overtimeSeconds += session.overtimeSeconds

                    summary.workSessions += 1
                    if session.completedTarget {
                        summary.completedTargetSessions += 1
                    }
                    summary.totalWorkSeconds += session.actualSeconds
                    summary.totalWorkMinutes = (Double(summary.totalWorkSeconds) / 60.0 * 100).rounded() / 100.0
                    summary.totalOvertimeSeconds += session.overtimeSeconds

                    if let tid = session.taskId {
                        var tTot = newTaskTotals[tid] ?? (0, 0, Set<String>())
                        tTot.seconds += session.actualSeconds
                        tTot.count += 1
                        tTot.days.insert(session.date)
                        newTaskTotals[tid] = tTot

                        var dMap = newTaskDayStats[session.date] ?? [:]
                        var td = dMap[tid] ?? (0, 0)
                        td.seconds += session.actualSeconds
                        td.count += 1
                        dMap[tid] = td
                        newTaskDayStats[session.date] = dMap
                    }

                    let taskKey = session.taskId ?? "__unassigned__"
                    let resolvedTitle = session.taskTitle ?? (session.taskId != nil ? "Deleted Task" : "Unassigned")
                    var dayTaskMap = tasksByDate[session.date] ?? [:]
                    var item = dayTaskMap[taskKey] ?? TBTaskDaySummary(
                        taskId: session.taskId,
                        taskTitle: resolvedTitle,
                        taskLabel: session.taskLabel,
                        workSessions: 0,
                        workSeconds: 0,
                        workMinutes: 0
                    )
                    if let newerTitle = session.taskTitle, !newerTitle.isEmpty {
                        item.taskTitle = newerTitle
                    }
                    if let newerLabel = session.taskLabel, !newerLabel.isEmpty {
                        item.taskLabel = newerLabel
                    }
                    item.workSessions += 1
                    item.workSeconds += session.actualSeconds
                    item.workMinutes = (Double(item.workSeconds) / 60.0 * 100).rounded() / 100.0
                    dayTaskMap[taskKey] = item
                    tasksByDate[session.date] = dayTaskMap

                    if session.date == today {
                        todayWork += session.actualSeconds
                        todayOvertime += session.overtimeSeconds
                        todayCount += 1
                    }
                }
                newValidStatsByDate[session.date] = daySt
            } else if session.type == "rest" {
                summary.totalRestSeconds += session.actualSeconds
                if session.date == today {
                    todayRest += session.actualSeconds
                }
            }

            byDate[session.date] = summary
        }

        for key in newWorkByDate.keys {
            newWorkByDate[key]?.sort { $0.startTime < $1.startTime }
        }

        workSessionsByDate = newWorkByDate
        validStatsByDate = newValidStatsByDate
        taskTotalStatsById = newTaskTotals.mapValues { ($0.seconds, $0.count, $0.days.count) }
        taskDayStatsMap = newTaskDayStats

        for (date, map) in tasksByDate {
            let sortedTasks = map.values.sorted { a, b in
                a.workSeconds != b.workSeconds ? a.workSeconds > b.workSeconds : a.taskTitle < b.taskTitle
            }
            byDate[date]?.taskBreakdown = sortedTasks.isEmpty ? nil : sortedTasks
        }

        todayWorkSeconds = todayWork
        todayOvertimeSeconds = todayOvertime
        todayWorkCount = todayCount
        todayAbortedCount = todayAborted
        todayAbortedSeconds = todayAbortedSecs
        todayRestSeconds = todayRest

        let sortedSummaries = byDate.values.sorted { $0.date > $1.date }
        recentDailySummaries = Array(sortedSummaries.prefix(7))

        let summaryURL = dailySummaryJSONURL
        let dirURL = dataDirectoryURL
        ioQueue.async {
            Self.ensureDirExists(dirURL)
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            if let summaryData = try? enc.encode(sortedSummaries) {
                try? summaryData.write(to: summaryURL, options: .atomic)
            }
        }
    }

    // MARK: - Task & Day Queries

    func workSessions(for dateStr: String) -> [TBSessionRecord] {
        workSessionsByDate[dateStr] ?? []
    }

    func validWorkStats(for dateStr: String) -> (seconds: Int, count: Int, overtimeSeconds: Int, abortedCount: Int) {
        validStatsByDate[dateStr] ?? (0, 0, 0, 0)
    }

    func taskFocusStats(taskId: String, on dateStr: String? = nil) -> (seconds: Int, count: Int, days: Int) {
        if let d = dateStr {
            guard let st = taskDayStatsMap[d]?[taskId] else { return (0, 0, 0) }
            return (st.seconds, st.count, st.seconds > 0 ? 1 : 0)
        }
        return taskTotalStatsById[taskId] ?? (0, 0, 0)
    }

    func taskBreakdown(for dateStr: String, tasks: [TBTask]) -> [TBTaskBreakdownRow] {
        let valid = (workSessionsByDate[dateStr] ?? []).filter { !$0.isAbortedWork }
        let totalSecs = valid.reduce(0) { $0 + $1.actualSeconds }
        guard totalSecs > 0 else { return [] }

        let taskById = Dictionary(uniqueKeysWithValues: tasks.map { ($0.id, $0) })
        var grouped: [String: (taskId: String?, title: String, seconds: Int, count: Int, isUnassigned: Bool)] = [:]

        for s in valid {
            let key = s.taskId ?? "__unassigned__"
            let liveTitle: String
            let isUnassigned: Bool
            if let tid = s.taskId {
                liveTitle = taskById[tid]?.title ?? s.taskTitle ?? "Deleted Task"
                isUnassigned = false
            } else {
                liveTitle = "Unassigned"
                isUnassigned = true
            }
            var cur = grouped[key] ?? (taskId: s.taskId, title: liveTitle, seconds: 0, count: 0, isUnassigned: isUnassigned)
            cur.seconds += s.actualSeconds
            cur.count += 1
            grouped[key] = cur
        }

        return grouped.map { key, val in
            TBTaskBreakdownRow(
                id: key,
                taskId: val.taskId,
                title: val.title,
                seconds: val.seconds,
                count: val.count,
                fraction: Double(val.seconds) / Double(totalSecs),
                isUnassigned: val.isUnassigned
            )
        }.sorted { a, b in
            a.seconds != b.seconds ? a.seconds > b.seconds : a.title < b.title
        }
    }

    func sessionTimeRangeDisplay(_ session: TBSessionRecord) -> String {
        if let cached = sessionTimeRangeCache[session.id] {
            return cached
        }
        hmFormatter.timeZone = TimeZone.current
        let startDisp: String
        if let sDate = isoParser.date(from: session.startTime) {
            startDisp = hmFormatter.string(from: sDate)
        } else {
            startDisp = String(session.startTime.dropFirst(11).prefix(5))
        }
        let endDisp: String
        if let eDate = isoParser.date(from: session.endTime) {
            endDisp = hmFormatter.string(from: eDate)
        } else {
            endDisp = String(session.endTime.dropFirst(11).prefix(5))
        }
        let formatted = "\(startDisp)–\(endDisp)"
        sessionTimeRangeCache[session.id] = formatted
        return formatted
    }

    func formattedDuration(seconds: Int) -> String {
        let totalMinutes = seconds / 60
        let hours = totalMinutes / 60
        let mins = totalMinutes % 60
        if hours > 0 && mins > 0 {
            return "\(hours)h \(mins)m"
        } else if hours > 0 {
            return "\(hours)h"
        } else if mins > 0 {
            return "\(mins)m"
        } else {
            return "\(seconds)s"
        }
    }

    func compactDuration(seconds: Int) -> String {
        let totalMinutes = seconds / 60
        let hours = totalMinutes / 60
        let mins = totalMinutes % 60
        if hours > 0 && mins > 0 {
            return "\(hours)h\(mins)m"
        } else if hours > 0 {
            return "\(hours)h"
        } else if mins > 0 {
            return "\(mins)m"
        } else {
            return "\(seconds)s"
        }
    }

    func revealDataFolderInFinder() {
        ensureDataDirectoryAndFiles()
        NSWorkspace.shared.selectFile(sessionsJSONLURL.path, inFileViewerRootedAtPath: dataDirectoryURL.path)
    }

    func copyDataPathToClipboard() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(sessionsJSONLURL.path, forType: .string)
    }
}
