import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Shared Drag Helper & Inline Rename

final class TBDragItemProvider: NSItemProvider {
    private let sessionId: UUID

    init(payloadString: String, sessionId: UUID) {
        self.sessionId = sessionId
        super.init()
        registerObject(payloadString as NSString, visibility: .all)
    }

    deinit {
        let sid = sessionId
        DispatchQueue.main.async {
            if TBDragHelper.activeSessionId == sid {
                TBDragHelper.activePayload = nil
                TBDragHelper.activeSessionId = nil
            }
        }
    }
}

enum TBDragHelper {
    static var activePayload: TBDragPayload? = nil
    static var activeSessionId: UUID? = nil

    static var currentDragKind: String? {
        activePayload?.kind
    }

    private static let installResignObserverOnce: Void = {
        NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { _ in
            activePayload = nil
            activeSessionId = nil
        }
    }()

    static func itemProvider(for payload: TBDragPayload) -> NSItemProvider {
        _ = installResignObserverOnce
        let sid = UUID()
        activePayload = payload
        activeSessionId = sid
        return TBDragItemProvider(payloadString: payload.encodeToString(), sessionId: sid)
    }

    static func loadPayload(from providers: [NSItemProvider], completion: @escaping (TBDragPayload) -> Void) -> Bool {
        guard let provider = providers.first(where: { $0.canLoadObject(ofClass: NSString.self) }) else {
            activePayload = nil
            activeSessionId = nil
            return false
        }
        provider.loadObject(ofClass: NSString.self) { object, _ in
            guard let str = object as? String,
                  let payload = TBDragPayload.decode(from: str) else {
                DispatchQueue.main.async {
                    activePayload = nil
                    activeSessionId = nil
                }
                return
            }
            DispatchQueue.main.async {
                activePayload = nil
                activeSessionId = nil
                completion(payload)
            }
        }
        return true
    }
}

/// Tracks clicks outside the attached view's exact bounds (ignoring outer ScrollViews), window deactivation,
/// and optional quick double-click escalation right after an inline editor opens.
struct TBClickOutsideAnchor: NSViewRepresentable {
    let onOutsideClick: () -> Void
    var onQuickDoubleClick: (() -> Void)? = nil

    func makeNSView(context: Context) -> TBClickOutsideAnchorView {
        let view = TBClickOutsideAnchorView()
        view.onOutsideClick = onOutsideClick
        view.onQuickDoubleClick = onQuickDoubleClick
        return view
    }

    func updateNSView(_ nsView: TBClickOutsideAnchorView, context: Context) {
        nsView.onOutsideClick = onOutsideClick
        nsView.onQuickDoubleClick = onQuickDoubleClick
    }
}

final class TBClickOutsideAnchorView: NSView {
    var onOutsideClick: () -> Void = {}
    var onQuickDoubleClick: (() -> Void)? = nil
    private var eventMonitor: Any? = nil
    private var resignObserver: NSObjectProtocol? = nil
    private var installGeneration: Int = 0
    private let openedAt: TimeInterval = CACurrentMediaTime()

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        teardownMonitors()
        guard let hostWindow = window else { return }
        installGeneration += 1
        let gen = installGeneration
        DispatchQueue.main.async { [weak self, weak hostWindow] in
            guard let self = self,
                  self.installGeneration == gen,
                  let win = hostWindow,
                  self.window === win else { return }
            self.installMonitors(for: win)
        }
    }

    private func installMonitors(for hostWindow: NSWindow) {
        guard eventMonitor == nil else { return }
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self = self, let win = self.window else { return event }
            let rectInWindow = self.convert(self.bounds, to: nil).insetBy(dx: -4, dy: -4)
            let isOutside = (event.window !== win) || !rectInWindow.contains(event.locationInWindow)
            if isOutside {
                win.makeFirstResponder(nil)
                let callback = self.onOutsideClick
                DispatchQueue.main.async {
                    callback()
                }
                return event
            }
            if event.type == .leftMouseDown,
               event.clickCount >= 2,
               CACurrentMediaTime() - self.openedAt <= max(0.35, NSEvent.doubleClickInterval),
               let onDbl = self.onQuickDoubleClick {
                win.makeFirstResponder(nil)
                DispatchQueue.main.async {
                    onDbl()
                }
                return nil
            }
            return event
        }
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: hostWindow,
            queue: .main
        ) { [weak self] _ in
            guard let self = self else { return }
            self.onOutsideClick()
        }
    }

    private func teardownMonitors() {
        installGeneration += 1
        if let monitor = eventMonitor {
            NSEvent.removeMonitor(monitor)
            eventMonitor = nil
        }
        if let observer = resignObserver {
            NotificationCenter.default.removeObserver(observer)
            resignObserver = nil
        }
    }

    deinit {
        teardownMonitors()
    }
}

struct TBInlineEditTarget: Equatable {
    enum Kind: Equatable {
        case task
        case event
    }
    let kind: Kind
    let id: String
    let location: String
}

struct TBInlineRenameField: View {
    let initialText: String
    let font: Font
    let onCommit: (String) -> Void
    let onCancel: () -> Void
    let onQuickDoubleClick: (() -> Void)?

    @State private var text: String
    @State private var finished = false
    @State private var hasFocusedOnce = false
    @FocusState private var focused: Bool

    init(
        initialText: String,
        font: Font = .system(size: 12),
        onCommit: @escaping (String) -> Void,
        onCancel: @escaping () -> Void,
        onQuickDoubleClick: (() -> Void)? = nil
    ) {
        self.initialText = initialText
        self.font = font
        self.onCommit = onCommit
        self.onCancel = onCancel
        self.onQuickDoubleClick = onQuickDoubleClick
        _text = State(initialValue: initialText)
    }

    var body: some View {
        let quickDbl: (() -> Void)? = (text == initialText && onQuickDoubleClick != nil) ? {
            cancelOnce()
            onQuickDoubleClick?()
        } : nil

        TextField("", text: $text)
            .textFieldStyle(.plain)
            .font(font)
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .background(
                ZStack {
                    TBClickOutsideAnchor(
                        onOutsideClick: { commitOnce() },
                        onQuickDoubleClick: quickDbl
                    )
                    RoundedRectangle(cornerRadius: 4)
                        .fill(Color(NSColor.textBackgroundColor))
                        .overlay(
                            RoundedRectangle(cornerRadius: 4)
                                .stroke(Color.accentColor, lineWidth: 1)
                        )
                }
            )
            .focused($focused)
            .onSubmit {
                commitOnce()
            }
            .onExitCommand {
                cancelOnce()
            }
            .onChange(of: focused) { isFocused in
                if isFocused {
                    hasFocusedOnce = true
                } else if hasFocusedOnce {
                    commitOnce()
                }
            }
            .onAppear {
                DispatchQueue.main.async {
                    focused = true
                }
            }
            .onDisappear {
                commitOnce()
            }
    }

    private func commitOnce() {
        guard !finished else { return }
        finished = true
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.isEmpty {
            onCancel()
        } else {
            onCommit(clean)
        }
    }

    private func cancelOnce() {
        guard !finished else { return }
        finished = true
        onCancel()
    }
}

private struct TBFlowLayout: Layout {
    var horizontalSpacing: CGFloat = 6
    var verticalSpacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        let rows = computeRows(maxWidth: maxWidth, subviews: subviews)
        let totalHeight = rows.reduce(CGFloat(0)) { acc, row in
            acc + row.height
        } + CGFloat(max(0, rows.count - 1)) * verticalSpacing
        let maxRowWidth = rows.map(\.width).max() ?? 0
        return CGSize(width: min(maxRowWidth, maxWidth), height: totalHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = computeRows(maxWidth: bounds.width, subviews: subviews)
        var y = bounds.minY
        for row in rows {
            var x = bounds.minX
            for item in row.items {
                let offsetY = (row.height - item.size.height) * 0.5
                item.subview.place(
                    at: CGPoint(x: x, y: y + offsetY),
                    proposal: ProposedViewSize(item.size)
                )
                x += item.size.width + horizontalSpacing
            }
            y += row.height + verticalSpacing
        }
    }

    private struct RowItem {
        let subview: LayoutSubview
        let size: CGSize
    }

    private struct Row {
        var items: [RowItem] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func computeRows(maxWidth: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var current = Row()

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            let needed = current.items.isEmpty ? size.width : (current.width + horizontalSpacing + size.width)
            if !current.items.isEmpty && needed > maxWidth {
                rows.append(current)
                current = Row(items: [RowItem(subview: subview, size: size)], width: size.width, height: size.height)
            } else {
                current.items.append(RowItem(subview: subview, size: size))
                current.width = needed
                current.height = max(current.height, size.height)
            }
        }
        if !current.items.isEmpty {
            rows.append(current)
        }
        return rows
    }
}

// MARK: - Task Reorder Drop Delegate (shared by Right Inspector & Popover)

enum TBReorderPosition {
    case none, before, after
}

struct TBTaskReorderDropDelegate: DropDelegate {
    let targetTaskId: String
    let dateStr: String
    let rowHeight: CGFloat
    let planner: TBPlannerStore
    @Binding var dropPosition: TBReorderPosition

    private func isCompatible() -> Bool {
        guard let payload = TBDragHelper.activePayload else { return false }
        return payload.kind == "reorder-task" && payload.id != targetTaskId && payload.sourceDate == dateStr
    }

    func validateDrop(info: DropInfo) -> Bool {
        isCompatible()
    }

    func dropEntered(info: DropInfo) {
        guard isCompatible() else {
            dropPosition = .none
            return
        }
        updatePosition(info)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        guard isCompatible() else {
            dropPosition = .none
            return DropProposal(operation: .forbidden)
        }
        updatePosition(info)
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) {
        dropPosition = .none
    }

    func performDrop(info: DropInfo) -> Bool {
        let insertAfter = info.location.y > (rowHeight * 0.5)
        dropPosition = .none
        guard isCompatible() else { return false }
        let providers = info.itemProviders(for: [.plainText])
        return TBDragHelper.loadPayload(from: providers) { payload in
            guard payload.kind == "reorder-task", payload.id != targetTaskId, payload.sourceDate == dateStr else { return }
            planner.reorderUndoneTasks(
                on: dateStr,
                moving: payload.id,
                relativeTo: targetTaskId,
                insertAfter: insertAfter
            )
        }
    }

    private func updatePosition(_ info: DropInfo) {
        dropPosition = info.location.y > (rowHeight * 0.5) ? .after : .before
    }
}

// MARK: - Main Planner Window View

struct TBPlannerWindowView: View {
    let timer: TBTimer
    @ObservedObject var planner: TBPlannerStore
    @ObservedObject var windowState: TBPlannerWindowState
    @ObservedObject var log = logger
    @StateObject private var analyticsCache = TBAnalyticsCache()

    @State private var displayYear: Int
    @State private var displayMonth: Int
    @State private var selectedDate: String
    @State private var lastTodayDate: String
    @State private var activeModal: TBPlannerModalMode? = nil
    @State private var inlineEdit: TBInlineEditTarget? = nil
    @State private var analyticsRange: TBAnalyticsRange = .thirtyDays

    private let windowModeOptions: [TBPillSegmentOption<TBPlannerWindowMode>] = [
        TBPillSegmentOption(value: .planner, label: "Planner"),
        TBPillSegmentOption(value: .analytics, label: "Analytics")
    ]

    private let analyticsRangeOptions: [TBPillSegmentOption<TBAnalyticsRange>] = TBAnalyticsRange.allCases.map {
        TBPillSegmentOption(value: $0, label: $0.rawValue)
    }

    init(
        timer: TBTimer,
        planner: TBPlannerStore,
        windowState: TBPlannerWindowState = TBPlannerWindowState()
    ) {
        self.timer = timer
        self.planner = planner
        self.windowState = windowState
        let today = planner.todayDateStr
        let ym = TBDateUtil.yearMonth(of: today)
        _displayYear = State(initialValue: ym.year)
        _displayMonth = State(initialValue: ym.month)
        _selectedDate = State(initialValue: today)
        _lastTodayDate = State(initialValue: today)
    }

    private var currentAnalyticsSnapshot: TBAnalyticsSnapshot {
        analyticsCache.snapshot(
            range: analyticsRange,
            todayStr: planner.todayDateStr,
            sessions: log.allSessions,
            tasks: planner.tasks,
            labelOrder: planner.labelOrder
        )
    }

