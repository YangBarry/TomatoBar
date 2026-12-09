import AppKit
import SwiftUI

// MARK: - Reusable Native Segmented Pill Control

struct TBPillSegmentOption<Value: Hashable>: Identifiable {
    let value: Value
    let label: String
    var id: Value { value }
}

struct TBSegmentedPillPicker<Value: Hashable>: View {
    let options: [TBPillSegmentOption<Value>]
    @Binding var selection: Value
    var fontSize: CGFloat = 11.5
    var horizontalPadding: CGFloat = 9
    var height: CGFloat = 25

    @Environment(\.colorScheme) private var colorScheme
    @State private var hoveredValue: Value? = nil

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
        HStack(spacing: 1) {
            ForEach(options) { opt in
                let isSelected = (selection == opt.value)
                let isHovered = (hoveredValue == opt.value)

                Button {
                    selection = opt.value
                } label: {
                    Text(opt.label)
                        .font(.system(size: fontSize, weight: isSelected ? .semibold : .regular))
                        .foregroundColor(isSelected ? .primary : .secondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, horizontalPadding)
                        .frame(maxHeight: .infinity)
                        .background(
                            RoundedRectangle(cornerRadius: 5)
                                .fill(
                                    isSelected
                                        ? selectedFill
                                        : (isHovered ? Color.primary.opacity(0.045) : Color.clear)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 5)
                                        .strokeBorder(isSelected ? selectedStroke : Color.clear, lineWidth: 0.5)
                                )
                                .shadow(
                                    color: isSelected
                                        ? Color.black.opacity(colorScheme == .dark ? 0.24 : 0.08)
                                        : Color.clear,
                                    radius: 1,
                                    x: 0,
                                    y: 0.5
                                )
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 5))
                }
                .buttonStyle(.plain)
                .onHover { over in
                    if over {
                        hoveredValue = opt.value
                    } else if hoveredValue == opt.value {
                        hoveredValue = nil
                    }
                }
            }
        }
        .padding(2)
        .frame(height: height)
        .background(
            RoundedRectangle(cornerRadius: 6.5)
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.065))
        )
    }
}

// MARK: - Formatting Helpers

private enum TBAnalyticsFormat {
    static func heroHours(seconds: Int) -> String {
        if seconds <= 0 { return "0.0h" }
        let hours = Double(seconds) / 3600.0
        if hours >= 10.0 {
            return String(format: "%.1fh", hours)
        }
        return hm(seconds: seconds)
    }

    static func hm(seconds: Int) -> String {
        if seconds <= 0 { return "0m" }
        let totalMins = Int((Double(seconds) / 60.0).rounded())
        let h = totalMins / 60
        let m = totalMins % 60
        if h > 0 && m > 0 {
            return "\(h)h \(m)m"
        } else if h > 0 {
            return "\(h)h"
        } else {
            return "\(max(1, m))m"
        }
    }

    static func shortHours(seconds: Int) -> String {
        let h = Double(seconds) / 3600.0
        return String(format: "%.1fh", h)
    }

    static func minutesDisplay(seconds: Int) -> String {
        guard seconds > 0 else { return "0m" }
        let mins = max(1, Int((Double(seconds) / 60.0).rounded()))
        return "\(mins)m"
    }

    static func signedDelta(seconds: Int) -> String {
        let sign = seconds >= 0 ? "+" : "-"
        let absSecs = abs(seconds)
        if absSecs >= 3600 {
            return String(format: "%@%.1fh", sign, Double(absSecs) / 3600.0)
        }
        let mins = Int((Double(absSecs) / 60.0).rounded())
        return "\(sign)\(mins)m"
    }
}

// MARK: - Card Container

private struct TBAnalyticsCard<Content: View>: View {
    @ViewBuilder let content: () -> Content
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        content()
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .background(
                RoundedRectangle(cornerRadius: 9)
                    .fill(Color(NSColor.controlBackgroundColor))
                    .overlay(
                        RoundedRectangle(cornerRadius: 9)
                            .stroke(
                                Color.primary.opacity(colorScheme == .dark ? 0.11 : 0.08),
                                lineWidth: 1
                            )
                    )
            )
    }
}

// MARK: - Main Analytics Dashboard Body

