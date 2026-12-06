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
    var updatedAt: String?        // ISO-8601 UTC timestamp for multi-device merge

    var effectiveUpdatedAt: String? {
        updatedAt ?? completedAt ?? createdAt
    }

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
        completedAt: String?,
        updatedAt: String? = nil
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
        self.updatedAt = updatedAt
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
        updatedAt = try container.decodeIfPresent(String.self, forKey: .updatedAt)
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
        case updatedAt = "updated_at"
    }
}

struct TBEventAnchor: Codable, Identifiable, Equatable {
    let id: String
    var title: String
    var startDate: String         // YYYY-MM-DD
    var endDate: String           // YYYY-MM-DD (>= startDate)
    var updatedAt: String? = nil  // ISO-8601 UTC timestamp for multi-device merge

    init(
        id: String,
        title: String,
        startDate: String,
        endDate: String,
        updatedAt: String? = nil
    ) {
        self.id = id
        self.title = title
        self.startDate = startDate
        self.endDate = endDate
        self.updatedAt = updatedAt
    }

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case startDate = "start_date"
        case endDate = "end_date"
        case updatedAt = "updated_at"
    }
}

struct TBPlannerData: Codable, Equatable {
    var schemaVersion: Int = 1
    var tasks: [TBTask]
    var events: [TBEventAnchor]
    var activeTaskId: String?
    var labelOrder: [String]?
    var customLabels: [String]? // Legacy backward compatibility
    var updatedAt: String? = nil
    var deletedTasks: [String: String]? = nil
    var deletedEvents: [String: String]? = nil

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case tasks
        case events
        case activeTaskId = "active_task_id"
        case labelOrder = "label_order"
        case customLabels = "custom_labels"
        case updatedAt = "updated_at"
        case deletedTasks = "deleted_tasks"
        case deletedEvents = "deleted_events"
    }

    static func normalizedLabelOrder(
        primary: [String]?,
        secondary: [String]? = nil,
        legacyCustomLabels: [String]? = nil,
        tasks: [TBTask]
    ) -> [String] {
        var resolvedOrder: [String]
        if let savedOrder = primary, !savedOrder.isEmpty {
            resolvedOrder = savedOrder
        } else {
            let seedWithoutOther = TBTask.seedLabels.filter { $0 != TBTask.defaultLabel }
            let extra = (legacyCustomLabels ?? []).filter { !TBTask.seedLabels.contains($0) }
            resolvedOrder = seedWithoutOther + extra + [TBTask.defaultLabel]
        }

        var seen = Set<String>()
        var cleanOrder: [String] = []
        for lbl in resolvedOrder {
            let trimmed = lbl.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && !seen.contains(trimmed) {
                seen.insert(trimmed)
                cleanOrder.append(trimmed)
            }
        }

        let appendBeforeDefault: (String) -> Void = { raw in
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !seen.contains(trimmed) else { return }
            seen.insert(trimmed)
            if let otherIdx = cleanOrder.firstIndex(of: TBTask.defaultLabel) {
                cleanOrder.insert(trimmed, at: otherIdx)
            } else {
                cleanOrder.append(trimmed)
            }
        }

        for lbl in secondary ?? [] {
            appendBeforeDefault(lbl)
        }
        for t in tasks {
            appendBeforeDefault(t.label)
        }
        if !seen.contains(TBTask.defaultLabel) {
            cleanOrder.append(TBTask.defaultLabel)
        }
        return cleanOrder
    }

    static func pruneTombstones(_ raw: [String: String], now: Date = Date(), retentionDays: Double = 90) -> [String: String] {
        let cutoff = now.addingTimeInterval(-retentionDays * 86400)
        var kept: [String: String] = [:]
        for (id, ts) in raw {
            if let dt = TBDateUtil.parseISODate(ts) {
                if dt >= cutoff {
                    kept[id] = ts
                }
            } else {
                kept[id] = ts
            }
        }
        return kept
    }

    static func merged(local: TBPlannerData, remote: TBPlannerData, now: Date = Date()) -> TBPlannerData {
        // 1. Merge tombstones (newest deletion timestamp per entity) and prune >90-day tombstones
        var mergedDeletedTasks = remote.deletedTasks ?? [:]
        for (id, ts) in local.deletedTasks ?? [:] {
            if let existing = mergedDeletedTasks[id] {
                if TBDateUtil.isNewer(ts, than: existing) {
                    mergedDeletedTasks[id] = ts
                }
            } else {
                mergedDeletedTasks[id] = ts
            }
        }
        mergedDeletedTasks = pruneTombstones(mergedDeletedTasks, now: now)

        var mergedDeletedEvents = remote.deletedEvents ?? [:]
        for (id, ts) in local.deletedEvents ?? [:] {
            if let existing = mergedDeletedEvents[id] {
                if TBDateUtil.isNewer(ts, than: existing) {
                    mergedDeletedEvents[id] = ts
                }
            } else {
                mergedDeletedEvents[id] = ts
            }
        }
        mergedDeletedEvents = pruneTombstones(mergedDeletedEvents, now: now)

        // 2. Merge tasks by ID (LWW-Element-Set)
        let localTasksById = Dictionary(local.tasks.map { ($0.id, $0) }, uniquingKeysWith: { a, b in
            TBDateUtil.isNewer(b.effectiveUpdatedAt, than: a.effectiveUpdatedAt) ? b : a
        })
        let remoteTasksById = Dictionary(remote.tasks.map { ($0.id, $0) }, uniquingKeysWith: { a, b in
            TBDateUtil.isNewer(b.effectiveUpdatedAt, than: a.effectiveUpdatedAt) ? b : a
        })
        let allTaskIds = Set(localTasksById.keys).union(remoteTasksById.keys)

        var mergedTasks: [TBTask] = []
        mergedTasks.reserveCapacity(allTaskIds.count)
        for id in allTaskIds {
            let winner: TBTask
            switch (localTasksById[id], remoteTasksById[id]) {
            case (let l?, let r?):
                winner = TBDateUtil.isNewer(l.effectiveUpdatedAt, than: r.effectiveUpdatedAt) ? l : r
            case (let l?, nil):
                winner = l
            case (nil, let r?):
                winner = r
            case (nil, nil):
                continue
            }

            if let deletedAt = mergedDeletedTasks[id],
               !TBDateUtil.isNewer(winner.effectiveUpdatedAt, than: deletedAt) {
                continue
            }
            mergedDeletedTasks.removeValue(forKey: id)
            mergedTasks.append(winner)
        }
        mergedTasks.sort { a, b in
            if a.order != b.order { return a.order < b.order }
            if a.createdAt != b.createdAt { return a.createdAt < b.createdAt }
            return a.id < b.id
        }

        // 3. Merge events by ID (LWW-Element-Set)
        let localEventsById = Dictionary(local.events.map { ($0.id, $0) }, uniquingKeysWith: { a, b in
            TBDateUtil.isNewer(b.updatedAt, than: a.updatedAt) ? b : a
        })
        let remoteEventsById = Dictionary(remote.events.map { ($0.id, $0) }, uniquingKeysWith: { a, b in
            TBDateUtil.isNewer(b.updatedAt, than: a.updatedAt) ? b : a
        })
        let allEventIds = Set(localEventsById.keys).union(remoteEventsById.keys)

        var mergedEvents: [TBEventAnchor] = []
        mergedEvents.reserveCapacity(allEventIds.count)
        for id in allEventIds {
            let winner: TBEventAnchor
            switch (localEventsById[id], remoteEventsById[id]) {
            case (let l?, let r?):
                winner = TBDateUtil.isNewer(l.updatedAt, than: r.updatedAt) ? l : r
            case (let l?, nil):
                winner = l
            case (nil, let r?):
                winner = r
            case (nil, nil):
                continue
            }

            if let deletedAt = mergedDeletedEvents[id],
               !TBDateUtil.isNewer(winner.updatedAt, than: deletedAt) {
                continue
            }
            mergedDeletedEvents.removeValue(forKey: id)
            mergedEvents.append(winner)
        }
        mergedEvents.sort { a, b in
            if a.startDate != b.startDate { return a.startDate < b.startDate }
            if a.title != b.title { return a.title < b.title }
            return a.id < b.id
        }

        // 4. Merge metadata (labelOrder, activeTaskId, top-level updatedAt)
        let localMetaNewer = TBDateUtil.isNewer(local.updatedAt, than: remote.updatedAt)
        let primaryLabelOrder = localMetaNewer ? local.labelOrder : remote.labelOrder
        let secondaryLabelOrder = localMetaNewer ? remote.labelOrder : local.labelOrder
        let legacyLabels = localMetaNewer ? (local.customLabels ?? remote.customLabels) : (remote.customLabels ?? local.customLabels)
        let mergedLabelOrder = normalizedLabelOrder(
            primary: primaryLabelOrder,
            secondary: secondaryLabelOrder,
            legacyCustomLabels: legacyLabels,
            tasks: mergedTasks
        )

        let candidateActiveId = localMetaNewer ? local.activeTaskId : remote.activeTaskId
        let mergedActiveTaskId: String?
        if let aid = candidateActiveId, mergedTasks.contains(where: { $0.id == aid && !$0.isDone }) {
            mergedActiveTaskId = aid
        } else {
            mergedActiveTaskId = nil
        }

        let mergedUpdatedAt = localMetaNewer ? local.updatedAt : (remote.updatedAt ?? local.updatedAt)

        return TBPlannerData(
            schemaVersion: max(local.schemaVersion, remote.schemaVersion),
            tasks: mergedTasks,
            events: mergedEvents,
            activeTaskId: mergedActiveTaskId,
            labelOrder: mergedLabelOrder,
            customLabels: nil,
            updatedAt: mergedUpdatedAt,
            deletedTasks: mergedDeletedTasks.isEmpty ? nil : mergedDeletedTasks,
            deletedEvents: mergedDeletedEvents.isEmpty ? nil : mergedDeletedEvents
        )
    }

    static func semanticallyEquivalent(_ a: TBPlannerData, _ b: TBPlannerData) -> Bool {
        if a.activeTaskId != b.activeTaskId { return false }
        if (a.deletedTasks ?? [:]) != (b.deletedTasks ?? [:]) { return false }
        if (a.deletedEvents ?? [:]) != (b.deletedEvents ?? [:]) { return false }
        let labelsA = normalizedLabelOrder(primary: a.labelOrder, legacyCustomLabels: a.customLabels, tasks: a.tasks)
        let labelsB = normalizedLabelOrder(primary: b.labelOrder, legacyCustomLabels: b.customLabels, tasks: b.tasks)
        if labelsA != labelsB { return false }
        let tasksA = Dictionary(a.tasks.map { ($0.id, $0) }, uniquingKeysWith: { _, rhs in rhs })
        let tasksB = Dictionary(b.tasks.map { ($0.id, $0) }, uniquingKeysWith: { _, rhs in rhs })
        if tasksA != tasksB { return false }
        let eventsA = Dictionary(a.events.map { ($0.id, $0) }, uniquingKeysWith: { _, rhs in rhs })
        let eventsB = Dictionary(b.events.map { ($0.id, $0) }, uniquingKeysWith: { _, rhs in rhs })
        return eventsA == eventsB
    }
}

