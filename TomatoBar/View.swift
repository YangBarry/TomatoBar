import KeyboardShortcuts
import LaunchAtLogin
import SwiftUI
import UniformTypeIdentifiers

extension KeyboardShortcuts.Name {
    static let startStopTimer = Self("startStopTimer")
    static let openPlanner = Self("openPlanner")
}

private struct VolumeSlider: View {
    @Binding var volume: Double
    var maxVolume: Double = 1.5

    var body: some View {
        Slider(value: $volume, in: 0...maxVolume)
            .gesture(TapGesture(count: 2).onEnded({
                volume = 0.7
            }))
    }
}

private struct TodayPopoverView: View {
    @EnvironmentObject var timer: TBTimer
    @ObservedObject var planner: TBPlannerStore
    @ObservedObject var log = logger

    @State private var quickAddText: String = ""
    @State private var editingTaskId: String? = nil

    var body: some View {
        let today = planner.todayDateStr
        let todayTasks = planner.tasksForDate(today)
        let yesterdayLeft = planner.yesterdayUnfinished()

        VStack(alignment: .leading, spacing: 6) {
            if let firstYesterday = yesterdayLeft.first {
                let yesterdayPrefix = yesterdayLeft.count > 1 ? "Yesterday (\(yesterdayLeft.count)): " : "Yesterday: "
                let yesterdayStr = TBDateUtil.addingDays(today, -1)
                HStack(spacing: 5) {
                    Text("\(yesterdayPrefix)\(firstYesterday.title)")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 2)
                    Button("Today") {
                        planner.scheduleTaskToDate(taskId: firstYesterday.id, dateStr: today)
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .medium))

                    Button("Pending") {
                        planner.unscheduleTaskOccurrence(taskId: firstYesterday.id, from: yesterdayStr)
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)

                    Button("×") {
                        planner.dismissYesterdayBanner()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 5)
                        .fill(Color.primary.opacity(0.05))
                )
            }

            if todayTasks.isEmpty {
                Spacer()
                Text("No tasks for today")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                Spacer()
            } else {
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(spacing: 2) {
                        ForEach(todayTasks) { task in
                            TodayPopoverTaskRow(
                                task: task,
                                todayStr: today,
                                timer: timer,
                                planner: planner,
                                log: log,
                                editingTaskId: $editingTaskId
                            )
                        }
                    }
                }
            }

            Divider()

            TextField("+ Add task for today...", text: $quickAddText)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 5)
                        .fill(Color(NSColor.textBackgroundColor))
                        .overlay(
                            RoundedRectangle(cornerRadius: 5)
                                .stroke(Color.primary.opacity(0.12), lineWidth: 1)
                        )
                )
                .onSubmit {
                    let clean = quickAddText.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !clean.isEmpty {
                        planner.addTask(title: clean, scheduledDates: [today])
                        quickAddText = ""
                    }
                }
        }
        .padding(4)
    }
}

private struct TodayPopoverTaskRow: View {
    let task: TBTask
    let todayStr: String
    @ObservedObject var timer: TBTimer
    @ObservedObject var planner: TBPlannerStore
    @ObservedObject var log: TBLogger
    @Binding var editingTaskId: String?

    @State private var isHovering = false
    @State private var dropPos: TBReorderPosition = .none
    @State private var rowHeight: CGFloat = 28

    private var isEditing: Bool {
        editingTaskId == task.id
    }

    private var isActive: Bool {
        planner.activeTaskId == task.id && !task.isDone
    }

