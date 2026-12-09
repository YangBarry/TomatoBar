import KeyboardShortcuts
import LaunchAtLogin
import SwiftUI
import UniformTypeIdentifiers

extension KeyboardShortcuts.Name {
    static let startStopTimer = Self("startStopTimer")
    static let openPlanner = Self("openPlanner")
    static let openLexi = Self("openLexi")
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
    let timer: TBTimer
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
    let timer: TBTimer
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

private struct TBPopoverTabDropDelegate: DropDelegate {
    let targetTab: TBPopoverTab
    let rowHeight: CGFloat
    let nav: TBPopoverNavigation
    @Binding var dropPosition: TBReorderPosition

    private func draggedTab() -> TBPopoverTab? {
        guard let payload = TBDragHelper.activePayload,
              payload.kind == "reorder-popover-tab",
              let dragged = TBPopoverTab(rawValue: payload.id),
              dragged != targetTab else {
            return nil
        }
        return dragged
    }

    func validateDrop(info: DropInfo) -> Bool {
        draggedTab() != nil
    }

    func dropEntered(info: DropInfo) {
        guard draggedTab() != nil else {
            dropPosition = .none
            return
        }
        dropPosition = info.location.y > rowHeight * 0.5 ? .after : .before
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        guard draggedTab() != nil else {
            dropPosition = .none
            return DropProposal(operation: .forbidden)
        }
        dropPosition = info.location.y > rowHeight * 0.5 ? .after : .before
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) {
        dropPosition = .none
    }

    func performDrop(info: DropInfo) -> Bool {
        let insertAfter = info.location.y > rowHeight * 0.5
        dropPosition = .none
        guard draggedTab() != nil else { return false }
        let providers = info.itemProviders(for: [.plainText])
        return TBDragHelper.loadPayload(from: providers) { payload in
            guard payload.kind == "reorder-popover-tab",
                  let dragged = TBPopoverTab(rawValue: payload.id) else {
                return
            }
            nav.reorderTab(dragged, relativeTo: targetTab, insertAfter: insertAfter)
        }
    }
}

private struct SettingsTabOrderRow: View {
    let tab: TBPopoverTab
    @ObservedObject var nav: TBPopoverNavigation

    @State private var isHovering = false
    @State private var dropPos: TBReorderPosition = .none
    @State private var rowHeight: CGFloat = 22

    private var toggleBinding: Binding<Bool> {
        Binding(
            get: { nav.isVisible(tab) },
            set: { nav.setVisible($0, for: tab) }
        )
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 10))
                .foregroundColor(.secondary.opacity(0.65))
                .frame(width: 12)

            Toggle(tab.label, isOn: toggleBinding)
                .toggleStyle(.checkbox)
                .font(.system(size: 12))
                .foregroundColor(nav.isVisible(tab) ? .primary : .secondary)

            Spacer(minLength: 4)
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 2)
        .background(
            GeometryReader { geo in
                RoundedRectangle(cornerRadius: 4)
                    .fill(isHovering ? Color.primary.opacity(0.05) : Color.clear)
                    .onAppear { rowHeight = max(20, geo.size.height) }
                    .onChange(of: geo.size.height) { h in rowHeight = max(20, h) }
            }
        )
        .contentShape(Rectangle())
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
        .onDrag {
            TBDragHelper.itemProvider(for: TBDragPayload(kind: "reorder-popover-tab", id: tab.rawValue, sourceDate: nil))
        }
        .onDrop(
            of: [.plainText],
            delegate: TBPopoverTabDropDelegate(
                targetTab: tab,
                rowHeight: rowHeight,
                nav: nav,
                dropPosition: $dropPos
            )
        )
    }
}

struct SettingsView: View {
    @EnvironmentObject var timer: TBTimer
    @EnvironmentObject var player: TBPlayer
    @ObservedObject var nav: TBPopoverNavigation
    @ObservedObject private var launchAtLogin = LaunchAtLogin.observable
    @ObservedObject private var log = logger
    private let minStr = NSLocalizedString("IntervalsView.min", value: "%d min", comment: "min")

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Timer")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.secondary)
                        .id("settings-timer")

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