struct TBAnalyticsDashboardView: View {
    let snapshot: TBAnalyticsSnapshot
    let onJumpToDateInPlanner: (String) -> Void

    @State private var allocationMode: TBAnalyticsAllocationMode = .byLabel
    @State private var labeledOnly: Bool = true

    var body: some View {
        GeometryReader { geo in
            let leftWidth = floor((geo.size.width - 28 - 10) * 0.585)
            let rightWidth = max(260, geo.size.width - 28 - 10 - leftWidth)

            VStack(spacing: 10) {
                // Row 1: 4 Curated Summary Statistics Cards
                TBAnalyticsKPIRowView(snapshot: snapshot)

                // Row 2: Focus Trajectory (58.5%) + Time Allocation (41.5%)
                HStack(spacing: 10) {
                    TBAnalyticsTrajectoryCardView(
                        snapshot: snapshot,
                        onSelectBarDate: onJumpToDateInPlanner
                    )
                    .frame(width: leftWidth)
                    .frame(maxHeight: .infinity)

                    TBAnalyticsAllocationCardView(
                        snapshot: snapshot,
                        mode: $allocationMode,
                        labeledOnly: $labeledOnly
                    )
                    .frame(width: rightWidth)
                    .frame(maxHeight: .infinity)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                // Row 3: Weekly & Circadian Rhythm (58.5%) + Session Depth & Interruptions (41.5%)
                HStack(spacing: 10) {
                    TBAnalyticsRhythmCardView(snapshot: snapshot)
                        .frame(width: leftWidth)
                        .frame(maxHeight: .infinity)

                    TBAnalyticsDepthCardView(snapshot: snapshot)
                        .frame(width: rightWidth)
                        .frame(maxHeight: .infinity)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding(14)
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .background(Color(NSColor.windowBackgroundColor))
    }
}

// MARK: - Row 1: 4 Summary KPI Cards

private struct TBAnalyticsKPIRowView: View {
    let snapshot: TBAnalyticsSnapshot

    private var deltaSubline: String {
        if let delta = snapshot.priorDeltaSeconds, !snapshot.range.comparisonLabel.isEmpty {
            return "\(TBAnalyticsFormat.signedDelta(seconds: delta)) vs \(snapshot.range.comparisonLabel)"
        }
        if let earliest = snapshot.earliestWorkDateStr {
            return "\(snapshot.calendarDays)d since \(TBDateUtil.shortDisplay(earliest))"
        }
        return "No sessions yet"
    }

    private var overtimePercent: Int {
        Int((snapshot.overtimeFraction * 100.0).rounded())
    }

    private var completionPercent: Int {
        Int((snapshot.completionFraction * 100.0).rounded())
    }

    var body: some View {
        HStack(spacing: 10) {
            // Card 1: Total Focus
            TBAnalyticsKPICard(
                title: "Total Focus",
                trailingBadge: "\(snapshot.validSessionCount)x",
                primaryValue: snapshot.totalWorkSeconds > 0
                    ? String(format: "%.1fh", Double(snapshot.totalWorkSeconds) / 3600.0)
                    : "0.0h",
                secondaryText: deltaSubline
            )

            // Card 2: Daily Pace & Consistency
            TBAnalyticsKPICard(
                title: "Daily Pace",
                trailingBadge: "active day",
                primaryValue: TBAnalyticsFormat.hm(seconds: snapshot.activeDayAverageSeconds),
                secondaryText: "\(snapshot.activeDays)/\(snapshot.calendarDays) active (\(TBAnalyticsFormat.hm(seconds: snapshot.calendarDayAverageSeconds))/day)"
            )

            // Card 3: Session Depth & Overtime
            TBAnalyticsKPICard(
                title: "Session Depth",
                trailingBadge: snapshot.validSessionCount > 0
                    ? "P90 \(TBAnalyticsFormat.minutesDisplay(seconds: snapshot.p90SessionSeconds))"
                    : "median",
                primaryValue: snapshot.validSessionCount > 0
                    ? TBAnalyticsFormat.minutesDisplay(seconds: snapshot.medianSessionSeconds)
                    : "0m",
                secondaryText: "\(overtimePercent)% overtime (+\(TBAnalyticsFormat.shortHours(seconds: snapshot.totalOvertimeSeconds)))"
            )

            // Card 4: Completion Rate (Focus Integrity)
            TBAnalyticsKPICard(
                title: "Completion Rate",
                trailingBadge: "\(snapshot.targetMinutes)m target",
                primaryValue: snapshot.totalAttemptedSessions > 0 ? "\(completionPercent)%" : "0%",
                secondaryText: snapshot.abortedSessionCount > 0
                    ? "\(snapshot.abortedSessionCount) aborted (med \(TBAnalyticsFormat.minutesDisplay(seconds: snapshot.medianAbortSeconds)))"
                    : "0 aborted sessions"
            )
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct TBAnalyticsKPICard: View {
    let title: String
    let trailingBadge: String
    let primaryValue: String
    let secondaryText: String

    var body: some View {
        TBAnalyticsCard {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 4) {
                    Text(title)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(trailingBadge)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(.secondary.opacity(0.85))
                        .lineLimit(1)
                }

                Text(primaryValue)
                    .font(.system(size: 21, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundColor(.primary)
                    .lineLimit(1)

                Text(secondaryText)
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Chart 1: Daily / Weekly Focus Trajectory

private let tbTrajectoryBaseRed = Color(red: 0.937, green: 0.267, blue: 0.267)
private let tbTrajectoryOvertimeAmber = Color(red: 0.961, green: 0.620, blue: 0.043)

private struct TBAnalyticsTrajectoryCardView: View {
    let snapshot: TBAnalyticsSnapshot
    let onSelectBarDate: (String) -> Void

    @State private var hoveredBarId: String? = nil

    private var hoveredBar: TBAnalyticsTrajectoryBar? {
        guard let id = hoveredBarId else { return nil }
        return snapshot.bars.first(where: { $0.id == id })
    }

    private var subtitleReadout: String {
        guard let bar = hoveredBar else {
            return snapshot.granularity.defaultHintText
        }
        if bar.totalSeconds == 0 {
            return "\(bar.hoverTitle) · No completed sessions"
        }
        var text = "\(bar.hoverTitle): \(TBAnalyticsFormat.hm(seconds: bar.totalSeconds)) (\(TBAnalyticsFormat.hm(seconds: bar.baseSeconds)) base + \(TBAnalyticsFormat.hm(seconds: bar.overtimeSeconds)) overtime · \(bar.sessionCount)x)"
        if let top = bar.topLabel {
            text += " · \(top)"
        }
        return text
    }

    var body: some View {
        TBAnalyticsCard {
            VStack(alignment: .leading, spacing: 8) {
                // Header
                HStack(spacing: 8) {
                    Text(snapshot.granularity.trajectoryTitle)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.primary)
                        .fixedSize()

                    Text(subtitleReadout)
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Spacer(minLength: 4)

                    HStack(spacing: 10) {
                        if snapshot.averageActiveBarSeconds > 0 {
                            HStack(spacing: 4) {
                                Path { p in
                                    p.move(to: CGPoint(x: 0, y: 4))
                                    p.addLine(to: CGPoint(x: 11, y: 4))
                                }
                                .stroke(
                                    Color.secondary.opacity(0.65),
                                    style: StrokeStyle(lineWidth: 1.2, dash: [3, 2])
                                )
                                .frame(width: 11, height: 8)
                                Text("Avg \(TBAnalyticsFormat.shortHours(seconds: snapshot.averageActiveBarSeconds))\(snapshot.granularity.averageUnitSuffix)")
                                    .monospacedDigit()
                            }
                        }
                        HStack(spacing: 4) {
                            RoundedRectangle(cornerRadius: 2)
                                .fill(tbTrajectoryBaseRed)
                                .frame(width: 8, height: 8)
                            Text("Base")
                        }
                        HStack(spacing: 4) {
                            RoundedRectangle(cornerRadius: 2)
                                .fill(tbTrajectoryOvertimeAmber)
                                .frame(width: 8, height: 8)
                            Text("Overtime")
                        }
                    }
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .fixedSize()
                }

                // Plot Area
                GeometryReader { geo in
                    let tickHeight: CGFloat = 16
                    let plotHeight = max(40, geo.size.height - tickHeight - 4)
                    let maxSecs = max(1, snapshot.maxBarSeconds)
                    let barCount = max(1, snapshot.bars.count)
                    let spacing: CGFloat = barCount > 20 ? 3 : 6
                    let avgFraction = min(0.95, max(0.06, CGFloat(snapshot.averageActiveBarSeconds) / CGFloat(maxSecs)))
                    let avgY = plotHeight * (1.0 - avgFraction)

                    ZStack(alignment: .topLeading) {
                        // Dashed Average Reference Line
                        if snapshot.averageActiveBarSeconds > 0 {
                            Path { path in
                                path.move(to: CGPoint(x: 0, y: avgY))
                                path.addLine(to: CGPoint(x: geo.size.width, y: avgY))
                            }
                            .stroke(
                                Color.secondary.opacity(0.38),
                                style: StrokeStyle(lineWidth: 1, dash: [4, 3])
                            )
                        }

                        // Bars + X-Axis Labels
                        HStack(alignment: .bottom, spacing: spacing) {
                            ForEach(snapshot.bars) { bar in
                                let isHovered = (hoveredBarId == bar.id)
                                let baseH = plotHeight * CGFloat(bar.baseSeconds) / CGFloat(maxSecs)
                                let otH = plotHeight * CGFloat(bar.overtimeSeconds) / CGFloat(maxSecs)

                                VStack(spacing: 4) {
                                    VStack(spacing: 0) {
                                        Spacer(minLength: 0)
                                        if bar.totalSeconds > 0 {
                                            VStack(spacing: 0) {
                                                if otH > 0.5 {
                                                    Rectangle()
                                                        .fill(tbTrajectoryOvertimeAmber)
                                                        .frame(height: max(1, otH))
                                                }
                                                if baseH > 0.5 {
                                                    Rectangle()
                                                        .fill(tbTrajectoryBaseRed)
                                                        .frame(height: max(1, baseH))
                                                }
                                            }
                                            .frame(maxWidth: 30)
                                            .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                                            .opacity(isHovered ? 0.80 : 1.0)
                                        } else {
                                            RoundedRectangle(cornerRadius: 1)
                                                .fill(Color.primary.opacity(isHovered ? 0.25 : 0.10))
                                                .frame(maxWidth: 30)
                                                .frame(height: 2)
                                        }
                                    }
                                    .frame(height: plotHeight)

                                    ZStack {
                                        if !bar.axisTick.isEmpty {
                                            Text(bar.axisTick)
                                                .font(.system(size: 10.5, design: .monospaced))
                                                .foregroundColor(.secondary)
                                                .fixedSize()
                                        }
                                    }
                                    .frame(height: tickHeight)
                                }
                                .frame(maxWidth: .infinity)
                                .contentShape(Rectangle())
                                .onHover { over in
                                    if over {
                                        hoveredBarId = bar.id
                                    } else if hoveredBarId == bar.id {
                                        hoveredBarId = nil
                                    }
                                }
                                .onTapGesture {
                                    onSelectBarDate(bar.jumpDate)
                                }
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

// MARK: - Chart 2: Time Allocation (By Label | Top Tasks)

private struct TBAnalyticsAllocationCardView: View {
    let snapshot: TBAnalyticsSnapshot
    @Binding var mode: TBAnalyticsAllocationMode
    @Binding var labeledOnly: Bool

    @State private var freeBtnHovered = false
    @State private var hoveredRowId: String? = nil

    private let modeOptions: [TBPillSegmentOption<TBAnalyticsAllocationMode>] = [
        TBPillSegmentOption(value: .byLabel, label: "By Label"),
        TBPillSegmentOption(value: .topTasks, label: "Top Tasks")
    ]

    private var effectiveExcludeFree: Bool {
        labeledOnly && snapshot.hasLabeledSessions
    }

    private var activeRows: [TBAnalyticsAllocationRow] {
        switch mode {
        case .byLabel:
            return effectiveExcludeFree ? snapshot.labelsLabeledOnly : snapshot.labelsAll
        case .topTasks:
            return effectiveExcludeFree ? snapshot.tasksLabeledOnly : snapshot.tasksAll
        }
    }

    private var footerText: String {
        if snapshot.totalWorkSeconds == 0 {
            return "No focus time recorded in this window"
        }
        if !snapshot.hasLabeledSessions {
            return "All \(TBAnalyticsFormat.hm(seconds: snapshot.freeFocusSeconds)) in Free Focus (assign tasks to track labels)"
        }
        if effectiveExcludeFree {
            return "Labeled: \(TBAnalyticsFormat.hm(seconds: snapshot.labeledTotalSeconds)) · Free Focus: \(TBAnalyticsFormat.hm(seconds: snapshot.freeFocusSeconds)) (excluded)"
        }
        return "Total allocated: \(TBAnalyticsFormat.hm(seconds: snapshot.totalWorkSeconds)) (incl. Free Focus)"
    }

    var body: some View {
        TBAnalyticsCard {
            VStack(alignment: .leading, spacing: 8) {
                // Header: matches all 3 sibling cards with bold title on left, controls on right
                HStack(spacing: 6) {
                    Text("Time Allocation")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.primary)
                        .fixedSize()

                    Spacer(minLength: 4)

                    if snapshot.hasLabeledSessions && snapshot.freeFocusSeconds > 0 {
                        Button {
                            labeledOnly.toggle()
                        } label: {
                            Text(labeledOnly ? "Labeled Only" : "Incl. Free")
                                .font(.system(size: 10.5, weight: labeledOnly ? .medium : .regular))
                                .foregroundColor(labeledOnly ? .primary : .secondary)
                                .padding(.horizontal, 7)
                                .frame(height: 22)
                                .background(
                                    RoundedRectangle(cornerRadius: 5.5)
                                        .fill(Color.primary.opacity(freeBtnHovered ? 0.09 : (labeledOnly ? 0.055 : 0.025)))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 5.5)
                                                .stroke(Color.primary.opacity(0.10), lineWidth: 0.75)
                                        )
                                )
                        }
                        .buttonStyle(.plain)
                        .onHover { freeBtnHovered = $0 }
                        .help("Toggle whether unassigned Free Focus sessions are included in percentages")
                    }

                    TBSegmentedPillPicker(
                        options: modeOptions,
                        selection: $mode,
                        fontSize: 11,
                        horizontalPadding: 7.5,
                        height: 22
                    )
                }

                // Stacked composition bar + top-aligned structured rows
                GeometryReader { geo in
                    let isSpacious = geo.size.height >= 165
                    let rowPitch: CGFloat = isSpacious ? 44 : 33
                    let stripAllowance: CGFloat = activeRows.isEmpty ? 0 : 21
                    let maxVisibleRows = max(3, min(6, Int((geo.size.height - stripAllowance + 6) / rowPitch)))
                    let rows = Array(activeRows.prefix(maxVisibleRows))
                    let maxFraction = max(0.01, rows.map(\.fraction).max() ?? 1.0)

                    if rows.isEmpty {
                        VStack {
                            Spacer()
                            Text("No focus sessions in this range")
                                .font(.system(size: 12))
                                .foregroundColor(.secondary)
                            Spacer()
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        VStack(alignment: .leading, spacing: isSpacious ? 8 : 5) {
                            // 100% Part-to-Whole Stacked Composition Strip
                            TBAnalyticsStackedAllocationStrip(
                                rows: activeRows,
                                hoveredRowId: $hoveredRowId
                            )
                            .frame(height: 13)

                            // Top-aligned structured rows
                            VStack(alignment: .leading, spacing: isSpacious ? 6 : 4) {
                                ForEach(rows) { row in
                                    TBAnalyticsAllocationRowView(
                                        row: row,
                                        maxFraction: maxFraction,
                                        isCompact: !isSpacious,
                                        isHighlighted: hoveredRowId == row.id,
                                        isDimmed: hoveredRowId != nil && hoveredRowId != row.id
                                    )
                                    .onHover { over in
                                        if over {
                                            hoveredRowId = row.id
                                        } else if hoveredRowId == row.id {
                                            hoveredRowId = nil
                                        }
                                    }
                                }
                            }

                            Spacer(minLength: 0)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                // Footer summary
                Divider().opacity(0.45)
                Text(footerText)
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
    }
}

private struct TBAnalyticsStackedAllocationStrip: View {
    let rows: [TBAnalyticsAllocationRow]
    @Binding var hoveredRowId: String?

    var body: some View {
        GeometryReader { geo in
            let visible = rows.filter { $0.fraction > 0.005 }
            let gap: CGFloat = visible.count > 1 ? 2 : 0
            let totalGap = gap * CGFloat(max(0, visible.count - 1))
            let usableW = max(10, geo.size.width - totalGap)
            let sumFrac = max(0.001, visible.reduce(0.0) { $0 + $1.fraction })

            HStack(spacing: gap) {
                ForEach(visible) { row in
                    let segW = max(4, usableW * CGFloat(row.fraction / sumFrac))
                    let isDimmed = (hoveredRowId != nil && hoveredRowId != row.id)

                    Rectangle()
                        .fill(TBAnalyticsPalette.color(for: row))
                        .opacity(isDimmed ? 0.42 : 1.0)
                        .frame(width: segW)
                        .contentShape(Rectangle())
                        .onHover { over in
                            if over {
                                hoveredRowId = row.id
                            } else if hoveredRowId == row.id {
                                hoveredRowId = nil
                            }
                        }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
        }
    }
}

private struct TBAnalyticsAllocationRowView: View {
    let row: TBAnalyticsAllocationRow
    let maxFraction: Double
    let isCompact: Bool
    let isHighlighted: Bool
    let isDimmed: Bool

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let barColor = TBAnalyticsPalette.color(for: row)
        let pct = Int((row.fraction * 100.0).rounded())
        let relativeFill = min(1.0, max(0.0, CGFloat(row.fraction / max(0.01, maxFraction))))
        let rowBgOpacity: Double = isHighlighted
            ? (colorScheme == .dark ? 0.08 : 0.05)
            : (colorScheme == .dark ? 0.04 : 0.024)

        VStack(alignment: .leading, spacing: isCompact ? 3.5 : 5) {
            HStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 2.5)
                    .fill(barColor)
                    .frame(width: 8, height: 8)

                if row.isDone {
                    Text("✓")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.green)
                }

                Text(row.title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Text("\(row.sessionCount)x")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundColor(.secondary)
                    .fixedSize()

                if let sub = row.subtitle, !sub.isEmpty, sub != row.title {
                    Text("· \(sub)")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary.opacity(0.85))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                Spacer(minLength: 6)

                Text(TBAnalyticsFormat.hm(seconds: row.seconds))
                    .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                    .foregroundColor(.primary)
                    .fixedSize()

                Text("\(pct)%")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(.secondary)
                    .frame(width: 32, alignment: .trailing)
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(colorScheme == .dark ? 0.09 : 0.06))
                    Capsule()
                        .fill(barColor)
                        .frame(width: max(5, geo.size.width * relativeFill))
                }
            }
            .frame(height: isCompact ? 5 : 6)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, isCompact ? 4 : 6)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.primary.opacity(rowBgOpacity))
        )
        .opacity(isDimmed ? 0.58 : 1.0)
        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

// MARK: - Chart 3: Weekly & Circadian Focus Rhythm (7x24 Matrix + Marginals)

private struct TBAnalyticsRhythmCardView: View {
    let snapshot: TBAnalyticsSnapshot

    @Environment(\.colorScheme) private var colorScheme
    @State private var hoveredCell: (row: Int, hour: Int)? = nil

    private let weekdayNames = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
    private let labeledHours: Set<Int> = [0, 6, 9, 12, 15, 18, 21]

    private var headerReadout: String {
        if let cell = hoveredCell,
           cell.row >= 0, cell.row < 7,
           cell.hour >= 0, cell.hour < 24 {
            let secs = snapshot.matrixSeconds[cell.row][cell.hour]
            let hrTotal = snapshot.hourTotals[cell.hour]
            let hStr = String(format: "%02d:00", cell.hour)
            return "\(weekdayNames[cell.row]) \(hStr) · \(TBAnalyticsFormat.hm(seconds: secs)) (\(TBAnalyticsFormat.hm(seconds: hrTotal)) total at \(hStr))"
        }
        return "Top: 24h profile · Right: weekday total"
    }

    var body: some View {
        TBAnalyticsCard {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Text("Weekly & Circadian Rhythm")
                        .font(.system(size: 12, weight: .semibold))
                        .fixedSize()
                    Spacer(minLength: 4)
                    Text(headerReadout)
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                GeometryReader { geo in
                    let leftLabelW: CGFloat = 30
                    let rightTotalW: CGFloat = 42
                    let colGap: CGFloat = 2
                    let rowGap: CGFloat = 2.5
                    let topProfileH: CGFloat = 18
                    let bottomTickH: CGFloat = 14
                    let gridAvailH = max(70, geo.size.height - topProfileH - bottomTickH - 8)
                    let cellH = max(9, floor((gridAvailH - rowGap * 6) / 7))

                    VStack(alignment: .leading, spacing: 3) {
                        // Top 24h marginal profile bars
                        HStack(alignment: .bottom, spacing: 4) {
                            Text("24h")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundColor(.secondary)
                                .frame(width: leftLabelW, alignment: .leading)

                            HStack(alignment: .bottom, spacing: colGap) {
                                ForEach(0..<24, id: \.self) { hr in
                                    let val = snapshot.hourTotals[hr]
                                    let maxHr = max(1, snapshot.maxHourSeconds)
                                    let barH = val > 0
                                        ? max(3, topProfileH * CGFloat(val) / CGFloat(maxHr))
                                        : 0
                                    VStack(spacing: 0) {
                                        Spacer(minLength: 0)
                                        if barH > 0 {
                                            RoundedRectangle(cornerRadius: 1.5)
                                                .fill(tbTrajectoryBaseRed.opacity(0.78))
                                                .frame(height: barH)
                                        } else {
                                            Rectangle()
                                                .fill(Color.clear)
                                                .frame(height: 1)
                                        }
                                    }
                                    .frame(maxWidth: .infinity, maxHeight: topProfileH)
                                }
                            }

                            Spacer().frame(width: rightTotalW)
                        }
                        .frame(height: topProfileH)

                        // 7 Weekday rows x 24 Clock hours
                        VStack(spacing: rowGap) {
                            ForEach(0..<7, id: \.self) { rIdx in
                                HStack(spacing: 4) {
                                    Text(weekdayNames[rIdx])
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundColor(.secondary)
                                        .frame(width: leftLabelW, alignment: .leading)

                                    HStack(spacing: colGap) {
                                        ForEach(0..<24, id: \.self) { hr in
                                            let val = snapshot.matrixSeconds[rIdx][hr]
                                            let isHovered = (hoveredCell?.row == rIdx && hoveredCell?.hour == hr)
                                            let fill = cellFillColor(seconds: val, maxSeconds: snapshot.maxCellSeconds)

                                            RoundedRectangle(cornerRadius: 2.5)
                                                .fill(fill)
                                                .overlay(
                                                    RoundedRectangle(cornerRadius: 2.5)
                                                        .stroke(
                                                            isHovered
                                                                ? Color.primary.opacity(0.55)
                                                                : (val == 0 ? Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.06) : Color.clear),
                                                            lineWidth: isHovered ? 1 : 0.5
                                                        )
                                                )
                                                .frame(maxWidth: .infinity)
                                                .frame(height: cellH)
                                                .contentShape(Rectangle())
                                                .onHover { over in
                                                    if over {
                                                        hoveredCell = (rIdx, hr)
                                                    } else if hoveredCell?.row == rIdx && hoveredCell?.hour == hr {
                                                        hoveredCell = nil
                                                    }
                                                }
                                        }
                                    }

                                    Text(TBAnalyticsFormat.shortHours(seconds: snapshot.weekdayTotals[rIdx]))
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundColor(.secondary)
                                        .frame(width: rightTotalW, alignment: .trailing)
                                }
                            }
                        }

                        // Bottom clock hour labels
                        HStack(spacing: 4) {
                            Spacer().frame(width: leftLabelW)

                            HStack(spacing: colGap) {
                                ForEach(0..<24, id: \.self) { hr in
                                    ZStack(alignment: .leading) {
                                        if labeledHours.contains(hr) {
                                            Text(String(format: "%02d", hr))
                                                .font(.system(size: 10, design: .monospaced))
                                                .foregroundColor(.secondary)
                                                .fixedSize()
                                        }
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }

                            Spacer().frame(width: rightTotalW)
                        }
                        .frame(height: bottomTickH)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func cellFillColor(seconds: Int, maxSeconds: Int) -> Color {
        guard seconds > 0, maxSeconds > 0 else {
            return Color.primary.opacity(colorScheme == .dark ? 0.04 : 0.025)
        }
        let ratio = min(1.0, max(0.0, Double(seconds) / Double(maxSeconds)))
        let alpha = 0.22 + 0.78 * pow(ratio, 0.75)
        return tbTrajectoryBaseRed.opacity(alpha)
    }
}

// MARK: - Chart 4: Session Depth & Interruption Profile

private struct TBAnalyticsDepthCardView: View {
    let snapshot: TBAnalyticsSnapshot

    @State private var hoveredBinId: String? = nil

    private var abortSummaryText: String {
        guard snapshot.abortedSessionCount > 0 else {
            return "None"
        }
        let lockPct = snapshot.screenLockAbortPercent
        return "\(lockPct)% lock · \(max(0, 100 - lockPct))% stop"
    }

    var body: some View {
        TBAnalyticsCard {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text("Session Depth & Interruptions")
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text("Target \(snapshot.targetMinutes)m")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(.secondary)
                }

                // 6-bin vertical histogram with target threshold divider between bin 1 and bin 2
                GeometryReader { geo in
                    let countLabelH: CGFloat = 15
                    let binLabelH: CGFloat = 15
                    let barAreaH = max(36, geo.size.height - countLabelH - binLabelH - 8)
                    let maxCnt = max(1, snapshot.maxBinCount)
                    let totalAttempts = max(1, snapshot.totalAttemptedSessions)

                    HStack(alignment: .bottom, spacing: 6) {
                        ForEach(Array(snapshot.durationBins.enumerated()), id: \.element.id) { idx, bin in
                            if idx == 2 {
                                // Vertical dashed threshold divider at Target minutes
                                VStack(spacing: 0) {
                                    Path { path in
                                        path.move(to: CGPoint(x: 0.5, y: 0))
                                        path.addLine(to: CGPoint(x: 0.5, y: geo.size.height - 2))
                                    }
                                    .stroke(
                                        tbTrajectoryBaseRed.opacity(0.60),
                                        style: StrokeStyle(lineWidth: 1, dash: [3, 3])
                                    )
                                }
                                .frame(width: 2, height: geo.size.height)
                            }

                            let isHovered = (hoveredBinId == bin.id)
                            let barH = bin.count > 0
                                ? max(4, barAreaH * CGFloat(bin.count) / CGFloat(maxCnt))
                                : 2
                            let barColor: Color = bin.isAborted
                                ? Color.secondary.opacity(0.45)
                                : (bin.isExtendedFlow ? tbTrajectoryOvertimeAmber : tbTrajectoryBaseRed)
                            let sharePct = Int((Double(bin.count) / Double(totalAttempts) * 100.0).rounded())

                            VStack(spacing: 4) {
                                Text(isHovered && snapshot.totalAttemptedSessions > 0 ? "\(sharePct)%" : "\(bin.count)")
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundColor(isHovered ? .primary : .secondary)
                                    .lineLimit(1)
                                    .frame(height: countLabelH)

                                VStack(spacing: 0) {
                                    Spacer(minLength: 0)
                                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                                        .fill(bin.count > 0 ? barColor : Color.primary.opacity(0.08))
                                        .frame(height: barH)
                                        .opacity(isHovered ? 0.82 : 1.0)
                                }
                                .frame(height: barAreaH)

                                Text(bin.label)
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.85)
                                    .frame(height: binLabelH)
                            }
                            .frame(maxWidth: .infinity)
                            .contentShape(Rectangle())
                            .onHover { over in
                                if over {
                                    hoveredBinId = bin.id
                                } else if hoveredBinId == bin.id {
                                    hoveredBinId = nil
                                }
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                // Micro-habits footer
                Divider().opacity(0.45)
                HStack(spacing: 8) {
                    HStack(spacing: 4) {
                        Text("First focus:")
                            .foregroundColor(.secondary)
                        Text(snapshot.medianFirstFocusTime.map { "\($0) med" } ?? "n/a")
                            .fontWeight(.medium)
                            .foregroundColor(.primary)
                    }
                    Spacer(minLength: 4)
                    HStack(spacing: 4) {
                        Text("Aborts:")
                            .foregroundColor(.secondary)
                        Text(abortSummaryText)
                            .fontWeight(.medium)
                            .foregroundColor(.primary)
                    }
                }
                .font(.system(size: 11, design: .monospaced))
                .lineLimit(1)
            }
        }
    }
}
