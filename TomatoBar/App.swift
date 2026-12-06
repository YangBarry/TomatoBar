import AppKit
import SwiftUI
import LaunchAtLogin

extension NSImage.Name {
    static let idle = Self("BarIconIdle")
    static let work = Self("BarIconWork")
    static let shortRest = Self("BarIconShortRest")
    static let longRest = Self("BarIconLongRest")
}

private let digitFont = NSFont.monospacedDigitSystemFont(ofSize: 0, weight: .regular)
private let statusBarTitleAttributes: [NSAttributedString.Key: Any] = {
    let paragraphStyle = NSMutableParagraphStyle()
    paragraphStyle.lineHeightMultiple = 0.9
    paragraphStyle.alignment = .center
    return [
        .font: digitFont,
        .paragraphStyle: paragraphStyle
    ]
}()

@main
struct TBApp: App {
    @NSApplicationDelegateAdaptor(TBStatusItem.self) var appDelegate

    init() {
        TBStatusItem.shared = appDelegate
        LaunchAtLogin.migrateIfNeeded()
        logger.append(event: TBLogEventAppStart())
    }

    var body: some Scene {
        Settings {}
    }
}

class TBStatusItem: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var popover = NSPopover()
    private var statusBarItem: NSStatusItem?
    private var plannerWindow: NSWindow?
    private var lastDisplayedTitle: String? = "__unset__"
    private var iconCache: [NSImage.Name: NSImage] = [:]
    public let timer = TBTimer()
    public let popoverNav = TBPopoverNavigation()
    public let lexiStore = TBLexiStore()
    static var shared: TBStatusItem!

    var isAnyUIVisible: Bool {
        popover.isShown || (plannerWindow?.isVisible == true)
    }

    func applicationDidFinishLaunching(_: Notification) {
        setupMainMenu()

        popover.behavior = .transient

        statusBarItem = NSStatusBar.system.statusItem(
            withLength: NSStatusItem.variableLength
        )
        statusBarItem?.button?.imagePosition = .imageLeft
        setIcon(name: .idle)
        statusBarItem?.button?.action = #selector(TBStatusItem.togglePopover(_:))
    }

    func applicationWillTerminate(_: Notification) {
        plannerStore.flushPendingSave()
        logger.flush()
    }

    private func ensurePopoverLoaded() {
        guard popover.contentViewController == nil else { return }
        let view = TBPopoverView(
            timer: timer,
            planner: plannerStore,
            nav: popoverNav,
            lexi: lexiStore
        )
        let vc = NSViewController()
        vc.view = NSHostingView(rootView: view)
        popover.contentViewController = vc
    }

    /// Standard App/Edit/Window menu so Cmd+C/V/X/A/Z/W work inside TextFields for LSUIElement apps.
    private func setupMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Quit TomatoBar", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        let windowMenuItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)

        NSApp.mainMenu = mainMenu
    }

    func setTitle(title: String?) {
        guard title != lastDisplayedTitle else { return }
        lastDisplayedTitle = title

        let attributedTitle = NSAttributedString(
            string: title != nil ? " \(title!)" : "",
            attributes: statusBarTitleAttributes
        )
        statusBarItem?.button?.attributedTitle = attributedTitle
    }

    func setIcon(name: NSImage.Name) {
        if let cached = iconCache[name] {
            statusBarItem?.button?.image = cached
            return
        }
        if let img = NSImage(named: name) {
            img.isTemplate = true
            img.size = NSSize(width: 16, height: 16)
            iconCache[name] = img
            statusBarItem?.button?.image = img
            return
        }
        if let url = Bundle.main.url(forResource: name, withExtension: "png"),
           let img = NSImage(contentsOf: url) {
            img.isTemplate = true
            img.size = NSSize(width: 16, height: 16)
            iconCache[name] = img
            statusBarItem?.button?.image = img
            return
        }
    }

    func updatePopoverSize(for tab: TBPopoverTab, async: Bool = true) {
        let apply = { [weak self] in
            guard let self, let view = self.popover.contentViewController?.view else { return }
            view.layoutSubtreeIfNeeded()
            let fittedHeight = max(420, ceil(view.fittingSize.height))
            self.popover.contentSize = NSSize(width: 368, height: fittedHeight)
        }
        if async {
            DispatchQueue.main.async(execute: apply)
        } else {
            apply()
        }
    }

    func showPopover(_: AnyObject?) {
        ensurePopoverLoaded()
        plannerStore.refreshTodayDate()
        plannerStore.syncFromDiskIfNeeded()
        logger.recomputeStatsIfDayChanged()
        logger.reloadSessionsIfChanged()
        timer.syncDisplayState()
        popoverNav.ensureValidActiveTab()
        updatePopoverSize(for: popoverNav.activeTab, async: false)
        if let button = statusBarItem?.button {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: NSRectEdge.minY)
            NSApp.activate(ignoringOtherApps: true)
            popover.contentViewController?.view.window?.makeKey()
            if popoverNav.activeTab == .lexi {
                lexiStore.requestFocus()
            }
        }
    }

    func showLexiPopover() {
        guard popoverNav.showTabLexi else { return }
        popoverNav.activeTab = .lexi
        lexiStore.requestFocus()
        showPopover(nil)
    }

    func toggleLexiPopover() {
        guard popoverNav.showTabLexi else { return }
        if popover.isShown && popoverNav.activeTab == .lexi && NSApp.isActive {
            closePopover(nil)
        } else {
            showLexiPopover()
        }
    }

    func closePopover(_ sender: AnyObject?) {
        popover.performClose(sender)
    }

    @objc func togglePopover(_ sender: AnyObject?) {
        if popover.isShown {
            closePopover(sender)
        } else {
            showPopover(sender)
        }
    }

    func showPlannerWindow() {
        plannerStore.refreshTodayDate()
        plannerStore.syncFromDiskIfNeeded()
        logger.recomputeStatsIfDayChanged()
        logger.reloadSessionsIfChanged()
        timer.syncDisplayState()
        closePopover(nil)
        if plannerWindow == nil {
            let rootView = TBPlannerWindowView(timer: timer, planner: plannerStore)
            let hosting = NSHostingController(rootView: rootView)
            let window = NSWindow(contentViewController: hosting)
            window.title = "TomatoBar"
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            window.minSize = NSSize(width: 980, height: 600)
            window.setContentSize(NSSize(width: 1120, height: 720))
            window.center()
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.setFrameAutosaveName("TBPlannerWindow")
            plannerWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        plannerWindow?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        guard let closingWindow = notification.object as? NSWindow,
              closingWindow === plannerWindow else { return }
        closingWindow.saveFrame(usingName: "TBPlannerWindow")
        closingWindow.contentViewController = nil
        plannerWindow = nil
    }

    func closePlannerWindow() {
        plannerWindow?.close()
    }

    func togglePlannerWindow() {
        if let win = plannerWindow, win.isVisible && win.isKeyWindow {
            closePlannerWindow()
        } else {
            showPlannerWindow()
        }
    }

    func chooseCustomDataDirectory() {
        let prevBehavior = popover.behavior
        popover.behavior = .applicationDefined
        defer {
            popover.behavior = prevBehavior
        }

        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.title = "Choose TomatoBar Data Folder"
        panel.prompt = "Use Folder"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = logger.dataDirectoryURL

        if panel.runModal() == .OK, let url = panel.url {
            applyDataDirectorySelection(url)
        }
    }

    func applyDataDirectorySelection(_ url: URL?) {
        let defaultURL = TBStorageConfig.defaultDataDirectoryURL().standardizedFileURL
        let targetURL = (url ?? defaultURL).standardizedFileURL
        let isDefault = (targetURL.path == defaultURL.path)

        if isDefault {
            UserDefaults.standard.removeObject(forKey: TBStorageConfig.customDataDirDefaultsKey)
        } else {
            UserDefaults.standard.set(targetURL.path, forKey: TBStorageConfig.customDataDirDefaultsKey)
        }

        guard targetURL.path != logger.dataDirectoryURL.standardizedFileURL.path
                || targetURL.path != plannerStore.dataDirectoryURL.standardizedFileURL.path else {
            return
        }

        let targetHasData = TBStorageConfig.directoryContainsSyncData(targetURL)
        plannerStore.switchDataDirectory(to: targetURL, seedFromCurrentIfEmpty: !targetHasData)
        logger.switchDataDirectory(to: targetURL, seedFromCurrentIfEmpty: !targetHasData)
    }
}
