import Foundation
import SwiftUI

enum TBPlannerWindowMode: String, CaseIterable, Identifiable {
    case planner
    case analytics

    var id: String { rawValue }

    var title: String {
        switch self {
        case .planner: return "Planner"
        case .analytics: return "Analytics"
        }
    }
}

final class TBPlannerWindowState: ObservableObject {
    @Published var mode: TBPlannerWindowMode = .planner
}

final class TBAnalyticsCache: ObservableObject {
    private struct CacheKey: Equatable {
        let range: TBAnalyticsRange
        let todayStr: String
        let sessionCount: Int
        let firstSessionId: String?
        let lastSessionId: String?
        let sessionUpdateFingerprint: Int
        let taskFingerprint: Int
        let labelOrder: [String]
    }

    private var lastKey: CacheKey?
    private var lastSnapshot: TBAnalyticsSnapshot?

    func snapshot(
        range: TBAnalyticsRange,
        todayStr: String,
        sessions: [TBSessionRecord],
        tasks: [TBTask],
        labelOrder: [String]
    ) -> TBAnalyticsSnapshot {
        var sHasher = Hasher()
        for s in sessions {
            sHasher.combine(s.id)
            sHasher.combine(s.taskId)
            sHasher.combine(s.taskLabel)
            sHasher.combine(s.updatedAt)
        }
        var tHasher = Hasher()
        for t in tasks {
            tHasher.combine(t.id)
            tHasher.combine(t.title)
            tHasher.combine(t.label)
            tHasher.combine(t.isDone)
        }
        let key = CacheKey(
            range: range,
            todayStr: todayStr,
            sessionCount: sessions.count,
            firstSessionId: sessions.first?.id,
            lastSessionId: sessions.last?.id,
            sessionUpdateFingerprint: sHasher.finalize(),
            taskFingerprint: tHasher.finalize(),
            labelOrder: labelOrder
        )
        if let cached = lastSnapshot, lastKey == key {
            return cached
        }
        let computed = TBAnalyticsEngine.compute(
            range: range,
            todayStr: todayStr,
            sessions: sessions,
            tasks: tasks,
            labelOrder: labelOrder
        )
        lastKey = key
        lastSnapshot = computed
        return computed
    }
}

enum TBAnalyticsRange: String, CaseIterable, Identifiable {
    case sevenDays = "7D"
    case thirtyDays = "30D"
    case ninetyDays = "90D"
    case allTime = "All"

    var id: String { rawValue }

    var rollingDays: Int? {
        switch self {
        case .sevenDays: return 7
        case .thirtyDays: return 30
        case .ninetyDays: return 90
        case .allTime: return nil
        }
    }

    var comparisonLabel: String {
        switch self {
        case .sevenDays: return "prior 7d"
        case .thirtyDays: return "prior 30d"
        case .ninetyDays: return "prior 90d"
        case .allTime: return ""
        }
    }
}

enum TBAnalyticsAllocationMode: String, CaseIterable, Identifiable {
    case byLabel = "By Label"
    case topTasks = "Top Tasks"

    var id: String { rawValue }
}

enum TBAnalyticsBucketGranularity: Equatable {
    case daily
    case weekly
    case monthly

    var trajectoryTitle: String {
        switch self {
        case .daily: return "Daily Focus Trajectory"
        case .weekly: return "Weekly Focus Trajectory"
        case .monthly: return "Monthly Focus Trajectory"
        }
    }

    var averageUnitSuffix: String {
        switch self {
        case .daily: return ""
        case .weekly: return "/wk"
        case .monthly: return "/mo"
        }
    }

    var defaultHintText: String {
        switch self {
        case .daily:
            return "Hover day for breakdown · Click bar to open in Planner"
        case .weekly:
            return "Hover week for breakdown · Click bar to open in Planner"
        case .monthly:
            return "Hover month for breakdown · Click bar to open in Planner"
        }
    }
}

struct TBAnalyticsTrajectoryBar: Identifiable, Equatable {
    let id: String
    let jumpDate: String
    let hoverTitle: String
    let axisTick: String
    let baseSeconds: Int
    let overtimeSeconds: Int
    let sessionCount: Int
    let topLabel: String?

    var totalSeconds: Int { baseSeconds + overtimeSeconds }
}

struct TBAnalyticsAllocationRow: Identifiable, Equatable {
    let id: String
    let title: String
    let label: String
    let subtitle: String?
    let seconds: Int
    let sessionCount: Int
    let fraction: Double
    let isDone: Bool
    let isFreeFocus: Bool
    let colorIndex: Int
}

struct TBAnalyticsDurationBin: Identifiable, Equatable {
    let id: String
    let label: String
    let count: Int
    let isAborted: Bool
    let isExtendedFlow: Bool
}

