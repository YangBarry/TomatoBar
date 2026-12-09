import SwiftUI

enum TBPlannerModalMode: Identifiable {
    case create(defaultDate: String, defaultLabel: String = TBTask.defaultLabel, includeDefaultDate: Bool = true)
    case editTask(TBTask)
    case editEvent(TBEventAnchor)

    var id: String {
        switch self {
        case .create(let d, let lbl, let inc): return "create-\(d)-\(lbl)-\(inc)"
        case .editTask(let t): return "task-\(t.id)"
        case .editEvent(let e): return "event-\(e.id)"
        }
    }
}

struct TBPlannerEditorSheet: View {
    enum CreateKind: String, CaseIterable {
        case task = "Task"
        case event = "Event"
    }

    let mode: TBPlannerModalMode
    @ObservedObject var planner: TBPlannerStore
    @ObservedObject var log: TBLogger
    let timerIsIdle: Bool
    let onDismiss: () -> Void

    @State private var createKind: CreateKind = .task
    @State private var title: String = ""
    @State private var isDone: Bool = false
    @State private var scheduledDates: Set<String> = []
    @State private var hasDeadline: Bool = false
    @State private var deadlineDate: Date = Date()
    @State private var selectedLabel: String = TBTask.defaultLabel
    @State private var linkText: String = ""
    @State private var noteText: String = ""
    @State private var addingCustomLabel: Bool = false
    @State private var newLabelText: String = ""
    @State private var linkCopied: Bool = false
    @State private var eventStartDate: Date = Date()
    @State private var eventEndDate: Date = Date()
    @State private var pickerYear: Int = 2026
    @State private var pickerMonth: Int = 12
    @State private var didSave: Bool = false

    @FocusState private var titleFocused: Bool
    @FocusState private var newLabelFocused: Bool
    @FocusState private var noteFocused: Bool

    init(
        mode: TBPlannerModalMode,
        planner: TBPlannerStore,
        log: TBLogger,
        timerIsIdle: Bool = true,
        onDismiss: @escaping () -> Void
    ) {
        self.mode = mode
        self.planner = planner
        self.log = log
        self.timerIsIdle = timerIsIdle
        self.onDismiss = onDismiss

        switch mode {
        case .create(let defaultDate, let defaultLabel, let includeDefaultDate):
            let ym = TBDateUtil.yearMonth(of: defaultDate)
            let dt = TBDateUtil.date(from: defaultDate) ?? Date()
            _createKind = State(initialValue: .task)
            _title = State(initialValue: "")
            _isDone = State(initialValue: false)
            _scheduledDates = State(initialValue: includeDefaultDate ? [defaultDate] : [])
            _hasDeadline = State(initialValue: false)
            _deadlineDate = State(initialValue: dt)
            _selectedLabel = State(initialValue: defaultLabel)
            _linkText = State(initialValue: "")
            _noteText = State(initialValue: "")
            _eventStartDate = State(initialValue: dt)
            _eventEndDate = State(initialValue: dt)
            _pickerYear = State(initialValue: ym.year)
            _pickerMonth = State(initialValue: ym.month)

        case .editTask(let task):
            let ref = task.scheduledDates.first ?? task.deadline ?? planner.todayDateStr
            let ym = TBDateUtil.yearMonth(of: ref)
            let dlDate = task.deadline.flatMap { TBDateUtil.date(from: $0) } ?? (TBDateUtil.date(from: ref) ?? Date())
            _createKind = State(initialValue: .task)
            _title = State(initialValue: task.title)
            _isDone = State(initialValue: task.isDone)
            _scheduledDates = State(initialValue: Set(task.scheduledDates))
            _hasDeadline = State(initialValue: task.deadline != nil)
            _deadlineDate = State(initialValue: dlDate)
            _selectedLabel = State(initialValue: task.label)
            _linkText = State(initialValue: task.link ?? "")
            _noteText = State(initialValue: task.note ?? "")
            _pickerYear = State(initialValue: ym.year)
            _pickerMonth = State(initialValue: ym.month)

        case .editEvent(let event):
            let startDt = TBDateUtil.date(from: event.startDate) ?? Date()
            let endDt = TBDateUtil.date(from: event.endDate) ?? startDt
            _createKind = State(initialValue: .event)
            _title = State(initialValue: event.title)
            _isDone = State(initialValue: false)
            _eventStartDate = State(initialValue: startDt)
            _eventEndDate = State(initialValue: endDt)
        }
    }

