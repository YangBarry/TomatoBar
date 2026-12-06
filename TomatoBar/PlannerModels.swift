import AppKit
import Foundation

struct TBTask: Codable, Identifiable, Equatable {
    static let seedLabels: [String] = [
        "deep-research",
        "genai-investment",
        "paper-trading",
        "loan-pricing",
        "teaching",
        "admin",
        "family",
        "other"
    ]
    static let defaultLabel: String = "other"

    let id: String
    var title: String
    var isDone: Bool
    var scheduledDates: [String]  // Sorted unique YYYY-MM-DD; empty means Backlog
    var deadline: String?         // Optional YYYY-MM-DD
    var label: String             // Seed or custom label; defaults to "other"
    var link: String?             // Optional conversation ID or URL
    var note: String?             // Optional free-form notes
    var order: Int
    let createdAt: String         // ISO-8601
    var completedAt: String?      // ISO-8601

    init(
        id: String,
        title: String,
        isDone: Bool,
        scheduledDates: [String],
        deadline: String?,
        label: String = TBTask.defaultLabel,
        link: String? = nil,
        note: String? = nil,
        order: Int,
        createdAt: String,
        completedAt: String?
    ) {
        self.id = id
        self.title = title
        self.isDone = isDone
        self.scheduledDates = scheduledDates
        self.deadline = deadline
        self.label = label
        self.link = link
        self.note = note
        self.order = order
        self.createdAt = createdAt
        self.completedAt = completedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        isDone = try container.decode(Bool.self, forKey: .isDone)
        scheduledDates = try container.decode([String].self, forKey: .scheduledDates)
        deadline = try container.decodeIfPresent(String.self, forKey: .deadline)
        label = try container.decodeIfPresent(String.self, forKey: .label) ?? Self.defaultLabel
        link = try container.decodeIfPresent(String.self, forKey: .link)
        note = try container.decodeIfPresent(String.self, forKey: .note)
        order = try container.decode(Int.self, forKey: .order)
        createdAt = try container.decode(String.self, forKey: .createdAt)
        completedAt = try container.decodeIfPresent(String.self, forKey: .completedAt)
    }

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case isDone = "is_done"
        case scheduledDates = "scheduled_dates"
        case deadline
        case label
        case link
        case note
        case order
        case createdAt = "created_at"
        case completedAt = "completed_at"
    }
}

struct TBEventAnchor: Codable, Identifiable, Equatable {
    let id: String
    var title: String
    var startDate: String         // YYYY-MM-DD
    var endDate: String           // YYYY-MM-DD (>= startDate)

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case startDate = "start_date"
        case endDate = "end_date"
    }
}

struct TBPlannerData: Codable {
    var schemaVersion: Int = 1
    var tasks: [TBTask]
    var events: [TBEventAnchor]
    var activeTaskId: String?
    var labelOrder: [String]?
    var customLabels: [String]? // Legacy backward compatibility

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case tasks
        case events
        case activeTaskId = "active_task_id"
        case labelOrder = "label_order"
        case customLabels = "custom_labels"
    }
}

enum TBLinkHelper {
    private static let cacheLock = NSLock()
    private static var urlCache: [String: URL?] = [:]

    static func openableURL(for raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        cacheLock.lock()
        if let cached = urlCache[trimmed] {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()

        let resolved = resolveOpenableURL(for: trimmed)

        cacheLock.lock()
        if urlCache.count > 256 {
            urlCache.removeAll(keepingCapacity: true)
        }
        urlCache[trimmed] = resolved
        cacheLock.unlock()
        return resolved
    }

    private static func resolveOpenableURL(for trimmed: String) -> URL? {
        if trimmed.hasPrefix("/") {
            return FileManager.default.fileExists(atPath: trimmed)
                ? URL(fileURLWithPath: trimmed)
                : nil
        }
        guard let url = URL(string: trimmed),
              let scheme = url.scheme, !scheme.isEmpty else {
            return nil
        }
        if NSWorkspace.shared.urlForApplication(toOpen: url) != nil {
            return url
        }
        return nil
    }

    /// Opens URL if macOS has a handler (returns true); otherwise copies the raw string to clipboard (returns false).
    @discardableResult
    static func openOrCopy(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if let url = openableURL(for: trimmed) {
            NSWorkspace.shared.open(url)
            return true
        }
        // Re-check local file path once on explicit click in case the file was newly created
        if trimmed.hasPrefix("/"), FileManager.default.fileExists(atPath: trimmed) {
            let url = URL(fileURLWithPath: trimmed)
            cacheLock.lock()
            urlCache[trimmed] = url
            cacheLock.unlock()
            NSWorkspace.shared.open(url)
            return true
        }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(trimmed, forType: .string)
        return false
    }
}

struct TBUpcomingItem: Identifiable, Equatable {
    enum Kind: Equatable {
        case deadline(taskId: String)
        case event(eventId: String)
    }