    var body: some View {
        let analyticsSnapshot: TBAnalyticsSnapshot? = (windowState.mode == .analytics)
            ? currentAnalyticsSnapshot
            : nil

        VStack(spacing: 0) {
            toolbarView(analyticsSnapshot: analyticsSnapshot)
            Divider()
            if let snapshot = analyticsSnapshot {
                TBAnalyticsDashboardView(
                    snapshot: snapshot,
                    onJumpToDateInPlanner: { dateStr in
                        selectAndRevealDate(dateStr)
                        windowState.mode = .planner
                    }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(spacing: 0) {
                    PlannerLeftSidebarView(
                        selectedDate: selectedDate,
                        planner: planner,
                        inlineEdit: $inlineEdit,
                        onJumpToDate: { dateStr in
                            selectAndRevealDate(dateStr)
                        },
                        onOpenEditTask: { task in
                            openModal(.editTask(task))
                        }
                    )
                    .frame(width: 212)

                    Divider()

                    PlannerCalendarGridView(
                        year: displayYear,
                        month: displayMonth,
                        selectedDate: selectedDate,
                        isModalOpen: activeModal != nil,
                        timer: timer,
                        planner: planner,
                        log: log,
                        onSelectDate: { dateStr in
                            selectAndRevealDate(dateStr)
                        },
                        onOpenCreateForDate: { cellDate in
                            selectedDate = cellDate
                            openModal(.create(defaultDate: cellDate))
                        },
                        onOpenEditTask: { task, cellDate in
                            selectedDate = cellDate
                            openModal(.editTask(task))
                        },
                        onOpenEditEvent: { event, cellDate in
                            selectedDate = cellDate
                            openModal(.editEvent(event))
                        },
                        onMovedToDate: { targetDate in
                            selectedDate = targetDate
                        }
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    Divider()

                    PlannerRightInspectorView(
                        dateStr: selectedDate,
                        timer: timer,
                        planner: planner,
                        log: log,
                        inlineEdit: $inlineEdit,
                        onOpenEditTask: { task in
                            openModal(.editTask(task))
                        },
                        onOpenEditEvent: { event in
                            openModal(.editEvent(event))
                        }
                    )
                    .frame(width: 280)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color(NSColor.windowBackgroundColor))
        .background(modeShortcutTriggers)
        .onChange(of: windowState.mode) { _ in
            inlineEdit = nil
        }
        .onChange(of: planner.todayDateStr) { newToday in
            if selectedDate == lastTodayDate {
                selectAndRevealDate(newToday)
            }
            lastTodayDate = newToday
        }
        .sheet(item: $activeModal) { mode in
            TBPlannerEditorSheet(
                mode: mode,
                planner: planner,
                log: log,
                timerIsIdle: timer.currentState == .idle,
                onDismiss: { activeModal = nil }
            )
        }
    }

    private var modeShortcutTriggers: some View {
        HStack(spacing: 0) {
            Button("") {
                windowState.mode = .planner
            }
            .keyboardShortcut("1", modifiers: .command)

            Button("") {
                windowState.mode = .analytics
            }
            .keyboardShortcut("2", modifiers: .command)
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .allowsHitTesting(false)
    }

    private func openModal(_ mode: TBPlannerModalMode) {
        inlineEdit = nil
        activeModal = mode
    }

    // MARK: - Top Toolbar

    private func toolbarView(analyticsSnapshot: TBAnalyticsSnapshot?) -> some View {
        ZStack {
            HStack(spacing: 10) {
                PlannerMiniTimerControlsView(
                    timer: timer,
                    ticker: timer.ticker,
                    planner: planner
                )
                Spacer(minLength: 8)
                if windowState.mode == .planner {
                    Button {
                        openModal(.create(defaultDate: selectedDate))
                    } label: {
                        Text("+ New")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .controlSize(.small)
                    .keyboardShortcut("n", modifiers: .command)
                }

                TBSegmentedPillPicker(
                    options: windowModeOptions,
                    selection: $windowState.mode,
                    fontSize: 11.5,
                    horizontalPadding: 10,
                    height: 25
                )
            }

            if let snapshot = analyticsSnapshot {
                // Truly centered time window switcher in Analytics mode
                HStack(spacing: 8) {
                    TBSegmentedPillPicker(
                        options: analyticsRangeOptions,
                        selection: $analyticsRange,
                        fontSize: 11.5,
                        horizontalPadding: 9,
                        height: 25
                    )

                    Text(snapshot.rangeDisplay)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .fixedSize()
                }
            } else {
                // Truly centered month navigation in Planner mode
                HStack(spacing: 6) {
                    Button {
                        let prev = TBDateUtil.shiftMonth(year: displayYear, month: displayMonth, delta: -1)
                        displayYear = prev.year
                        displayMonth = prev.month
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .keyboardShortcut("[", modifiers: .command)

                    Text(TBDateUtil.monthTitle(year: displayYear, month: displayMonth))
                        .font(.system(size: 14, weight: .semibold))
                        .monospacedDigit()
                        .lineLimit(1)
                        .frame(width: 134, alignment: .center)

                    Button {
                        let next = TBDateUtil.shiftMonth(year: displayYear, month: displayMonth, delta: 1)
                        displayYear = next.year
                        displayMonth = next.month
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .keyboardShortcut("]", modifiers: .command)

                    Button("Today") {
                        selectAndRevealDate(planner.todayDateStr)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .keyboardShortcut("t", modifiers: .command)
                    .padding(.leading, 4)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(Color(NSColor.controlBackgroundColor))
    }

    private func selectAndRevealDate(_ dateStr: String) {
        inlineEdit = nil
        selectedDate = dateStr
        let ym = TBDateUtil.yearMonth(of: dateStr)
        displayYear = ym.year
        displayMonth = ym.month
    }
}

private struct PlannerMiniTimerControlsView: View {
    @ObservedObject var timer: TBTimer
    @ObservedObject var ticker: TBTimerTicker
    @ObservedObject var planner: TBPlannerStore
    @State private var timerPillHovered: Bool = false

    @ViewBuilder
    private var activeTaskMenuItems: some View {
        let today = planner.todayDateStr
        let todayUndone = planner.tasksForDate(today).filter { !$0.isDone }
        let otherUndone = planner.otherActiveTasks(excludingDate: today)

        Button {
            planner.setActiveTask(id: nil)
        } label: {
            Text(planner.activeTaskId == nil ? "✓ Free Focus" : "Free Focus")
        }
        if !todayUndone.isEmpty {
            Divider()
            Section("Today") {
                ForEach(todayUndone) { task in
                    Button {
                        planner.setActiveTask(id: task.id)
                    } label: {
                        Text(planner.activeTaskId == task.id ? "✓ \(task.title)" : task.title)
                    }
                }
            }
        }
        if !otherUndone.isEmpty {
            Divider()
            Section("Other") {
                ForEach(otherUndone) { task in
                    Button {
                        planner.setActiveTask(id: task.id)
                    } label: {
                        Text(planner.activeTaskId == task.id ? "✓ \(task.title)" : task.title)
                    }
                }
            }
        }
    }

    var body: some View {
        let taskTitle = planner.activeTask?.title ?? "Free Focus"
        let dotColor: Color
        let labelText: String
        let helpText: String
        switch timer.currentState {
        case .work:
            dotColor = timer.isOvertime ? .orange : .red
            labelText = timerPillHovered ? "Start Break" : "\(ticker.timeLeftString) · \(taskTitle)"
            helpText = "Click to start break (right-click to switch task)"
        case .rest:
            dotColor = .green
            labelText = timerPillHovered ? "Start Focus" : "Break \(ticker.timeLeftString)"
            helpText = "Click to skip break and start focus (right-click to switch task)"
        case .idle:
            dotColor = planner.activeTask != nil ? .red : .secondary
            labelText = "Start Focus · \(taskTitle)"
            helpText = "Click to start focus (right-click to switch task)"
        }

        return HStack(spacing: 6) {
            Button {
                switch timer.currentState {
                case .idle:
                    timer.startStop()
                case .work:
                    timer.startRest()
                case .rest:
                    timer.skipRest()
                }
            } label: {
                HStack(spacing: 6) {
                    Circle()
                        .fill(dotColor)
                        .frame(width: 7, height: 7)
                    Text(labelText)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(.primary)
                        .monospacedDigit()
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    Capsule()
                        .fill(Color.primary.opacity(timerPillHovered ? 0.12 : 0.08))
                        .overlay(
                            Capsule()
                                .stroke(Color.primary.opacity(0.14), lineWidth: 1)
                        )
                )
                .frame(maxWidth: 225, alignment: .leading)
            }
            .buttonStyle(.plain)
            .onHover { timerPillHovered = $0 }
            .help(helpText)
            .contextMenu {
                activeTaskMenuItems
            }

            if timer.currentState != .idle {
                Button {
                    timer.stopToIdle()
                } label: {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 9.5))
                        .foregroundColor(.secondary)
                        .frame(width: 24, height: 24)
                        .background(
                            Circle()
                                .fill(Color.primary.opacity(0.08))
                                .overlay(
                                    Circle()
                                        .stroke(Color.primary.opacity(0.14), lineWidth: 1)
                                )
                        )
                }
                .buttonStyle(.plain)
                .help("Stop and return to idle")
            }

            Menu {
                activeTaskMenuItems
            } label: {
                Image(systemName: "checklist")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Switch active task")
        }
    }
}

// MARK: - Left Sidebar (Backlog grouped by Label + Upcoming)

private struct PlannerLeftSidebarView: View {
    let selectedDate: String
    @ObservedObject var planner: TBPlannerStore
    @Binding var inlineEdit: TBInlineEditTarget?
    let onJumpToDate: (String) -> Void
    let onOpenEditTask: (TBTask) -> Void

    @State private var topQuickAddOpen: Bool = false
    @State private var topQuickAddLabel: String = TBTask.defaultLabel
    @State private var topQuickAddClosedAt: TimeInterval = 0
    @State private var quickAddLabel: String? = nil
    @State private var groupQuickAddClosedAt: TimeInterval = 0
    @State private var renamingLabel: String? = nil
    @State private var isBacklogDropTargeted: Bool = false

    private var visibleLabels: [String] {
        planner.labelOrder.filter { label in
            !planner.backlogTasks(forLabel: label).isEmpty
                || quickAddLabel == label
                || renamingLabel == label
        }
    }

    var body: some View {
        let totalBacklogCount = planner.backlogTasks().count
        let activeLabels = visibleLabels
        let upcoming = planner.upcomingItems(horizonDays: 60)

        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 16) {
                // 1. Pending (Always-expanded non-empty label groups, Flush + Minimal)
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Text("Pending")
                            .font(.system(size: 12, weight: .semibold))
                        if totalBacklogCount > 0 {
                            Text("\(totalBacklogCount)")
                                .font(.system(size: 12))
                                .foregroundColor(.secondary)
                                .monospacedDigit()
                        }
                        Spacer()
                        Button {
                            toggleTopQuickAdd(activeLabels: activeLabels)
                        } label: {
                            Image(systemName: topQuickAddOpen ? "xmark" : "plus")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundColor(.secondary)
                                .frame(width: 20, height: 20)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help("Add Pending Task")
                    }
                    .padding(.horizontal, 4)

                    if topQuickAddOpen {
                        PendingTopQuickAddComposerView(
                            planner: planner,
                            selectedLabel: $topQuickAddLabel,
                            onDismiss: {
                                topQuickAddClosedAt = CACurrentMediaTime()
                                topQuickAddOpen = false
                            }
                        )
                        .padding(.horizontal, 2)
                    }

                    if activeLabels.isEmpty && !topQuickAddOpen {
                        Button {
                            openTopQuickAdd(activeLabels: activeLabels)
                        } label: {
                            VStack(spacing: 3) {
                                Text("No pending tasks")
                                    .font(.system(size: 11.5))
                                    .foregroundColor(.secondary)
                                Text("+ Add to any label")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundColor(.accentColor)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(
                                RoundedRectangle(cornerRadius: 6)
                                    .strokeBorder(
                                        Color.primary.opacity(0.12),
                                        style: StrokeStyle(lineWidth: 1, dash: [4, 3])
                                    )
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, 2)
                    } else if !activeLabels.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(activeLabels, id: \.self) { label in
                                BacklogLabelGroupView(
                                    label: label,
                                    selectedDate: selectedDate,
                                    isQuickAdding: quickAddLabel == label,
                                    isRenaming: renamingLabel == label,
                                    planner: planner,
                                    inlineEdit: $inlineEdit,
                                    isBacklogUnscheduleTargeted: $isBacklogDropTargeted,
                                    onToggleQuickAdd: {
                                        if quickAddLabel == label {
                                            groupQuickAddClosedAt = CACurrentMediaTime()
                                            quickAddLabel = nil
                                        } else if CACurrentMediaTime() - groupQuickAddClosedAt > 0.25 {
                                            inlineEdit = nil
                                            topQuickAddOpen = false
                                            quickAddLabel = label
                                        }
                                    },
                                    onStartQuickAdd: {
                                        inlineEdit = nil
                                        topQuickAddOpen = false
                                        quickAddLabel = label
                                    },
                                    onFinishQuickAdd: {
                                        if quickAddLabel == label {
                                            groupQuickAddClosedAt = CACurrentMediaTime()
                                            quickAddLabel = nil
                                        }
                                    },
                                    onStartRename: {
                                        inlineEdit = nil
                                        renamingLabel = label
                                    },
                                    onFinishRename: { newName in
                                        if let newName = newName,
                                           planner.renameLabel(from: label, to: newName) {
                                            if quickAddLabel == label {
                                                quickAddLabel = newName
                                            }
                                            if topQuickAddLabel == label {
                                                topQuickAddLabel = newName
                                            }
                                        }
                                        if renamingLabel == label {
                                            renamingLabel = nil
                                        }
                                    },
                                    onDeleteLabel: {
                                        if quickAddLabel == label {
                                            quickAddLabel = nil
                                        }
                                        if renamingLabel == label {
                                            renamingLabel = nil
                                        }
                                        if topQuickAddLabel == label {
                                            topQuickAddLabel = TBTask.defaultLabel
                                        }
                                        planner.deleteLabel(label)
                                    },
                                    onOpenEditTask: onOpenEditTask
                                )
                            }
                        }
                    }
                }
                .padding(6)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(isBacklogDropTargeted ? Color.accentColor.opacity(0.08) : Color.clear)
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .strokeBorder(
                                    isBacklogDropTargeted ? Color.accentColor : Color.clear,
                                    style: StrokeStyle(lineWidth: 1.5, dash: [4, 3])
                                )
                        )
                )
                .onDrop(of: [.plainText], delegate: BacklogUnscheduleDropDelegate(
                    planner: planner,
                    isTargeted: $isBacklogDropTargeted
                ))

                Divider()

                // 2. Upcoming
                VStack(alignment: .leading, spacing: 6) {
                    Text("Upcoming")
                        .font(.system(size: 12, weight: .semibold))

                    if upcoming.isEmpty {
                        Text("No upcoming items")
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                            .padding(.vertical, 4)
                    } else {
                        VStack(spacing: 2) {
                            ForEach(upcoming) { item in
                                UpcomingItemRowView(item: item) {
                                    let clamped = max(item.date, planner.todayDateStr)
                                    onJumpToDate(clamped)
                                }
                            }
                        }
                    }
                }
            }
            .padding(10)
        }
        .background(Color(NSColor.controlBackgroundColor).opacity(0.55))
    }

    private func toggleTopQuickAdd(activeLabels: [String]) {
        if topQuickAddOpen {
            topQuickAddClosedAt = CACurrentMediaTime()
            topQuickAddOpen = false
        } else if CACurrentMediaTime() - topQuickAddClosedAt > 0.25 {
            openTopQuickAdd(activeLabels: activeLabels)
        }
    }

    private func openTopQuickAdd(activeLabels: [String]) {
        inlineEdit = nil
        quickAddLabel = nil
        if !planner.labelOrder.contains(topQuickAddLabel) || planner.backlogTasks(forLabel: topQuickAddLabel).isEmpty {
            topQuickAddLabel = activeLabels.first ?? TBTask.defaultLabel
        }
        topQuickAddOpen = true
    }
}

private struct PendingTopQuickAddComposerView: View {
    @ObservedObject var planner: TBPlannerStore
    @Binding var selectedLabel: String
    let onDismiss: () -> Void

    @State private var taskText: String = ""
    @State private var isLabelListOpen: Bool = false
    @State private var isAddingNewLabel: Bool = false
    @State private var newLabelText: String = ""
    @State private var finished: Bool = false
    @FocusState private var taskFocused: Bool
    @FocusState private var newLabelFocused: Bool

    private var effectiveLabel: String {
        planner.labelOrder.contains(selectedLabel) ? selectedLabel : TBTask.defaultLabel
    }

    var body: some View {
        let currentLabel = effectiveLabel

        VStack(alignment: .leading, spacing: 6) {
            // Label Selector Pill
            Button {
                isLabelListOpen.toggle()
                if isLabelListOpen {
                    isAddingNewLabel = false
                }
            } label: {
                HStack(spacing: 6) {
                    Circle()
                        .fill(TBAnalyticsPalette.color(forLabel: currentLabel))
                        .frame(width: 7, height: 7)
                    Text(currentLabel)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 4)
                    Image(systemName: isLabelListOpen ? "chevron.up" : "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundColor(.secondary)
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 4)
                        .fill(Color(NSColor.controlBackgroundColor))
                        .overlay(
                            RoundedRectangle(cornerRadius: 4)
                                .stroke(Color.primary.opacity(0.12), lineWidth: 0.75)
                        )
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            // Expandable Dropdown of ALL Labels (including empty hidden ones) + New Label
            if isLabelListOpen {
                VStack(alignment: .leading, spacing: 1) {
                    ScrollView(.vertical, showsIndicators: true) {
                        VStack(alignment: .leading, spacing: 1) {
                            ForEach(planner.labelOrder, id: \.self) { lbl in
                                let count = planner.backlogTasks(forLabel: lbl).count
                                let isPicked = (lbl == currentLabel)
                                HStack(spacing: 4) {
                                    Button {
                                        selectedLabel = lbl
                                        isLabelListOpen = false
                                        isAddingNewLabel = false
                                        focusTaskInput()
                                    } label: {
                                        HStack(spacing: 6) {
                                            Circle()
                                                .fill(TBAnalyticsPalette.color(forLabel: lbl))
                                                .frame(width: 6.5, height: 6.5)
                                            Text(lbl)
                                                .font(.system(size: 11.5, weight: isPicked ? .semibold : .regular))
                                                .foregroundColor(.primary)
                                                .lineLimit(1)
                                                .truncationMode(.tail)
                                            Spacer(minLength: 4)
                                            Text(count > 0 ? "\(count)" : "empty")
                                                .font(.system(size: 10.5))
                                                .foregroundColor(.secondary)
                                                .monospacedDigit()
                                        }
                                        .padding(.vertical, 3.5)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)

                                    if count == 0 && lbl != TBTask.defaultLabel {
                                        Button {
                                            planner.deleteLabel(lbl)
                                            if selectedLabel == lbl {
                                                selectedLabel = planner.labelOrder.first ?? TBTask.defaultLabel
                                            }
                                        } label: {
                                            Image(systemName: "xmark")
                                                .font(.system(size: 8.5, weight: .semibold))
                                                .foregroundColor(.secondary)
                                                .frame(width: 16, height: 18)
                                                .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                        .help("Delete empty label")
                                    }
                                }
                                .padding(.horizontal, 6)
                                .background(
                                    RoundedRectangle(cornerRadius: 4)
                                        .fill(isPicked ? Color.primary.opacity(0.07) : Color.clear)
                                )
                            }
                        }
                    }
                    .frame(maxHeight: 148)

                    Divider()
                        .padding(.vertical, 2)

                    Button {
                        isLabelListOpen = false
                        isAddingNewLabel = true
                        newLabelText = ""
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) {
                            newLabelFocused = true
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "plus")
                                .font(.system(size: 9.5, weight: .semibold))
                            Text("New Label...")
                                .font(.system(size: 11.5, weight: .medium))
                            Spacer(minLength: 0)
                        }
                        .foregroundColor(.accentColor)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3.5)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .padding(3)
                .background(
                    RoundedRectangle(cornerRadius: 5)
                        .fill(Color(NSColor.controlBackgroundColor).opacity(0.75))
                        .overlay(
                            RoundedRectangle(cornerRadius: 5)
                                .stroke(Color.primary.opacity(0.10), lineWidth: 0.75)
                        )
                )
            }

            // Inline New Label Input
            if isAddingNewLabel {
                HStack(spacing: 5) {
                    TextField("New label name...", text: $newLabelText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11.5))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3.5)
                        .background(
                            RoundedRectangle(cornerRadius: 4)
                                .fill(Color(NSColor.controlBackgroundColor))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 4)
                                        .stroke(Color.primary.opacity(0.14), lineWidth: 0.75)
                                )
                        )
                        .focused($newLabelFocused)
                        .onSubmit {
                            confirmNewLabel()
                        }
                        .onExitCommand {
                            isAddingNewLabel = false
                            newLabelText = ""
                            focusTaskInput()
                        }

                    Button("Use") {
                        confirmNewLabel()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.mini)
                    .disabled(newLabelText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }

            // Task Title Input
            TextField("Add pending task...", text: $taskText)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 4)
                        .fill(Color(NSColor.controlBackgroundColor).opacity(0.55))
                        .overlay(
                            RoundedRectangle(cornerRadius: 4)
                                .stroke(Color.primary.opacity(0.12), lineWidth: 0.75)
                        )
                )
                .focused($taskFocused)
                .onSubmit {
                    let clean = taskText.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !clean.isEmpty {
                        if isAddingNewLabel {
                            let pendingLbl = newLabelText.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !pendingLbl.isEmpty, let added = planner.addCustomLabel(pendingLbl) {
                                selectedLabel = added
                            }
                            newLabelText = ""
                            isAddingNewLabel = false
                        }
                        planner.addTask(title: clean, scheduledDates: [], label: effectiveLabel)
                        taskText = ""
                        isLabelListOpen = false
                        focusTaskInput()
                    } else {
                        dismissOnce(commitPending: false)
                    }
                }
                .onExitCommand {
                    dismissOnce(commitPending: false)
                }
        }
        .padding(7)
        .background(
            ZStack {
                TBClickOutsideAnchor {
                    dismissOnce(commitPending: true)
                }
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color(NSColor.textBackgroundColor))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(Color.accentColor, lineWidth: 1)
                    )
            }
        )
        .onAppear {
            focusTaskInput()
        }
    }

    private func confirmNewLabel() {
        let clean = newLabelText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        if let added = planner.addCustomLabel(clean) {
            selectedLabel = added
        }
        newLabelText = ""
        isAddingNewLabel = false
        focusTaskInput()
    }

    private func focusTaskInput() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) {
            taskFocused = true
        }
    }

    private func dismissOnce(commitPending: Bool) {
        guard !finished else { return }
        finished = true
        if commitPending {
            let pendingLbl = newLabelText.trimmingCharacters(in: .whitespacesAndNewlines)
            if isAddingNewLabel && !pendingLbl.isEmpty, let added = planner.addCustomLabel(pendingLbl) {
                selectedLabel = added
            }
            let cleanTask = taskText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleanTask.isEmpty {
                planner.addTask(title: cleanTask, scheduledDates: [], label: effectiveLabel)
            }
        }
        taskText = ""
        newLabelText = ""
        onDismiss()
    }
}