enum TBStorageConfig {
    static let customDataDirDefaultsKey = "TBDataDirectoryPath"
    static let deviceSyncIdDefaultsKey = "TBDeviceSyncId"

    static func defaultDataDirectoryURL() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".tomatobar", isDirectory: true)
    }

    static func localSupportDirectoryURL() -> URL {
        let fm = FileManager.default
        if let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            return appSupport.appendingPathComponent("TomatoBar", isDirectory: true)
        }
        return fm.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/TomatoBar", isDirectory: true)
    }

    static func resolvedDataDirectoryURL(explicit: URL? = nil, defaults: UserDefaults = .standard) -> URL {
        if let explicit = explicit {
            return explicit.standardizedFileURL
        }
        if let envDir = ProcessInfo.processInfo.environment["TOMATOBAR_DATA_DIR"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !envDir.isEmpty {
            let expanded = (envDir as NSString).expandingTildeInPath
            return URL(fileURLWithPath: expanded, isDirectory: true).standardizedFileURL
        }
        if let saved = defaults.string(forKey: customDataDirDefaultsKey)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !saved.isEmpty {
            let expanded = (saved as NSString).expandingTildeInPath
            return URL(fileURLWithPath: expanded, isDirectory: true).standardizedFileURL
        }
        return defaultDataDirectoryURL().standardizedFileURL
    }

    static func isUsingCustomDataDirectory(defaults: UserDefaults = .standard) -> Bool {
        guard let saved = defaults.string(forKey: customDataDirDefaultsKey)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !saved.isEmpty else {
            return false
        }
        let expanded = URL(fileURLWithPath: (saved as NSString).expandingTildeInPath, isDirectory: true).standardizedFileURL
        return expanded.path != defaultDataDirectoryURL().standardizedFileURL.path
    }

    static func sanitizeDeviceId(_ raw: String) -> String {
        let lower = raw.lowercased()
        var out = ""
        var prevDash = false
        for scalar in lower.unicodeScalars {
            let isAlnum = (scalar.value >= 97 && scalar.value <= 122) || (scalar.value >= 48 && scalar.value <= 57)
            if isAlnum {
                out.unicodeScalars.append(scalar)
                prevDash = false
            } else if !prevDash && !out.isEmpty {
                out.append("-")
                prevDash = true
            }
        }
        let trimmed = out.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return trimmed.isEmpty ? "mac" : trimmed
    }

    static func resolvedDeviceId(explicit: String? = nil, defaults: UserDefaults = .standard) -> String {
        if let explicit = explicit?.trimmingCharacters(in: .whitespacesAndNewlines), !explicit.isEmpty {
            return sanitizeDeviceId(explicit)
        }
        if let saved = defaults.string(forKey: deviceSyncIdDefaultsKey)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !saved.isEmpty {
            return saved
        }
        let hostRaw = Host.current().localizedName ?? ProcessInfo.processInfo.hostName
        let hostPrefix = String(sanitizeDeviceId(hostRaw).prefix(20)).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let base = hostPrefix.isEmpty ? "mac" : hostPrefix
        let suffix = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(6))
        let generated = "\(base)-\(suffix)"
        defaults.set(generated, forKey: deviceSyncIdDefaultsKey)
        return generated
    }

    static func displayPath(for url: URL) -> String {
        (url.standardizedFileURL.path as NSString).abbreviatingWithTildeInPath
    }

    static func isConflictCopy(filename: String, prefix: String, suffix: String) -> Bool {
        guard filename.hasPrefix(prefix),
              filename.hasSuffix(suffix),
              filename != prefix + suffix else {
            return false
        }
        return filename.localizedCaseInsensitiveContains("conflict") || filename.contains("冲突")
    }

    static func directoryContainsSyncData(_ dirURL: URL) -> Bool {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: dirURL.path) else {
            return false
        }
        for name in names {
            if name == "planner.json" || name == "sessions.jsonl" {
                return true
            }
            if name.hasPrefix("sessions_") && name.hasSuffix(".jsonl") {
                return true
            }
            if isConflictCopy(filename: name, prefix: "planner", suffix: ".json") ||
               isConflictCopy(filename: name, prefix: "sessions", suffix: ".jsonl") {
                return true
            }
        }
        return false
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

    private static let isoMillisUTCFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        f.timeZone = TimeZone(secondsFromGMT: 0)
        return f
    }()

    private static let isoPlainParser: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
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

    static func isoTimestampNow(now: Date = Date()) -> String {
        lock.lock()
        defer { lock.unlock() }
        return isoMillisUTCFormatter.string(from: now)
    }

    static func parseISODate(_ raw: String?) -> Date? {
        guard let raw = raw, !raw.isEmpty else { return nil }
        lock.lock()
        defer { lock.unlock() }
        if let dt = isoMillisUTCFormatter.date(from: raw) {
            return dt
        }
        return isoPlainParser.date(from: raw)
    }

    static func isNewer(_ candidate: String?, than reference: String?) -> Bool {
        guard let candDate = parseISODate(candidate) else {
            return false
        }
        guard let refDate = parseISODate(reference) else {
            return true
        }
        return candDate > refDate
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
