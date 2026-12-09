import AppKit

final class ThemePicker: NSObject, NSSearchFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 350, height: 440),
                                styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
    private let search = NSSearchField()
    private let table = NSTableView()
    private let empty = NSTextField(labelWithString: "No matching themes")
    private let choices: [ThemeChoice]
    private let apply: (ThemeChoice) -> Bool
    private var visible: [ThemeChoice] = []
    private var selected = ThemeChoice.droid
    private var filtering = false

    init(choices: [ThemeChoice], apply: @escaping (ThemeChoice) -> Bool) {
        self.choices = choices
        self.apply = apply
        super.init()

        panel.title = "Themes"
        panel.contentMinSize = NSSize(width: 280, height: 220)
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = true
        panel.isReleasedWhenClosed = false

        search.placeholderString = "Search themes"
        search.setAccessibilityLabel("Search themes")
        search.delegate = self

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("Theme"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = 26
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.style = .plain
        table.allowsTypeSelect = false
        table.setAccessibilityLabel("Available themes")
        table.delegate = self
        table.dataSource = self
        table.target = self
        table.doubleAction = #selector(done(_:))

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder

        let done = NSButton(title: "Done", target: self, action: #selector(done(_:)))
        let content = NSView()
        panel.contentView = content
        for view in [search, scroll, empty, done] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            search.topAnchor.constraint(equalTo: content.topAnchor, constant: 14),
            search.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
            search.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),
            scroll.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 10),
            scroll.leadingAnchor.constraint(equalTo: search.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: search.trailingAnchor),
            empty.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            empty.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            done.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 10),
            done.trailingAnchor.constraint(equalTo: search.trailingAnchor),
            done.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -14),
        ])
        empty.textColor = .secondaryLabelColor
    }

    func show(relativeTo window: NSWindow, selected: ThemeChoice) {
        if panel.isVisible {
            panel.makeKeyAndOrderFront(nil)
            panel.makeFirstResponder(search)
            return
        }
        self.selected = selected
        search.stringValue = ""
        filter()
        if let bounds = window.screen?.visibleFrame {
            let adjacent = window.frame.maxX + 12
            let x = adjacent + panel.frame.width <= bounds.maxX ? adjacent : window.frame.maxX - panel.frame.width - 16
            panel.setFrameTopLeftPoint(NSPoint(x: max(bounds.minX, x), y: min(bounds.maxY, window.frame.maxY)))
        } else {
            panel.center()
        }
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(search)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { visible.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let identifier = NSUserInterfaceItemIdentifier("ThemeName")
        let label = tableView.makeView(withIdentifier: identifier, owner: self) as? NSTextField
            ?? NSTextField(labelWithString: "")
        label.identifier = identifier
        label.stringValue = visible[row].name
        label.lineBreakMode = .byTruncatingTail
        return label
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        if !filtering { choose(table.selectedRow) }
    }

    func controlTextDidChange(_ notification: Notification) { filter() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveDown(_:)):
            move(1)
        case #selector(NSResponder.moveUp(_:)):
            move(-1)
        case #selector(NSResponder.insertNewline(_:)):
            if table.selectedRow < 0 { choose(0) }
            if !visible.isEmpty { done(nil) }
        case #selector(NSResponder.cancelOperation(_:)):
            done(nil)
        default:
            return false
        }
        return true
    }

    private func filter() {
        filtering = true
        defer { filtering = false }
        let query = search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        visible = query.isEmpty ? choices : choices.filter { $0.name.localizedStandardContains(query) }
        table.reloadData()
        empty.isHidden = !visible.isEmpty
        selectCurrent()
    }

    private func selectCurrent() {
        if let index = visible.firstIndex(of: selected) {
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            table.scrollRowToVisible(index)
        } else {
            table.deselectAll(nil)
            if !visible.isEmpty { table.scrollRowToVisible(0) }
        }
    }

    private func move(_ delta: Int) {
        guard !visible.isEmpty else { return }
        let index = max(0, min(visible.count - 1, table.selectedRow + delta))
        table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        table.scrollRowToVisible(index)
    }

    private func choose(_ index: Int) {
        guard visible.indices.contains(index), visible[index] != selected else { return }
        if apply(visible[index]) {
            selected = visible[index]
        } else {
            NSSound.beep()
            selectCurrent()
        }
    }

    @objc private func done(_ sender: Any?) { panel.close() }
}