private struct UpcomingItemRowView: View {
    let item: TBUpcomingItem
    let onTap: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 6) {
                Text(item.dateDisplay)
                    .font(.system(size: 11, weight: item.isDeadline ? .medium : .regular, design: .monospaced))
                    .foregroundColor(item.isDeadline ? .red : .accentColor)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .frame(minWidth: 54, alignment: .leading)
                Text(item.title)
                    .font(.system(size: 12))
                    .foregroundColor(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 5)
                    .fill(isHovering ? Color.primary.opacity(0.05) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
    }
}

private struct BacklogLabelGroupView: View {
    let label: String
    let selectedDate: String
    let isQuickAdding: Bool
    let isRenaming: Bool
    @ObservedObject var planner: TBPlannerStore
    @Binding var inlineEdit: TBInlineEditTarget?
    @Binding var isBacklogUnscheduleTargeted: Bool
    let onToggleQuickAdd: () -> Void
    let onStartQuickAdd: () -> Void
    let onFinishQuickAdd: () -> Void
    let onStartRename: () -> Void
    let onFinishRename: (String?) -> Void
    let onDeleteLabel: () -> Void
    let onOpenEditTask: (TBTask) -> Void

    @State private var headerHovering = false
    @State private var plusHovering = false
    @State private var reorderPos: TBReorderPosition = .none
    @State private var isTaskDropTargeted = false