    var body: some View {
        let stats = log.taskFocusStats(taskId: task.id, on: todayStr)
        let rowBg: Color = {
            if task.isDone {
                return Color.green.opacity(0.09) // Option B: soft green completed state
            }
            if isActive {
                return Color.red.opacity(0.09)
            }
            return isHovering ? Color.primary.opacity(0.05) : Color.clear
        }()

        let rowContent = HStack(spacing: 6) {
            Button {
                planner.toggleTaskDone(id: task.id, timerIsIdle: timer.currentState == .idle)
            } label: {
                Image(systemName: task.isDone ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 13))
                    .foregroundColor(task.isDone ? .green : .secondary)
            }
            .buttonStyle(.plain)

            if isEditing {
                TBInlineRenameField(
                    initialText: task.title,
                    font: .system(size: 12),
                    onCommit: { newTitle in
                        planner.renameTask(id: task.id, title: newTitle)
                        if editingTaskId == task.id {
                            editingTaskId = nil
                        }
                    },
                    onCancel: {
                        if editingTaskId == task.id {
                            editingTaskId = nil
                        }
                    }
                )
            } else {
                Text(task.title)
                    .font(.system(size: 12, weight: task.isDone ? .regular : .medium))
                    .foregroundColor(task.isDone ? .primary.opacity(0.82) : .primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if !task.isDone {
                            planner.setActiveTask(id: task.id)
                        }
                    }

                HStack(spacing: 5) {
                    if let dl = task.deadline {
                        Text(TBDateUtil.shortDisplay(dl))
                            .font(.system(size: 11))
                            .foregroundColor(task.isDone ? .green : .red)
                            .monospacedDigit()
                    }
                    if stats.seconds > 0 {
                        Text(log.formattedDuration(seconds: stats.seconds))
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                            .monospacedDigit()
                    }
                    if isActive {
                        Circle()
                            .fill(Color.red)
                            .frame(width: 6, height: 6)
                    }
                }
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
        .background(
            GeometryReader { geo in
                RoundedRectangle(cornerRadius: 5)
                    .fill(rowBg)
                    .onAppear { rowHeight = max(24, geo.size.height) }
                    .onChange(of: geo.size.height) { h in rowHeight = max(24, h) }
            }
        )
        .overlay(alignment: .trailing) {
            if isHovering && !isEditing {
                Button {
                    editingTaskId = task.id
                } label: {
                    Image(systemName: "pencil")
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 3)
                        .background(
                            RoundedRectangle(cornerRadius: 4)
                                .fill(Color(NSColor.controlBackgroundColor))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 4)
                                        .stroke(Color.primary.opacity(0.12), lineWidth: 0.75)
                                )
                        )
                }
                .buttonStyle(.plain)
                .padding(.trailing, 4)
                .help("Rename")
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
            Button("Rename") {
                editingTaskId = task.id
            }
            if let link = task.link, !link.isEmpty {
                Button(TBLinkHelper.openableURL(for: link) != nil ? "Open Link" : "Copy Link") {
                    TBLinkHelper.openOrCopy(link)
                }
            }
            Button("Move to Pending") {
                planner.unscheduleTaskOccurrence(taskId: task.id, from: todayStr)
            }
            Divider()
            Button("Delete") {
                planner.deleteTask(id: task.id)
            }
        }

        if !task.isDone && !isEditing {
            rowContent
                .onDrag {
                    TBDragHelper.itemProvider(for: TBDragPayload(kind: "reorder-task", id: task.id, sourceDate: todayStr))
                }
                .onDrop(of: [.plainText], delegate: TBTaskReorderDropDelegate(
                    targetTaskId: task.id,
                    dateStr: todayStr,
                    rowHeight: rowHeight,
                    planner: planner,
                    dropPosition: $dropPos
                ))
        } else {
            rowContent
        }
    }
}

private struct CalendarPopoverView: View {
    @ObservedObject var planner: TBPlannerStore

    @State private var displayYear: Int
    @State private var displayMonth: Int
    @State private var lastTodayDate: String