                    Text("Audio")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.secondary)
                        .id("settings-audio")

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

                    Divider().padding(.vertical, 2)

                    HStack(spacing: 6) {
                        Text("Visible Tabs")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(.secondary)
                        Spacer()
                        if nav.isCustomized {
                            Button("Reset") {
                                nav.resetTabs()
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 11))
                            .foregroundColor(.accentColor)
                        }
                    }
                    .id("settings-tabs")

                    VStack(spacing: 1) {
                        ForEach(nav.tabOrder) { tab in
                            SettingsTabOrderRow(tab: tab, nav: nav)
                        }
                    }

                    Divider().padding(.vertical, 2)

                    Text("Shortcuts")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.secondary)
                        .id("settings-shortcuts")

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
                    if nav.showTabLexi {
                        KeyboardShortcuts.Recorder(for: .openLexi) {
                            Text("Open Lexi")
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }

                    Divider().padding(.vertical, 2)

                    Text("General")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.secondary)
                        .id("settings-general")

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

                    Divider().padding(.vertical, 2)

                    HStack(spacing: 6) {
                        Text("Data Folder")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(.secondary)
                        Spacer()
                        if TBStorageConfig.isUsingCustomDataDirectory()
                            || log.dataDirectoryURL.standardizedFileURL != TBStorageConfig.defaultDataDirectoryURL().standardizedFileURL {
                            Button("Reset") {
                                TBStatusItem.shared?.applyDataDirectorySelection(nil)
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 11))
                            .foregroundColor(.accentColor)
                        }
                    }
                    .id("settings-data-folder")

                    Text(log.displayDataDirectoryPath)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    HStack(spacing: 6) {
                        Button("Choose...") {
                            TBStatusItem.shared?.chooseCustomDataDirectory()
                        }
                        .controlSize(.small)

                        Button("Open Folder") {
                            log.revealDataFolderInFinder()
                        }
                        .controlSize(.small)
                    }
                }
                .padding(4)
            }
            .onAppear {
                if let anchor = nav.settingsScrollAnchor {
                    DispatchQueue.main.async {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            proxy.scrollTo(anchor, anchor: .top)
                        }
                        nav.settingsScrollAnchor = nil
                    }
                }
            }
            .onChange(of: nav.settingsScrollToken) { _ in
                if let anchor = nav.settingsScrollAnchor {
                    DispatchQueue.main.async {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            proxy.scrollTo(anchor, anchor: .top)
                        }
                        nav.settingsScrollAnchor = nil
                    }
                }
            }
        }
    }
}

private struct StatsTodayHeaderView: View {
    @ObservedObject var timer: TBTimer
    @ObservedObject var ticker: TBTimerTicker
    @ObservedObject var log: TBLogger

    private var liveTodayWorkSeconds: Int {
        log.todayWorkSeconds + (timer.currentState == .work ? ticker.currentElapsedSeconds : 0)
    }

    var body: some View {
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
    }
}

private struct StatsView: View {
    let timer: TBTimer
    @ObservedObject var planner: TBPlannerStore
    @ObservedObject var log = logger
    @State private var copiedToast = false

    var body: some View {
        let breakdown = log.taskBreakdown(for: planner.todayDateStr, tasks: planner.tasks)

        VStack(alignment: .leading, spacing: 6) {
            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 6) {
                    StatsTodayHeaderView(timer: timer, ticker: timer.ticker, log: log)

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
                Text("\(log.displayDataDirectoryPath)/")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)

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

                    Spacer(minLength: 2)

                    Button("Analytics") {
                        TBStatusItem.shared?.showPlannerWindow(mode: .analytics)
                    }
                    .controlSize(.small)
                }
            }
        }
        .padding(4)
    }
}

enum TBPopoverTab: String, CaseIterable, Identifiable {
    case today
    case calendar
    case lexi
    case stats
    case settings

    var id: String { rawValue }

    var label: String {
        switch self {
        case .today:
            return "Today"
        case .calendar:
            return "Calendar"
        case .lexi:
            return "Lexi"
        case .stats:
            return NSLocalizedString("TBPopoverView.stats.label", value: "Stats", comment: "Stats label")
        case .settings:
            return NSLocalizedString("TBPopoverView.settings.label", value: "Settings", comment: "Settings label")
        }
    }

    var isToggleable: Bool {
        self != .settings
    }

    var contentHeight: CGFloat {
        self == .lexi ? 320 : 232
    }
}

final class TBPopoverNavigation: ObservableObject {
    private enum Keys {
        static let showToday = "showTabToday"
        static let showCalendar = "showTabCalendar"
        static let showLexi = "showTabLexi"
        static let showStats = "showTabStats"
        static let tabOrder = "popoverTabOrder"
    }

    static let defaultReorderableOrder: [TBPopoverTab] = [
        .today, .calendar, .lexi, .stats
    ]

    private let defaults: UserDefaults