    var body: some View {
        let groupTasks = planner.backlogTasks(forLabel: label)

        let headerRow = HStack(spacing: 6) {
            Circle()
                .fill(TBAnalyticsPalette.color(forLabel: label))
                .frame(width: 7, height: 7)

            if isRenaming {
                TBInlineRenameField(
                    initialText: label,
                    font: .system(size: 11.5, weight: .semibold),
                    onCommit: { newName in
                        onFinishRename(newName)
                    },
                    onCancel: {
                        onFinishRename(nil)
                    }
                )
            } else {
                Text(label)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                if !groupTasks.isEmpty {
                    Text("\(groupTasks.count)")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary.opacity(0.75))
                        .monospacedDigit()
                }

                Spacer(minLength: 4)

                Button {
                    onToggleQuickAdd()
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(plusHovering ? .primary : .secondary)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .opacity((headerHovering || isQuickAdding) ? 1 : 0)
                .onHover { plusHovering = $0 }
                .help("Add task to \(label)")
            }
        }
        .padding(.leading, 6)
        .padding(.trailing, isRenaming ? 6 : 2)
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
        .contentShape(Rectangle())
        .background(
            RoundedRectangle(cornerRadius: 5)
                .fill(
                    isTaskDropTargeted
                        ? Color.accentColor.opacity(0.14)
                        : (headerHovering ? Color.primary.opacity(0.05) : Color.clear)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 5)
                        .stroke(isTaskDropTargeted ? Color.accentColor : Color.clear, lineWidth: 1.5)
                )
        )
        .overlay(alignment: .top) {
            if reorderPos == .before {
                Rectangle().fill(Color.accentColor).frame(height: 2)
            }
        }
        .overlay(alignment: .bottom) {
            if reorderPos == .after {
                Rectangle().fill(Color.accentColor).frame(height: 2)
            }
        }
        .onHover { over in
            headerHovering = over
            if !over {
                plusHovering = false
            }
        }
        .contextMenu {
            Button("Add Task") {
                onStartQuickAdd()
            }
            if label != TBTask.defaultLabel {
                Divider()
                Button("Rename Label") {
                    onStartRename()
                }
                Button("Delete Label") {
                    onDeleteLabel()
                }
            }
        }
        .onDrop(of: [.plainText], delegate: LabelGroupHeaderDropDelegate(
            targetLabel: label,
            planner: planner,
            reorderPosition: $reorderPos,
            isTaskTargeted: $isTaskDropTargeted,
            isBacklogUnscheduleTargeted: $isBacklogUnscheduleTargeted
        ))

        VStack(alignment: .leading, spacing: 1) {
            if isRenaming {
                headerRow
            } else {
                headerRow
                    .onDrag {
                        TBDragHelper.itemProvider(for: TBDragPayload(kind: "reorder-label", id: label, sourceDate: nil))
                    }
            }

            // Always-expanded Flush task list (zero left tree indent, no circle checkboxes)
            VStack(alignment: .leading, spacing: 0) {
                if isQuickAdding {
                    BacklogLabelQuickAddField(
                        label: label,
                        planner: planner,
                        onDismiss: onFinishQuickAdd
                    )
                    .padding(.horizontal, 2)
                    .padding(.vertical, 3)
                }

                ForEach(groupTasks) { task in
                    BacklogTaskRowView(
                        task: task,
                        groupLabel: label,
                        selectedDate: selectedDate,
                        planner: planner,
                        inlineEdit: $inlineEdit,
                        isBacklogUnscheduleTargeted: $isBacklogUnscheduleTargeted,
                        onOpenEdit: { onOpenEditTask(task) }
                    )
                    if task.id != groupTasks.last?.id {
                        Divider()
                            .opacity(0.35)
                            .padding(.horizontal, 6)
                    }
                }
            }
        }
    }
}

private struct BacklogLabelQuickAddField: View {
    let label: String
    @ObservedObject var planner: TBPlannerStore
    let onDismiss: () -> Void

    @State private var text: String = ""
    @State private var suppressBlurCommit: Bool = false
    @State private var hasFocusedOnce: Bool = false
    @FocusState private var focused: Bool

    var body: some View {
        TextField("Add to \(label)...", text: $text)
            .textFieldStyle(.plain)
            .font(.system(size: 12))
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(
                ZStack {
                    TBClickOutsideAnchor {
                        commitAndDismiss()
                    }
                    RoundedRectangle(cornerRadius: 4)
                        .fill(Color(NSColor.textBackgroundColor))
                        .overlay(
                            RoundedRectangle(cornerRadius: 4)
                                .stroke(Color.accentColor, lineWidth: 1)
                        )
                }
            )
            .focused($focused)
            .onSubmit {
                suppressBlurCommit = true
                let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !clean.isEmpty {
                    if planner.labelOrder.contains(label) {
                        planner.addTask(title: clean, scheduledDates: [], label: label)
                    }
                    text = ""
                    DispatchQueue.main.async {
                        focused = true
                        suppressBlurCommit = false
                    }
                } else {
                    onDismiss()
                }
            }
            .onExitCommand {
                suppressBlurCommit = true
                text = ""
                onDismiss()
            }
            .onChange(of: focused) { isFocused in
                if isFocused {
                    hasFocusedOnce = true
                } else if hasFocusedOnce && !suppressBlurCommit {
                    commitAndDismiss()
                }
            }
            .onAppear {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) {
                    focused = true
                }
            }
    }

    private func commitAndDismiss() {
        guard !suppressBlurCommit else { return }
        suppressBlurCommit = true
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !clean.isEmpty && planner.labelOrder.contains(label) {
            planner.addTask(title: clean, scheduledDates: [], label: label)
        }
        text = ""
        onDismiss()
    }
}

private struct LabelGroupHeaderDropDelegate: DropDelegate {
    let targetLabel: String
    let planner: TBPlannerStore
    @Binding var reorderPosition: TBReorderPosition
    @Binding var isTaskTargeted: Bool
    @Binding var isBacklogUnscheduleTargeted: Bool

    private func isCompatible() -> Bool {
        guard let payload = TBDragHelper.activePayload else { return false }
        switch payload.kind {
        case "reorder-label":
            return payload.id != targetLabel
        case "backlog-task", "cal-task", "reorder-task":
            return true
        default:
            return false
        }
    }

    func validateDrop(info: DropInfo) -> Bool {
        isCompatible()
    }

    func dropEntered(info: DropInfo) {
        guard isCompatible() else {
            clearFeedback()
            return
        }
        updateFeedback(info)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        guard isCompatible() else {
            clearFeedback()
            return DropProposal(operation: .forbidden)
        }
        updateFeedback(info)
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) {
        clearFeedback()
    }

    func performDrop(info: DropInfo) -> Bool {
        let insertAfter = info.location.y > 12
        clearFeedback()
        guard isCompatible() else { return false }
        let providers = info.itemProviders(for: [.plainText])
        return TBDragHelper.loadPayload(from: providers) { payload in
            switch payload.kind {
            case "reorder-label":
                planner.reorderLabel(payload.id, relativeTo: targetLabel, insertAfter: insertAfter)
            case "backlog-task":
                planner.setTaskLabel(taskId: payload.id, label: targetLabel)
            case "cal-task", "reorder-task":
                if let src = payload.sourceDate {
                    planner.unscheduleTaskOccurrence(taskId: payload.id, from: src)
                }
            default:
                break
            }
        }
    }

    private func clearFeedback() {
        reorderPosition = .none
        isTaskTargeted = false
        isBacklogUnscheduleTargeted = false
    }

    private func updateFeedback(_ info: DropInfo) {
        switch TBDragHelper.currentDragKind {
        case "reorder-label":
            isTaskTargeted = false
            isBacklogUnscheduleTargeted = false
            reorderPosition = info.location.y > 12 ? .after : .before
        case "backlog-task":
            reorderPosition = .none
            isBacklogUnscheduleTargeted = false
            isTaskTargeted = true
        case "cal-task", "reorder-task":
            reorderPosition = .none
            isTaskTargeted = false
            isBacklogUnscheduleTargeted = true
        default:
            clearFeedback()
        }
    }
}

private struct BacklogTaskRowView: View {
    let task: TBTask
    let groupLabel: String
    let selectedDate: String
    @ObservedObject var planner: TBPlannerStore
    @Binding var inlineEdit: TBInlineEditTarget?
    @Binding var isBacklogUnscheduleTargeted: Bool
    let onOpenEdit: () -> Void

    @State private var isHovering = false
    @State private var dropPos: TBReorderPosition = .none
    @State private var rowHeight: CGFloat = 32
    @State private var lastRowTapTime: TimeInterval = 0

    private var editTarget: TBInlineEditTarget {
        TBInlineEditTarget(kind: .task, id: task.id, location: "backlog")
    }

    private var isEditing: Bool {
        inlineEdit == editTarget
    }

    private var isActive: Bool {
        planner.activeTaskId == task.id && !task.isDone
    }

    private func handleRowAreaTap() {
        guard !isEditing else { return }
        let now = CACurrentMediaTime()
        if now - lastRowTapTime <= NSEvent.doubleClickInterval {
            lastRowTapTime = 0
            onOpenEdit()
        } else {
            lastRowTapTime = now
        }
    }

    var body: some View {
        let target = editTarget
        let rowContent = VStack(alignment: .leading, spacing: 2) {
            if isEditing {
                TBInlineRenameField(
                    initialText: task.title,
                    onCommit: { newTitle in
                        planner.renameTask(id: task.id, title: newTitle)
                        if inlineEdit == target {
                            inlineEdit = nil
                        }
                    },
                    onCancel: {
                        if inlineEdit == target {
                            inlineEdit = nil
                        }
                    },
                    onQuickDoubleClick: onOpenEdit
                )
            } else {
                HStack(alignment: .top, spacing: 4) {
                    Text(task.title)
                        .font(.system(size: 12))
                        .foregroundColor(.primary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            lastRowTapTime = 0
                            inlineEdit = target
                        }
                    if isActive {
                        Circle()
                            .fill(Color.red)
                            .frame(width: 6, height: 6)
                            .padding(.top, 5)
                    }
                }
            }
            if !isEditing, let dl = task.deadline {
                Text("Due \(TBDateUtil.shortDisplay(dl))")
                    .font(.system(size: 11))
                    .foregroundColor(.red)
                    .monospacedDigit()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 6)
        .padding(.vertical, 5.5)
        .contentShape(Rectangle())
        .onTapGesture {
            handleRowAreaTap()
        }
        .background(
            GeometryReader { geo in
                RoundedRectangle(cornerRadius: 5)
                    .fill(isHovering ? Color.primary.opacity(0.05) : Color.clear)
                    .onAppear { rowHeight = max(24, geo.size.height) }
                    .onChange(of: geo.size.height) { h in rowHeight = max(24, h) }
            }
        )
        .overlay(alignment: .topTrailing) {
            if !isEditing && isHovering {
                Button("···") {
                    onOpenEdit()
                }
                .buttonStyle(.plain)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundColor(.secondary)
                .padding(.horizontal, 4)
                .padding(.vertical, 2)
                .background(
                    RoundedRectangle(cornerRadius: 4)
                        .fill(Color(NSColor.controlBackgroundColor))
                        .overlay(
                            RoundedRectangle(cornerRadius: 4)
                                .stroke(Color.primary.opacity(0.12), lineWidth: 0.75)
                        )
                )
                .padding(.top, 3)
                .padding(.trailing, 3)
                .help("Edit Task")
            }
        }
        .overlay(alignment: .top) {
            if dropPos == .before {
                Rectangle().fill(Color.accentColor).frame(height: 2)
            }
        }
        .overlay(alignment: .bottom) {
            if dropPos == .after {
                Rectangle().fill(Color.accentColor).frame(height: 2)
            }
        }
        .onHover { over in
            isHovering = over
        }
        .contextMenu {
            Button("Schedule for Today") {
                planner.scheduleTaskToDate(taskId: task.id, dateStr: planner.todayDateStr)
            }
            if selectedDate != planner.todayDateStr {
                Button("Schedule for \(TBDateUtil.shortDisplay(selectedDate))") {
                    planner.scheduleTaskToDate(taskId: task.id, dateStr: selectedDate)
                }
            }
            Button("Focus") {
                planner.setActiveTask(id: task.id)
            }
            Menu("Label") {
                ForEach(planner.labelOrder, id: \.self) { lbl in
                    Button {
                        planner.setTaskLabel(taskId: task.id, label: lbl)
                    } label: {
                        Text(lbl == task.label ? "✓ \(lbl)" : lbl)
                    }
                }
            }
            Button("Edit...") {
                onOpenEdit()
            }
            Button("Rename") {
                inlineEdit = target
            }
            if let link = task.link, !link.isEmpty {
                Button(TBLinkHelper.openableURL(for: link) != nil ? "Open Link" : "Copy Link") {
                    TBLinkHelper.openOrCopy(link)
                }
            }
            Divider()
            Button("Delete") {
                planner.deleteTask(id: task.id)
            }
        }
        .onDrop(of: [.plainText], delegate: BacklogTaskRowDropDelegate(
            targetTaskId: task.id,
            groupLabel: groupLabel,
            rowHeight: rowHeight,
            planner: planner,
            dropPosition: $dropPos,
            isBacklogUnscheduleTargeted: $isBacklogUnscheduleTargeted
        ))

        if isEditing {
            rowContent
        } else {
            rowContent
                .onDrag {
                    TBDragHelper.itemProvider(for: TBDragPayload(kind: "backlog-task", id: task.id, sourceDate: nil))
                }
        }
    }
}

private struct BacklogTaskRowDropDelegate: DropDelegate {
    let targetTaskId: String
    let groupLabel: String
    let rowHeight: CGFloat
    let planner: TBPlannerStore
    @Binding var dropPosition: TBReorderPosition
    @Binding var isBacklogUnscheduleTargeted: Bool