    private let weekdayLabels = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 0), count: 7)

    init(planner: TBPlannerStore) {
        self.planner = planner
        let today = planner.todayDateStr
        let ym = TBDateUtil.yearMonth(of: today)
        _displayYear = State(initialValue: ym.year)
        _displayMonth = State(initialValue: ym.month)
        _lastTodayDate = State(initialValue: today)
    }

    var body: some View {
        let cells = TBDateUtil.monthGridDays(year: displayYear, month: displayMonth)
        let todayStr = planner.todayDateStr

        VStack(spacing: 4) {
            // Centered header matching Planner toolbar: < Month Year >  Today
            HStack(spacing: 5) {
                Button {
                    let prev = TBDateUtil.shiftMonth(year: displayYear, month: displayMonth, delta: -1)
                    displayYear = prev.year
                    displayMonth = prev.month
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 10, weight: .semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)

                Text(TBDateUtil.monthTitle(year: displayYear, month: displayMonth))
                    .font(.system(size: 13, weight: .semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .frame(width: 116, alignment: .center)

                Button {
                    let next = TBDateUtil.shiftMonth(year: displayYear, month: displayMonth, delta: 1)
                    displayYear = next.year
                    displayMonth = next.month
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)

                Button("Today") {
                    let ym = TBDateUtil.yearMonth(of: todayStr)
                    displayYear = ym.year
                    displayMonth = ym.month
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .padding(.leading, 4)
            }
            .frame(maxWidth: .infinity, alignment: .center)
            .frame(height: 22)

            // Weekday headers
            LazyVGrid(columns: columns, spacing: 0) {
                ForEach(0..<7, id: \.self) { idx in
                    Text(weekdayLabels[idx])
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor((idx == 0 || idx == 6) ? .secondary : .primary)
                        .frame(maxWidth: .infinity, minHeight: 16, maxHeight: 16)
                }
            }

            // Pure month date grid (fixed 24pt cell height; fits 6-week 42-cell months with zero clipping)
            LazyVGrid(columns: columns, spacing: 2) {
                ForEach(cells) { cell in
                    let isToday = cell.dateStr == todayStr
                    Text("\(cell.dayNum)")
                        .font(.system(size: 12, weight: isToday ? .semibold : .regular))
                        .monospacedDigit()
                        .foregroundColor(
                            isToday ? .white : (cell.inCurrentMonth ? .primary : .secondary.opacity(0.38))
                        )
                        .frame(width: 24, height: 24)
                        .background(
                            Circle()
                                .fill(isToday ? Color.red : Color.clear)
                        )
                        .frame(maxWidth: .infinity, minHeight: 24, maxHeight: 24)
                }
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 2)
        .onChange(of: planner.todayDateStr) { newToday in
            let prevYM = TBDateUtil.yearMonth(of: lastTodayDate)
            if displayYear == prevYM.year && displayMonth == prevYM.month {
                let newYM = TBDateUtil.yearMonth(of: newToday)
                displayYear = newYM.year
                displayMonth = newYM.month
            }
            lastTodayDate = newToday
        }
    }
}

private struct IntervalsView: View {
    @EnvironmentObject var timer: TBTimer
    @EnvironmentObject var player: TBPlayer
    private let minStr = NSLocalizedString("IntervalsView.min", value: "%d min", comment: "min")

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Stepper(value: $timer.workIntervalLength, in: 1 ... 120) {
                HStack {
                    Text(NSLocalizedString("IntervalsView.workIntervalLength.label",
                                           value: "Work interval:",
                                           comment: "Work interval label"))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(String.localizedStringWithFormat(minStr, timer.workIntervalLength))
                        .monospacedDigit()
                }
            }
            Stepper(value: $timer.shortRestIntervalLength, in: 1 ... 60) {
                HStack {
                    Text(NSLocalizedString("IntervalsView.shortRestIntervalLength.label",
                                           value: "Short rest:",
                                           comment: "Short rest interval label"))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(String.localizedStringWithFormat(minStr, timer.shortRestIntervalLength))
                        .monospacedDigit()
                }
            }
            Stepper(value: $timer.longRestIntervalLength, in: 1 ... 60) {
                HStack {
                    Text(NSLocalizedString("IntervalsView.longRestIntervalLength.label",
                                           value: "Long rest:",
                                           comment: "Long rest interval label"))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(String.localizedStringWithFormat(minStr, timer.longRestIntervalLength))
                        .monospacedDigit()
                }
            }
            .help(NSLocalizedString("IntervalsView.longRestIntervalLength.help",
                                    value: "Duration of the lengthy break, taken after finishing work interval set",
                                    comment: "Long rest interval hint"))
            Stepper(value: $timer.workIntervalsInSet, in: 1 ... 10) {
                HStack {
                    Text(NSLocalizedString("IntervalsView.workIntervalsInSet.label",
                                           value: "Intervals per set:",
                                           comment: "Work intervals in a set label"))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text("\(timer.workIntervalsInSet)")
                        .monospacedDigit()
                }
            }
            .help(NSLocalizedString("IntervalsView.workIntervalsInSet.help",
                                    value: "Number of working intervals in the set, after which a lengthy break taken",
                                    comment: "Work intervals in set hint"))

            Divider().padding(.vertical, 2)

            HStack {
                Text("Audio:")
                Picker("", selection: $player.audioModeRaw) {
                    Text("Brown Noise").tag(BackgroundAudioMode.brownNoise.rawValue)
                    Text("Lofi Radio").tag(BackgroundAudioMode.lofiRadio.rawValue)
                    Text("Off").tag(BackgroundAudioMode.none.rawValue)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
            }

            if player.audioMode != .none {
                HStack(spacing: 6) {
                    Text("Volume:")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    VolumeSlider(volume: $player.musicVolume, maxVolume: 1.5)
                    if player.audioMode == .brownNoise {
                        Button(player.customBrownNoisePath.isEmpty ? "Custom..." : "Default") {
                            if player.customBrownNoisePath.isEmpty {
                                player.chooseCustomBrownNoiseFile()
                            } else {
                                player.resetToDefaultBrownNoise()
                            }
                        }
                        .controlSize(.mini)
                        .help(player.customBrownNoisePath.isEmpty ? "Choose custom audio file" : "Reset to built-in Academic Brown Noise")
                    } else if player.audioMode == .lofiRadio {
                        Button("Next") {
                            player.nextLofiTrack()
                        }
                        .controlSize(.mini)
                        .help("Next track")
                        if player.lofiSource == .appleMusic {
                            Button("Playlist") {
                                player.openAppleMusicLofiPlaylist()
                            }
                            .controlSize(.mini)
                            .help("Open Lofi Girl playlist in Apple Music")
                        } else {
                            Button("Folder") {
                                player.revealLofiFolderInFinder()
                            }
                            .controlSize(.mini)
                            .help("Open ~/.tomatobar/lofi to manage offline tracks")
                        }
                    }
                }
                if player.audioMode == .lofiRadio {
                    HStack(spacing: 6) {
                        Text("Source:")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                        Picker("", selection: $player.lofiSourceRaw) {
                            Text("Apple Music").tag(LofiSourceMode.appleMusic.rawValue)
                            Text("Offline (54m)").tag(LofiSourceMode.offline.rawValue)
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .controlSize(.mini)
                    }
                }
            }

            Spacer().frame(minHeight: 0)
        }
        .padding(4)
    }
}

private struct SettingsView: View {
    @EnvironmentObject var timer: TBTimer
    @ObservedObject private var launchAtLogin = LaunchAtLogin.observable

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            KeyboardShortcuts.Recorder(for: .startStopTimer) {
                Text(NSLocalizedString("SettingsView.shortcut.label",
                                       value: "Shortcut",
                                       comment: "Shortcut label"))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            KeyboardShortcuts.Recorder(for: .openPlanner) {
                Text("Open Planner")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Toggle(isOn: $timer.overtimeEnabled) {
                Text(NSLocalizedString("SettingsView.overtimeEnabled.label",
                                       value: "Continue counting in overtime",
                                       comment: "Overtime mode label"))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.toggleStyle(.switch)
            Toggle(isOn: $timer.stopOnScreenLock) {
                Text(NSLocalizedString("SettingsView.stopOnScreenLock.label",
                                       value: "Abort focus on screen lock",
                                       comment: "Stop on screen lock label"))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.toggleStyle(.switch)
            Toggle(isOn: $timer.stopAfterBreak) {
                Text(NSLocalizedString("SettingsView.stopAfterBreak.label",
                                       value: "Stop after break",
                                       comment: "Stop after break label"))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.toggleStyle(.switch)
            Toggle(isOn: $timer.showTimerInMenuBar) {
                Text(NSLocalizedString("SettingsView.showTimerInMenuBar.label",
                                       value: "Show timer in menu bar",
                                       comment: "Show timer in menu bar label"))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.toggleStyle(.switch)
                .onChange(of: timer.showTimerInMenuBar) { _ in
                    timer.updateTimeLeft()
                }
            Toggle(isOn: $launchAtLogin.isEnabled) {
                Text(NSLocalizedString("SettingsView.launchAtLogin.label",
                                       value: "Launch at login",
                                       comment: "Launch at login label"))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.toggleStyle(.switch)
            Spacer().frame(minHeight: 0)
        }
        .padding(4)
    }
}

private struct StatsView: View {
    @EnvironmentObject var timer: TBTimer
    @ObservedObject var planner: TBPlannerStore
    @ObservedObject var log = logger
    @State private var copiedToast = false

    private var liveTodayWorkSeconds: Int {
        log.todayWorkSeconds + (timer.currentState == .work ? timer.currentElapsedSeconds : 0)
    }

    var body: some View {
        let breakdown = log.taskBreakdown(for: planner.todayDateStr, tasks: planner.tasks)

        VStack(alignment: .leading, spacing: 6) {
            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Today's Focus")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                            Text(log.formattedDuration(seconds: liveTodayWorkSeconds))
                                .font(.system(.title3, design: .rounded).weight(.semibold))
                                .monospacedDigit()
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 2) {
                            Text("Done / Overtime / Aborted")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                            Text("\(log.todayWorkCount) · +\(log.formattedDuration(seconds: log.todayOvertimeSeconds)) · \(log.todayAbortedCount) aborted")
                                .font(.caption)
                                .monospacedDigit()
                        }
                    }
                    .padding(.bottom, 2)

                    if !breakdown.isEmpty {
                        Divider()
                        VStack(spacing: 5) {
                            ForEach(breakdown.prefix(4)) { row in
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack {
                                        Text(row.title)
                                            .font(.caption2)
                                            .lineLimit(1)
                                        Spacer()
                                        Text(log.formattedDuration(seconds: row.seconds))
                                            .font(.caption2)
                                            .foregroundColor(.secondary)
                                            .monospacedDigit()
                                    }
                                    GeometryReader { geo in
                                        ZStack(alignment: .leading) {
                                            Capsule().fill(Color.primary.opacity(0.08))
                                            Capsule()
                                                .fill(row.isUnassigned ? Color.secondary.opacity(0.55) : Color.red)
                                                .frame(width: max(4, geo.size.width * CGFloat(row.fraction)))
                                        }
                                    }
                                    .frame(height: 3.5)
                                }
                            }
                        }
                    }

                    Divider()

                    Text("Last 7 Days")
                        .font(.caption2)
                        .foregroundColor(.secondary)

                    if log.recentDailySummaries.isEmpty {
                        Text("No completed sessions yet")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 4)
                    } else {
                        VStack(spacing: 3) {
                            ForEach(log.recentDailySummaries.prefix(5)) { day in
                                HStack {
                                    Text(day.date)
                                        .font(.caption2)
                                        .monospacedDigit()
                                    Spacer()
                                    if day.abortedWorkSessions > 0 {
                                        Text("\(day.abortedWorkSessions) aborted")
                                            .font(.caption2)
                                            .foregroundColor(.orange)
                                    }
                                    Text("\(day.workSessions)x")
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                    Text(log.formattedDuration(seconds: day.totalWorkSeconds))
                                        .font(.caption2.weight(.medium))
                                        .monospacedDigit()
                                        .frame(width: 52, alignment: .trailing)
                                }
                            }
                        }
                    }
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 4) {
                Text("~/.tomatobar/sessions.jsonl & planner.json")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(.secondary)
                    .lineLimit(1)

                HStack(spacing: 6) {
                    Button(copiedToast ? "Copied ✓" : "Copy Path") {
                        log.copyDataPathToClipboard()
                        copiedToast = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                            copiedToast = false
                        }
                    }
                    .controlSize(.small)

                    Button("Open Folder") {
                        log.revealDataFolderInFinder()
                    }
                    .controlSize(.small)
                }
            }
        }
        .padding(4)
    }
}

private enum ChildView {
    case today, calendar, intervals, stats, settings
}

struct TBPopoverView: View {
    @ObservedObject var timer: TBTimer
    @ObservedObject var planner: TBPlannerStore
    @ObservedObject var log = logger
    @State private var buttonHovered = false
    @State private var activeChildView = ChildView.today

    private var startLabel = NSLocalizedString("TBPopoverView.start.label", value: "Start Focus", comment: "Start label")
    private var stopLabel = NSLocalizedString("TBPopoverView.stop.label", value: "Stop", comment: "Stop label")
    private var startRestLabel = NSLocalizedString("TBPopoverView.startRest.label", value: "Start Break", comment: "Start rest label")
    private var skipRestLabel = NSLocalizedString("TBPopoverView.skipRest.label", value: "Start Focus", comment: "Skip rest label")

    init(timer: TBTimer, planner: TBPlannerStore) {
        self.timer = timer
        self.planner = planner
    }

    private var liveTodayWorkSeconds: Int {
        log.todayWorkSeconds + (timer.currentState == .work ? timer.currentElapsedSeconds : 0)
    }

    private var primaryButtonTitle: String {
        switch timer.currentState {
        case .idle:
            return startLabel
        case .work:
            if buttonHovered {
                return startRestLabel
            }
            return timer.isOvertime ? "Overtime \(timer.timeLeftString) · Break" : timer.timeLeftString
        case .rest:
            if buttonHovered {
                return skipRestLabel
            }
            return "Break \(timer.timeLeftString)"
        }
    }

    var body: some View {
        let today = planner.todayDateStr
        let todayUndone = planner.tasksForDate(today).filter { !$0.isDone }
        let otherUndone = planner.otherActiveTasks(excludingDate: today)

        VStack(alignment: .leading, spacing: 8) {
            // Row 1: Primary Timer CTA
            HStack(spacing: 6) {
                Button {
                    switch timer.currentState {
                    case .idle:
                        timer.startStop()
                        buttonHovered = false
                        TBStatusItem.shared?.closePopover(nil)
                    case .work:
                        timer.startRest()
                    case .rest:
                        timer.skipRest()
                        buttonHovered = false
                        TBStatusItem.shared?.closePopover(nil)
                    }
                } label: {
                    Text(primaryButtonTitle)
                        .font(.system(.body).monospacedDigit())
                        .frame(maxWidth: .infinity)
                }
                .onHover { over in
                    buttonHovered = over
                }
                .buttonStyle(.borderedProminent)
                .tint(timer.currentState == .rest ? .green : .red)
                .controlSize(.large)

                if timer.currentState != .idle {
                    Button {
                        timer.stopToIdle()
                    } label: {
                        Text(stopLabel)
                            .font(.system(.callout))
                    }
                    .controlSize(.large)
                    .help("Stop and return to idle")
                }
            }

            // Row 2: Active Task Picker Strip
            HStack(spacing: 6) {
                Circle()
                    .fill(planner.activeTask != nil ? Color.red : Color.secondary.opacity(0.5))
                    .frame(width: 6, height: 6)
                Menu {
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
                } label: {
                    Text(planner.activeTask?.title ?? "Free Focus")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .menuStyle(.borderlessButton)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.primary.opacity(0.06))
            )

            // Row 3: Today Summary + Audio + Planner Button
            HStack(spacing: 6) {
                Text("Today \(log.formattedDuration(seconds: liveTodayWorkSeconds)) (\(log.todayWorkCount)\(log.todayAbortedCount > 0 ? " · \(log.todayAbortedCount) aborted" : ""))")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
                Spacer(minLength: 2)
                Button {
                    activeChildView = .intervals
                } label: {
                    Text(timer.player.audioMode.displayName)
                        .font(.caption2)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Color.secondary.opacity(0.14))
                        .cornerRadius(4)
                        .lineLimit(1)
                }
                .buttonStyle(.plain)
                .help("Switch background audio")
                Button {
                    TBStatusItem.shared?.showPlannerWindow()
                } label: {
                    Text("Planner")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .keyboardShortcut("d")
            }

            // Row 4: 5-Segment Control
            Picker("", selection: $activeChildView) {
                Text("Today").tag(ChildView.today)
                Text("Calendar").tag(ChildView.calendar)
                Text(NSLocalizedString("TBPopoverView.intervals.label",
                                       value: "Timer",
                                       comment: "Intervals label")).tag(ChildView.intervals)
                Text(NSLocalizedString("TBPopoverView.stats.label",
                                       value: "Stats",
                                       comment: "Stats label")).tag(ChildView.stats)
                Text(NSLocalizedString("TBPopoverView.settings.label",
                                       value: "Settings",
                                       comment: "Settings label")).tag(ChildView.settings)
            }
            .labelsHidden()
            .frame(maxWidth: .infinity)
            .pickerStyle(.segmented)
            .controlSize(.small)

            // Row 5: Content GroupBox
            GroupBox {
                switch activeChildView {
                case .today:
                    TodayPopoverView(planner: planner)
                        .environmentObject(timer)
                case .calendar:
                    CalendarPopoverView(planner: planner)
                case .intervals:
                    IntervalsView()
                        .environmentObject(timer)
                        .environmentObject(timer.player)
                case .stats:
                    StatsView(planner: planner)
                        .environmentObject(timer)
                case .settings:
                    SettingsView()
                        .environmentObject(timer)
                }
            }
            .frame(height: 232)

            // Row 6: System Footer
            Group {
                Button {
                    NSApp.activate(ignoringOtherApps: true)
                    NSApp.orderFrontStandardAboutPanel()
                } label: {
                    Text(NSLocalizedString("TBPopoverView.about.label",
                                           value: "About",
                                           comment: "About label"))
                    Spacer()
                }
                .buttonStyle(.plain)
                Button {
                    NSApplication.shared.terminate(self)
                } label: {
                    Text(NSLocalizedString("TBPopoverView.quit.label",
                                           value: "Quit",
                                           comment: "Quit label"))
                    Spacer()
                    Text("⌘ Q").foregroundColor(Color.gray)
                }
                .buttonStyle(.plain)
                .keyboardShortcut("q")
            }
        }
        .frame(width: 312)
        .padding(12)
    }
}
