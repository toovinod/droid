import AppKit
import CoreText

final class TerminalView: NSView, NSTextInputClient {
    private let session: TerminalSession
    private let font = NSFont(name: "Menlo-Regular", size: 13) ?? .monospacedSystemFont(ofSize: 13, weight: .regular)
    private let padding: CGFloat = 12
    private lazy var cellWidth = ceil(("M" as NSString).size(withAttributes: [.font: font]).width)
    private lazy var cellHeight = ceil(font.ascender - font.descender + font.leading) + 2
    var theme = Theme.droid {
        didSet { needsDisplay = true }
    }
    private lazy var fonts = [
        font,
        NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask),
        NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask),
        NSFontManager.shared.convert(font, toHaveTrait: [.boldFontMask, .italicFontMask]),
    ]
    private var frameState: TerminalFrame?
    private var selectionAnchor: Int?
    private var selectionEnd: Int?
    private var marked = ""
    private var markedSelection = NSRange(location: NSNotFound, length: 0)
    private var pendingLayout: (UInt16, UInt16)?
    private var scrollRemainder: CGFloat = 0

    init(frame: NSRect, session: TerminalSession) {
        self.session = session
        super.init(frame: frame)
        autoresizingMask = [.width, .height]
        setAccessibilityElement(true)
        setAccessibilityRole(.textArea)
        setAccessibilityLabel("Terminal")
        session.onFrame = { [weak self] frame in self?.update(frame) }
    }

    required init?(coder: NSCoder) { nil }

    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        center.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: nil)
        center.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
        guard let window else { return }
        center.addObserver(self, selector: #selector(windowFocusChanged), name: NSWindow.didBecomeKeyNotification, object: window)
        center.addObserver(self, selector: #selector(windowFocusChanged), name: NSWindow.didResignKeyNotification, object: window)
    }

    @objc private func windowFocusChanged(_ notification: Notification) {
        needsDisplay = true
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        let rows = UInt16(clamping: max(1, Int((newSize.height - 2 * padding) / cellHeight)))
        let cols = UInt16(clamping: max(1, Int((newSize.width - 2 * padding) / cellWidth)))
        if pendingLayout?.0 == rows, pendingLayout?.1 == cols { return }
        pendingLayout = (rows, cols)
        session.resize(rows: rows, cols: cols)
    }

    private func update(_ frame: TerminalFrame) {
        if let previous = frameState,
           previous.screen.cols != frame.screen.cols || previous.screen.rows != frame.screen.rows ||
           previous.screen.alternate != frame.screen.alternate || previous.offset != frame.offset {
            clearSelection()
        }
        frameState = frame
        window?.title = frame.status.map { "Droid — \($0)" } ?? "Droid"
        needsDisplay = true
    }

    override func accessibilityValue() -> Any? {
        guard let frame = frameState, !frame.cells.isEmpty else { return "" }
        return frame.text(in: 0...(frame.cells.count - 1))
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.setFillColor(theme.background.cgColor)
        context.fill(bounds)
        guard let frame = frameState else { return }

        let selected = selection
        for row in 0..<frame.screen.rows {
            for col in 0..<frame.screen.cols {
                let cell = frame.cell(row: row, col: col)
                if cell.width == 0 { continue }

                let index = row * frame.screen.cols + col
                let isSelected = selected.map { $0.overlaps(index...(index + cell.width - 1)) } ?? false
                let rect = cellRect(row: row, col: col, width: cell.width)
                var fg = color(cell.foreground, fallback: theme.foreground)
                var bg = color(cell.background, fallback: theme.background)
                if has(cell, DroidInverse) { swap(&fg, &bg) }
                if isSelected {
                    fg = theme.selectionForeground ?? fg
                    bg = theme.selectionBackground
                }
                if bg != theme.background {
                    context.setFillColor(bg.cgColor)
                    context.fill(rect)
                }
                if !cell.text.isEmpty {
                    if has(cell, DroidFaint) { fg = fg.withAlphaComponent(0.65) }
                    drawLine(cell.text, in: rect, font: cellFont(cell), color: fg, context: context)
                    context.setFillColor(fg.cgColor)
                    if has(cell, DroidUnderline) {
                        context.fill(CGRect(x: rect.minX, y: rect.minY + 2, width: rect.width, height: 1))
                    }
                    if has(cell, DroidStrikethrough) {
                        context.fill(CGRect(x: rect.minX, y: rect.midY, width: rect.width, height: 1))
                    }
                }
            }
        }

        if frame.offset == 0 && frame.screen.cursor_visible && frame.status == nil {
            let row = frame.screen.cursor_row
            var col = frame.screen.cursor_col
            if col > 0 && frame.cell(row: row, col: col).width == 0 { col -= 1 }
            let cell = frame.cell(row: row, col: col)
            let rect = cellRect(row: row, col: col, width: max(1, cell.width))
            if let cursorText = theme.cursorText, window?.isKeyWindow == true {
                context.setFillColor(theme.cursor.cgColor)
                context.fill(rect)
                if !cell.text.isEmpty {
                    drawLine(cell.text, in: rect, font: cellFont(cell), color: cursorText, context: context)
                }
            } else {
                context.setStrokeColor(theme.cursor.cgColor)
                context.stroke(rect.insetBy(dx: 0.5, dy: 0.5))
            }
            if !marked.isEmpty {
                var composition = rect
                composition.size.width = max(rect.width, (marked as NSString).size(withAttributes: [.font: font]).width + 2)
                context.setFillColor(theme.selectionBackground.cgColor)
                context.fill(composition)
                drawLine(marked, in: composition, font: font, color: theme.selectionForeground ?? theme.foreground, context: context)
            }
        }
    }

    private func cellRect(row: Int, col: Int, width: Int = 1) -> CGRect {
        CGRect(x: padding + CGFloat(col) * cellWidth,
               y: bounds.height - padding - CGFloat(row + 1) * cellHeight,
               width: CGFloat(width) * cellWidth, height: cellHeight)
    }

    private func drawLine(_ text: String, in rect: CGRect, font: NSFont, color: NSColor, context: CGContext) {
        let line = CTLineCreateWithAttributedString(NSAttributedString(
            string: text, attributes: [.font: font, .foregroundColor: color]
        ))
        context.saveGState()
        context.clip(to: rect)
        context.textMatrix = .identity
        context.textPosition = CGPoint(x: rect.minX, y: rect.minY - self.font.descender + 1)
        CTLineDraw(line, context)
        context.restoreGState()
    }

    private func has(_ cell: TerminalCell, _ flag: Int) -> Bool {
        cell.flags & UInt8(flag) != 0
    }

    private func color(_ value: UInt32, fallback: NSColor) -> NSColor {
        if value == UInt32.max { return fallback }
        if value & 0x01000000 != 0 { return theme.palette[Int(value & 0xff)] }
        return Theme.rgb(value)
    }

    private func cellFont(_ cell: TerminalCell) -> NSFont {
        let bold = has(cell, DroidBold) ? 1 : 0
        let italic = has(cell, DroidItalic) ? 2 : 0
        return fonts[bold + italic]
    }

    private var selection: ClosedRange<Int>? {
        guard let start = selectionAnchor, let end = selectionEnd else { return nil }
        return min(start, end)...max(start, end)
    }

    private func clearSelection() {
        selectionAnchor = nil
        selectionEnd = nil
        needsDisplay = true
    }

    private func cellIndex(_ point: NSPoint) -> Int? {
        guard let frame = frameState else { return nil }
        let col = min(frame.screen.cols - 1, max(0, Int((point.x - padding) / cellWidth)))
        let row = min(frame.screen.rows - 1, max(0, Int((bounds.height - padding - point.y) / cellHeight)))
        let start = row * frame.screen.cols + col
        return frame.cells[start].width == 0 && col > 0 ? start - 1 : start
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        selectionAnchor = cellIndex(convert(event.locationInWindow, from: nil))
        selectionEnd = nil
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        selectionEnd = cellIndex(convert(event.locationInWindow, from: nil))
        needsDisplay = true
    }

    override func scrollWheel(with event: NSEvent) {
        let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / cellHeight : event.scrollingDeltaY
        scrollRemainder += delta
        let lines = Int(scrollRemainder)
        if lines != 0 {
            scrollRemainder -= CGFloat(lines)
            session.scroll(lines)
        }
    }

    @objc func copy(_ sender: Any?) {
        guard let frame = frameState, let selection else { return }
        let clipboard = NSPasteboard.general
        clipboard.clearContents()
        clipboard.setString(frame.text(in: selection), forType: .string)
    }

    @objc func paste(_ sender: Any?) {
        guard let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else { return }
        let needsConfirmation = text.utf8.contains { byte in
            (byte < 0x20 && byte != 0x09) || byte == 0x7f
        }
        guard needsConfirmation else {
            pasteText(text)
            return
        }
        guard let window, window.attachedSheet == nil else { return }

        let alert = NSAlert()
        alert.messageText = "Paste into Droid?"
        alert.informativeText = "The clipboard contains line breaks or control characters. A line break can run a command immediately."
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\r"
        alert.addButton(withTitle: "Paste").keyEquivalent = ""
        alert.beginSheetModal(for: window) { [weak self] response in
            if response == .alertSecondButtonReturn { self?.pasteText(text) }
        }
    }

    private func pasteText(_ text: String) {
        clearSelection()
        session.send(text: text, paste: true)
    }

    override func selectAll(_ sender: Any?) {
        guard let frame = frameState, !frame.cells.isEmpty else { return }
        selectionAnchor = 0
        selectionEnd = frame.cells.count - 1
        needsDisplay = true
    }

    func sendKey(_ key: DroidKey, event: NSEvent) {
        let flags = event.modifierFlags
        var modifiers: UInt8 = 0
        if flags.contains(.shift) { modifiers |= UInt8(DroidShift) }
        if flags.contains(.option) { modifiers |= UInt8(DroidAlt) }
        if flags.contains(.control) { modifiers |= UInt8(DroidControl) }
        clearSelection()
        session.send(key: key, modifiers: modifiers)
    }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags
        if flags.contains(.command) { super.keyDown(with: event); return }
        if !hasMarkedText() {
            if flags.intersection([.shift, .control, .option]) == .shift,
               let frame = frameState, !frame.screen.alternate {
                let page = max(1, frame.screen.rows - 1)
                if event.keyCode == 116 || event.keyCode == 121 {
                    session.scroll(event.keyCode == 116 ? page : -page)
                    return
                }
            }
            if let key = Self.keys[event.keyCode] {
                sendKey(key, event: event)
                return
            }
            if flags.contains(.control),
               let characters = event.charactersIgnoringModifiers,
               let ascii = characters.utf8.first, characters.utf8.count == 1 {
                clearSelection()
                session.control(ascii, alt: flags.contains(.option))
                return
            }
        }
        interpretKeyEvents([event])
    }

    private static let keys: [UInt16: DroidKey] = [
        123: DroidLeft, 124: DroidRight, 125: DroidDown, 126: DroidUp,
        115: DroidHome, 119: DroidEnd, 116: DroidPageUp, 121: DroidPageDown,
        114: DroidInsert, 117: DroidDelete, 51: DroidBackspace, 36: DroidEnter,
        48: DroidTab, 53: DroidEscape, 122: DroidF1, 120: DroidF2,
        99: DroidF3, 118: DroidF4, 96: DroidF5, 97: DroidF6, 98: DroidF7,
        100: DroidF8, 101: DroidF9, 109: DroidF10, 103: DroidF11, 111: DroidF12,
        82: DroidKeypad0, 83: DroidKeypad1, 84: DroidKeypad2, 85: DroidKeypad3,
        86: DroidKeypad4, 87: DroidKeypad5, 88: DroidKeypad6, 89: DroidKeypad7,
        91: DroidKeypad8, 92: DroidKeypad9, 65: DroidKeypadDecimal, 75: DroidKeypadDivide,
        67: DroidKeypadMultiply, 78: DroidKeypadSubtract, 69: DroidKeypadAdd,
        76: DroidKeypadEnter, 81: DroidKeypadEqual,
    ]

    func insertText(_ string: Any, replacementRange: NSRange) {
        let text = inputString(string)
        unmarkText()
        if !text.isEmpty {
            clearSelection()
            session.send(text: text)
        }
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        let text = inputString(string)
        let current = marked as NSString
        if hasMarkedText(), replacementRange.location <= current.length,
           replacementRange.length <= current.length - replacementRange.location {
            marked = current.replacingCharacters(in: replacementRange, with: text)
        } else {
            marked = text
        }
        markedSelection = selectedRange
        needsDisplay = true
    }

    func unmarkText() {
        marked = ""
        markedSelection = NSRange(location: NSNotFound, length: 0)
        needsDisplay = true
    }

    func hasMarkedText() -> Bool { !marked.isEmpty }

    func markedRange() -> NSRange {
        hasMarkedText() ? NSRange(location: 0, length: marked.utf16.count)
            : NSRange(location: NSNotFound, length: 0)
    }

    func selectedRange() -> NSRange { markedSelection }

    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }

    func attributedSubstring(forProposedRange range: NSRange,
                             actualRange: NSRangePointer?) -> NSAttributedString? {
        guard hasMarkedText(), range.location != NSNotFound, range.location <= marked.utf16.count else { return nil }
        let intersection = NSIntersectionRange(range, markedRange())
        actualRange?.pointee = intersection
        return NSAttributedString(string: (marked as NSString).substring(with: intersection))
    }

    func characterIndex(for point: NSPoint) -> Int { NSNotFound }

    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        actualRange?.pointee = markedRange()
        guard let window, let frame = frameState else { return .zero }
        let rect = cellRect(row: frame.screen.cursor_row, col: frame.screen.cursor_col)
        return window.convertToScreen(convert(rect, to: nil))
    }

    override func doCommand(by selector: Selector) {}

    private func inputString(_ value: Any) -> String {
        if let attributed = value as? NSAttributedString { return attributed.string }
        return value as? String ?? ""
    }
}
