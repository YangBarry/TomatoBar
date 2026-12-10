# TomatoBar

A native macOS menu bar Pomodoro timer, monthly task planner, offline Chinese–English dictionary, focus audio player, and plain-text session logger. Built for macOS 13+ as a custom edition of [ivoronin/TomatoBar](https://github.com/ivoronin/TomatoBar).

## Features

### 1. Pomodoro Timer & Overtime Count-Up
- **Customizable Intervals**: Defaults to 30-minute focus, 5-minute short rest, and 15-minute long rest (4 intervals per set), all adjustable under **Settings › Timer**.
- **Overtime Count-Up**: When a focus countdown reaches `00:00`, TomatoBar chimes once and continues counting up in overtime (`+00:01`, `+00:02`, ...) while keeping your focus audio playing until you start a break or stop to idle.
- **Workflow Controls**: Configurable **Continue counting in overtime**, **Abort focus on screen lock**, **Stop after break**, **Show timer in menu bar**, **Launch at login**, global keyboard shortcuts (**Shortcut** for timer start/stop, **Open Planner**, and optional **Open Lexi**), and `tomatobar://` URL scheme support (`startstop`, `startrest`, `stop`, `planner`, `analytics`, `lexi`).

### 2. Menu Bar Popover (`Today` | `Calendar` | `Lexi` | `Stats` | `Settings`)
- **Active Task Picker & Header Actions**: Switch between `Free Focus` and any active scheduled or pending task directly from the popover header, click the audio badge to jump to **Settings › Audio**, or open the full Planner window with **Planner** (`⌘D`).
- **Today**: Check off today's tasks, set the active focus task, drag to reorder, quick-add tasks, inline rename, and triage unfinished tasks carried over from yesterday.
- **Calendar**: Pure read-only monthly calendar for quick date and weekday lookup, featuring centered `< Month Year >` controls and a **Today** button.
- **Lexi**: Built-in offline bilingual Chinese–English dictionary powered by macOS `DictionaryServices` (zero API keys, zero network calls). Automatically detects `EN → ZH` and `ZH → EN` direction, guards against pinyin false matches, strips inline pinyin, formats multi-sense entries cleanly, and preserves your last lookup across tab switches. Enable "Simplified Chinese – English" in macOS Dictionary.app for full bilingual definitions.
- **Stats**: Live today focus total, per-task breakdown bars, recent daily history, and quick **Copy Path** / **Open Folder** / **Analytics** actions.
- **Settings**: Unified scrollable panel combining **Timer** intervals, **Audio** controls, **Visible Tabs** (show/hide checkboxes and drag-and-drop reordering for `Today`, `Calendar`, `Lexi`, and `Stats`, with `Settings` pinned rightmost and one-click `Reset`), **Shortcuts**, and **General** toggles.

### 3. Monthly Planner & Analytics Window
A native macOS window (`min 980×600`) featuring an anchored top-right **`Planner` (`⌘1`) | `Analytics` (`⌘2`)** switcher alongside live mini timer controls:
- **Left Sidebar (`Pending` & `Upcoming`)**:
  - Unscheduled tasks grouped under always-expanded, drag-reorderable custom labels (empty labels automatically hidden), featuring top and per-label `+` quick add, label-preserving unschedule drops from the calendar, and label management.
  - 60-day **Upcoming** list of deadlines and multi-day events; click any item to jump to that date.
- **Center Monthly Calendar**:
  - Minimalist, border-only chips on clean day cells: amber for active TODOs, red for `Due` deadlines, green for completed items, and blue (without a checkbox) for events.
  - Direct 1-click completion checkboxes and a hover floating `+` quick-add button inside calendar day cells.
  - Full drag-and-drop across Pending, calendar dates, deadlines, and multi-day events, plus cross-day hover highlighting for multi-day items.
- **Right Inspector (`Schedule` & `Focus Log`)**:
  - Clean, divider-separated daily **Schedule** displaying standalone deadlines, events, and drag-reorderable tasks.
  - **Focus Log** with per-task duration bars and individual session history supporting retroactive task re-attribution.
- **Analytics Dashboard (`7D` | `30D` | `90D` | `All`)**:
  - **Summary Cards**: **Total Focus** (with period-over-period delta), **Daily Pace** (active-day average and active-day consistency), **Session Depth** (outlier-resistant median, P90, and overtime share), and **Completion Rate** (target completion and median abort timing).
  - **Focus Trajectory**: Stacked **Base** + **Overtime** daily/weekly bars with an active-period average line, hover breakdown, and 1-click jump to any day in **Planner**.
  - **Time Allocation**: Ranked horizontal bars for **By Label** and **Top Tasks** (live-resolved against current task titles and labels) with a **Labeled Only** / **Incl. Free** toggle.
  - **Weekly & Circadian Rhythm**: `Mon–Sun × 24h` focus heatmap splitting cross-midnight sessions across exact clock hours, paired with 24-hour and weekday marginal totals.
  - **Session Depth & Interruptions**: Target-split duration distribution (`<15m` to `60m+`), median first-focus start time, and screen-lock vs. manual-stop abort breakdown (silently excluding `>4h` runaway auto-lock anomalies).
- **Fast Editing & Task Properties**:
  - Instant single-click inline rename on item titles with click-outside commit.
  - Double-click any row to open the full editor with **Label**, multi-date schedule, **Deadline**, **Link**, and multiline **Note** fields.
  - Keyboard shortcuts: `⌘1` / `⌘2` (Planner / Analytics), `⌘N` (new task/event), `⌘[` / `⌘]` (previous/next month), `⌘T` (jump to today).

### 4. Built-in Focus Audio
- **Academic Brown Noise (Default)**: Real-time synthesized stereo Brownian noise with warm dual-stage low-pass shaping, or load your own local `.mp3` / `.wav` / `.m4a` file.
- **Lofi Radio**: Supports either **Apple Music** (plays and pauses your Lofi Girl playlist via AppleScript) or **Offline** local tracks stored in `~/.tomatobar/lofi/`.
- **Apple Music Focus Reminder**: Monitors Apple Music playback and sends an actionable notification (**Start Focus** / **Pause Music**) whenever music plays outside an active focus session, with one 5-minute follow-up if playback continues and an automatic check when a break ends.
- Starts and stops automatically with focus sessions (or set to **Off**), and pauses cleanly on app exit.

### 5. Plain-Text Local Persistence & Multi-Device Sync (`~/.tomatobar/` or Custom Folder)
All planner data and focus logs are stored as human- and AI-readable plain-text files using background coalesced atomic writes (flushed cleanly on quit), and can be pointed to any synced folder (such as Nutstore / iCloud Drive) under **Settings › General › Data Folder**:
- `planner.json`: Tasks (title, scheduled dates, deadline, label, link, note, completion status, `updated_at`), custom label order, multi-day events, and deletion tombstones supporting automatic task-level Last-Write-Wins merge across devices (including automatic Nutstore conflict copy recovery).
- `sessions_<device>.jsonl` (plus legacy `sessions.jsonl`) & `sessions.csv`: Per-device single-writer focus/rest session shards merged by `UUID` and `updated_at` on read, eliminating cross-device log append conflicts (preserved permanently).
- `daily_summary.json`: Daily aggregated totals and per-task breakdowns (updated only on local session writes so idle devices never overwrite synced files on wake or midnight rollover).
- Directory watching (`DispatchSource`) plus wake, focus, and popover-open checks automatically hot-reload external sync updates without restarting the app.
- `events.jsonl`: Local-only raw timer state machine transition log stored under `~/Library/Application Support/TomatoBar/` (automatically trimmed at startup when over 512 KB) to avoid unnecessary cloud sync churn.

Set the `TOMATOBAR_DATA_DIR` environment variable to point TomatoBar to an isolated directory when testing.

### 6. Engineering & Footprint
- **Lightweight App Bundle (~4.4 MB)**: Built-in sound effects use 16-bit Apple Lossless (`.caf`) compression, and Release builds apply `-dead_strip` and local symbol stripping while excluding legacy macOS 10.14 login-item archives (macOS 13+ uses `SMAppService`).
- **Low Memory Footprint (~23 MB idle)**: Lazy Popover, `AVAudioPlayer`, and `DictionaryServices` initialization (retaining only the target bilingual dictionary), idle audio buffer release with offline playback-position resume, and full SwiftUI/CoreAnimation teardown whenever the Planner window closes.
- **Smooth UI & `O(1)` Queries**: Decoupled 1 Hz `TBTimerTicker` leaf views, cell-local hover state on the monthly calendar grid, cached calendar grids and link checks, and `O(1)` in-memory date, task, and session indexes.

## Requirements & Building from Source

- **macOS 13.0+**
- **Xcode Command Line Tools** (Swift 5.9+; no full `Xcode.app` installation required)

```bash
git clone https://github.com/YangBarry/TomatoBar.git
cd TomatoBar

# Build release binary only (does not modify /Applications)
swift build -c release

# Build, strip, ad-hoc codesign, and install to /Applications/TomatoBar.app
# Pass --keep-local to also retain ./TomatoBar.app in the repo directory
./build-app.sh
open -a /Applications/TomatoBar.app
```

## Credits

Built on top of [ivoronin/TomatoBar](https://github.com/ivoronin/TomatoBar).
