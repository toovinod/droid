import AppKit

struct Theme {
    var foreground: NSColor
    var background: NSColor
    var cursor: NSColor
    var cursorText: NSColor?
    var selectionForeground: NSColor?
    var selectionBackground: NSColor
    var palette: [NSColor]

    static let droid = Theme(
        foreground: NSColor(srgbRed: 0.88, green: 0.90, blue: 0.93, alpha: 1),
        background: NSColor(srgbRed: 0.075, green: 0.081, blue: 0.095, alpha: 1),
        cursor: NSColor(srgbRed: 0.88, green: 0.90, blue: 0.93, alpha: 0.85),
        selectionBackground: NSColor(srgbRed: 0.25, green: 0.38, blue: 0.58, alpha: 1),
        palette: defaultPalette
    )

    init(foreground: NSColor, background: NSColor, cursor: NSColor, cursorText: NSColor? = nil,
         selectionForeground: NSColor? = nil, selectionBackground: NSColor, palette: [NSColor]) {
        self.foreground = foreground
        self.background = background
        self.cursor = cursor
        self.cursorText = cursorText
        self.selectionForeground = selectionForeground
        self.selectionBackground = selectionBackground
        self.palette = palette
    }

    init?(contents: String) {
        var colors: [String: NSColor] = [:]
        var palette = Self.defaultPalette
        for line in contents.split(whereSeparator: \.isNewline) {
            let fields = line.split(separator: "=", maxSplits: 1)
            guard fields.count == 2 else { continue }
            let key = fields[0].trimmingCharacters(in: .whitespaces)
            if key == "palette" {
                let entry = fields[1].split(separator: "=", maxSplits: 1)
                if entry.count == 2, let index = Int(entry[0].trimmingCharacters(in: .whitespaces)),
                   palette.indices.contains(index), let color = Self.parseColor(entry[1]) {
                    palette[index] = color
                }
            } else if let color = Self.parseColor(fields[1]) {
                colors[key] = color
            }
        }
        guard let foreground = colors["foreground"], let background = colors["background"] else { return nil }
        self.init(foreground: foreground, background: background, cursor: colors["cursor-color"] ?? foreground,
                  cursorText: colors["cursor-text"], selectionForeground: colors["selection-foreground"],
                  selectionBackground: colors["selection-background"] ?? foreground, palette: palette)
        if colors["selection-background"] == nil && selectionForeground == nil {
            selectionForeground = background
        }
    }

    private static func parseColor(_ field: Substring) -> NSColor? {
        let value = field.trimmingCharacters(in: .whitespaces)
        let digits = value.hasPrefix("#") ? value.dropFirst() : value[...]
        guard digits.utf8.count == 6, let rgb = UInt32(digits, radix: 16) else { return nil }
        return Self.rgb(rgb)
    }

    static func rgb(_ value: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((value >> 16) & 255) / 255,
                green: CGFloat((value >> 8) & 255) / 255,
                blue: CGFloat(value & 255) / 255, alpha: 1)
    }

    private static let defaultPalette: [NSColor] = {
        let base: [UInt32] = [
            0x20232a, 0xe06c75, 0x98c379, 0xe5c07b, 0x61afef, 0xc678dd, 0x56b6c2, 0xc8ccd4,
            0x656d7a, 0xff818b, 0xbcdf9c, 0xffd98d, 0x89c7ff, 0xe0a2f0, 0x84dbe2, 0xf1f3f5,
        ]
        let steps: [UInt32] = [0, 95, 135, 175, 215, 255]
        var colors = base.map(rgb)
        for red in steps {
            for green in steps {
                for blue in steps { colors.append(rgb(red << 16 | green << 8 | blue)) }
            }
        }
        for index in 0..<24 {
            let gray = UInt32(8 + index * 10)
            colors.append(rgb(gray << 16 | gray << 8 | gray))
        }
        return colors
    }()
}

struct ThemeChoice: Equatable {
    let name: String
    let file: URL?

    static let droid = ThemeChoice(name: "Droid Default", file: nil)
    static let preference = "selectedTheme"

    static func catalog(in directory: URL?) -> [ThemeChoice] {
        guard let directory, let files = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]
        ) else { return [.droid] }
        let choices = files.compactMap { url -> ThemeChoice? in
            guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return nil }
            return ThemeChoice(name: url.lastPathComponent, file: url)
        }
        return [.droid] + choices.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func load() -> Theme? {
        guard let file else { return .droid }
        guard let contents = try? String(contentsOf: file, encoding: .utf8) else { return nil }
        return Theme(contents: contents)
    }
}
