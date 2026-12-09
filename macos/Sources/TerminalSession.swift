import AppKit

struct TerminalCell {
    let text: String
    let foreground: UInt32
    let background: UInt32
    let width: Int
    let flags: UInt8
}

struct TerminalFrame {
    let screen: DroidScreen
    let cells: [TerminalCell]
    let wraps: [Int]
    let offset: Int
    let status: String?

    func cell(row: Int, col: Int) -> TerminalCell {
        cells[row * screen.cols + col]
    }

    func text(in range: ClosedRange<Int>) -> String {
        let cols = screen.cols
        let firstRow = range.lowerBound / cols
        let lastRow = range.upperBound / cols
        var text = ""
        for row in firstRow...lastRow {
            let start = row == firstRow ? range.lowerBound % cols : 0
            let last = row == lastRow ? range.upperBound % cols : cols - 1
            let wrap = wraps[row]
            let end = wrap > 0 ? min(last + 1, wrap) : last + 1
            var line = ""
            if start < end {
                for col in start..<end {
                    let entry = cell(row: row, col: col)
                    if entry.width > 0 { line += entry.text.isEmpty ? " " : entry.text }
                }
            }
            if wrap == 0 {
                while line.last == " " { line.removeLast() }
            }
            text += line
            if row < lastRow && wrap == 0 { text += "\n" }
        }
        return text
    }
}

final class TerminalSession {
    private let queue = DispatchQueue(label: "computer.nod.droid.terminal")
    private let panel: OpaquePointer
    private let reader: DispatchSourceRead
    private let writer: DispatchSourceWrite
    private let cancellations = DispatchGroup()
    private var writerActive = false
    private var frameScheduled = false
    private var stopped = false
    private var status: String?
    private var offset = 0
    private var historyAdded: UInt64 = 0
    private var alternate = false
    private var closed = false
    private var closedOnQueue = false

    var onFrame: ((TerminalFrame) -> Void)?

    init?(rows: UInt16, cols: UInt16, directory: String) {
        guard let panel = directory.withCString({ droid_open(rows, cols, $0) }) else { return nil }
        self.panel = panel
        let fd = droid_fd(panel)
        reader = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        writer = DispatchSource.makeWriteSource(fileDescriptor: fd, queue: queue)
        cancellations.enter()
        reader.setCancelHandler { [cancellations] in cancellations.leave() }
        cancellations.enter()
        writer.setCancelHandler { [cancellations] in cancellations.leave() }
        reader.setEventHandler { [weak self] in self?.read() }
        writer.setEventHandler { [weak self] in self?.flush() }
        writer.activate()
        writer.suspend()
        reader.activate()
        queue.async { self.scheduleFrame() }
    }

    func close() {
        guard !closed else { return }
        closed = true
        onFrame = nil
        queue.sync {
            closedOnQueue = true
            stop()
        }
        cancellations.wait()
        queue.sync { droid_close(panel) }
    }

    func send(text: String, paste: Bool = false) {
        input { panel in
            Array(text.utf8).withUnsafeBufferPointer {
                droid_text(panel, $0.baseAddress, $0.count, paste)
            }
        }
    }

    func send(key: DroidKey, modifiers: UInt8) {
        input { droid_key($0, key, modifiers) }
    }

    func control(_ ascii: UInt8, alt: Bool) {
        input { droid_control($0, ascii, alt) }
    }

    func resize(rows: UInt16, cols: UInt16) {
        queue.async {
            guard !self.stopped else { return }
            if droid_resize(self.panel, rows, cols) { self.scheduleFrame() }
        }
    }

    func scroll(_ lines: Int) {
        queue.async {
            guard !self.closedOnQueue else { return }
            let screen = droid_screen(self.panel)
            self.updateOffset(screen)
            self.offset = min(screen.history_rows, max(0, self.offset + lines))
            self.scheduleFrame()
        }
    }

    private func input(_ send: @escaping (OpaquePointer) -> Bool) {
        queue.async {
            guard !self.stopped else { return }
            self.offset = 0
            if send(self.panel) {
                self.flush()
                self.scheduleFrame()
            } else {
                DispatchQueue.main.async { NSSound.beep() }
            }
        }
    }

    private func read() {
        guard !stopped else { return }
        switch droid_read(panel) {
        case DroidReadUpdated:
            flush()
            scheduleFrame()
        case DroidReadClosed:
            status = "Shell exited"
            stop()
            scheduleFrame()
        case DroidReadError:
            status = "Terminal read failed"
            stop()
            scheduleFrame()
        default:
            break
        }
    }

    private func flush() {
        guard !stopped else { return }
        guard droid_write(panel) else {
            status = "Terminal write failed"
            stop()
            scheduleFrame()
            return
        }
        let waiting = droid_has_input(panel)
        if waiting == writerActive { return }
        writerActive = waiting
        if waiting { writer.resume() } else { writer.suspend() }
    }

    private func stop() {
        guard !stopped else { return }
        stopped = true
        reader.cancel()
        if !writerActive { writer.resume() }
        writer.cancel()
    }

    private func scheduleFrame() {
        guard !frameScheduled, !closedOnQueue else { return }
        frameScheduled = true
        queue.asyncAfter(deadline: .now() + .milliseconds(16)) { [weak self] in
            guard let self, !self.closedOnQueue else { return }
            self.frameScheduled = false
            self.publish()
        }
    }

    private func updateOffset(_ screen: DroidScreen) {
        if screen.alternate != alternate {
            offset = 0
            historyAdded = screen.history_added
            alternate = screen.alternate
        } else if offset > 0 {
            let added = Int(clamping: screen.history_added &- historyAdded)
            offset += min(added, screen.history_rows)
        }
        historyAdded = screen.history_added
        offset = min(offset, screen.history_rows)
    }

    private func publish() {
        let screen = droid_screen(panel)
        updateOffset(screen)
        var cells: [TerminalCell] = []
        var wraps: [Int] = []
        cells.reserveCapacity(screen.rows * screen.cols)
        for row in 0..<screen.rows {
            wraps.append(droid_wrap(panel, offset, row))
            for col in 0..<screen.cols {
                let cell = droid_cell(panel, offset, row, col)
                var text = ""
                if cell.scalar != 0, let scalar = Unicode.Scalar(cell.scalar) {
                    text.unicodeScalars.append(scalar)
                    if let combining = cell.combining, cell.combining_count > 0 {
                        for index in 0..<cell.combining_count {
                            if let mark = Unicode.Scalar(combining[index]) {
                                text.unicodeScalars.append(mark)
                            }
                        }
                    }
                }
                cells.append(TerminalCell(text: text, foreground: cell.foreground,
                                          background: cell.background, width: Int(cell.width), flags: cell.flags))
            }
        }
        let frame = TerminalFrame(screen: screen, cells: cells, wraps: wraps, offset: offset, status: status)
        DispatchQueue.main.async { [weak self] in self?.onFrame?(frame) }
    }
}