    @Published var showTabToday: Bool {
        didSet {
            defaults.set(showTabToday, forKey: Keys.showToday)
            ensureValidActiveTab()
        }
    }

    @Published var showTabCalendar: Bool {
        didSet {
            defaults.set(showTabCalendar, forKey: Keys.showCalendar)
            ensureValidActiveTab()
        }
    }

    @Published var showTabLexi: Bool {
        didSet {
            defaults.set(showTabLexi, forKey: Keys.showLexi)
            ensureValidActiveTab()
        }
    }

    @Published var showTabStats: Bool {
        didSet {
            defaults.set(showTabStats, forKey: Keys.showStats)
            ensureValidActiveTab()
        }
    }

    @Published var tabOrder: [TBPopoverTab] {
        didSet {
            defaults.set(tabOrder.map(\.rawValue), forKey: Keys.tabOrder)
        }
    }

    @Published var activeTab: TBPopoverTab
    @Published var settingsScrollAnchor: String? = nil
    @Published var settingsScrollToken: Int = 0

    static func normalizeOrder(_ rawValues: [String]?) -> [TBPopoverTab] {
        var result: [TBPopoverTab] = []
        var seen: Set<TBPopoverTab> = []
        let allowed = Set(defaultReorderableOrder)

        for raw in rawValues ?? [] {
            guard let tab = TBPopoverTab(rawValue: raw),
                  allowed.contains(tab),
                  !seen.contains(tab) else {
                continue
            }
            seen.insert(tab)
            result.append(tab)
        }
        for tab in defaultReorderableOrder where !seen.contains(tab) {
            result.append(tab)
        }
        return result
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let today = defaults.object(forKey: Keys.showToday) as? Bool ?? true
        let calendar = defaults.object(forKey: Keys.showCalendar) as? Bool ?? true
        let lexi = defaults.object(forKey: Keys.showLexi) as? Bool ?? true
        let stats = defaults.object(forKey: Keys.showStats) as? Bool ?? true
        let rawOrder = defaults.stringArray(forKey: Keys.tabOrder)
        let order = Self.normalizeOrder(rawOrder)
        let normalizedRaw = order.map(\.rawValue)
        if let rawOrder = rawOrder, rawOrder != normalizedRaw {
            defaults.set(normalizedRaw, forKey: Keys.tabOrder)
        }

        self.showTabToday = today
        self.showTabCalendar = calendar
        self.showTabLexi = lexi
        self.showTabStats = stats
        self.tabOrder = order

        let firstVisible = order.first { tab in
            switch tab {
            case .today: return today
            case .calendar: return calendar
            case .lexi: return lexi
            case .stats: return stats
            case .settings: return true
            }
        }
        self.activeTab = firstVisible ?? .settings
    }

    var visibleTabs: [TBPopoverTab] {
        tabOrder.filter { isVisible($0) } + [.settings]
    }

    var isCustomized: Bool {
        tabOrder != Self.defaultReorderableOrder
            || !showTabToday
            || !showTabCalendar
            || !showTabLexi
            || !showTabStats
    }

    func isVisible(_ tab: TBPopoverTab) -> Bool {
        switch tab {
        case .today: return showTabToday
        case .calendar: return showTabCalendar
        case .lexi: return showTabLexi
        case .stats: return showTabStats
        case .settings: return true
        }
    }

    func setVisible(_ visible: Bool, for tab: TBPopoverTab) {
        guard tab.isToggleable else { return }
        switch tab {
        case .today: showTabToday = visible
        case .calendar: showTabCalendar = visible
        case .lexi: showTabLexi = visible
        case .stats: showTabStats = visible
        case .settings: break
        }
    }

    func moveTab(_ tab: TBPopoverTab, by offset: Int) {
        guard let idx = tabOrder.firstIndex(of: tab) else { return }
        let target = idx + offset
        guard target >= 0 && target < tabOrder.count && target != idx else { return }
        var updated = tabOrder
        let item = updated.remove(at: idx)
        updated.insert(item, at: target)
        tabOrder = updated
    }

    func reorderTab(_ dragged: TBPopoverTab, relativeTo target: TBPopoverTab, insertAfter: Bool) {
        guard dragged != target,
              let srcIdx = tabOrder.firstIndex(of: dragged),
              tabOrder.contains(target) else {
            return
        }
        var updated = tabOrder
        updated.remove(at: srcIdx)
        guard let targetIdx = updated.firstIndex(of: target) else { return }
        let insertIdx = insertAfter ? targetIdx + 1 : targetIdx
        updated.insert(dragged, at: insertIdx)
        tabOrder = updated
    }