    let id: String
    let kind: Kind
    let date: String
    let endDate: String
    let title: String
    let daysAway: Int

    var isDeadline: Bool {
        if case .deadline = kind { return true }
        return false
    }

    var dateDisplay: String {
        if endDate != date {
            let startShort = TBDateUtil.shortDisplay(date)
            let startParts = date.split(separator: "-")
            let endParts = endDate.split(separator: "-")
            if startParts.count == 3, endParts.count == 3,
               startParts[0] == endParts[0], startParts[1] == endParts[1],
               let day = Int(endParts[2]) {
                return "\(startShort)–\(day)"
            }
            return "\(startShort)–\(TBDateUtil.shortDisplay(endDate))"
        }
        return TBDateUtil.shortDisplay(date)
    }
}

struct TBMonthCell: Identifiable, Equatable {
    var id: String { dateStr }
    let dateStr: String
    let dayNum: Int
    let inCurrentMonth: Bool
    let weekday: Int // 0 = Sunday ... 6 = Saturday
}

struct TBDragPayload: Codable, Equatable {
    static let prefix = "TBDRAG:"

    let kind: String      // "backlog-task", "cal-task", "cal-deadline", "cal-event", "reorder-task", "reorder-label"
    let id: String
    let sourceDate: String?

    func encodeToString() -> String {
        guard let data = try? JSONEncoder().encode(self),
              let json = String(data: data, encoding: .utf8) else {
            return ""
        }
        return Self.prefix + json
    }

    static func decode(from string: String) -> TBDragPayload? {
        guard string.hasPrefix(Self.prefix) else { return nil }
        let json = String(string.dropFirst(Self.prefix.count))
        guard let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(TBDragPayload.self, from: data)
    }
}

enum TBDateUtil {
    private static let lock = NSLock()
    private static let weekdaysEn = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
    private static let shortMonthsEn = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
    private static let fullMonthsEn = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"]

    private static var cachedCalendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone.current
        cal.firstWeekday = 1 // Sunday
        return cal
    }()

    private static var monthGridCache: [Int: [TBMonthCell]] = [:]