    private func isCompatible() -> Bool {
        guard let payload = TBDragHelper.activePayload else { return false }
        switch payload.kind {
        case "backlog-task":
            return payload.id != targetTaskId
        case "cal-task", "reorder-task":
            return true
        default:
            return false
        }
    }

    func validateDrop(info: DropInfo) -> Bool {
        isCompatible()
    }

    func dropEntered(info: DropInfo) {
        guard isCompatible() else {
            dropPosition = .none
            isBacklogUnscheduleTargeted = false
            return
        }
        updatePosition(info)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        guard isCompatible() else {
            dropPosition = .none
            isBacklogUnscheduleTargeted = false
            return DropProposal(operation: .forbidden)
        }
        updatePosition(info)
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) {
        dropPosition = .none
        isBacklogUnscheduleTargeted = false
    }

    func performDrop(info: DropInfo) -> Bool {
        let insertAfter = info.location.y > (rowHeight * 0.5)
        dropPosition = .none
        isBacklogUnscheduleTargeted = false
        guard isCompatible() else { return false }
        let providers = info.itemProviders(for: [.plainText])
        return TBDragHelper.loadPayload(from: providers) { payload in
            if payload.kind == "backlog-task" {
                planner.reorderBacklogTask(
                    moving: payload.id,
                    toLabel: groupLabel,
                    relativeTo: targetTaskId,
                    insertAfter: insertAfter
                )
            } else if (payload.kind == "cal-task" || payload.kind == "reorder-task"), let src = payload.sourceDate {
                planner.unscheduleTaskOccurrence(taskId: payload.id, from: src)
            }
        }
    }

    private func updatePosition(_ info: DropInfo) {
        if TBDragHelper.currentDragKind == "backlog-task" {
            isBacklogUnscheduleTargeted = false
            dropPosition = info.location.y > (rowHeight * 0.5) ? .after : .before
        } else {
            dropPosition = .none
            isBacklogUnscheduleTargeted = true
        }
    }
}

private struct BacklogUnscheduleDropDelegate: DropDelegate {
    let planner: TBPlannerStore
    @Binding var isTargeted: Bool

    private func isCompatible() -> Bool {
        guard let kind = TBDragHelper.currentDragKind else { return false }
        return kind == "cal-task" || kind == "reorder-task"
    }

    func validateDrop(info: DropInfo) -> Bool {
        isCompatible()
    }

    func dropEntered(info: DropInfo) {
        isTargeted = isCompatible()
    }

    func dropExited(info: DropInfo) {
        isTargeted = false
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        guard isCompatible() else {
            isTargeted = false
            return DropProposal(operation: .forbidden)
        }
        isTargeted = true
        return DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        isTargeted = false
        guard isCompatible() else { return false }
        let providers = info.itemProviders(for: [.plainText])
        return TBDragHelper.loadPayload(from: providers) { payload in
            guard (payload.kind == "cal-task" || payload.kind == "reorder-task"),
                  let src = payload.sourceDate else { return }
            planner.unscheduleTaskOccurrence(taskId: payload.id, from: src)
        }
    }
}

// MARK: - Center Monthly Calendar Grid

private struct PlannerCalendarGridView: View {
    let year: Int
    let month: Int
    let selectedDate: String
    let isModalOpen: Bool
    let timer: TBTimer
    @ObservedObject var planner: TBPlannerStore
    @ObservedObject var log: TBLogger
    let onSelectDate: (String) -> Void
    let onOpenCreateForDate: (String) -> Void
    let onOpenEditTask: (TBTask, String) -> Void
    let onOpenEditEvent: (TBEventAnchor, String) -> Void
    let onMovedToDate: (String) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var hoveredLinkedTaskId: String? = nil
    @State private var hoveredMultiDayEventId: String? = nil
    private let weekdaysEn = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]

    private var gridLineColor: Color {
        colorScheme == .dark ? Color.white.opacity(0.14) : Color.primary.opacity(0.10)
    }

    private var linkedHighlightDates: Set<String> {
        guard let tid = hoveredLinkedTaskId, let task = planner.task(byId: tid) else { return [] }
        var dates = Set(task.scheduledDates)
        if let dl = task.deadline {
            dates.insert(dl)
        }
        guard dates.count > 1 else { return [] }
        return dates
    }

    private var hoveredEventRange: (start: String, end: String)? {
        guard let eid = hoveredMultiDayEventId,
              let ev = planner.event(byId: eid),
              ev.startDate != ev.endDate else { return nil }
        return (ev.startDate, ev.endDate)
    }