struct TBAnalyticsSnapshot: Equatable {
    let range: TBAnalyticsRange
    let startDateStr: String
    let endDateStr: String
    let rangeDisplay: String
    let granularity: TBAnalyticsBucketGranularity

    // KPI 1: Total Focus
    let totalWorkSeconds: Int
    let validSessionCount: Int
    let priorDeltaSeconds: Int?
    let earliestWorkDateStr: String?

    // KPI 2: Daily Pace & Consistency
    let activeDays: Int
    let calendarDays: Int
    let activeDayAverageSeconds: Int
    let calendarDayAverageSeconds: Int

    // KPI 3: Session Depth & Overtime
    let medianSessionSeconds: Int
    let p90SessionSeconds: Int
    let totalOvertimeSeconds: Int
    let overtimeFraction: Double

    // KPI 4: Focus Integrity (Completion Rate)
    let targetMinutes: Int
    let completionFraction: Double
    let abortedSessionCount: Int
    let medianAbortSeconds: Int
    let screenLockAbortCount: Int
    let manualStopAbortCount: Int

    // Chart 1: Focus Trajectory
    let bars: [TBAnalyticsTrajectoryBar]
    let maxBarSeconds: Int
    let averageActiveBarSeconds: Int

    // Chart 2: Time Allocation
    let hasLabeledSessions: Bool
    let freeFocusSeconds: Int
    let labeledTotalSeconds: Int
    let labelsAll: [TBAnalyticsAllocationRow]
    let labelsLabeledOnly: [TBAnalyticsAllocationRow]
    let tasksAll: [TBAnalyticsAllocationRow]
    let tasksLabeledOnly: [TBAnalyticsAllocationRow]

    // Chart 3: 7 (Mon..Sun) x 24 (00..23) Rhythm Matrix
    let matrixSeconds: [[Int]]
    let hourTotals: [Int]
    let weekdayTotals: [Int]
    let maxCellSeconds: Int
    let maxHourSeconds: Int
    let maxWeekdaySeconds: Int

    // Chart 4: Session Depth & Interruption Profile
    let durationBins: [TBAnalyticsDurationBin]
    let maxBinCount: Int
    let medianFirstFocusTime: String?

    var totalAttemptedSessions: Int {
        validSessionCount + abortedSessionCount
    }

    var screenLockAbortPercent: Int {
        guard abortedSessionCount > 0 else { return 0 }
        return Int((Double(screenLockAbortCount) / Double(abortedSessionCount) * 100.0).rounded())
    }
}

enum TBAnalyticsPalette {
    // Red and Amber/Yellow are strictly reserved for Base Focus and Overtime Flow.
    // Each label gets a dedicated, muted cool/botanical color invariant across time windows and ordering.
    static let labelColors: [Color] = [
        Color(red: 0.239, green: 0.471, blue: 0.827), // 0: Cobalt steel blue
        Color(red: 0.133, green: 0.608, blue: 0.522), // 1: Sage teal
        Color(red: 0.490, green: 0.388, blue: 0.769), // 2: Muted amethyst indigo
        Color(red: 0.141, green: 0.573, blue: 0.737), // 3: Ocean cerulean
        Color(red: 0.267, green: 0.600, blue: 0.373), // 4: Forest sage green
        Color(red: 0.678, green: 0.361, blue: 0.561), // 5: Dusty berry mauve
        Color(red: 0.431, green: 0.573, blue: 0.259), // 6: Botanical olive moss
        Color(red: 0.376, green: 0.451, blue: 0.780), // 7: Periwinkle
        Color(red: 0.392, green: 0.471, blue: 0.553)  // 8: Cool steel slate ("other")
    ]

    private static let canonicalLabelSlots: [String: Int] = [
        "teaching": 0,
        "loan-pricing": 1,
        "paper-trading": 2,
        "deep-research": 3,
        "genai-investment": 4,
        "peer-review": 5,
        "admin": 6,
        "family": 7,
        "other": 8
    ]

    static func colorIndex(for label: String) -> Int {
        let normalized = label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let fixed = canonicalLabelSlots[normalized] {
            return fixed
        }
        // Deterministic FNV-1a hash across slots 0..<8 for any custom user-created labels
        var hash: UInt64 = 14695981039346656037
        for byte in normalized.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        return Int(hash % 8)
    }

    static func color(forLabel label: String) -> Color {
        let idx = abs(colorIndex(for: label)) % labelColors.count
        return labelColors[idx]
    }

    static func color(for row: TBAnalyticsAllocationRow) -> Color {
        if row.isFreeFocus {
            return Color.secondary.opacity(0.45)
        }
        let idx = abs(row.colorIndex) % labelColors.count
        return labelColors[idx]
    }
}