    private static let ymdFormatter: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone.current
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private static let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withTimeZone]
        f.timeZone = TimeZone.current
        return f
    }()

    private static func syncedCalendarUnlocked() -> Calendar {
        let tz = TimeZone.current
        if cachedCalendar.timeZone != tz {
            cachedCalendar.timeZone = tz
        }
        return cachedCalendar
    }

    private static func stringUnlocked(from date: Date) -> String {
        let tz = TimeZone.current
        if ymdFormatter.timeZone != tz {
            ymdFormatter.timeZone = tz
        }
        return ymdFormatter.string(from: date)
    }

    private static func dateUnlocked(from dateStr: String) -> Date? {
        let tz = TimeZone.current
        if ymdFormatter.timeZone != tz {
            ymdFormatter.timeZone = tz
        }
        return ymdFormatter.date(from: dateStr)
    }

    static func todayString(now: Date = Date()) -> String {
        string(from: now)
    }

    static func string(from date: Date) -> String {
        lock.lock()
        defer { lock.unlock() }
        return stringUnlocked(from: date)
    }

    static func date(from dateStr: String) -> Date? {
        lock.lock()
        defer { lock.unlock() }
        return dateUnlocked(from: dateStr)
    }

    static func isoNow() -> String {
        lock.lock()
        defer { lock.unlock() }
        let tz = TimeZone.current
        if isoFormatter.timeZone != tz {
            isoFormatter.timeZone = tz
        }
        return isoFormatter.string(from: Date())
    }

    static func addingDays(_ dateStr: String, _ delta: Int) -> String {
        if delta == 0 { return dateStr }
        lock.lock()
        defer { lock.unlock() }
        let cal = syncedCalendarUnlocked()
        guard let base = dateUnlocked(from: dateStr),
              let shifted = cal.date(byAdding: .day, value: delta, to: base) else {
            return dateStr
        }
        return stringUnlocked(from: shifted)
    }

    static func daysBetween(_ fromStr: String, _ toStr: String) -> Int {
        if fromStr == toStr { return 0 }
        lock.lock()
        defer { lock.unlock() }
        let cal = syncedCalendarUnlocked()
        guard let a = dateUnlocked(from: fromStr), let b = dateUnlocked(from: toStr) else { return 0 }
        let startA = cal.startOfDay(for: a)
        let startB = cal.startOfDay(for: b)
        return cal.dateComponents([.day], from: startA, to: startB).day ?? 0
    }

    static func shortDisplay(_ dateStr: String) -> String {
        let parts = dateStr.split(separator: "-")
        guard parts.count == 3, let m = Int(parts[1]), let d = Int(parts[2]) else {
            return dateStr
        }
        return "\(m)/\(d)"
    }

    static func fullDisplay(_ dateStr: String) -> String {
        lock.lock()
        defer { lock.unlock() }
        let cal = syncedCalendarUnlocked()
        guard let dt = dateUnlocked(from: dateStr) else { return dateStr }
        let comps = cal.dateComponents([.month, .day, .weekday], from: dt)
        let mIdx = max(0, min(11, (comps.month ?? 1) - 1))
        let d = comps.day ?? 1
        let wdIdx = max(0, min(6, (comps.weekday ?? 1) - 1))
        return "\(weekdaysEn[wdIdx]), \(shortMonthsEn[mIdx]) \(d)"
    }

    static func yearMonth(of dateStr: String) -> (year: Int, month: Int) {
        let parts = dateStr.split(separator: "-")
        if parts.count == 3, let y = Int(parts[0]), let m = Int(parts[1]) {
            return (y, m)
        }
        lock.lock()
        defer { lock.unlock() }
        let cal = syncedCalendarUnlocked()
        let comps = cal.dateComponents([.year, .month], from: Date())
        return (comps.year ?? 2026, comps.month ?? 1)
    }

    static func monthTitle(year: Int, month: Int) -> String {
        let mIdx = max(0, min(11, month - 1))
        return "\(fullMonthsEn[mIdx]) \(year)"
    }

    static func shortMonthTitle(year: Int, month: Int) -> String {
        let mIdx = max(0, min(11, month - 1))
        return "\(shortMonthsEn[mIdx]) \(year)"
    }

    static func shiftMonth(year: Int, month: Int, delta: Int) -> (year: Int, month: Int) {
        lock.lock()
        defer { lock.unlock() }
        let cal = syncedCalendarUnlocked()
        var comps = DateComponents()
        comps.year = year
        comps.month = month
        comps.day = 1
        guard let first = cal.date(from: comps),
              let shifted = cal.date(byAdding: .month, value: delta, to: first) else {
            return (year, month)
        }
        let res = cal.dateComponents([.year, .month], from: shifted)
        return (res.year ?? year, res.month ?? month)
    }

    static func monthGridDays(year: Int, month: Int) -> [TBMonthCell] {
        let key = year * 100 + month
        lock.lock()
        defer { lock.unlock() }
        if let cached = monthGridCache[key] {
            return cached
        }

        let cal = syncedCalendarUnlocked()
        var comps = DateComponents()
        comps.year = year
        comps.month = month
        comps.day = 1
        guard let firstOfMonth = cal.date(from: comps),
              let range = cal.range(of: .day, in: .month, for: firstOfMonth) else {
            return []
        }

        let firstWeekday = (cal.component(.weekday, from: firstOfMonth) - 1) // 0=Sun..6=Sat
        let daysInMonth = range.count
        let totalCells = (firstWeekday + daysInMonth > 35) ? 42 : 35
        guard let gridStart = cal.date(byAdding: .day, value: -firstWeekday, to: firstOfMonth) else {
            return []
        }

        var cells: [TBMonthCell] = []
        cells.reserveCapacity(totalCells)
        for offset in 0..<totalCells {
            guard let dt = cal.date(byAdding: .day, value: offset, to: gridStart) else { continue }
            let c = cal.dateComponents([.year, .month, .day, .weekday], from: dt)
            let dStr = stringUnlocked(from: dt)
            cells.append(TBMonthCell(
                dateStr: dStr,
                dayNum: c.day ?? 1,
                inCurrentMonth: (c.year == year && c.month == month),
                weekday: max(0, min(6, (c.weekday ?? 1) - 1))
            ))
        }
        if monthGridCache.count > 48 {
            monthGridCache.removeAll(keepingCapacity: true)
        }
        monthGridCache[key] = cells
        return cells
    }
}