    var body: some View {
        let cells = TBDateUtil.monthGridDays(year: year, month: month)
        let weekCount = cells.count / 7
        let linkedDates = linkedHighlightDates
        let evRange = hoveredEventRange

        VStack(spacing: 0) {
            // Weekday Header
            HStack(spacing: 0) {
                ForEach(0..<7, id: \.self) { idx in
                    Text(weekdaysEn[idx])
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor((idx == 0 || idx == 6) ? .secondary : .primary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                }
            }
            .background(Color(NSColor.controlBackgroundColor).opacity(0.65))
            Rectangle().fill(gridLineColor).frame(height: 1)

            // Equal-height week rows filling the available height
            VStack(spacing: 0) {
                ForEach(0..<weekCount, id: \.self) { row in
                    HStack(spacing: 0) {
                        ForEach(0..<7, id: \.self) { col in
                            let cell = cells[row * 7 + col]
                            let isLinked = linkedDates.contains(cell.dateStr)
                            let cellLinkedTaskId: String? = isLinked ? hoveredLinkedTaskId : nil
                            let cellLinkedEventId: String? = (evRange != nil && cell.dateStr >= evRange!.start && cell.dateStr <= evRange!.end)
                                ? hoveredMultiDayEventId
                                : nil
                            PlannerCalendarDayCellView(
                                cell: cell,
                                isToday: cell.dateStr == planner.todayDateStr,
                                isSelected: cell.dateStr == selectedDate,
                                isLinkedDay: isLinked,
                                isModalOpen: isModalOpen,
                                linkedHoveredTaskId: cellLinkedTaskId,
                                linkedHoveredEventId: cellLinkedEventId,
                                timer: timer,
                                planner: planner,
                                log: log,
                                onHoverMultiDayTask: { taskId, over in
                                    if over {
                                        hoveredLinkedTaskId = taskId
                                    } else if hoveredLinkedTaskId == taskId {
                                        hoveredLinkedTaskId = nil
                                    }
                                },
                                onHoverMultiDayEvent: { eventId, over in
                                    if over {
                                        hoveredMultiDayEventId = eventId
                                    } else if hoveredMultiDayEventId == eventId {
                                        hoveredMultiDayEventId = nil
                                    }
                                },
                                onSelectDate: { onSelectDate(cell.dateStr) },
                                onCreateTodo: { onOpenCreateForDate(cell.dateStr) },
                                onOpenEditTask: { task in onOpenEditTask(task, cell.dateStr) },
                                onOpenEditEvent: { ev in onOpenEditEvent(ev, cell.dateStr) },
                                onMovedHere: { onMovedToDate(cell.dateStr) }
                            )
                            if col < 6 {
                                Rectangle().fill(gridLineColor).frame(width: 1)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    if row < weekCount - 1 {
                        Rectangle().fill(gridLineColor).frame(height: 1)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onHover { over in
            if !over {
                hoveredLinkedTaskId = nil
                hoveredMultiDayEventId = nil
            }
        }
        .onChange(of: year) { _ in
            hoveredLinkedTaskId = nil
            hoveredMultiDayEventId = nil
        }
        .onChange(of: month) { _ in
            hoveredLinkedTaskId = nil
            hoveredMultiDayEventId = nil
        }
        .onChange(of: isModalOpen) { open in
            if open {
                hoveredLinkedTaskId = nil
                hoveredMultiDayEventId = nil
            }
        }
    }
}

private let tbActiveTaskAmber = Color(red: 0.90, green: 0.56, blue: 0.08)

private func tbTaskSpansMultipleDays(_ task: TBTask) -> Bool {
    if task.scheduledDates.count > 1 { return true }
    if let dl = task.deadline {
        if task.scheduledDates.isEmpty { return false }
        return task.scheduledDates[0] != dl
    }
    return false
}

private struct PlannerCalendarDayCellView: View {
    let cell: TBMonthCell
    let isToday: Bool
    let isSelected: Bool
    let isLinkedDay: Bool
    let isModalOpen: Bool
    let linkedHoveredTaskId: String?
    let linkedHoveredEventId: String?
    let timer: TBTimer
    @ObservedObject var planner: TBPlannerStore
    @ObservedObject var log: TBLogger
    let onHoverMultiDayTask: (String, Bool) -> Void
    let onHoverMultiDayEvent: (String, Bool) -> Void
    let onSelectDate: () -> Void
    let onCreateTodo: () -> Void
    let onOpenEditTask: (TBTask) -> Void
    let onOpenEditEvent: (TBEventAnchor) -> Void
    let onMovedHere: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false
    @State private var isDropTargeted = false
    @State private var isAddButtonHovered = false

    private var showFloatingAdd: Bool {
        isHovered && !isDropTargeted && !isModalOpen
    }

    var body: some View {
        let dayTasks = planner.tasksForDate(cell.dateStr)
        let activeTasks = dayTasks.filter { !$0.isDone }
        let doneTasks = dayTasks.filter { $0.isDone }

        // Deduplicate same-day scheduled+deadline tasks in the view (keep standalone deadlines separate)
        let scheduledTaskIds = Set(dayTasks.map(\.id))
        let standaloneDeadlines = planner.deadlinesForDate(cell.dateStr).filter { !scheduledTaskIds.contains($0.id) }
        let activeDeadlines = standaloneDeadlines.filter { !$0.isDone }
        let doneDeadlines = standaloneDeadlines.filter { $0.isDone }

        let dayEvents = planner.eventsForDate(cell.dateStr)
        let dayStats = log.validWorkStats(for: cell.dateStr)

        VStack(alignment: .leading, spacing: 3) {
            // Fixed 24pt header height so today's red circle never shifts items down
            HStack(spacing: 1) {
                Text("\(cell.dayNum)")
                    .font(.system(size: 12, weight: isToday ? .semibold : .medium))
                    .monospacedDigit()
                    .foregroundColor(isToday ? .white : (cell.inCurrentMonth ? .primary : .secondary.opacity(0.6)))
                    .frame(width: 22, height: 22)
                    .background(
                        Circle()
                            .fill(isToday ? Color.red : Color.clear)
                    )
                Spacer(minLength: 1)
                if dayStats.seconds > 0 {
                    Text(log.compactDuration(seconds: dayStats.seconds))
                        .font(.system(size: 10))
                        .monospacedDigit()
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)
                        .allowsTightening(true)
                        .opacity(showFloatingAdd ? 0 : 1)
                        .animation(.easeOut(duration: 0.12), value: showFloatingAdd)
                }
            }
            .frame(height: 24)

            GeometryReader { geo in
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 3) {
                        // 1. Standalone Active Deadlines
                        ForEach(activeDeadlines) { task in
                            PlannerCalendarDeadlineChip(
                                task: task,
                                dateStr: cell.dateStr,
                                isDone: false,
                                isExternallyHighlighted: linkedHoveredTaskId == task.id,
                                timer: timer,
                                planner: planner,
                                onHoverMultiDay: onHoverMultiDayTask,
                                onOpenEdit: { onOpenEditTask(task) }
                            )
                        }

                        // 2. Event Anchors (individual rounded chip per day)
                        ForEach(dayEvents) { event in
                            PlannerCalendarEventChip(
                                event: event,
                                dateStr: cell.dateStr,
                                isExternallyHighlighted: linkedHoveredEventId == event.id,
                                planner: planner,
                                onHoverMultiDay: onHoverMultiDayEvent,
                                onOpenEdit: { onOpenEditEvent(event) }
                            )
                        }

                        // 3. Active Tasks (if also due today, carries compact red Due accent)
                        ForEach(activeTasks) { task in
                            PlannerCalendarTaskChip(
                                task: task,
                                dateStr: cell.dateStr,
                                isDone: false,
                                isDueToday: task.deadline == cell.dateStr,
                                isExternallyHighlighted: linkedHoveredTaskId == task.id,
                                timer: timer,
                                planner: planner,
                                onHoverMultiDay: onHoverMultiDayTask,
                                onOpenEdit: { onOpenEditTask(task) }
                            )
                        }

                        // 4. Completed Tasks & Completed Deadlines at tail (Option B: soft green, no strikethrough)
                        ForEach(doneTasks) { task in
                            PlannerCalendarTaskChip(
                                task: task,
                                dateStr: cell.dateStr,
                                isDone: true,
                                isDueToday: task.deadline == cell.dateStr,
                                isExternallyHighlighted: linkedHoveredTaskId == task.id,
                                timer: timer,
                                planner: planner,
                                onHoverMultiDay: onHoverMultiDayTask,
                                onOpenEdit: { onOpenEditTask(task) }
                            )
                        }
                        ForEach(doneDeadlines) { task in
                            PlannerCalendarDeadlineChip(
                                task: task,
                                dateStr: cell.dateStr,
                                isDone: true,
                                isExternallyHighlighted: linkedHoveredTaskId == task.id,
                                timer: timer,
                                planner: planner,
                                onHoverMultiDay: onHoverMultiDayTask,
                                onOpenEdit: { onOpenEditTask(task) }
                            )
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: geo.size.height, alignment: .topLeading)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        onSelectDate()
                    }
                }
            }
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(cellBackground)
        .overlay(
            Rectangle()
                .strokeBorder(
                    isDropTargeted ? Color.accentColor : (isSelected ? Color.accentColor.opacity(0.85) : Color.clear),
                    lineWidth: isDropTargeted ? 2 : (isSelected ? 1.5 : 0)
                )
        )
        .contentShape(Rectangle())
        .onTapGesture {
            onSelectDate()
        }
        .overlay(alignment: .topTrailing) {
            if showFloatingAdd {
                Button {
                    isAddButtonHovered = false
                    onCreateTodo()
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(isAddButtonHovered ? .white : .primary)
                        .frame(width: 20, height: 20)
                        .background(
                            Circle()
                                .fill(
                                    isAddButtonHovered
                                        ? Color.red
                                        : (colorScheme == .dark
                                            ? Color(NSColor.controlBackgroundColor)
                                            : Color(NSColor.windowBackgroundColor))
                                )
                        )
                        .overlay(
                            Circle()
                                .stroke(
                                    isAddButtonHovered
                                        ? Color.red
                                        : Color.primary.opacity(colorScheme == .dark ? 0.22 : 0.14),
                                    lineWidth: 1
                                )
                        )
                        .shadow(
                            color: Color.black.opacity(colorScheme == .dark ? 0.35 : 0.14),
                            radius: 2.5,
                            x: 0,
                            y: 1
                        )
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .onHover { isAddButtonHovered = $0 }
                .help("New To-Do for \(TBDateUtil.shortDisplay(cell.dateStr))")
                .accessibilityLabel("New To-Do for \(TBDateUtil.shortDisplay(cell.dateStr))")
                .padding(.top, 7)
                .padding(.trailing, 5)
                .transition(.opacity.combined(with: .scale(scale: 0.85)))
            }
        }
        .animation(.easeOut(duration: 0.12), value: showFloatingAdd)
        .animation(.easeOut(duration: 0.10), value: isAddButtonHovered)
        .onHover { over in
            isHovered = over
            if !over {
                isAddButtonHovered = false
            }
        }
        .onChange(of: isModalOpen) { open in
            if open {
                isHovered = false
                isAddButtonHovered = false
            }
        }
        .onDrop(of: [.plainText], delegate: CalendarCellDropDelegate(
            targetDate: cell.dateStr,
            planner: planner,
            isTargeted: $isDropTargeted,
            onMoved: onMovedHere
        ))
    }

    private var cellBackground: Color {
        if isDropTargeted {
            return Color.accentColor.opacity(0.09)
        }
        if isLinkedDay {
            return Color.yellow.opacity(colorScheme == .dark ? 0.11 : 0.18)
        }
        if !cell.inCurrentMonth {
            return colorScheme == .dark
                ? Color.primary.opacity(0.04)
                : Color(NSColor.controlBackgroundColor).opacity(0.45)
        }
        return Color(NSColor.textBackgroundColor)
    }
}

private struct PlannerCalendarTaskChip: View {
    let task: TBTask
    let dateStr: String
    let isDone: Bool
    let isDueToday: Bool
    let isExternallyHighlighted: Bool
    let timer: TBTimer
    let planner: TBPlannerStore
    let onHoverMultiDay: (String, Bool) -> Void
    let onOpenEdit: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isChipHovered = false

    var body: some View {
        let isHighlighted = isChipHovered || isExternallyHighlighted
        let isMultiDay = tbTaskSpansMultipleDays(task)
        let border: Color = {
            if isDone {
                return Color.green.opacity(isHighlighted ? 0.78 : 0.45)
            }
            if isDueToday {
                return Color.red.opacity(isHighlighted ? 0.82 : 0.52)
            }
            return tbActiveTaskAmber.opacity(colorScheme == .dark ? (isHighlighted ? 0.85 : 0.58) : (isHighlighted ? 0.85 : 0.52))
        }()

        return HStack(spacing: 3) {
            Button {
                planner.toggleTaskDone(id: task.id, timerIsIdle: timer.currentState == .idle)
            } label: {
                Image(systemName: isDone ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 11, weight: isDone ? .semibold : .medium))
                    .foregroundColor(isDone ? .green : (isDueToday ? .red : tbActiveTaskAmber))
                    .frame(width: 14, height: 14)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            HStack(spacing: 3) {
                if !isDone && isDueToday {
                    Text("Due")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(.red)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                Text(task.title)
                    .font(.system(size: 11.5, weight: (!isDone && isDueToday) ? .medium : .regular))
                    .foregroundColor(isDone ? .primary.opacity(0.84) : .primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                onOpenEdit()
            }
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 3)
        .background(
            RoundedRectangle(cornerRadius: 4)
                .strokeBorder(border, lineWidth: isHighlighted ? 1.5 : 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: 4))
        .onHover { over in
            isChipHovered = over
            if isMultiDay {
                onHoverMultiDay(task.id, over)
            }
        }
        .contextMenu {
            Button(task.isDone ? "Mark Undone" : "Mark Done") {
                planner.toggleTaskDone(id: task.id, timerIsIdle: timer.currentState == .idle)
            }
            if !task.isDone {
                Button("Focus") {
                    planner.setActiveTask(id: task.id)
                }
            }
            Button("Edit...") {
                onOpenEdit()
            }
            if let link = task.link, !link.isEmpty {
                Button(TBLinkHelper.openableURL(for: link) != nil ? "Open Link" : "Copy Link") {
                    TBLinkHelper.openOrCopy(link)
                }
            }
            Button("Remove from Day") {
                planner.unscheduleTaskOccurrence(taskId: task.id, from: dateStr)
            }
            Divider()
            Button("Delete") {
                planner.deleteTask(id: task.id)
            }
        }
        .onDrag {
            isChipHovered = false
            if isMultiDay {
                onHoverMultiDay(task.id, false)
            }
            return TBDragHelper.itemProvider(for: TBDragPayload(kind: "cal-task", id: task.id, sourceDate: dateStr))
        }
    }
}

private struct PlannerCalendarDeadlineChip: View {
    let task: TBTask
    let dateStr: String
    let isDone: Bool
    let isExternallyHighlighted: Bool
    let timer: TBTimer
    let planner: TBPlannerStore
    let onHoverMultiDay: (String, Bool) -> Void
    let onOpenEdit: () -> Void

    @State private var isChipHovered = false

    var body: some View {
        let isHighlighted = isChipHovered || isExternallyHighlighted
        let isMultiDay = tbTaskSpansMultipleDays(task)
        let border: Color = isDone
            ? Color.green.opacity(isHighlighted ? 0.78 : 0.45)
            : Color.red.opacity(isHighlighted ? 0.82 : 0.52)

        return HStack(spacing: 3) {
            Button {
                planner.toggleTaskDone(id: task.id, timerIsIdle: timer.currentState == .idle)
            } label: {
                Image(systemName: isDone ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 11, weight: isDone ? .semibold : .medium))
                    .foregroundColor(isDone ? .green : .red)
                    .frame(width: 14, height: 14)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            HStack(spacing: 3) {
                if !isDone {
                    Text("Due")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(.red)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                Text(task.title)
                    .font(.system(size: 11.5, weight: isDone ? .regular : .medium))
                    .foregroundColor(isDone ? .primary.opacity(0.84) : .primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                onOpenEdit()
            }
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 3)
        .background(
            RoundedRectangle(cornerRadius: 4)
                .strokeBorder(border, lineWidth: isHighlighted ? 1.5 : 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: 4))
        .onHover { over in
            isChipHovered = over
            if isMultiDay {
                onHoverMultiDay(task.id, over)
            }
        }
        .contextMenu {
            Button(task.isDone ? "Mark Undone" : "Mark Done") {
                planner.toggleTaskDone(id: task.id, timerIsIdle: timer.currentState == .idle)
            }
            Button("Edit...") {
                onOpenEdit()
            }
            if let link = task.link, !link.isEmpty {
                Button(TBLinkHelper.openableURL(for: link) != nil ? "Open Link" : "Copy Link") {
                    TBLinkHelper.openOrCopy(link)
                }
            }
            Divider()
            Button("Delete") {
                planner.deleteTask(id: task.id)
            }
        }
        .onDrag {
            isChipHovered = false
            if isMultiDay {
                onHoverMultiDay(task.id, false)
            }
            return TBDragHelper.itemProvider(for: TBDragPayload(kind: "cal-deadline", id: task.id, sourceDate: dateStr))
        }
    }
}

private struct PlannerCalendarEventChip: View {
    let event: TBEventAnchor
    let dateStr: String
    let isExternallyHighlighted: Bool
    let planner: TBPlannerStore
    let onHoverMultiDay: (String, Bool) -> Void
    let onOpenEdit: () -> Void

    @State private var isChipHovered = false

    var body: some View {
        let isHighlighted = isChipHovered || isExternallyHighlighted
        let isMultiDay = event.startDate != event.endDate

        return HStack(spacing: 4) {
            Text(event.title)
                .font(.system(size: 11.5))
                .foregroundColor(.primary)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 3)
        .background(
            RoundedRectangle(cornerRadius: 4)
                .strokeBorder(
                    Color.accentColor.opacity(isHighlighted ? 0.78 : 0.42),
                    lineWidth: isHighlighted ? 1.5 : 1
                )
        )
        .contentShape(RoundedRectangle(cornerRadius: 4))
        .onTapGesture {
            onOpenEdit()
        }
        .onHover { over in
            isChipHovered = over
            if isMultiDay {
                onHoverMultiDay(event.id, over)
            }
        }
        .contextMenu {
            Button("Edit...") {
                onOpenEdit()
            }
            Divider()
            Button("Delete") {
                planner.deleteEvent(id: event.id)
            }
        }
        .onDrag {
            isChipHovered = false
            if isMultiDay {
                onHoverMultiDay(event.id, false)
            }
            return TBDragHelper.itemProvider(for: TBDragPayload(kind: "cal-event", id: event.id, sourceDate: dateStr))
        }
    }
}

private struct CalendarCellDropDelegate: DropDelegate {
    let targetDate: String
    let planner: TBPlannerStore
    @Binding var isTargeted: Bool
    let onMoved: () -> Void

    private static let allowedKinds: Set<String> = [
        "backlog-task", "cal-task", "reorder-task", "cal-deadline", "cal-event"
    ]

    private func isCompatible() -> Bool {
        guard let kind = TBDragHelper.currentDragKind else { return false }
        return Self.allowedKinds.contains(kind)
    }

    func validateDrop(info: DropInfo) -> Bool {
        isCompatible()
    }

    func dropEntered(info: DropInfo) {
        isTargeted = isCompatible()
    }

    func dropExited(info: DropInfo) {
        isTargeted = false
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        guard isCompatible() else {
            isTargeted = false
            return DropProposal(operation: .forbidden)
        }
        isTargeted = true
        return DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        isTargeted = false
        guard isCompatible() else { return false }
        let providers = info.itemProviders(for: [.plainText])
        return TBDragHelper.loadPayload(from: providers) { payload in
            switch payload.kind {
            case "backlog-task":
                planner.scheduleTaskToDate(taskId: payload.id, dateStr: targetDate)
                onMoved()
            case "cal-task", "reorder-task":
                if let src = payload.sourceDate {
                    planner.moveTaskOccurrence(taskId: payload.id, from: src, to: targetDate)
                    onMoved()
                }
            case "cal-deadline":
                planner.moveTaskDeadline(taskId: payload.id, to: targetDate)
                onMoved()
            case "cal-event":
                planner.moveEvent(id: payload.id, from: payload.sourceDate, to: targetDate)
                onMoved()
            default:
                break
            }
        }
    }
}

// MARK: - Right Inspector (Schedule + Focus Log)

private struct PlannerInspectorDayHeaderView: View {
    let dateStr: String
    let isToday: Bool
    let stats: (seconds: Int, count: Int, overtimeSeconds: Int, abortedCount: Int)
    @ObservedObject var timer: TBTimer
    @ObservedObject var ticker: TBTimerTicker
    @ObservedObject var log: TBLogger

    var body: some View {
        let liveSeconds = stats.seconds + ((isToday && timer.currentState == .work) ? ticker.currentElapsedSeconds : 0)

        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(TBDateUtil.fullDisplay(dateStr))
                        .font(.system(size: 14, weight: .semibold))
                    if isToday {
                        Text("Today")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(.red)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(RoundedRectangle(cornerRadius: 4).fill(Color.red.opacity(0.12)))
                    }
                }
                Text("Focus \(log.formattedDuration(seconds: liveSeconds)) (\(stats.count)\(stats.abortedCount > 0 ? " · \(stats.abortedCount) aborted" : ""))")
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                    .monospacedDigit()
            }
            Spacer(minLength: 0)
        }
        .padding(14)
    }
}

private struct PlannerRightInspectorView: View {
    let dateStr: String
    let timer: TBTimer
    @ObservedObject var planner: TBPlannerStore
    @ObservedObject var log: TBLogger
    @Binding var inlineEdit: TBInlineEditTarget?
    let onOpenEditTask: (TBTask) -> Void
    let onOpenEditEvent: (TBEventAnchor) -> Void

    private var isToday: Bool {
        dateStr == planner.todayDateStr
    }

    var body: some View {
        let dayTasks = planner.tasksForDate(dateStr)
        let scheduledIds = Set(dayTasks.map(\.id))
        let standaloneDeadlines = planner.deadlinesForDate(dateStr).filter { !scheduledIds.contains($0.id) }
        let dayEvents = planner.eventsForDate(dateStr)
        let daySessions = log.workSessions(for: dateStr)
        let stats = log.validWorkStats(for: dateStr)
        let breakdown = log.taskBreakdown(for: dateStr, tasks: planner.tasks)
        let yesterdayLeft = isToday ? planner.yesterdayUnfinished() : []
        let otherActiveForMenu = daySessions.isEmpty ? [] : planner.otherActiveTasks(excludingDate: dateStr)
        let completedOtherForMenu = daySessions.isEmpty ? [] : planner.tasks.filter { $0.isDone && !scheduledIds.contains($0.id) }

        VStack(alignment: .leading, spacing: 0) {
            // Day Header
            PlannerInspectorDayHeaderView(
                dateStr: dateStr,
                isToday: isToday,
                stats: stats,
                timer: timer,
                ticker: timer.ticker,
                log: log
            )

            Divider()

            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 16) {
                    // Slim 1-line yesterday unfinished prompt
                    if let firstYesterday = yesterdayLeft.first {
                        let yesterdayPrefix = yesterdayLeft.count > 1 ? "Yesterday (\(yesterdayLeft.count)): " : "Yesterday: "
                        let yesterdayStr = TBDateUtil.addingDays(planner.todayDateStr, -1)
                        HStack(spacing: 6) {
                            Text("\(yesterdayPrefix)\(firstYesterday.title)")
                                .font(.system(size: 11.5))
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Spacer(minLength: 4)
                            Button("Today") {
                                planner.scheduleTaskToDate(taskId: firstYesterday.id, dateStr: planner.todayDateStr)
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundColor(.primary)

                            Button("Pending") {
                                planner.unscheduleTaskOccurrence(taskId: firstYesterday.id, from: yesterdayStr)
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 11.5))
                            .foregroundColor(.secondary)

                            Button("×") {
                                planner.dismissYesterdayBanner()
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 6)
                                .fill(Color(NSColor.controlBackgroundColor))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6)
                                        .stroke(Color.primary.opacity(0.08), lineWidth: 1)
                                )
                        )
                    }

                    // Section 1: Schedule
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Schedule")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(.secondary)

                        if dayTasks.isEmpty && standaloneDeadlines.isEmpty && dayEvents.isEmpty {
                            Text("Nothing scheduled")
                                .font(.system(size: 12))
                                .foregroundColor(.secondary)
                                .padding(.vertical, 4)
                        } else {
                            VStack(spacing: 0) {
                                ForEach(standaloneDeadlines) { task in
                                    InspectorDeadlineStrip(
                                        task: task,
                                        timer: timer,
                                        planner: planner,
                                        inlineEdit: $inlineEdit,
                                        onOpenEdit: { onOpenEditTask(task) }
                                    )
                                    if task.id != standaloneDeadlines.last?.id || !dayEvents.isEmpty || !dayTasks.isEmpty {
                                        Divider().opacity(0.42)
                                    }
                                }
                                ForEach(dayEvents) { ev in
                                    InspectorEventStrip(
                                        event: ev,
                                        planner: planner,
                                        inlineEdit: $inlineEdit,
                                        onOpenEdit: { onOpenEditEvent(ev) }
                                    )
                                    if ev.id != dayEvents.last?.id || !dayTasks.isEmpty {
                                        Divider().opacity(0.42)
                                    }
                                }
                                ForEach(dayTasks) { task in
                                    InspectorTaskRowView(
                                        task: task,
                                        dateStr: dateStr,
                                        timer: timer,
                                        planner: planner,
                                        log: log,
                                        inlineEdit: $inlineEdit,
                                        onOpenEdit: { onOpenEditTask(task) }
                                    )
                                    if task.id != dayTasks.last?.id {
                                        Divider().opacity(0.42)
                                    }
                                }
                            }
                        }
                    }

                    Divider()

                    // Section 2: Focus Log
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Focus Log")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(.secondary)

                        if breakdown.isEmpty {
                            Text("No sessions yet")
                                .font(.system(size: 12))
                                .foregroundColor(.secondary)
                        } else {
                            VStack(spacing: 8) {
                                ForEach(breakdown) { row in
                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack {
                                            Text(row.title)
                                                .font(.system(size: 12))
                                                .lineLimit(1)
                                            Spacer()
                                            Text(log.formattedDuration(seconds: row.seconds))
                                                .font(.system(size: 12))
                                                .foregroundColor(.secondary)
                                                .monospacedDigit()
                                        }
                                        GeometryReader { geo in
                                            ZStack(alignment: .leading) {
                                                Capsule()
                                                    .fill(Color.primary.opacity(0.09))
                                                Capsule()
                                                    .fill(row.isUnassigned ? Color.secondary.opacity(0.6) : Color.red)
                                                    .frame(width: max(4, geo.size.width * CGFloat(row.fraction)))
                                            }
                                        }
                                        .frame(height: 4)
                                    }
                                }
                            }
                        }

                        if !daySessions.isEmpty {
                            VStack(spacing: 0) {
                                ForEach(daySessions) { session in
                                    InspectorSessionRowView(
                                        session: session,
                                        dayTasks: dayTasks,
                                        otherActive: otherActiveForMenu,
                                        completedOther: completedOtherForMenu,
                                        planner: planner,
                                        log: log
                                    )
                                    if session.id != daySessions.last?.id {
                                        Divider().opacity(0.4)
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(14)
            }
        }
        .background(Color(NSColor.textBackgroundColor))
    }
}

private struct InspectorDeadlineStrip: View {
    let task: TBTask
    let timer: TBTimer
    @ObservedObject var planner: TBPlannerStore
    @Binding var inlineEdit: TBInlineEditTarget?
    let onOpenEdit: () -> Void

    @State private var isHovering = false
    @State private var lastRowTapTime: TimeInterval = 0

    private var editTarget: TBInlineEditTarget {
        TBInlineEditTarget(kind: .task, id: task.id, location: "inspector-dl")
    }

    private var isEditing: Bool {
        inlineEdit == editTarget
    }

    private func handleRowAreaTap() {
        guard !isEditing else { return }
        let now = CACurrentMediaTime()
        if now - lastRowTapTime <= NSEvent.doubleClickInterval {
            lastRowTapTime = 0
            onOpenEdit()
        } else {
            lastRowTapTime = now
        }
    }

    var body: some View {
        let target = editTarget

        HStack(spacing: 6) {
            Text(task.isDone ? "✓" : "Due")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(task.isDone ? .green : .red)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)

            if isEditing {
                TBInlineRenameField(
                    initialText: task.title,
                    onCommit: { newTitle in
                        planner.renameTask(id: task.id, title: newTitle)
                        if inlineEdit == target {
                            inlineEdit = nil
                        }
                    },
                    onCancel: {
                        if inlineEdit == target {
                            inlineEdit = nil
                        }
                    },
                    onQuickDoubleClick: onOpenEdit
                )
            } else {
                Text(task.title)
                    .font(.system(size: 12, weight: task.isDone ? .regular : .medium))
                    .foregroundColor(task.isDone ? .primary.opacity(0.84) : .primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        lastRowTapTime = 0
                        inlineEdit = target
                    }
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 2)
        .padding(.vertical, 7)
        .contentShape(Rectangle())
        .onTapGesture {
            handleRowAreaTap()
        }
        .overlay(alignment: .trailing) {
            if isHovering && !isEditing {
                Button("···") { onOpenEdit() }
                    .buttonStyle(.plain)
                    .font(.system(size: 11))
                    .foregroundColor(task.isDone ? .secondary : .red)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(
                        RoundedRectangle(cornerRadius: 4)
                            .fill(Color(NSColor.textBackgroundColor))
                            .overlay(
                                RoundedRectangle(cornerRadius: 4)
                                    .stroke(Color.primary.opacity(0.12), lineWidth: 0.75)
                            )
                    )
                    .padding(.trailing, 2)
            }
        }
        .onHover { isHovering = $0 }
        .contextMenu {
            Button(task.isDone ? "Mark Undone" : "Mark Done") {
                planner.toggleTaskDone(id: task.id, timerIsIdle: timer.currentState == .idle)
            }
            Button("Edit...") {
                onOpenEdit()
            }
            Button("Rename") {
                inlineEdit = target
            }
            if let link = task.link, !link.isEmpty {
                Button(TBLinkHelper.openableURL(for: link) != nil ? "Open Link" : "Copy Link") {
                    TBLinkHelper.openOrCopy(link)
                }
            }
            Divider()
            Button("Delete") {
                planner.deleteTask(id: task.id)
            }
        }
    }
}

private struct InspectorEventStrip: View {
    let event: TBEventAnchor
    @ObservedObject var planner: TBPlannerStore
    @Binding var inlineEdit: TBInlineEditTarget?
    let onOpenEdit: () -> Void

    @State private var isHovering = false
    @State private var lastRowTapTime: TimeInterval = 0

    private var editTarget: TBInlineEditTarget {
        TBInlineEditTarget(kind: .event, id: event.id, location: "inspector-ev")
    }

    private var isEditing: Bool {
        inlineEdit == editTarget
    }

    private func handleRowAreaTap() {
        guard !isEditing else { return }
        let now = CACurrentMediaTime()
        if now - lastRowTapTime <= NSEvent.doubleClickInterval {
            lastRowTapTime = 0
            onOpenEdit()
        } else {
            lastRowTapTime = now
        }
    }

    var body: some View {
        let target = editTarget
        HStack(spacing: 8) {
            Capsule()
                .fill(Color.accentColor)
                .frame(width: 2.5, height: 13)

            if isEditing {
                TBInlineRenameField(
                    initialText: event.title,
                    onCommit: { newTitle in
                        planner.renameEvent(id: event.id, title: newTitle)
                        if inlineEdit == target {
                            inlineEdit = nil
                        }
                    },
                    onCancel: {
                        if inlineEdit == target {
                            inlineEdit = nil
                        }
                    },
                    onQuickDoubleClick: onOpenEdit
                )
            } else {
                Text(event.title)
                    .font(.system(size: 12))
                    .foregroundColor(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        lastRowTapTime = 0
                        inlineEdit = target
                    }
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 2)
        .padding(.vertical, 7)
        .contentShape(Rectangle())
        .onTapGesture {
            handleRowAreaTap()
        }
        .overlay(alignment: .trailing) {
            if isHovering && !isEditing {
                Button("···") { onOpenEdit() }
                    .buttonStyle(.plain)
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(
                        RoundedRectangle(cornerRadius: 4)
                            .fill(Color(NSColor.textBackgroundColor))
                            .overlay(
                                RoundedRectangle(cornerRadius: 4)
                                    .stroke(Color.primary.opacity(0.12), lineWidth: 0.75)
                            )
                    )
                    .padding(.trailing, 2)
            }
        }
        .onHover { isHovering = $0 }
        .contextMenu {
            Button("Edit...") {
                onOpenEdit()
            }
            Button("Rename") {
                inlineEdit = target
            }
            Divider()
            Button("Delete") {
                planner.deleteEvent(id: event.id)
            }
        }
    }
}

private struct InspectorTaskRowView: View {
    let task: TBTask
    let dateStr: String
    let timer: TBTimer
    @ObservedObject var planner: TBPlannerStore
    @ObservedObject var log: TBLogger
    @Binding var inlineEdit: TBInlineEditTarget?
    let onOpenEdit: () -> Void

    @State private var isHovering = false
    @State private var dropPos: TBReorderPosition = .none
    @State private var rowHeight: CGFloat = 36
    @State private var lastRowTapTime: TimeInterval = 0

    private var editTarget: TBInlineEditTarget {
        TBInlineEditTarget(kind: .task, id: task.id, location: "inspector")
    }

    private var isEditing: Bool {
        inlineEdit == editTarget
    }

    private var isActive: Bool {
        planner.activeTaskId == task.id && !task.isDone
    }

    private func handleRowAreaTap() {
        guard !isEditing else { return }
        let now = CACurrentMediaTime()
        if now - lastRowTapTime <= NSEvent.doubleClickInterval {
            lastRowTapTime = 0
            onOpenEdit()
        } else {
            lastRowTapTime = now
        }
    }

    var body: some View {
        let target = editTarget
        let dayStats = log.taskFocusStats(taskId: task.id, on: dateStr)
        let totalStats = log.taskFocusStats(taskId: task.id)
        let isMultiDay = task.scheduledDates.count > 1
        let isDueToday = (task.deadline == dateStr)

        let rowContent = HStack(alignment: .top, spacing: 8) {
            Button {
                planner.toggleTaskDone(id: task.id, timerIsIdle: timer.currentState == .idle)
            } label: {
                Image(systemName: task.isDone ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 14))
                    .foregroundColor(task.isDone ? .green : (isDueToday ? .red : tbActiveTaskAmber))
            }
            .buttonStyle(.plain)
            .padding(.top, 1)

            VStack(alignment: .leading, spacing: 4) {
                if isEditing {
                    TBInlineRenameField(
                        initialText: task.title,
                        onCommit: { newTitle in
                            planner.renameTask(id: task.id, title: newTitle)
                            if inlineEdit == target {
                                inlineEdit = nil
                            }
                        },
                        onCancel: {
                            if inlineEdit == target {
                                inlineEdit = nil
                            }
                        },
                        onQuickDoubleClick: onOpenEdit
                    )
                } else {
                    HStack(spacing: 5) {
                        Text(task.title)
                            .font(.system(size: 12.5, weight: task.isDone ? .regular : .medium))
                            .foregroundColor(task.isDone ? .primary.opacity(0.82) : .primary)
                            .fixedSize(horizontal: false, vertical: true)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                lastRowTapTime = 0
                                inlineEdit = target
                            }
                        if isActive {
                            Circle()
                                .fill(Color.red)
                                .frame(width: 6, height: 6)
                        }
                    }
                }

                let hasMeta = (dayStats.seconds > 0 || (isMultiDay && totalStats.seconds > dayStats.seconds) || task.deadline != nil || task.label != TBTask.defaultLabel)
                if !isEditing && hasMeta {
                    TBFlowLayout(horizontalSpacing: 6, verticalSpacing: 4) {
                        if task.label != TBTask.defaultLabel {
                            Text(task.label)
                                .font(.system(size: 10.5))
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(RoundedRectangle(cornerRadius: 3).fill(Color.primary.opacity(0.06)))
                        }
                        if dayStats.seconds > 0 {
                            Text(log.formattedDuration(seconds: dayStats.seconds))
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        if isMultiDay && totalStats.seconds > dayStats.seconds {
                            Text("Total \(log.formattedDuration(seconds: totalStats.seconds))")
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        if let dl = task.deadline {
                            Text("Due \(TBDateUtil.shortDisplay(dl))")
                                .foregroundColor(task.isDone ? .green : .red)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                    .font(.system(size: 11))
                    .monospacedDigit()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 2)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .onTapGesture {
            handleRowAreaTap()
        }
        .background(
            GeometryReader { geo in
                Color.clear
                    .onAppear { rowHeight = max(28, geo.size.height) }
                    .onChange(of: geo.size.height) { h in rowHeight = max(28, h) }
            }
        )
        .overlay(alignment: .topTrailing) {
            if !isEditing && isHovering {
                HStack(spacing: 3) {
                    if !isActive && !task.isDone {
                        Button("Focus") {
                            planner.setActiveTask(id: task.id)
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 11))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(0.08)))
                    }
                    Button("···") {
                        onOpenEdit()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 3)
                    .padding(.vertical, 2)
                }
                .padding(.horizontal, 3)
                .padding(.vertical, 2)
                .background(
                    RoundedRectangle(cornerRadius: 5)
                        .fill(Color(NSColor.textBackgroundColor))
                        .overlay(
                            RoundedRectangle(cornerRadius: 5)
                                .stroke(Color.primary.opacity(0.12), lineWidth: 0.75)
                        )
                )
                .padding(.top, 4)
                .padding(.trailing, 4)
            }
        }
        .overlay(alignment: .top) {
            if dropPos == .before {
                Rectangle().fill(Color.accentColor).frame(height: 2)
            }
        }
        .overlay(alignment: .bottom) {
            if dropPos == .after {
                Rectangle().fill(Color.accentColor).frame(height: 2)
            }
        }
        .onHover { isHovering = $0 }
        .contextMenu {
            if !task.isDone && !isActive {
                Button("Focus") {
                    planner.setActiveTask(id: task.id)
                }
            }
            Button(task.isDone ? "Mark Undone" : "Mark Done") {
                planner.toggleTaskDone(id: task.id, timerIsIdle: timer.currentState == .idle)
            }
            Button("Edit...") {
                onOpenEdit()
            }
            Button("Rename") {
                inlineEdit = target
            }
            if let link = task.link, !link.isEmpty {
                Button(TBLinkHelper.openableURL(for: link) != nil ? "Open Link" : "Copy Link") {
                    TBLinkHelper.openOrCopy(link)
                }
            }
            Button("Remove from Day") {
                planner.unscheduleTaskOccurrence(taskId: task.id, from: dateStr)
            }
            Divider()
            Button("Delete") {
                planner.deleteTask(id: task.id)
            }
        }

        if !task.isDone && !isEditing {
            rowContent
                .onDrag {
                    TBDragHelper.itemProvider(for: TBDragPayload(kind: "reorder-task", id: task.id, sourceDate: dateStr))
                }
                .onDrop(of: [.plainText], delegate: TBTaskReorderDropDelegate(
                    targetTaskId: task.id,
                    dateStr: dateStr,
                    rowHeight: rowHeight,
                    planner: planner,
                    dropPosition: $dropPos
                ))
        } else {
            rowContent
        }
    }
}

private struct InspectorSessionRowView: View {
    let session: TBSessionRecord
    let dayTasks: [TBTask]
    let otherActive: [TBTask]
    let completedOther: [TBTask]
    @ObservedObject var planner: TBPlannerStore
    @ObservedObject var log: TBLogger

    private var currentTaskLabel: String {
        if let tid = session.taskId {
            return planner.task(byId: tid)?.title ?? session.taskTitle ?? "Deleted Task"
        }
        return "Unassigned"
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(log.sessionTimeRangeDisplay(session))
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundColor(.secondary)
                .fixedSize()

            Text(log.compactDuration(seconds: session.actualSeconds))
                .font(.system(size: 11.5, weight: .medium))
                .monospacedDigit()
                .lineLimit(1)
                .frame(minWidth: 42, alignment: .trailing)
                .fixedSize(horizontal: true, vertical: false)

            if session.isAbortedWork {
                Text("Aborted")
                    .font(.system(size: 11.5))
                    .foregroundColor(.secondary)
                Spacer(minLength: 0)
            } else {
                Menu {
                    Button {
                        log.updateSessionTask(sessionId: session.id, taskId: nil, taskTitle: nil, taskLabel: nil)
                    } label: {
                        Text(session.taskId == nil ? "✓ Unassigned" : "Unassigned")
                    }
                    if !dayTasks.isEmpty {
                        Divider()
                        Section("This Day") {
                            ForEach(dayTasks) { task in
                                Button {
                                    log.updateSessionTask(sessionId: session.id, taskId: task.id, taskTitle: task.title, taskLabel: task.label)
                                } label: {
                                    Text(session.taskId == task.id ? "✓ \(task.title)" : task.title)
                                }
                            }
                        }
                    }
                    if !otherActive.isEmpty {
                        Divider()
                        Section("Other Active") {
                            ForEach(otherActive) { task in
                                Button {
                                    log.updateSessionTask(sessionId: session.id, taskId: task.id, taskTitle: task.title, taskLabel: task.label)
                                } label: {
                                    Text(session.taskId == task.id ? "✓ \(task.title)" : task.title)
                                }
                            }
                        }
                    }
                    if !completedOther.isEmpty {
                        Divider()
                        Menu("Completed") {
                            ForEach(completedOther) { task in
                                Button {
                                    log.updateSessionTask(sessionId: session.id, taskId: task.id, taskTitle: task.title, taskLabel: task.label)
                                } label: {
                                    Text(session.taskId == task.id ? "✓ \(task.title)" : task.title)
                                }
                            }
                        }
                    }
                } label: {
                    Text(currentTaskLabel)
                        .font(.system(size: 11.5))
                        .foregroundColor(session.taskId == nil ? .secondary : .primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .menuStyle(.borderlessButton)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.vertical, 6)
        .opacity(session.isAbortedWork ? 0.55 : 1.0)
    }
}