enum TBAnalyticsEngine {
    /// Passively screen-locked focus sessions longer than 4 hours (240m) are treated as forgotten overnight timers.
    static let runawayScreenLockThresholdSeconds: Int = 4 * 3600
    static let freeFocusLabel: String = "Free Focus"

    private static let isoFractionParser: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static let isoStandardParser: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    private static let parserLock = NSLock()
    private static let shortMonths = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
    private static let shortWeekdaysMonFirst = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]

    static func isRunawayScreenLockOutlier(_ session: TBSessionRecord) -> Bool {
        session.type == "work"
            && session.endReason == "screen_locked"
            && session.actualSeconds > runawayScreenLockThresholdSeconds
    }

    private static func parseISOTimestamp(_ raw: String) -> Date? {
        parserLock.lock()
        defer { parserLock.unlock() }
        if let dt = isoStandardParser.date(from: raw) {
            return dt
        }
        return isoFractionParser.date(from: raw)
    }

    static func compute(
        range: TBAnalyticsRange,
        todayStr: String,
        sessions: [TBSessionRecord],
        tasks: [TBTask],
        labelOrder: [String]
    ) -> TBAnalyticsSnapshot {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone.current

        let workSessions = sessions.filter { $0.type == "work" && !isRunawayScreenLockOutlier($0) }
        let earliestWorkDate = workSessions.map(\.date).min()

        let endStr = todayStr
        let startStr: String
        if let days = range.rollingDays {
            startStr = TBDateUtil.addingDays(endStr, -(days - 1))
        } else if let earliest = earliestWorkDate, earliest <= endStr {
            startStr = earliest
        } else {
            startStr = TBDateUtil.addingDays(endStr, -6)
        }

        let calendarDays = max(1, TBDateUtil.daysBetween(startStr, endStr) + 1)
        let granularity: TBAnalyticsBucketGranularity
        switch range {
        case .sevenDays, .thirtyDays:
            granularity = .daily
        case .ninetyDays:
            granularity = .weekly
        case .allTime:
            if calendarDays <= 35 {
                granularity = .daily
            } else if calendarDays <= 365 {
                granularity = .weekly
            } else {
                granularity = .monthly
            }
        }

        let inWindow = workSessions.filter { $0.date >= startStr && $0.date <= endStr }
        let valid = inWindow.filter { !$0.isAbortedWork }
        let aborted = inWindow.filter { $0.isAbortedWork }

        // KPI 1: Total & prior delta (only when actual logs existed in the prior comparison window)
        let totalWorkSeconds = valid.reduce(0) { $0 + $1.actualSeconds }
        let validSessionCount = valid.count
        var priorDeltaSeconds: Int? = nil
        if let days = range.rollingDays, let earliest = earliestWorkDate {
            let priorEnd = TBDateUtil.addingDays(startStr, -1)
            let priorStart = TBDateUtil.addingDays(priorEnd, -(days - 1))
            if earliest <= priorEnd {
                let priorValidSecs = workSessions
                    .filter { $0.date >= priorStart && $0.date <= priorEnd && !$0.isAbortedWork }
                    .reduce(0) { $0 + $1.actualSeconds }
                priorDeltaSeconds = totalWorkSeconds - priorValidSecs
            }
        }

        // KPI 2: Daily Pace & Consistency
        let activeDateSet = Set(valid.map(\.date))
        let activeDays = activeDateSet.count
        let activeDayAverageSeconds = activeDays > 0 ? Int((Double(totalWorkSeconds) / Double(activeDays)).rounded()) : 0
        let calendarDayAverageSeconds = Int((Double(totalWorkSeconds) / Double(calendarDays)).rounded())

        // KPI 3: Session Depth & Overtime
        let sortedValidSecs = valid.map(\.actualSeconds).sorted()
        let medianSessionSeconds = median(ofSorted: sortedValidSecs)
        let p90SessionSeconds = percentile90(ofSorted: sortedValidSecs)
        let totalOvertimeSeconds = valid.reduce(0) { $0 + $1.overtimeSeconds }
        let overtimeFraction = totalWorkSeconds > 0
            ? min(1.0, max(0.0, Double(totalOvertimeSeconds) / Double(totalWorkSeconds)))
            : 0.0

        // KPI 4: Focus Integrity
        let targetMinutes = dominantTargetMinutes(in: inWindow)
        let totalAttempted = validSessionCount + aborted.count
        let completionFraction = totalAttempted > 0
            ? min(1.0, max(0.0, Double(validSessionCount) / Double(totalAttempted)))
            : 0.0
        let sortedAbortSecs = aborted.map(\.actualSeconds).sorted()
        let medianAbortSeconds = median(ofSorted: sortedAbortSecs)
        let screenLockAbortCount = aborted.filter { $0.endReason == "aborted_screen_lock" }.count
        let manualStopAbortCount = max(0, aborted.count - screenLockAbortCount)

        // Task lookup map for live title & label resolution
        let taskById = Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { _, rhs in rhs })

        // Chart 1: Trajectory Bars
        let bars = buildTrajectoryBars(
            startStr: startStr,
            endStr: endStr,
            granularity: granularity,
            range: range,
            validSessions: valid,
            taskById: taskById,
            calendar: cal
        )
        let maxBarSeconds = bars.map(\.totalSeconds).max() ?? 0
        let activeBars = bars.filter { $0.totalSeconds > 0 }
        let averageActiveBarSeconds = activeBars.isEmpty
            ? 0
            : Int((Double(activeBars.reduce(0) { $0 + $1.totalSeconds }) / Double(activeBars.count)).rounded())

        // Chart 2: Time Allocation (By Label & Top Tasks)
        let allocation = buildAllocation(
            validSessions: valid,
            taskById: taskById
        )

        // Chart 3: 7 (Mon..Sun) x 24 (00..23) Circadian & Weekly Rhythm Matrix
        let rhythm = buildRhythmMatrix(validSessions: valid, calendar: cal)

        // Chart 4: Session Depth & Interruption Histogram + Median First Focus Start
        let bins = buildDurationBins(sessions: inWindow, targetMinutes: targetMinutes)
        let maxBinCount = bins.map(\.count).max() ?? 0
        let medianFirstFocusTime = computeMedianFirstFocusTime(validSessions: valid, calendar: cal)

        return TBAnalyticsSnapshot(
            range: range,
            startDateStr: startStr,
            endDateStr: endStr,
            rangeDisplay: formatRangeDisplay(startStr: startStr, endStr: endStr),
            granularity: granularity,
            totalWorkSeconds: totalWorkSeconds,
            validSessionCount: validSessionCount,
            priorDeltaSeconds: priorDeltaSeconds,
            earliestWorkDateStr: earliestWorkDate,
            activeDays: activeDays,
            calendarDays: calendarDays,
            activeDayAverageSeconds: activeDayAverageSeconds,
            calendarDayAverageSeconds: calendarDayAverageSeconds,
            medianSessionSeconds: medianSessionSeconds,
            p90SessionSeconds: p90SessionSeconds,
            totalOvertimeSeconds: totalOvertimeSeconds,
            overtimeFraction: overtimeFraction,
            targetMinutes: targetMinutes,
            completionFraction: completionFraction,
            abortedSessionCount: aborted.count,
            medianAbortSeconds: medianAbortSeconds,
            screenLockAbortCount: screenLockAbortCount,
            manualStopAbortCount: manualStopAbortCount,
            bars: bars,
            maxBarSeconds: maxBarSeconds,
            averageActiveBarSeconds: averageActiveBarSeconds,
            hasLabeledSessions: allocation.hasLabeled,
            freeFocusSeconds: allocation.freeFocusSeconds,
            labeledTotalSeconds: allocation.labeledTotalSeconds,
            labelsAll: allocation.labelsAll,
            labelsLabeledOnly: allocation.labelsLabeledOnly,
            tasksAll: allocation.tasksAll,
            tasksLabeledOnly: allocation.tasksLabeledOnly,
            matrixSeconds: rhythm.matrix,
            hourTotals: rhythm.hourTotals,
            weekdayTotals: rhythm.weekdayTotals,
            maxCellSeconds: rhythm.maxCell,
            maxHourSeconds: rhythm.maxHour,
            maxWeekdaySeconds: rhythm.maxWeekday,
            durationBins: bins,
            maxBinCount: maxBinCount,
            medianFirstFocusTime: medianFirstFocusTime
        )
    }

    // MARK: - Helpers

    private static func median(ofSorted values: [Int]) -> Int {
        guard !values.isEmpty else { return 0 }
        let mid = values.count / 2
        if values.count % 2 == 1 {
            return values[mid]
        }
        return Int((Double(values[mid - 1] + values[mid]) / 2.0).rounded())
    }

    private static func percentile90(ofSorted values: [Int]) -> Int {
        guard !values.isEmpty else { return 0 }
        let idx = min(values.count - 1, Int(Double(values.count) * 0.9))
        return values[idx]
    }

    private static func dominantTargetMinutes(in sessions: [TBSessionRecord]) -> Int {
        guard !sessions.isEmpty else {
            let saved = UserDefaults.standard.integer(forKey: "workIntervalLength")
            return saved > 0 ? saved : 30
        }
        var freq: [Int: Int] = [:]
        for s in sessions {
            let mins = max(5, Int((Double(s.plannedSeconds) / 60.0).rounded()))
            freq[mins, default: 0] += 1
        }
        return freq.max(by: { a, b in
            a.value != b.value ? a.value < b.value : a.key < b.key
        })?.key ?? 30
    }

    private static func resolveAttribution(
        for session: TBSessionRecord,
        taskById: [String: TBTask]
    ) -> (taskKey: String, title: String, label: String, isDone: Bool, isFree: Bool) {
        if let tid = session.taskId, !tid.isEmpty {
            if let liveTask = taskById[tid] {
                return (tid, liveTask.title, liveTask.label, liveTask.isDone, false)
            }
            let title = (session.taskTitle?.isEmpty == false) ? session.taskTitle! : "Deleted Task"
            let label = (session.taskLabel?.isEmpty == false) ? session.taskLabel! : TBTask.defaultLabel
            return (tid, title, label, false, false)
        }
        if let snapLabel = session.taskLabel?.trimmingCharacters(in: .whitespacesAndNewlines),
           !snapLabel.isEmpty {
            let title = (session.taskTitle?.isEmpty == false) ? session.taskTitle! : snapLabel
            return ("__lbl_\(snapLabel)", title, snapLabel, false, false)
        }
        return ("__free_focus__", freeFocusLabel, freeFocusLabel, false, true)
    }

    private static func mondayZeroWeekday(for date: Date, calendar: Calendar) -> Int {
        // Calendar.weekday: 1 = Sunday, 2 = Monday ... 7 = Saturday -> convert to 0 = Monday ... 6 = Sunday
        let wd = calendar.component(.weekday, from: date)
        return (wd + 5) % 7
    }

    private static func formatMonthDay(_ dateStr: String) -> String {
        let parts = dateStr.split(separator: "-")
        guard parts.count == 3,
              let m = Int(parts[1]),
              let d = Int(parts[2]),
              m >= 1, m <= 12 else {
            return dateStr
        }
        return "\(shortMonths[m - 1]) \(d)"
    }

    static func formatRangeDisplay(startStr: String, endStr: String) -> String {
        let sParts = startStr.split(separator: "-")
        let eParts = endStr.split(separator: "-")
        if sParts.count == 3, eParts.count == 3, sParts[0] != eParts[0] {
            return "\(formatMonthDay(startStr)), \(sParts[0]) – \(formatMonthDay(endStr)), \(eParts[0])"
        }
        return "\(formatMonthDay(startStr)) – \(formatMonthDay(endStr))"
    }

    private static func buildTrajectoryBars(
        startStr: String,
        endStr: String,
        granularity: TBAnalyticsBucketGranularity,
        range: TBAnalyticsRange,
        validSessions: [TBSessionRecord],
        taskById: [String: TBTask],
        calendar: Calendar
    ) -> [TBAnalyticsTrajectoryBar] {
        var byDate: [String: [TBSessionRecord]] = [:]
        for s in validSessions {
            byDate[s.date, default: []].append(s)
        }

        let dominantLabel: ([TBSessionRecord]) -> String? = { records in
            var counts: [String: Int] = [:]
            for r in records {
                let attr = resolveAttribution(for: r, taskById: taskById)
                if !attr.isFree {
                    counts[attr.label, default: 0] += r.actualSeconds
                }
            }
            return counts.max(by: { $0.value < $1.value })?.key
        }

        switch granularity {
        case .daily:
            let totalDays = max(1, TBDateUtil.daysBetween(startStr, endStr) + 1)
            var result: [TBAnalyticsTrajectoryBar] = []
            result.reserveCapacity(totalDays)

            for offset in 0..<totalDays {
                let dStr = TBDateUtil.addingDays(startStr, offset)
                let dayRecs = byDate[dStr] ?? []
                let baseSecs = dayRecs.reduce(0) { $0 + max(0, $1.actualSeconds - $1.overtimeSeconds) }
                let otSecs = dayRecs.reduce(0) { $0 + $1.overtimeSeconds }

                let tick: String
                if range == .sevenDays || totalDays <= 8 {
                    if let dt = TBDateUtil.date(from: dStr) {
                        tick = shortWeekdaysMonFirst[mondayZeroWeekday(for: dt, calendar: calendar)]
                    } else {
                        tick = TBDateUtil.shortDisplay(dStr)
                    }
                } else {
                    let dayNum = Int(dStr.suffix(2)) ?? 0
                    let isAnchor = (offset == 0) || (offset == totalDays - 1) || (dayNum % 5 == 0 && offset + 2 < totalDays && offset >= 2)
                    tick = isAnchor ? TBDateUtil.shortDisplay(dStr) : ""
                }

                result.append(TBAnalyticsTrajectoryBar(
                    id: dStr,
                    jumpDate: dStr,
                    hoverTitle: TBDateUtil.fullDisplay(dStr),
                    axisTick: tick,
                    baseSeconds: baseSecs,
                    overtimeSeconds: otSecs,
                    sessionCount: dayRecs.count,
                    topLabel: dominantLabel(dayRecs)
                ))
            }
            return result

        case .weekly:
            guard let startDate = TBDateUtil.date(from: startStr) else { return [] }
            let startOffsetToMon = mondayZeroWeekday(for: startDate, calendar: calendar)
            var weekMonday = TBDateUtil.addingDays(startStr, -startOffsetToMon)

            var rawWeeks: [(monday: String, effStart: String, effEnd: String, recs: [TBSessionRecord])] = []
            while weekMonday <= endStr {
                let weekSunday = TBDateUtil.addingDays(weekMonday, 6)
                let effStart = max(startStr, weekMonday)
                let effEnd = min(endStr, weekSunday)
                var bucketRecs: [TBSessionRecord] = []
                var cursor = effStart
                while cursor <= effEnd {
                    if let dayRecs = byDate[cursor] {
                        bucketRecs.append(contentsOf: dayRecs)
                    }
                    cursor = TBDateUtil.addingDays(cursor, 1)
                }
                rawWeeks.append((weekMonday, effStart, effEnd, bucketRecs))
                weekMonday = TBDateUtil.addingDays(weekMonday, 7)
            }

            let strideStep = max(1, Int(ceil(Double(rawWeeks.count) / 7.0)))
            return rawWeeks.enumerated().map { idx, wk in
                let baseSecs = wk.recs.reduce(0) { $0 + max(0, $1.actualSeconds - $1.overtimeSeconds) }
                let otSecs = wk.recs.reduce(0) { $0 + $1.overtimeSeconds }
                let lastActiveDate = wk.recs.map(\.date).max() ?? wk.effStart
                let isLast = idx == rawWeeks.count - 1
                let showTick = isLast || (idx % strideStep == 0 && idx + strideStep <= rawWeeks.count)
                let hover = wk.effStart == wk.effEnd
                    ? formatMonthDay(wk.effStart)
                    : "\(formatMonthDay(wk.effStart)) – \(formatMonthDay(wk.effEnd))"

                return TBAnalyticsTrajectoryBar(
                    id: "wk-\(wk.monday)",
                    jumpDate: lastActiveDate,
                    hoverTitle: hover,
                    axisTick: showTick ? TBDateUtil.shortDisplay(wk.monday) : "",
                    baseSeconds: baseSecs,
                    overtimeSeconds: otSecs,
                    sessionCount: wk.recs.count,
                    topLabel: dominantLabel(wk.recs)
                )
            }

        case .monthly:
            let startYM = TBDateUtil.yearMonth(of: startStr)
            let endYM = TBDateUtil.yearMonth(of: endStr)
            var ym = startYM
            var months: [(year: Int, month: Int)] = []
            while ym.year < endYM.year || (ym.year == endYM.year && ym.month <= endYM.month) {
                months.append(ym)
                ym = TBDateUtil.shiftMonth(year: ym.year, month: ym.month, delta: 1)
            }
            let strideStep = max(1, Int(ceil(Double(months.count) / 8.0)))
            return months.enumerated().map { idx, item in
                let prefix = String(format: "%04d-%02d", item.year, item.month)
                let mRecs = validSessions.filter { $0.date.hasPrefix(prefix) }
                let baseSecs = mRecs.reduce(0) { $0 + max(0, $1.actualSeconds - $1.overtimeSeconds) }
                let otSecs = mRecs.reduce(0) { $0 + $1.overtimeSeconds }
                let fallbackDate = max(startStr, "\(prefix)-01")
                let jump = mRecs.map(\.date).max() ?? min(endStr, fallbackDate)
                let isLast = idx == months.count - 1
                let showTick = isLast || (idx % strideStep == 0 && idx + strideStep <= months.count)
                let mShort = shortMonths[max(0, min(11, item.month - 1))]
                return TBAnalyticsTrajectoryBar(
                    id: "mo-\(prefix)",
                    jumpDate: jump,
                    hoverTitle: TBDateUtil.shortMonthTitle(year: item.year, month: item.month),
                    axisTick: showTick ? mShort : "",
                    baseSeconds: baseSecs,
                    overtimeSeconds: otSecs,
                    sessionCount: mRecs.count,
                    topLabel: dominantLabel(mRecs)
                )
            }
        }
    }

    private static func buildAllocation(
        validSessions: [TBSessionRecord],
        taskById: [String: TBTask]
    ) -> (
        hasLabeled: Bool,
        freeFocusSeconds: Int,
        labeledTotalSeconds: Int,
        labelsAll: [TBAnalyticsAllocationRow],
        labelsLabeledOnly: [TBAnalyticsAllocationRow],
        tasksAll: [TBAnalyticsAllocationRow],
        tasksLabeledOnly: [TBAnalyticsAllocationRow]
    ) {
        var labelMap: [String: (seconds: Int, count: Int, isFree: Bool)] = [:]
        var labelTasksSeconds: [String: [String: (title: String, seconds: Int)]] = [:]
        var taskMap: [String: (title: String, label: String, seconds: Int, count: Int, isDone: Bool, isFree: Bool)] = [:]
        var freeSeconds = 0
        var labeledSeconds = 0

        for s in validSessions {
            let attr = resolveAttribution(for: s, taskById: taskById)
            if attr.isFree {
                freeSeconds += s.actualSeconds
            } else {
                labeledSeconds += s.actualSeconds
                var perLbl = labelTasksSeconds[attr.label] ?? [:]
                var curTask = perLbl[attr.taskKey] ?? (attr.title, 0)
                curTask.seconds += s.actualSeconds
                perLbl[attr.taskKey] = curTask
                labelTasksSeconds[attr.label] = perLbl
            }

            var lEntry = labelMap[attr.label] ?? (0, 0, attr.isFree)
            lEntry.seconds += s.actualSeconds
            lEntry.count += 1
            labelMap[attr.label] = lEntry

            var tEntry = taskMap[attr.taskKey] ?? (attr.title, attr.label, 0, 0, attr.isDone, attr.isFree)
            tEntry.seconds += s.actualSeconds
            tEntry.count += 1
            taskMap[attr.taskKey] = tEntry
        }

        let labelSubtitle: (String, Bool) -> String? = { lbl, isFree in
            if isFree {
                return "Unassigned focus sessions"
            }
            guard let tasksInLabel = labelTasksSeconds[lbl], !tasksInLabel.isEmpty else {
                return nil
            }
            let sortedTasks = tasksInLabel.values.sorted { a, b in
                a.seconds != b.seconds ? a.seconds > b.seconds : a.title < b.title
            }
            guard let top = sortedTasks.first else { return nil }
            if sortedTasks.count == 1 {
                return top.title
            }
            return "\(top.title) +\(sortedTasks.count - 1)"
        }

        let totalAll = freeSeconds + labeledSeconds
        let hasLabeled = labeledSeconds > 0

        let makeLabelRows: (Bool) -> [TBAnalyticsAllocationRow] = { excludeFree in
            let denom = excludeFree ? labeledSeconds : totalAll
            guard denom > 0 else { return [] }
            return labelMap.compactMap { key, val in
                if excludeFree && val.isFree { return nil }
                return TBAnalyticsAllocationRow(
                    id: "lbl-\(key)",
                    title: key,
                    label: key,
                    subtitle: labelSubtitle(key, val.isFree),
                    seconds: val.seconds,
                    sessionCount: val.count,
                    fraction: min(1.0, max(0.0, Double(val.seconds) / Double(denom))),
                    isDone: false,
                    isFreeFocus: val.isFree,
                    colorIndex: TBAnalyticsPalette.colorIndex(for: key)
                )
            }
            .sorted { a, b in
                if a.seconds != b.seconds { return a.seconds > b.seconds }
                return a.title < b.title
            }
        }

        let makeTaskRows: (Bool) -> [TBAnalyticsAllocationRow] = { excludeFree in
            let denom = excludeFree ? labeledSeconds : totalAll
            guard denom > 0 else { return [] }
            return taskMap.compactMap { key, val in
                if excludeFree && val.isFree { return nil }
                return TBAnalyticsAllocationRow(
                    id: "tsk-\(key)",
                    title: val.title,
                    label: val.label,
                    subtitle: val.isFree ? nil : val.label,
                    seconds: val.seconds,
                    sessionCount: val.count,
                    fraction: min(1.0, max(0.0, Double(val.seconds) / Double(denom))),
                    isDone: val.isDone,
                    isFreeFocus: val.isFree,
                    colorIndex: TBAnalyticsPalette.colorIndex(for: val.label)
                )
            }
            .sorted { a, b in
                if a.seconds != b.seconds { return a.seconds > b.seconds }
                return a.title < b.title
            }
        }

        return (
            hasLabeled: hasLabeled,
            freeFocusSeconds: freeSeconds,
            labeledTotalSeconds: labeledSeconds,
            labelsAll: makeLabelRows(false),
            labelsLabeledOnly: makeLabelRows(true),
            tasksAll: makeTaskRows(false),
            tasksLabeledOnly: makeTaskRows(true)
        )
    }

    private static func buildRhythmMatrix(
        validSessions: [TBSessionRecord],
        calendar: Calendar
    ) -> (
        matrix: [[Int]],
        hourTotals: [Int],
        weekdayTotals: [Int],
        maxCell: Int,
        maxHour: Int,
        maxWeekday: Int
    ) {
        var matrix = Array(repeating: Array(repeating: 0.0, count: 24), count: 7)

        for s in validSessions {
            guard s.actualSeconds > 0,
                  let start = parseISOTimestamp(s.startTime) else {
                continue
            }
            let targetEnd: Date
            if let parsedEnd = parseISOTimestamp(s.endTime), parsedEnd > start {
                let maxAllowed = start.addingTimeInterval(TimeInterval(s.actualSeconds + 60))
                targetEnd = min(parsedEnd, maxAllowed)
            } else {
                targetEnd = start.addingTimeInterval(TimeInterval(s.actualSeconds))
            }

            var cursor = start
            var guardSteps = 0
            while cursor < targetEnd && guardSteps < 48 {
                guardSteps += 1
                let comps = calendar.dateComponents([.year, .month, .day, .hour], from: cursor)
                let hourStart = calendar.date(from: comps) ?? cursor
                let nextHour = calendar.date(byAdding: .hour, value: 1, to: hourStart) ?? targetEnd
                let segEnd = nextHour > cursor ? min(targetEnd, nextHour) : targetEnd
                let delta = segEnd.timeIntervalSince(cursor)
                if delta > 0 {
                    let wdIdx = mondayZeroWeekday(for: cursor, calendar: calendar)
                    let hrIdx = max(0, min(23, comps.hour ?? 0))
                    matrix[wdIdx][hrIdx] += delta
                }
                if segEnd <= cursor { break }
                cursor = segEnd
            }
        }

        var intMatrix = Array(repeating: Array(repeating: 0, count: 24), count: 7)
        var hourTotals = Array(repeating: 0, count: 24)
        var weekdayTotals = Array(repeating: 0, count: 7)
        var maxCell = 0

        for r in 0..<7 {
            for c in 0..<24 {
                let secs = Int(matrix[r][c].rounded())
                intMatrix[r][c] = secs
                hourTotals[c] += secs
                weekdayTotals[r] += secs
                if secs > maxCell { maxCell = secs }
            }
        }

        return (
            matrix: intMatrix,
            hourTotals: hourTotals,
            weekdayTotals: weekdayTotals,
            maxCell: maxCell,
            maxHour: hourTotals.max() ?? 0,
            maxWeekday: weekdayTotals.max() ?? 0
        )
    }

    private static func buildDurationBins(
        sessions: [TBSessionRecord],
        targetMinutes: Int
    ) -> [TBAnalyticsDurationBin] {
        let halfTarget = max(5, targetMinutes / 2)
        let t1 = targetMinutes + 5
        let t2 = targetMinutes + 15
        let t3 = targetMinutes + 30

        var counts = Array(repeating: 0, count: 6)
        for s in sessions {
            let mins = Double(s.actualSeconds) / 60.0
            if s.isAbortedWork {
                if mins < Double(halfTarget) {
                    counts[0] += 1
                } else {
                    counts[1] += 1
                }
            } else {
                if mins < Double(t1) {
                    counts[2] += 1
                } else if mins < Double(t2) {
                    counts[3] += 1
                } else if mins < Double(t3) {
                    counts[4] += 1
                } else {
                    counts[5] += 1
                }
            }
        }

        let specs: [(id: String, label: String, aborted: Bool, extended: Bool)] = [
            ("b0", "<\(halfTarget)m", true, false),
            ("b1", "\(halfTarget)–\(max(halfTarget, targetMinutes - 1))m", true, false),
            ("b2", "\(targetMinutes)–\(t1)m", false, false),
            ("b3", "\(t1)–\(t2)m", false, false),
            ("b4", "\(t2)–\(t3)m", false, true),
            ("b5", "\(t3)m+", false, true)
        ]

        return specs.enumerated().map { idx, sp in
            TBAnalyticsDurationBin(
                id: sp.id,
                label: sp.label,
                count: counts[idx],
                isAborted: sp.aborted,
                isExtendedFlow: sp.extended
            )
        }
    }

    private static func computeMedianFirstFocusTime(
        validSessions: [TBSessionRecord],
        calendar: Calendar
    ) -> String? {
        guard !validSessions.isEmpty else { return nil }
        var earliestMinuteByDay: [String: Int] = [:]
        for s in validSessions {
            guard let dt = parseISOTimestamp(s.startTime) else { continue }
            let comps = calendar.dateComponents([.hour, .minute], from: dt)
            let minsFromMidnight = (comps.hour ?? 0) * 60 + (comps.minute ?? 0)
            if let existing = earliestMinuteByDay[s.date] {
                if minsFromMidnight < existing {
                    earliestMinuteByDay[s.date] = minsFromMidnight
                }
            } else {
                earliestMinuteByDay[s.date] = minsFromMidnight
            }
        }
        let sorted = earliestMinuteByDay.values.sorted()
        guard !sorted.isEmpty else { return nil }
        let med = median(ofSorted: sorted)
        return String(format: "%02d:%02d", med / 60, med % 60)
    }
}