    func resetTabs() {
        tabOrder = Self.defaultReorderableOrder
        showTabToday = true
        showTabCalendar = true
        showTabLexi = true
        showTabStats = true
    }

    func openSettings(scrollTo anchor: String? = nil) {
        settingsScrollAnchor = anchor
        activeTab = .settings
        settingsScrollToken &+= 1
    }

    func ensureValidActiveTab() {
        if !isVisible(activeTab) {
            activeTab = visibleTabs.first ?? .settings
        }
    }
}

private struct TBPopoverTabButton: View {
    let title: String
    let isSelected: Bool
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    private var selectedFill: Color {
        colorScheme == .dark
            ? Color.white.opacity(0.18)
            : Color(NSColor.controlBackgroundColor)
    }

    private var selectedStroke: Color {
        colorScheme == .dark
            ? Color.white.opacity(0.14)
            : Color.primary.opacity(0.10)
    }

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11.5, weight: isSelected ? .semibold : .regular))
                .foregroundColor(isSelected ? .primary : .secondary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 6)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(
                    RoundedRectangle(cornerRadius: 5.5)
                        .fill(
                            isSelected
                                ? selectedFill
                                : (isHovered ? Color.primary.opacity(0.045) : Color.clear)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 5.5)
                                .strokeBorder(
                                    isSelected ? selectedStroke : Color.clear,
                                    lineWidth: 0.5
                                )
                        )
                        .shadow(
                            color: isSelected ? Color.black.opacity(colorScheme == .dark ? 0.25 : 0.10) : Color.clear,
                            radius: 1,
                            x: 0,
                            y: 0.5
                        )
                )
                .contentShape(RoundedRectangle(cornerRadius: 5.5))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

private struct TBPopoverTabBar: View {
    @ObservedObject var nav: TBPopoverNavigation

    var body: some View {
        HStack(spacing: 1) {
            ForEach(nav.visibleTabs) { tab in
                TBPopoverTabButton(
                    title: tab.label,
                    isSelected: nav.activeTab == tab
                ) {
                    nav.activeTab = tab
                }
            }
        }
        .padding(2)
        .frame(maxWidth: .infinity)
        .frame(height: 26)
        .background(
            RoundedRectangle(cornerRadius: 7)
                .fill(Color.primary.opacity(0.07))
        )
    }
}

private struct LexiPopoverView: View {
    @ObservedObject var lexi: TBLexiStore
    @FocusState private var searchFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)

                TextField("Look up English or Chinese...", text: $lexi.query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13.5))
                    .focused($searchFocused)
                    .onSubmit {
                        lexi.lookup()
                    }

                if !lexi.query.isEmpty {
                    Button {
                        lexi.clear()
                        searchFocused = true
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                    .help("Clear")
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color(NSColor.textBackgroundColor))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(Color.primary.opacity(0.12), lineWidth: 1)
                    )
            )

            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 8) {
                    if let errorText = lexi.errorText {
                        Label(errorText, systemImage: "exclamationmark.triangle")
                            .font(.callout)
                            .foregroundColor(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 4)
                    } else if let result = lexi.result {
                        HStack(spacing: 6) {
                            Text(result.direction)
                            Text("Dictionary")
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(Color.accentColor.opacity(0.14), in: Capsule())
                        }
                        .font(.caption)
                        .foregroundColor(.secondary)

                        TBDictEntryView(entry: result.entry)
                    } else {
                        Text("Type an English or Chinese word and press Return.\nLanguage direction is detected automatically.")
                            .font(.callout)
                            .foregroundColor(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 6)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 2)
                .padding(.vertical, 2)
            }

            if !lexi.bilingualAvailable {
                Divider()
                HStack(spacing: 5) {
                    Image(systemName: "info.circle")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                    Text("Enable 'Simplified Chinese – English' in Dictionary.app for full definitions.")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(4)
        .onAppear {
            lexi.ensureAvailabilityChecked()
            DispatchQueue.main.async {
                searchFocused = true
            }
        }
        .onChange(of: lexi.focusRequestToken) { _ in
            DispatchQueue.main.async {
                searchFocused = true
            }
        }
    }
}

private struct PopoverPrimaryTimerRow: View {
    @ObservedObject var timer: TBTimer
    @ObservedObject var ticker: TBTimerTicker
    @State private var buttonHovered = false

