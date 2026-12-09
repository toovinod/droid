import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var window: NSWindow?
    private var session: TerminalSession?
    private var terminal: TerminalView?
    private var picker: ThemePicker?
    private lazy var themes = ThemeChoice.catalog(
        in: Bundle.main.resourceURL?.appendingPathComponent("Themes/ghostty", isDirectory: true)
    )
    private var selectedTheme = ThemeChoice.droid

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMenus()
        let bounds = NSRect(x: 0, y: 0, width: 820, height: 510)
        guard let session = TerminalSession(rows: 24, cols: 80, directory: NSHomeDirectory()) else {
            let alert = NSAlert()
            alert.messageText = "Droid couldn’t start Zsh"
            alert.informativeText = "Check that /bin/zsh is available and your home directory can be opened."
            alert.runModal()
            NSApp.terminate(nil)
            return
        }
        self.session = session
        let terminal = TerminalView(frame: bounds, session: session)
        self.terminal = terminal
        if let name = UserDefaults.standard.string(forKey: ThemeChoice.preference),
           let choice = themes.first(where: { $0.file != nil && $0.name == name }),
           let theme = choice.load() {
            selectedTheme = choice
            terminal.theme = theme
        }
        let window = NSWindow(contentRect: bounds, styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "Droid"
        window.contentMinSize = NSSize(width: 240, height: 120)
        window.contentView = terminal
        terminal.setFrameSize(terminal.bounds.size)
        window.delegate = self
        window.center()
        window.makeFirstResponder(terminal)
        window.makeKeyAndOrderFront(nil)
        self.window = window
        NSApp.activate()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func windowWillClose(_ notification: Notification) { session?.close() }

    func applicationWillTerminate(_ notification: Notification) { session?.close() }

    @objc private func showThemes(_ sender: Any?) {
        guard let window, let terminal else { return }
        if picker == nil {
            picker = ThemePicker(choices: themes) { [weak self, weak terminal] choice in
                guard let self, let terminal, let theme = choice.load() else { return false }
                terminal.theme = theme
                self.selectedTheme = choice
                UserDefaults.standard.set(choice.file == nil ? nil : choice.name, forKey: ThemeChoice.preference)
                return true
            }
        }
        picker?.show(relativeTo: window, selected: selectedTheme)
    }

    private func installMenus() {
        let menu = NSMenu()
        let app = NSMenuItem()
        let appMenu = NSMenu()
        let themes = appMenu.addItem(withTitle: "Themes…", action: #selector(showThemes(_:)), keyEquivalent: ",")
        themes.target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit Droid", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        app.submenu = appMenu
        menu.addItem(app)

        let file = NSMenuItem()
        let fileMenu = NSMenu(title: "File")
        fileMenu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        file.submenu = fileMenu
        menu.addItem(file)

        let edit = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Copy", action: #selector(TerminalView.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(TerminalView.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(TerminalView.selectAll(_:)), keyEquivalent: "a")
        edit.submenu = editMenu
        menu.addItem(edit)
        NSApp.mainMenu = menu
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