    private var isCreate: Bool {
        if case .create = mode { return true }
        return false
    }

    private var isEditTask: Bool {
        if case .editTask = mode { return true }
        return false
    }

    private var showTaskFields: Bool {
        switch mode {
        case .editTask: return true
        case .editEvent: return false
        case .create: return createKind == .task
        }
    }

    private var sheetTitle: String {
        switch mode {
        case .create: return "New"
        case .editTask: return "Edit Task"
        case .editEvent: return "Edit Event"
        }
    }

    private var editingTaskStats: (seconds: Int, count: Int, days: Int)? {
        if case .editTask(let t) = mode {
            let st = log.taskFocusStats(taskId: t.id)
            return st.seconds > 0 ? st : nil
        }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 10) {
                Text(sheetTitle)
                    .font(.headline)
                Spacer()
                if isEditTask {
                    Toggle("Done", isOn: $isDone)
                        .toggleStyle(.checkbox)
                        .font(.caption)
                }
                Button {
                    onDismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
            }

            if isCreate {
                Picker("", selection: $createKind) {
                    ForEach(CreateKind.allCases, id: \.self) { kind in
                        Text(kind.rawValue).tag(kind)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
            }

            TextField(showTaskFields ? "Task title" : "Event title", text: $title)
                .textFieldStyle(.roundedBorder)
                .focused($titleFocused)
                .onSubmit {
                    save()
                }

            if showTaskFields {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Schedule Dates")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Spacer()
                        HStack(spacing: 6) {
                            Button {
                                let prev = TBDateUtil.shiftMonth(year: pickerYear, month: pickerMonth, delta: -1)
                                pickerYear = prev.year
                                pickerMonth = prev.month
                            } label: {
                                Image(systemName: "chevron.left")
                                    .font(.caption)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                            Text(TBDateUtil.shortMonthTitle(year: pickerYear, month: pickerMonth))
                                .font(.caption.weight(.medium))
                                .monospacedDigit()
                                .frame(width: 64, alignment: .center)

                            Button {
                                let next = TBDateUtil.shiftMonth(year: pickerYear, month: pickerMonth, delta: 1)
                                pickerYear = next.year
                                pickerMonth = next.month
                            } label: {
                                Image(systemName: "chevron.right")
                                    .font(.caption)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }

                    TBMiniMonthPickerView(
                        year: pickerYear,
                        month: pickerMonth,
                        todayDateStr: planner.todayDateStr,
                        selectedDates: $scheduledDates,
                        deadlineDateStr: hasDeadline ? TBDateUtil.string(from: deadlineDate) : nil
                    )

                    HStack(alignment: .top) {
                        let sorted = scheduledDates.sorted()
                        Text(sorted.isEmpty ? "Unscheduled (Pending)" : sorted.map { TBDateUtil.shortDisplay($0) }.joined(separator: ", "))
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        if !scheduledDates.isEmpty {
                            Button("Clear") {
                                scheduledDates.removeAll()
                            }
                            .buttonStyle(.plain)
                            .font(.caption)
                            .foregroundColor(.secondary)
                        }
                    }
                }

                HStack {
                    Toggle("Deadline", isOn: $hasDeadline)
                        .toggleStyle(.checkbox)
                        .font(.caption)
                    Spacer()
                    if hasDeadline {
                        DatePicker("", selection: $deadlineDate, displayedComponents: .date)
                            .labelsHidden()
                            .datePickerStyle(.compact)
                            .controlSize(.small)
                    }
                }

                // Label Picker + inline custom label
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Text("Label")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .frame(width: 40, alignment: .leading)
                        Picker("", selection: $selectedLabel) {
                            ForEach(planner.allLabels, id: \.self) { label in
                                Text(label).tag(label)
                            }
                        }
                        .labelsHidden()
                        .controlSize(.small)
                        Button {
                            addingCustomLabel.toggle()
                            if addingCustomLabel {
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) {
                                    newLabelFocused = true
                                }
                            } else {
                                newLabelText = ""
                            }
                        } label: {
                            Image(systemName: addingCustomLabel ? "minus" : "plus")
                                .font(.caption2)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    if addingCustomLabel {
                        HStack(spacing: 6) {
                            TextField("New label name", text: $newLabelText)
                                .textFieldStyle(.roundedBorder)
                                .font(.caption)
                                .focused($newLabelFocused)
                                .onSubmit {
                                    commitCustomLabel()
                                }
                                .onExitCommand {
                                    addingCustomLabel = false
                                    newLabelText = ""
                                }
                            Button("Add") {
                                commitCustomLabel()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(newLabelText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                }

                // Link (URL or conversation ID)
                HStack(spacing: 8) {
                    Text("Link")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .frame(width: 40, alignment: .leading)
                    TextField("URL or conversation ID", text: $linkText)
                        .textFieldStyle(.roundedBorder)
                        .font(.caption)
                    let trimmedLink = linkText.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmedLink.isEmpty {
                        let isURL = TBLinkHelper.openableURL(for: trimmedLink) != nil
                        Button {
                            let opened = TBLinkHelper.openOrCopy(trimmedLink)
                            if !opened {
                                linkCopied = true
                                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                                    linkCopied = false
                                }
                            }
                        } label: {
                            Image(systemName: linkCopied ? "checkmark" : (isURL ? "arrow.up.right.square" : "doc.on.doc"))
                                .font(.caption)
                                .foregroundColor(linkCopied ? .green : .secondary)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help(isURL ? "Open Link" : "Copy Link")
                    }
                }

                // Note (free-form multiline notes)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Note")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    ZStack(alignment: .topLeading) {
                        TextEditor(text: $noteText)
                            .scrollContentBackground(.hidden)
                            .font(.system(size: 12))
                            .padding(4)
                            .focused($noteFocused)
                        if noteText.isEmpty {
                            Text("Add notes...")
                                .font(.system(size: 12))
                                .foregroundColor(.secondary.opacity(0.6))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .allowsHitTesting(false)
                        }
                    }
                    .frame(height: 74)
                    .background(
                        RoundedRectangle(cornerRadius: 5)
                            .fill(Color(NSColor.textBackgroundColor))
                            .overlay(
                                RoundedRectangle(cornerRadius: 5)
                                    .stroke(
                                        noteFocused ? Color.accentColor : Color.primary.opacity(0.14),
                                        lineWidth: 1
                                    )
                            )
                    )
                }

                if let stats = editingTaskStats {
                    HStack {
                        Text("Total Focus")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Spacer()
                        Text("\(log.formattedDuration(seconds: stats.seconds)) · \(stats.count) \(stats.count == 1 ? "session" : "sessions")")
                            .font(.caption.weight(.medium))
                            .monospacedDigit()
                    }
                }
            } else {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Start")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        DatePicker("", selection: $eventStartDate, displayedComponents: .date)
                            .labelsHidden()
                            .datePickerStyle(.compact)
                            .onChange(of: eventStartDate) { newStart in
                                if eventEndDate < newStart {
                                    eventEndDate = newStart
                                }
                            }
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("End")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        DatePicker("", selection: $eventEndDate, in: eventStartDate..., displayedComponents: .date)
                            .labelsHidden()
                            .datePickerStyle(.compact)
                    }
                    Spacer()
                }
            }

            Divider()

            HStack {
                if !isCreate {
                    Button("Delete") {
                        deleteItem()
                    }
                    .buttonStyle(.plain)
                    .foregroundColor(.red)
                    .font(.callout)
                }
                Spacer()
                Button("Cancel") {
                    onDismiss()
                }
                .keyboardShortcut(.cancelAction)
                if addingCustomLabel || noteFocused {
                    Button("Save") {
                        save()
                    }
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } else {
                    Button("Save") {
                        save()
                    }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .padding(16)
        .frame(width: 348)
        .onAppear {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                titleFocused = true
            }
        }
    }

    private func commitCustomLabel() {
        if let added = planner.addCustomLabel(newLabelText) {
            selectedLabel = added
            newLabelText = ""
            addingCustomLabel = false
        }
    }

    private func save() {
        guard !didSave else { return }
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        didSave = true

        switch mode {
        case .create:
            if createKind == .task {
                let dl = hasDeadline ? TBDateUtil.string(from: deadlineDate) : nil
                planner.addTask(
                    title: clean,
                    scheduledDates: Array(scheduledDates),
                    deadline: dl,
                    label: selectedLabel,
                    link: linkText,
                    note: noteText
                )
            } else {
                let s = TBDateUtil.string(from: eventStartDate)
                let e = TBDateUtil.string(from: max(eventStartDate, eventEndDate))
                planner.addEvent(title: clean, startDate: s, endDate: e)
            }
        case .editTask(let task):
            let dl = hasDeadline ? TBDateUtil.string(from: deadlineDate) : nil
            planner.updateTask(
                id: task.id,
                title: clean,
                scheduledDates: Array(scheduledDates),
                deadline: dl,
                label: selectedLabel,
                link: .some(linkText),
                note: .some(noteText)
            )
            if isDone != task.isDone {
                planner.toggleTaskDone(id: task.id, timerIsIdle: timerIsIdle)
            }
        case .editEvent(let event):
            let s = TBDateUtil.string(from: eventStartDate)
            let e = TBDateUtil.string(from: max(eventStartDate, eventEndDate))
            planner.updateEvent(id: event.id, title: clean, startDate: s, endDate: e)
        }
        onDismiss()
    }

    private func deleteItem() {
        switch mode {
        case .editTask(let task):
            planner.deleteTask(id: task.id)
        case .editEvent(let event):
            planner.deleteEvent(id: event.id)
        case .create:
            break
        }
        onDismiss()
    }
}

private struct TBMiniMonthPickerView: View {
    let year: Int
    let month: Int
    let todayDateStr: String
    @Binding var selectedDates: Set<String>
    let deadlineDateStr: String?

    private let weekdayLabels = ["Su", "Mo", "Tu", "We", "Th", "Fr", "Sa"]
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 4), count: 7)

    var body: some View {
        let cells = TBDateUtil.monthGridDays(year: year, month: month)
        VStack(spacing: 4) {
            LazyVGrid(columns: columns, spacing: 4) {
                ForEach(weekdayLabels, id: \.self) { label in
                    Text(label)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity)
                }
            }

            LazyVGrid(columns: columns, spacing: 4) {
                ForEach(cells) { cell in
                    let isPicked = selectedDates.contains(cell.dateStr)
                    let isDue = deadlineDateStr == cell.dateStr
                    let isToday = cell.dateStr == todayDateStr
                    Button {
                        if isPicked {
                            selectedDates.remove(cell.dateStr)
                        } else {
                            selectedDates.insert(cell.dateStr)
                        }
                    } label: {
                        ZStack(alignment: .topTrailing) {
                            Text("\(cell.dayNum)")
                                .font(.caption.weight((isPicked || isToday) ? .semibold : .regular))
                                .monospacedDigit()
                                .foregroundColor(
                                    isPicked ? .white : (cell.inCurrentMonth ? .primary : .secondary.opacity(0.45))
                                )
                                .frame(maxWidth: .infinity)
                                .frame(height: 24)
                                .background(
                                    RoundedRectangle(cornerRadius: 5)
                                        .fill(isPicked ? Color.red : Color.clear)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 5)
                                        .stroke(isToday && !isPicked ? Color.red.opacity(0.65) : Color.clear, lineWidth: 1.2)
                                )
                            if isDue {
                                Circle()
                                    .fill(isPicked ? Color.white : Color.red)
                                    .frame(width: 5, height: 5)
                                    .padding(3)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 24)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .contentShape(Rectangle())
                }
            }
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Color(NSColor.controlBackgroundColor))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(Color.primary.opacity(0.1), lineWidth: 1)
                )
        )
    }
}