    private let startLabel = NSLocalizedString("TBPopoverView.start.label", value: "Start Focus", comment: "Start label")
    private let stopLabel = NSLocalizedString("TBPopoverView.stop.label", value: "Stop", comment: "Stop label")
    private let startRestLabel = NSLocalizedString("TBPopoverView.startRest.label", value: "Start Break", comment: "Start rest label")
    private let skipRestLabel = NSLocalizedString("TBPopoverView.skipRest.label", value: "Start Focus", comment: "Skip rest label")

    private var primaryButtonTitle: String {
        switch timer.currentState {
        case .idle:
            return startLabel
        case .work:
            if buttonHovered {
                return startRestLabel
            }
            return timer.isOvertime ? "Overtime \(ticker.timeLeftString) · Break" : ticker.timeLeftString
        case .rest:
            if buttonHovered {
                return skipRestLabel
            }
            return "Break \(ticker.timeLeftString)"
        }
    }

    var body: some View {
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
    }
}

private struct PopoverTodaySummaryRow: View {
    @ObservedObject var timer: TBTimer
    @ObservedObject var ticker: TBTimerTicker
    @ObservedObject var player: TBPlayer
    let nav: TBPopoverNavigation
    @ObservedObject var log: TBLogger
    @State private var isAudioPillHovered = false

    private var liveTodayWorkSeconds: Int {
        log.todayWorkSeconds + (timer.currentState == .work ? ticker.currentElapsedSeconds : 0)
    }

    var body: some View {
        HStack(spacing: 6) {
            Text("Today \(log.formattedDuration(seconds: liveTodayWorkSeconds)) (\(log.todayWorkCount)\(log.todayAbortedCount > 0 ? " · \(log.todayAbortedCount) aborted" : ""))")
                .font(.caption)
                .foregroundColor(.secondary)
                .monospacedDigit()
                .lineLimit(1)
            Spacer(minLength: 2)
            Button {
                player.cycleAudioMode()
            } label: {
                Text(player.audioMode.displayName)
                    .font(.caption2)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Color.secondary.opacity(isAudioPillHovered ? 0.24 : 0.14))
                    .cornerRadius(4)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .buttonStyle(.plain)
            .contentShape(Rectangle())
            .onHover { isAudioPillHovered = $0 }
            .help("Click to switch background audio (next: \(player.audioMode.next.displayName))")
            .contextMenu {
                ForEach(BackgroundAudioMode.allCases) { mode in
                    Button {
                        player.setAudioMode(mode)
                    } label: {
                        Text(player.audioMode == mode ? "✓ \(mode.displayName)" : mode.displayName)
                    }
                }
                Divider()
                Button("Audio Settings...") {
                    nav.openSettings(scrollTo: "settings-audio")
                }
            }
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
    }
}

struct TBPopoverView: View {
    let timer: TBTimer
    @ObservedObject var planner: TBPlannerStore
    @ObservedObject var nav: TBPopoverNavigation
    @ObservedObject var lexi: TBLexiStore

    init(
        timer: TBTimer,
        planner: TBPlannerStore,
        nav: TBPopoverNavigation = TBPopoverNavigation(),
        lexi: TBLexiStore = TBLexiStore()
    ) {
        self.timer = timer
        self.planner = planner
        self.nav = nav
        self.lexi = lexi
    }

    var body: some View {
        let today = planner.todayDateStr
        let todayUndone = planner.tasksForDate(today).filter { !$0.isDone }
        let otherUndone = planner.otherActiveTasks(excludingDate: today)

        VStack(alignment: .leading, spacing: 8) {
            // Row 1: Primary Timer CTA
            PopoverPrimaryTimerRow(timer: timer, ticker: timer.ticker)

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
            PopoverTodaySummaryRow(
                timer: timer,
                ticker: timer.ticker,
                player: timer.player,
                nav: nav,
                log: logger
            )

            // Row 4: Proportional Native-Style Tab Bar
            TBPopoverTabBar(nav: nav)

            // Row 5: Content GroupBox
            GroupBox {
                switch nav.activeTab {
                case .today:
                    TodayPopoverView(timer: timer, planner: planner)
                case .calendar:
                    CalendarPopoverView(planner: planner)
                case .lexi:
                    LexiPopoverView(lexi: lexi)
                case .stats:
                    StatsView(timer: timer, planner: planner)
                case .settings:
                    SettingsView(nav: nav)
                        .environmentObject(timer)
                        .environmentObject(timer.player)
                }
            }
            .frame(height: nav.activeTab.contentHeight)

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
        .frame(width: 344)
        .padding(12)
        .onChange(of: nav.activeTab) { newTab in
            TBStatusItem.shared?.updatePopoverSize(for: newTab)
            if newTab == .lexi {
                lexi.requestFocus()
            }
        }
    }
}
